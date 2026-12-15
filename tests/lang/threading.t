-> puts the value in as the first argument, ->> as the last. A bare
symbol is called with the value.

  $ . "$TESTDIR/../setup.sh"
  $ cat > threading.clj <<'CLJ'
  > (println (-> 5 (+ 1) (* 2)))
  > (println (-> "abc" count inc))
  > (println (->> [1 2 3] (map inc) (reduce +)))
  > (println (->> 10 (- 3)))
  > (println (-> 10 (- 3)))
  > CLJ
  $ clozy run threading.clj
  12
  4
  9
  -7
  7
