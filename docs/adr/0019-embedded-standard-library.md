# The standard library is embedded in the compiler as source

Status: accepted

`core.clj` and the libraries `babashka.fs`, `babashka.cli`, `clozy.io`,
`clozy.process`, `clozy.signal`, `clojure.set`, `clojure.string`,
`clojure.math`, `clojure.edn`, `clojure.data.json`, and `clojure.test` live
as Clozy source files in `src/`, embedded via `@embedFile` (`src/lang.zig`
and `embedded_namespaces` in `src/expand.zig`). They are expanded and pruned
alongside user code (ADR 0009), with `core.clj` pre-expanded at build time
(ADR 0010).

Embedding libraries as source rather than precompiled modules lets
whole-program pruning strip unused definitions across library boundaries so
every program pays only for what it uses.

## Consequences

- An embedded namespace takes precedence over a file of the same name in a
  source root.
- `babashka.fs` and `babashka.cli` follow the Babashka APIs with documented
  differences (paths are strings, no Java objects, no metadata), so many
  Babashka scripts run unchanged.
- `clozy.io` registers hooks so `slurp` and `spit` work with its readers and
  writers.
- Performance-critical or low-level work (JSON, the EDN reader, formatting,
  sorting) lives in internal `%`-prefixed builtins, and the Clozy library is
  a thin wrapper.
