# An uncaught error prints a stack trace from line tables

Status: accepted

An uncaught error used to print only its message. A trace shows the calls
that led to it: the name of each function and the place of the call as
`file:line:column`.

```
error: TypeMismatch
  at f (main.clj:1:13)
  at g (main.clj:2:17)
  at main.clj:3:10
```

How it works:

- The reader records the place of every list (`reader.Span`). The expander
  keeps it when it builds the expansion of a list (`carrySpan` in
  `src/expand.zig`). A call that a macro made has the place of the macro
  call. The code generator (`src/vmgen.zig`) reads the places and gives each
  instruction one, as an index in a table of `vm.Loc` (file, line, column).
  Each proto keeps a run-length table `lines` of `(pc, loc)` and its name.
- The trace is made only when a throw has no handler: `runMain` walks the
  frames from `cur_ip` and `cur_fp`, the same walk as `unwind`. A caught
  error costs nothing, and the generated code is the same. The trace keeps
  the first and the last 16 frames, so a deep recursion needs no memory.
- The tables are part of the bytecode (`CLZYBC03`, a section before the
  globals), so a packed program prints the same trace as `clozy run`. The
  file names are in the table, so the runtime needs no source.

## Consequences

- A tail call (`tcall`, `recur`) reuses the frame, so the function that made
  the tail call is not in the trace. A program that ends with `(main)` has
  no frame for the code of the file. We accept this: the line of the failing
  call is the most useful part, and a frame for each tail call would make
  constant-space loops impossible.
- The core library has only the place of each top-level form in its snapshot
  (ADR 0010), so a frame in the library shows the line of its definition,
  not of the call.
- The trace code does not use `std.fmt`, to keep the stub small (ADR 0013).
- The repl prints the trace too, with `repl:line:col` for each line that was
  typed.
