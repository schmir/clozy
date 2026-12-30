  $ . "$TESTDIR/../setup.sh"

join makes the text at once, and still prints what is not a string.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println (pr-str (str/join "," ["a" "b" "c"])) (pr-str (str/join "" [])) (pr-str (str/join "-" ["x"])))
  > (println (pr-str (str/join "," ["a" nil "c"])) (pr-str (str/join "," [1 :k "s" nil [2]])) (pr-str (str/join :sep ["a" "b"])))
  > (println (pr-str (str/join ["a" "é" "日"])) (count (str/join "" (repeat 100000 "0123456789"))))
  > (println (pr-str (str/join ", " (map str (range 5)))))
  > EOF
  $ clozy run test.clj
  "a,b,c" "" "x"
  "a,,c" "1,:k,s,,[2]" "a:sepb"
  "aé日" 1000000
  "0, 1, 2, 3, 4"
