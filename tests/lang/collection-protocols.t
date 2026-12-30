  $ . "$TESTDIR/../setup.sh"

A deftype or reify that implements one of the protocols Counted, ILookup,
Associative, IPersistentMap, IPersistentCollection, IPersistentSet, Indexed
or IDeref works with the builtins that belong to it.

  $ cat > test.clj <<'EOF'
  > (deftype Lazy [state]
  >   IDeref
  >   (-deref [_] (swap! state (fn [x] (if (= x :unset) 42 x))))
  >   Counted
  >   (-count [_] 7))
  > (def l (->Lazy (atom :unset)))
  > (prn @l (deref l) (count l))
  > (deftype Squares [n]
  >   Counted (-count [_] n)
  >   Indexed
  >   (-nth [_ i] (* i i))
  >   (-nth [_ i nf] (if (< i n) (* i i) nf))
  >   ILookup
  >   (-lookup [this k] (-lookup this k nil))
  >   (-lookup [_ k nf] (if (and (int? k) (< -1 k n)) (* k k) nf))
  >   (-contains-key [_ k] (and (int? k) (< -1 k n))))
  > (def q (->Squares 5))
  > (prn (empty? q) (empty? (->Squares 0)))
  > (prn (nth q 4) (nth q 9 :none) (get q 3) (get q 9 :no) (contains? q 2) (contains? q 9) (q 4) (count q))
  > (deftype Reg [m]
  >   IPersistentCollection
  >   (-conj [_ e] (->Reg (conj m e)))
  >   (-empty [_] (->Reg #{}))
  >   Seqable (-seq [_] (seq m))
  >   IPersistentSet
  >   (-disjoin [_ k] (->Reg (disj m k)))
  >   ILookup
  >   (-lookup [_ k] (get m k))
  >   (-lookup [_ k nf] (get m k nf))
  >   (-contains-key [_ k] (contains? m k))
  >   Counted (-count [_] (count m)))
  > (def r (->Reg #{1 2}))
  > (prn (seq (conj r 3)) (seq (disj r 1)) (seq (empty r)) (set? r) (map? r) (= r #{1 2}) (= #{1 2} r))
  > (def x (reify Counted (-count [_] 99) IDeref (-deref [_] :boxed)))
  > (prn (count x) @x)
  > (deftype Plain [a])
  > (prn (:error (try (count (Plain. 1)) (catch e e))) (:error (try (deref (Plain. 1)) (catch e e))) (get (Plain. 1) :a))
  > EOF
  $ clozy test.clj | grep -v '^#<'
  42 42 7
  false true
  16 :none 9 :no true false 16 5
  (1 2 3) (2) nil true false true true
  99 :boxed
  :TypeMismatch :TypeMismatch nil

A type with IPersistentMap or IPersistentSet prints, compares and hashes as a
map or a set, also inside other collections and as a map key.

  $ cat > content.clj <<'EOF'
  > (deftype Bag [m]
  >   Seqable (-seq [_] (seq m))
  >   Counted (-count [_] (count m))
  >   ILookup (-lookup [_ k] (get m k)) (-lookup [_ k nf] (get m k nf)) (-contains-key [_ k] (contains? m k))
  >   Associative (-assoc [_ k v] (Bag. (assoc m k v)))
  >   IPersistentMap (-dissoc [_ k] (Bag. (dissoc m k)))
  >   IPersistentCollection (-conj [_ e] (Bag. (conj m e))) (-empty [_] (Bag. {})))
  > (deftype Tags [s]
  >   Seqable (-seq [_] (seq s))
  >   Counted (-count [_] (count s))
  >   ILookup (-lookup [_ k] (get s k)) (-lookup [_ k nf] (get s k nf)) (-contains-key [_ k] (contains? s k))
  >   IPersistentSet (-disjoin [_ k] (Tags. (disj s k)))
  >   IPersistentCollection (-conj [_ e] (Tags. (conj s e))) (-empty [_] (Tags. #{})))
  > (def b (->Bag {:a 1 :b 2}))
  > (def t (->Tags #{1 2}))
  > (prn b t [b {:k t}] (pr-str b) (str t))
  > (prn (= b {:a 1 :b 2}) (= {:a 1 :b 2} b) (= [b] [{:a 1 :b 2}]) (= t #{1 2}) (= (sorted-map :a 1 :b 2) b))
  > (prn (= (hash b) (hash {:a 1 :b 2})) (get {b :found} (->Bag {:b 2 :a 1})) (contains? #{t} (->Tags #{2 1})))
  > (prn (count (distinct [b (->Bag {:a 1 :b 2}) {:a 1 :b 2}])))
  > (dotimes [i 100000] (pr-str (->Bag {:i i})))
  > (prn (try (pr-str (->Bag (reify Seqable (-seq [_] (throw (ex-info "boom" {})))))) (catch e (ex-message e))))
  > EOF
  $ clozy content.clj
  {:a 1, :b 2} #{1 2} [{:a 1, :b 2} {:k #{1 2}}] "{:a 1, :b 2}" "#{1 2}"
  true true true true true
  true :found true
  1
  "boom"

The collector can run while the runtime waits for the methods of such a type.
It must keep the objects that the runtime holds: here `set`, `zipmap` and
`apply hash-map` build a map while they hash the instances, and each `-seq`
allocates.

  $ cat > gc.clj <<'EOF'
  > (deftype Bag [m]
  >   Seqable (-seq [_] (let [junk (vec (range 300))] (if (= 0 (count junk)) nil (seq m))))
  >   Counted (-count [_] (count m))
  >   ILookup (-lookup [_ k] (get m k)) (-lookup [_ k nf] (get m k nf)) (-contains-key [_ k] (contains? m k))
  >   Associative (-assoc [_ k v] (Bag. (assoc m k v)))
  >   IPersistentMap (-dissoc [_ k] (Bag. (dissoc m k)))
  >   IPersistentCollection (-conj [_ e] (Bag. (conj m e))) (-empty [_] (Bag. {})))
  > (set-gc-threshold 50000)
  > (def c0 (gc-count))
  > (def items (mapv (fn [i] (->Bag {:i i :s (str "item" i)})) (range 150)))
  > (def s (set items))
  > (prn (count s))
  > (def m (zipmap items (range 150)))
  > (prn (count m) (get m (->Bag {:i 7 :s "item7"})))
  > (def hm (apply hash-map (mapcat (fn [b] [b (:i (first (seq b)))]) (take 60 items))))
  > (prn (count hm))
  > (prn (count (distinct (concat items items))) (count (frequencies (map #(->Bag {:k (mod % 10)}) (range 100)))))
  > (prn (every? (fn [b] (contains? s b)) (map (fn [i] (->Bag {:i i :s (str "item" i)})) (range 150))))
  > (prn (count (pr-str (vec (take 40 items)))))
  > (prn (> (- (gc-count) c0) 5))
  > EOF
  $ clozy gc.clj
  150
  150 7
  60
  150 10
  true
  821
  true

A type with Comparable works with compare, sort, sort-by, the sorted collections
and vectors that hold it. The first argument of compare decides.

  $ cat > cmp.clj <<'EOF'
  > (deftype Ver [major minor]
  >   Comparable
  >   (-compare [_ o] (let [c (compare major (.-major o))] (if (zero? c) (compare minor (.-minor o)) c)))
  >   Object
  >   (toString [_] (str major "." minor)))
  > (def a (->Ver 1 2))
  > (def b (->Ver 1 10))
  > (def c (->Ver 2 0))
  > (prn (compare a b) (compare c a) (compare a a) (str (first (sort [c a b]))) (map str (sort [c b a])) (map str (sort (fn [x y] (compare y x)) [a b c])))
  > (prn (map str (sort-by identity [c a b])) (map str (sort-by (fn [v] [(.-major v) (.-minor v)]) [c a b])) (compare [a 1] [b 1]) (map str (sort [[c 1] [a 2]])) )
  > (prn (map str (sorted-set a c b a)) (map str (keys (sorted-map c 1 a 2 b 3))) (str (first (sorted-set-by (fn [x y] (compare y x)) a b c))))
  > (prn (try (compare a 5) (catch e (ex-message e))) (try (compare 5 a) (catch e (:error e))) (try (compare (->Ver 1 1) nil) (catch e (:error e))) (compare (reify Comparable (-compare [_ o] 0.5)) 1) (try (compare (reify Comparable (-compare [_ o] :x)) 1) (catch e (:error e))))
  > (prn (try (sort [a (reify Comparable (-compare [_ o] (throw (ex-info "boom" {}))))]) (catch e (ex-message e))))
  > (prn (max-key (fn [v] (.-minor v)) a b c) )
  > (prn (try (compare (reify Comparable (-compare [_ o] ##NaN)) 1) (catch e (:error e))))
  > (prn :ok)
  > EOF
  $ clozy cmp.clj
  -1 1 0 "1.2" ("1.2" "1.10" "2.0") ("2.0" "1.10" "1.2")
  ("1.2" "1.10" "2.0") ("1.2" "1.10" "2.0") -1 ("[1.2 2]" "[2.0 1]")
  ("1.2" "1.10" "2.0") ("1.2" "1.10" "2.0") "2.0"
  "TypeMismatch" :TypeMismatch 1 1 :TypeMismatch
  "boom"
  #<user/Ver>
  :TypeMismatch
  :ok

A type with IEquiv and IHash is equal and hashed by content, also as a map key, a
set member and in distinct. The first argument of = decides, and the second one
is tried when the first one has no IEquiv. A literal number or nil does not skip
the method.

  $ cat > equiv.clj <<'EOF'
  > (deftype Pt [x y]
  >   IEquiv (-equiv [_ o] (and (instance? Pt o) (= x (.-x o)) (= y (.-y o))))
  >   IHash (-hash [_] (hash [x y])))
  > (deftype Cm [n]
  >   IEquiv (-equiv [_ o] (= n (if (instance? Cm o) (.-n o) o))))
  > (deftype Plain [x])
  > (def p (->Pt 1 2))
  > (prn (= p (->Pt 1 2)) (= p (->Pt 1 3)) (= p p) (= p 5) (= p nil) (= 5 p) (= [p] [(->Pt 1 2)]) (= {:a p} {:a (->Pt 1 2)}) (not= p (->Pt 9 9)))
  > (prn (= (hash p) (hash (->Pt 1 2))) (= (hash p) (hash [1 2])))
  > (prn (count (set [p (->Pt 1 2) (->Pt 3 4)])) (get {p :v} (->Pt 1 2)) (contains? #{p} (->Pt 1 2)) (count (distinct [p (->Pt 1 2) (->Pt 3 4)])) (vals (frequencies [p (->Pt 1 2) (->Pt 3 4)])))
  > (prn (count (into {} [[p 1] [(->Pt 1 2) 2]])) (:v (assoc {} p :v)) (get (assoc {} p 1 (->Pt 1 2) 2) p) (dissoc {p 1} (->Pt 1 2)) (count (disj #{p} (->Pt 1 2))))
  > (prn (= (->Cm 5) 5) (= 5 (->Cm 5)) (= (->Cm 5) (->Cm 5)) (= (->Cm 5) 6) (= (->Plain 1) (->Plain 1)))
  > (prn (try (hash (reify IHash (-hash [_] :x))) (catch e (:error e))) (try (= (reify IEquiv (-equiv [_ o] (throw (ex-info "boom" {})))) 1) (catch e (ex-message e))) (= (reify IEquiv (-equiv [_ o] 7)) 1) (= (reify IEquiv (-equiv [_ o] nil)) 1))
  > (def big (mapv (fn [i] (->Pt i (* 2 i))) (range 2000)))
  > (prn (count (set (concat big (map (fn [i] (->Pt i (* 2 i))) (range 2000))))) (count (frequencies (concat big big))))
  > (prn (count (set (map (fn [i] (->Pt (mod i 50) 0)) (range 3000)))))
  > (deftype NoHash [x] IEquiv (-equiv [_ o] true))
  > (prn (= (->NoHash 1) 2) (try (hash (->NoHash 1)) (catch e (:error e))) (try (set [(->NoHash 1)]) (catch e (:error e))) (try (get {(->NoHash 1) 1} 1) (catch e (:error e))))
  > EOF
  $ clozy equiv.clj
  true false true false false false true true true
  true true
  2 :v true 2 (2 1)
  1 nil 2 {} 0
  true true true false false
  :TypeMismatch "boom" true false
  2000 2000
  50
  true :Unsupported :Unsupported :Unsupported

A type with IPrint is printed by its method, also inside collections. The
method gets true for pr-str and prn, and false for str, print and println. IPrint
is used before the other protocols and before toString.

  $ cat > print.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (deftype Pt [x y]
  >   IPrint (-print [_ readable] (str "#Pt[" (if readable (pr-str x) (str x)) " " y "]")))
  > (deftype Nm [s]
  >   IPrint (-print [_ readable] (if readable (str "\"" s "\"") s)))
  > (def p (->Pt "a" 2))
  > (prn p [p {:k p}] #{p} (list p) (sorted-set 1))
  > (println p [p])
  > (print p) (newline)
  > (prn (pr-str p) (str p) (pr-str [p p]) (str [p]))
  > (prn (try (pr-str (reify IPrint (-print [_ r] 5))) (catch e (:error e))) (try (pr-str (reify IPrint (-print [_ r] (throw (ex-info "boom" {}))))) (catch e (ex-message e))))
  > (prn (pr-str (reify IPrint (-print [_ r] (pr-str {:nested (->Nm "x")})))) (str (->Nm "plain")) (pr-str (->Nm "q")))
  > (prn (format "%s %s" p (->Nm "z")) (str/join "," [p (->Nm "z")]))
  > (deftype Both [m] IPrint (-print [_ r] "both") Seqable (-seq [_] (seq m)))
  > (prn (->Both {:a 1}) (str (->Both 1)))
  > (deftype Ts [] Object (toString [_] "tostring") IPrint (-print [_ r] "print"))
  > (prn (->Ts) (str (->Ts)) (pr-str (->Ts)))
  > (def n (atom 0))
  > (deftype Bad [] IPrint (-print [_ r] (apply str (repeat (swap! n inc) "x"))))
  > (prn (pr-str (->Bad)) (pr-str (->Bad)) (str [(->Bad) (->Bad)]))
  > (def calls (atom 0))
  > (deftype Once [] IPrint (-print [_ r] (swap! calls inc) "once"))
  > (prn (pr-str (->Once)) (str (->Once)) (pr-str [(->Once) (->Once)]) @calls)
  > (deftype Short [] IPrint (-print [_ r] (if (even? (swap! n inc)) "ab" "abcdef")))
  > (prn (pr-str (->Short)) (pr-str (->Short)) (count (pr-str (->Short))))
  > (set-gc-threshold 50000)
  > (dotimes [i 3000] (pr-str [(->Pt (str "k" i) i) (->Nm "z")]))
  > (prn (pr-str [(->Pt "end" 1)]))
  > (deftype Loop [] IPrint (-print [this r] (str this)))
  > (deftype Node [kids] IPrint (-print [_ r] (str "(" (apply str (map pr-str kids)) ")")))
  > (defn nest [n] (if (zero? n) (->Node []) (->Node [(nest (dec n))])))
  > (prn (try (pr-str (->Loop)) (catch e (:error e))) (try (pr-str (->Loop)) (catch e (:error e))) (count (pr-str (nest 150))))
  > EOF
  $ clozy print.clj
  #Pt["a" 2] [#Pt["a" 2] {:k #Pt["a" 2]}] #{#Pt["a" 2]} (#Pt["a" 2]) #{1}
  #Pt[a 2] [#Pt[a 2]]
  #Pt[a 2]
  "#Pt[\"a\" 2]" "#Pt[a 2]" "[#Pt[\"a\" 2] #Pt[\"a\" 2]]" "[#Pt[a 2]]"
  :TypeMismatch "boom"
  "{:nested \"x\"}" "plain" "\"q\""
  "#Pt[a 2] z" "#Pt[a 2],z"
  both "both"
  print "print" "print"
  "x" "xx" "[xxx xxxx]"
  "once" "once" "[once once]" 4
  "abcdef" "ab" 6
  "[#Pt[\"end\" 1]]"
  :Unsupported :Unsupported 302

The printer has one rule, also inside collections. For str, print, println and
format, an instance prints with IPrint, else with toString, else as #<Name>.
For pr-str and prn it prints with IPrint, else as #<Name>. T has toString, U
has IPrint, V has both and W has none.

  $ cat > matrix.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (deftype T [] Object (toString [_] "T-str"))
  > (deftype U [] IPrint (-print [_ r] (if r "U-pr" "U-str")))
  > (deftype V [] Object (toString [_] "V-tostring") IPrint (-print [_ r] (if r "V-pr" "V-str")))
  > (deftype W [])
  > (doseq [[n x] [["T" (->T)] ["U" (->U)] ["V" (->V)] ["W" (->W)]]]
  >   (println n
  >            "| str" (str x) "| str[]" (str [x]) "| pr-str" (pr-str x) "| pr-str[]" (pr-str [x])
  >            "| println-str" (print-str x) "| fmt" (format "%s" x) "| join" (str/join "," [x]) "| str2" (str "a" x))
  >   (print n "| print: ") (print x) (print " | println[]: ") (println [x]))
  > (prn (->T) (->V))
  > EOF
  $ clozy matrix.clj
  T | str T-str | str[] [T-str] | pr-str #<user/T> | pr-str[] [#<user/T>] | println-str T-str | fmt T-str | join T-str | str2 aT-str
  T | print: T-str | println[]: [T-str]
  U | str U-str | str[] [U-str] | pr-str U-pr | pr-str[] [U-pr] | println-str U-str | fmt U-str | join U-str | str2 aU-str
  U | print: U-str | println[]: [U-str]
  V | str V-str | str[] [V-str] | pr-str V-pr | pr-str[] [V-pr] | println-str V-str | fmt V-str | join V-str | str2 aV-str
  V | print: V-str | println[]: [V-str]
  W | str #<user/W> | str[] [#<user/W>] | pr-str #<user/W> | pr-str[] [#<user/W>] | println-str #<user/W> | fmt #<user/W> | join #<user/W> | str2 a#<user/W>
  W | print: #<user/W> | println[]: [#<user/W>]
  #<user/T> V-pr

A keyword or symbol that is called indirectly uses ILookup, as in (:a x):

  $ cat > test.clj <<'EOF'
  > (deftype L []
  >   ILookup
  >   (-lookup [_ k] [:one k])
  >   (-lookup [_ k d] [:two k d]))
  > (prn (map :a [(sorted-map :a 1)]) ('a (sorted-map 'a 1)))
  > (prn (map :a [(->L)]) (let [k :b] (k (->L) 0)) ('s (->L)))
  > EOF
  $ clozy run test.clj
  (1) 1
  ([:two :a nil]) [:two :b 0] [:two s nil]

apply called through a value keeps the function when the last argument is a
Seqable instance:

  $ cat > test.clj <<'EOF'
  > (def ap (identity apply))
  > (println (ap + 1 (sorted-set 2 3)) (ap + (sorted-set 2 3)) (ap str 1 2 (sorted-set 3 4)))
  > EOF
  $ clozy run test.clj
  6 5 1234
