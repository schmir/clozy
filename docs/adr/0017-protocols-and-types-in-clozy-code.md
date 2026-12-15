# Protocols, types and multimethods are mostly clozy code

Status: accepted

There are no JVM classes. `deftype` builds a type descriptor object
(`%make-type`: name, field keywords, mutable bitmask, inline
implementations, `toString`) and instances holding the descriptor and field
values. A protocol is a map with an `:impls` atom, and each protocol method
is a `defn` that looks up the implementation in a per-method atom keyed by
`(type x)` (`%proto-lookup` in `src/core.clj`), falling back to inline
implementations and `Object`. Multimethods and hierarchies live in
`src/core.clj` too; the runtime only provides the `multifn` object kind so
VM call dispatch can invoke it.

Implementing dispatch in Clozy keeps the runtime small and allows dispatch
to invoke user functions, which runtime builtins must not do (ADR 0003).

## Consequences

- `reify` caches one type descriptor per source site in a hoisted private
  atom when its protocols are global names and it captures at most 62 locals
  as fields; otherwise it constructs a fresh type per evaluation.
- Mutable field metadata (`^:volatile-mutable`, `^:unsynchronized-mutable`)
  is preserved by the reader only in `deftype` field vectors, up to 62
  fields.
- Built-in value kinds have type descriptors (`%builtin-type`), so
  `extend-type` and `extend-protocol` work on strings, vectors, maps, and
  other core types.
