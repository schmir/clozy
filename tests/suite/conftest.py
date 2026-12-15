"""A summary of the clojure.core test suite over all namespaces.

Each test records its counts with record_property. pytest-xdist sends those
user properties from the workers to the main process, so the summary is
complete also when the namespaces run in parallel. The summary lists each
namespace that did not pass on one line, because pytest drops the message of a
failed test from its short summary when the line is wider than the terminal.
"""


def pytest_terminal_summary(terminalreporter):
    totals = {"test": 0, "pass": 0, "fail": 0, "error": 0}
    outcomes = {"ran": 0, "skip": 0, "crash": 0, "timeout": 0}
    problems = []
    skips = []
    for reports in terminalreporter.stats.values():
        for report in reports:
            if getattr(report, "when", None) != "call":
                continue
            properties = dict(getattr(report, "user_properties", []))
            outcome = properties.get("suite_outcome")
            if outcome is None:
                continue
            outcomes[outcome] += 1
            for key in totals:
                totals[key] += properties.get(f"suite_{key}", 0)
            namespace = properties.get("suite_namespace", report.nodeid)
            if outcome == "skip":
                skips.append(f"{namespace}: {properties.get('suite_reason', '')}")
            elif outcome == "crash":
                problems.append(
                    f"{namespace}: did not finish: {properties.get('suite_reason', '')}"
                )
            elif outcome == "timeout":
                problems.append(f"{namespace}: timed out")
            elif properties.get("suite_fail", 0) or properties.get("suite_error", 0):
                problems.append(
                    f"{namespace}: {properties['suite_fail']} failures, {properties['suite_error']} errors"
                )
    if not sum(outcomes.values()):
        return
    write = terminalreporter.write_line
    terminalreporter.section("clojure.core test suite")
    verbose = terminalreporter.config.getoption("verbose") > 0
    if problems:
        write("Namespaces that did not pass:")
        for line in sorted(problems):
            write(f"  {line}")
    if skips and verbose:
        write("Skipped namespaces:")
        for line in sorted(skips):
            write(f"  {line}")
    assertions = totals["pass"] + totals["fail"] + totals["error"]
    percent = f" ({100 * totals['pass'] / assertions:.1f}% pass)" if assertions else ""
    write(
        f"namespaces: {sum(outcomes.values())} ({outcomes['ran']} ran, {outcomes['skip']} skipped,"
        f" {outcomes['crash']} did not finish, {outcomes['timeout']} timed out)"
    )
    write(f"tests: {totals['test']}")
    write(
        f"assertions: {assertions}: {totals['pass']} pass, {totals['fail']} fail,"
        f" {totals['error']} error{percent}"
    )
