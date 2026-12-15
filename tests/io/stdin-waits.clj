; One thread waits for input that never comes. The others must go on.
(spawn (fn [] (read-line)))
(println "computed:" (take! (spawn (fn [] (reduce + (range 100000))))))
