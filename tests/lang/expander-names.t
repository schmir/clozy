  $ . "$TESTDIR/../setup.sh"

The expander writes the names of some functions and forms into the code
that it makes of a pattern and of a syntax-quote. A local with one of these
names must not hide them there.

  $ cat > test.clj <<'EOF'
  > (println (let [get 5 nth 6 {:keys [x]} {:x 1} [a b] [7 8]] [get nth x a b]))
  > (println (let [list 1 concat 2 seq 3 vec 4 xs [5 6]] `(a ~list ~@xs)))
  > (println (let [list 1 concat 2 seq 3 vec 4 xs [5 6]] `[a ~vec ~@xs]))
  > (println (let [let 5 quote 6 {:keys [x]} {:x 3}] `(a ~let ~quote ~x)))
  > (println ((fn [get nth {:keys [x]} [y]] [get nth x y]) 1 2 {:x 3} [4]))
  > (println (loop [nthnext [1 2 3] acc 0] (let [[a & r] nthnext] (if a (recur r (+ acc a)) acc))))
  > (println (loop [[a & get] [1 2 3] nth 0] (if a (recur get (+ nth a)) nth)))
  > (println (try (throw [7]) (catch nth (let [[a] nth] a))))
  > (println (try (throw {:k 8}) (catch get (let [{:keys [k]} get] k))))
  > (println ((fn seq [n] (if (< n 1) 0 (+ n (seq (- n 1))))) 3))
  > (println ((fn vec ([] 0) ([n] (if (< n 1) 0 (+ n (vec (- n 1)))))) 3))
  > (println ((fn nth [[a]] a) [1]))
  > (println (let [get {:a 1}] (get :a)))
  > EOF
  $ clozy run test.clj
  [5 6 1 7 8]
  (a 1 5 6)
  [a 4 5 6]
  (a 5 6 3)
  [1 2 3 4]
  6
  6
  7
  8
  6
  6
  1
  1

A name that the namespace defines is not the function that the expander
wrote.

  $ cat > test.clj <<'EOF'
  > (ns app)
  > (defn concat [a b] :mine)
  > (defn seq [x] :mine)
  > (println `(a ~@[1 2] b))
  > (println (let [[a & more] [1 2 3]] [a more]))
  > EOF
  $ clozy run test.clj
  (a 1 2 b)
  [1 (2 3)]

A local with the name of a core form does not hide the form where the
expander or a macro wrote it. The local is still a value. A local called fn,
let or loop can be called when the arguments are not those of the form.

  $ cat > test.clj <<'EOF'
  > (println (let [let 1] ((fn [[a]] a) [42])))
  > (println (let [if 1] (when true 42)))
  > (println (let [do 1 loop 2 fn 3 try 4] [do loop fn try (let [x 5] x)]))
  > (println (let [let 1] (for [x [1 2 3] :when (odd? x)] x)))
  > (defn apply-fn [fn x] (fn x))
  > (println (apply-fn inc 1) (let [fn inc] (fn (fn 1))) (let [loop inc] (loop 1)))
  > EOF
  $ clozy run test.clj
  42
  42
  [1 2 3 4 5]
  (1 3)
  2 3 2

A local called set or throw does not hide the function that the expander
wrote for a set with a splice or for an unsupported form.

  $ cat > test.clj <<'EOF'
  > (println (let [set (fn [_] :hijacked) xs [1 2]] `#{~@xs}))
  > (println (let [throw (fn [_] :hijacked)] (try (var x) (catch :default e (:error e)))))
  > (println (let [set conj throw (fn [x] [:mine x])] [(set #{1} 2) (throw 1)]))
  > EOF
  $ clozy run test.clj
  #{1 2}
  :Unsupported
  [#{1 2} [:mine 1]]

A local called recur does not hide the recur form.

  $ cat > test.clj <<'EOF'
  > (println (let [recur 1] (loop [i 0] (if (< i 3) (recur (inc i)) i))))
  > (println ((fn f [recur n] (if (< n 3) (recur 1 (inc n)) n)) 1 0))
  > (println (loop [recur 1 i 0] (if (< i 3) (recur recur (inc i)) i)))
  > EOF
  $ clozy run test.clj
  3
  3
  3

A definition of another namespace does not hide a core function that a macro
writes. The macros of the core library and the macros of the program keep
their meaning.

  $ cat > other-ns.clj <<'EOF'
  > (defn helper [x] (* 2 x))
  > (defmacro dbl [x] `(helper ~x))
  > (ns my.app)
  > (defn apply [& _] :mine)
  > (defn map [& _] :mine)
  > (defn helper [x] :mine)
  > (defmacro twice [x] `(do ~x ~x))
  > (println (for [x [1 2]] (inc x)) (twice 5) (user/dbl 4) (helper 4))
  > (println (letfn [(g [] 1)] (g)))
  > EOF
  $ clozy run other-ns.clj
  (2 3) 5 8 :mine
  1

A local called like a global does not hide it in the code that letfn writes.

  $ cat > letfn-names.clj <<'EOF'
  > (println (letfn [(reset! [x] x) (f [] 1)] (reset! 1)))
  > (println (letfn [(apply [x] x) (deref [x] x)] [(apply 1) (deref 2)]))
  > EOF
  $ clozy run letfn-names.clj
  1
  [1 2]

A macro can write a binder, a field, a method or a definition with the name of
a core function.

  $ cat > global-named.clj <<'EOF'
  > (defprotocol Sh (area [s]))
  > (defmacro m1 [] `(reify Sh (area [this] 1)))
  > (defmacro m2 [n] `(deftype ~n [] Sh (area [this] 2)))
  > (defmacro m3 [n] `(defrecord ~n [name type]))
  > (defmacro m4 [] `(let [{:keys [name] :or {name 9}} {}] name))
  > (defmacro m5 [] `(defn name [x] 5))
  > (defmacro m6 [] `(let [first 7] first))
  > (defmacro m7 [] `(do (defprotocol P (name [x])) (extend-type Long P (name [x] 1))))
  > (defmacro m8 [] `(let [{:syms [first]} (quote {first 1})] first))
  > (m2 T)
  > (m3 Person)
  > (println (area (m1)) (area (T.)) (:name (map->Person {:name "a"})))
  > (m5)
  > (def r5 (name 1))
  > (m7)
  > (println (m4) r5 (m6) (name 1) (m8))
  > EOF
  $ clozy run global-named.clj
  1 2 a
  9 5 7 1 1

A macro of another namespace keeps the core function that it writes.

  $ cat > macro-ns.clj <<'EOF'
  > (ns a)
  > (defmacro m [] `(map inc [1 2]))
  > (ns b)
  > (defn map [f c] :mine)
  > (println (a/m))
  > EOF
  $ clozy run macro-ns.clj
  (2 3)

A macro of another namespace does not take a global of the user namespace.

  $ cat > forward-ref.clj <<'EOF'
  > (defn helper [x] [:user x])
  > (ns a)
  > (defmacro defh [n] `(defn ~n [x] [:a x]))
  > (defmacro m1 [] `(helper 1))
  > (defh helper)
  > (println (m1))
  > EOF
  $ clozy run forward-ref.clj
  [:a 1]
