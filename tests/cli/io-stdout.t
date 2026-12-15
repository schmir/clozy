Standard output does not stop other threads. The tests use real pipes, and a
reader that waits.

  $ . "$TESTDIR/../setup.sh"
  $ io="$TESTDIR/../io"

A thread writes more than a pipe holds, and nobody reads for 3 seconds.
The program ends at once, with success.

  $ { within 2 clozy run "$io/stdout-full.clj" 2>/dev/null; echo $? > code; } | sleep 3
  $ cat code
  0

When the reader reads, every line arrives.

  $ clozy run "$io/stdout-full.clj" wait | wc -l | tr -d ' '
  200000
