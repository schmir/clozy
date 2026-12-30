A character literal reads as a string of one character, because clozy has
no character type. The names and the \u and \o forms of Clojure work.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (ns user (:require [clojure.edn :as edn] [clojure.string :as str]))
  > (println (str \a \b) (= \a "a") (count \é) (pr-str [\( \space \newline \tab]))
  > (println (pr-str \u00e9 \o101 \\ \" \;) (str/join \, ["x" "y"]))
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

`int` gives the code point of a string of one character.

  $ cat > code.clj <<'EOF'
  > (println (int \a) (int "é") (int "€") (int "😀") (long \A) (map int "aé"))
  > (println (try (int "ab") (catch e (:error e))) (try (int "") (catch e (:error e))))
  > EOF
  $ clozy run code.clj
  97 233 8364 128512 65 (97 233)
  :TypeMismatch :TypeMismatch

`char` is the reverse. A number that is not a code point is an error.

  $ cat > char.clj <<'EOF'
  > (println (char 97) (char 233) (char 8364) (char 128512) (apply str (map char [72 105])))
  > (println (every? #(= % (char (int %))) ["a" "é" "€" "😀"]))
  > (println (map #(try (char %) (catch e (:error e))) [-1 55296 1114112 1.5 "a" nil]))
  > EOF
  $ clozy run char.clj
  a é € 😀 Hi
  true
  (:TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch :TypeMismatch)
