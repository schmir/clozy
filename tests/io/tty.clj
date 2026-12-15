(def lines (chan))
(spawn (fn []
         (loop []
           (let [l (read-line)]
             (if (nil? l) (close! lines) (do (put! lines l) (recur)))))))
(def worker (spawn (fn [] (reduce + (range 50000)))))
(println "tty?" "worker says" (take! worker))
(println "first line:" (take! lines))
(println "second line:" (take! lines))
