  $ . "$TESTDIR/../setup.sh"

Equality with NaN, compare, identical?, and double?.

  $ cat > test.clj <<'EOF'
  > (defn err-kind [f] (try (f) :ok (catch e (or (:error e) :ex-info))))
  > (println "nan"
  >   (= ##NaN ##NaN)
  >   (not= ##NaN ##NaN)
  >   (= [1 ##NaN] [1 ##NaN])
  >   (= #{1 ##NaN} #{1 ##NaN})
  >   (get {##NaN 1} ##NaN)
  >   (count (conj #{##NaN} ##NaN)))
  > (println "compare"
  >   (compare nil nil)
  >   (compare nil 1)
  >   (compare 1 nil)
  >   (compare false true)
  >   (compare true false)
  >   (compare ##NaN 1.0)
  >   (compare 1.0 ##NaN)
  >   (compare ##NaN ##NaN))
  > (println "compare-coll"
  >   (compare [1 2] [1 3])
  >   (compare [1] [1 2])
  >   (compare :cat :animal/cat)
  >   (compare 'a 'ns/a)
  >   (err-kind #(compare #{1} #{1}))
  >   (err-kind #(compare {:a 1} {:a 1})))
  > (let [v [1 2]]
  >   (println "ident/double" (identical? v v) (identical? v [1 2]) (double? 1.5) (double? 1)))
  > EOF
  $ clozy run test.clj
  nan false true false false nil 2
  compare 0 -1 1 -1 1 0 0 0
  compare-coll -1 -1 -1 -1 :TypeMismatch :TypeMismatch
  ident/double true false true false

Collections, sequence helpers, and type checks.

  $ cat > test.clj <<'EOF'
  > (defn err-kind [f] (try (f) :ok (catch e (or (:error e) :ex-info))))
  > (println "lookup"
  >   ('a {'a 1})
  >   ('b {'a 1} :missing)
  >   (conj)
  >   (conj {:a 1} nil)
  >   (nth nil 0)
  >   (nth nil -1)
  >   (nth [1 2] -1 :none)
  >   (nthnext nil nil)
  >   (nthrest nil 0)
  >   (nthrest nil 2)
  >   (rand-nth nil))
  > (println "contains/keys"
  >   (contains? "abc" 0)
  >   (contains? "abc" 2)
  >   (contains? "abc" 3)
  >   (err-kind #(contains? "abc" "a"))
  >   (err-kind #(contains? '(1 2) 0))
  >   (keys [])
  >   (vals [])
  >   (keys [[:a 1] [:b 2]])
  >   (vals [[:a 1] [:b 2]]))
  > (println "types1"
  >   (err-kind #(count 1))
  >   (err-kind #(empty? 1))
  >   (err-kind #(vec 1))
  >   (err-kind #(set 1))
  >   (err-kind #(parse-boolean nil))
  >   (err-kind #(parse-boolean 0)))
  > (println "types2"
  >   (err-kind #(peek {:a 1}))
  >   (err-kind #(pop '()))
  >   (pop nil)
  >   (err-kind #(rseq {:a 1}))
  >   (err-kind #(subvec [1 2 3] 2 1))
  >   (err-kind #(subvec {:a 1} 0 1))
  >   (err-kind #(shuffle {}))
  >   (err-kind #(reduce-kv (fn [_ _ _]) nil #{1}))
  >   (err-kind #(key nil))
  >   (err-kind #(key {:a 1}))
  >   (err-kind #(key []))
  >   (err-kind #(key [1 2 3]))
  >   (err-kind #(val '(1 2)))
  >   (err-kind #(val #{1 2})))
  > (println "colls"
  >   (ex-data (ex-info "boom" nil))
  >   (merge [:foo])
  >   (merge :foo)
  >   (err-kind #(merge {} [:foo]))
  >   (repeat 3.9 :a)
  >   (max "x")
  >   (min "x"))
  > (println "multi"
  >   (mapv + [1 2] [3 4])
  >   (mapcat vector [1 2] [:a :b])
  >   (partition 2 1 (range 4))
  >   (partition 3 3 [:x] (range 5))
  >   (partition-all 2 1 (range 3))
  >   (reduce-kv (fn [a i v] (+ a (* i v))) 0 [10 20 30]))
  > EOF
  $ clozy run test.clj
  lookup 1 :missing [] {:a 1} nil nil :none nil nil () nil
  contains/keys true true false :TypeMismatch :TypeMismatch nil nil (:a :b) (1 2)
  types1 :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch
  types2 :TypeMismatch :ex-info nil :TypeMismatch :IndexOutOfBounds :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch
  colls {} [:foo] :foo :TypeMismatch (:a :a :a) x x
  multi [4 6] (1 :a 2 :b) ([0 1] [1 2] [2 3]) ([0 1 2] [3 4 :x]) ([0 1] [1 2] [2]) 80

Strings, printing helpers, and >64 arguments to str/pr-str/format.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println "print-str"
  >   (pr-str (print-str nil "a" 1))
  >   (pr-str (println-str nil "a")))
  > (println "str-big"
  >   (count (apply str (repeat 200 "ab")))
  >   (count (apply pr-str (repeat 100 1)))
  >   (count (apply format (apply str (repeat 80 "%d")) (range 80))))
  > (println "replace-empty"
  >   (pr-str (str/replace "x" "" "y"))
  >   (pr-str (str/replace "x" "" "yy"))
  >   (pr-str (str/replace "" "" "")))
  > (println "coerce"
  >   (str/upper-case :asdf)
  >   (str/lower-case :ASDF)
  >   (str/capitalize 1)
  >   (str/starts-with? 'ab "a")
  >   (str/ends-with? 'ab "b")
  >   (str/replace :foo "foo" "bar"))
  > EOF
  $ clozy run test.clj
  print-str "nil a 1" "nil a\n"
  str-big 400 199 150
  replace-empty "yxy" "yyxyy" ""
  coerce :ASDF :asdf 1 true true :bar

File I/O options and 64-bit random numbers.

  $ cat > test.clj <<'EOF'
  > (defn err [f] (try (f) :ok (catch e (:error e))))
  > (spit "enc.txt" "héllo" :encoding "UTF-8")
  > (spit "enc.txt" " 世界" :append true :encoding "utf-8")
  > (println "io"
  >   (slurp "enc.txt" :encoding "UTF-8")
  >   (slurp "enc.txt" :encoding "utf8")
  >   (err #(spit "enc.txt" "x" :encoding "ISO-8859-1"))
  >   (err #(slurp "enc.txt" :encoding "ISO-8859-1"))
  >   (err #(slurp "enc.txt" :encoding 8)))
  > (let [xs (repeatedly 500 #(rand-int 1000000000000))
  >       fs (repeatedly 200 rand)
  >       t1 (spawn #(repeatedly 50 random-bits))
  >       t2 (spawn #(repeatedly 50 random-bits))
  >       both (concat (take! t1) (take! t2))]
  >   (println "rand"
  >     (> (apply max xs) 4294967296)
  >     (every? #(and (>= % 0.0) (< % 1.0)) fs)
  >     (= 100 (count (set both)))))
  > EOF
  $ clozy run test.clj
  io héllo 世界 héllo 世界 :Unsupported :Unsupported :TypeMismatch
  rand true true true

A thread of a value that is not a function of no arguments says so and ends.
The other threads go on, also in a packed program.

  $ cat > spawn.clj <<'EOF'
  > (spawn 5)
  > (sleep 10)
  > (println "after")
  > EOF
  $ clozy run spawn.clj
  thread 1: not a function of no arguments
  after
  $ clozy build spawn.clj -o spawn
  $ ./spawn
  thread 1: not a function of no arguments
  after

A negative threshold for the collector is an error.

  $ cat > threshold.clj <<'EOF'
  > (set-gc-threshold -1)
  > EOF
  $ clozy run threshold.clj
  error: TypeMismatch
    at threshold.clj:1:1
  [1]
