The command line: options come before the file, and the program gets every
argument after it.

  $ . "$TESTDIR/../setup.sh"
  $ echo '(println (command-line-args))' > show.clj
  $ clozy run show.clj
  []
  $ clozy show.clj x -I y
  [x -I y]

*command-line-args* has the same arguments as a seq, or nil when there are
none.

  $ echo '(println (pr-str *command-line-args*))' > cla.clj
  $ clozy run cla.clj
  nil
  $ clozy cla.clj x -I y
  ("x" "-I" "y")

A missing file for run, an unknown option before the file, and a -I with no
directory print the usage and exit with 1.

  $ clozy run > /dev/null 2>&1
  [1]
  $ clozy run --bad show.clj 2>&1 | head -n 1
  usage:
  $ clozy run --bad show.clj > /dev/null 2>&1
  [1]
  $ clozy -I > /dev/null 2>&1
  [1]

With no file, clozy starts the repl, also with -I.

  $ echo '(+ 1 2)' | clozy
  3
  $ mkdir lib
  $ printf '(ns dep)\n(def v 7)\n' > lib/dep.clj
  $ echo "(require 'dep) dep/v" | clozy -I lib
  nil
  7

With -e, clozy evaluates each expression in order, prints the values that are
not nil, and exits. The definitions stay for the next expression.

  $ clozy -e '(+ 1 2)' -e '(println "x")' -e '(def a 5)' -e '(* a 2)'
  3
  x
  5
  10
  $ clozy -I lib -e "(require 'dep)" -e 'dep/v'
  7

The first error stops the run and gives the exit code 1.

  $ clozy -e '(/ 1 0)' -e '(println "not reached")'
  error: DivideByZero
    at repl:1:1
  [1]
  $ clozy -e '(+ 1'
  compile error: repl:1:1: UnexpectedEof
  [1]

-e does not go with a file, and it needs an expression.

  $ clozy -e '1' show.clj > /dev/null 2>&1
  [1]
  $ clozy -e > /dev/null 2>&1
  [1]
