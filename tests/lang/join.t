  $ . "$TESTDIR/../setup.sh"

join makes the text at once, and still prints what is not a string.

  $ cat > test.clj <<'EOF'
  > (println (pr-str (string/join "," ["a" "b" "c"])) (pr-str (string/join "" [])) (pr-str (string/join "-" ["x"])))
  > (println (pr-str (string/join "," ["a" nil "c"])) (pr-str (string/join "," [1 :k "s" nil [2]])) (pr-str (string/join :sep ["a" "b"])))
  > (println (pr-str (string/join ["a" "é" "日"])) (count (string/join "" (repeat 100000 "0123456789"))))
  > (println (pr-str (string/join ", " (map str (range 5)))))
  > EOF
  $ clozy run test.clj
  "a,b,c" "" "x"
  "a,,c" "1,:k,s,,[2]" "a:sepb"
  "aé日" 1000000
  "0, 1, 2, 3, 4"
