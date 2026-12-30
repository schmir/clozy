The REPL reads and evaluates forms from standard input, prints each value with
pr-str, and keeps running after compile or runtime errors.

  $ . "$TESTDIR/../setup.sh"

Basic expressions, side effects, multiple forms per line, comments, and blank
lines.

  $ clozy <<'EOF'
  > (+ 1 2)
  > "hello"
  > ; comment only
  >    
  > (def x 10) (+ x 5)
  > (println "hi")
  > nil
  > EOF
  3
  "hello"
  10
  15
  hi
  nil
  nil

Multi-line forms, comments inside forms, multi-line strings, and redefinition
updating existing callers.

  $ clozy <<'EOF'
  > (defn greet
  >   ; multi-line body
  >   [who]
  >   (str "hi " who))
  > (require '[clojure.string :as str])
  > (defn shout [who] (str/upper-case (greet who)))
  > (shout "clozy")
  > (defn greet [who] (str "hello, " who "!"))
  > (shout "clozy")
  > "line1
  > line2"
  > (defonce counter (atom 0))
  > (swap! counter inc)
  > (defonce counter (atom 999))
  > @counter
  > EOF
  #<fn>
  nil
  #<fn>
  "HI CLOZY"
  #<fn>
  "HELLO, CLOZY!"
  "line1\nline2"
  #<?>
  1
  nil
  1

*1, *2, *3, and *e track recent values and the last uncaught exception.

  $ clozy <<'EOF'
  > 10
  > 20
  > 30
  > [*1 *2 *3]
  > (throw (ex-info "boom" {:code 42}))
  > (:message *e)
  > (:code (:data *e))
  > EOF
  10
  20
  30
  [30 20 10]
  error: boom
    at repl:1:1
  "boom"
  42

Namespaces, require (embedded, interactive, and -I source roots), auto-resolved
keywords, and macros (including macro redefinition).

  $ mkdir -p lib/my
  $ cat > lib/my/helper.clj <<'EOF'
  > (ns my.helper)
  > (defn triple [x] (* 3 x))
  > EOF
  $ clozy -I lib <<'EOF'
  > (ns demo (:require [clojure.set :as s] [my.helper :as h]))
  > (s/union #{1 2} #{2 3})
  > (h/triple 7)
  > ::tag
  > (defn double-it [x] (* 2 x))
  > (ns user)
  > (require '[demo :as d])
  > (d/double-it 6)
  > (defmacro m [x] `(+ ~x 1))
  > (m 10)
  > (defmacro m [x] `(+ ~x 100))
  > (m 10)
  > EOF
  nil
  #{1 2 3}
  21
  :demo/tag
  #<fn>
  nil
  nil
  12
  nil
  11
  nil
  110

A library that throws while it loads is not marked as loaded, so the next
require loads it again.

  $ cat > lib/my/boom.clj <<'EOF'
  > (ns my.boom)
  > (println "loading my.boom")
  > (throw (ex-info "load failed" {}))
  > EOF
  $ clozy -I lib <<'EOF'
  > (require '[my.boom])
  > (require '[my.boom])
  > EOF
  loading my.boom
  error: load failed
    at lib/my/boom.clj:3:1
  loading my.boom
  error: load failed
    at lib/my/boom.clj:3:1

load-file and green threads work inside the REPL.

  $ cat > extra.clj <<'EOF'
  > (defn answer [] 42)
  > EOF
  $ clozy <<'EOF'
  > ((get (load-file "extra.clj") 'user/answer))
  > (take! (spawn #(do (sleep 1) :done)))
  > EOF
  42
  :done

Errors (reader, expander, codegen, runtime, and incomplete form at EOF) are
reported on stderr and do not crash the session.

  $ clozy <<'EOF'
  > )
  > {:a}
  > (ns bad (:import foo))
  > (def broken (+ 1 (recur)))
  > (/ 1 0)
  > (+ 40 2)
  > (+ 1
  > EOF
  compile error: repl:1:1: UnexpectedCloser
  compile error: repl:1:5: OddMap
  compile error: repl:1:9: Unsupported: (:import ...) is not supported in ns
  compile error: repl:1:1: RecurNotTail
  error: DivideByZero
    at repl:1:1
  42
  compile error: repl:1:1: UnexpectedEof

(exit code) exits the REPL with that status.

  $ printf '(exit 3)\n' | clozy
  [3]

Bad arguments print usage and exit 1.

  $ clozy --bogus 2>&1 | head -1
  usage:

On a terminal (as behind rlwrap), the REPL prints <ns>=> and ... prompts.

  $ command -v script > /dev/null || exit 80
  $ case $(uname) in
  >     Darwin) run_in_tty() { script -q /dev/null "$@"; } ;;
  >     *) run_in_tty() { script -qec "$*" /dev/null; } ;;
  > esac
  $ (sleep 0.3; printf '(+ 1\n'; sleep 0.2; printf '2)\n'; sleep 0.2; printf '(ns demo)\n'; sleep 0.2; printf '(exit 0)\n'; sleep 0.2) |
  >     run_in_tty clozy | tr -d '\r' | grep -E '^(user=>|\.\.\.|demo=>|3|nil)'
  user=> (+ 1
  ... 2)
  3
  user=> (ns demo)
  nil
  demo=> (exit 0)

A macro calls the functions that were defined before. A function that is
defined again replaces the old one in the macros.

  $ clozy <<'EOF'
  > (defn helper [x] (* x 2))
  > (defmacro m [x] (helper x))
  > (m 21)
  > (defn helper [x] (* x 3))
  > (m 21)
  > EOF
  #<fn>
  nil
  42
  #<fn>
  63

A form that does not compile does not change the macros.

  $ clozy <<'EOF'
  > (defn helper [x] (* x 2))
  > (defmacro m [x] (helper x))
  > (m 1)
  > (defn broken [] (let [x] x))
  > (defn helper [x] (* x 3))
  > (m 1)
  > (do (defn helper [x] 0) (let [y] y))
  > (m 1)
  > EOF
  #<fn>
  nil
  2
  compile error: repl:1:17: BadForm
  #<fn>
  3
  compile error: repl:1:25: BadForm
  3

A library that does not compile does not hide the functions of the next one,
also when a macro of the library ran before the error.

  $ mkdir -p lib
  $ cat > lib/bad2.clj <<'EOF'
  > (ns bad2)
  > (defn h [] :stale)
  > (defmacro mm [] (h))
  > (def x (mm))
  > (def y 2)
  > (let [y] y)
  > EOF
  $ cat > lib/good.clj <<'EOF'
  > (ns good)
  > (defn h [] :good)
  > (defmacro mg [] (h))
  > EOF
  $ clozy -I lib <<'EOF'
  > (require 'bad2)
  > (require 'good)
  > (good/mg)
  > EOF
  compile error: lib/bad2.clj:6:1: BadForm
  nil
  :good

The REPL prints a value with a print method of its own, such as a lazy
sequence, in the VM. An error in the method is an uncaught error, and the
session goes on.

  $ clozy <<'EOF'
  > (range)
  > [(take 2 (range)) (cons 1 (range))]
  > (deftype B [] IPrint (-print [_ r] (throw (ex-info "x" {}))))
  > (->B)
  > :next
  > EOF
  (...)
  [(0 1) (1 ...)]
  #<type user/B>
  error: x
  :next

A form that fails does not count as a use of a name, and a rejected definition
leaves no trace.

  $ clozy <<'EOF'
  > (ns a)
  > (defn f [] (zork) (let [x] 1))
  > (defn zork [] 1)
  > (defn f2 [] (g))
  > (defn g [] 1)
  > (defn g [] 2)
  > EOF
  nil
  compile error: repl:1:19: BadForm
  #<fn>
  #<fn>
  compile error: repl:1:1: UsedBeforeDefinition: g is used before its definition in a; declare it first
  compile error: repl:1:1: UsedBeforeDefinition: g is used before its definition in a; declare it first
