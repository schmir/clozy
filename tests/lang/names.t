name gives the name of a symbol or keyword without its namespace, and
namespace gives the namespace. As in Clojure, the namespace ends at the
first /. symbol and keyword also take a namespace and a name.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (println (pr-str (map name ['p/x :a.b/c 'x :x "s/t" '/ (symbol "a/b/c")])))
  > (println (pr-str (map namespace ['p/x :a.b/c 'x :x '/ (symbol "a/b/c")])))
  > (println (pr-str [(symbol "a" "b") (symbol nil "b") (keyword "a" "b") (keyword nil "b")]))
  > (println (= 'a/b (symbol "a" "b")) (= :a/b (keyword "a" "b")) (qualified-symbol? 'a/b))
  > EOF
  $ clozy run main.clj
  ("x" "c" "x" "x" "s/t" "/" "b/c")
  ("p" "a.b" nil nil nil "a")
  [a/b b :a/b :b]
  true true true

Only the symbol / has no namespace, so a namespace or a name can be empty.
(keyword nil) is nil, and namespace takes only a symbol or a keyword.

  $ cat > edges.clj <<'EOF'
  > (println (pr-str [(keyword nil) (namespace (keyword "" "hi")) (name (keyword "" "hi")) (namespace (symbol "a/")) (name (symbol "a/"))]))
  > (println (try (namespace nil) (catch e (:error e))) (try (namespace "a/b") (catch e (:error e))))
  > EOF
  $ clozy run edges.clj
  [nil "" "hi" "a" ""]
  :TypeMismatch :TypeMismatch
