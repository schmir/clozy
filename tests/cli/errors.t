An error gives a message on standard error and exit status 1.

  $ . "$TESTDIR/../setup.sh"

A compile error tells where it is in the source. For a form that is not
closed, that is where the form starts.

  $ printf '(println 1)\n(println (+ 1\n' > eof.clj
  $ clozy run eof.clj
  compile error: eof.clj:2:1: UnexpectedEof
  [1]

A form the reader does not support, an ns option that is not supported,
and a number that is too big.

  $ printf '(println 1)\n(map #foo 1 [1])\n' > tag.clj
  $ clozy run tag.clj
  compile error: tag.clj:2:6: Unsupported: the reader does not support #f
  [1]
  $ printf '(ns p\n  (:import foo))\n' > import.clj
  $ clozy run import.clj
  compile error: import.clj:2:3: Unsupported: (:import ...) is not supported in ns
  [1]
  $ printf '(println 1)\n\n  (println 4611686018427387904)\n' > big.clj
  $ clozy run big.clj
  compile error: big.clj:3:3: IntegerTooBig
  [1]
  $ printf '(when true (println 4611686018427387904))\n' > big-macro.clj
  $ clozy run big-macro.clj
  compile error: big-macro.clj:1:1: IntegerTooBig
  [1]

Single-binding macros reject invalid binding vectors and extra arguments at
compile time.

  $ echo '(when-let [a 1 b 2] a)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/when-let failed: requires exactly 2 forms in binding vector
  [1]
  $ echo '(if-let (a 1) a)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/if-let failed: requires a vector for its binding
  [1]
  $ echo '(if-let [a 1] :then :else :extra)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/if-let failed: requires 1 or 2 forms after binding vector
  [1]
  $ echo '(when-some [a] a)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/when-some failed: requires exactly 2 forms in binding vector
  [1]
  $ echo '(if-some [a 1] :a :b :c)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/if-some failed: requires 1 or 2 forms after binding vector
  [1]
  $ echo '(when-first [a] a)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/when-first failed: requires exactly 2 forms in binding vector
  [1]
  $ echo '(dotimes [i 1 2] i)' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/dotimes failed: requires exactly 2 forms in binding vector
  [1]
  $ echo '(dotimes i (println i))' > bad-bind.clj
  $ clozy run bad-bind.clj
  compile error: bad-bind.clj:1:1: MacroFailed: macro clojure.core/dotimes failed: requires a vector for its binding
  [1]

A file below the working directory is named by its relative path.

  $ mkdir sub
  $ printf '(println (+ 1\n' > sub/eof.clj
  $ clozy run sub/eof.clj
  compile error: sub/eof.clj:1:1: UnexpectedEof
  [1]

An undefined name stops the program when it is used. What came before
has already run.

  $ printf '(println 1)\n(println (foo 2))\n' > undefined.clj
  $ clozy run undefined.clj
  1
  error: UndefinedGlobal: foo
    at undefined.clj:2:10
  [1]

An uncaught exception.

  $ echo '(throw (ex-info "boom" {}))' > throw.clj
  $ clozy run throw.clj
  error: boom
    at throw.clj:1:1
  [1]

A file that is not there.

  $ clozy run missing.clj
  cannot read missing.clj: FileNotFound
  [1]

A packed program whose payload is damaged says so, and ends with 1. Bytes
inside the compressed payload are overwritten before the first run.

  $ cat > damaged.clj <<'EOF2'
  > (require '[clojure.string :as str])
  > (defn f [x] (str "value " x " " (pr-str {:a [1 2 3] :b "text"})))
  > (println (f 1) (frequencies [1 1 2]) (group-by odd? (range 10)) (sort-by - [3 1 2]))
  > (println (count (map inc (range 10))) (reduce + (filter odd? (range 100))) (str/join "," ["a" "b"]))
  > EOF2
  $ clozy build damaged.clj -o damaged
  $ clozy build damaged.clj -o damaged-full --with-compiler
  $ tail -c 8 damaged
  CLOZY_P4 (no-eol)
  $ for p in damaged damaged-full; do
  >   size=$(wc -c < $p | tr -d ' ')
  >   printf 'XXXX' | dd of=$p bs=1 seek=$((size - 100)) conv=notrunc 2> /dev/null
  > done
  $ ./damaged
  clozy-rt: the program is damaged.
  [1]
  $ ./damaged-full
  clozy: the program is damaged.
  [1]

require takes quoted namespaces. The message says so.

  $ clozy -e "(def s 'clojure.string) (require s)"
  clojure.string
  compile error: repl:1:25: BadNs: require takes quoted namespaces, such as (require '[a.b :as b]); a computed namespace is not possible
  [1]
  $ clozy -e "(require '[clojure.string :bad 1])"
  compile error: repl:1:1: BadNs: unknown option of require; use :as or :refer
  [1]
