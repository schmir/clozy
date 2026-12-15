  $ . "$TESTDIR/../setup.sh"

The empty list is not nil.

  $ cat > test.clj <<'EOF'
  > (println () (list) '() (rest [1]) (rest (list 1 2)) (empty [1 2]) (empty (list 1)) (map inc []) (filter odd? []))
  > EOF
  $ clozy run test.clj
  () () () () (2) [] () () ()

  $ cat > test.clj <<'EOF'
  > (println (nil? ()) (if () :truthy :falsy) (if nil :truthy :falsy) (= () []) (= () nil) (seq? ()) (count ()) (empty? ()) (seq ()) (first ()) (next ()))
  > EOF
  $ clozy run test.clj
  false :truthy :falsy true false true 0 true nil nil nil

  $ cat > test.clj <<'EOF'
  > (println (conj () 1 2) (cons 1 ()) (apply + ()) (vec ()) (into [] ()) (str ()) (pr-str '(a ())))
  > EOF
  $ clozy run test.clj
  (2 1) (1) 0 [] [] () (a ())

  $ cat > test.clj <<'EOF'
  > (defmacro empty-form [] '()) (defmacro takes [x] (if (= x ()) :empty :other)) (println (empty-form) (takes ()) (takes (a)))
  > EOF
  $ clozy run test.clj
  () :empty :other
