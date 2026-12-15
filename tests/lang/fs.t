  $ . "$TESTDIR/../setup.sh"

babashka.fs works on files and directories of the host.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [babashka.fs :as fs]))
  > (println (fs/file-name "a/b/c.txt") (fs/extension "x.tar.gz") (fs/exists? ".") (fs/directory? ".") (fs/parent "a/b/c"))
  > (let [d (str "clozy-fs-test-" (os/random-hex 8))]
  >   (fs/create-dirs (str d "/x/y"))
  >   (spit (str d "/x/f.txt") "hello")
  >   (println (fs/size (str d "/x/f.txt")) (map fs/file-name (fs/list-dir d)) (map fs/file-name (fs/glob d "**/*.txt")))
  >   (fs/delete-tree d)
  >   (println (fs/exists? d)))
  > EOF
  $ clozy run test.clj
  c.txt gz true true a/b
  5 (x) (f.txt)
  false
