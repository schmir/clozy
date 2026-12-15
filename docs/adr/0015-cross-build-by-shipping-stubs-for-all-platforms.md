# Cross-build by shipping the stubs of all platforms

Status: accepted

A release archive ships `share/clozy/PLATFORM/{clozy,clozy-rt}` for eight
platforms: Linux (static musl), macOS, FreeBSD, and OpenBSD, each on x86_64
and arm64 (`platforms` in `build.zig`). `install.sh` installs all platform
directories and links the host platform's `clozy` into `PREFIX/bin`.

`clozy build --target PLATFORM` reads the stub from the sibling platform
directory. Because packing only appends portable bytecode and a trailer to a
stub (ADR 0014), any `clozy` binary can produce executables for any platform
whose stub is installed. `--runtime PATH` accepts an arbitrary stub binary.

## Consequences

- All release platforms are 64-bit POSIX systems, matching the requirements
  of the VM and runtime (ADR 0001, ADR 0013).
- One release archive covers every target; because the binaries share much
  of their structure, `xz` compresses the multi-platform archive to only a
  little more than a single platform.
- `zig build dist` always compiles with `ReleaseSmall` and ignores
  `-Dtarget`.
