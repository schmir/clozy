A channel with a buffer that is too big for the heap gives an
OutOfMemory error. The size must not wrap around in the size of the
block, also when it is more than 2^32 words.

  $ . "$TESTDIR/../setup.sh"
  $ clozy -e '(chan 100000000000)'
  error: OutOfMemory
  [1]
  $ clozy -e '(chan (bit-shift-left 1 32))'
  error: OutOfMemory
  [1]
  $ clozy -e '(chan (+ (bit-shift-left 1 61) 1))'
  error: OutOfMemory
  [1]
  $ clozy -e '(chan (dec (bit-shift-left 1 32)))'
  error: OutOfMemory
  [1]

A channel with a small buffer still works.

  $ clozy -e '(let [ch (chan 2)] (put! ch 1) (put! ch 2) (println (take! ch) (take! ch)))'
  1 2
