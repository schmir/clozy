build packs a program into one executable that runs without clozy.

  $ . "$TESTDIR/../setup.sh"
  $ echo '(println (->> (range 5) (map (fn [x] (* x x))) (reduce +)))' > squares.clj
  $ clozy build squares.clj -o squares
  $ ./squares
  30
