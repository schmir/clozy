# Host operations go through one host_call with a byte protocol

Status: accepted

Filesystem access, environment variables, process spawning, signal handling,
and terminal queries live on the host side in `src/os.zig`. The runtime
reaches them through a single extern function, `host_call(op, ptr, len)`
(`src/vmhost.zig`). Arguments are serialized as tagged bytes (`Tag` in
`src/rt/hostops.zig`, `src/rt/hostcall.zig`), decoded by the host into a
small value tree (`src/hostvalue.zig`), executed, and returned as a
serialized reply that the runtime fetches via `host_reply`. A failure reply
becomes a runtime error map with `:path` when applicable.

Routing all host operations through one call and one shared operation table
(`hostops.list`) keeps the boundary between `src/rt/` and the host minimal:
adding an OS operation requires no new extern function.

## Consequences

- Strings of 4,096 bytes or more travel from runtime to host as a zero-copy
  reference into linear memory (`Tag.string_ref`), and a reply consisting of
  a single string is written directly into the final heap string object.
  Large `slurp` and `spit` operations avoid extra copies. `%load-module`
  never uses `string_ref` because the compiler decodes its request with
  `src/formcodec.zig`.
- File operations are blocking host calls. Only stdin, stdout, stderr,
  pipes, and signals cooperate with the green-thread scheduler (ADR 0004).
- The same tagged byte format marshals forms between the compiler and
  compile-time macros (`src/formcodec.zig`, ADR 0006).
