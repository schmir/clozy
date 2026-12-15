  $ . "$TESTDIR/../setup.sh"

reduced, transduce, completing, cat, into/sequence with xforms, and
1-arity transducers.

  $ cat > test.clj <<'EOF'
  > (println "reduced"
  >   (reduced? (reduced 1))
  >   (reduced? 1)
  >   (unreduced (reduced 1))
  >   (unreduced 1)
  >   (unreduced (ensure-reduced (reduced 2)))
  >   (unreduced (ensure-reduced 2)))
  > (let [n (atom 0)]
  >   (println "early"
  >     (reduce (fn [acc x] (swap! n inc) (if (= x 3) (reduced acc) (+ acc x))) 0 [1 2 3 4 5])
  >     @n))
  > (let [n (atom 0)]
  >   (println "reduce-kv"
  >     (reduce-kv (fn [acc k v] (swap! n inc) (if (= k 1) (reduced [acc k v]) (+ acc v))) 0 [10 20 30])
  >     @n))
  > (let [n (atom 0)]
  >   (println "run!"
  >     (run! (fn [x] (swap! n inc) (when (= x 2) (reduced :stop))) [1 2 3 4])
  >     @n))
  > (println "transduce"
  >   (transduce (map inc) + [1 2 3])
  >   (transduce (map inc) + 10 [1 2 3])
  >   (transduce (comp (filter odd?) (map #(* % 10))) conj [] (range 6))
  >   (transduce (map inc) (completing + #(* % 2)) 0 [1 2 3]))
  > (println "into/seq"
  >   (into)
  >   (into [1])
  >   (into [] (comp (remove even?) (take 3)) (range 10))
  >   (into {} (map (fn [x] [x (* x x)])) [1 2 3])
  >   (sequence)
  >   (sequence (comp (drop 2) (take-while #(< % 6))) (range 10)))
  > (println "seq-multi"
  >   (sequence (map +) [1 2 3] [10 20])
  >   (sequence (map vector) [1 2 3] [:a :b] ["x" "y" "z"])
  >   (sequence (comp (map +) (take 2)) [1 2 3] [10 20 30])
  >   (sequence (comp (map +) (partition-all 2)) [1 2 3] [10 20 30])
  >   (sequence (mapcat list) [1 2] [:a :b])
  >   (sequence (map +) [1 2] [])
  >   (sequence (map +) [1 2] nil))
  > (println "xforms1"
  >   (into [] (drop-while #(< % 3)) [1 2 3 1 4])
  >   (into [] cat [[1 2] [3] [] [4 5]])
  >   (into [] (mapcat (fn [x] [x (* x 10)])) [1 2 3])
  >   (into [] (keep #(when (odd? %) (* % 2))) (range 6))
  >   (into [] (keep-indexed (fn [i x] (when (even? i) x))) [:a :b :c :d])
  >   (into [] (map-indexed vector) [:a :b :c]))
  > (println "xforms2"
  >   (into [] (distinct) [1 2 1 3 2 4])
  >   (into [] (dedupe) [1 1 2 2 2 1 3 3])
  >   (into [] (interpose :x) [1 2 3])
  >   (into [] (take-nth 2) (range 7))
  >   (into [] (take-nth -2) (range 7))
  >   (try (into [] (take-nth 0) (range 3)) (catch e (:error e))))
  > (println "xforms3"
  >   (into [] (partition-all 2) [1 2 3 4 5])
  >   (into [] (partition-by odd?) [1 3 2 4 5])
  >   (into [] (replace {:a 1 :b 2}) [:a :c :b])
  >   (into [] (random-sample 0) [1 2 3])
  >   (into [] (random-sample 1) [1 2 3]))
  > EOF
  $ clozy run test.clj
  reduced true false 1 1 2 2
  early 3 3
  reduce-kv [10 1 20] 2
  run! nil 2
  transduce 9 19 [10 30 50] 18
  into/seq [] [1] [1 3 5] {1 1, 2 4, 3 9} () (2 3 4 5)
  seq-multi (11 22) ([1 :a x] [2 :b y]) (11 22) ([11 22] [33]) (1 :a 2 :b) () ()
  xforms1 [3 1 4] [1 2 3 4 5] [1 10 2 20 3 30] [2 6 10] [:a :c] [[0 :a] [1 :b] [2 :c]]
  xforms2 [1 2 3 4] [1 2 1 3] [1 :x 2 :x 3] [0 2 4 6] [0 2 4 6] :DivideByZero
  xforms3 [[1 2] [3 4] [5]] [[1 3] [2 4] [5]] [1 :c 2] [] [1 2 3]
