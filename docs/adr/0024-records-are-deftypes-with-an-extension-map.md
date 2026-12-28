# Records are deftypes with an extension map

Status: accepted

`defrecord` is a form of the expander (`deftypeForm` in `src/expand.zig`)
that makes a `deftype` with one more field after the fields of the program:
`__extmap`, a map of the keys that are not fields, or nil. No new runtime
object kind is needed, and the runtime code does not know records.

The map methods are the same for every record type. They are functions in
`src/core.clj` (`%record-extend!` and the functions that it uses) that read
a field by its position. `defrecord` emits
`(%record-extend! Type [:f0 ...])` after the protocols of its specs. It
gives the type `Seqable`, `Counted`, `ILookup`, `Associative`,
`IPersistentMap`, `IPersistentCollection`, `IEquiv`, `IHash`, `IPrint` and
the marker `IRecord` (ADR 0023). A protocol that the specs gave is kept.

## Consequences

- `->Name` takes the fields of the program. `map->Name` takes a map: the
  keys that are fields give the field values, the other keys go to
  `__extmap`.
- `(Name. a b)` and `(Name. a b meta ext)` are rewritten by `newForm`, which
  knows the number of fields of a record type (`Expander.records`). `meta`
  is dropped, because clozy has no metadata. `(new Name ...)` with another
  number of arguments is an `ArityMismatch`, as for a `deftype`.
- `assoc` of a field gives a record, and `assoc` of another key puts it in
  `__extmap`. `dissoc` of a field gives a plain map, as in Clojure.
- `=` is true for two records of the same type with equal fields and equal
  extension maps. A record is never equal to a map. The hash uses the items
  and the name of the type.
- A record prints as `#Name{:field value, ...}`.
- A record is a map for the runtime (ADR 0023), and the VM calls an instance
  with `ILookup` as `get`, so `(record :key)` works. Clojure does not allow
  this call.
- The type has at most 61 fields.
