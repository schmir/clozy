(defn fib [n]
  (if (< n 2)
    n
    (+ (fib (- n 1)) (fib (- n 2)))))

(defn sum-to [n]
  (loop [i 1
         acc 0]
    (if (< n i)
      acc
      (recur (+ i 1) (+ acc i)))))

(defn adder [n] (fn [x] (+ x n)))

(println "fib 25 =" (fib 25))
(println "sum 1..100000 =" (sum-to 100000))
(println "closure:" ((adder 10) 5))
(println (let [a 1 b (+ a 1)] (* a b 21)))
