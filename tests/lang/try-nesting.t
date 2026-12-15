A try ends when its body ends. A later error in the same function does not
come back to it, also when the try held another try. Before the fix, the
handler of the outer try caught such an error: a finally ran twice, and a
catch ran for an error from after its try.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (defn cleanup-once []
  >   (try (try 1 (catch e nil)) (finally (println "cleanup")))
  >   (+ 1 nil))
  > (println (try (cleanup-once) (catch e (:error e))))
  > (defn nested-finally []
  >   (try (try 1 (finally (println "inner"))) (finally (println "outer")))
  >   (+ 1 nil))
  > (println (try (nested-finally) (catch e (:error e))))
  > (defn old-catch []
  >   (try (try 1 (catch e nil)) (catch e (println "wrong catch")))
  >   (+ 1 nil))
  > (println (try (old-catch) (catch e (:error e))))
  > EOF
  $ clozy run main.clj
  cleanup
  :TypeMismatch
  inner
  outer
  :TypeMismatch
  :TypeMismatch

The same holds when the thread waits in the inner try, so that its frames
are put back when it runs again.

  $ cat > thread.clj <<'EOF'
  > (defn worker []
  >   (try (try (yield) (catch e nil)) (catch e (println "wrong catch")))
  >   (+ 1 nil))
  > (println (take! (spawn (fn [] (try (worker) (catch e (:error e)))))))
  > EOF
  $ clozy run thread.clj
  :TypeMismatch

A built program runs the same way.

  $ clozy build main.clj -o main
  $ ./main
  cleanup
  :TypeMismatch
  inner
  outer
  :TypeMismatch
  :TypeMismatch
