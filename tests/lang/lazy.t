  $ . "$TESTDIR/../setup.sh"

A lazy sequence exists only for an infinite source. Functions that read it
give a lazy sequence, unless the result is finite.

  $ cat > test.clj <<'EOF'
  > (prn (take 5 (range)) (take 3 (repeat :x)) (take 5 (iterate inc 0)))
  > (prn (take 7 (cycle [1 2 3])))
  > (prn (take 5 (filter even? (map inc (range)))))
  > (prn (take 4 (concat [:a :b] (range))))
  > (prn (take 4 (map + (range) (range))) (take 4 (map + [1 2 3 4 5] (range))))
  > (prn (take 3 (interleave (range) (repeat :x))))
  > (prn (take 3 (partition 2 (range))) (take 3 (partition-all 2 (range))))
  > (prn (take 4 (reductions + (range))) (take 4 (mapcat (fn [x] [x x]) (range))))
  > (prn (take 3 (take-nth 3 (range))) (take 3 (dedupe (map #(quot % 2) (range)))))
  > (prn (take 3 (keep #(when (odd? %) (* % %)) (range))))
  > (prn (take 3 (drop 5 (range))) (take 3 (drop-while #(< % 10) (range))))
  > (prn (take-while #(< % 4) (range)) (some #(> % 5) (range)))
  > (prn (nth (range) 7) (apply + (take 4 (range))) (zipmap [:a :b :c] (range)))
  > (prn (reduce (fn [a x] (if (> x 10) (reduced a) (+ a x))) 0 (range)))
  > (prn (into [] (take 3) (range)) (vec (take 3 (map str (range)))))
  > (doseq [x (range) :while (< x 3)] (prn x))
  > EOF
  $ clozy test.clj
  (0 1 2 3 4) (:x :x :x) (0 1 2 3 4)
  (1 2 3 1 2 3 1)
  (2 4 6 8 10)
  (:a :b 0 1)
  (0 2 4 6) (1 3 5 7)
  (0 :x 1)
  ([0 1] [2 3] [4 5]) ([0 1] [2 3] [4 5])
  (0 1 3 6) (0 0 1 1)
  (0 3 6) (0 1 2)
  (1 9 25)
  (5 6 7) (10 11 12)
  (0 1 2 3) true
  7 6 {:a 0, :b 1, :c 2}
  55
  [0 1 2] ["0" "1" "2"]
  0
  1
  2

A lazy sequence runs its body once, and only when it is read. take does not
read more than it gives.

  $ cat > test.clj <<'EOF'
  > (def n (atom 0))
  > (prn (take 3 (repeatedly #(swap! n inc))) @n)
  > (def l (lazy-seq (println "run") (cons 1 nil)))
  > (prn (first l) (first l) (vec l) (count l))
  > (prn (take 3 (lazy-seq (lazy-seq (range)))))
  > EOF
  $ clozy test.clj
  (1 2 3) 3
  run
  1 1 [1] 1
  (0 1 2)

The printer shows the items that are made, and ... for the rest. It does not
make more.

  $ cat > test.clj <<'EOF'
  > (prn (range) (cons 0 (range)) (str (cons 0 (range))))
  > (let [r (range)] (first (next (next r))) (prn r))
  > (prn (seq (range)) (empty? (range)) (take 2 (range)))
  > EOF
  $ clozy test.clj
  (...) (0 ...) "(0 ...)"
  (0 1 2 ...)
  (0 ...) false (0 1)

A lazy sequence is sequential, and equal to a list or vector with the same
items.

  $ cat > test.clj <<'EOF'
  > (def l (lazy-seq (cons 1 nil)))
  > (prn (sequential? l) (coll? l) (= l [1]) (= [1] l) (= (hash l) (hash [1])))
  > (prn (seq? l) (list? l) (seq? (range)) (seq? (sorted-set 1)) (seq? [1]) (seq? '(1)))
  > (prn (cons 0 l) (conj l 2))
  > EOF
  $ clozy test.clj
  true true true true true
  true true true false false true
  (0 1) (2 1)

A for is lazy when a collection is lazy, and eager otherwise.

  $ cat > test.clj <<'EOF'
  > (prn (take 5 (for [x (range) :when (odd? x)] x)))
  > (prn (take 5 (for [x (range) :while (< x 100) :let [y (* x x)] :when (even? y)] y)))
  > (prn (take 4 (for [x [1 2] y (range)] [x y])))
  > (prn (take 4 (for [x (range) y [:a :b]] [x y])))
  > (prn (take 3 (for [x (range) :while true] x)))
  > (prn (for [x (range 5) :while (< x 3)] (do (print "e") x)))
  > (prn (for [x [1 2 3] y [:a :b] :when (not= x 2)] [x y]))
  > (prn (for [x [1] y []] y) (for [x (range 3) :while false] x))
  > EOF
  $ clozy test.clj
  (1 3 5 7 9)
  (0 4 16 36 64)
  ([1 0] [1 1] [1 2] [1 3])
  ([0 :a] [0 :b] [1 :a] [1 :b])
  (0 1 2)
  eee(0 1 2)
  ([1 :a] [1 :b] [3 :a] [3 :b])
  () ()

A lazy sequence made from another one costs the same for each item, also far
from the start.

  $ cat > test.clj <<'EOF'
  > (prn (nth (map inc (range)) 5000) (count (take 10000 (filter even? (range)))))
  > (prn (nth (cycle [1 2 3]) 5000) (take 2 (cycle [])) (take 3 (cycle (range 2))))
  > (prn (nth (interleave (range) (repeat :x)) 5001) (nth (mapcat (fn [x] [x x]) (range)) 5000))
  > (def n (atom 0))
  > (prn (take 2 (map (fn [x] (swap! n inc) x) (range))) @n)
  > (prn (nth (range) -1 :d) (nth (range) 3 :d))
  > EOF
  $ clozy test.clj
  5001 10000
  3 () (0 1 0)
  :x 2500
  (0 1) 2
  :d 3
