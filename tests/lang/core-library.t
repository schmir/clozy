  $ . "$TESTDIR/../setup.sh"

More of the core library.

  $ cat > test.clj <<'EOF'
  > (println "map" (map + [1 2 3] [10 20 30]) (map vector [1 2] [3 4] [5 6]) (map + [1 2 3] [1]) (map inc [1 2]))
  > (println "range" (range 5) (range 2 5) (range 0 10 3) (range 5 0 -2) (range 0 1 0.25) (range 3 3))
  > (println "ex" (ex-message (ex-info "m" {:a 1} :c)) (ex-cause (ex-info "m" {} :why)) (ex-data (ex-info "m" {:a 1})))
  > (println "doseq" (let [out (atom [])] (doseq [x [1 2] y [10 20]] (swap! out conj (+ x y))) (deref out)))
  > (println "doseq when/let" (let [out (atom [])] (doseq [x (range 6) :when (even? x) :let [y (* x x)]] (swap! out conj y)) (deref out)))
  > (println "for" (for [x [1 2 3]] (* x x)) (for [x [1 2] y [:a :b]] [x y]) (for [x (range 5) :when (odd? x)] x) (for [[k v] {:a 1}] [v k]))
  > (println "preds" (list? '(1)) (coll? [1]) (coll? 1) (sequential? [1]) (sequential? {}) (associative? {}) (seqable? "a") (seqable? 1) (counted? [1]) (ifn? :a) (ifn? 1) (any? nil))
  > (println "preds2" (boolean nil) (boolean 0) (boolean? false) (boolean? nil) (integer? 1) (integer? 1.5) (nat-int? 0) (nat-int? -1) (pos-int? 1) (neg-int? -1) (NaN? ##NaN) (NaN? 1.0) (infinite? ##Inf) (infinite? 1.0))
  > (println "ns" (namespace :a/b) (namespace :a) (namespace 'x/y) (ident? :a) (simple-keyword? :a) (qualified-keyword? :a/b) (qualified-symbol? 'a/b) (simple-symbol? 'a) (qualified-ident? :a) (simple-ident? 'a))
  > (println "parse-boolean" (parse-boolean "true") (parse-boolean "false") (parse-boolean "x"))
  > (println "firsts" (ffirst [[1 2]]) (fnext [1 2 3]) (nfirst [[1 2 3]]) (nnext [1 2 3]) (nthrest [1 2 3] 1) (nthrest [1] 5))
  > (println "list*" (list* 1 2 [3 4]) (list* [1 2]) (list* 1 nil) (list* nil) (list* 1 2 3 [4]))
  > (println "take/drop" (take-last 2 [1 2 3]) (take-last 5 [1]) (take-last 1 []) (drop-last [1 2 3]) (drop-last 2 [1 2 3]) (take-nth 2 [1 2 3 4 5]) (split-at 2 [1 2 3]) (split-with odd? [1 3 4 5]))
  > (println "partition-by" (partition-by odd? [1 3 2 4 5]) (partition-by identity "aabc") (partition-by odd? []))
  > (println "dedupe" (dedupe [1 1 2 2 2 3 1]) (dedupe []) (distinct? 1 2 3) (distinct? 1 2 1) (distinct? 1))
  > (println "indexed" (keep-indexed (fn [i x] (when (odd? i) x)) [:a :b :c :d]) (map-indexed vector [:a :b]))
  > (println "interleave" (interleave [1 2 3] [:a :b :c]) (interleave [1 2] [:a :b :c] ["x" "y"]) (interleave) (interleave [1 2]))
  > (println "replace" (replace {1 :one 2 :two} [1 2 3]) (replicate 2 :x) (repeatedly 3 (fn [] 7)))
  > (println "keys" (max-key count "a" "bbb" "cc") (min-key count "aaa" "b" "cc") (max-key count "a" "b") (sequence [1 2]) (sequence []))
  > (println "reductions" (reductions + [1 2 3]) (reductions + 10 [1 2 3]) (reductions + []) (reductions + 0 []))
  > (println "tree-seq" (tree-seq sequential? seq [1 [2 [3]] 4]) (count (tree-seq map? vals {:a {:b 1}})))
  > (println "vec ops" (subvec [1 2 3 4] 1) (subvec [1 2 3 4] 1 3) (peek [1 2 3]) (peek '(1 2)) (peek []) (pop [1 2 3]) (pop '(1 2 3)) (rseq [1 2 3]) (rseq []) (try (pop []) (catch e :err)))
  > (println "maps" (find {:a 1} :a) (find {:a 1} :b) (key [:k :v]) (val [:k :v]) (array-map :a 1 :b 2) (update-keys {:a 1 :b 2} name) (update-vals {:a 1 :b 2} inc))
  > (println "transient" (persistent! (conj! (transient [1]) 2 3)) (persistent! (assoc! (transient {}) :a 1)) (dissoc! {:a 1 :b 2} :a) (disj! #{1 2} 1) (pop! [1 2]))
  > (println "fns" ((comparator <) 1 2) ((comparator <) 2 1) ((comparator <) 1 1) (sort (comparator >) [1 3 2]))
  > (println "fnil" ((fnil inc 0) nil) ((fnil + 10) nil 5) ((fnil + 1 2) nil nil 3))
  > (println "preds fn" ((every-pred odd? pos?) 3 5) ((every-pred odd? pos?) 3 4) ((some-fn odd? neg?) 2 -1) ((some-fn odd? neg?) 2 4) ((some-fn :a) {}))
  > (println "trampoline" (trampoline (fn f [n] (if (< n 3) (fn [] (f (+ n 1))) n)) 0) (trampoline + 1 2))
  > (println "bits" (bit-and 12 10) (bit-or 12 10) (bit-xor 12 10) (bit-not 0) (bit-and 7 3 1) (bit-shift-left 1 10) (bit-shift-right 1024 3) (bit-shift-right -8 1) (bit-and-not 15 5) (bit-set 0 3) (bit-clear 15 0) (bit-flip 5 0) (bit-test 5 2) (bit-test 5 1))
  > (println "hash" (= (hash [1 2]) (hash [1 2])) (= (hash "a") (hash "a")) (not= (hash 1) (hash 2)) (int? (hash {:a 1})))
  > (declare later)
  > (defn earlier [] (later))
  > (defn later [] :ok)
  > (defonce counter (atom 0))
  > (println "declare" (earlier) (deref counter))
  > (println "as->" (as-> 1 x (inc x) (* x 10) (- x 5)) (as-> [1 2 3] v (map inc v) (vec v)))
  > (println "cond->" (cond-> 1 true inc false (* 100) true (* 3)) (cond-> {} true (assoc :a 1) nil (assoc :b 2)) (cond->> [1 2 3] true (map inc) false (map dec)))
  > (println "some->" (some-> {:a {:b 1}} :a :b inc) (some-> {:a nil} :a :b inc) (some-> nil inc) (some->> [1 2 3] (map inc) (reduce +)) (some->> nil (map inc)))
  > (println "condp" (condp = 2 1 :a 2 :b 3 :c) (condp = 9 1 :a :default) (condp < 5 1 :small 10 :big) (try (condp = 5 1 :a) (catch e (:message e))))
  > (println "if-some" (if-some [x 0] [:yes x] :no) (if-some [x nil] [:yes x] :no) (if-some [x false] :found :none) (when-some [x 1] (inc x)) (when-some [x nil] 1))
  > (println "when-first" (when-first [x [10 20]] (* x 2)) (when-first [x []] 1))
  > (println "while" (let [n (atom 0)] (while (< (deref n) 5) (swap! n inc)) (deref n)))
  > (println "doseq nested" (let [out (atom [])] (doseq [x [1 2] :when (odd? x) y [:a :b]] (swap! out conj [x y])) (deref out)))
  > (println "for nested" (for [x (range 3) y (range 3) :when (< x y)] [x y]) (for [x [1 2] :let [y (* x 10)]] y))
  > (println "empty" (for [x []] x) (doseq [x []] 1) (for [x [1] y []] 1))
  > (println "range compat" (range 3) (reduce + (range 101)))
  > (println "case still" (case 2 1 :a 2 :b :c) (cond false 1 :else 2))
  > (println "fixes" (range 3 3 0) (letfn [(f [] 1)]) (locking 1) (get-in {:a {:b :c}} [:a :b :c]) (get-in {:a {:b :c}} [:a :b :c] :miss) (get-in {:a nil} [:a] :miss) (bit-test 9 63) (bit-test -1 63) (volatile? (volatile! 1)) (volatile? (atom 1)) (volatile? 1) (= (int -4611686018427387904.0) -4611686018427387904))
  > EOF
  $ clozy run test.clj
  map (11 22 33) ([1 3 5] [2 4 6]) (2) (2 3)
  range (0 1 2 3 4) (2 3 4) (0 3 6 9) (5 3 1) (0 0.25 0.5 0.75) ()
  ex m :why {:a 1}
  doseq [11 21 12 22]
  doseq when/let [0 4 16]
  for (1 4 9) ([1 :a] [1 :b] [2 :a] [2 :b]) (1 3) ([1 :a])
  preds true true false true false true true false true true false true
  preds2 false true true false true false true false true true true false true false
  ns a nil x true true true true true false true
  parse-boolean true false nil
  firsts 1 2 (2 3) (3) (2 3) ()
  list* (1 2 3 4) (1 2) (1) nil (1 2 3 4)
  take/drop (2 3) (1) nil (1 2) (1) (1 3 5) [(1 2) (3)] [(1 3) (4 5)]
  partition-by ([1 3] [2 4] [5]) ([a a] [b] [c]) ()
  dedupe (1 2 3 1) () true false true
  indexed (:b :d) ([0 :a] [1 :b])
  interleave (1 :a 2 :b 3 :c) (1 :a x 2 :b y) () (1 2)
  replace (:one :two 3) (:x :x) (7 7 7)
  keys bbb b b (1 2) ()
  reductions (1 3 6) (10 11 13 16) (0) (0)
  tree-seq ([1 [2 [3]] 4] 1 [2 [3]] 2 [3] 3 4) 3
  vec ops [2 3 4] [2 3] 3 1 nil [1 2] (2 3) (3 2 1) nil :err
  maps [:a 1] nil :k :v {:a 1, :b 2} {a 1, b 2} {:a 2, :b 3}
  transient [1 2 3] {:a 1} {:b 2} #{2} [1]
  fns -1 1 0 (3 2 1)
  fnil 1 15 6
  preds fn true false true false nil
  trampoline 3 3
  bits 8 14 6 -1 1 1024 128 -4 10 8 14 4 true false
  hash true true true true
  declare :ok 0
  as-> 15 [2 3 4]
  cond-> 6 {:a 1} (2 3 4)
  some-> 2 nil nil 9 nil
  condp :b :default :small no matching clause
  if-some [:yes 0] :no :found 2 nil
  when-first 20 nil
  while 5
  doseq nested [[1 :a] [1 :b]]
  for nested ([0 1] [0 2] [1 2]) (10 20)
  empty () nil ()
  range compat (0 1 2) 5050
  case still :b 2
  fixes () nil nil nil :miss nil false true true true false true

reduce, map, filter, mapv, filterv, some and every? read a vector by index. They
give the same as for other collections.

  $ cat > vec.clj <<'EOF'
  > (prn (reduce + []) (reduce + [5]) (reduce + [1 2 3]) (reduce + 10 []) (reduce + 10 [1 2]) (reduce conj [] [1 2]))
  > (prn (reduce (fn [a x] (if (> x 2) (reduced a) (+ a x))) 0 [1 2 3 4]) (reduce (fn [a x] (reduced :done)) [1 2 3]) (reduce + (reduced 7) [1 2]) (reduce + [(reduced 7)]))
  > (prn (map inc []) (map inc [1 2]) (filter odd? []) (filter odd? [1 2 3]) (mapv inc []) (mapv inc [1 2]) (filterv odd? [1 2 3]) (filterv odd? []))
  > (prn (some odd? []) (some odd? [2 3]) (some #(when (> % 1) (* % 10)) [1 2 3]) (every? odd? []) (every? odd? [1 3]) (every? odd? [1 2]))
  > (prn (reduce + (list 1 2 3)) (map inc '(1 2)) (some odd? '(2 3)) (reduce + (sorted-set 3 1 2)) (map inc (sorted-set 3 1)) (every? odd? #{1 3}))
  > (prn (try (reduce + [1 :a]) (catch e (:error e))) (map first [[1] [2]]) (map :a [{:a 1} {:a 2}]) (reduce max [3 1 4]))
  > EOF
  $ clozy vec.clj
  0 5 6 10 13 [1 2]
  3 :done 7 7
  () (2 3) () (1 3) [] [2 3] [1 3] []
  nil true 20 true true false
  6 (2 3) true 6 (2 4) true
  :TypeMismatch (1 2) (1 2) 4
