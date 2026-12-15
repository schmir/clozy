;; Microbenchmarks for clozy's emitted bytecode and runtime.
;; Run with `just bench` (or `clozy run bench/micro.clj`).

(defn time-it [name f]
  (let [t0 (os/time)
        r (f)
        t1 (os/time)]
    (println name ":" (- t1 t0) "ms ->" r)))

;; 1. Recursive function (direct calls, arithmetic, compare, branch)
(defn fib [n]
  (if (< n 2)
    n
    (+ (fib (- n 1)) (fib (- n 2)))))

;; 2. Tight loop with arithmetic & recur (2 loop vars)
(defn sum-loop [n]
  (loop [i 0
         acc 0]
    (if (< i n)
      (recur (+ i 1) (+ acc i))
      acc)))

;; 3. Tight loop with 1 loop var
(defn count-loop [n]
  (loop [i 0]
    (if (< i n)
      (recur (+ i 1))
      i)))

;; 4. Closure / higher-order function calls (fn_call, helper, captures)
(defn make-adder [k]
  (fn [x] (+ x k)))

(defn hof-loop [n]
  (let [add3 (make-adder 3)]
    (loop [i 0
           acc 0]
      (if (< i n)
        (recur (+ i 1) (+ acc (add3 i)))
        acc))))

;; 5. Multi-var recur (4 loop vars)
(defn fib-iter [n]
  (loop [i 0
         a 0
         b 1
         c 0]
    (if (< i n)
      (recur (+ i 1) b (rem (+ a b) 1000000007) (+ c a))
      a)))

;; 6. Map / filter / reduce / collections
(defn coll-work [n]
  (let [xs (range n)]
    (reduce + 0 (map inc (filter (fn [x] (= (rem x 2) 0)) xs)))))

;; 7. Allocation churn
(defn alloc-churn [n]
  (loop [i 0
         last nil]
    (if (< i n)
      (recur (+ i 1) (assoc {:a i :b [i i i]} :c i))
      last)))

;; 8. Vector build & lookup
(defn vec-work [n]
  (let [v (loop [v []
                 i 0]
            (if (< i n) (recur (conj v i) (+ i 1)) v))]
    (loop [i 0
           s 0]
      (if (< i n) (recur (+ i 1) (+ s (nth v i))) s))))

;; 9. Direct tail-recursive helper calls
(defn tail-sum [n acc]
  (if (= n 0)
    acc
    (tail-sum (- n 1) (+ acc n))))

(defn tail-bench [reps]
  (loop [i 0
         s 0]
    (if (< i reps)
      (recur (+ i 1) (+ s (tail-sum 200 0)))
      s)))

;; 10. Equality, predicates, keywords, map access
(defn map-lookup [n]
  (let [m {:a 1 :b 2 :c 3 :d 4 :e 5}]
    (loop [i 0
           acc 0]
      (if (< i n)
        (recur (+ i 1) (+ acc (if (nil? (:x m)) (+ (:a m) (:e m)) 0)))
        acc))))

(time-it "fib(32)         " (fn [] (fib 32)))
(time-it "sum-loop(2M)    " (fn [] (sum-loop 2000000)))
(time-it "count-loop(4M)  " (fn [] (count-loop 4000000)))
(time-it "hof-loop(1M)    " (fn [] (hof-loop 1000000)))
(time-it "fib-iter(2M)    " (fn [] (fib-iter 2000000)))
(time-it "coll-work(200k) " (fn [] (coll-work 200000)))
(time-it "alloc(500k)     " (fn [] (count (alloc-churn 500000))))
(time-it "vec-work(300k)  " (fn [] (vec-work 300000)))
(time-it "tail-bench(5k)  " (fn [] (tail-bench 5000)))
(time-it "map-lookup(500k)" (fn [] (map-lookup 500000)))
