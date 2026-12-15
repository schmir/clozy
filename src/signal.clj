; clozy.signal: handle signals.
; Use it as (:require [clozy.signal :as signal]).
;
; A signal is a name (:hup :int :quit :usr1 :usr2 :pipe :alrm :term :chld
; :winch :cont) or a number. A handler is a function with no arguments. It
; runs as a green thread of its own, at the next time the scheduler runs, so
; it may call any function, wait, and end the program with `exit`. A program
; that does not set a handler gets the default action of the system.
(ns clozy.signal)

(def- handlers (atom {}))
(def- dispatcher (atom nil))

(defn- dispatch
  "Wait for the pipe of the signals, and start the handler of each signal."
  [fd]
  (loop []
    (wait-fd fd 1)
    (doseq [n (os/signal-read)]
      (let [f (get (deref handlers) n)]
        (when f (spawn f))))
    (recur)))

(defn on-signal
  "Call `f` each time the signal `sig` comes. Replaces an earlier handler of
  that signal. Return the number of the signal."
  [sig f]
  (let [n (os/signal-watch sig)]
    (swap! handlers assoc n f)
    (when (nil? (deref dispatcher))
      (reset! dispatcher (spawn (fn [] (dispatch (os/signal-fd))))))
    n))

(defn reset-signal
  "Give `sig` its default action again, usually to end the program."
  [sig]
  (let [n (os/signal-reset sig)]
    (swap! handlers dissoc n)
    n))

(defn ignore-signal
  "Drop `sig`. Return the number of the signal."
  [sig]
  (let [n (os/signal-ignore sig)]
    (swap! handlers dissoc n)
    n))
