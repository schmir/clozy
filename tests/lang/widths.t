  $ . "$TESTDIR/../setup.sh"

Widths on a terminal. Standard output is not a terminal here, so os/columns gives nil.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (println (str/display-width "héllo") (str/display-width "日本語") (str/display-width "a😀b") (str/display-width "é") (str/display-width ""))
  > (println (str/slice-width "日本語abc" 5) "|" (str/slice-width "hello" 3) "|" (str/slice-width "hello" 0) "|" (str/slice-width "日本" 3) "|" (str/slice-width "hi" 9))
  > (println (os/columns 1) (try (os/columns 3) (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  5 6 4 1 0
  日本 | hel |  | 日 | hi
  nil :IndexOutOfBounds
