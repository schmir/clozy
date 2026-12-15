# Whole-program compilation with the core library in front

Status: accepted

Each program is compiled as a single unit: the expanded `core.clj` (loaded
from the build-time snapshot, ADR 0010), followed by required namespaces,
followed by the program's own forms. Before code generation, `src/lang.zig`
(`pruneWithCore` / `pruneUnused`) drops every top-level definition that
nothing reaches—any `defn`, or any `def` of a constant, `fn`, empty atom, or
builtin type. Top-level forms that may have side effects always stay.

The core library defines hundreds of functions, of which a typical program
uses only a small fraction. Whole-program pruning keeps compiled bytecode
small, and seeing every definition lets the code generator emit direct calls
for any `defn` whose name is defined only once.

## Consequences

- A name defined more than once anywhere in the program is not called
  directly; a local binding with the same name shadows it normally.
- `core.clj` functions that the runtime also implements as builtins are
  skipped during core expansion (except `str`, `format`, and `string/join`),
  so the native builtin wins.
- Sequences in `core.clj` are eager: sequence functions return lists or the
  empty list, and `range` materializes all of its elements. There are no
  lazy sequences.
- A packed executable carries only the forms that survive pruning (ADR
  0014).
