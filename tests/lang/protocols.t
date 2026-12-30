  $ . "$TESTDIR/../setup.sh"

Basic defprotocol, deftype, constructors (->Type, new, Type.), field access
(.-field), type, instance?, satisfies?, extends?, extenders, and printing.

  $ cat > test.clj <<'EOF'
  > (defprotocol Named
  >   "A thing that has a name."
  >   (name-of [this] "Returns the name.")
  >   (greet [this] [this greeting] "Greets the thing."))
  > (defprotocol Marker)
  > (deftype Point [x y])
  > (deftype Person [^String n]
  >   Named
  >   (name-of [_] [:person n])
  >   (greet [_] [:person :hello n])
  >   (greet [_ greeting] [:person greeting n]))
  > (deftype Tagged [] Marker)
  > (let [p1 (->Point 1 2)
  >       p2 (new Point 3 4)
  >       p3 (Point. nil false)
  >       ada (->Person "Ada")
  >       t (->Tagged)]
  >   (println [(.-x p1) (.-y p1)] [(.-x p2) (.-y p2)] [(.-x p3) (.-y p3)])
  >   (println (= p1 p1) (= p1 (->Point 1 2)) (identical? Point (type p1)))
  >   (println (instance? Point p1) (instance? Person p1) (instance? Object p1) (instance? Object nil))
  >   (println (name-of ada) (greet ada) (greet ada :hi))
  >   (println (satisfies? Named ada) (satisfies? Named p1) (satisfies? Marker t))
  >   (println (extends? Named Person) (extends? Named Point) (extends? Marker Tagged))
  >   (println (= [Person] (vec (extenders Named))) (= [Tagged] (vec (extenders Marker))))
  >   (println (pr-str Point) (pr-str p1)))
  > (println (try (name-of (->Point 1 2)) (catch e (boolean (ex-message e))))
  >          (try (name-of nil) (catch e (boolean (ex-message e))))
  >          (try (apply name-of []) (catch e (:error e)))
  >          (try (apply greet [(->Person "Ada") :a :b]) (catch e (:error e)))
  >          (try (.-z (->Point 1 2)) (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  [1 2] [3 4] [nil false]
  true false true
  true false true false
  [:person Ada] [:person :hello Ada] [:person :hi Ada]
  true false true
  true false true
  true true
  #<type user/Point> #<user/Point>
  true true :ArityMismatch :ArityMismatch :NoSuchField

Mutable fields (^:volatile-mutable and ^:unsynchronized-mutable), set! inside
methods and via (set! (.-field obj) val), self-reference, recur without this,
parameter shadowing of fields, and destructuring in methods.

  $ cat > test.clj <<'EOF'
  > (defprotocol Cell
  >   (cell-val [this])
  >   (cell-tag [this])
  >   (set-cell! [this v t]))
  > (deftype Slot [^:volatile-mutable value ^:unsynchronized-mutable tag]
  >   Cell
  >   (cell-val [_] value)
  >   (cell-tag [_] tag)
  >   (set-cell! [_ v t]
  >     (set! value v)
  >     (set! tag t)
  >     [value tag]))
  > (let [s (->Slot 1 :a)]
  >   (println (cell-val s) (cell-tag s) (set-cell! s 2 :b) [(.-value s) (.-tag s)])
  >   (set! (.-value s) 99)
  >   (println (cell-val s)))
  > (defprotocol Ops
  >   (self-ref [this])
  >   (same-type? [this x])
  >   (make-next [this v])
  >   (countdown [this n acc])
  >   (shadow [this value])
  >   (destr [this m]))
  > (deftype Node [value]
  >   Ops
  >   (self-ref [this] this)
  >   (same-type? [_ x] (instance? Node x))
  >   (make-next [_ v] (new Node v))
  >   (countdown [_ n acc] (if (zero? n) (+ acc value) (recur (dec n) (+ acc n))))
  >   (shadow [_ value] (+ value 100))
  >   (destr [_ {:keys [k]}] (+ value k)))
  > (let [n (->Node 5)]
  >   (println (identical? n (self-ref n)) (same-type? n (make-next n 7)) (.-value (make-next n 7)))
  >   (println (countdown n 4 0) (shadow n 1) (destr n {:k 10})))
  > (println (try (set! (.-value (->Node 1)) 2) (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  1 :a [2 :b] [2 :b]
  99
  true true 7
  15 101 15
  :ImmutableField

extend, extend-type, extend-protocol, built-in types, nil, and Object fallback.

  $ cat > test.clj <<'EOF'
  > (defprotocol Show
  >   (show [this])
  >   (show-with [this prefix]))
  > (extend-protocol Show
  >   nil
  >   (show [_] "nil")
  >   (show-with [_ p] (str p "nil"))
  >   String
  >   (show [s] (str "str:" s))
  >   (show-with [s p] (str p s))
  >   Long
  >   (show [n] (str "int:" n))
  >   Vector
  >   (show [v] (str "vec:" (count v)))
  >   Object
  >   (show [x] (str "obj:" (pr-str x)))
  >   (show-with [x p] (str p (pr-str x))))
  > (println (show nil) (show "hi") (show 42) (show [1 2 3]) (show :kw) (show {:a 1}))
  > (println (show-with nil ">") (show-with "hi" ">") (show-with :kw ">"))
  > (println (try (show-with 42 ">") (catch e (boolean (ex-message e)))))
  > (println (satisfies? Show nil) (satisfies? Show :kw) (extends? Show Keyword) (extends? Show nil))
  > (deftype Box [v])
  > (extend-type Box
  >   Show
  >   (show [b] (str "box:" (.-v b))))
  > (println (show (->Box 7)) (try (show-with (->Box 7) ">") (catch e (boolean (ex-message e)))))
  > (extend Double Show {:show (fn [d] (str "dbl:" d))})
  > (println (show 1.5))
  > (println (identical? (type []) (type [1 2]))
  >          (identical? (type {}) (type {:a 1}))
  >          (identical? (type (list 1)) (type (range 3)))
  >          (identical? (type (type [])) (type (type {})))
  >          (instance? Type String)
  >          (instance? Type Box)
  >          (nil? (type nil)))
  > (println (isa? String Object) (isa? Box Object) (isa? [String Box] [Object Object])
  >          (isa? nil Object) (= #{Object} (parents String)) (= #{Object} (ancestors Box))
  >          (nil? (parents Object)))
  > EOF
  $ clozy run test.clj
  nil str:hi int:42 vec:3 obj::kw obj:{:a 1}
  >nil >hi >:kw
  true
  true true true true
  box:7 true
  dbl:1.5
  true true true true true true true
  true true true false true true true

reify: closures over lexical locals, shared type across evaluations, Object
toString override, multiple protocols, multi-arity, recur without this,
satisfies?, partial impl error, and no leak into protocol extenders.

  $ cat > test.clj <<'EOF'
  > (require '[clojure.string :as str])
  > (defprotocol Greeter
  >   (greet [this] [this who])
  >   (spin [this n]))
  > (defprotocol Tag)
  > (defn make-greeter [prefix]
  >   (reify
  >     Object
  >     (toString [_] (str "Greeter:" prefix))
  >     Greeter
  >     (greet [_] prefix)
  >     (greet [_ who] (str prefix ", " who))
  >     (spin [_ n] (if (zero? n) :done (recur (dec n))))
  >     Tag))
  > (let [g1 (make-greeter "Hello")
  >       g2 (make-greeter "Hi")]
  >   (println (greet g1) (greet g1 "world") (greet g2 "Ada") (spin g1 3))
  >   (println (str g1) (str "<" g2 ">") (identical? (type g1) (type g2)))
  >   (println (satisfies? Greeter g1) (satisfies? Tag g1) (nil? (extenders Greeter))))
  > (deftype Labeled [k v]
  >   Object
  >   (toString [_] (str k "=" v)))
  > (let [p (->Labeled :a 1)
  >       q (->Labeled :b 2)]
  >   (println (str p) (print-str p) (format "%s,%s" p q) (str/join "-" [p q]))
  >   (println p q))
  > (extend-type Object Greeter (greet [_] :obj) (spin [_ _] :obj-spin))
  > (let [partial-g (reify Greeter (greet [_] :only-greet))]
  >   (println (greet partial-g) (try (spin partial-g 1) (catch e (boolean (ex-message e))))))
  > (println (try (deftype BadObj [] Object (hashCode [_] 1)) (catch e (boolean (ex-message e))))
  >          (try (extend-type String Object (toString [s] s)) (catch e (:error e))))
  > (defmacro it-m [] 'it)
  > (defn make-unhygienic [it] (reify Greeter (greet [_] (it-m))))
  > (defn make-nested-unhygienic [it]
  >   (reify Greeter (greet [_] (reify Greeter (greet [_] (it-m))))))
  > (println (greet (make-unhygienic 7)) (greet (make-unhygienic 8)))
  > (println (greet (greet (make-nested-unhygienic 1))) (greet (greet (make-nested-unhygienic 2))))
  > EOF
  $ clozy run test.clj
  Hello Hello, world Hi, Ada :done
  Greeter:Hello <Greeter:Hi> true
  true true true
  :a=1 :a=1 :a=1,:b=2 :a=1-:b=2
  :a=1 :b=2
  :only-greet true
  true :TypeMismatch
  7 8
  1 2

Mutable-field metadata is only kept in deftype field vectors, not elsewhere.

  $ cat > mut-meta.clj <<'EOF'
  > (println (let [^:unsynchronized-mutable x 1] x)
  >          (pr-str '^:volatile-mutable x)
  >          (pr-str '(deftype Foo [^:volatile-mutable x])))
  > EOF
  $ clozy run mut-meta.clj
  1 x (deftype Foo [x])

Cross-namespace protocols and deftype, hierarchies with deftype, and load-file.

  $ mkdir -p lib/geo
  $ cat > lib/geo/proto.clj <<'EOF'
  > (ns geo.proto)
  > (defprotocol Shape
  >   (area [this]))
  > (defn total-area [xs] (reduce + (map area xs)))
  > (deftype Circle [r]
  >   Shape
  >   (area [_] (* 3 r r)))
  > EOF
  $ cat > lib/geo/rect.clj <<'EOF'
  > (ns geo.rect (:require [geo.proto :as p]))
  > (deftype Rect [w h]
  >   p/Shape
  >   (area [_] (* w h)))
  > EOF
  $ cat > main.clj <<'EOF'
  > (ns user (:require [geo.proto :as p :refer [Shape area total-area Circle ->Circle]]
  >                    [geo.rect :refer [Rect ->Rect]]))
  > (println (area (->Circle 2)) (area (Rect. 3 4)) (total-area [(->Circle 2) (->Rect 3 4)]))
  > (derive Circle ::shape)
  > (derive Rect ::shape)
  > (defmulti describe-kind type)
  > (defmethod describe-kind ::shape [s] [:shape (area s)])
  > (println (isa? Circle ::shape) (describe-kind (->Circle 2)) (describe-kind (->Rect 3 4)))
  > EOF
  $ clozy run -I lib main.clj
  12 12 24
  true [:shape 12] [:shape 12]

  $ cat > mod.clj <<'EOF'
  > (defprotocol Val (get-val [this]))
  > (deftype Wrap [x] Val (get-val [_] x))
  > EOF
  $ cat > loader.clj <<'EOF'
  > (let [m (load-file "mod.clj")
  >       w ((get m 'user/->Wrap) 42)]
  >   (println ((get m 'user/get-val) w) (instance? (get m 'user/Wrap) w)))
  > EOF
  $ clozy run loader.clj
  42 true

A local with the same name as a form emitted by defprotocol or deftype (such as
atom or extend) does not shadow the emitted call.

  $ cat > shadow.clj <<'EOF'
  > (let [atom 5
  >       extend 9]
  >   (defprotocol ShadowP (shadow-m [this]))
  >   (deftype ShadowT [x] ShadowP (shadow-m [_] x))
  >   (println atom extend (shadow-m (->ShadowT 42))))
  > EOF
  $ clozy run shadow.clj
  5 9 42

Compile-time and run-time validation errors for deftype and protocols.

  $ cat > bad-set.clj <<'EOF'
  > (defprotocol P (f [this]))
  > (deftype Immutable [x]
  >   P
  >   (f [_] (set! x 1)))
  > EOF
  $ clozy run bad-set.clj
  *cannot set! x* (glob)
  [1]

  $ cat > bad-local.clj <<'EOF'
  > (defprotocol P (f [this]))
  > (let [outer 1]
  >   (deftype NoClose []
  >     P
  >     (f [_] outer)))
  > EOF
  $ clozy run bad-local.clj
  *deftype method body cannot refer to local outer* (glob)
  [1]

  $ cat > bad-method.clj <<'EOF'
  > (defprotocol P (f [this]))
  > (deftype Bad []
  >   P
  >   (f [_] 1)
  >   (no-such [_] 2))
  > EOF
  $ clozy run bad-method.clj
  *is not part of protocol* (glob)
    at clojure.core/%check-proto-impl (core.clj:*) (glob)
    at clojure.core/extend (core.clj:*) (glob)
    at bad-method.clj:2:1
  [1]
