A macro can call the functions and the constant data that the program defines
before the macro is used. A function that has no effect when it is defined
counts: defn, and def of a constant, a function or a literal.

  $ . "$TESTDIR/../setup.sh"
  $ cat > test.clj <<'EOF'
  > (defn helper [x] (* x 2))
  > (defn- private-helper [x] (+ x 1))
  > (def offset 100)
  > (def table {:a 1 :b [2 3]})
  > (defmacro m [x] (+ offset (private-helper (helper x))))
  > (defmacro lookup [k] (get table k))
  > (println (m 21) (lookup :a) (lookup :b))
  > (declare later)
  > (defmacro early [] (later))
  > (defn later [] :later)
  > (println (early))
  > EOF
  $ clozy run test.clj
  143 1 [2 3]
  :later

A function that is defined again replaces the old one in the macros.

  $ cat > test.clj <<'EOF'
  > (defn f [] 1)
  > (defmacro m [] (f))
  > (println (m))
  > (defn f [] 2)
  > (println (m))
  > EOF
  $ clozy run test.clj
  1
  2

A form that can have an effect does not run when the compiler runs. A macro
that needs it fails when it runs, and the other macros are not affected.

  $ cat > test.clj <<'EOF'
  > (def conn (do (println "run") 5))
  > (defn uses-conn [] conn)
  > (defn fine [] :fine)
  > (defmacro good [] (fine))
  > (println (good) (uses-conn))
  > EOF
  $ clozy run test.clj
  run
  :fine 5
  $ cat > test.clj <<'EOF'
  > (def conn (do (println "run") 5))
  > (defn uses-conn [] conn)
  > (defmacro bad [] (uses-conn))
  > (println (bad))
  > EOF
  $ clozy run test.clj
  compile error: test.clj:4:10: MacroFailed: macro user/bad failed: UndefinedGlobal: user/conn
  [1]

A program that replaces a function of the core library does not break the
macros or functions of the core library. A macro in user sees the user
definition.

  $ cat > test.clj <<'EOF'
  > (defn reverse [x] :mine)
  > (defn concat [& xs] :mine)
  > (defmacro m [] (list 'quote [(reverse [1 2]) (concat 1) (clojure.core/reverse [1 2])]))
  > (println (m) (reverse [1 2]) (concat 1) (cond-> 1 true inc) (->> [1 2 3] (map inc) (reduce +)))
  > EOF
  $ clozy run test.clj
  [:mine :mine (2 1)] :mine :mine 2 9

A function that a macro reaches through another function is the new one when
the program defines it again.

  $ cat > test.clj <<'EOF'
  > (defn g [] 1)
  > (defn f [] (g))
  > (defmacro m [] (f))
  > (println (m))
  > (defn g [] 2)
  > (println (m))
  > EOF
  $ clozy run test.clj
  1
  2

The macros of a required namespace can call its functions, also the private
ones. A namespace has its own names.

  $ mkdir -p lib/app
  $ cat > lib/app/mac.clj <<'EOF'
  > (ns app.mac)
  > (defn- twice [x] (* 2 x))
  > (def offset 100)
  > (defmacro dbl [x] (+ offset (twice x)))
  > EOF
  $ cat > test.clj <<'EOF'
  > (ns main (:require [app.mac :as mac]))
  > (defn twice [x] :not-this)
  > (println (mac/dbl 5) (twice 1))
  > EOF
  $ clozy run -I lib test.clj
  110 :not-this

A file that load-file compiles has its own functions for its macros.

  $ cat > mod.clj <<'EOF'
  > (defn h [x] (* x 3))
  > (defmacro tri [x] (h x))
  > (def r (tri 4))
  > EOF
  $ cat > test.clj <<'EOF'
  > (let [m (load-file "mod.clj")]
  >   (println (get m 'user/r)))
  > EOF
  $ clozy run test.clj
  12

A file that load-file compiles does not see the functions of the program that
runs it.

  $ cat > mod.clj <<'EOF'
  > (defmacro uses-host [] (host-fn))
  > (def r (uses-host))
  > EOF
  $ cat > test.clj <<'EOF'
  > (defn host-fn [] 1)
  > (println (try (load-file "mod.clj") (catch e (:message e))))
  > EOF
  $ clozy run test.clj
  CompileFailed: mod.clj:2:8: MacroFailed: macro user/uses-host failed: UndefinedGlobal: host-fn

A packed program has the same result, also with the compiler in it.

  $ cat > test.clj <<'EOF'
  > (defn helper [x] (* x 2))
  > (defmacro m [x] (helper x))
  > (println (m 21))
  > EOF
  $ clozy build test.clj -o packed
  $ ./packed
  42
  $ clozy build test.clj -o packed-compiler --with-compiler
  $ ./packed-compiler
  42
