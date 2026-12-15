# clozy and its runtime stub do not use std.Io

Status: accepted

`clozy-rt` (`src/runtime_main.zig`) is copied into every packed executable,
so its binary size directly determines the baseline size of every built
program. In release builds it is compiled `ReleaseSmall`, stripped, without
unwind tables, and single-threaded, keeping the stub around 240 KB on macOS.

The largest size and startup savings come from avoiding Zig's `std.Io`:
`std.Io.Threaded` pulls roughly 70 KB of code and about 70 extra system
library imports (sockets, threads, child processes) into the binary. On
macOS, each dyld symbol import costs roughly 3 µs at startup, adding
noticeable latency to `clozy run`, `clozy build`, and programs packed with
`--with-compiler`.

Both `clozy-rt` (`src/runtime_main.zig`) and `clozy` (`src/main.zig`)
therefore take `std.process.Init.Minimal` and perform their few needed
system calls directly against libc in `src/sys.zig`. In release builds, both
also install a short custom panic handler and set
`std_options_debug_io = std.Io.failing` so standard-library debug paths do
not pull `Io.Threaded` back in. Debug builds of `clozy` keep standard stack
traces.

## Considered options

- `lto = .full` increased stub size rather than reducing it.
- Providing a custom `std.Io` vtable with only the needed operations still
  retained the rest of the interface machinery.

## Consequences

- `clozy build` compiles the program before packing it, so compile errors
  are reported by `clozy`, not by the stub.
- Production code in `clozy` and `clozy-rt` must not call `std.Io`,
  `std.debug.print`, or `std.process.fatal` outside of tests: they either
  pull `Io.Threaded` back in or produce no output in release builds. Use
  `src/sys.zig` instead.
- A panic in a release build prints its message without a stack trace.
- `os/exe` resolves the running executable per platform (`/proc/self/exe`,
  `_NSGetExecutablePath`, `sysctl`, or a `PATH` search).
