  $ . "$TESTDIR/../setup.sh"

Destructuring in let, fn, loop and map patterns.

  $ cat > test.clj <<'EOF'
  > (let [[a b & more] [1 2 3 4] {:keys [x y] :or {y 9}} {:x 5}] (println a b more x y))
  > EOF
  $ clozy run test.clj
  1 2 (3 4) 5 9

  $ cat > test.clj <<'EOF'
  > (defn f [[a b] {:keys [c]}] [a b c]) (println (f [1 2] {:c 3}))
  > EOF
  $ clozy run test.clj
  [1 2 3]

  $ cat > test.clj <<'EOF'
  > (println (loop [[x & xs] [1 2 3] acc 0] (if x (recur xs (+ acc x)) acc)))
  > EOF
  $ clozy run test.clj
  6

  $ cat > test.clj <<'EOF'
  > (println (map (fn [[k v]] (+ k v)) [[1 2] [3 4]]) (let [{:strs [a] :as m} {"a" 1}] [a m]))
  > EOF
  $ clozy run test.clj
  (3 7) [1 {a 1}]
