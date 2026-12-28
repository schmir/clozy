# Architecture decision records

Each file records one decision that shapes Clozy, why it was made, and what
follows from it. For a system overview, see
[../architecture.md](../architecture.md).

| ADR                                                             | Decision                                                       |
| --------------------------------------------------------------- | -------------------------------------------------------------- |
| [0001](0001-register-vm-with-in-process-runtime.md)             | Register VM in Zig with an in-process runtime                  |
| [0002](0002-tagged-64-bit-values.md)                            | Values are tagged 64-bit words                                 |
| [0003](0003-non-moving-mark-sweep-collector-at-safe-points.md)  | A non-moving mark-and-sweep collector at safe points           |
| [0004](0004-cooperative-green-threads.md)                       | Cooperative green threads on one OS thread                     |
| [0005](0005-table-driven-exceptions.md)                         | Table-driven exceptions with setjmp/longjmp from the runtime   |
| [0006](0006-macros-run-in-the-vm-at-compile-time.md)            | Macros run in the VM at compile time                           |
| [0007](0007-expander-lowers-to-a-small-core-language.md)        | The expander lowers everything to a small core language        |
| [0008](0008-hygiene-by-renaming.md)                             | Hygiene by renaming, not by namespaced symbols                 |
| [0009](0009-whole-program-compilation-with-core-in-front.md)    | Whole-program compilation with the core library in front       |
| [0010](0010-core-library-expanded-at-build-time.md)             | The core library is expanded when clozy is built               |
| [0011](0011-builtins-are-a-numbered-table.md)                   | Runtime builtins are a numbered table that the compiler shares |
| [0012](0012-host-calls-use-one-byte-protocol.md)                | Host operations go through one host_call with a byte protocol  |
| [0013](0013-small-stub-without-std-io.md)                       | clozy and its runtime stub do not use std.Io                   |
| [0014](0014-packed-executable-is-stub-plus-trailer.md)          | A packed program is the stub with a compressed payload         |
| [0015](0015-cross-build-by-shipping-stubs-for-all-platforms.md) | Cross-build by shipping the stubs of all platforms             |
| [0016](0016-load-file-compiles-into-running-machine.md)         | load-file compiles into the running VM machine                 |
| [0017](0017-protocols-and-types-in-clozy-code.md)               | Protocols, types and multimethods are mostly clozy code        |
| [0018](0018-language-simplifications.md)                        | Deliberate differences from Clojure                            |
| [0019](0019-embedded-standard-library.md)                       | The standard library is embedded in the compiler as source     |
| [0020](0020-tests-run-the-real-binary.md)                       | Most tests run the built binary with prysk                     |
| [0021](0021-stack-trace-from-line-tables.md)                    | An uncaught error prints a stack trace from line tables        |
| [0022](0022-regular-expressions-with-a-linear-time-engine.md)   | Regular expressions use a linear-time engine from a library    |
| [0023](0023-sorted-collections-are-deftypes.md)                 | Deftypes can be sequences, and sorted collections are deftypes |
| [0024](0024-records-are-deftypes-with-an-extension-map.md)      | Records are deftypes with an extension map                     |
| [0025](0025-lazy-sequences-only-for-infinite-sources.md)        | Lazy sequences only for infinite sources                       |
