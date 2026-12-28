# Lazy sequences only for infinite sources

Status: accepted

Sequence functions are eager (ADR 0018): they read a seqable value and give
a list. This is fast and simple, but `(range)`, `(repeat x)`,
`(iterate f x)` and `(cycle coll)` have no end, so they cannot be eager.

A lazy sequence exists only where the source is infinite. These make one:
`(range)`, `(repeat x)`, `(repeatedly f)`, `iterate`, `cycle`, and the macro
`lazy-seq`. Every other source stays eager. A function that gets a lazy
sequence cannot know that the input ends, so it gives a lazy sequence too:
`map`, `filter` and `remove`, `keep`, `mapcat`, `map-indexed`,
`keep-indexed`, `drop-while`, `take-nth`, `dedupe`, `distinct`, `interpose`,
`partition`, `partition-all`, `partition-by`, `reductions`, `concat` (when
one argument is lazy), `sequence` with a transducer, and `map` and
`interleave` when all the collections are lazy. A function whose result is
finite, such as `take` and `take-while`, gives a list. `nth`, `reduce` with
`reduced`, `some` and `zipmap` stop at the end of the shortest input.
`count`, `vec`, `last` and `sort` do not end on an infinite sequence, as in
Clojure. `apply` does not end either when its last argument is infinite,
also when the function takes `& rest`, which Clojure can do: a call of the
VM puts the arguments in the frame, so `apply` needs all of them first.

## Design

The lazy sequence is a pair of deftypes in `src/core.clj` that use the hooks
of ADR 0023. The only change in the VM is the entry for `seq?` in the
`hooked` table. A cons cell of the runtime needs a native seq as its rest,
so a lazy rest cannot be one.

- `LazySeq` holds a thunk. At the first read the thunk runs, and the
  instance keeps the seq that it gave. A thunk that throws can run again.
  `lazy-seq` makes one.
- `Cell` is an item with a lazy rest. `cons` with a lazy second argument
  gives a `Cell` (`%inst-cons`).
- Both implement `Seqable`, `Indexed`, `IEquiv`, `IHash`, `IPrint`,
  `IPersistentCollection` and `Sequential`, and the private protocol
  `%Lazy`. The `%inst-` functions call `%Lazy` for them, because the usual
  `(seq (-seq x))` would give the instance back to the hook.
- `%lazy?` finds them by their type, in the atom `%lazy-types`. Macros run
  before the types exist (ADR 0006), and the check then says no.
- One driver, `%lazy-sequence`, feeds a lazy input to a transducer one item
  at a time. The functions that are `sequence` calls are lazy through it.
- `take` does not call `next` after its last item, so it reads no more of a
  lazy sequence than it gives.

## Consequences

- The printer shows the items that are made, then `...`. It never runs a
  thunk, so `(prn (range))` prints `(...)` and does not end. `str` is the
  same.
- `seq?` and `list?` are true for a lazy sequence, through the `seq?` entry
  of the `hooked` table (ADR 0023). Another `Seqable` instance is not a seq.
- `for` is lazy when a collection is lazy. It is a macro that makes a `map`
  (or, with more bindings or modifiers, a `map` and a join) of functions
  that are already lazy. With a `:while`, `%for-bodies-while` walks the
  collection itself. A `:while` that fails ends the walk, and the later
  items are not read.
- `doall` and `dorun` do nothing, as before. Use `run!` or `doseq`.
- A function of core that a macro calls must not need the lazy types at
  compile time (see `%lazy?`).
