# Changelog

All notable changes to clozy are in this file.

## Unreleased

- Replace the built-in `string/` namespace with the embedded
  `clojure.string` library (`src/string.clj`, ADR 0019). Require it with
  `(:require [clojure.string :as str])` like the other bundled libraries.
  Direct `clojure.string/...` calls, `::str/kw`, `resolve`, and compile-time
  `:refer` checks now work as in Clojure, and `string` is no longer a
  reserved namespace. `glob-match?`, `display-width`, and `slice-width`
  remain in `clojure.string`.
- Make `user` and `clojure.core` normal prefixed namespaces (`user/name`,
  `clojure.core/name`). Every namespace uses `ns/name` now. Definitions in
  `user` no longer shadow `clojure.core` functions or macros, `def-` and
  `defn-` in `user` are private to other namespaces, and `user` checks
  `UsedBeforeDefinition` like every other namespace. Type, record, and
  stack-trace names include their namespace prefix (`user/Point`,
  `clojure.core/inc`), `resolve` returns `'clojure.core/name` for core
  definitions, and locals named after core functions are no longer renamed
  in the output. `(ns clojure.core)` is now rejected with `BadNs`.
- Return `'user/name` keys from `load-file` for files in `user` (instead of
  unqualified `'name`), and let `:forms` start with an `ns` form to set the
  namespace and require libraries (including files on disk) for `:forms` and
  the loaded file.
- Reject the use of a name before its definition in every namespace,
  including `user`. As in Clojure, a function must be defined, or declared
  with `declare`, before another function uses it. If a namespace defines a
  name that one of its earlier forms used, the compile error is
  `UsedBeforeDefinition`. This holds for a file that `load-file` or
  `require` loads too.
- Fix a file with two `ns` forms where the second requires the first. It
  failed with `ImportCycle`. So did a later require of the last namespace of
  a library file.
- Fix a macro that is used in another namespace, or where a local has the
  name of a global. A definition of `map` or `apply` in the namespace, or a
  local function called `reset!` in `letfn`, hid the function that the macro
  wrote (`for`, `letfn`, `defmacro` and the macros of the program). A
  syntax-quote now writes `clojure.core/map` for a core name, as Clojure
  does, so ``(= `first 'first)`` is false. A local that has the name of a
  global gets another name in the output, so a stack trace can show
  `first__12`.
- Fix `(:require [clojure.string :refer :all])` and `(:use clojure.string)`.
  They imported no names.
- Fix a local called `set`, `throw` or `recur`. It hid the function or the
  form that the expander wrote for `` `#{~@xs} ``, for an unsupported form
  such as `#'x`, and for `recur`.
- Fix map destructuring. A key expression, as in `{x (-> :a)}`, is now
  expanded, so it can use a macro or a global of the namespace. A qualified
  name in `:keys`, `:strs` or `:syms` binds its name part, so
  `:keys [foo/bar]` binds `bar`.
- Fix `loop` with a destructuring pattern. A later value now sees the names
  of an earlier pattern, as in `(loop [[a b] [1 2] c (+ a b)] c)`. The loop
  expands as the `loop` macro of Clojure does.
- Fix a top-level `do`, or a macro expansion, that defines a macro. The
  other forms in it were lost.
- Fix `wait-fd` with a bad argument. A caught error left the thread waiting,
  so a later `take!` could return too early. A number that does not fit in a
  C int now raises `:TypeMismatch`, where it crashed.
- Fix `apply` called through a value, as in
  `((identity apply) + 1 (sorted-set 2 3))`. The function was lost when the
  last argument was a `sorted-set` or another `Seqable` instance.
- Fix `os/kill` with a pid or a signal that is too big for a C int. It
  crashed. It now raises `:TypeMismatch`.
- Fix `format` with a width or a precision that is too big for a number. It
  crashed. It now raises `:Overflow`.
- Fix `set-gc-threshold` with a negative number. It crashed. It now raises
  `:TypeMismatch`.
- A local with the name of a core form, such as `let`, `if` or `fn`, no
  longer hides the form in destructuring and in macros like `when`. As in
  Clojure, a local called `if`, `do`, `quote`, `def`, `try`, `new`, `set!`,
  `var` or `recur` cannot be called. A local called `let`, `loop` or `fn`
  can be called, unless the arguments look like those of the form.
- Fix `OutOfMemory` in a loop that calls a local function, a global that is
  not a `defn`, a function with a rest parameter, or `read-line`. The loop
  did not give the collector a chance to run.
- Fix `reduce`, `transduce` and `into` on a lazy sequence. They read one
  more element after the reduction had stopped.
- Fix `sort` with a comparator that returns a float. It treated a float as
  true, so the order was wrong.
- Fix a syntax-quoted list whose only items are empty splices, as in
  `` `(~@xs) ``. It was nil and is now an empty list.
- Fix a keyword or symbol that is called indirectly, as in `(map :a xs)`. It
  now looks up in a `sorted-map` or an `ILookup` instance, as `(:a x)` does.
  Before, it gave nil.
- Fix the order of the args of `recur`. An arg with a side effect now runs
  before the args to its right.
- Fix `recur` in a `let` that shadows a name used in the loop test. The loop
  ended too early or ran too long.
- Fix `format` and `string/join` when a print method or `toString` calls
  `format` or `string/join`. The outer call lost its text.
- Fix a crash in `sort` when a `-compare` method runs the collector. The
  collector now keeps the objects that native code holds by host address.

## 0.1.0 - 2026-12-29

- A map pattern takes the key-value pairs of a seq as a map, so
  `(fn [& {:keys [a]}] a)` works. A seq with one item is the map itself, as
  in Clojure 1.11. `{:as m}` on a rest parameter gives the map.
- Add lazy sequences for infinite sources: `(range)`, `(repeat x)`,
  `(repeatedly f)`, `iterate`, `cycle` and the macro `lazy-seq`. `map`,
  `filter`, `concat`, `partition`, `reductions` and the other sequence
  functions give a lazy sequence when they read one. `take` and `take-while`
  give a list. `for` is lazy when a collection is lazy. `apply` with an
  infinite last argument gives the lazy rest to a function that has a rest
  parameter, as in `(apply concat (repeat [1 2]))`. All other sequences stay
  eager. See ADR 0025.
- `int` and `long` give the code point of a string of one character, such as
  `(int "é")`. Other strings raise `:TypeMismatch`.
- Add `char`. `(char 233)` is the string `"é"`, the reverse of `int`. A
  number that is not a code point raises `:TypeMismatch`.
- Add `defrecord`, `record?`, `->Name` and `map->Name`. A record acts as a
  map of its fields, with extra keys, and `=` uses the type and the values.
  clozy keeps no metadata, so the metadata argument of
  `(Name. a b meta ext)` is ignored.

## 0.1.0-rc2 - 2026-12-28

- clozy.process: add `start` and `collect`, the two steps of `capture`.
  `start` gives the pid before the program ends, so a caller can pass a
  signal on to it.
- Add the protocol `IFn` with the method `-invoke` (0 to 4 arguments). An
  instance of a type that implements it can be called as a function, and
  `ifn?` is true for it. It takes priority over `ILookup`.
- The printer has one rule for an instance. `str`, `print`, `println` and
  `format` use `-print`, else `toString`, else `#<Name>`, also inside
  collections. `pr-str` and `prn` use `-print`, else `#<Name>`. Before, a
  type with `toString` used it only at the top level, and a type with both
  used `toString` for `str` but `-print` inside a collection.
- Add the protocol `IPrint` with the method `-print`. The printer calls it
  for an instance of a type that implements it, also inside collections, and
  writes the string that it gives. The method gets true for `pr-str` and
  `prn`, and false for `str`, `print` and `println`.
- Add the protocols `IEquiv` (`-equiv`) and `IHash` (`-hash`). `=` and
  `hash` call them, so a type that implements them is equal by content and
  works as a map key, a set member, and in `distinct` and `frequencies`.
- Add the protocol `Comparable` with the method `-compare`. `compare` of a
  type that implements it calls the method, so `sort`, `sort-by` and the
  sorted collections take the type. The first argument of `compare` decides.
- Add the protocol `Reversible` with the method `-rseq`. `rseq` and
  `reversible?` work with a type that implements it. `reversible?` is now
  true for the sorted collections.
- `coll?`, `seqable?`, `counted?`, `associative?`, `indexed?` and `ifn?` are
  true for a type that implements `IPersistentCollection`, `Seqable`,
  `Counted`, `Associative`, `Indexed` or `ILookup`. The new marker protocol
  `Sequential` makes `sequential?` true for a type.
- `count`, `keys`, `vals` and `string/join` take a type that has only
  `Seqable`. `conj` of a map takes a map type, also a sorted map, so `merge`
  does too. Before, they raised `TypeMismatch`.
- `reduce`, `map`, `filter`, `mapv`, `filterv`, `some` and `every?` read a
  vector by index. They are 30 to 50 percent faster on a vector.
- `=` compares collections that hold sorted maps and sets, or other map and
  set types that implement the protocols, by content. A sorted map or set is
  equal to the hash map or set with the same items and has the same hash, so
  it works as a map key and a set member. Before, such an item was equal
  only to itself.
- A type with `IPersistentMap` or `IPersistentSet` prints as a map or a set,
  and has the hash of the map or set with the same items. So it works as a
  map key and a set member. For this the runtime calls `-seq` of the type.
- clojure.test: add `test-var`, `test-vars`, `run-test-var` and
  `run-test-vars`. They take the function that `deftest` defines. `report`
  also gets `:begin-test-var` and `:end-test-var`.
- The error of `require` with a namespace that is not quoted, or with a
  wrong option, says what is wrong. Before, it was only `BadNs`.
- `shuffle` takes any `Seqable` type.
- Add the protocols `Seqable`, `Counted`, `ILookup`, `Associative`,
  `IPersistentMap`, `IPersistentCollection`, `IPersistentSet`, `Indexed` and
  `IDeref`. A `deftype` or `reify` that implements one works with the
  builtins of the protocol (`seq`, `count`, `get`, `assoc`, `conj`, `nth`,
  `deref` and others), and so with the functions that use them, such as
  `map`, `reduce` and `sort`. See `REFERENCE.md`.
- Add `sorted-map`, `sorted-set`, `sorted-map-by`, `sorted-set-by` and
  `sorted?`. They are `deftype`s in the core library. `get`, `assoc`, `seq`,
  `count`, `conj`, `=` and the other core functions work on them, and `rseq`
  gives them in reverse. They are balanced trees, so a change takes
  logarithmic time. `subseq` and `rsubseq` give the items inside bounds.
  `update-vals` keeps a sorted map sorted.
- A macro can call the functions and the constant data that the program
  defines before the macro is used. Before, it raised `UndefinedGlobal`.
- clojure.math: add `sin`, `exp`, `log` and `pow`. They add about 12 KB to
  the runtime on Linux.
- clojure.test: add `thrown-with-msg?`, `deftest-` and `with-test`. `report`
  is a multimethod, as in Clojure.
- Output of a macro at compile time (`prn`, `println`) goes to standard
  error. Before, it was dropped.

## 0.1.0-rc1 - 2026-12-15

- A compiler for a Clojure-like language that runs programs on a register VM
  with tail-call threaded dispatch.
- `clozy build` packs a program into one standalone executable. It can build
  for other platforms (`--target`) and can include the compiler
  (`--with-compiler`) so that the program can use `load-file`.
- A read-eval-print loop (`clozy` with no file), `-e` to evaluate
  expressions, and `#!/usr/bin/env clozy` scripts.
- `*command-line-args*` for the arguments after the file.
- Most of `clojure.core`: transducers, sets, multimethods, hierarchies,
  protocols, `deftype`, `reify` and `:pre`/`:post` maps.
- Regular expressions with a linear-time engine.
- Green threads and channels.
- Host functions for files, child processes, signals, time, and environment.
- Bundled libraries: `babashka.fs`, `babashka.cli`, `clojure.test`,
  `clojure.data.json`, `clojure.edn`, `clojure.math`, `clojure.set`,
  `clozy.io`, `clozy.process` and `clozy.signal`.
- Stack traces for uncaught errors.
- Support for macOS, Linux and the BSDs on x86-64 and ARM64.
