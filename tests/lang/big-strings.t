  $ . "$TESTDIR/../setup.sh"

Big strings go to the host, and come back, without being copied again.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (def dir "big")
  > (os/mkdirs dir)
  > (def text (str/join "\n" (repeat 40000 "a line of text, with é and 日本")))
  > (spit (str dir "/big.txt") text)
  > (def back (slurp (str dir "/big.txt")))
  > (println (count text) (= text back) (= (count (str/split-lines back)) 40000))
  > (spit (str dir "/small.txt") "small")
  > (println (slurp (str dir "/small.txt")) (count (slurp (str dir "/small.txt"))))
  > (spit (str dir "/empty.txt") "")
  > (println (pr-str (slurp (str dir "/empty.txt"))))
  > (spit (str dir "/big.txt") text :append true)
  > (println (count (slurp (str dir "/big.txt"))))
  > (os/rm-rf dir)
  > EOF
  $ clozy run test.clj
  1199999 true true
  small 5
  ""
  2399998
