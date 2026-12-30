  $ . "$TESTDIR/../setup.sh"

clozy.io provides Closeable, Reader, StringReader, Writer, StringWriter,
and hooks clojure.core/slurp and clojure.core/spit.

  $ cat > test.clj <<'EOF'
  > (ns test.io (:require [clozy.io :as io] [clojure.string :as str]))
  > (println (slurp (io/string-reader "already open"))
  >          (pr-str (slurp (io/string-reader "")))
  >          (pr-str (slurp (io/->StringReader "a\nb"))))
  > (println (slurp (io/string-reader "héllo → 世界")))
  > (let [r (io/string-reader "héllo\r\nsecond\n\nlast")]
  >   (println (io/reader? r) (satisfies? io/Reader r) (satisfies? io/Closeable r))
  >   (println (io/read-char r) (io/read-char r) (io/read-line r))
  >   (println (io/read-line r) (pr-str (io/read-line r)) (io/read-line r) (io/read-line r)))
  > (let [r (io/string-reader "a\rb\r\n\n\rc\r")]
  >   (prn (loop [acc []]
  >          (if-let [l (io/read-line r)]
  >            (recur (conj acc l))
  >            acc))))
  > (let [r (io/string-reader "first\nrest")]
  >   (println (io/read-line r) (slurp r))
  >   (println (try (io/read-all r) (catch e (ex-message e)))))
  > ;; Interleaving read-char, read-line and read-all preserves exact endings.
  > (let [r1 (io/string-reader "a\r\nb\nc\n")
  >       r2 (io/string-reader "a\r\nb\nc")
  >       r3 (io/string-reader "x\ny\n")]
  >   (prn [(io/read-char r1) (= (io/read-char r1) "\r") (io/read-all r1) (io/read-all r1)])
  >   (prn [(io/read-char r2) (io/read-line r2) (io/read-all r2)])
  >   (prn [(io/read-char r3) (io/read-all r3)]))
  > ;; Reading many lines stays linear.
  > (let [r (io/string-reader (str/join "\n" (repeat 5000 "line")))]
  >   (println (loop [n 0] (if (io/read-line r) (recur (+ n 1)) n))))
  > (let [r (io/string-reader "x")]
  >   (io/close r)
  >   (println (try (slurp r) (catch e (ex-message e)))))
  > (println (try (io/string-reader 42) (catch e (:error e)))
  >          (try (io/->StringReader 42) (catch e (:error e)))
  >          (try (slurp nil) (catch e (:error e))))
  > ;; File paths still work with clozy.io loaded.
  > (spit "hello.txt" "from file")
  > (println (slurp "hello.txt") (slurp "hello.txt" :encoding "UTF-8"))
  > ;; Custom Reader via reify works with slurp, with and without Closeable.
  > (let [closed (atom false)
  >       r1 (reify
  >            io/Reader
  >            (read-all [_] "reified-1")
  >            io/Closeable
  >            (close [_] (reset! closed true) nil))
  >       r2 (reify
  >            io/Reader
  >            (read-all [_] "reified-2"))]
  >   (println (slurp r1) @closed (slurp r2)))
  > ;; slurp checks its options for a Reader as it does for a path.
  > (println (slurp (io/string-reader "opt") :encoding "utf8")
  >          (try (slurp (io/string-reader "x") :encoding "latin1") (catch e (:error e)))
  >          (try (slurp (io/string-reader "x") :bogus 1) (catch e (:error e)))
  >          (try (slurp (io/string-reader "x") :encoding) (catch e (:error e))))
  > ;; An error from close does not hide the error from read-all.
  > (let [closed (atom false)
  >       r (reify
  >           io/Reader
  >           (read-all [_] (throw (ex-info "read failed" {})))
  >           io/Closeable
  >           (close [_] (reset! closed true) (throw (ex-info "close failed" {}))))]
  >   (println (try (slurp r) (catch e (ex-message e))) @closed))
  > ;; slurp of a Reader always gives a string.
  > (println (try (slurp (reify io/Reader (read-all [_] 42))) (catch e (:error e))))
  > ;; StringWriter collects text and implements Writer, Closeable and Object/toString.
  > (let [w (io/string-writer)]
  >   (println (io/writer? w) (satisfies? io/Writer w) (satisfies? io/Closeable w) (pr-str (str w)))
  >   (io/write w "héllo ")
  >   (io/write w "→ 世界")
  >   (io/close w)
  >   (println (str w)))
  > ;; spit writes (str content) to a StringWriter and returns nil.
  > (let [w (io/string-writer)]
  >   (println (spit w "one ") (spit w [2 3]) (spit w nil) (spit w (reify Object (toString [_] "!"))))
  >   (println (str w)))
  > ;; spit to a file also uses Object/toString.
  > (spit "obj.txt" (reify Object (toString [_] "from toString")))
  > (println (slurp "obj.txt"))
  > ;; Custom Writer via reify works with spit, with and without Closeable.
  > (let [buf (atom "")
  >       closed (atom false)
  >       w1 (reify
  >            io/Writer
  >            (write [_ s] (swap! buf str s) :ignored)
  >            io/Closeable
  >            (close [_] (reset! closed true) nil))
  >       w2 (reify
  >            io/Writer
  >            (write [_ s] (swap! buf str "|" s)))]
  >   (println (spit w1 "a") @closed (spit w2 "b") @buf))
  > ;; spit checks its options and target for a Writer as it does for a path.
  > (let [w (io/string-writer)]
  >   (spit w "ok" :append true :encoding "utf8")
  >   (println (str w)
  >            (try (spit w "x" :encoding "latin1") (catch e (:error e)))
  >            (try (spit w "x" :bogus 1) (catch e (:error e)))
  >            (try (spit w "x" :encoding) (catch e (:error e)))
  >            (try (spit nil "x") (catch e (:error e)))
  >            (try (io/write w 42) (catch e (:error e)))))
  > ;; An error from close does not hide the error from write or toString.
  > (let [closed (atom false)
  >       w (reify
  >           io/Writer
  >           (write [_ _] (throw (ex-info "write failed" {})))
  >           io/Closeable
  >           (close [_] (reset! closed true) (throw (ex-info "close failed" {}))))]
  >   (println (try (spit w "x") (catch e (ex-message e))) @closed))
  > (let [closed (atom false)
  >       w (reify
  >           io/Writer
  >           (write [_ _] nil)
  >           io/Closeable
  >           (close [_] (reset! closed true) (throw (ex-info "close failed" {}))))
  >       bad (reify Object (toString [_] (throw (ex-info "str failed" {}))))]
  >   (println (try (spit w bad) (catch e (ex-message e))) @closed))
  > EOF
  $ clozy run test.clj
  already open "" "a\nb"
  héllo → 世界
  true true true
  h é llo
  second "" last nil
  ["a" "b" "" "" "c"]
  first rest
  Stream closed
  ["a" true "\nb\nc\n" ""]
  ["a" "" "b\nc"]
  ["x" "\ny\n"]
  5000
  Stream closed
  :TypeMismatch :TypeMismatch :TypeMismatch
  from file from file
  reified-1 true reified-2
  opt :Unsupported :TypeMismatch :ArityMismatch
  read failed true
  :TypeMismatch
  true true true ""
  héllo → 世界
  nil nil nil nil
  one [2 3]!
  from toString
  nil true nil a|b
  ok :Unsupported :TypeMismatch :ArityMismatch :TypeMismatch :TypeMismatch
  write failed true
  str failed true

spit writes a collection as pr-str does, so the strings in it keep their
quotes. A float keeps its fraction.

  $ cat > spit-colls.clj <<'EOF'
  > (spit "v.txt" [1 "a" 1.0])
  > (spit "m.txt" {:a "s"})
  > (spit "l.txt" (list "a" 2))
  > (spit "n.txt" nil)
  > (println (slurp "v.txt") (slurp "m.txt") (slurp "l.txt") (pr-str (slurp "n.txt")))
  > EOF
  $ clozy run spit-colls.clj
  [1 "a" 1.0] {:a "s"} ("a" 2) ""

An option error closes the stream too. A Writer ignores :append and always
appends, as in Clojure.

  $ cat > opts-close.clj <<'EOF'
  > (ns test.opts (:require [clozy.io :as io]))
  > (let [closed (atom [])
  >       r (reify
  >           io/Reader
  >           (read-all [_] "x")
  >           io/Closeable
  >           (close [_] (swap! closed conj :r) nil))
  >       w (reify
  >           io/Writer
  >           (write [_ _] nil)
  >           io/Closeable
  >           (close [_] (swap! closed conj :w) nil))]
  >   (println (try (slurp r :bogus 1) (catch e (:error e)))
  >            (try (spit w "x" :encoding "latin1") (catch e (:error e)))
  >            @closed))
  > (let [w (io/string-writer)]
  >   (spit w "a")
  >   (spit w "b" :append false)
  >   (println (str w)))
  > EOF
  $ clozy run opts-close.clj
  :TypeMismatch :Unsupported [:r :w]
  ab

read-char, read-line and read-all can follow each other, also inside a \r\n
line ending.

  $ cat > mixed.clj <<'EOF'
  > (ns test.mixed (:require [clozy.io :as io]))
  > (let [r (io/string-reader "ab\r\ncd\ne")]
  >   (println (io/read-char r) (io/read-char r) (= "\r" (io/read-char r))
  >            (pr-str (io/read-line r)) (io/read-char r)
  >            (pr-str (io/read-all r)) (io/read-line r) (pr-str (io/read-all r))))
  > (let [r (io/string-reader "a\r\nb")]
  >   (println (mapv (fn [_] (io/read-char r)) (range 5))))
  > (let [r (io/string-reader "a\r\r\nb\r")]
  >   (prn (io/read-line r) (io/read-line r) (io/read-line r) (io/read-line r)))
  > (let [r (io/string-reader "a\nb")]
  >   (io/read-line r)
  >   (io/close r)
  >   (println (try (io/read-line r) (catch e (ex-message e)))
  >            (try (io/read-char r) (catch e (ex-message e)))
  >            (try (io/read-all r) (catch e (ex-message e)))))
  > EOF
  $ clozy run mixed.clj | tr '\r' 'R'
  a b true "" c "d\ne" nil ""
  [a R 
   b nil]
  "a" "" "b" nil
  Stream closed Stream closed Stream closed

Each read costs the same at any position, so a long text reads fast.

  $ cat > long.clj <<'EOF'
  > (ns test.long (:require [clozy.io :as io]))
  > (let [r (io/string-reader (apply str (repeat 100000 "line of text\n")))]
  >   (println (loop [n 0] (if (io/read-line r) (recur (+ n 1)) n))))
  > (let [r (io/string-reader (apply str (repeat 20000 "ab\n")))]
  >   (println (loop [n 0] (if (io/read-char r) (recur (+ n 1)) n))))
  > EOF
  $ within 30 clozy run long.clj
  100000
  60000
