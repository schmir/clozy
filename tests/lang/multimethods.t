  $ . "$TESTDIR/../setup.sh"

Basic defmulti and defmethod: dispatch on any value type, :default, custom
:default, optional docstring and attr-map, missing method error.

  $ cat > test.clj <<'EOF'
  > (defmulti describe "Describes a value." {:tag :demo} identity)
  > (defmethod describe nil [_] :nil)
  > (defmethod describe :kw [_] :keyword)
  > (defmethod describe "hi" [_] :string)
  > (defmethod describe 42 [_] :int)
  > (defmethod describe 'sym [_] :symbol)
  > (defmethod describe [:a :b] [_] :vec)
  > (println (map describe [nil :kw "hi" 42 'sym [:a :b]]))
  > (println (try (describe :missing) (catch e (boolean (ex-message e)))))
  > (defmulti with-def identity)
  > (defmethod with-def :known [_] :ok)
  > (defmethod with-def :default [x] [:fallback x])
  > (println (with-def :known) (with-def :other) (with-def nil))
  > (defmulti custom-def identity :default ::other)
  > (defmethod custom-def ::other [x] [:custom x])
  > (println (custom-def :anything))
  > (defmulti nil-def identity :default nil)
  > (defmethod nil-def nil [x] [:nil-default x])
  > (defmethod nil-def :x [_] :x-val)
  > (println (nil-def :x) (nil-def :y))
  > EOF
  $ clozy run test.clj
  (:nil :keyword :string :int :symbol :vec)
  true
  :ok [:fallback :other] [:fallback nil]
  [:custom :anything]
  :x-val [:nil-default :y]

Arities (0 to 6+ args), destructuring, recur, :pre/:post, recursion, apply,
higher-order use, spawn, predicates, and printing.

  $ cat > test.clj <<'EOF'
  > (defmulti f (fn [& args] (first args)))
  > (defmethod f nil [] :zero)
  > (defmethod f :a
  >   ([_] :one)
  >   ([_ x] [:two x])
  >   ([_ x y] [:three x y])
  >   ([_ x y z] [:four x y z])
  >   ([_ x y z w & more] [:many x y z w (vec more)]))
  > (defmethod f :destr [_ {:keys [a b]}] (+ a b))
  > (defmethod f :sum [_ n]
  >   (loop [i n acc 0]
  >     (if (zero? i) acc (recur (dec i) (+ acc i)))))
  > (defmethod f :checked [_ x]
  >   {:pre [(pos? x)] :post [(even? %)]}
  >   (* 2 x))
  > (defmethod f :bad-post [_ x]
  >   {:post [(even? %)]}
  >   (+ x 1))
  > (println (f) (f :a) (f :a 1) (f :a 1 2) (f :a 1 2 3) (f :a 1 2 3 4 5 6))
  > (println (f :destr {:a 3 :b 4}) (f :sum 5) (f :checked 3))
  > (println (try (f :checked -1) (catch _ :pre-failed))
  >          (try (f :bad-post 2) (catch _ :post-failed)))
  > (defmulti eval-expr :op)
  > (defmethod eval-expr :lit [{:keys [val]}] val)
  > (defmethod eval-expr :add [{:keys [a b]}] (+ (eval-expr a) (eval-expr b)))
  > (println (eval-expr {:op :add :a {:op :lit :val 10} :b {:op :add :a {:op :lit :val 20} :b {:op :lit :val 12}}}))
  > (println (apply f [:a 7 8]) ((partial f :a 9) 10) (take! (spawn f)))
  > (println (fn? f) (ifn? f) (pr-str f) (= f f) (= f eval-expr))
  > EOF
  $ clozy run test.clj
  :zero :one [:two 1] [:three 1 2] [:four 1 2 3] [:many 1 2 3 4 [5 6]]
  7 15 6
  :pre-failed :post-failed
  42
  [:three 7 8] [:three 9 10] :zero
  false true #<multifn> true false

Introspection, redefinition, removal, and defmulti re-evaluation semantics.

  $ cat > test.clj <<'EOF'
  > (defmulti m identity)
  > (println (identical? m (defmethod m :a [_] :a1)) (m :a))
  > (defmethod m :a [_] :a2)
  > (defmethod m :default [_] :def)
  > (println (m :a) (sort (keys (methods m))))
  > (println ((get-method m :a) :a) ((get-method m :unknown) :unknown))
  > (println (identical? m (remove-method m :a)) (m :a))
  > (println (identical? m (remove-all-methods m)) (methods m) (get-method m :a))
  > (defmethod m :keep [_] :kept)
  > (defmulti m (fn [_] :other))
  > (println (m :keep))
  > (def m nil)
  > (defmulti m (fn [_] :reset))
  > (defmethod m :reset [_] :fresh)
  > (println (m :anything))
  > EOF
  $ clozy run test.clj
  true :a1
  :a2 (:a :default)
  :a2 :def
  true :def
  true {} nil
  :kept
  :fresh

Hierarchies: make-hierarchy, derive, underive, parents, ancestors, descendants,
isa? (including vectors, diamonds, cycles, and error validation).

  $ cat > test.clj <<'EOF'
  > (ns test.hier)
  > (println (make-hierarchy))
  > (let [h (-> (make-hierarchy)
  >             (derive ::circle ::shape)
  >             (derive ::rect ::shape)
  >             (derive ::square ::rect)
  >             (derive ::rhombus ::shape)
  >             (derive ::square ::rhombus))]
  >   (println (= #{::rect ::rhombus} (parents h ::square))
  >            (= #{::rect ::rhombus ::shape} (ancestors h ::square))
  >            (= #{::circle ::rect ::square ::rhombus} (descendants h ::shape)))
  >   (println (isa? h ::square ::shape) (isa? h ::shape ::square)
  >            (isa? h [::square ::circle] [::shape ::shape])
  >            (isa? h [::square ::circle] [::rect ::rect]))
  >   (let [h2 (underive h ::square ::rect)]
  >     (println (= #{::rhombus} (parents h2 ::square))
  >              (= #{::rhombus ::shape} (ancestors h2 ::square))
  >              (isa? h2 ::square ::shape))))
  > (derive ::a ::b)
  > (derive ::b ::c)
  > (println (isa? ::a ::c) (= #{::b} (parents ::a))
  >          (= #{::b ::c} (ancestors ::a)) (= #{::a ::b} (descendants ::c)))
  > (underive ::a ::b)
  > (println (isa? ::a ::c) (parents ::a))
  > (println (try (derive ::x ::x) (catch _ :self-cycle))
  >          (try (derive ::c ::b) (catch e (ex-message e)))
  >          (try (derive (derive (derive (make-hierarchy) ::sq ::rect) ::rect ::shape) ::sq ::shape)
  >            (catch e (ex-message e)))
  >          (try (derive :plain ::b) (catch _ :unqual))
  >          (try (derive {} ::a ::b) (catch _ :bad-h)))
  > (underive ::b ::c)
  > EOF
  $ clozy run test.clj
  {:parents {}, :descendants {}, :ancestors {}}
  true true true
  true false true false
  true true true
  true true true true
  false nil
  :self-cycle Cyclic derivation: :test.hier/b has :test.hier/c as ancestor :test.hier/sq already has :test.hier/shape as ancestor :unqual :bad-h

Hierarchical dispatch, vector multiple dispatch, custom :hierarchy (atom with
live cache invalidation and map), ambiguity detection, and prefer-method.

  $ cat > test.clj <<'EOF'
  > (ns test.dispatch)
  > (def h (atom (-> (make-hierarchy)
  >                  (derive ::rect ::shape)
  >                  (derive ::rhombus ::shape)
  >                  (derive ::square ::rect)
  >                  (derive ::square ::rhombus))))
  > (defmulti kind identity :hierarchy h)
  > (defmethod kind ::rect [_] :rect-m)
  > (defmethod kind ::rhombus [_] :rhombus-m)
  > (defmethod kind :default [_] :default-m)
  > (println (kind ::rect) (kind ::rhombus) (kind ::other))
  > (println (try (kind ::square) (catch _ :ambiguous)))
  > (println (identical? kind (prefer-method kind ::rect ::rhombus))
  >          (prefers kind)
  >          (kind ::square))
  > (println (try (prefer-method kind ::rhombus ::rect) (catch _ :conflict)))
  > ;; Live hierarchy mutation invalidates the dispatch cache.
  > (println (kind ::circle))
  > (swap! h derive ::circle ::rect)
  > (println (kind ::circle))
  > (swap! h underive ::circle ::rect)
  > (println (kind ::circle))
  > ;; Parent-inherited preferences resolve descendants cleanly.
  > (swap! h derive ::sub-rect ::rect)
  > (swap! h derive ::sub-rhombus ::rhombus)
  > (swap! h derive ::hybrid ::sub-rect)
  > (swap! h derive ::hybrid ::sub-rhombus)
  > (defmulti inherited identity :hierarchy h)
  > (defmethod inherited ::sub-rect [_] :sub-rect-m)
  > (defmethod inherited ::sub-rhombus [_] :sub-rhombus-m)
  > (prefer-method inherited ::rect ::rhombus)
  > (println (inherited ::hybrid))
  > ;; More specific child method wins over incomparable parents without ambiguity.
  > (defmulti specific identity :hierarchy h)
  > (defmethod specific ::rect [_] :rect-m)
  > (defmethod specific ::rhombus [_] :rhombus-m)
  > (defmethod specific ::square [_] :square-m)
  > (swap! h derive ::tiny-square ::square)
  > (println (specific ::square) (specific ::tiny-square))
  > ;; Plain map hierarchy and vector multiple dispatch.
  > (def static-h (-> (make-hierarchy)
  >                   (derive :square :shape)
  >                   (derive :circle :shape)))
  > (defmulti collide (fn [a b] [a b]) :hierarchy static-h)
  > (defmethod collide [:shape :shape] [a b] [:shapes a b])
  > (defmethod collide [:square :circle] [_ _] :exact-pair)
  > (println (collide :circle :circle) (collide :square :circle))
  > EOF
  $ clozy run test.clj
  :rect-m :rhombus-m :default-m
  :ambiguous
  true {:test.dispatch/rect #{:test.dispatch/rhombus}} :rect-m
  :conflict
  :default-m
  :rect-m
  :default-m
  :sub-rect-m
  :square-m :square-m
  [:shapes :circle :circle] :exact-pair

Cross-namespace defmulti and defmethod, forward references, and load-file.

  $ mkdir -p lib/shapes
  $ cat > lib/shapes/core.clj <<'EOF'
  > (ns shapes.core)
  > (defn total-area [xs] (reduce + (map area xs)))
  > (defmulti area :kind)
  > (defmethod area :circle [{:keys [r]}] (* 3 r r))
  > EOF
  $ cat > lib/shapes/extra.clj <<'EOF'
  > (ns shapes.extra (:require [shapes.core :as s]))
  > (defmethod s/area :rect [{:keys [w h]}] (* w h))
  > EOF
  $ cat > main.clj <<'EOF'
  > (ns user (:require [shapes.core :refer [area total-area]] [shapes.extra]))
  > (println (area {:kind :circle :r 2}) (area {:kind :rect :w 3 :h 4})
  >          (total-area [{:kind :circle :r 2} {:kind :rect :w 3 :h 4}]))
  > EOF
  $ clozy run -I lib main.clj
  12 12 24

  $ cat > plugin.clj <<'EOF'
  > (defmulti greet :lang)
  > (defmethod greet :en [_] "hello")
  > (defmethod greet :de [_] "hallo")
  > EOF
  $ cat > loader.clj <<'EOF'
  > (let [m (load-file "plugin.clj")
  >       g (get m 'greet)]
  >   (println (g {:lang :en}) (g {:lang :de})))
  > EOF
  $ clozy run loader.clj
  hello hallo

Condition maps on fn/defn/defmethod: leading non-pre/post maps are dropped
without evaluation, :pre allows recur, :post rejects recur at compile time,
and non-vector :pre/:post are rejected at compile time.

  $ cat > cond.clj <<'EOF'
  > (defn dropped [x]
  >   {:other (throw :must-not-run)}
  >   (+ x 1))
  > (defn pre-recur [n acc]
  >   {:pre [(>= n 0)]}
  >   (if (zero? n) acc (recur (dec n) (+ acc n))))
  > (println (dropped 4) (pre-recur 5 0))
  > EOF
  $ clozy run cond.clj
  5 15

  $ cat > post-recur.clj <<'EOF'
  > (defn f [n]
  >   {:post [(>= % 0)]}
  >   (if (zero? n) 0 (recur (dec n))))
  > (f 2)
  > EOF
  $ clozy run post-recur.clj
  *RecurNotTail* (glob)
  [1]

  $ cat > bad-pre.clj <<'EOF'
  > (defn f [x] {:pre (pos? x)} x)
  > EOF
  $ clozy run bad-pre.clj
  *:pre condition must be a vector* (glob)
  [1]

  $ cat > bad-post.clj <<'EOF'
  > (defn f [x] {:post (pos? %)} x)
  > EOF
  $ clozy run bad-post.clj
  *:post condition must be a vector* (glob)
  [1]
