; Macros run at compile time. They get code as data and return code.

(defmacro unless [test & body]
  `(if ~test nil (do ~@body)))

; name# makes a symbol that no other code can use by accident.
(defmacro with-log [label & body]
  `(do
     (println "start" ~label)
     (let [result# (do ~@body)]
       (println "end  " ~label "=>" result#)
       result#)))

(defmacro defconst [name value]
  `(def ~name ~value))

; A macro can compute with the core library while it expands.
(defmacro sum-of-squares [& xs]
  (reduce + (map (fn [x] (* x x)) xs)))

; Unrolls a loop at compile time: (repeat-do 3 (println "hi")).
(defmacro repeat-do [n & body]
  `(do ~@(apply concat (map (fn [_] body) (range n)))))

(defconst answer 42)
(println "answer:" answer)
(println (unless false "ran the body"))
(println "unless true:" (unless true "never"))
(println "sum of squares, computed at compile time:" (sum-of-squares 1 2 3 4))

(with-log "adding" (+ 1 2))

(repeat-do 3 (println "hi"))

; The macros that come with the core library.
(println "cond:"
         (cond
           (< 5 3)
             :small
           (< 5 10)
             :medium
           :else
             :large))
(println "and/or:" (and 1 2 3) (and 1 nil 3) (or nil false 7))
(println "->:" (-> 5 inc (+ 10)))
(println "->>:" (->> (range 10) (filter (fn [x] (< x 5))) (map inc) (reduce +)))
(println "quote:" '(a b [c d] {:k e}) (quote sym) `(1 ~(+ 1 1) ~@(list 3 4)))

; A local variable hides a macro with the same name.
(println "shadowing:" (let [unless (fn [a b] "the local function")] (unless 1 2)))
