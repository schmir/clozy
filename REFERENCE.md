# clozy reference

clozy is a small Clojure-like language. The compiler `clozy` reads a
program, compiles it for a register VM, and runs it. `clozy build` packs the
program and a small runtime with the VM (`clozy-rt`) into one executable.

This file lists what the language has. For the design of the compiler and
the runtime, see docs/architecture.md and docs/adr/.

## Command line

```
clozy run [-I dir]... <file.clj> [program-argument...]
clozy [-I dir]... <file.clj> [program-argument...]
clozy build <file.clj> -o <out> [-I dir]... [--with-compiler] [--target <platform> | --runtime <stub>]
clozy [-I dir]... [-e expression]...
clozy --version
```

- `--version` (also `-V` or `version`) prints `clozy <version>`.
- `run` compiles and runs the program. `(command-line-args)` gives all
  arguments after the file as they are, also options and `--`. So
  `clozy run -I lib f.clj -x` gives `-I lib` to clozy and `["-x"]` to the
  program. A packed program gets its arguments in the same way.
- `clozy file.clj` is the short form of `clozy run file.clj`. Use it in a
  script: the first line `#!/usr/bin/env clozy` makes the file run with its
  arguments. A file named `run`, `build` or `version` needs `clozy run`.
- `-e expression` (with no file) evaluates each expression in order, prints
  each value that is not `nil`, and exits. It exits with 1 at the first
  error. A later expression sees the definitions of an earlier one. `-e`
  does not go with a file.
- `clozy` with no file starts a read-eval-print loop (meant to be used
  directly or behind `rlwrap`). It prompts with `<ns>=> ` (and `... ` for
  multi-line forms) when standard input is a terminal, keeps `*1`, `*2`,
  `*3`, and `*e`, and exits on EOF or `(exit code)`. `require` searches the
  working directory and any `-I` directories.
- `build` writes one executable: a stub with the program after it. The stub
  is the `clozy-rt` next to `clozy`.
- `--with-compiler` packs the compiler too, so the program can `load-file`.
  The stub is then `clozy` itself.
- `--target <platform>` builds for another system. A release has a directory
  for each platform, with `clozy` and `clozy-rt` in it (for example
  `linux-x86_64/`). `--target` takes the stub from the directory of that
  platform, next to the directory of `clozy`. A symbolic link to `clozy` is
  followed. If there is no stub, `build` names the platforms of the release.
  `just dist` builds such a tree, and `just archive [version]` packs it. In
  the unpacked archive, `./install.sh [PREFIX]` installs it (default
  $HOME/.local) and puts a link to `clozy` in PREFIX/bin.
- `--runtime <stub>` uses the stub at that path: a `clozy-rt`, or a `clozy`
  with `--with-compiler`. For a system that is not in the release, build its
  `clozy-rt` with
  `zig build runtime -Dtarget=<target> -Doptimize=ReleaseSmall`.
- Programs need a 64-bit POSIX system (x86-64 or ARM64), such as Linux,
  macOS, FreeBSD or OpenBSD. All platforms of a release are such systems.
- `-I dir` adds a directory where `require` looks for namespaces. With `run`
  it comes before the file. With `build` it can come after the file.

Environment variables:

| Variable         | Effect                                                                                  |
| ---------------- | --------------------------------------------------------------------------------------- |
| `CLOZY_HEAP_MAX` | The heap limit of a program: `512m`, `2g`, `64k` or bytes. 16 MB to 3 GB. Default 1 GB. |

Tasks in the justfile: `just build`, `just release`, `just version`,
`just test`, `just run <file>`, `just examples`, `just dist [platform]...`,
`just archive [version]`, `just install [prefix]`, `just size`,
`just test-cli [clozy]`, `just bench`,
`just test-suite [suite] [pytest-args]...`.

`just test-suite` runs the
[clojure.core test suite](https://github.com/jank-lang/clojure-test-suite)
from a checkout (default `../clojure-test-suite`). Each namespace of the
suite is a pytest test that runs in its own clozy process with a time limit.
At the end, it lists each namespace that did not pass and gives the counts
of all assertions. `-k abs --tb=short` shows the output of one namespace.

## Syntax

| Form                       | Example                                                    |
| -------------------------- | ---------------------------------------------------------- |
| nil, booleans              | `nil` `true` `false`                                       |
| Integers                   | `42` `-7` `0x2A` `052` (octal) `2r101010` (63 bits)        |
| Floats                     | `3.14` `1e10` `##Inf` `##-Inf` `##NaN`                     |
| Clojure's other numbers    | `1N` `1.5M` `1/2`, see below                               |
| Characters                 | `\a` `\newline` `\u00e9`, read as strings                  |
| Strings                    | `"a\tb\n"`, escapes `\" \\ \n \t \r \b \f \uXXXX`          |
| Keywords                   | `:a` `:ns/a`                                               |
| Symbols                    | `x` `ns/x`                                                 |
| Lists, vectors, maps, sets | `(1 2)` `[1 2]` `{:a 1}` `#{1 2}`                          |
| Quote, syntax-quote        | `'x` `` `x `` `~x` `~@xs`                                  |
| Deref                      | `@a` is `(deref a)`                                        |
| Function literals          | `#(* % 2)`, see below                                      |
| Discard                    | `#_x` drops `x`                                            |
| Comments                   | `;` to the end of the line. Commas are white space.        |
| Metadata, var quote        | `^:private x` is `x`, `#'x` is `(var x)`, see below        |
| Auto-resolved keywords     | `::k` `::alias/k`                                          |
| Reader conditionals        | `#?(:clj 1 :clozy 2 :default 3)` `[0 #?@(:default [1 2])]` |

An integer can have a sign, and is written in base 10, in hex (`0x`), in
octal (a leading `0`), or in a radix from 2 to 36 (`2r101`, `36rZZ`). As in
Clojure, `08` is an error and `010` is 8.

clozy has no big integers, big decimals or ratios, but it reads their
literals as the integers and floats that are nearest to them in meaning:

- `1N`, `0x1FN` and `017N` are integers.
- `1M`, `1.5M` and `1e3M` are floats. `0.2M` is the float nearest to 0.2.
- A ratio that divides, such as `4/2`, is the integer 2, as in Clojure. An
  other ratio, such as `1/2`, is the float 0.5, which is what `(/ 1 2)`
  gives.
- A number that does not fit in 64 bits, such as `99999999999999999999N`,
  and `1/0` are errors.

A reader conditional takes the first branch for `:clozy` or `:default`. If
no branch matches, it reads as nothing. `#?@` splices the forms of the
branch (a vector or a list) into the list around it. It cannot splice at the
top level. The reader reads all branches, so the other branches must hold
forms that clozy can read. As in Clojure, a tagged value in a branch that is
not taken, such as `#js {}`, is read without a meaning and dropped. clozy
reads reader conditionals in `.clj` files too.

`#(f % %2 %&)` is `(fn [%1 %2 & %&] (f %1 %2 %&))`. `%` is `%1`, the
arguments go up to `%20`, and a `#()` in a `#()` is an error. `#_` drops the
next form.

A character literal reads as a string of one character: `\a` is `"a"`. The
names `\newline`, `\space`, `\tab`, `\backspace`, `\formfeed` and `\return`
work, and so do `\u00e9` and `\o101`. As in Clojure, `\` ends a symbol, so
`a\b` is the symbol `a` and the character `\b`.

Both readers drop metadata (`^:private x` and `^{:doc "d"} x` read as `x`),
except that the source reader keeps `:volatile-mutable` and
`:unsynchronized-mutable` on symbols in an unquoted `deftype` field vector.

`::kw` is a keyword of the current namespace, and `::alias/kw` a keyword of
the namespace of the alias. In the namespace `app.main`, `::k` is
`:app.main/k`. Only the source reader resolves them.

clozy has no vars, or `#inst` and `#uuid` values. So that a file that has
them still works, they fail only when they run:

- `#'x` reads as `(var x)`, which raises `:Unsupported`.
- `#inst "..."` and `#uuid "..."` raise `:Unsupported`.

Another tagged value, such as `#foo 1`, is an error of the reader, as in
Clojure without a data reader. The run-time reader also reads `#'x` and
`#"re"`, but no tagged values.

Strings are UTF-8. `count`, `subs`, `nth`, `seq` and the index functions
count characters (code points), not bytes. There is no character type: a
character is a string of one character. `(int c)` (and `long`) gives the
code point of a string of one character, so `(int "é")` is 233. A string of
any other length is a `:TypeMismatch`. `(char n)` is the reverse: the string
of one character for the code point `n`. It raises `:TypeMismatch` for a
number that is not a code point (below 0, above 0x10FFFF, or a surrogate)
and for a value that is not an integer.

## Special forms

| Form                                                | Notes                                                                                                 |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| `(def name value?)`, `(def- name value?)`           | `def-` is private to the namespace. Without a value, a new name is unbound.                           |
| `(defn name [params] body...)`, `defn-`             | Docstrings, attr-maps, `:pre`/`:post` maps, several arities and `& rest`.                             |
| `(fn name? [params] body...)`                       | Several arities: `(fn ([x] ...) ([x y] ...))`, and `:pre`/`:post` maps.                               |
| `(if test then else?)`                              | Only `nil` and `false` are false.                                                                     |
| `(do body...)`                                      |                                                                                                       |
| `(let [bindings] body...)`                          | Destructuring, see below.                                                                             |
| `(loop [bindings] body...)`, `(recur args...)`      | `recur` also goes back to the start of a `fn`.                                                        |
| `(quote x)`                                         |                                                                                                       |
| `(try body... (catch e body...) (finally body...))` | `catch` gets every error. `(catch Class e ...)` ignores the class.                                    |
| `(throw x)`                                         | Any value can be thrown.                                                                              |
| `(defmacro name [params] body...)`                  | Docstrings, attr-maps and several arities. Runs at compile time in the VM.                            |
| `(defprotocol Name opts* sigs...)`                  | Defines a protocol and its polymorphic functions.                                                     |
| `(deftype Name [fields*] opts* specs...)`           | Defines a type, `->Name`, `(new Name ...)` and `(Name. ...)`.                                         |
| `(defrecord Name [fields*] opts* specs...)`         | Defines a map-like type, `->Name`, `map->Name` and `(Name. ...)`. See Records.                        |
| `(reify specs...)`                                  | Creates an anonymous value implementing protocols over lexical locals.                                |
| `(.-field x)`, `(set! field val)`                   | Reads a `deftype` field, or sets a mutable field (`^:volatile-mutable` / `^:unsynchronized-mutable`). |
| `(ns name (:require ...))`, `(require 'spec)`       | See Namespaces.                                                                                       |

A macro sees the core library, other macros, and the definitions of the
program that come before the macro is used and that have no effect when they
run: `defn`, and `def` of a constant, a function, an empty atom or a literal
(numbers, strings, keywords, and vectors, maps and sets of them, or a quoted
form). It does not see other forms, such as `(def conn (connect))`: a call
of such a name raises `UndefinedGlobal` when the macro is used. A name of a
function that is defined again means the new function, also for a function
that the macro calls through another function. A definition of a name of the
core library, such as `concat`, is not visible to macros: they use the
function of the core library. A name that a form without these rules defines
again, such as `(def f (comp ...))` after `(defn f ...)`, still means the
old definition in macros. The macros have their own copy of the state: an
atom that a macro changes is not the atom of the running program.

A macro body also sees `&form`, the form of the call, and `&env`, a map from
the name of each local where the macro is used to `nil`. In a macro,
`(resolve sym)` gives the full symbol of the definition that `sym` means
where the macro is used, or `nil`. Like Clojure, it finds only the
definitions before that use, and not locals or special forms. A running
program has no compiler, so there `resolve` raises `:Unsupported`.

Destructuring works in `let`, `loop`, `fn` and `defn` parameters:

- Vectors: `[a b & more :as all]`.
- Maps: `{:keys [a b] :strs [c] :syms [d] :or {a 1} :as m}`, and `{x :x}`.

## Values and errors

- `nil` is a value of its own. The empty list `()` is not `nil`: it is true,
  and it is equal to `[]`.
- Keywords, symbols, vectors, maps and sets can be called as functions.
- `ex-info` gives a map `{:message m :data d}` (and `:cause`; `nil` data
  becomes `{}`). `ex-message`, `ex-data` and `ex-cause` read it.
- A run-time error is a map
  `{:type :runtime-error :error :TypeMismatch :message "TypeMismatch"}`. A
  file error also has `:path`.
- An error that nobody catches prints its message and ends the program with
  the exit code 1. Under the message, one line for each call that led to it,
  from the innermost: `  at name (file:line:column)`. The code of a file has
  no name. A call in the last position (a tail call) has no line, because it
  reuses the frame of its caller. A long chain shows the first 16 and the
  last 16 lines, and `... N more` in between. A packed program prints the
  same trace. A thread that dies prints its trace, and the others go on.
- `OutOfMemory` (the heap limit) and `StackOverflow` cannot be caught.

## Core functions

These are in every program. You do not need to require them.

**Numbers:**
`+ - * / quot rem mod inc dec max min abs = == not= < > <= >= compare zero? pos? neg? even? odd? number? int? integer? float? double? double float int long nat-int? pos-int? neg-int? NaN? infinite? parse-long parse-double hash`

**Bits:**
`bit-and bit-or bit-xor bit-not bit-and-not bit-set bit-clear bit-flip bit-test bit-shift-left bit-shift-right`

**Random:** `rand rand-int rand-nth random-sample shuffle`

**Predicates:**
`nil? some? identical? true? false? boolean boolean? not any? string? keyword? symbol? vector? map? set? list? seq? fn? ifn? coll? sequential? associative? seqable? counted? indexed? reversible? map-entry? ident? simple-ident? qualified-ident? simple-keyword? qualified-keyword? simple-symbol? qualified-symbol? empty? not-empty every? not-every? some not-any? distinct?`

**Collections:**
`vector vec hash-map array-map hash-set set list list* conj cons assoc dissoc disj get get-in assoc-in update update-in contains? find key val keys vals count nth first second last ffirst fnext nfirst nnext rest next nthnext nthrest peek pop subvec rseq empty merge merge-with select-keys zipmap update-keys update-vals reduce-kv frequencies group-by`

**Sorted collections:**
`sorted-map sorted-map-by sorted-set sorted-set-by sorted? subseq rsubseq`.
They keep their keys in the order of `compare`, or of the comparator that
`sorted-map-by` and `sorted-set-by` take (a function that gives a number, or
a boolean as `<` does). `get`, `assoc`, `dissoc`, `conj`, `disj`,
`contains?`, `count`, `seq`, `keys`, `vals`, `first`, `rest`, `next`,
`empty`, `rseq`, `=`, `map?`, `set?`, `vec`, `set`, `cons`, `apply`, `sort`
and calling the collection as a function work on them, and so does printing.
They are weight-balanced trees, so a lookup and a change take time
logarithmic in the size. `(subseq sc test key)` and
`(subseq sc start-test start-key end-test end-key)` give the items that are
inside the bounds, in order (the entries of a map, or the keys of a set), or
`nil`. The tests are `<`, `<=`, `>` and `>=`. `rsubseq` gives the items in
the opposite order. `first` and `empty?` do not read the whole collection,
but `seq`, `rseq`, `last` and the other functions that give a sequence build
a list of all the items. They are not transient. `=` compares them with hash
maps and sets by content, also inside other collections. They have the hash
of the hash map or set with the same items, so they work as map keys and set
members.

**Protocols for builtins:** A `deftype`, `reify` or `extend` can implement
these protocols. The builtins in the last column then work on the type.

| Protocol                | Methods                 | Builtins                                                        |
| ----------------------- | ----------------------- | --------------------------------------------------------------- |
| `Seqable`               | `-seq`                  | `seq first rest next empty? vec set cons apply count keys vals` |
| `Counted`               | `-count`                | `count empty?`                                                  |
| `ILookup`               | `-lookup -contains-key` | `get contains?`, calling the value                              |
| `Associative`           | `-assoc`                | `assoc`                                                         |
| `IPersistentMap`        | `-dissoc`               | `map? dissoc keys vals =`                                       |
| `IPersistentCollection` | `-conj -empty`          | `conj empty`                                                    |
| `IPersistentSet`        | `-disjoin`              | `set? disj =`                                                   |
| `Indexed`               | `-nth`                  | `nth`                                                           |
| `IDeref`                | `-deref`                | `deref`                                                         |
| `Comparable`            | `-compare`              | `compare`, and so `sort`, `sort-by`, sorted collections         |
| `IEquiv`                | `-equiv`                | `=`, also in maps, sets and `distinct`                          |
| `IHash`                 | `-hash`                 | `hash`, also for map keys and set members                       |
| `IPrint`                | `-print`                | `pr-str str print println prn`, also inside collections         |
| `IFn`                   | `-invoke`               | calling the value, `ifn?`                                       |

`-seq` gives a seq, or `nil` when there is no item. `empty?` uses `-count`
for a type that has `Counted`, and `-seq` for any other `Seqable` type.
`-lookup` and `-nth` take an optional not-found value. A protocol gives only
its own builtins, so a map type also needs `Seqable`, `Counted` and
`ILookup` for `keys` and `=`. Functions that use these builtins, such as
`map`, `reduce` and `sort`, work too. The sorted collections are made this
way. A type with `IPersistentMap` or `IPersistentSet` is a map or a set for
the runtime too: it prints as one, `=` compares it with other maps and sets
by content (also inside other collections), and it has the hash of the map
or set with the same items, so it works as a map key and a set member. For
this the runtime calls `-seq` of the type.

`coll? seqable? counted? associative? indexed? ifn?` are true for a type
that implements `IPersistentCollection`, `Seqable`, `Counted`,
`Associative`, `Indexed` or `ILookup`. `Sequential` is a marker protocol
with no methods: a type that declares it makes `sequential?` true. `=` of
two values calls `-equiv` of the first one that has `IEquiv`, and `hash`
calls `-hash`. A map or a set takes such a type as a key or member by
content, so values that are equal must have the same hash. `hash` of an
instance of a type with `IEquiv` and without `IHash` throws, so such a type
cannot be a key or a member. `-equiv` gives true or false (any other value
counts by its truth), and `-hash` gives a number. `IFn` has one method,
`-invoke`, with 0 to 4 arguments besides the instance. A call of the
instance as a function, also through `map` or `apply`, runs it. It takes
priority over `ILookup`. A call with more than 4 arguments is an
`ArityMismatch`. `Reversible` has one method, `-rseq`. A type that
implements it works with `rseq` and makes `reversible?` true. The sorted
collections have it. `-print [x readable]` gives the text of an instance for
the printer, also inside collections. `readable` is true for `pr-str` and
`prn`, and false for `str`, `print` and `println`. For `str`, `print`,
`println` and `format` an instance prints with `-print`, else with its
`toString`, else as `#<Name>`, also inside collections. `pr-str` and `prn`
use `-print`, else `#<Name>`.

**Sequences:**
`seq map mapv filter filterv remove keep keep-indexed map-indexed mapcat reduce reductions into concat range repeat repeatedly iterate cycle lazy-seq replicate take drop take-while drop-while take-last drop-last take-nth butlast reverse sort sort-by distinct dedupe flatten interpose interleave partition partition-all partition-by split-at split-with replace tree-seq max-key min-key index-of sequence doall dorun run!`

Sequence functions are eager. They return a list. A lazy sequence exists
only for an infinite source: `(range)`, `(repeat x)`, `(repeatedly f)`,
`(iterate f x)`, `(cycle coll)` and `(lazy-seq body...)`. A function that
reads a lazy sequence gives a lazy sequence (`map`, `filter`, `concat`,
`partition`, `reductions`, and the others that are not finite), except
`take` and `take-while`, which give a list. `(take 5 (map inc (range)))` is
`(1 2 3 4 5)`. `count`, `vec`, `last` and `sort` do not end on an infinite
sequence. The printer shows only the items that are already made:
`(prn (range))` prints `(...)`. `seq?` and `list?` are true for a lazy
sequence. `for` is lazy when a collection is lazy. ADR 0025.

**Transducers:**
`transduce completing cat reduced reduced? unreduced ensure-reduced`. `map`,
`filter`, `remove`, `take`, `drop`, `take-while`, `drop-while`, `mapcat`,
`keep`, `keep-indexed`, `map-indexed`, `distinct`, `dedupe`, `interpose`,
`take-nth`, `partition-all`, `partition-by`, `replace` and `random-sample`
give a transducer when called without a collection. `(into to xform from)`
and `(sequence xform coll...)` apply one.

**Transients:** `transient persistent! conj! assoc! dissoc! disj! pop!` are
there for compatibility. They do not change anything in place.

**Functions:**
`identity constantly complement partial comp juxt fnil every-pred some-fn memoize trampoline comparator apply`

**Atoms:**
`atom deref reset! swap! compare-and-set! swap-vals! reset-vals! volatile! volatile? vreset! vswap!`

**Strings and symbols:**
`str subs name namespace keyword symbol gensym resolve format pr-str prn-str print-str println-str read-string parse-boolean`

**Output and input:**
`print println pr prn printf newline flush eprint eprintln read-line`

`read-line` gives the next line of standard input without its end of line
(`\n` or `\r\n`), and `nil` at the end. A line can have any length, up to
the limit of the heap.

**Errors:** `throw ex-info ex-message ex-data ex-cause`

**Memory:** `gc gc-count live-bytes set-gc-threshold`

**Multimethods and hierarchies:**
`methods get-method remove-method remove-all-methods prefer-method prefers make-hierarchy derive underive parents ancestors descendants isa?`

**Protocols and types:**
`type instance? extend satisfies? extends? extenders` and built-in types
`Object String Long Double Boolean Keyword Symbol Vector Map Set List Fn Atom Chan MultiFn Type`

**Loading code:** `load-file`, see below.

### Macros

`when when-not if-not cond condp case and or -> ->> as-> cond-> cond->> some-> some->> when-let if-let when-some if-some when-first letfn dotimes doseq for while doto comment assert declare defonce defmulti defmethod extend-type extend-protocol locking time`

`for` and `doseq` support several bindings and `:when`, `:while` and `:let`.
`doseq` runs its body at once. `for` is lazy when a collection is lazy.
`defonce` evaluates its expression only when the name is unbound. `defmulti`
supports optional docstring, attr-map, `:default` and `:hierarchy` (an atom
holding a hierarchy map, or a hierarchy map directly, because clozy has no
vars). Every built-in and `deftype` type has `Object` as parent in
`parents`, `ancestors` and `isa?`; `nil` does not.

**Records:** `(defrecord Name [a b] specs...)` defines a type like `deftype`
(immutable fields, at most 61) that acts as a map. `(->Name 1 2)`,
`(Name. 1 2)` and `(map->Name {:a 1 :b 2})` make one. `(Name. 1 2 meta ext)`
takes a metadata value, which clozy ignores, and a map of extra keys. `get`,
`assoc`, `dissoc`, `conj`, `seq`, `keys`, `vals`, `count`, `contains?` and
`merge` work. `assoc` of a key that is not a field keeps it in the record,
and `dissoc` of a field gives a plain map. `=` is true for the same type
with equal values, never for a map. A record prints as `#Name{:a 1, :b 2}`.
A method of the specs replaces the generated one of the same protocol.
`(record? x)` tells whether `x` is a record. A record can be called as a
function, like `get`; Clojure does not allow this.

`defprotocol` accepts `:extend-via-metadata` for compatibility, but clozy
has no run-time metadata. In `deftype` and `reify` method bodies, `recur`
omits the target argument, as in Clojure. `deftype` and `reify` support
`Object` with `toString` (used by `str`, `print-str`, `println-str`,
`print`, `println`, `eprint`, `eprintln`, `format` and
`clojure.string/join`); other `Object` methods such as `equals` and
`hashCode` are not supported and raise an error. Extending `Object` on a
built-in type is an error.

## Strings

The functions are in the bundled namespace `clojure.string`. Require it with
`(:require [clojure.string :as str])`.

`join split split-lines trim triml trimr trim-newline blank? upper-case lower-case capitalize starts-with? ends-with? includes? index-of last-index-of replace replace-first reverse escape re-quote-replacement glob-match? display-width slice-width`

- `split`, `replace` and `replace-first` take a string or a regular
  expression, see Regular expressions below.
- `glob-match?` matches a glob pattern.
- `display-width` and `slice-width` count terminal columns: wide East Asian
  characters and emoji take 2, combining marks take 0.
- Upper and lower case know Latin, Greek, Cyrillic and Armenian.

### Regular expressions

`#"re"` reads as `(re-pattern "re")`, with the text as it is, so `#"\d+"`
has one backslash.

`re-pattern re-find re-matches re-seq`

- `(re-pattern s)` compiles the string `s`, and gives a pattern. A pattern
  gives itself. A pattern that is not valid raises `:InvalidRegex`, with the
  reason in the message. A pattern prints as `#"re"`, and `str` gives the
  text.
- `(re-find re s)` is the first match. It is a string when `re` has no
  group. Else it is a vector of the match and the groups, and a group that
  did not match is `nil`. There is no match: `nil`.
- `(re-matches re s)` is a match of all of `s`, as `re-find` gives it.
- `(re-seq re s)` is a list of all the matches, as `re-find` gives them, or
  `nil`.
- `(clojure.string/split s re)` and `(clojure.string/split s re limit)`
  follow Java: with no limit, empty strings at the end are dropped, and a
  match of no width at the start does not make an empty string.
- `(clojure.string/replace s re replacement)` and
  `clojure.string/replace-first` take a string or a function. In a string,
  `$1` is a group, `${name}` is a named group, and a backslash keeps the
  next character (`clojure.string/re-quote-replacement` makes a string
  safe). A function gets what `re-find` gives, and its result goes through
  `str`.
- No `re-matcher`, `re-groups` or `Pattern` flags as arguments. Write flags
  in the pattern: `(?i)`.

The engine is the RE2 syntax of Go (ADR 0022), so a match takes time in
proportion to the text, and there is no backtracking that gets out of hand.
The differences from Java:

- No lookahead, lookbehind, backreference (`\1`), possessive quantifier or
  atomic group. They raise `:InvalidRegex`.
- `\w`, `\d`, `\s` and `\b` know only ASCII. `.` and a class such as `[^a]`
  take a whole character, and `(?i)` knows the case of all of Unicode.
  `\p{L}` and similar classes are available.
- The group `(?<name>x)` and `(?P<name>x)` are the same. There is no `\Z`.
  Use `\z`.
- A match of no width right after a match is not taken:
  `(clojure.string/replace "a" #"a*" "-")` is `"-"`, not `"--"`.

## Green threads and channels

All threads run on one OS thread. A thread that waits lets the others run.
There is no preemption: a thread that never waits and never yields keeps the
CPU.

| Function             | Effect                                                                   |
| -------------------- | ------------------------------------------------------------------------ |
| `(spawn f)`          | Run `f` in a new thread. Gives a channel that gets the result.           |
| `(chan)`, `(chan n)` | A channel, with no buffer or with a buffer of `n`.                       |
| `(put! ch x)`        | Put `x`. Waits while the channel is full.                                |
| `(take! ch)`         | Take a value. Waits while the channel is empty. `nil` when it is closed. |
| `(close! ch)`        | Close the channel.                                                       |
| `(chan? x)`          |                                                                          |
| `(yield)`            | Let other threads run.                                                   |
| `(sleep ms)`         | Wait `ms` milliseconds.                                                  |
| `(wait-fd fd mode)`  | Wait until a descriptor can be read (1) or written (2).                  |

Output functions and `read-line` wait in the same way, so slow input or
output does not stop other threads. Limits: 1024 threads, 64 KB of register
stack for each thread (1 MB for the main thread).

## Host functions

### Process

| Call                     | Result                                                    |
| ------------------------ | --------------------------------------------------------- |
| `(command-line-args)`    | A vector of the program arguments.                        |
| `*command-line-args*`    | The program arguments as a seq, or `nil` when none.       |
| `(clozy-version)`        | The version string of clozy.                              |
| `(exit code)`            | Ends the program with the exit code.                      |
| `(getenv name)`          | The value of the variable, or `nil`.                      |
| `(os/environ)`           | A map of all variables, from name to value.               |
| `(os/setenv name value)` | Sets the variable. A `nil` value removes it.              |
| `(os/cwd)`               | The current directory.                                    |
| `(os/pid)`               | The process id.                                           |
| `(os/arch)`              | The CPU architecture, such as `"x86_64"` or `"aarch64"`.  |
| `(os/name)`              | The system, such as `"linux"` or `"macos"`.               |
| `(os/exe)`               | The path of the executable.                               |
| `(os/tty? fd)`           | Whether descriptor 0, 1 or 2 is a terminal.               |
| `(os/columns fd)`        | The width of the terminal on descriptor 1 or 2, or `nil`. |

### Time and random

| Call                | Result                                                                       |
| ------------------- | ---------------------------------------------------------------------------- |
| `(os/clock)`        | Milliseconds on a clock that only goes forward. Use it to measure durations. |
| `(os/time)`         | Milliseconds since 1970.                                                     |
| `(os/random-hex n)` | A string of `n` random hexadecimal digits.                                   |

### Files

| Call                                                      | Result                                                                                                                                                                                                                                                                                                                 |
| --------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `(slurp source & opts)`                                   | The contents of the file (or `clozy.io/Reader` when `clozy.io` is required), as a string. Accepts `:encoding "UTF-8"` (other encodings raise `:Unsupported`).                                                                                                                                                          |
| `(spit target content & opts)`                            | Writes `content` to the file (or `clozy.io/Writer` when `clozy.io` is required): a string as it is, `nil` as nothing, a value with `Object/toString` through it, and any other value as `pr-str` gives it. Accepts `:append` (a Writer always appends) and `:encoding "UTF-8"` (other encodings raise `:Unsupported`). |
| `(os/slurp path & opts)`, `(os/spit path content & opts)` | File-only versions of `slurp` and `spit`. `os/spit` does not convert `content` first.                                                                                                                                                                                                                                  |
| `(os/stat path)`                                          | A map `{:type :size :mode :modified :accessed :changed}`, or `nil` when there is no file. `:type` is `:file`, `:directory`, `:link` or `:other`. `:mode` is the permission bits as a number. The times are in milliseconds.                                                                                            |
| `(os/lstat path)`                                         | The same as `os/stat`, but it does not follow a link.                                                                                                                                                                                                                                                                  |
| `(os/list-dir path)`                                      | A sorted vector of the names in the directory.                                                                                                                                                                                                                                                                         |
| `(os/realpath path)`                                      | The absolute path with no links.                                                                                                                                                                                                                                                                                       |
| `(os/mkdir path mode?)`                                   | Makes one directory.                                                                                                                                                                                                                                                                                                   |
| `(os/mkdirs path mode?)`                                  | Makes the directory and its parents. Does nothing when it exists.                                                                                                                                                                                                                                                      |
| `(os/create-file path mode?)`                             | Makes an empty file. Fails when it exists. The default mode is `0666`.                                                                                                                                                                                                                                                 |
| `(os/rename from to)`                                     | Moves a file or a directory.                                                                                                                                                                                                                                                                                           |
| `(os/remove path)`                                        | Deletes a file, a link or an empty directory. Does not follow a link.                                                                                                                                                                                                                                                  |
| `(os/rm-rf path)`                                         | Deletes a directory tree. A missing path is not an error. Refuses `""` and `"/"`.                                                                                                                                                                                                                                      |
| `(os/chmod path mode follow?)`                            | Sets the permissions. `follow?` (default true) follows a link.                                                                                                                                                                                                                                                         |
| `(os/set-times path accessed modified follow?)`           | Sets the times in milliseconds. `nil` keeps a time. `follow?` defaults to true.                                                                                                                                                                                                                                        |
| `(os/symlink target link)`                                | Makes `link`, a symbolic link to the text `target`.                                                                                                                                                                                                                                                                    |
| `(os/readlink path)`                                      | The target of the link.                                                                                                                                                                                                                                                                                                |
| `(os/hardlink existing link)`                             | Makes a hard link.                                                                                                                                                                                                                                                                                                     |
| `(os/copy-file from to replace?)`                         | Copies the contents and the permissions. Without `replace?`, an existing `to` is an error.                                                                                                                                                                                                                             |
| `(os/access path how)`                                    | Whether this process can access the file. `how` is `:read`, `:write` or `:execute`.                                                                                                                                                                                                                                    |

A mode is a number or an octal string such as `"755"`.

### Child processes

`(os/spawn args opts?)` starts a program in a session of its own. `args` is
a vector of strings. The program is first, and the system finds it through
PATH. The options are:

| Key            | Values                                                                         |
| -------------- | ------------------------------------------------------------------------------ |
| `:env`         | A map that is the whole environment. Default: the environment of this process. |
| `:cwd`         | The directory of the child.                                                    |
| `:in`          | `nil` (default): `/dev/null`. `:inherit`: our input. `:pipe`: a pipe.          |
| `:out`, `:err` | `:pipe` (default), `:inherit` or `:null`.                                      |

The result is `{:pid n}`, plus `:in`, `:out` and `:err` for each pipe. A
pipe is a descriptor that does not block.

| Call                           | Result                                                                                                   |
| ------------------------------ | -------------------------------------------------------------------------------------------------------- |
| `(os/read-fd fd)`              | Up to 64 KiB as a string, `:again` when nothing is ready, `nil` at the end.                              |
| `(os/write-fd fd text offset)` | Writes `text` from byte `offset`. Gives `:done`, a new offset, `:again` (the pipe is full) or `:closed`. |
| `(os/close-fd fd)`             | Closes the descriptor.                                                                                   |
| `(os/wait-pid pid)`            | `nil` while the child runs. Then the exit code, or 128 plus the signal number. Ask only once.            |
| `(os/kill pid sig)`            | Sends signal number `sig`. A negative pid is a process group.                                            |

After `:again`, wait with `(wait-fd fd 1)` to read or `(wait-fd fd 2)` to
write.

### Signals

`sig` is a keyword
(`:hup :int :quit :usr1 :usr2 :pipe :alrm :term :chld :winch :cont`) or a
number.

| Call                     | Result                                                                               |
| ------------------------ | ------------------------------------------------------------------------------------ |
| `(os/signal-watch sig)`  | From now on, the signal goes to the pipe of `os/signal-fd`. Gives the signal number. |
| `(os/signal-reset sig)`  | Gives the signal its default action. Gives the signal number.                        |
| `(os/signal-ignore sig)` | Ignores the signal. Gives the signal number.                                         |
| `(os/signal-fd)`         | The descriptor to wait for with `(wait-fd fd 1)`.                                    |
| `(os/signal-read)`       | The numbers of the signals that came since the last call, in order. Does not wait.   |

### Notes

A path is a string. A time is milliseconds since 1970. A failure raises an
error map with `:type`, `:error` (for example `:FileNotFound`,
`:AccessDenied`, `:NotDir`, `:IsDir`, `:FileExists`, `:DirNotEmpty`,
`:CrossDevice`, `:IoFailed`), `:message` and `:path`. A file is read or
written in one call: other threads do not run during it.

Prefer the libraries below to the `os/` functions.

## Namespaces

```clojure
(ns my.app
  (:require [my.util :as u]
            [babashka.fs :as fs :refer [exists?]]
            [clojure.set :refer :all]))
```

- `require` finds `my.app-x` in `my/app_x.clj`: in the directory of the
  program, in the root that the namespace of the program implies, and in
  each `-I` directory. If no root has `my/app_x.clj`, it looks for
  `my/app_x.cljc` in the same way.
- `:require` takes `:as` and `:refer` (a vector or `:all`). `:use` refers
  all names. `:refer-clojure` is ignored. Other clauses are an error.
- `def-` and `defn-` names are private.
- A file with no `ns` puts its names in the `user` namespace.

### Bundled libraries

| Namespace           | What it has                                                                                                                                                                                                                                             |
| ------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `babashka.fs`       | The functions of [babashka/fs](https://github.com/babashka/fs).                                                                                                                                                                                         |
| `babashka.cli`      | The functions of [babashka/cli](https://github.com/babashka/cli).                                                                                                                                                                                       |
| `clozy.io`          | `Closeable`, `Reader`, `Writer`, `StringReader`, `StringWriter`, `string-reader`, `string-writer`, `reader?`, `writer?`.                                                                                                                                |
| `clozy.process`     | `capture`, `run`, `start`, `collect`, `kill`.                                                                                                                                                                                                           |
| `clozy.signal`      | `on-signal`, `reset-signal`, `ignore-signal`.                                                                                                                                                                                                           |
| `clojure.set`       | `union intersection difference subset? superset? select map-invert`                                                                                                                                                                                     |
| `clojure.math`      | `PI E sqrt floor ceil sin exp log pow round nan? infinite?`                                                                                                                                                                                             |
| `clojure.edn`       | `read-string`, `read-all`                                                                                                                                                                                                                               |
| `clojure.data.json` | `read-str`, `write-str`                                                                                                                                                                                                                                 |
| `clojure.test`      | `deftest deftest- with-test is are testing use-fixtures run-tests run-all-tests test-var test-vars run-test-var run-test-vars`, see below                                                                                                               |
| `clojure.core`      | The core functions: `clojure.core/inc` is `inc`.                                                                                                                                                                                                        |
| `clojure.string`    | `join split split-lines trim triml trimr trim-newline blank? upper-case lower-case capitalize starts-with? ends-with? includes? index-of last-index-of replace replace-first reverse escape re-quote-replacement glob-match? display-width slice-width` |

The shaker removes from a program the code that it does not use, so a
library costs nothing when you do not call it.

#### babashka.fs

Differences from babashka/fs, because clozy has no Java objects:

- A path is a string. `path`, `file`, `parent` and the others give strings.
- A file time is milliseconds since 1970. There are no Instants.
- Permissions are strings such as `"rwxr-xr-x"`. A number such as 493 (0755)
  is accepted too.
- There are no byte arrays. `read-all-bytes` gives a string, and
  `write-bytes` takes one.
- `list-dir` and the walks give sorted names.
- `match` and `glob` know `glob:` patterns, not `regex:` patterns.
- Not here: `zip`, `unzip`, `gzip`, `gunzip`, `owner`, `creation-time`,
  `set-creation-time`, `delete-on-exit`.

#### babashka.cli

Turns command line arguments into data, and dispatches on subcommands. See
examples/cli.clj.

```clojure
(ns my.app (:require [babashka.cli :as cli]))

(cli/parse-args ["--port" "8080" "-v" "--no-color" "file.txt"]
                {:alias {:v :verbose}})
;; => {:opts {:port 8080 :verbose true :color false} :args ["file.txt"]}
```

The syntax of the arguments:

| Arguments                | Result                                           |
| ------------------------ | ------------------------------------------------ |
| `--foo bar`, `--foo=bar` | `{:foo "bar"}`                                   |
| `-f bar`, `-fbar`        | `{:f "bar"}`, or the long name of the alias `:f` |
| `--foo` (no value)       | `{:foo true}`                                    |
| `--no-foo`               | `{:foo false}`                                   |
| `-abc`                   | `{:a true :b true :c true}`                      |
| `--foo a --foo b`        | `{:foo ["a" "b"]}` when `:foo` collects          |
| `--`                     | The arguments after it are not options.          |

The first argument that is not an option or the value of an option stops the
parse, also when it comes first. It and the arguments after it go to
`:args`. A value such as `-5` is a number, not an option.

A boolean option (`:coerce :boolean`) never takes the next argument as its
value: `--verbose false` gives `{:verbose true}` and the argument `false`.
`--verbose=false` gives `{:verbose false}`. Any other value after `=`, as in
`--verbose=no`, is an error.

`parse-args` reads a value that looks like a number, `true`, `false`, `nil`
or a keyword (`:foo`) as one. Other values stay strings. An option with a
`:coerce` does not get this.

##### Options of parse-args

| Key              | Value                                                                                    |
| ---------------- | ---------------------------------------------------------------------------------------- |
| `:coerce`        | Option to coercion (see below). `{:ids []}` or `{:ids [:long]}` collects the values.     |
| `:alias`         | Short name to long name: `{:v :verbose}`.                                                |
| `:collect`       | Option to an empty collection or a function `(f acc v)` that adds a value.               |
| `:spec`          | Option to a map of option keys (see below). Gives the keys in this table for you.        |
| `:require`       | Options that must be given.                                                              |
| `:validate`      | Option to a predicate, a set, or `{:pred p :ex-msg f}`.                                  |
| `:restrict`      | `true` (only the options in `:spec`, `:alias` and `:coerce`) or a collection of options. |
| `:restrict-args` | `true`: an argument that is not an option is an error.                                   |
| `:exec-args`     | Default values. They are not coerced.                                                    |
| `:args->opts`    | The keys that the leading arguments go to, one by one. `(repeat 64 :n)` takes many.      |
| `:repeated-opts` | `true`: an option that collects takes one value each time it is typed.                   |
| `:error-fn`      | Called for an error. It should exit or throw. The default throws `ex-info`.              |

The coercions are `:boolean` (or `:bool`), `:int`, `:long`, `:double`,
`:number`, `:symbol`, `:keyword`, `:string`, `:edn`, `:auto`, or a function
of the string.

The keys of an option in a `:spec`:

| Key             | Value                                                            |
| --------------- | ---------------------------------------------------------------- |
| `:coerce`       | A coercion, as above.                                            |
| `:alias`        | The short name: `:p`.                                            |
| `:default`      | The value when the option is not given.                          |
| `:default-desc` | The text that help shows for the default.                        |
| `:desc`         | The text of help.                                                |
| `:ref`          | The name of the value in help: `"<port>"`.                       |
| `:require`      | `true`: the option must be given.                                |
| `:validate`     | A predicate or a set.                                            |
| `:enum`         | The values that are allowed. Help shows them.                    |
| `:collect`      | As `:collect` above.                                             |
| `:negatable`    | `true`: help shows `--[no-]foo`.                                 |
| `:inherit`      | `true`: `dispatch` accepts the option in the commands below too. |
| `:no-doc`       | `true`: help does not show the option.                           |

A map spec keeps its order for up to 8 entries. Use a vector of pairs for
more.

The error function gets a map with `:cause` (`:coerce`, `:require`,
`:validate`, `:restrict`, `:restrict-args` or `:cluster`), `:msg`,
`:option`, `:value`, `:opts`, `:spec`, `:type :org.babashka/cli` and, when
the option was typed, `:flag` (for example `"--port"`).

```clojure
(cli/parse-opts ["--n" "x"]
                {:spec {:n {:coerce :long}}
                 :error-fn (fn [{:keys [msg]}] (eprintln msg) (exit 1))})
;; prints: Invalid value for option --n: cannot transform input "x" to long
```

##### Functions

| Function                      | What it does                                                                                 |
| ----------------------------- | -------------------------------------------------------------------------------------------- |
| `(parse-args args opts?)`     | Gives `{:opts {...} :args [...]}`. `:args` is missing when there are none.                   |
| `(parse-opts args opts?)`     | Gives only the options.                                                                      |
| `(dispatch table args opts?)` | Runs the command that `args` names. See below.                                               |
| `(coerce s f)`                | Coerces the string `s` with a coercion. Raises an error when it fails.                       |
| `(auto-coerce s)`             | Reads a number, a boolean, `nil` or a keyword. Other values stay as they are.                |
| `(parse-keyword s)`           | A keyword. A leading colon is ignored.                                                       |
| `(spec->opts spec opts?)`     | The options of `parse-args` that a spec stands for.                                          |
| `(merge-opts m & ms)`         | Merges options: maps merge, collections join, else the last value wins.                      |
| `(coerce-opts m opts?)`       | Coerces the values of a map of options.                                                      |
| `(validate-opts m opts?)`     | Checks `:restrict`, `:require` and `:validate`, and gives `m`.                               |
| `(apply-defaults m opts?)`    | Adds the `:exec-args` and the `:default` values that `m` does not have.                      |
| `(format-opts cfg)`           | The help text of `:spec`. `cfg` also takes `:order`, `:indent`, `:wrap`, `:max-width-fn`.    |
| `(format-table cfg)`          | A table of `:rows` (vectors of strings). The last column wraps to the width of the terminal. |
| `(format-command-help cfg)`   | The help of the command at `:cmds` in `:table`. Also takes `:prog`, `:inherit`, `:spec`.     |
| `(format-command-error data)` | A short message for the map that `dispatch` gives to its `:error-fn`.                        |
| `(table->tree table)`         | Turns a table of commands into a tree.                                                       |

```clojure
(println (cli/format-opts {:spec {:port {:alias :p :ref "<n>" :default 80 :desc "Port."}
                                  :mode {:enum [:a :b] :require true :desc "Mode."}}}))
;;   -p, --port <n>  Port. (default: 80)
;;       --mode      Mode. (one of: a, b) (required)
```

##### dispatch

A table is a vector of entries. `:cmds` is the path of commands. The entry
whose path matches the most arguments runs. `{:cmds []}` runs when no
command is given.

```clojure
(def table
  [{:cmds ["remote" "add"] :fn add-remote :args->opts [:name :url]}
   {:cmds ["copy"] :fn copy :cmd-aliases ["cp"] :args->opts [:file]
    :doc "Copy a file."
    :spec {:dry-run {:coerce :boolean}}}
   {:cmds [] :fn help
    :spec {:verbose {:alias :v :coerce :boolean :inherit true}}}])

(cli/dispatch table (command-line-args) {:prog "app" :help true})
```

A table can also be a tree:
`{:spec {...} :cmd {"remote" {:cmd {"add" {:fn add-remote}}}}}`.

An entry takes the options of `parse-args`, and these keys:

| Key            | Value                                                                   |
| -------------- | ----------------------------------------------------------------------- |
| `:fn`          | Gets `{:dispatch [commands] :opts {...} :args [...] :supplied #{...}}`. |
| `:exec-fn`     | Gets only the options. Use it in place of `:fn`.                        |
| `:doc`         | The description. Its first line goes in the list of commands.           |
| `:epilog`      | Text at the end of help.                                                |
| `:cmd-aliases` | Other names of the command.                                             |
| `:order`       | The options, in the order that help shows them.                         |
| `:no-doc`      | `true`: help does not show the command.                                 |

`:supplied` holds the options that were typed, not the defaults.

The options in front of a command are read with the spec of the level above.
An option with `:inherit true` is also accepted after the commands below its
level.

The options of `dispatch` are the options of `parse-args` for every level,
and these keys:

| Key         | Value                                                                                          |
| ----------- | ---------------------------------------------------------------------------------------------- |
| `:prog`     | The name of the program in help and in messages.                                               |
| `:inherit`  | `true` (all options go to the commands below) or a collection of options.                      |
| `:help`     | `true`: add `--help` and `-h` to each command. An error prints a message and calls `:exit-fn`. |
| `:help-fn`  | Called for `--help` in place of the default, which prints `format-command-help`.               |
| `:exit-fn`  | Gets `{:exit 1 :cause ... :dispatch ... :data ...}`. Default: `exit` with that status.         |
| `:error-fn` | Called for an unknown command (`:no-match`), no command (`:input-exhausted`) or a bad option.  |

Without `:help` and `:error-fn`, an error raises `ex-info`.

##### Differences from babashka/cli

- There is no metadata, so `parse-args` gives `{:opts {...} :args [...]}`.
- Not here: the keyword style (`:foo bar`), shell completion, the
  `:positional` key of a spec, `babashka.cli.exec`, and vars as the
  functions of a table.
- `:exit-fn` of `dispatch` defaults to `exit`.
- The parse stops at the first argument that is not an option. In
  babashka/cli, `git status -s` gives the arguments `git status` and the
  option `-s`. Here all three are arguments. Leading arguments that
  `:args->opts` binds are the exception, as in babashka/cli.
- A boolean option does not take a following `true` or `false` as its value,
  and `--flag=no` is an error. In babashka/cli, `--flag true` is
  `{:flag true}`, and `--flag=no` is `{:flag true}` and the argument `no`.

#### clozy.io

- Protocols: `Closeable` (`close`), `Reader` (`read-all`, `read-char`,
  `read-line`) and `Writer` (`write`).
- `StringReader` implements `Reader` and `Closeable` over a string. Make one
  with `(io/string-reader s)` or `(io/->StringReader s)`.
- `StringWriter` implements `Writer`, `Closeable` and `Object/toString` in
  memory. Make one with `(io/string-writer)`. `close` is a no-op, so
  `(str w)` gives the written text after `spit`.
- `reader?` checks whether a value satisfies `Reader`. `writer?` checks
  whether a value satisfies `Writer`.
- Requiring `clozy.io` hooks `clojure.core/slurp` and `clojure.core/spit` so
  they read any `Reader` and write to any `Writer`, closing it when it
  satisfies `Closeable`. They accept the same options as for a path. A
  `Writer` always appends, so `:append false` has no effect, as in Clojure.

#### clozy.process

- `(capture args opts?)` runs `args` (a vector of strings, the program
  first, found through PATH) and gives `{:status :out :err}`. The status is
  128 plus the signal number when a signal ended the program. Options:
  `:env` (the whole environment), `:cwd`, `:in` (`nil`, `:inherit` or a
  string), `:out` and `:err` (`:pipe`, `:inherit` or `:null`).
- `(start args opts?)` starts the program and gives `{:pid n}` at once, plus
  `:in`, `:out` and `:err` for each pipe. `(collect child opts?)` waits for
  that child and gives what `capture` gives. Give `collect` the same `opts`.
  `(capture args opts)` is `(collect (start args opts) opts)`. Use the two
  steps to know the pid while the program runs.
- `(run args opts?)` runs with the streams of this program and gives the
  status. The options of `capture` replace the defaults.
- `(kill pid sig)` sends a signal number. A negative pid is a process group.

The child runs in a session of its own, with no controlling terminal. Other
threads go on while it runs.

#### clozy.signal

A signal is a keyword
(`:hup :int :quit :usr1 :usr2 :pipe :alrm :term :chld :winch :cont`) or a
number. `(on-signal sig f)` calls `f` with no arguments on a new thread each
time the signal comes. `reset-signal` gives the default action back.
`ignore-signal` drops the signal.

#### clojure.edn and read-string

The reader reads EDN and the other syntax of the language, also `#'x` and
`#"re"`. It does not read tagged values (`#inst`). These, and incomplete
text, raise `:ReadError`. It reads numbers as the source reader does, so it
also reads hex, octal and radix integers, `N`, `M` and ratios. Clojure's EDN
reader does the same, although EDN itself has only decimal integers and
floats. Characters read as strings of one character, as in the source
reader. `(edn/read-string {:eof v} s)` gives `v` for empty text.

#### clojure.test

```clojure
(ns my.app-test (:require [clojure.test :refer [deftest is are testing]]))
(deftest adds
  (testing "small numbers"
    (is (= 2 (+ 1 1)))
    (are [x y] (= x (inc y)) 2 1 3 2)
    (is (thrown? (throw (ex-info "x" {}))))))
(clojure.test/run-tests)
```

- `deftest` defines a function of no arguments and registers it as a test of
  its namespace. `(run-tests)` runs the tests of the namespace where it is,
  `(run-tests 'a.b 'c.d)` the tests of those namespaces, and
  `(run-all-tests)` all tests. They print a summary and give a map with
  `:test`, `:pass`, `:fail` and `:error`. `successful?` checks it.
- `(test-var f)` runs one test, `(test-vars [f...])` runs tests with the
  fixtures of their namespaces, and `run-test-var` and `run-test-vars` also
  print a summary and give the counts. The argument is the function that
  `deftest` defines, because there are no vars (`#'name` is not available).
- `(is form)` and `(is form message)` report a failure or an error and give
  the value of the form. For a call of a function, such as `(= a b)`, a
  failure shows the evaluated arguments: `actual: (not (= 1 2))`.
- `(is (thrown? body...))` passes when the body throws. Every thrown value
  counts, because there are no classes: in `(thrown? Exception body)`, the
  class is ignored. A `thrown?` with a namespace, such as `p/thrown?`, works
  too. `(thrown-with-msg? re body...)` also matches `re` against
  `ex-message`.
- `deftest-` is `deftest`. `(with-test (defn f ...) body...)` defines `f`
  and registers a test of `f`.
- `use-fixtures` takes `:once` or `:each` and functions of a function, as in
  Clojure.
- `report` is a multimethod on `:type` (`:pass`, `:fail`, `:error`,
  `:begin-test-ns`, `:summary`). Add a method with `defmethod` to change the
  output. `do-report` calls it. A map has `:message`, `:expected` and
  `:actual`.
- There is no `assert-expr`. In Clojure it runs when a macro expands, but a
  `defmethod` is a call that runs when the program runs, so a macro does not
  see it (ADR 0006). `is` handles `thrown?` and `thrown-with-msg?` itself.
- A report has no file and line.

#### clojure.data.json

`(read-str s {:keywords true})` reads JSON; an object becomes a map and an
array a vector. `(write-str x {:indent true})` writes JSON. A bad text
raises `:JsonSyntax`, an integer that is too large raises `:JsonNumber`.

#### clojure.math

`sqrt`, `floor`, `ceil`, `sin`, `exp`, `log` (natural) and `pow` give
floats. `round` gives an integer (a half goes up). There is no `cos`, `tan`
or other function. The last digit of `sin`, `exp` and `log` can differ
between platforms. `PI` and `E` are floats. `nan?` and `infinite?` test a
float.

## Loading code at run time

`(load-file path)` compiles a file while the program runs. It gives a map
from the symbol of each public definition to its value:

```clojure
(let [m (load-file "plugin.clj")]
  ((get m 'user/greet) "world"))
```

`(load-file path {:forms ['(defmacro ...)]})` compiles the quoted forms in
front of the file. They are not in the result. `:forms` starts in `user` by
default, so a file that starts with its own `ns` form must refer to those
definitions with `user/` (or `(:require [user :refer [...]])`), unless
`:forms` starts with an `ns` form (such as
`'(ns my.plugin (:require [my.util :as u]))`) for that namespace. All
symbols defined in that namespace get the `ns/` prefix.

- Only `clozy run` and a program built with `--with-compiler` can do this.
  Elsewhere `load-file` raises `:Unsupported`.
- Each `load-file` builds a new module with its own globals, so `defonce` in
  the file does not keep a value between two loads. It does not see the
  names of the program, only the values that the program gives it.
- The file uses the libraries that the program already ran: the core library
  and each namespace that the program required. They do not run again, and
  their protocols, types, multimethods and atoms are the same in the program
  and in the file. So a value of the program satisfies a protocol that the
  file gets from such a library. A namespace that only the file requires is
  the file's own.
- A name that the program defines again in `user` does not replace the
  `clojure.core` definition. The file keeps the `clojure.core` value.
- Errors: a file error such as `:FileNotFound`, and `:CompileFailed`.

## Differences from Clojure

- Lazy sequences only for infinite sources (ADR 0025). No character type,
  run-time metadata (the reader only keeps `:volatile-mutable` and
  `:unsynchronized-mutable` in `deftype` field vectors), vars, `binding` or
  Java interop. `(= \a "a")` is true.
- Integers are 63 bits. An overflow is an error. There are no big integers,
  big decimals or ratios. `/` of two integers that do not divide gives a
  float. The literals `1N`, `1.5M` and `1/2` read as integers and floats.
- Strings are UTF-8, and a character is a string of one character.
- Threads are green threads with channels, not OS threads.
- `catch` gets every error. It takes a name, or a class (an uppercase,
  dotted, slash-qualified or keyword form) and a name; the class is ignored.
- Transients and volatiles are the same as their persistent or atom forms.
- Map entries are two-element vectors, so `map-entry?`, `key` and `val`
  accept any vector of two elements.
- The heap is at most `CLOZY_HEAP_MAX` (1 GB by default).
