(def lines (chan 10))
(spawn (fn []
         (loop []
           (let [l (read-line)]
             (if (nil? l) (close! lines) (do (put! lines l) (recur)))))))
(println "total:"
         (loop [n 0]
           (let [l (take! lines)]
             (if (nil? l) n (do (println "got" l) (recur (+ n 1)))))))
