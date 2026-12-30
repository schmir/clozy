  $ . "$TESTDIR/../setup.sh"

A vector built at once is the same as one built with conj. The sizes are
around the points where the tree grows: 32 (a full tail), 64, 1024 + 32,
32768 + 32.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (defn by-conj [n] (loop [i 0 acc []] (if (< i n) (recur (+ i 1) (conj acc i)) acc)))
  > (defn check [n]
  >   (let [a (vec (range n))
  >         b (by-conj n)
  >         more (+ n 70)
  >         a2 (loop [i n acc a] (if (< i more) (recur (+ i 1) (conj acc i)) acc))
  >         b2 (by-conj more)]
  >     [(= a b) (count a) (if (pos? n) (nth a (- n 1)) :none) (= a2 b2) (nth a2 (- more 1))
  >      (if (pos? n) (= (assoc a (- n 1) :x) (assoc b (- n 1) :x)) true)
  >      (if (pos? n) (= (subvec a 0 (- n 1)) (subvec b 0 (- n 1))) true)]))
  > (doseq [n [0 1 31 32 33 63 64 65 1023 1024 1025 1056 1057 2000 32767 32768 32769 32800 32801]]
  >   (let [r (check n)]
  >     (when-not (and (first r) (nth r 3) (nth r 5) (nth r 6)) (println "WRONG" n r))))
  > (println (check 1057) (check 32801))
  > (println (reduce + (map count (str/split (str/join "," (range 5000)) ","))))
  > EOF
  $ clozy run test.clj
  [true 1057 1056 true 1126 true true] [true 32801 32800 true 32870 true true]
  18890
