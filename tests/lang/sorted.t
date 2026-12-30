  $ . "$TESTDIR/../setup.sh"

sorted-map and sorted-set keep their keys in order. The core functions work
on them as on a hash map and a hash set.

  $ cat > test.clj <<'EOF'
  > (def m (sorted-map :b 2 :a 1 :c 3))
  > (prn m (count m) (get m :a) (m :b) (:c m) (get m :z :none) (contains? m :a))
  > (prn (seq m) (keys m) (vals m) (first m) (rest m))
  > (prn (map? m) (set? m) (coll? m) (sorted? m) (sorted? {}))
  > (prn (assoc m :aa 5) (dissoc m :a) (conj m [:0 0]) (conj m {:z 26}))
  > (prn (update m :a inc) (merge m {:d 4}) (select-keys m [:a :c]))
  > (prn (= m (sorted-map :a 1 :b 2 :c 3)) (= m {:a 1 :b 2 :c 3}) (= {:a 1 :b 2 :c 3} m) (= m {:a 1}) (= m [1]))
  > (prn (empty m) (empty? (empty m)) (empty? m))
  > (prn (into (sorted-map) {3 :c 1 :a}) (into {} m) (reduce-kv (fn [a k v] (+ a v)) 0 m))
  > (prn (rseq m) (map first m))
  > (def s (sorted-set 5 1 3 1))
  > (prn s (count s) (contains? s 3) (s 5) (s 4) (get s 3))
  > (prn (disj s 3) (conj s 0) (conj s 3) (set? s) (map? s) (into [] s) (reduce + s))
  > (prn (= s #{1 3 5}) (= #{1 3 5} s) (= s (sorted-set 1 3 5)) (= s #{1}))
  > (prn (sorted-map-by > 1 :a 3 :c 2 :b) (sorted-set-by > 1 2 3) (sorted-set-by < 3 1 2))
  > (prn (sorted-map) (sorted-set) [(sorted-map "k" "v")] (str (sorted-map 1 "a")))
  > (prn (sorted-map [1 2] :a [1 1] :b) (sorted-set "b" "a"))
  > (println (sorted-map 1 "a") (sorted-set "x"))
  > (prn (apply + s) (apply + 10 s) (apply str s) (apply list m) (apply max s))
  > (prn (let [f +] (apply f s)) (apply (fn [& a] a) 1 2 s) (apply + (sorted-set)))
  > (prn (vec s) (vec m) (set s) (cons 0 s) (cons s [1]) (sort > s) (sort-by - s))
  > EOF
  $ clozy test.clj
  {:a 1, :b 2, :c 3} 3 1 2 3 :none true
  ([:a 1] [:b 2] [:c 3]) (:a :b :c) (1 2 3) [:a 1] ([:b 2] [:c 3])
  true false true true false
  {:a 1, :aa 5, :b 2, :c 3} {:b 2, :c 3} {:0 0, :a 1, :b 2, :c 3} {:a 1, :b 2, :c 3, :z 26}
  {:a 2, :b 2, :c 3} {:a 1, :b 2, :c 3, :d 4} {:a 1, :c 3}
  true true true false false
  {} true false
  {1 :a, 3 :c} {:a 1, :b 2, :c 3} 6
  ([:c 3] [:b 2] [:a 1]) (:a :b :c)
  #{1 3 5} 3 true 5 nil 3
  #{1 5} #{0 1 3 5} #{1 3 5} true false [1 3 5] 9
  true true true false
  {3 :c, 2 :b, 1 :a} #{3 2 1} #{1 2 3}
  {} #{} [{"k" "v"}] "{1 a}"
  {[1 1] :b, [1 2] :a} #{"a" "b"}
  {1 a} #{x}
  9 19 "135" ([:a 1] [:b 2] [:c 3]) 5
  9 (1 2 1 3 5) 0
  [1 3 5] [[:a 1] [:b 2] [:c 3]] #{1 3 5} (0 1 3 5) (#{1 3 5} 1) (5 3 1) (5 3 1)

A sorted collection is not a transient. An odd number of arguments is an error.

  $ clozy -e '(prn (:error (try (transient (sorted-map)) (catch e e))))'
  :TypeMismatch
  $ clozy -e '(prn (:message (try (sorted-map :a) (catch e e))))'
  "No value supplied for key"

Keys that cannot be compared make two collections unequal, not an error. A
set has no assoc and no dissoc. update-vals keeps a sorted map sorted.

  $ clozy -e '(prn (= {:a 1} (sorted-map 1 2)) (= #{:a} (sorted-set 1)) (= (sorted-map 1 2) (sorted-map :a 1)))'
  false false false
  $ clozy -e '(prn (:error (try (assoc (sorted-set 1) 1 2) (catch e e))) (:error (try (dissoc (sorted-set 1) 1) (catch e e))))'
  :TypeMismatch :TypeMismatch
  $ clozy -e '(prn (update-vals (sorted-map :b 1 :a 2) inc) (sorted? (update-vals (sorted-map :a 1) inc)) (update-vals {:a 1} inc))'
  {:a 3, :b 2} true {:a 2}

= also looks into collections that hold sorted collections.

  $ cat > deep.clj <<'EOF'
  > (def a (sorted-map :x 1 :y 2))
  > (def b (sorted-map :y 2 :x 1))
  > (def c (sorted-map :x 1))
  > (prn (= {:k a} {:k b}) (= {:k a} {:k c}) (= [a] [b]) (= [a] [c]) (= (list a) [b]) (= [[a]] [[b]]))
  > (prn (= {:k a} {:k {:x 1 :y 2}}) (= [a] [{:x 1 :y 2}]) (= [(sorted-set 1 2)] [#{1 2}]) (= [(sorted-set 1 2)] [#{1 3}]))
  > (prn (= [a 1] [b 1] [a 1]) (not= [a] [b]) (= {:k a :z 1} {:k b :z 2}) (apply = [[a] [b]]))
  > (prn (= [(sorted-map 1 2)] [(sorted-map :a 1)]) (= [1 2] [1 2]) (= {:a [1 2]} {:a [1 2]}))
  > EOF
  $ clozy deep.clj
  true false true false true true
  true true true false
  true false false true
  false true true

A sorted collection is equal to the hash map or set with the same items, and
has the same hash. So it works as a key of a map and as a member of a set, and
with distinct and frequencies.

  $ cat > keys.clj <<'EOF'
  > (def a (sorted-map :x 1 :y 2))
  > (def s (sorted-set 3 1 2))
  > (prn (= (hash a) (hash {:x 1 :y 2})) (= (hash s) (hash #{1 2 3})) (= (hash (sorted-set)) (hash #{})))
  > (prn (get {a :found} {:x 1 :y 2}) (get {{:x 1 :y 2} :found} a) (get {s :set} #{1 2 3}))
  > (prn (contains? #{s} #{1 2 3}) (contains? #{#{1 2 3}} s) (contains? #{s} #{1 2}))
  > (prn (distinct [a {:x 1 :y 2} (sorted-map :y 2 :x 1) {:x 2}]))
  > (prn (frequencies [s #{1 2 3} (sorted-set 1 2)]))
  > (prn (= (sorted-set-by > 1 2 3) (sorted-set 1 2 3)) (= (sorted-map-by > 1 :a 2 :b) (sorted-map 1 :a 2 :b)))
  > (prn (= (sorted-map 1 2) (sorted-map 1 3)) (= (sorted-map) (sorted-set)) (= (sorted-set 1) (sorted-map 1 1)))
  > EOF
  $ clozy keys.clj
  true true true
  :found :found :set
  true true false
  ({:x 1, :y 2} {:x 2})
  {#{1 2 3} 2, #{1 2} 1}
  true true
  false false false

subseq and rsubseq give the items that are inside bounds, in order or in
the opposite order, or nil.

  $ cat > range.clj <<'EOF'
  > (def s (sorted-set 5 1 9 3 7))
  > (prn (subseq s > 3) (subseq s >= 3) (subseq s < 5) (subseq s <= 5))
  > (prn (subseq s >= 3 < 9) (subseq s > 3 <= 7) (subseq s > 9) (subseq s > 100))
  > (prn (rsubseq s > 3) (rsubseq s >= 3 < 9) (rsubseq s > 100))
  > (def m (sorted-map 1 :a 2 :b 3 :c 4 :d))
  > (prn (subseq m > 1 < 4) (rsubseq m <= 3) (subseq m >= 10))
  > (prn (subseq (sorted-set-by > 1 2 3 4 5) > 3) (subseq (sorted-map "a" 1 "c" 3 "b" 2) >= "b"))
  > (prn (ex-message (try (subseq s = 3) (catch e e))) (ex-message (try (subseq s > 1 >= 2) (catch e e))))
  > (prn (:error (try (subseq {} > 1) (catch e e))))
  > EOF
  $ clozy range.clj
  (5 7 9) (3 5 7 9) (1 3) (1 3 5)
  (3 5 7) (5 7) nil nil
  (9 7 5) (7 5 3) nil
  ([2 :b] [3 :c]) ([3 :c] [2 :b] [1 :a]) nil
  (2 1) (["b" 2] ["c" 3])
  "The test of subseq is <, <=, > or >=" "subseq takes a lower and an upper bound"
  :TypeMismatch

The tree stays balanced, also when keys come in order and when many are
removed. A change takes logarithmic time.

  $ cat > big.clj <<'EOF'
  > (def n 20000)
  > (def big (reduce (fn [acc i] (assoc acc i i)) (sorted-map) (range n)))
  > (def half (reduce dissoc big (range 0 n 2)))
  > (defn depth [t] (if t (+ 1 (max (depth (nth t 2)) (depth (nth t 3)))) 0))
  > (prn (count big) (first big) (first (rseq big)) (get big 777) (count (subseq big >= 100 < 200)))
  > (prn (count half) (first half) (contains? half 4) (contains? half 5) (count (subseq half > 10 < 30)))
  > (prn (< (depth (.-root big)) 25) (< (depth (.-root half)) 25))
  > (prn (= big (into {} big)) (= (hash big) (hash (into {} big))))
  > (prn (first big) (first (sorted-set 5 2 9)) (first (sorted-set)) (empty? (sorted-map)) (empty? big))
  > EOF
  $ clozy big.clj
  20000 [0 0] [19999 19999] 777 100
  10000 [1 1] false true 10
  true true
  true true
  [0 0] 2 nil true false

A user type with the name of a sorted type is not a sorted collection.

  $ cat > named.clj <<'EOF'
  > (deftype PersistentTreeSet [cmp root])
  > (def x (->PersistentTreeSet 1 2))
  > (prn x (= x x) (= x #{}) (= #{} x) (sorted? x))
  > EOF
  $ clozy named.clj
  #<user/PersistentTreeSet> true false false false

A deftype that is not a sorted collection keeps its old behavior.

  $ clozy -e '(deftype T [a]) (prn (empty (T. 1)) (= (T. 1) (T. 1)))'
  #<type user/T>
  nil false
