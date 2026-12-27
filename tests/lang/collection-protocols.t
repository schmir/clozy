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
