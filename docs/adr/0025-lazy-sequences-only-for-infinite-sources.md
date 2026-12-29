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
Clojure. `apply` with an infinite last argument works for a function of the
program that has a rest parameter (see Design). It does not end for a
builtin, which needs all the items, and a function with fixed arities only
gives `ArityMismatch`.

## Design

The lazy sequence is a pair of deftypes in `src/core.clj` that use the hooks
of ADR 0023. The changes in the VM are the entry for `seq?` in the `hooked`
table and two functions of the prelude for `apply` (below). A cons cell of
the runtime needs a native seq as its rest, so a lazy rest cannot be one.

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

### apply

A call puts its arguments in a frame of fixed size, so `apply` cannot spread
an infinite sequence. A rest parameter can be any seq, and not only a list.
`%inst-apply` (`%apply-lazy`) reads at most as many items as the function
can take before its rest parameter, and one more (as Clojure does). If the
sequence ends before that, it is an ordinary call. If not, the function has
to take the rest parameter, and gets the unread part of the lazy sequence
there.

- `(%fn-arity f)` gives the highest fixed arity and the number of arguments
  before the rest parameter of a function of the program, or nil for any
  other value, which needs all the items.
- `(%call-rest f args rest)` calls `f` with the items of `args`, and `rest`
  as the rest parameter (`CallSite.rest`). They are functions of the
  prelude, and not builtins, because they call a function of the program
  (ADR 0003).
- The call of the function is not a tail call out of `%apply-lazy`, so a
  recursion that goes through `apply` with a lazy sequence uses more stack
  than one with a list, and ends sooner (about 5000 levels).
- `concat` takes a lazy list of collections, so `(apply concat (repeat c))`
  works. `map` and `interleave` do not, for a lazy list of collections.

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
