  $ . "$TESTDIR/../setup.sh"

User macros and syntax-quote.

  $ cat > test.clj <<'EOF'
  > (defmacro unless [test & body] `(if ~test nil (do ~@body)))
  > (defmacro swap2 [a b] `(let [t# ~a] [~b t#]))
  > (defmacro twice [form] `(do ~form ~form))
  > (println (unless false 1 2) (unless true 1) (swap2 1 2))
  > (twice (println "hi"))
  > (let [t# 5] (println (swap2 t# 7)))
  > EOF
  $ clozy run test.clj
  2 nil [2 1]
  hi
  hi
  [7 5]

  $ cat > test.clj <<'EOF'
  > (defmacro my-or [& forms] (if (seq forms) `(let [v# ~(first forms)] (if v# v# (my-or ~@(rest forms)))) nil))
  > (defmacro tags [& names] (vec (map keyword names)))
  > (println (my-or nil false 3) (tags a b c))
  > EOF
  $ clozy run test.clj
  3 [:a :b :c]

A syntax-quoted list with an empty splice is an empty list, not nil:

  $ cat > test.clj <<'EOF'
  > (let [xs []]
  >   (prn `(~@xs) `(1 ~@xs) `(~@xs 2 ~@xs) (nil? `(~@xs)) (nil? `[~@xs])))
  > (let [apply 1 xs [3]] (prn `(~@xs 4)))
  > EOF
  $ clozy run test.clj
  () (1) (2) false false
  (3 4)

A top-level do keeps its other forms when it defines a macro:

  $ cat > test.clj <<'EOF'
  > (do
  >   (defmacro m [x] `(+ ~x 1))
  >   (def y (m 41)))
  > (println y)
  > (defmacro both [] `(do (defmacro inner [] 5) (def z (inner))))
  > (both)
  > (println z)
  > (do (def a 1) (defmacro dm [] 7) (def b (dm)) (println a b))
  > EOF
  $ clozy run test.clj
  42
  5
  1 7
