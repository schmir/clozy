# Architecture Overview

**Clozy** is a Clojure-dialect compiler and runtime written in Zig. It
compiles Clojure source code for a **register VM** (ADR 0001), which runs on
the runtime in `src/rt`, in the same process.

## 1. Build Artifacts & Executables

Defined in `build.zig`, the project produces two executables:

- **`clozy`** (`src/main.zig`) — The CLI compiler and runner (`clozy run`,
  `clozy build`). Also acts as the stub for binaries built with
  `--with-compiler`.
- **`clozy-rt`** (`src/runtime_main.zig`) — A minimal runtime stub
  (stripped, no unwind tables, single-threaded, no `std.Io`) that
  `clozy build` appends a program to. It has the VM, the runtime and the
  loader of bytecode, but no reader, code generator or expander.
  Cross-compiled across 8 targets (Linux musl, macOS, FreeBSD, and OpenBSD
  on x86_64 and arm64).

## 2. Compilation Pipeline

Orchestrated by `src/lang.zig` (front end) and `src/vmrun.zig` (back end):

```text
.clj source (+ embedded core.clj & stdlib)
   │
   ▼  src/reader.zig
Forms (AST)
   │
   ▼  src/expand.zig  ◄──►  src/ct.zig (macros run in the VM)
Core Forms (namespaces, destructuring, syntax-quote, macros expanded)
   │
   ▼  src/lang.zig: pruneUnused
Core Forms of the program (unused definitions dropped)
   │
   ▼  src/vmgen.zig
VM code: protos (16-byte instructions), functions, constants, globals
```

- **Core snapshot (`src/core_snapshot_main.zig`)**: The build expands
  `core.clj` once and embeds the state of the expander after it, and the
  core library and its macros compiled for the machine of the macros. Each
  program loads these in place of doing that work again (ADR 0010).
- **Reader (`src/reader.zig`)**: Parses Clojure syntax (including reader
  conditionals `#?` / `#?@`, anonymous fn literals `#(...)`, regex literals,
  unicode escapes) into `Form` trees.
- **Expander (`src/expand.zig`)**: Resolves `ns` / `require` (including
  embedded standard libraries), destructuring, `syntax-quote`, and macros,
  lowering everything into a small core language.
- **Compile-Time Macro Runner (`src/ct.zig`)**: Runs user and core macros in
  a VM machine of its own during expansion. The arguments become values; the
  result comes back through the byte codec of `src/formcodec.zig`. While a
  macro runs, the host is not live: its output is dropped.
- **Code Generator (`src/vmgen.zig`)**: Allocates registers like a stack,
  calls top-level `defn`s directly by arity, moves loop tests to the bottom,
  orders the moves of `recur`, uses immediate operands and compare-and-jump
  instructions, and makes literals and quoted data constants once.

## 3. The VM (`src/vm.zig`) and the Runtime (`src/rt/`)

- **Dispatch**: Each instruction is a handler address and its operands. A
  handler ends with a tail call (`@call(.always_tail, ...)`) to the next
  one. A slow path (not an integer, overflow, arity, a builtin as a value)
  is a separate handler, reached through a table in the VM, so a fast
  handler needs no stack frame. Debug builds use LLVM, because the
  self-hosted x86_64 backend has no tail calls.
- **Frames**: Registers of a function live on the stack of its green thread,
  in linear memory. A frame has three header words: return address, caller
  frame, closure.
- **Value & Object Layout (`src/rt/layout.zig`, `src/rt/val.zig`)**:
  - Tagged 64-bit values: bit `0 == 1` for 63-bit fixnums; low 3 bits `000`
    for object offsets in linear memory; low 2 bits `10` for `nil`, `false`,
    `true`.
  - Heap objects carry an 8-byte header (`kind`, GC mark bit, word count).
  - A function object has the number of its `FnInfo` (a proto for each
    arity, and one for a rest parameter) in its first word.
- **Garbage Collector (`src/rt/heap.zig`)**:
  - Non-moving mark-and-sweep collector with an object-start bitmap (making
    stale registers safe), size-classed free lists, and a bump region from
    the largest free run.
  - Safe-point driven: allocation never collects directly (sets
    `gc_pending`); the VM polls at the start of a function and at `recur`
    when that code allocates. The roots are the stacks of the threads, and
    the constants and globals of each machine (`src/vmrun.zig`). Heap limit
    defaults to 1 GB (`CLOZY_HEAP_MAX`).
- **Data Structures & Builtins**:
  - Persistent 32-way trie vectors (`src/rt/vec.zig`), HAMT maps with flat
    small-map optimization up to 8 entries (`src/rt/hamt.zig`), sets
    (`src/rt/hset.zig`), sequences/cons (`src/rt/seq.zig`), UTF-8 strings
    (`src/rt/utf8.zig`, `src/rt/strfns.zig`), regular expressions
    (`src/rt/regex.zig` on the zoptia0regex dependency, ADR 0022),
    numbers/chars (`src/rt/number.zig`, `src/rt/char.zig`), runtime
    EDN/Clojure reader (`src/rt/reader.zig`), JSON (`src/rt/json.zig`),
    equality/hashing/printing (`src/rt/ops.zig`), and builtins table
    (`src/rt/builtins.zig`, `src/rt/names.zig`). A builtin gets a window of
    VM registers as its frame.
- **Green Threads & Channels (`src/rt/sched.zig`)**:
  - Cooperative single-OS-thread concurrency (up to 1,024 threads). Each
    thread has its own stack (1 MB main, 64 KB others). An instruction that
    must wait (`take!`, `put!`, `sleep`, non-blocking I/O, `wait-fd`)
    returns from the dispatch chain to the scheduler loop of the VM, which
    runs it again when the thread goes on. Idle waiting goes to host `poll`.
- **Exceptions (`src/rt/err.zig`, `src/native_jump.c`)**:
  - A `try` costs nothing when nothing is thrown: each proto has a table of
    try ranges. A throw in the runtime jumps back to the VM loop with
    `setjmp`/`longjmp`, which walks the VM frames to the handler.

## 4. Host Integration

- **Host (`src/vmhost.zig`)**: The functions that the runtime declares as
  `extern`: memory, output, input, polling, the clock, and fatal errors. It
  reserves one region of 4 GB for linear memory (the runtime keeps 32-bit
  offsets).
- **Host Calls (`src/os.zig`, `src/hostvalue.zig`, `src/rt/hostcall.zig`,
  `src/rt/hostops.zig`)**: Filesystem, environment, process spawning,
  signals, and terminal queries cross the boundary through a unified
  `host_call` binary protocol (with zero-copy `string_ref` references for
  large strings of 4 KB or more).
- **Direct libc Layer (`src/sys.zig`)**: Replaces `std.Io` in `clozy` and
  `clozy-rt` with direct libc calls. That saves ~70–85 KB in every built
  executable, and about 70 imports of system functions, which cost start
  time on macOS (ADR 0013).

## 5. Standalone Packaging & Dynamic `load-file`

- **Self-Extracting Binaries (`src/payload.zig`, `src/bytecode.zig`)**:
  `clozy build` compiles the program and writes its bytecode: protos,
  functions, constants, line tables (for the stack trace of an uncaught
  error, ADR 0021) and globals, with each instruction as the number of its
  handler in `vm.handlers`, so it runs on the stub of any platform. With
  `--with-compiler` it also writes the names the program defines and its
  libraries, for `load-file`. It compresses the bytecode with LZ4
  (`src/lz4.zig`; a payload under 2 KB stays as it is) and appends
  `[payload][u64 len][CLOZY_P4 or CLOZY_PL]` to `clozy-rt` (or `clozy` with
  `--with-compiler`). At startup, the binary decodes its own payload and
  runs the bytecode.
- **Runtime Code Loading (`load-file`)**: Supported under `clozy run` and
  `--with-compiler` via `Loader` (`src/main.zig`) and `expandLoaded`
  (`src/lang.zig`). The file is expanded in the same process and compiled
  into the machine of the running program, so it shares its globals, heap
  and threads. The forms of the libraries the program ran are left out
  except their definitions; a definition of a name the program has already
  is the program's, and a name the program defines in its own code gets a
  slot of the file's own.

## 6. Embedded Standard Library

Bundled into the compiler via `@embedFile` in `src/lang.zig` and
`src/expand.zig`:

- Core: `src/core.clj`
- Libraries: `babashka.fs` (`src/fs.clj`), `babashka.cli` (`src/cli.clj`),
  `clozy.io` (`src/io.clj`), `clozy.process` (`src/process.clj`),
  `clozy.signal` (`src/signal.clj`), `clojure.set` (`src/set.clj`),
  `clojure.string` (`src/string.clj`), `clojure.math` (`src/math.clj`),
  `clojure.edn` (`src/edn.clj`), `clojure.data.json` (`src/json.clj`),
  `clojure.test` (`src/test.clj`).

For the decisions behind this design, see [adr/](adr/README.md).
