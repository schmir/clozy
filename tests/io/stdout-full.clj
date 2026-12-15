; One thread writes more than a pipe holds, to a reader that does not read.
; The others must go on, and the program must end. With the argument wait, the
; main thread also waits for the writer. Then every line arrives when the reader
; reads.
(def writer
  (spawn (fn [] (loop [i 0] (if (< i 200000) (do (println "line" i) (recur (+ i 1))) nil)))))
(def r (take! (spawn (fn [] (reduce + (range 100000))))))
(when (= (first (command-line-args)) "wait") (take! writer))
