  $ . "$TESTDIR/../setup.sh"

More core macros.

  $ cat > test.clj <<'EOF'
  > (dotimes [i 3] (print i)) (println) (doseq [x [1 2]] (print x "")) (println)
  > EOF
  $ clozy run test.clj
  012
  1 2 

  $ cat > test.clj <<'EOF'
  > (println (if-let [x 5] (inc x) :none) (when-let [[a b] [1 2]] (+ a b)) (case 2 1 :one 2 :two :other) (case 9 1 :one :other))
  > EOF
  $ clozy run test.clj
  6 3 :two :other

  $ cat > test.clj <<'EOF'
  > (println (doto [] (conj 1)) (if-not false 1 2) (comment 1 2))
  > EOF
  $ clozy run test.clj
  [] 1 nil

letfn supports mutually recursive and multi-arity local functions.

  $ cat > test.clj <<'EOF'
  > (let [offset 10]
  >   (letfn [(my-even? [n] (if (zero? n) true (my-odd? (dec n))))
  >           (my-odd? [n] (if (zero? n) false (my-even? (dec n))))
  >           (add ([x] (+ x offset)) ([x y] (+ x y offset)))]
  >     (println (my-even? 6) (my-odd? 6) (my-even? 5) (my-odd? 5) (add 1) (add 1 2))))
  > (println (letfn [] :empty))
  > EOF
  $ clozy run test.clj
  true false false true 11 13
  :empty

defonce evaluates only when unbound, including after declare or 1-arg def.

  $ cat > test.clj <<'EOF'
  > (ns test.defs)
  > (def hits (atom 0))
  > (defonce a (swap! hits inc))
  > (defonce a (swap! hits inc))
  > (def nil-val nil)
  > (defonce nil-val (swap! hits inc))
  > (def false-val false)
  > (defonce false-val (swap! hits inc))
  > (declare fwd-a fwd-b)
  > (defn use-fwd [x] (+ (fwd-a x) fwd-b))
  > (defonce fwd-a inc)
  > (defonce fwd-a dec)
  > (def fwd-b)
  > (defonce fwd-b 10)
  > (def existing 42)
  > (def existing)
  > (defn in-body [v] (defonce body-v v) body-v)
  > (println a @hits nil-val false-val (use-fwd 5) existing (in-body :first) (in-body :second))
  > EOF
  $ clozy run test.clj
  1 1 nil false 16 42 :first :first

Multi-arity defn and defmacro accept a trailing attribute map.

  $ cat > test.clj <<'EOF'
  > (defn f "doc" ([x] x) ([x y] (+ x y)) {:attr 1})
  > (defmacro m "doc" ([x] `(+ ~x 1)) ([x y] `(+ ~x ~y)) {:attr 2})
  > (println (f 3) (f 3 4) (m 3) (m 3 4))
  > EOF
  $ clozy run test.clj
  3 7 4 7

doseq and for support :while, including nested loops and mixed modifiers.

  $ cat > test.clj <<'EOF'
  > (let [out (atom [])]
  >   (doseq [x (range 10) :while (< x 3)] (swap! out conj x))
  >   (println @out))
  > (println (for [x [1 2 3] y (range 5) :while (< y x)] [x y]))
  > (println (for [x (range 10) :when (odd? x) :while (< x 6)] x))
  > (println (for [x (range 10) :let [sq (* x x)] :while (< sq 20)] sq))
  > (let [checks (atom 0)]
  >   (println (for [x [1 2 3 4 5] :while (do (swap! checks inc) (< x 3))] x) @checks))
  > EOF
  $ clozy run test.clj
  [0 1 2]
  ([1 0] [2 0] [2 1] [3 0] [3 1] [3 2])
  (1 3 5)
  (0 1 4 9 16)
  (1 2) 3

catch accepts clozy's (catch e ...) and Clojure's (catch Class e ...).

  $ cat > test.clj <<'EOF'
  > (println
  >   (try (throw :a) (catch e e))
  >   (try (throw :b) (catch Exception e e))
  >   (try (throw :c) (catch java.lang.Exception e e))
  >   (try (throw :d) (catch js/Error e e))
  >   (try (throw :e) (catch :default e e)))
  > EOF
  $ clozy run test.clj
  :a :b :c :d :e
