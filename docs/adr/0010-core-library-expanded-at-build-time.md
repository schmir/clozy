# The core library is expanded when clozy is built

Status: accepted

Every program starts with the core library (`src/core.clj`). Expanding it
from source invokes roughly 260 macros (`or`, `and`, `cond`, `when`, and
others) in the VM (`src/ct.zig`), taking about 2 ms of compile time for
every invocation of `clozy run` or `clozy build`, even though the result is
identical for every program.

Instead, the build runs `src/core_snapshot_main.zig` once on the build
machine to produce two embedded artifacts (the `core_snapshot` module in
`build.zig`):

1. **Expanded core state (`Expander.writeCore`)**: generated-name counters,
   macro and global name sets, and an indexed list of encoded core forms
   with their source positions and pruning metadata. `Expander.core` loads
   the index (`Expander.loadCore`) instead of expanding `core.clj`. Each
   core form remains encoded until `src/lang.zig` finds that the program
   reaches it, and is then decoded zero-copy (`formcodec.decodeBorrowed`)
   directly from the embedded bytes.
2. **Compiled core macros (`ct.compileCore`)**: the core library and its 36
   core macros compiled into portable bytecode (`src/bytecode.zig`). When a
   program or `load-file` uses its first macro, `ct.Runner` loads this
   bytecode (`Machine.loadMore`) without decoding or compiling core macro
   forms. User-defined macros are compiled lazily on their first use.

This cuts startup and build time for small programs roughly in half while
producing byte-for-byte identical packed executables, and avoids recompiling
core macros when a packed program compiles user code with macros.

## Consequences

- Building `clozy` runs `core-snapshot` on the build host, including during
  cross-builds. The snapshot is target-independent because `core.clj` has no
  platform reader conditionals and its macros do not inspect the host.
- Changes to the expander, code generator, `core.clj`, or core macros
  automatically regenerate the snapshot on the next build. A unit test in
  `src/expand.zig` expands `core.clj` from source and verifies that the
  snapshot matches.
- `core.clj` remains embedded as source so error messages in core functions
  can map byte offsets to line and column numbers.
- `core-snapshot` itself receives an empty `core_snapshot` module, which
  causes `Expander.core` to bootstrap by expanding `core.clj` from source.
