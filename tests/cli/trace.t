An error that nobody catches prints the calls that led to it, from the
innermost: the name of the function and the place of the call as
file:line:column. The code of a file has no name.

  $ . "$TESTDIR/../setup.sh"
  $ cat > nested.clj <<'CLJ'
  > (defn f [x] (+ x "a"))
  > (defn g [] (inc (f 1)))
  > (println (g))
  > CLJ
  $ clozy run nested.clj
  error: TypeMismatch
    at user/f (nested.clj:1:13)
    at user/g (nested.clj:2:17)
    at nested.clj:3:10
  [1]

A function that is called as the last thing of another has no frame: a tail call
reuses the frame of its caller.

  $ cat > tail.clj <<'CLJ'
  > (defn f [x] (+ x "a"))
  > (defn g [] (f 1))
  > (g)
  > CLJ
  $ clozy run tail.clj
  error: TypeMismatch
    at user/f (tail.clj:1:13)
  [1]

An anonymous function is called fn. A call that a macro made has the place of
the form that the macro got.

  $ cat > anon.clj <<'CLJ'
  > (defn run [h] (inc (h 1)))
  > (println (run (fn [x]
  >                 (-> x (+ 1) (+ "a")))))
  > CLJ
  $ clozy run anon.clj
  error: TypeMismatch
    at fn (anon.clj:3:17)
    at user/run (anon.clj:1:20)
    at anon.clj:2:10
  [1]

An error in the core library shows the library function, and then the call of
the program.

  $ echo '(println (reduce + [1 "a"]))' > lib.clj
  $ clozy run lib.clj
  error: TypeMismatch
    at clojure.core/reduce-vec (core.clj:*) (glob)
    at lib.clj:1:10
  [1]

A thrown value points at the throw, and an error that is caught prints nothing.

  $ cat > thrown.clj <<'CLJ'
  > (try (inc "a") (catch e (println "caught" (:error e))))
  > (throw (ex-info "boom" {}))
  > CLJ
  $ clozy run thrown.clj
  caught :TypeMismatch
  error: boom
    at thrown.clj:2:1
  [1]

A thread that dies prints its trace, and the other threads go on.

  $ cat > thread.clj <<'CLJ'
  > (defn work [] (+ 1 (inc (first ["x"]))))
  > (spawn (fn [] (+ 1 (work))))
  > (sleep 50)
  > (println "main goes on")
  > CLJ
  $ clozy run thread.clj
  error: TypeMismatch
    at clojure.core/inc (core.clj:*) (glob)
    at user/work (thread.clj:1:20)
    at fn (thread.clj:2:20)
  main goes on

A long chain shows the first 16 frames and the last 16.

  $ cat > deep.clj <<'CLJ'
  > (defn deep [n] (if (= n 0) (throw (ex-info "bottom" {})) (inc (deep (dec n)))))
  > (println (deep 100))
  > CLJ
  $ clozy run deep.clj 2>&1 | grep -c '^  at user/deep'
  31
  $ clozy run deep.clj 2>&1 | grep 'more'
    ... 70 more
  $ clozy run deep.clj 2>&1 | head -n 3
  error: bottom
    at user/deep (deep.clj:1:28)
    at user/deep (deep.clj:1:63)

A file that load-file compiles has its own name.

  $ printf '(defn boom [] (inc (+ 1 "a")))\n' > plugin.clj
  $ cat > loader.clj <<'CLJ'
  > (println ((get (load-file "plugin.clj") 'user/boom)))
  > CLJ
  $ clozy run loader.clj
  error: TypeMismatch
    at user/boom (plugin.clj:1:20)
    at loader.clj:1:10
  [1]
