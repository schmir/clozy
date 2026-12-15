# A packed program is the stub with a compressed payload at the end

Status: accepted

`clozy build` emits a standalone executable by concatenating a prebuilt
stub, a payload, and a 16-byte trailer `[u64 length][8-byte magic]`
(`src/payload.zig`). At startup, the executable reads the trailer from its
own binary.

The payload is compiled VM bytecode (`src/bytecode.zig`, magic `CLZYBC03`):
protos with their instructions and try tables, function metadata, an
offset-indexed constants table decoded lazily on first `op_loadk`, and
globals with their names and `defn` indices materialized lazily on first
read, and the line tables of the protos for a stack trace (ADR 0021). Each
instruction stores its handler index in `vm.handlers` rather than a native
function pointer, so bytecode built on one platform runs on the stub of any
64-bit target (ADR 0015).

Payloads of 2 KB or larger are compressed as an LZ4 block (`src/lz4.zig`,
trailer magic `CLOZY_P4`) prefixed with the uncompressed length and a Wyhash
checksum, provided compression shrinks the payload. Smaller or
incompressible payloads are stored uncompressed (`CLOZY_PL`, no checksum) to
skip decompression at startup.

Appending to a prebuilt stub requires no linker or C toolchain on the user's
machine and works identically for cross-builds. LZ4 shrinks bytecode to
roughly a third of its uncompressed size while decoding fast enough to keep
startup latency low and the stub decoder small.

## Considered options

- **Deflate/zlib compression.** Produces slightly smaller payloads (~15–20%
  smaller than LZ4), but decompression takes roughly 6–7x longer at startup
  and adds a larger decoder to `clozy-rt`.

## Consequences

- `clozy-rt` contains only the VM, runtime, and bytecode loader—no reader,
  expander, code generator, or macro runner. A packed program cannot call
  `load-file` unless built with `--with-compiler`, which uses `clozy` itself
  as the stub and includes the program's own definition names and loaded
  library list in the bytecode (ADR 0016).
- Any change to `vm.handlers` or the bytecode encoding breaks binary
  compatibility between stubs and bytecode; the bytecode magic must be
  bumped alongside such changes. Because every packed executable carries its
  own stub, a stub never needs to decode older formats.
- The loader validates bytecode structure, not every instruction operand
  (registers, jump targets, constant indices), so a corrupted or forged
  bytecode payload can still crash the VM (ADR 0001).
- `clozy` checks for an appended payload on every startup so
  `--with-compiler` binaries execute their embedded program automatically.
