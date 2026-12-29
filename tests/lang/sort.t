  $ . "$TESTDIR/../setup.sh"

The default sort is stable, and sort-by computes each key once.

  $ cat > test.clj <<'EOF'
  > (println (sort nil) (sort [2]) (sort (list 3 1 4 2 1)))
  > (println (sort ["z" "b" "a"]) (sort [:z :a]) (sort [2.5 0 -3 1.5]))
  > (def calls (atom []))
  > (set-gc-threshold 1)
  > (def rows [[2 :a] [1 :b] [2 :c] [1 :d] [2 :e]])
  > (println (sort-by (fn [[key label]] (swap! calls conj label) (str key)) rows))
  > (println (deref calls) rows)
  > (println (sort > [4 2 3 1]) (sort-by first > rows))
  > (try (sort [1 "a"]) (catch error (println (:error error))))
  > EOF
  $ clozy run test.clj
  () (2) (1 1 2 3 4)
  (a b z) (:a :z) (-3 0 1.5 2.5)
  ([1 :b] [1 :d] [2 :a] [2 :c] [2 :e])
  [:a :b :c :d :e] [[2 :a] [1 :b] [2 :c] [1 :d] [2 :e]]
  (4 3 2 1) ([2 :a] [2 :c] [2 :e] [1 :b] [1 :d])
  :TypeMismatch

A -compare method that runs the collector must not corrupt the sort buffers.

  $ cat > gc-compare.clj <<'EOF'
  > (deftype Box [n]
  >   Comparable
  >   (-compare [_ other]
  >     (gc)
  >     (vec (range 500))
  >     (compare n (.-n other))))
  > (def sorted (sort (mapv ->Box (reverse (range 200)))))
  > (println (count sorted) (= (range 200) (map #(.-n %) sorted)))
  > EOF
  $ clozy run gc-compare.clj
  200 true
