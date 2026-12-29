  $ . "$TESTDIR/../setup.sh"

Core macros and functions.

  $ cat > test.clj <<'EOF'
  > (println (when true 1 2) (when false 1) (cond false 1 true 2) (cond false 1))
  > EOF
  $ clozy run test.clj
  2 nil 2 nil

  $ cat > test.clj <<'EOF'
  > (println (and 1 2 3) (and 1 nil 3) (or nil false 4) (or) (and))
  > EOF
  $ clozy run test.clj
  3 nil 4 nil true

  $ cat > test.clj <<'EOF'
  > (println (-> 5 (+ 1) (* 2)) (->> [1 2 3] (map inc) (reduce +)))
  > EOF
  $ clozy run test.clj
  12 9

  $ cat > test.clj <<'EOF'
  > (println (map inc [1 2 3]) (filter odd? (range 10)) (reverse [1 2 3]) (take 2 [1 2 3]))
  > EOF
  $ clozy run test.clj
  (2 3 4) (1 3 5 7 9) (3 2 1) (1 2)

A let that shadows a loop variable around recur does not change the loop test:

  $ cat > test.clj <<'EOF'
  > (println (loop [i 0] (if (< i 5) (let [j i i 100] (recur (inc j))) i)))
  > (println (loop [i 0] (if (< i 5) (let [j i < >] (recur (inc j))) i)))
  > (defn f [i] (if (< i 5) (let [j i i 100] (recur (inc j))) i))
  > (println (f 0))
  > (println (loop [i 0] (if (= i 5) i (let [j i i 100] (recur (inc j))))))
  > (println (loop [i 0] (if (> 5 i) (let [j i i 100] (recur (inc j))) i)))
  > EOF
  $ clozy run test.clj
  5
  5
  5
  5
  5

The args of recur are computed from left to right:

  $ cat > test.clj <<'EOF'
  > (println (loop [a 1 b 2]
  >   (if (= a 1)
  >     (recur (do (println 1) 3) (do (println 2) a))
  >     [a b])))
  > (println (loop [a 1 b 2 n 0]
  >   (if (< n 2)
  >     (recur (do (print "x") b) (do (print "y") (+ a b)) (inc n))
  >     [a b])))
  > EOF
  $ clozy run test.clj
  1
  2
  [3 1]
  xyxy[3 5]

An = on an IEquiv instance runs program code, so recur keeps the order:

  $ cat > test.clj <<'EOF'
  > (defrecord R [x])
  > (extend-protocol IEquiv R (-equiv [a b] (println "eq" (:x a) (:x b)) true))
  > (def r (->R 9))
  > (println (loop [a (->R 1) b (->R 2) n 0]
  >   (if (< n 1)
  >     (recur (= r (->R 3)) (= a (->R 4)) (inc n))
  >     [a b])))
  > EOF
  $ clozy run test.clj
  eq 9 3
  eq 1 4
  [true true]
