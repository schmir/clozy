# Runtime builtins are a numbered table that the compiler shares

Status: accepted

`src/rt/names.zig` lists the names of the core builtins in the exact order
of the table in `src/rt/builtins.zig`, followed by the host operations of
`src/rt/hostops.zig`. A comptime check fails the build if the two lists
disagree. The code generator (`src/vmgen.zig`) imports `names.zig`, so a
call to an unredefined builtin compiles to a single VM instruction carrying
the builtin index and argument count—with no runtime lookup and no global
slot.

Every builtin has the signature `(fp: u32) -> Value` and reads its arguments
directly from a window of VM registers passed as its frame. A builtin used
as a first-class value is a function object with `native_flag` set, stored
in the machine's constants table.

## Consequences

- Adding a builtin requires adding it to both `src/rt/names.zig` and
  `src/rt/builtins.zig` (or `src/rt/hostops.zig`) in the same order.
- Names starting with `%` are internal to the expander and `core.clj`, not
  part of the public language; `load-file` does not export them.
- Calling a keyword, symbol, map, set, or vector falls through to a VM slow
  path that invokes `get` or `nth`. Calling a literal keyword in function
  position (`(:k m)`) compiles directly to `get`.
