  $ . "$TESTDIR/../setup.sh"

A deftype that implements Seqable can be read as a sequence. Its -seq
method gives a seq, or nil when there is no item.

  $ cat > test.clj <<'EOF'
  > (deftype Bag [items]
  >   Seqable
  >   (-seq [_] (seq items)))
  > (def b (->Bag [3 1 2]))
  > (def e (->Bag []))
  > (prn (seq b) (first b) (rest b) (next b) (seq e) (first e) (next e))
  > (prn (empty? b) (empty? e))
  > (prn (vec b) (set b) (cons 0 b) (vec e))
  > (prn (apply + b) (apply + 1 b) (apply + e) (let [f +] (apply f b)))
  > (prn (map inc b) (reduce + b) (sort b) (into [] b) (some even? b))
  > (prn (sorted-set 2 1) (seq (sorted-set 2 1)))
  > EOF
  $ clozy test.clj
  (3 1 2) 3 (1 2) (1 2) nil nil nil
  false true
  [3 1 2] #{3 1 2} (0 3 1 2) []
  6 7 0 6
  (4 2 3) 6 (1 2 3) [3 1 2] true
  #{1 2} (1 2)

A deftype without Seqable is not a sequence.

  $ clozy -e '(deftype Other [a]) (prn (:error (try (seq (Other. 1)) (catch e e))))'
  #<type user/Other>
  :TypeMismatch

A type with only Seqable also works with count, keys, vals and
clojure.string/join, and conj of a map takes a map instance (also a sorted
map), so merge does too.

  $ cat > more.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (deftype S [items] Seqable (-seq [_] (seq items)))
  > (deftype C [n] Counted (-count [_] n))
  > (deftype E [es] Seqable (-seq [_] (seq es)))
  > (def s (->S [1 2 3]))
  > (prn (count s) (count (->S [])) (count (->C 4)) (count (sorted-map 1 2)) (count [1 2]) (count nil) (count "abc"))
  > (prn (keys (->E [[:a 1] [:b 2]])) (vals (->E [[:a 1] [:b 2]])) (keys (sorted-map :x 1)) (keys {:a 1}) (keys (->E [])))
  > (prn (str/join "," s) (str/join s) (str/join "-" (sorted-set 3 1 2)) (str/join "," [1 2]) (str/join "," nil) (str/join "," '(1 2)) (str/join "," (->S [])))
  > (prn (merge {:c 3} (sorted-map :a 1)) (conj {:c 3} (sorted-map :a 1)) (merge {:c 3} (sorted-map :a 1) {:d 4}) (conj #{1} (sorted-set 2)) (conj [] (sorted-map :a 1)))
  > (prn (try (conj {:c 3} (->S [1])) (catch e (:error e))) (try (count 5) (catch e (:error e))) (try (str/join "," 5) (catch e (:error e))))
  > EOF
  $ clozy more.clj
  3 0 4 1 2 0 3
  (:a :b) (1 2) (:x) (:a) nil
  "1,2,3" "123" "1-2-3" "1,2" "" "1,2" ""
  {:c 3, :a 1} {:c 3, :a 1} {:c 3, :a 1, :d 4} #{1 #{2}} [{:a 1}]
  :TypeMismatch :TypeMismatch :TypeMismatch

The type predicates see the protocols of a type. The columns are a type with
Seqable, IPersistentCollection, Counted, Indexed, Associative with ILookup,
Sequential, a reify with Seqable, a sorted map and set, a vector, a list, a map,
a set, nil, a string, a number, a keyword and a function.

  $ cat > preds.clj <<'EOF'
  > (deftype A [x] Seqable (-seq [_] nil))
  > (deftype B [x] IPersistentCollection (-conj [a e] a) (-empty [a] a))
  > (deftype D [x] Counted (-count [_] 0))
  > (deftype I [x] Indexed (-nth [_ i] 1) (-nth [_ i nf] nf))
  > (deftype Ma [x] Associative (-assoc [a k v] a) ILookup (-lookup [_ k] 1) (-lookup [_ k nf] nf) (-contains-key [_ k] true))
  > (deftype Q [x] Sequential Seqable (-seq [_] nil))
  > (def xs [(->A 1) (->B 1) (->D 1) (->I 1) (->Ma 1) (->Q 1) (reify Seqable (-seq [_] nil)) (sorted-map) (sorted-set) [1] '(1) {} #{} nil "s" 5 :k inc])
  > (doseq [[n f] [["coll?" coll?] ["seqable?" seqable?] ["counted?" counted?] ["associative?" associative?] ["sequential?" sequential?] ["indexed?" indexed?] ["ifn?" ifn?]]]
  >   (println n (mapv (fn [x] (if (f x) 1 0)) xs)))
  > EOF
  $ clozy preds.clj
  coll? [0 1 0 0 0 0 0 1 1 1 1 1 1 0 0 0 0 0]
  seqable? [1 1 0 0 0 1 1 1 1 1 1 1 1 1 1 0 0 0]
  counted? [0 0 1 0 0 0 0 1 1 1 1 1 1 0 0 0 0 0]
  associative? [0 0 0 0 1 0 0 1 0 1 0 1 0 0 0 0 0 0]
  sequential? [0 0 0 0 0 1 0 0 0 1 1 0 0 0 0 0 0 0]
  indexed? [0 0 0 1 0 0 0 0 0 1 0 0 0 0 0 0 0 0]
  ifn? [0 0 0 0 1 0 0 1 1 1 0 1 1 0 0 0 1 1]

A type with Reversible works with rseq and reversible?. A type without it does
not.

  $ cat > rev.clj <<'EOF'
  > (deftype R [v] Reversible (-rseq [_] (seq (reverse v))))
  > (deftype N [v])
  > (prn (rseq (->R [1 2 3])) (reversible? (->R [1])) (reversible? (->N 1)) (reversible? [1]) (reversible? (sorted-map)) (reversible? {}))
  > (prn (rseq (sorted-map 1 :a 2 :b)) (rseq (sorted-set 3 1 2)) (rseq [1 2]) (rseq []) (rseq (sorted-set)))
  > (prn (try (rseq (->N 1)) (catch e (:error e))) (try (rseq {}) (catch e (:error e))) (rseq (reify Reversible (-rseq [_] :r))))
  > EOF
  $ clozy rev.clj
  (3 2 1) true false true true false
  ([2 :b] [1 :a]) (3 2 1) (2 1) nil nil
  :TypeMismatch :TypeMismatch :r

A type with IFn is called as a function with 0 to 4 arguments. It takes
priority over ILookup. A call with a number of arguments that no method takes
is an ArityMismatch.

  $ cat > ifn.clj <<'EOF'
  > (deftype F [k] IFn (-invoke [_] [k]) (-invoke [_ a] [k a]) (-invoke [_ a b] [k a b]))
  > (deftype L [] IFn (-invoke [_ a] :fn) ILookup (-lookup [_ k] :lk) (-lookup [_ k nf] :lk))
  > (deftype N [])
  > (def f (->F 1))
  > (prn (f) (f 2) (f 2 3) (map f [1 2]) (apply f [4 5]) (ifn? f) (ifn? (->N)))
  > (prn ((->L) 1) (get (->L) 1) ((reify IFn (-invoke [_ a b c d] :four)) 1 2 3 4))
  > (prn (try (f 1 2 3) (catch e (:error e))) (try (f 1 2 3 4 5) (catch e (:error e))) (try ((->N)) (catch e (:error e))))
  > EOF
  $ clozy ifn.clj
  [1] [1 2] [1 2 3] ([1 1] [1 2]) [1 4 5] true false
  :fn :lk :four
  :ArityMismatch :ArityMismatch :NotAFunction
