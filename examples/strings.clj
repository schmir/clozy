; Strings are UTF-8. count, subs, nth, seq and index-of work on characters
; (code points), and so do upper-case and lower-case for the common alphabets.
; There is no regular expression: split and replace match text.

(println (str "str joins anything: " 1 " " :k " " 'sym " " nil "|" [1 "two" nil] {:a 1}))
(println (pr-str "pr-str keeps the quotes and escapes" "a\nb"))

(def s "  The quick brown fox  ")
(println "trim:" (pr-str (string/trim s)) (pr-str (string/triml s)) (pr-str (string/trimr s)))
(println "case:"
         (string/upper-case "shout")
         (string/lower-case "WHISPER")
         (string/capitalize "tITLE"))

(println "split:" (string/split "a,b,,c,," ","))
(println "split with a limit:" (string/split "a,b,c,d" "," 2))
(println "join:" (string/join ", " [1 2 3]) (string/join (map string/upper-case ["x" "y"])))
(println "lines:" (string/split-lines "one\ntwo\r\nthree\n"))

(println "search:"
         (string/index-of "hello world" "o")
         (string/last-index-of "hello world" "o")
         (string/starts-with? "hello" "he")
         (string/ends-with? "hello" "he")
         (string/includes? "hello" "ell"))
(println "replace:" (string/replace "a-b-c" "-" "+") (string/replace-first "a-b-c" "-" "+"))
(println "subs:" (subs "hello" 1 3) (subs "hello" 2))
(println "parse-long:" (parse-long "42") (parse-long "-7") (parse-long "nope"))

; Words, capitalized, in a pipeline.
(println (->> (string/split "the lazy dog" " ")
              (map string/capitalize)
              (string/join " ")))

; Characters, not bytes
(println "count:" (count "héllo") " characters:" (count (seq "héllo")) " subs:" (subs "héllo" 1 3))
(println "reverse:" (string/reverse "héllo") " chars:" (vec "héy"))
(println "word count:" (count (string/split (string/trim s) " ")))
