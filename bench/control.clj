;; Microbenchmarks for exceptions and green threads.

(defn time-it [name f]
  (let [t0 (os/time)
        r (f)
        t1 (os/time)]
    (println name ":" (- t1 t0) "ms ->" r)))

;; 1. A try on the normal path: nothing is thrown.
(defn try-loop [n]
  (loop [i 0
         acc 0]
    (if (< i n)
      (recur (+ i 1) (+ acc (try (+ i 1) (catch e 0))))
      acc)))

;; 2. Throw and catch in the same function.
(defn throw-loop [n]
  (loop [i 0
         acc 0]
    (if (< i n)
      (recur (+ i 1) (+ acc (try (throw i) (catch e e))))
      acc)))

;; 3. Throw through 20 frames.
(defn deep [d x]
  (if (= d 0)
    (throw x)
    (+ 1 (deep (- d 1) x))))

(defn deep-loop [n]
  (loop [i 0
         acc 0]
    (if (< i n)
      (recur (+ i 1) (+ acc (try (deep 20 i) (catch e e))))
      acc)))

;; 4. A runtime error in a builtin, caught. The error is a map.
(defn error-loop [n]
  (let [v [1 2 3]]
    (loop [i 0
           acc 0]
      (if (< i n)
        (recur (+ i 1) (+ acc (try (nth v 5) (catch e (count e)))))
        acc))))

;; 5. Two threads pass a number back and forth on unbuffered channels.
(defn ping-pong [n]
  (let [a (chan)
        b (chan)
        t (spawn (fn []
                   (loop []
                     (let [x (take! a)]
                       (if (nil? x)
                         0
                         (do (put! b (+ x 1)) (recur)))))))]
    (loop [i 0
           acc 0]
      (if (< i n)
        (do (put! a i) (recur (+ i 1) (+ acc (take! b))))
        (do (close! a) acc)))))

;; 6. 100 threads, each yields n times.
(defn yield-loop [n]
  (let [ts (loop [k 0
                  acc []]
             (if (< k 100)
               (recur (+ k 1)
                      (conj acc
                            (spawn (fn []
                                     (loop [i 0]
                                       (if (< i n)
                                         (do (yield) (recur (+ i 1)))
                                         i))))))
               acc))]
    (loop [k 0
           sum 0]
      (if (< k 100)
        (recur (+ k 1) (+ sum (take! (nth ts k))))
        sum))))

(time-it "try-loop(2M)    " (fn [] (try-loop 2000000)))
(time-it "throw-loop(200k)" (fn [] (throw-loop 200000)))
(time-it "deep-loop(100k) " (fn [] (deep-loop 100000)))
(time-it "error-loop(100k)" (fn [] (error-loop 100000)))
(time-it "ping-pong(200k) " (fn [] (ping-pong 200000)))
(time-it "yield-loop(10k) " (fn [] (yield-loop 10000)))
