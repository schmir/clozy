  $ . "$TESTDIR/../setup.sh"

Functions of clojure.string, and format.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.string :as str]))
  > (println (str/join "," [1 "a" :b nil]) (str/split "a,b,,c,," ",") (str/split-lines "x\r\ny\n") (str/trim "  hi \n"))
  > (println (str/upper-case "abC") (str/capitalize "hELLO") (str/starts-with? "abc" "ab") (str/includes? "abc" "d") (str/blank? "  "))
  > (println (str/replace "a.b.c" "." "-") (str/replace-first "aaa" "a" "b") (str/index-of "hello" "l") (str/last-index-of "hello" "l") (str/reverse "héllo"))
  > (println (format "%s|%5d|%-4d|%05d|%x|%q" "x" 42 7 -42 255 "q") (parse-long "12") (parse-long "x") (compare "a" "b") (abs -5))
  > (println (str/glob-match? "**/*.clj" "a/b/c.clj") (str/glob-match? "*.{clj,md}" "x.md") (str/glob-match? "a?c" "a/c"))
  > EOF
  $ clozy run test.clj
  1,a,:b, [a b  c] [x y] hi
  ABC Hello true false true
  a-b-c baa 2 3 olléh
  x|   42|7   |-0042|ff|"q" 12 nil -1 5
  true true false

A print method that calls format or clojure.string/join does not disturb the
outer format or join.

  $ cat > nested-print.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (deftype Foo [x]
  >   IPrint
  >   (-print [_ _] (format "Foo(%s)" x)))
  > (deftype Bar [xs]
  >   Object
  >   (toString [_] (str/join "+" xs)))
  > (println (format "[%s]" (->Foo 42)))
  > (println (str/join "," [(->Foo 1) (->Foo 2)]))
  > (println (format "<%s|%s>" (->Bar [1 2]) (->Foo 3)))
  > (println (format "%s" [(->Bar [1 2]) (->Foo 3)]))
  > (deftype Inner [] IPrint (-print [_ _] (throw :boom)))
  > (deftype Outer []
  >   IPrint
  >   (-print [_ _] (try (format "%s" (->Inner)) (catch _ "recovered"))))
  > (println (format "[%s]" (->Outer)))
  > (println (count (format "%s" [(->Outer) (apply str (repeat 2000 "a"))])))
  > EOF
  $ clozy run nested-print.clj
  [Foo(42)]
  Foo(1),Foo(2)
  <1+2|Foo(3)>
  [1+2 Foo(3)]
  [recovered]
  2012

A width or a precision that does not fit in a number is an error.

  $ cat > format-width.clj <<'EOF'
  > (println (format "%5d|%-5d|%05d" 1 2 3))
  > (doseq [f ["%99999999999999999999d" "%.99999999999999999999f"]]
  >   (println (try (format f 1) (catch :default e (:error e)))))
  > EOF
  $ clozy run format-width.clj
      1|2    |00003
  :Overflow
  :Overflow

The names of clojure.string come in with :refer :all and :use.

  $ cat > refer-all.clj <<'EOF'
  > (ns user (:require [clojure.string :refer :all]))
  > (println (join "," [1 2]) (upper-case "a") (trim " b ") (split-lines "c\nd"))
  > EOF
  $ clozy run refer-all.clj
  1,2 A b [c d]
  $ cat > use.clj <<'EOF'
  > (ns user (:use clojure.string))
  > (println (join "," [1 2]) (blank? ""))
  > EOF
  $ clozy run use.clj
  1,2 true

A definition of the namespace wins over a name that :refer :all brought in.

  $ cat > refer-all-own.clj <<'EOF'
  > (ns app.core (:require [clojure.string :refer :all]))
  > (defn join [a b] (str a "+" b))
  > (println (join 1 2) (upper-case "a"))
  > EOF
  $ clozy run refer-all-own.clj
  1+2 A

Direct clojure.string/ calls, auto-resolved keywords, and :refer checks.

  $ cat > direct.clj <<'EOF'
  > (require 'clojure.string)
  > (require '[clojure.string :as str])
  > (println (clojure.string/join "," [1 2]) ::str/foo)
  > EOF
  $ clozy run direct.clj
  1,2 :clojure.string/foo
  $ printf '(ns user (:require [clojure.string :refer [no-such]]))\n' > bad-refer.clj
  $ clozy run bad-refer.clj 2>&1 | head -1
  compile error: bad-refer.clj:1:20: BadNs: clojure.string does not define no-such
