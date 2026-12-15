# Most tests run the built binary with prysk

Status: accepted

The test suite has three layers:

- **`zig build test`**: unit tests inside the Zig sources. Many compile and
  run small programs directly on the VM (`src/vm_test.zig`), capturing
  stdout and stderr in `src/vmhost.zig`.
- **`just test-cli`**: prysk `.t` tests in `tests/cli/` and `tests/lang/`,
  run in parallel via pytest. Each runs the binary in `CLOZY` (defaulting to
  `zig-out/bin/clozy`) and checks its output, so the same suite verifies
  both debug and release builds.
- **`just test-suite`**: the external `clojure.core` test suite
  (`jank-lang/clojure-test-suite`), executed as one pytest test per
  namespace.

Running tests through the real binary exercises the compiler, runtime, stub,
payload packing, and host integration together, where most bugs live.

## Consequences

- Python (managed via `uv`) is a test-only dependency; `pyproject.toml`
  builds nothing.
- Because the runtime keeps its heap and scheduler in process globals (ADR
  0001), all unit tests in one process share a heap. Any unit test that
  modifies global runtime state (such as GC thresholds or stdin) must
  restore it before returning.
