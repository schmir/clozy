; Rest parameters
(defn sum [& nums] (apply + nums))
(defn greet [greeting & names]
  (println greeting (count names) "names:" names))

(println "sum:" (sum 1 2 3 4 5) (sum))
(greet "hello" "ada" "grace" "alan")
(greet "hello")

; Seqs work on vectors, lists and maps
(println "first/rest:" (first [1 2 3]) (rest [1 2 3]) (next [1]) (rest [1]))
(println "cons:" (cons 0 [1 2]) (conj (list 2 3) 1) (list))
(println "map seq:" (seq {:a 1 :b 2}))
(println "equal:" (= [1 2 3] (list 1 2 3)) (= () []))

; The core library
(println "range:" (range 5) (range 2 6))
(println "map:" (map inc (range 5)))
(println "filter:" (filter (fn [x] (< 2 x)) (range 6)))
(println "reduce:" (reduce + (range 101)) (reduce + 1000 [1 2 3]))
(println "take/drop:" (take 3 (range 10)) (drop 7 (range 10)))
(println "concat/into:" (concat [1 2] (list 3) [4]) (into {} [[:a 1] [:b 2]]))
(println "reverse:" (reverse [1 2 3]))

(defn squares-sum [n]
  (reduce + (map (fn [x] (* x x)) (range 1 (inc n)))))
(println "sum of squares to 100:" (squares-sum 100))
