Standard input does not stop other threads. The tests use real pipes, and a
writer that waits.

  $ . "$TESTDIR/../setup.sh"
  $ io="$TESTDIR/../io"

A thread reads lines from a pipe and sends them to the main thread. The
last line has no newline.

  $ printf 'a\nb\r\nc' | clozy run "$io/lines.clj"
  got a
  got b
  got c
  total: 3

A thread waits for input on a pipe that stays open for 3 seconds. The
other threads go on, and the program ends without that input.

  $ sleep 3 | within 2 clozy run "$io/stdin-waits.clj"
  computed: 4999950000

Reading a line does not take time in the size of the input: 300000 lines
are read at once.

  $ seq 300000 | within 10 clozy run "$io/count-lines.clj"
  300000

A line can be any length. Here are lines of 2.5 MB and 3 MB (the second ends
with "\r\n"), and a line of exactly the size of the buffer (1 MB).

  $ { head -c 2500000 /dev/zero | tr '\0' x; printf '\nok\n'; head -c 3000000 /dev/zero | tr '\0' y; printf '\r\nlast'; } | clozy run "$io/long-line.clj"
  2500000 xxx xxx
  ok
  3000000
  last
  $ { head -c 1048576 /dev/zero | tr '\0' x; printf '\r\nok\n'; } | clozy run "$io/long-line.clj" | head -n 1
  1048576 xxx xxx
  $ head -c 2097152 /dev/zero | tr '\0' x | clozy run "$io/long-line.clj" | head -n 1
  2097152 xxx xxx
