; Green threads and channels. All threads run on one OS thread. A thread that
; has to wait lets the others run, also when it waits for input or output.

; spawn runs a function in a new thread. It returns a channel that gets the
; value of the function.
(def answer (spawn (fn [] (reduce + (range 1 101)))))
(println "sum of 1 to 100:" (take! answer))

; A producer and a consumer, with a buffered channel between them.
; close! tells the consumer that there is nothing more.
(def numbers (chan 4))
(spawn (fn []
         (loop [i 1]
           (if (< i 11)
             (do (put! numbers (* i i)) (recur (+ i 1)))
             (close! numbers)))))
(println "squares:"
         (loop [acc []]
           (let [n (take! numbers)]
             (if (nil? n) acc (recur (conj acc n))))))

; Three workers take jobs from one channel and send results to another.
(def jobs (chan))
(def results (chan))
(defn worker [id]
  (spawn (fn []
           (loop []
             (let [n (take! jobs)]
               (when n
                 (put! results [id (* n n)])
                 (recur)))))))
(map worker (range 3))
(spawn (fn []
         (loop [i 1]
           (if (< i 13)
             (do (put! jobs i) (recur (+ i 1)))
             (close! jobs)))))
(println "sum of squares of 1 to 12, from 3 workers:"
         (loop [n 0
                sum 0]
           (if (< n 12)
             (recur (+ n 1) (+ sum (second (take! results))))
             sum)))

; yield gives the other threads a turn. These two take turns.
(def log (chan 20))
(defn ticker [tag]
  (spawn (fn []
           (loop [i 0]
             (when (< i 3)
               (put! log tag)
               (yield)
               (recur (+ i 1)))))))
(def a (ticker :a))
(def b (ticker :b))
(take! a)
(take! b)
(close! log)
(println "taking turns:"
         (loop [acc []]
           (let [t (take! log)]
             (if (nil? t) acc (recur (conj acc t))))))

; Reading input does not stop the other threads. Try:
;   (sleep 2; echo hello) | clozy run examples/threads.clj
; The worker below runs while the reader waits for a line.
(def line (spawn (fn [] (read-line))))
(def busy (spawn (fn [] (reduce + (range 200000)))))
(println "worked:" (take! busy))
(println "line:" (take! line))
