A loop that only adds and compares numbers still gives the collector a
chance to run. A float sum allocates a float for each step, so the heap
would fill up without a collection.

  $ . "$TESTDIR/../setup.sh"
  $ export CLOZY_HEAP_MAX=16m

A loop that also builds a vector polls for a collection by itself, so it
is the control.

  $ cat > control.clj <<'EOS'
  > (println (loop [i 0 s 0.0]
  >            (if (< (first [i]) 2000000)
  >              (recur (+ i 1) (+ s 1.5))
  >              s)))
  > EOS
  $ clozy control.clj
  3000000.0

The same loop with only arithmetic and comparisons.

  $ cat > arith.clj <<'EOS'
  > (println (loop [i 0 s 0.0]
  >            (if (< i 2000000)
  >              (recur (+ i 1) (+ s 1.5))
  >              s)))
  > EOS
  $ clozy arith.clj
  3000000.0
