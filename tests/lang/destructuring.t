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

A map pattern on a seq takes the seq as key-value pairs, as for a rest
parameter. A seq with one item is the map itself, and an empty seq is an
empty map.

  $ cat > test.clj <<'EOF'
  > (defn f [x & {:keys [a b] :or {b 9}}] [x a b])
  > (prn (f 0 :a 1) (f 0 :a 1 :b 2) (f 0 {:a 3}) (f 0))
  > (prn ((fn [& {:as m}] m) :a 1 :b 2) ((fn [& {:strs [a]}] a) "a" 1))
  > (prn (let [[x & {:keys [a]}] [0 :a 1]] [x a]) (let [{:keys [a]} '(:a 1)] a))
  > (prn (let [{:keys [a] :as m} [:a 1]] [a m]))
  > (prn (apply (fn [& {:keys [a]}] a) :a (lazy-seq [5 :b 6])))
  > EOF
  $ clozy run test.clj
  [0 1 9] [0 1 2] [0 3 9] [0 nil 9]
  {:a 1, :b 2} 1
  [0 1] 1
  [nil [:a 1]]
  5

An odd number of keyword arguments is an error. A value that is not a seq is
not changed: a vector or nil has no keys, and a local named seq? does not
break a map pattern.

  $ cat > test.clj <<'EOF'
  > (defn f [& {:keys [a]}] a)
  > (prn (try (f :a 1 :b) (catch :default e (:error e))))
  > (prn (let [{:syms [a]} {'a 1}] a))
  > (prn (let [{:keys [a] :or {a 7}} [1 2]] a) (let [{:keys [a] :or {a 7}} nil] a))
  > (prn (let [{:keys [a]} '({:a 4})] a) (let [{:keys [a]} '()] a))
  > (let [seq? (fn [x] false)] (prn (let [{:keys [a]} {:a 5}] a)))
  > (def n (atom 0))
  > (prn (let [{:keys [a]} (do (swap! n inc) '(:a 1))] [a @n]))
  > EOF
  $ clozy run test.clj
  :OddMap
  1
  7 7
  4 nil
  5
  [1 1]

A loop binds in order, so a later value sees the names of an earlier pattern.
It expands as the loop macro of Clojure does, so a plain name after a pattern
that binds the same name gets the value of the pattern:

  $ cat > test.clj <<'EOF'
  > (println (loop [[a b] [1 2] c (+ a b)] c))
  > (println (loop [[a] [1] a 2] a))
  > (println (loop [[x & more] [1 2 3] acc []] (if x (recur more (conj acc x)) acc)))
  > (println (loop [i 0 [p q] [1 2]] (if (< i 2) (recur (inc i) [q (+ p q)]) [i p q])))
  > (println (loop [a 1 [b] [a]] (if (< b 3) (recur (inc a) [(+ a 5)]) [a b])))
  > EOF
  $ clozy run test.clj
  3
  1
  [1 2 3]
  [2 3 5]
  [2 6]

A key expression of a map pattern is expanded, so it can use a macro, a global
of the namespace and a renamed local. A qualified name in :keys, :strs or :syms
looks up the whole name and binds the name part, as in Clojure.

  $ cat > test.clj <<'EOF'
  > (ns app)
  > (def kk :a)
  > (println (let [{x (-> :a) y kk} {:a 5}] [x y]))
  > (println (let [if :a {x (if true if :b)} {:a 5}] x))
  > (println (let [{:keys [foo/bar a] :or {bar 9}} {:a 1}] [bar a]))
  > (println (let [{:keys [foo/bar]} {:foo/bar 42}] bar))
  > (println (let [{:syms [foo/bar]} {'foo/bar 43}] bar))
  > (println (let [{:strs [foo/bar]} {"foo/bar" 44}] bar))
  > EOF
  $ clozy run test.clj
  [5 5]
  5
  [9 1]
  42
  43
  44
