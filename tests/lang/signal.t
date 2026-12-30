  $ . "$TESTDIR/../setup.sh"

A signal runs a handler. The number of a signal is not the same on each
system (SIGUSR1 is 10 on Linux and 30 on macOS, where 10 is SIGBUS), so the
test sends the numbers that on-signal gives.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clozy.signal :as signal]))
  > (def got (chan 4))
  > (def usr1 (signal/on-signal :usr1 (fn [] (put! got :usr1))))
  > (def usr2 (signal/on-signal :usr2 (fn [] (put! got :usr2))))
  > (println (pos? usr1) (not= usr1 usr2))
  > (os/kill (os/pid) usr1)
  > (println (take! got))
  > (os/kill (os/pid) usr2)
  > (println (take! got))
  > (signal/ignore-signal :usr1)
  > (os/kill (os/pid) usr1)
  > (println (try (os/signal-watch :nope) (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  true true
  :usr1
  :usr2
  :IndexOutOfBounds

A signal that comes while the program waits (here in a sleep, with the
thread of the handlers waiting for its pipe) runs its handler. The signal
ends the wait of the system early; the scheduler waits again and does not
take that for a deadlock.

  $ cat > waiting.clj <<'EOF'
  > (ns user (:require [clozy.signal :as signal]))
  > (signal/on-signal :term (fn [] (println "term") (exit 143)))
  > (println "ready")
  > (sleep 10000)
  > (println "no signal")
  > EOF
  $ clozy run waiting.clj > out &
  $ until grep -q ready out 2> /dev/null; do sleep 0.1; done; sleep 0.3
  $ kill -TERM $!; wait $!; echo $?
  143
  $ cat out
  ready
  term

A pid or a signal that does not fit in a C int is an error.

  $ cat > kill-range.clj <<'EOF'
  > (doseq [args [[3000000000 15] [(os/pid) 3000000000]]]
  >   (println (try (apply os/kill args) (catch :default e (:error e)))))
  > EOF
  $ clozy run kill-range.clj
  :TypeMismatch
  :TypeMismatch

A wait-fd with a bad argument is an error and does not leave the thread
waiting. The take! below has no sender, so it ends in a deadlock, not in a
wake up by the earlier wait-fd.

  $ cat > wait-fd-bad.clj <<'EOF'
  > (doseq [args [["bad" 1] [99999999999 1] [1 99999999999]]]
  >   (println (try (apply wait-fd args) (catch :default e (:error e)))))
  > (let [ch (chan)]
  >   (try (wait-fd "bad" 2) (catch :default e nil))
  >   (take! ch))
  > EOF
  $ clozy run wait-fd-bad.clj
  :TypeMismatch
  :TypeMismatch
  :TypeMismatch
  error: Deadlock
  [1]
