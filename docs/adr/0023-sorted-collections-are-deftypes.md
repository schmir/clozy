# Deftypes can be sequences, and sorted collections are deftypes

Status: accepted

`sorted-map` and `sorted-set` (and the `-by` forms, which take a comparator)
are `deftype`s in `src/core.clj`: `PersistentTreeMap` and
`PersistentTreeSet`. They keep their keys, and the values of a map, in
sorted vectors and find a key with a binary search. A change copies the
vectors, so it takes time linear in the size. A comparator is a user
function, and a runtime builtin must not call one (ADR 0003), so the
collections cannot be a native kind.

The core functions are builtins (ADR 0011), and they do not look at the
protocols of a `deftype` (ADR 0017). To let them work on a sorted
collection:

- The public protocol `Seqable` (method `-seq`) says that a type is a
  sequence. `extend` stores the `-seq` method in the type descriptor (word
  5, `%set-seqable!`), so the VM tests for the protocol without a lookup.
- The types also implement the internal protocol `%Coll`: count, get, assoc,
  dissoc and so on.
- `src/vm.zig` has a list of builtins (`hooked`). When an argument of a call
  is a fitting instance, the VM calls the core function `%inst-NAME` with
  the same arguments instead of the builtin. There are two classes:
  - `seq`, `first`, `rest`, `next`, `empty?`, `vec`, `set` and `cons` (its
    second argument) take any instance of a type that implements `Seqable`.
    `apply` with such an instance as its last argument calls `%inst-apply`,
    which gives `apply` the `seq` of the instance.
  - `get`, `assoc`, `dissoc`, `conj`, `count`, `keys` and the others, and
    `=`, need a sorted collection, which the VM finds by the name of the
    type (`PersistentTreeMap` or `PersistentTreeSet`). Calling such an
    instance as a function is `get`.

  The check is in the three places that call a builtin, and it costs one
  table lookup for a builtin that is not in the list.

- The printer of the runtime (`src/rt/ops.zig`) prints the two types as a
  map and a set, also inside other collections.
- The pruner (`src/lang.zig`) finds core functions by the names in the
  forms. No form names `%inst-NAME`, so it keeps them all when a live form
  makes an instance (it names `%new-instance`).

## Consequences

- An instance of a `deftype` without `Seqable` goes to the builtin as
  before.
- `Seqable` gives a type the functions that read a sequence. It does not
  give `count`, `get` or `nth`.
- Zig code that works on collections (`ops.equal`, the printer for nested
  values, `hash`) does not know the types. A sorted collection inside a hash
  map or set is equal only to itself, and it has no hash.
- `reduced?` looks at built-in maps only, because `contains?` on a sorted
  map compares the key with its keys.
- A hooked builtin that is called with a sorted collection runs a core
  function, so it can wait or collect. That is safe: it is a normal call.
