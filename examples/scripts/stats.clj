; A file for examples/load.clj. It is compiled when the program loads it, and
; it has its own copy of the core library.
(defn mean [xs] (/ (reduce + xs) (count xs)))
(defn spread [xs] (- (apply max xs) (apply min xs)))
(defn- secret [] :hidden)
