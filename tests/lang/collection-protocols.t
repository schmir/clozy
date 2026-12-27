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
