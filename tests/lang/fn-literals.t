#(...) is a function. % is its first argument, %2 the second, and %& the
rest. #_ drops the next form.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (println (map #(* % %) [1 2 3]) (#(+ %1 %2) 3 4) (#(apply str %&) "a" "b"))
  > (println (#(vector %2 %&) 1 2 3 4) (#(do 7)))
  > (println [1 #_2 3] #_(println "dropped") #_ #_ :a :b :c)
  > EOF
  $ clozy run main.clj
  (1 4 9) 7 ab
  [2 (3 4)] 7
  [1 3] :c

A #() in a #() is an error, as in Clojure.

  $ printf '(#(#(1)))\n' > nested.clj
  $ clozy run nested.clj
  compile error: nested.clj:1:4: NestedFnLiteral
  [1]

Both readers take %1 to %20, as Clojure does.

  $ printf '(ns user (:require [clojure.edn :as edn]))\n(println (count (second (edn/read-string "#(f %%12)"))) (#(do %%12) 1 2 3 4 5 6 7 8 9 10 11 12))\n' > many.clj
  $ clozy run many.clj
  12 12
