# Macros run in the VM at compile time

Status: accepted

A macro is an ordinary Clozy function; the compiler has no separate
interpreter. `src/ct.zig` (`Runner`) keeps a VM `Machine` (`src/vmrun.zig`)
loaded with the core library and compiled macro functions—core macros are
pre-compiled at build time (ADR 0010), and user macros are compiled lazily
on their first use.

To expand a macro call, the compiler encodes the argument forms into runtime
values using `src/formcodec.zig` (sharing the tagged byte format of host
calls, ADR 0012), invokes the macro synchronously on the active stack with
`vm.callSync`, and decodes the returned value back into a `Form`. Because
`callSync` runs in place on the calling thread's stack, `load-file`
(ADR 0016) can expand macros while a program is running.

Running macros on the same code generator and runtime as user programs gives
macros the full language with identical semantics. While a macro executes,
`vmhost.live` is set to `false`: output goes to standard error (for
debugging), standard input is empty, and the clock advances only for
`sleep`.

## Consequences

- A macro sees the core library and other macros, not ordinary functions of
  the program or of the namespace that defines it. Libraries such as
  `clojure.test` expand their macros into calls to public functions.
- While expanding `core.clj` itself (when building the core snapshot, ADR
  0010), macros see the core functions defined before the use. The macro
  machine takes the new forms at each use, and compiles only those.
- Macros receive `&form` and `&env` (locals map to `nil`) and can query the
  compiler via `(%compiler query arg)` for `resolve`, `macro`, and `ns`,
  since Clozy has no vars or `*ns*` (ADR 0007).
- Macros see the compiler's environment (`getenv`, `os/environ`), allowing
  compile-time values to be baked into a program.
- A macro must return code or plain data; returning a non-code value such as
  a function fails with `BadMacroResult`.
- Macro expansion depth is limited to 1,000 (`max_expansion_depth` in
  `src/expand.zig`).
