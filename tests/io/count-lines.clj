(println (loop [n 0] (if (read-line) (recur (inc n)) n)))
