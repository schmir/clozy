; clozy.process: run a program and collect what it did.
; Use it as (:require [clozy.process :as process]).
;
; The program runs in a session of its own, so it has no controlling
; terminal. Other green threads go on while it runs.
(ns clozy.process
  (:require [clojure.string :as str]))

(defn- drain
  "Read a descriptor of os/spawn to the end and return the bytes as a string."
  [fd]
  (loop [chunks []]
    (let [r (os/read-fd fd)]
      (cond
        (nil? r)
          (str/join "" chunks)
        (= r :again)
          (do (wait-fd fd 1) (recur chunks))
        :else
          (recur (conj chunks r))))))

(defn- feed
  "Write the text to the pipe that is the input of a program, and close it. A
  program that stops reading is not an error."
  [fd text]
  (loop [offset 0]
    (let [r (os/write-fd fd text offset)]
      (cond
        (= r :again)
          (do (wait-fd fd 2) (recur offset))
        (int? r)
          (recur r)
        :else
          nil)))
  (os/close-fd fd))

(defn- wait-exit
  "Wait for a child to end and return its status (see os/wait-pid)."
  [pid]
  (loop [delay 1]
    (let [status (os/wait-pid pid)]
      (if (nil? status)
        (do (sleep delay) (recur (min 20 (* 2 delay))))
        status))))

(defn start
  "Start the program `args` and return at once with {:pid ...}, plus :in,
  :out and :err for each pipe (see os/spawn). `opts` is the map of capture.
  A :in text makes :in a pipe, which collect fills. Give the child to collect
  to read it to the end. Raise an error when the program cannot start."
  ([args] (start args nil))
  ([args opts]
   (os/spawn args (if (string? (:in opts)) (assoc opts :in :pipe) opts))))

(defn collect
  "Wait for the child that start gave and return {:status :out :err} as
  capture does. `opts` is the map that start had. Close the pipes at the end,
  also when an error ends the wait."
  ([child] (collect child nil))
  ([child opts]
   (let [input (:in opts)
         text? (string? input)
         out-chan (chan 1)
         err-chan (chan 1)]
     (try
       (when text? (spawn (fn [] (feed (:in child) input))))
       (spawn (fn [] (put! out-chan (when (:out child) (drain (:out child))))))
       (spawn (fn [] (put! err-chan (when (:err child) (drain (:err child))))))
       (let [out (take! out-chan)
             err (take! err-chan)]
         {:status (wait-exit (:pid child)) :out out :err err})
       (finally
        (when (:out child) (os/close-fd (:out child)))
        (when (:err child) (os/close-fd (:err child))))))))

(defn capture
  "Run `args`, a vector of strings with the program first, to completion.
  Return {:status :out :err}: the exit code (128 plus the signal number when
  a signal ended the program), standard output and standard error as
  strings. The program is found through PATH. Raise an error with :error
  :FileNotFound when there is no such program.

  `opts` is a map with these keys, all optional:
    :env  a map that is the whole environment of the program (default: the
          environment of this process)
    :cwd  the directory to run in
    :in   nil: the program reads /dev/null. :inherit: it shares our input. A
          string: the program reads that text.
    :out, :err
          :pipe (default): collected, and in the result. :inherit: the program
          shares our output or error, and the result has nil for it. :null:
          dropped, and nil in the result.

  Both outputs are read while the program runs, so one that writes more than
  a pipe holds does not block. To get the pid before the program ends, call
  start and then collect."
  ([args] (capture args nil))
  ([args opts] (collect (start args opts) opts)))

(defn run
  "Run `args` with the input, output and error of this program, wait for it,
  and return its status. `opts` takes the keys of `capture`, and they replace
  the sharing: {:out :null} drops the output, and {:in \"text\"} gives input."
  ([args] (run args nil))
  ([args opts]
   (:status (capture args (merge {:in :inherit :out :inherit :err :inherit} opts)))))

(defn kill
  "Send the signal number `sig` to the process `pid`. A negative pid is a
  process group: (kill (- pid) 15) stops a program and what it started.
  Return whether the signal was sent."
  [pid sig]
  (os/kill pid sig))
