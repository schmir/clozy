A program that clozy build packs gives the same output as clozy run, across
builtins, collections, strings, transducers, macros, and I/O.

  $ . "$TESTDIR/../setup.sh"
  $ cat > parity.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (defn err [f] (try (f) :ok (catch e (:error e))))
  > (defonce once-val 10)
  > (defonce once-val 20)
  > (println "eq/cmp"
  >   (identical? :a :a)
  >   (identical? [1] [1])
  >   (double? 1.5)
  >   (double? 1)
  >   (= ##NaN ##NaN)
  >   (= #{1 ##NaN} #{1 ##NaN})
  >   (get {##NaN 1} ##NaN)
  >   (count (conj #{##NaN} ##NaN))
  >   (compare nil 1)
  >   (compare false true)
  >   (compare [1 2] [1 3])
  >   (compare :a/b :a/c))
  > (println "colls"
  >   ('a {'a 1})
  >   ('b {'a 1} :none)
  >   (contains? "abc" 2)
  >   (err #(contains? '(1 2) 0))
  >   (keys [])
  >   (vals [[:a 1] [:b 2]])
  >   (key (first {:k 9}))
  >   (err #(key {:k 9}))
  >   (nth nil 3 :miss))
  > (println "str"
  >   (count (apply str (repeat 200 "ab")))
  >   (count (apply pr-str (repeat 100 1)))
  >   (count (apply format (apply str (repeat 80 "%d")) (range 80)))
  >   (pr-str (str/replace "x" "" "y"))
  >   (str/upper-case :abc)
  >   (str/starts-with? 'ab "a"))
  > (println "xform/mac"
  >   (transduce (comp (filter odd?) (map #(* % 10))) conj [] (range 6))
  >   (sequence (comp (map +) (take 2)) [1 2 3] [10 20 30])
  >   (letfn [(even-n? [n] (if (= n 0) true (odd-n? (- n 1))))
  >           (odd-n? [n] (if (= n 0) false (even-n? (- n 1))))]
  >     (even-n? 6))
  >   once-val
  >   (for [x [1 2 3 4] :while (< x 3)] x)
  >   (try (throw (ex-info "x" {})) (catch js/Error e (ex-message e)))
  >   '#{1 2}
  >   (-> #{1 2} (conj 3) count)
  >   (case #{1 2} #{1 2} :matched :no)
  >   ((some-fn :a) {}))
  > (spit "enc.txt" "héllo" :encoding "UTF-8")
  > (spit "enc.txt" " 世界" :append true :encoding "utf-8")
  > (println "io"
  >   (slurp "enc.txt" :encoding "UTF-8")
  >   (err #(spit "enc.txt" "x" :encoding "ISO-8859-1"))
  >   (err #(slurp "enc.txt" :encoding "ISO-8859-1")))
  > EOF
  $ clozy build parity.clj -o parity-packed
  $ ./parity-packed > packed.out
  $ cat packed.out
  eq/cmp true false true false false false nil 2 -1 -1 -1 -1
  colls 1 :none true :TypeMismatch nil (1 2) :k :TypeMismatch :miss
  str 400 199 150 "yxy" :ABC true
  xform/mac [10 30 50] (11 22) true 10 (1 2) x #{1 2} 3 :matched nil
  io héllo 世界 :Unsupported :Unsupported
  $ clozy run parity.clj > run.out
  $ diff -u packed.out run.out

  $ cat > show-args.clj <<'EOF'
  > (println (command-line-args))
  > EOF
  $ clozy run show-args.clj a b
  [a b]
  $ clozy run show-args.clj -- a
  [-- a]
  $ clozy run show-args.clj --wasm-runtime
  [--wasm-runtime]
  $ clozy build show-args.clj -o show-args
  $ ./show-args -- a --wasm-runtime
  [-- a --wasm-runtime]

*command-line-args* is the same seq in a packed program, and nil with no
arguments.

  $ cat > show-seq.clj <<'EOF'
  > (println (pr-str *command-line-args*))
  > EOF
  $ clozy build show-seq.clj -o show-seq
  $ ./show-seq
  nil
  $ ./show-seq -- a --wasm-runtime
  ("--" "a" "--wasm-runtime")
  $ clozy build show-seq.clj -o show-seq-full --with-compiler
  $ ./show-seq-full b
  ("b")

Built programs with --with-compiler and clozy run support load-file with set
literals and defonce exports.

  $ cat > loaded.clj <<'EOF'
  > (defonce n 42)
  > (defonce n 99)
  > (def s (conj prelude-set 3))
  > EOF
  $ cat > loader.clj <<'EOF'
  > (let [m (load-file "loaded.clj" {:forms ['(def prelude-set #{1 2})]})]
  >   (println (get m 'user/n) (sort (get m 'user/s))))
  > EOF
  $ clozy run loader.clj
  42 (1 2 3)
  $ clozy build loader.clj -o loader --with-compiler
  $ ./loader
  42 (1 2 3)

An error that nobody catches has the same trace in a packed program, with
or without the compiler.

  $ cat > fail.clj <<'EOF'
  > (defn f [x] (+ x "a"))
  > (defn g [] (inc (f 1)))
  > (println (g))
  > EOF
  $ clozy run fail.clj 2> run.err
  [1]
  $ cat run.err
  error: TypeMismatch
    at user/f (fail.clj:1:13)
    at user/g (fail.clj:2:17)
    at fail.clj:3:10
  $ clozy build fail.clj -o fail
  $ ./fail 2> packed.err
  [1]
  $ diff run.err packed.err
  $ clozy build fail.clj -o fail-c --with-compiler
  $ ./fail-c 2> packed-c.err
  [1]
  $ diff run.err packed-c.err
