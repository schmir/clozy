A program can start with a #! line and run as a script. (command-line-args)
gives the arguments.

  $ . "$TESTDIR/../setup.sh"
  $ cat > script <<'CLJ'
  > #!/usr/bin/env -S clozy run
  > (println (command-line-args))
  > CLJ
  $ chmod +x script
  $ ./script
  []

The short form needs no subcommand. Every argument after the file goes to
the program, also an option such as -I, and --.

  $ cat > args <<'CLJ'
  > #!/usr/bin/env clozy
  > (println (command-line-args))
  > CLJ
  $ chmod +x args
  $ ./args a -b --c -- d
  [a -b --c -- d]
  $ ./args -I x
  [-I x]
  $ clozy -I . args one
  [one]

Error messages keep the line numbers of the file.

  $ printf '#!/usr/bin/env -S clozy run\n(println (+ 1\n' > broken
  $ chmod +x broken
  $ ./broken
  compile error: broken:2:1: UnexpectedEof
  [1]

A #! anywhere else is an error.

  $ printf '(println 1)\n#!/bin/sh\n' > late.clj
  $ clozy run late.clj
  compile error: late.clj:2:1: Unsupported: the reader does not support #!
  [1]
