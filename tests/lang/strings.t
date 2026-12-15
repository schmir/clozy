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
