A character literal reads as a string of one character, because clozy has
no character type. The names and the \u and \o forms of Clojure work.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (println (str \a \b) (= \a "a") (count \é) (pr-str [\( \space \newline \tab]))
  > (println (pr-str \u00e9 \o101 \\ \" \;) (string/join \, ["x" "y"]))
  > (ns user (:require [clojure.edn :as edn]))
  > (println (pr-str (edn/read-string "[\\a \\space \\u00e9 \\)]")))
  > EOF
  $ clozy run main.clj
  ab true 1 ["(" " " "\n" "\t"]
  "é" "A" "\\" "\"" ";" x,y
  ["a" " " "\xc3\xa9" ")"] (esc)

An unknown name and half of a surrogate pair are errors.

  $ printf '(println \\abc)\n' > bad.clj
  $ clozy run bad.clj
  compile error: bad.clj:1:11: BadCharacter
  [1]
  $ printf '(ns user (:require [clojure.edn :as edn]))\n(println (edn/read-string "\\\\uD800"))\n' > bad2.clj
  $ clozy run bad2.clj
  error: ReadError: bad character at byte 1
    at clojure.edn/read-string (clojure/edn.clj:*) (glob)
    at bad2.clj:2:10
  [1]
