; Strings are UTF-8. count, subs, nth, seq and index-of work on characters
; (code points), and so do upper-case and lower-case for the common alphabets.
; There is no regular expression: split and replace match text.

(ns user
  (:require [clojure.string :as str]))

(println (str "str joins anything: " 1 " " :k " " 'sym " " nil "|" [1 "two" nil] {:a 1}))
(println (pr-str "pr-str keeps the quotes and escapes" "a\nb"))

(def s "  The quick brown fox  ")
(println "trim:" (pr-str (str/trim s)) (pr-str (str/triml s)) (pr-str (str/trimr s)))
(println "case:"
         (str/upper-case "shout")
         (str/lower-case "WHISPER")
         (str/capitalize "tITLE"))

(println "split:" (str/split "a,b,,c,," ","))
(println "split with a limit:" (str/split "a,b,c,d" "," 2))
(println "join:" (str/join ", " [1 2 3]) (str/join (map str/upper-case ["x" "y"])))
(println "lines:" (str/split-lines "one\ntwo\r\nthree\n"))

(println "search:"
         (str/index-of "hello world" "o")
         (str/last-index-of "hello world" "o")
         (str/starts-with? "hello" "he")
         (str/ends-with? "hello" "he")
         (str/includes? "hello" "ell"))
(println "replace:" (str/replace "a-b-c" "-" "+") (str/replace-first "a-b-c" "-" "+"))
(println "subs:" (subs "hello" 1 3) (subs "hello" 2))
(println "parse-long:" (parse-long "42") (parse-long "-7") (parse-long "nope"))

; Words, capitalized, in a pipeline.
(println (->> (str/split "the lazy dog" " ")
              (map str/capitalize)
              (str/join " ")))

; Characters, not bytes
(println "count:" (count "héllo") " characters:" (count (seq "héllo")) " subs:" (subs "héllo" 1 3))
(println "reverse:" (str/reverse "héllo") " chars:" (vec "héy"))
(println "word count:" (count (str/split (str/trim s) " ")))
