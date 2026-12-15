  $ . "$TESTDIR/../setup.sh"

Strings are UTF-8.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.string :as s]))
  > (defn t [label f] (println label (try (f) (catch e [:ERR (:error e)]))))
  > (t "case" (fn [] [(s/upper-case "héllo ñandú") (s/lower-case "ÉCOLE ÑANDÚ") (s/capitalize "élan VITAL") (s/upper-case "straße") (s/lower-case "ΑΒΓ Σ") (s/upper-case "αβγ ς") (s/upper-case "привет") (s/lower-case "ПРИВЕТ ЁЖ") (s/upper-case "ÿ ı ſ µ") (s/upper-case "łódź") (s/lower-case "ŁÓDŹ") (s/upper-case "ǆ")]))
  > (t "case other" (fn [] [(s/upper-case "日本語 abc") (s/upper-case "") (s/capitalize "") (s/capitalize "ßa") (s/upper-case "ａｂｃ") (s/upper-case "ẹ") (s/upper-case "ա")]))
  > (t "count" (fn [] [(count "héllo") (count "日本語") (count "") (count "a😀b") (empty? "") (empty? "é")]))
  > (t "subs" (fn [] [(subs "héllo" 1) (subs "héllo" 1 3) (subs "héllo" 0 0) (subs "héllo" 5) (subs "日本語" 1 2) (subs "a😀b" 1 2) (subs "a😀b" 2)]))
  > (t "subs errors" (fn [] [(try (subs "héllo" 6) (catch e (:error e))) (try (subs "héllo" 2 1) (catch e (:error e))) (try (subs "héllo" 1 9) (catch e (:error e))) (try (subs "héllo" -1) (catch e (:error e)))]))
  > (t "nth/seq" (fn [] [(nth "héllo" 1) (seq "hé") (vec "日本") (first "éa") (rest "éa") (take 2 "日本語") (reverse "aéb") (apply str (reverse "日本語"))]))
  > (t "index-of" (fn [] [(s/index-of "héllo wörld" "o") (s/index-of "héllo wörld" "o" 5) (s/index-of "héllo" "é") (s/index-of "日本語日" "日" 1) (s/index-of "abc" "") (s/index-of "héllo" "x")]))
  > (t "last-index-of" (fn [] [(s/last-index-of "héllo wörld" "o") (s/last-index-of "héllo wörld" "o" 7) (s/last-index-of "日本語日" "日") (s/last-index-of "日本語日" "日" 2)]))
  > (t "subs+index-of" (fn [] (let [x "tëst=välue"] [(subs x 0 (s/index-of x "=")) (subs x (+ 1 (s/index-of x "=")))])))
  > (t "split etc" (fn [] [(s/split "a→b→c" "→") (s/split "éa" "") (s/reverse "aéb") (count (s/split "" ","))]))
  > (t "format pad" (fn [] [(format "[%5s]" "é") (format "[%-5s]" "日本") (format "[%3s]" "abcd") (format "|%6s|" "ñandú")]))
  > (t "re-quote" (fn [] [(s/re-quote-replacement "a$b\\c") (s/re-quote-replacement "plain")]))
  > (t "escape" (fn [] [(s/escape "a<b>&c" {"<" "&lt;" ">" "&gt;" "&" "&amp;"}) (s/escape "héllo" {"é" "e"}) (s/escape "abc" {"b" 1}) (s/escape "abc" {}) (s/escape "日本" {"日" "sun"}) (s/escape "" {"a" "b"}) (s/escape "abc" (fn [c] (if (= c "b") "B" nil)))]))
  > (t "escape bad" (fn [] (s/escape "abc" nil)))
  > (t "str of strings" (fn [] [(string? (nth "é" 0)) (= "é" (nth "é" 0)) (= (seq "é") (list "é"))]))
  > EOF
  $ clozy run test.clj
  case [HÉLLO ÑANDÚ école ñandú Élan vital STRASSE αβγ σ ΑΒΓ Σ ПРИВЕТ привет ёж Ÿ I S Μ ŁÓDŹ łódź ǆ]
  case other [日本語 ABC   SSa ＡＢＣ Ẹ Ա]
  count [5 3 0 3 true false]
  subs [éllo él   本 😀 b]
  subs errors [:IndexOutOfBounds :IndexOutOfBounds :IndexOutOfBounds :IndexOutOfBounds]
  nth/seq [é (h é) [日 本] é (a) (日 本) (b é a) 語本日]
  index-of [4 nil 1 3 0 nil]
  last-index-of [4 4 3 0]
  subs+index-of [tëst välue]
  split etc [[a b c] [é a] béa 1]
  format pad [[    é] [日本   ] [abcd] | ñandú|]
  re-quote [a\$b\\c plain]
  escape [a&lt;b&gt;&amp;c hello a1c abc sun本  aBc]
  escape bad [:ERR :TypeMismatch]
  str of strings [true true true]
