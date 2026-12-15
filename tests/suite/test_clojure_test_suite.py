"""Run the clojure.core test suite (github.com/jank-lang/clojure-test-suite) with clozy.

Each test namespace of the suite is one pytest test. It runs in its own clozy
process with a timeout: an endless sequence or a stack overflow, which a program
cannot catch, ends only that process. A test passes when the namespace has no
failures and no errors. A namespace whose function clozy does not have runs no
tests and prints SKIP. It counts as skipped.

CLOZY names the clozy binary, and CLOJURE_TEST_SUITE the checkout of the suite
(default: ../clojure-test-suite next to this repository). CLOZY_SUITE_TIMEOUT is
the limit for one namespace in seconds (default 20).
"""

import os
import re
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[2]
SUITE = Path(os.environ.get("CLOJURE_TEST_SUITE", REPO.parent / "clojure-test-suite"))
CLOZY = Path(os.environ.get("CLOZY", REPO / "zig-out" / "bin" / "clozy"))
TIMEOUT = float(os.environ.get("CLOZY_SUITE_TIMEOUT", "20"))

NS_RE = re.compile(r"^\(ns\s+([^\s()]+)", re.MULTILINE)
SUMMARY_RE = re.compile(r"^SUITE-SUMMARY (.*)$", re.MULTILINE)
COUNT_RE = re.compile(r":(test|pass|fail|error) (\d+)")
# How much of the output a failed test shows.
OUTPUT_LIMIT = 4000


def suite_namespaces():
    """The namespaces of the files that define tests, sorted. A file without
    deftest, such as portability.cljc, only helps the others."""
    found = []
    for path in sorted((SUITE / "test").rglob("*.cljc")):
        text = path.read_text(encoding="utf-8")
        match = NS_RE.search(text)
        if match and "deftest" in text:
            found.append(match.group(1))
    return found


if not (SUITE / "test").is_dir():
    pytest.skip(
        f"no clojure-test-suite at {SUITE}; set CLOJURE_TEST_SUITE",
        allow_module_level=True,
    )
if not os.access(CLOZY, os.X_OK):
    pytest.skip(f"no clozy binary at {CLOZY}; set CLOZY", allow_module_level=True)


def first_error(output, returncode):
    """One line that says why a namespace did not finish: the first line with an
    error, such as a compile error, or else the exit code."""
    for line in output.splitlines():
        if "error" in line.lower():
            return line.strip()[:200]
    return f"exit {returncode}"


def shorten(text):
    if len(text) <= OUTPUT_LIMIT:
        return text
    return text[:OUTPUT_LIMIT] + f"\n... ({len(text) - OUTPUT_LIMIT} more characters)"


@pytest.mark.parametrize("namespace", suite_namespaces())
def test_namespace(namespace, tmp_path, record_property):
    record_property("suite_namespace", namespace)
    main = tmp_path / "main.clj"
    main.write_text(
        f"(ns suite-runner (:require [clojure.test :as t] [{namespace}]))\n"
        f'(println "SUITE-SUMMARY" (pr-str (t/run-tests \'{namespace})))\n',
        encoding="utf-8",
    )
    command = [str(CLOZY), "run", "-I", str(SUITE / "test"), str(main)]
    try:
        # A namespace with failures exits with 0 too; the summary decides.
        run = subprocess.run(
            command,
            check=False,
            cwd=tmp_path,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=TIMEOUT,
        )
    except subprocess.TimeoutExpired:
        record_property("suite_outcome", "timeout")
        pytest.fail(f"{namespace} did not end in {TIMEOUT:g} seconds", pytrace=False)

    output = run.stdout + run.stderr
    summary = SUMMARY_RE.search(run.stdout)
    if summary is None:
        record_property("suite_outcome", "crash")
        record_property("suite_reason", first_error(output, run.returncode))
        pytest.fail(
            f"{namespace} did not finish (exit {run.returncode}):\n{shorten(output)}",
            pytrace=False,
        )

    counts = {key: int(value) for key, value in COUNT_RE.findall(summary.group(1))}
    for key in ("test", "pass", "fail", "error"):
        record_property(f"suite_{key}", counts.get(key, 0))
    if counts.get("test", 0) == 0 and "SKIP - " in run.stdout:
        record_property("suite_outcome", "skip")
        skipped = re.findall(r"^SKIP - (.*)$", run.stdout, re.MULTILINE)
        record_property("suite_reason", f"clozy has no {', '.join(skipped)}")
        pytest.skip(f"clozy has no {', '.join(skipped)}")
    record_property("suite_outcome", "ran")
    if counts.get("fail", 0) or counts.get("error", 0):
        pytest.fail(
            f"{namespace}: {counts.get('fail', 0)} failures, {counts.get('error', 0)} errors\n"
            f"{shorten(output)}",
            pytrace=False,
        )
