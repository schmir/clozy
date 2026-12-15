Number literals have the syntax of Clojure. clozy has no big integers, big
decimals or ratios: 1N reads as an integer, 1.5M as a float, a ratio that
divides as an integer, and another ratio as a float.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (println 0x1F -0xff 017 2r101 36rZz)
  > (println 1N -3N 0x1FN 1M 1.5M 1e3M)
  > (println 4/2 0/5 1/2 -1/2 +02/03)
  > (println (= 1 1N) (= 1 1M) (int? 1N) (float? 1.5M) (int? 4/2))
  > EOF
  $ clozy run main.clj
  31 -255 15 5 1295
  1 -3 31 1.0 1.5 1000.0
  2 0 0.5 -0.5 0.6666666666666666
  true false true true true

A number that clozy cannot read is an error, also in a branch of a reader
conditional that is not taken.

  $ for n in 08 1/0 99999999999999999999N 1.5N 0x10M; do printf '(println #?(:clj %s :default 0))\n' $n > bad.clj; clozy run bad.clj; done
  compile error: bad.clj:1:20: BadNumber
  compile error: bad.clj:1:21: BadNumber
  compile error: bad.clj:1:39: BadNumber
  compile error: bad.clj:1:22: BadNumber
  compile error: bad.clj:1:23: BadNumber
  [1]
