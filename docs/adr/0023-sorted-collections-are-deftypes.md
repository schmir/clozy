# Builtins hand over to deftypes, and sorted collections are deftypes

Status: accepted

`sorted-map` and `sorted-set` (and the `-by` forms, which take a comparator)
are `deftype`s in `src/core.clj`: `PersistentTreeMap` and
`PersistentTreeSet`. They keep their keys, and the values of a map, in a
weight-balanced tree (as in Data.Map of Haskell, written in clozy), so a
lookup and a change take logarithmic time. `subseq` and `rsubseq` walk only
the part of the tree that is inside the bounds. A comparator is a user
function, and a runtime builtin must not call one (ADR 0003), so the
collections cannot be a native kind.

The core functions are builtins (ADR 0011), and they do not look at the
protocols of a `deftype` (ADR 0017). To let them work on a sorted
collection:

- There are public protocols for the builtins. A type implements one with
  `deftype`, `reify` or `extend`:

  | Protocol                | Methods                 | Builtins                                        |
  | ----------------------- | ----------------------- | ----------------------------------------------- |
  | `Seqable`               | `-seq`                  | `seq first rest next empty? vec set cons apply` |
  | `Counted`               | `-count`                | `count empty?`                                  |
  | `ILookup`               | `-lookup -contains-key` | `get contains?`, calling the instance           |
  | `Associative`           | `-assoc`                | `assoc`                                         |
  | `IPersistentMap`        | `-dissoc`               | `map? dissoc keys vals =`                       |
  | `IPersistentCollection` | `-conj -empty`          | `conj empty`                                    |
  | `IPersistentSet`        | `-disjoin`              | `set? disj =`                                   |
  | `Indexed`               | `-nth`                  | `nth`                                           |
  | `IDeref`                | `-deref`                | `deref`                                         |
  | `Comparable`            | `-compare`              | `compare` and what uses it                      |
  | `IEquiv`                | `-equiv`                | `=`, also in maps, sets and `distinct`          |
  | `IHash`                 | `-hash`                 | `hash`, also for map keys and set members       |
  | `IPrint`                | `-print`                | the printer, also inside collections            |
  | `IFn`                   | `-invoke`               | calling the instance, `ifn?`                    |

`extend` and `reify` record the protocols of a type as bits in word 5 of the
type descriptor (`%flag-type!`), in the order of `%flagged` in
`src/core.clj`. The VM tests a bit without a lookup.

- `src/vm.zig` has a list of builtins (`hooked`), each with the protocols
  that can take it over. When the first argument of a call (for `=` any
  argument, for `cons` the second) is an instance of a type with one of
  these protocols, the VM calls the core function `%inst-NAME` with the same
  arguments instead of the builtin. `apply` with a `Seqable` instance as its
  last argument calls `%inst-apply`, which gives `apply` the `seq` of the
  instance. The check is in the three places that call a builtin, and it
  costs one table lookup for a builtin that is not in the list.

- The printer of the runtime (`src/rt/ops.zig`) prints the two sorted types
  (they have the `tree` bit of the type) as a map and a set, also inside
  other collections. Another type with `IPersistentMap` or `IPersistentSet`
  is printed as the map or set that `%inst-plain` makes from it (see below).
- The pruner (`src/lang.zig`) finds core functions by the names in the
  forms. No form names `%inst-NAME`, so it keeps them all when a live form
  makes an instance (it names `%new-instance`).

## Consequences

- An instance of a `deftype` without `Seqable` goes to the builtin as
  before.
- A protocol gives only the builtins of its row. A type that implements
  `Seqable` has no `get` or `nth`, and a type with `IPersistentMap` needs
  `Seqable`, `Counted` and `ILookup` for `=` and for `keys`.
- The `tree` bit is set by the marker protocol `%Tree` of `core.clj`, which
  only the two sorted types implement. A user type with the same name does
  not get it. The bits are defined in `src/rt/layout.zig`, and `src/vm.zig`
  and `src/rt/ops.zig` use them from there.
- `ops.equal` and `ops.hash` know the two sorted types by the `tree` bit of
  the type descriptor, like the printer, and walk their tree (no comparator
  is needed). A node is the vector `[key value left right size]`, and the
  empty tree is nil. A sorted map or set is equal to a hash map or set with
  the same items and has the same hash. So it works as a map key, a set
  member, and in `distinct`, `frequencies` and `contains?`.
- Another type with `IPersistentMap` or `IPersistentSet` is read by calling
  program code from the runtime (this changes the rule of ADR 0003, see
  there). `ops.equal`, `ops.hash` and the printer call `ops.plain_hook`,
  which the VM sets to `plainOfInstance`. That function runs the core
  function `%inst-plain` with `vm.callSync` and gives a built-in map or set
  with the items of the instance (it uses `-seq`). The runtime then goes on
  with that value, so a nested instance is converted when it is met. So such
  an instance is equal to a map or set with the same items, prints as one,
  has its hash, and works as a map key, a set member, and in `distinct`. The
  collector can run in the call. The runtime code that called holds objects
  in Zig variables that no register keeps alive, so `heap.native_scan` is
  more than 0 during the call, and the collector also reads the native stack
  (see ADR 0003). The arguments of the builtin stay below the frame of the
  call (`vm.builtin_end`). A throw in the call goes on as a throw of the
  builtin. A call that waits is an error. Printing or comparing such an
  instance while no program runs is an error.
- `reduced?` looks at built-in maps only, because `contains?` on a sorted
  map compares the key with its keys.
- A hooked builtin that is called with a sorted collection runs a core
  function, so it can wait or collect. That is safe: it is a normal call.
