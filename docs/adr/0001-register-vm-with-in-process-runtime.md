# Register VM in Zig with an in-process runtime

Status: accepted

Clozy compiles its core language (ADR 0007) to bytecode for a register VM
written in Zig, running in the same process as the runtime in `src/rt/`. The
implementation lives in `src/vm.zig` (VM and instruction handlers),
`src/vmgen.zig` (code generator), `src/vmrun.zig` (machines),
`src/vmhost.zig` (host interface), `src/bytecode.zig` (portable bytecode
format), and `src/ct.zig` (compile-time macro runner).

## Design

- **Values** are tagged 64-bit words (ADR 0002).
- **Linear memory** is one 4 GB region reserved by `src/vmhost.zig`. The
  runtime (`src/rt/memory.zig`) addresses both heap objects and thread
  stacks with 32-bit offsets into that region.
- **Instructions** are 16-byte `Ins` structs containing a handler pointer
  and operands. Each handler ends with `@call(.always_tail, ...)` to the
  next instruction, so dispatch is a single indirect jump. This compiles to
  a real tail call across all eight release platforms (ADR 0015) in both
  ReleaseFast and ReleaseSmall.
- **Slow paths** (non-integer operands, overflow, multi-arity dispatch,
  callable collections, lazy constant decoding) are separate handlers
  reached by a tail call through `vm.slow`. Keeping calls out of fast
  handlers lets LLVM omit stack frames for them.
- **Frames** live on each green thread's stack in linear memory, which the
  collector scans (ADR 0003). Each frame has three header words below
  register 0: return instruction pointer, caller frame pointer, and closure.
  The collector ignores host pointers because they do not point into the
  heap.
- **Function objects** store a `FnInfo` index in word 1 (or `native_flag`
  and a builtin index for a builtin used as a value, ADR 0011). A `FnInfo`
  holds one proto per fixed arity (up to 20) and an optional rest proto.
- **Builtins** receive a window of VM registers directly as their frame; no
  arguments are copied.
- **Constants** (literals and quoted data) are built once in the machine's
  constants table. In packed bytecode, constants are decoded lazily on the
  first `op_loadk` (ADR 0014).
- **The code generator** (`src/vmgen.zig`) compiles pruned core forms (ADR
  0009): it allocates registers like a stack, calls uniquely-defined
  top-level `defn`s directly by arity, moves loop tests to the bottom,
  orders `recur` moves so temporaries are only needed for cycles, and emits
  immediate operands and compare-and-jump instructions.

## Considered options

- **Compile to WebAssembly and run in an embedded interpreter (e.g.,
  wasm3).** A generic wasm interpreter executes many instructions per Clozy
  operation for tag checks, overflow checks, shadow-stack spills, and stack
  switching. A Clozy-specific VM handles each in one instruction or none.
- **Embed or fork the Lua VM.** Coroutines and `pcall` fit, but Clozy values
  would have to fit Lua's 16-byte value representation without 63-bit tagged
  integers, and the collections would have to be rewritten for Lua's
  collector. Maintaining a modified fork costs nearly as much as owning a
  small VM.
- **A custom register VM in Zig (chosen).** Keeps `src/rt/` and tagged
  64-bit values directly, integrates cleanly with safe-point GC, green
  threads, and zero-cost `try` tables, and stays compact in the runtime
  stub.

## Consequences

- Programs require a 64-bit POSIX system for the 4 GB linear-memory
  reservation and direct libc host layer (ADR 0013, ADR 0015).
- `src/rt/` uses 32-bit offsets (`src/rt/memory.zig`, mark stack), so the
  linear-memory region is capped at 4 GB (heap limit defaults to 1 GB, max 3
  GB; ADR 0003).
- The runtime keeps its heap and scheduler in process globals, so all VM
  machines in one process (the program and compile-time macro runners) share
  one heap. Every machine registers its constants and globals as GC roots.
- Reading a global that nothing has defined throws `UndefinedGlobal`.
- Packed programs carry compiled bytecode (ADR 0014), so `clozy-rt` needs no
  reader, expander, or code generator.
- The generator and VM must agree on `vm.handlers` and operand layouts. The
  bytecode loader validates structure, not every operand (registers, jump
  targets, constant indices), so a bytecode verifier remains future work;
  source-line tracebacks for VM frames are also not yet implemented.
