# load-file compiles into the running VM machine

Status: accepted

`(load-file path env)` compiles a Clozy file at run time and returns a map
from each public definition symbol to its value. Only a binary containing
the compiler supports it: `clozy run`, or a program built with
`--with-compiler` (ADR 0014). The plain `clozy-rt` stub fails with
`Unsupported`.

`Loader` (`src/main.zig`), `expandLoaded` (`src/lang.zig`), and `Gen.module`
(`src/vmgen.zig`) expand the file in the same process and compile it
directly into the running program's VM `Machine` (`src/vmrun.zig`). Because
each `Machine` reserves fixed virtual memory for its constants and globals
(`const_room`, `global_room`), appending a loaded module never moves
existing slices, and heap objects, closures, and green threads are shared
both ways.

`%load-module` compiles the file on the host and returns the `FnInfo` index
of its zero-argument init function. `load-file` in `src/core.clj` turns that
index into a closure (`%closure-at`) and invokes it on the calling green
thread, so host calls never execute VM code re-entrantly.

To share library state, the program tracks the libraries it ran
(`namespaces`) and the names defined in its own code (`own`)—stored in the
bytecode for `--with-compiler` builds and hydrated lazily on the first
`load-file`. `expandLoaded` omits top-level side-effecting forms of
libraries the program already ran while keeping their definitions (in case
the program pruned one that the loaded file uses). `Gen.module` binds each
already-present library definition to the program's existing global slot so
protocols, types, and atoms are the same objects; definitions from the
program's own code (`own`) or from earlier loaded files are not shared and
get fresh slots for the file.

## Consequences

- `env` may carry `:forms` (for example `defmacro` definitions) that are
  expanded in front of the file. `:forms` may start with an `ns` form to set
  the starting namespace and require libraries (including files on disk) for
  `:forms` and the file. `:forms` cross the host boundary as `formcodec`
  bytes (ADR 0012), so they must be code or plain data.
- A loaded file does not see definitions from the host program's own code or
  from other loaded files—only shared libraries and values passed to it.
- Every `load-file` call compiles fresh into the machine. Errors are
  catchable runtime errors (such as `:FileNotFound`, `:CompileFailed`,
  `:BadRequest`, and `:NotCode`).
- A binary packed with `--with-compiler` does not retain `-I` source-root
  directories for loaded files.
