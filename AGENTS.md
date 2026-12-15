# clozy development

This file provides guidance to coding agents when working with code in this
repository.

## What this is

clozy is a small Clojure-like language in Zig. `clozy` compiles a program
for a register VM and runs it. `clozy build` packs the bytecode and a small
runtime stub (`clozy-rt`) into one standalone executable. Supported
platforms: macOS, Linux, BSDs (no Windows). `README.md` is the user view,
`REFERENCE.md` lists the language, `missing.md` lists gaps.

## Commands

The tools (zig, just, uv) come from the nix dev shell (`.envrc` uses
`use flake`). Run `just` to list the tasks.

- `just build` (`zig build`) builds `zig-out/bin/clozy` and
  `zig-out/bin/clozy-rt`. `clozy build` needs `clozy-rt` next to `clozy`.
- `just test` runs the Zig unit tests (`zig build test --summary all`).
- `just test-cli` builds, then runs the prysk tests in `tests/cli` and
  `tests/lang` through pytest in parallel. Pass a binary path to test
  another build.
- One prysk test:
  `CLOZY=$PWD/zig-out/bin/clozy uv run prysk tests/lang/json.t` (add `-i` to
  accept new output). Without `CLOZY`, `tests/setup.sh` uses
  `zig-out/bin/clozy` of this tree.
- `just test-suite` runs the external clojure-test-suite (expects a checkout
  in `../clojure-test-suite`). Extra arguments go to pytest, for example
  `-k assoc`.
- `just run examples/fib.clj`, `just examples`, `just bench` (ReleaseFast).
- `just release` builds with ReleaseSmall; `just size` shows binary sizes;
  `just dist` and `just archive` cross-compile all platforms (8 targets in
  `build.zig`).
- Format with treefmt (`zig fmt`, `zprint` for `.clj`, prettier for `.md`,
  ruff, nixfmt, shfmt).

## Architecture

`docs/architecture.md` is the overview and `docs/adr/` has the numbered
decisions (index in `docs/adr/README.md`). Comments cite ADRs by number.
Read the relevant ADR before you change a design area.

## Tests

Most tests run the real binary with prysk (`tests/cli/*.t`,
`tests/lang/*.t`; ADR 0020). Zig unit tests are in files such as
`src/vm_test.zig`. Add language behavior tests as `.t` files in
`tests/lang`.

## Conventions

- Add a `CHANGELOG.md` entry under `Unreleased` for user-visible changes. A
  release renames that heading to the version and date.
- Docstrings and comments in this repo use Simplified Technical English
  (STE100) in plain text, with no RST or Sphinx markup.
