  $ . "$TESTDIR/../setup.sh"

clojure.edn.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.edn :as edn]))
  > (println (edn/read-string "{:a 1 \"b\" [2.5 nil true] :c #{1 2} :d (x y)}"))
  > (println (= (edn/read-string "{:a #{1 2} :b (1 2)}") {:a #{2 1} :b '(1 2)}))
  > (println (edn/read-string "'(a b)") (edn/read-string "(1 #_2 3 ; c\n 4)") (edn/read-string "^:private foo"))
  > (println (edn/read-string "#(+ % %2)") (edn/read-string "#(apply f %&)"))
  > (println (edn/read-string "\"a\\nb\\u00e9\"") (edn/read-string "##Inf") (edn/read-string "-5") (edn/read-string "1e3"))
  > (println (edn/read-string {:eof :none} "") (edn/read-string {:eof :none} " ; c\n") (edn/read-string {:eof :none} "7 8"))
  > (println (edn/read-all "1 2 #_3 :four"))
  > (println (edn/read-all "0x1F -0Xff 017 -010 2r101 36rZz 0.5 07e1"))
  > (println (edn/read-all "1N 0x1FN 1M 1.5M 4/2 1/2 +02/03") (map (fn [s] (try (edn/read-string s) (catch e (:message e)))) ["1/0" "1.5N" "99999999999999999999N"]))
  > (println (map (fn [s] (try (edn/read-string s) (catch e (:message e)))) ["08" "2r102" "37r1" "0x8000000000000000" "0x7FFFFFFFFFFFFFFF"]))
  > (println (map (fn [s] (try (edn/read-string s) (catch e (:error e)))) ["" "(" "}" "{:a}" "#inst \"x\"" "#(#(1))"]))
  > EOF
  $ clozy run test.clj
  {:a 1, b [2.5 nil true], :c #{1 2}, :d (x y)}
  true
  (quote (a b)) (1 3 4) foo
  (fn [%1 %2] (+ %1 %2)) (fn [& %&] (apply f %&))
  a
  bé Infinity -5 1000.0
  :none :none 7
  [1 2 :four]
  [31 -255 15 -8 5 1295 0.5 70.0]
  [1 31 1.0 1.5 2 0.5 0.6666666666666666] (ReadError: bad number at byte 3 ReadError: bad number at byte 4 ReadError: bad number at byte 21)
  (ReadError: bad number at byte 2 ReadError: bad number at byte 5 ReadError: bad number at byte 4 ReadError: bad number at byte 18 ReadError: number is too large at byte 18)
  (:ReadError :ReadError :ReadError :ReadError :ReadError :ReadError)
