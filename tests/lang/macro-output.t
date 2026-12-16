Output of a macro at compile time goes to standard error (ADR 0006). It
never reaches standard output, so it cannot change the output of a program.

  $ . "$TESTDIR/../setup.sh"

  $ cat > noisy.clj <<'CLJ'
  > (defmacro m [x] (prn :expanding x) (println "hello" x) `(+ ~x 1))
  > (println "run" (m 2))
  > CLJ

Standard output has only the output of the program.

  $ clozy noisy.clj 2>/dev/null
  run 3

Standard error has the output of the macro, once for each expansion.

  $ clozy noisy.clj 2>&1 >/dev/null
  :expanding 2
  hello 2

A macro that writes to standard error gets the same result.

  $ cat > eprn.clj <<'CLJ'
  > (defmacro m [] (eprintln "from macro") 1)
  > (println (m))
  > CLJ
  $ clozy eprn.clj 2>&1 >/dev/null
  from macro

The output belongs to compile time. A program that is built with clozy build
does not print it when it runs.

  $ clozy build noisy.clj -o noisy 2>&1 >/dev/null
  :expanding 2
  hello 2
  $ ./noisy
  run 3
  $ ./noisy 2>&1 >/dev/null
