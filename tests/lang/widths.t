  $ . "$TESTDIR/../setup.sh"

Widths on a terminal. Standard output is not a terminal here, so os/columns gives nil.

  $ cat > test.clj <<'EOF'
  > (println (string/display-width "héllo") (string/display-width "日本語") (string/display-width "a😀b") (string/display-width "é") (string/display-width ""))
  > (println (string/slice-width "日本語abc" 5) "|" (string/slice-width "hello" 3) "|" (string/slice-width "hello" 0) "|" (string/slice-width "日本" 3) "|" (string/slice-width "hi" 9))
  > (println (os/columns 1) (try (os/columns 3) (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  5 6 4 1 0
  日本 | hel |  | 日 | hi
  nil :IndexOutOfBounds
