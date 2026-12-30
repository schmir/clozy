  $ . "$TESTDIR/../setup.sh"

Literals read as patterns, and a pattern prints as it was written.

  $ cat > test.clj <<'EOF'
  > (println (pr-str #"a(b)c") (str #"a(b)c") (pr-str (re-pattern "x+")))
  > (println (let [r #"a"] (identical? r (re-pattern r))) (pr-str (re-pattern #"a")))
  > (println (pr-str (try (re-pattern "(") (catch :default e (:message e)))))
  > (println (pr-str (try (re-find "a" "a") (catch :default e (:error e)))))
  > EOF
  $ clozy run test.clj
  #"a(b)c" a(b)c #"x+"
  true #"a"
  "InvalidRegex: missing closing ): `(`"
  :TypeMismatch

re-find gives the text, or a vector with the groups. A group that did not match is nil. The syntax is that of RE2, with Unicode letters.

  $ cat > test.clj <<'EOF'
  > (println (pr-str (re-find #"\d+" "ab 123 cd 45")))
  > (println (pr-str (re-find #"(\d+)-(\d+)?" "ab 12-")))
  > (println (pr-str (re-find #"z" "abc")))
  > (println (pr-str (re-find #"(?i)héllo" "say HÉLLO")))
  > (println (pr-str (re-find #"a.*?c" "xxabcabc")))
  > (println (pr-str (re-find #"(?P<y>\d{4})-(?<m>\d\d)" "on 2026-12")))
  > (println (pr-str (re-find #"\bé" "a étage")))
  > EOF
  $ clozy run test.clj
  "123"
  ["12-" "12" nil]
  nil
  "HÉLLO"
  "abc"
  ["2026-12" "2026" "12"]
  nil

re-matches must match all of the text.

  $ cat > test.clj <<'EOF'
  > (println (pr-str (re-matches #"\d+" "123")) (pr-str (re-matches #"\d+" "123a")))
  > (println (pr-str (re-matches #"a|ab" "ab")))
  > (println (pr-str (re-matches #"(a)(b)?" "a")))
  > (println (pr-str (re-matches #"(?i)abc" "ABC")))
  > EOF
  $ clozy run test.clj
  "123" nil
  "ab"
  ["a" "a" nil]
  "ABC"

re-seq gives a list of the matches. The time is linear in the text, so there is no catastrophic backtracking.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println (pr-str (re-seq #"\d+" "ab 123 cd 45")))
  > (println (pr-str (re-seq #"(\w)(\d)" "a1 b2 c")))
  > (println (pr-str (re-seq #"z" "abc")))
  > (println (count (re-seq #"o" (str/join (repeat 100000 "o")))))
  > (println (pr-str (re-find #"(a+)+$" (str (str/join (repeat 5000 "a")) "b"))))
  > EOF
  $ clozy run test.clj
  ("123" "45")
  (["a1" "a" "1"] ["b2" "b" "2"])
  nil
  100000
  nil

clojure.string/split takes a pattern, and follows Java: a limit, and no empty pieces at the end.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println (pr-str (str/split "a1b22c" #"\d+")))
  > (println (pr-str (str/split "a, b,  c" #",\s*")))
  > (println (pr-str (str/split "abc" #"")))
  > (println (pr-str (str/split "a,b,,," #",")))
  > (println (pr-str (str/split "a,b,,," #"," -1)))
  > (println (pr-str (str/split "a,b,c" #"," 2)))
  > (println (pr-str (str/split "" #",")))
  > (println (pr-str (str/split "xaxb" #"x")))
  > EOF
  $ clozy run test.clj
  ["a" "b" "c"]
  ["a" "b" "c"]
  ["a" "b" "c"]
  ["a" "b"]
  ["a" "b" "" "" ""]
  ["a" "b,c"]
  [""]
  ["" "a" "b"]

clojure.string/replace takes a pattern. A replacement has $n and ${name} for groups.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println (pr-str (str/replace "a1b22" #"\d+" "#")))
  > (println (pr-str (str/replace "a1b22" #"\d" "<$0>")))
  > (println (pr-str (str/replace "john smith" #"(\w+) (\w+)" "$2, $1")))
  > (println (pr-str (str/replace "john smith" #"(?P<f>\w+) (?P<l>\w+)" "${l} ${f}")))
  > (println (pr-str (str/replace "a.b" #"\." (str/re-quote-replacement "$"))))
  > (println (pr-str (str/replace-first "a1b22" #"\d+" "#")))
  > (println (pr-str (str/replace "héllo wörld" #"(?i)Ö" "o")))
  > (println (pr-str (str/replace "abc" #"x*" "-")))
  > (println (pr-str (str/replace "abc" #"x" "-")))
  > (println (pr-str (try (str/replace "a" #"a" "$2") (catch :default e (:message e)))))
  > EOF
  $ clozy run test.clj
  "a#b#"
  "a<1>b<2><2>"
  "smith, john"
  "smith john"
  "a$b"
  "a#b22"
  "héllo world"
  "-a-b-c-"
  "abc"
  "InvalidReplacement: no group of that number"

A function can make the replacement.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println (pr-str (str/replace "a1b22" #"\d+" (fn [m] (str "<" m ">")))))
  > (println (pr-str (str/replace "john smith" #"(\w)(\w+)" (fn [[_ a b]] (str (str/upper-case a) b)))))
  > (println (pr-str (str/replace-first "a1b22" #"\d+" (fn [m] "X"))))
  > (println (pr-str (str/replace "aaa" "a" "b")))
  > EOF
  $ clozy run test.clj
  "a<1>b<22>"
  "John Smith"
  "aXb22"
  "bbb"
