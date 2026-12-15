# Table-driven exceptions with setjmp/longjmp from the runtime

Status: accepted

`try`, `catch`, `finally`, and `throw` compile to zero-cost exception tables
(`src/vm.zig`). Each `Proto` stores a slice of `TryEntry` records (`start`,
`end`, `target`, `reg`), ordered innermost first. Entering and leaving a
`try` executes no instructions when nothing is thrown.

Any value can be thrown. A runtime error is a map
`{:type :runtime-error :error :Name :message "Name: ..."}`, with `:path`
attached for file errors (`src/rt/err.zig`).

When the runtime throws (`host_throw`), `src/native_jump.c` unwinds back to
the VM scheduler loop using `_setjmp`/`_longjmp`. The VM walks the current
thread's call frames, finds the innermost `TryEntry` covering the faulting
instruction, writes the thrown value into `reg`, and resumes execution at
`target`.

`src/native_jump.c` uses `_setjmp` instead of `setjmp` because `setjmp` on
macOS saves the signal mask via a system call, and stores the active jump
buffer in plain static variables rather than TLS because all green threads
run on one OS thread (ADR 0004).

## Consequences

- `catch` binds one name and also accepts Clojure's `(catch Class e ...)`
  form, ignoring the class name because Clozy has no class hierarchy.
- Fatal errors (heap limit exceeded, deadlock) call `host_fatal` and cannot
  be caught.
- `_longjmp` skips Zig `defer` blocks inside runtime functions, so runtime
  code leaves heap invariants intact before throwing and relies on the
  non-moving collector (ADR 0003) rather than stack-unwinding destructors.
