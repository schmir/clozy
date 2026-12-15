; Allocates a lot of short-lived maps and vectors. Memory stays small,
; because the collector frees them. Run with --gc-stats to see the numbers.
(defn churn [n]
  (loop [i 0
         last nil]
    (if (< i n)
      (recur (+ i 1) (assoc {:a i :b [i i i]} :c i))
      last)))

(def keep {:answer [42]})
(println "last:" (churn 3000000))
(println "kept:" keep)
