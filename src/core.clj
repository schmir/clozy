; The core library. It is compiled in front of every program.
;
; This file is a derivative of clojure.core, Copyright (c) Rich Hickey. It is
; distributed under the Eclipse Public License 1.0. See
; THIRD-PARTY-NOTICES.md for the license text.
;
; Sequence functions are eager. They read any seqable value and return a
; list, or the empty list. A lazy sequence (ADR 0025) exists only for an
; infinite source: (range), (repeat x), (repeatedly f), iterate, cycle and
; lazy-seq. A function that gets a lazy sequence gives a lazy sequence, unless
; its result is finite (take, take-while).

(defn inc [x] (+ x 1))
(defn dec [x] (- x 1))
(defn identity [x] x)
(defn nil? [x] (= x nil))

; The value that a map pattern takes apart. A seq is the key-value pairs of a
; rest parameter: a map is made from the pairs, or the one item is the map, as
; in Clojure 1.11. Any other value stays. Macros of this file use map patterns,
; so it comes first.
(defn %destructure-map [x]
  (if (seq? x)
    (if (next x) (apply hash-map x) (if (seq x) (first x) {}))
    x))

; (lazy-seq body...) is a sequence that runs body at the first read. The body
; gives a seq, nil, or another lazy sequence. It runs once.
(defmacro lazy-seq [& body] `(%make-lazy (fn [] ~@body)))

; The types of the lazy sequences (Cell and LazySeq, set below). Macros run
; before these types exist, so a check at that time says no.
(def %lazy-types (atom #{}))
(defn %lazy? [x] (contains? (deref %lazy-types) (type x)))

(defn second [coll] (first (next coll)))

; The seq after the first n elements, or nil. Destructuring uses it for `& rest`.
(defn nthnext [coll n]
  (loop [n n
         xs (seq coll)]
    (if (if xs (< 0 n) false) (recur (- n 1) (next xs)) xs)))

(defn last [coll]
  (loop [s (seq coll)
         result nil]
    (if s (recur (next s) (first s)) result)))

; The seq of a vector, or the empty list when it has no elements.
(defn seq-or-empty [v]
  (if (seq v) (seq v) ()))

(defn reverse [coll]
  (loop [s (seq coll)
         acc ()]
    (if s (recur (next s) (cons (first s) acc)) acc)))

(def %reduced-tag (atom nil))
(defn reduced [x] {%reduced-tag true :val x})
; Only a built-in map can be reduced: a sorted map as accumulator must not be
; asked for a key that it cannot compare.
(defn reduced? [x]
  (if (map? x)
    (if (identical? (type x) (%builtin-type :map)) (contains? x %reduced-tag) false)
    false))
(defn unreduced [x] (if (reduced? x) (get x :val) x))
(defn ensure-reduced [x] (if (reduced? x) x (reduced x)))

; The vector of (f x) for the items x of the vector v, and the vector of the
; items for which pred is true. They read v by index.
(defn %mapv1 [f v]
  (let [n (count v)]
    (loop [i 0
           acc []]
      (if (< i n) (recur (+ i 1) (conj acc (f (nth v i)))) acc))))

(defn %filterv1 [pred v]
  (let [n (count v)]
    (loop [i 0
           acc []]
      (if (< i n)
        (let [x (nth v i)]
          (recur (+ i 1) (if (pred x) (conj acc x) acc)))
        acc))))

(defn reduce-seq [f init coll]
  (loop [acc init
         s (seq coll)]
    (if (reduced? acc)
      (unreduced acc)
      (if s
        (let [acc (f acc (first s))]
          (if (reduced? acc) (unreduced acc) (recur acc (next s))))
        acc))))

; reduce-seq for a vector, from the index start. It reads the vector by index,
; which is faster than a walk with first and next.
(defn reduce-vec [f init v start]
  (let [n (count v)]
    (loop [acc init
           i start]
      (if (reduced? acc)
        (unreduced acc)
        (if (< i n) (recur (f acc (nth v i)) (+ i 1)) acc)))))

; (reduce f coll) or (reduce f init coll).
(defn reduce [f x & more]
  (if (seq more)
    (let [coll (first more)]
      (if (vector? coll) (reduce-vec f x coll 0) (reduce-seq f x coll)))
    (if (vector? x)
      (if (= 0 (count x)) (f) (reduce-vec f (nth x 0) x 1))
      (let [s (seq x)]
        (if s (reduce-seq f (first s) (next s)) (f))))))

; (map f), (map f coll) or (map f coll1 coll2 ...). With several collections it stops at
; the end of the shortest.
(defn map
  ([f]
   (fn [rf]
     (fn
       ([] (rf))
       ([result] (rf result))
       ([result input] (rf result (f input)))
       ([result input & inputs] (rf result (apply f input inputs))))))
  ([f coll]
   (if (vector? coll)
     (seq-or-empty (%mapv1 f coll))
     (if (%lazy? coll)
       (%lazy-sequence (map f) coll)
       (loop [s (seq coll)
              acc []]
         (if s
           (recur (next s) (conj acc (f (first s))))
           (seq-or-empty acc))))))
  ([f c1 c2 & more]
   (if (every? %lazy? (cons c1 (cons c2 more)))
     (%lazy-map-n f (cons c1 (cons c2 more)))
     (loop [ss (cons (seq c1) (cons (seq c2) (map seq more)))
            acc []]
       (if (every? identity ss)
         (recur (map next ss) (conj acc (apply f (map first ss))))
         (seq-or-empty acc))))))

(defn filter
  ([pred]
   (fn [rf]
     (fn
       ([] (rf))
       ([result] (rf result))
       ([result input] (if (pred input) (rf result input) result)))))
  ([pred coll]
   (if (vector? coll)
     (seq-or-empty (%filterv1 pred coll))
     (if (%lazy? coll)
       (%lazy-sequence (filter pred) coll)
       (loop [s (seq coll)
              acc []]
         (if s
           (recur (next s) (if (pred (first s)) (conj acc (first s)) acc))
           (seq-or-empty acc)))))))

(defn take
  ([n]
   (fn [rf]
     (let [nv (atom n)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (let [cur (deref nv)
                nn (swap! nv dec)
                res (if (< 0 cur) (rf result input) result)]
            (if (< 0 nn) res (ensure-reduced res))))))))
  ([n coll]
   (loop [i 0
          s (seq coll)
          acc []]
     (if (if s (< i n) false)
       (let [acc (conj acc (first s))]
         (if (< (+ i 1) n) (recur (+ i 1) (next s) acc) (seq-or-empty acc)))
       (seq-or-empty acc)))))

(defn drop
  ([n]
   (fn [rf]
     (let [nv (atom n)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (let [cur (deref nv)]
            (swap! nv dec)
            (if (< 0 cur) result (rf result input))))))))
  ([n coll]
   (loop [i 0
          s (seq coll)]
     (if (if s (< i n) false)
       (recur (+ i 1) (next s))
       (if s s ())))))

; (range end), (range start end) or (range start end step).
; (range) counts up from 0 with no end, and is lazy.
(defn range
  ([] (%lazy-range 0 1))
  ([a & more]
   (let [start (if (seq more) a 0)
         end (if (seq more) (first more) a)
         step (if (next more) (second more) 1)]
     (if (== step 0)
       (if (== start end) () (throw (ex-info "range needs a step that is not 0" {})))
       (loop [i start
              acc []]
         (if (if (< 0 step) (< i end) (< end i))
           (recur (+ i step) (conj acc i))
           (seq-or-empty acc)))))))

(defn completing
  ([f] (completing f identity))
  ([f cf]
   (fn
     ([] (f))
     ([result] (cf result))
     ([result input] (f result input)))))

(defn transduce
  ([xform f coll] (transduce xform f (f) coll))
  ([xform f init coll]
   (let [xf (xform f)
         ret (reduce xf init coll)]
     (xf ret))))

(defn cat [rf]
  (let [rrf (fn [acc x] (let [r (rf acc x)] (if (reduced? r) (reduced r) r)))]
    (fn
      ([] (rf))
      ([result] (rf result))
      ([result input] (reduce rrf result input)))))

(defn into
  ([] [])
  ([to] to)
  ([to from] (reduce conj to from))
  ([to xform from] (transduce xform conj to from)))

(defn concat [& colls]
  (if (if (%lazy? colls) true (some %lazy? colls))
    (%lazy-concat colls)
    (seq-or-empty (reduce (fn [acc c] (into acc c)) [] colls))))

(defn some [pred coll]
  (if (vector? coll)
    (let [n (count coll)]
      (loop [i 0]
        (if (< i n)
          (let [r (pred (nth coll i))]
            (if r r (recur (+ i 1))))
          nil)))
    (loop [s (seq coll)]
      (if s
        (let [r (pred (first s))]
          (if r r (recur (next s))))
        nil))))

(defn every? [pred coll]
  (if (vector? coll)
    (let [n (count coll)]
      (loop [i 0]
        (if (< i n)
          (if (pred (nth coll i)) (recur (+ i 1)) false)
          true)))
    (loop [s (seq coll)]
      (if s
        (if (pred (first s)) (recur (next s)) false)
        true))))

(defn sequence
  ([] ())
  ([coll] (if (seq coll) (seq coll) ()))
  ([xform coll]
   (if (%lazy? coll) (%lazy-sequence xform coll) (seq-or-empty (into [] xform coll))))
  ([xform c1 c2 & colls]
   (let [xf (xform conj)]
     (seq-or-empty
      (xf (loop [ss (cons (seq c1) (cons (seq c2) (map seq colls)))
                 acc []]
            (if (reduced? acc)
              (unreduced acc)
              (if (every? identity ss)
                (recur (map next ss) (apply xf acc (map first ss)))
                acc))))))))

; Exceptions are any value. ex-info makes the usual one: a map with a
; message and some data. A run-time error is a map with :type, :error and
; :message.
(defn ex-info
  ([message data] {:message message :data (if (nil? data) {} data)})
  ([message data cause] (assoc (ex-info message data) :cause cause)))
(defn ex-cause [e] (get e :cause))
(defn ex-message [e] (get e :message))
(defn ex-data [e] (get e :data))

; Calls a deftype or reify Object/toString override when present.
(defn %str-arg [x]
  (let [f (%tostring-fn x)]
    (if f (let [s (f x)] (if (nil? s) "" s)) x)))

(defn %map-str-args [xs]
  (loop [s (seq xs)
         acc ()]
    (if s (recur (next s) (cons (%str-arg (first s)) acc)) (reverse acc))))

(defn str
  ([] "")
  ([x] (let [r (%str-try x)] (if r r (%str (%str-arg x)))))
  ([x y] (let [r (%str-try x y)] (if r r (%str (%str-arg x) (%str-arg y)))))
  ([x y z] (let [r (%str-try x y z)] (if r r (%str (%str-arg x) (%str-arg y) (%str-arg z)))))
  ([x y z & more]
   (let [r (apply %str-try x y z more)]
     (if r r (apply %str (%str-arg x) (%str-arg y) (%str-arg z) (%map-str-args more))))))

(defn format
  ([fmt] (%format fmt))
  ([fmt a] (let [r (%format-try fmt a)] (if r r (%format fmt (%str-arg a)))))
  ([fmt a b] (let [r (%format-try fmt a b)] (if r r (%format fmt (%str-arg a) (%str-arg b)))))
  ([fmt a b & more]
   (let [r (apply %format-try fmt a b more)]
     (if r r (apply %format fmt (%str-arg a) (%str-arg b) (%map-str-args more))))))

; True when the type of x implements the protocol p, by extend, deftype or
; reify. An extension to Object does not count.
(defn %has-protocol? [p x]
  (let [t (type x)]
    (if (contains? (deref (get p :impls)) t)
      true
      (contains? (%type-inline-impls t) p))))

; The seq of an instance of a type with Seqable. Any other value stays.
(defn %as-seq [x]
  (if (%has-protocol? Seqable x)
    (if (%lazy? x) (seq (%lazy-vec x)) (seq x))
    x))

(defn string/join
  ([coll]
   (let [coll (%as-seq coll)
         r (%join-try coll)]
     (if r r (%string/join (%map-str-args coll)))))
  ([sep coll]
   (let [coll (%as-seq coll)
         r (%join-try sep coll)]
     (if r r (%string/join (%str-arg sep) (%map-str-args coll))))))

; The text with each match of re (or the first, when n is 1) replaced by what f
; gives for the match. f gets what re-find gives.
(defn %replace-fn [s re f n]
  (let [p (%re-parts re s n)
        gaps (nth p 0)
        found (nth p 1)]
    (loop [i 0
           acc []]
      (if (< i (count found))
        (recur (+ i 1) (conj (conj acc (nth gaps i)) (str (f (nth found i)))))
        (string/join "" (conj acc (nth gaps i)))))))

; The replacement is a string, or with a regular expression, a function.
(defn string/replace [s match replacement]
  (if (fn? replacement)
    (%replace-fn (str s) match replacement -1)
    (%string/replace s match replacement)))

(defn string/replace-first [s match replacement]
  (if (fn? replacement)
    (%replace-fn (str s) match replacement 1)
    (%string/replace-first s match replacement)))

; Check the [pattern expr] vector of a single-binding macro and, when given,
; the else forms after it.
(defn %check-binding
  ([binding]
   (if (vector? binding)
     (if (= (count binding) 2)
       nil
       (throw (ex-info "requires exactly 2 forms in binding vector" {})))
     (throw (ex-info "requires a vector for its binding" {}))))
  ([binding else]
   (%check-binding binding)
   (if (next else)
     (throw (ex-info "requires 1 or 2 forms after binding vector" {}))
     nil)))

; (swap! atom f args...) sets the atom to (f old args...) and returns that.
; It tries again when another thread changed the atom in the meantime, which
; can happen when f is slow enough to be preempted.
(defn swap!
  ([a f]
   (loop []
     (let [old (deref a)
           new (f old)]
       (if (compare-and-set! a old new) new (recur)))))
  ([a f & args]
   (loop []
     (let [old (deref a)
           new (apply f old args)]
       (if (compare-and-set! a old new) new (recur))))))

; Macros. They run at compile time. A macro sees the functions that are
; defined before the place where it is used.

(defmacro when [test & body]
  `(if ~test (do ~@body)))

(defmacro when-not [test & body]
  `(if ~test nil (do ~@body)))

; (cond test1 expr1 test2 expr2 ...). Use :else as the last test.
(defmacro cond [& clauses]
  (if (seq clauses)
    `(if ~(first clauses)
       ~(second clauses)
       (cond ~@(next (next clauses))))
    nil))

; and/or give the value that decided the result, and evaluate each form
; at most once.
(defmacro and [& forms]
  (if (seq forms)
    (if (next forms)
      `(let [v# ~(first forms)]
         (if v# (and ~@(next forms)) v#))
      (first forms))
    true))

(defmacro or [& forms]
  (if (seq forms)
    (if (next forms)
      `(let [v# ~(first forms)]
         (if v# v# (or ~@(next forms))))
      (first forms))
    nil))

; (-> x (f a) g) is (g (f x a)).
(defmacro -> [x & forms]
  (reduce (fn [acc f]
            (if (seq? f)
              `(~(first f) ~acc ~@(next f))
              `(~f ~acc)))
          x
          forms))

; (->> x (f a) g) is (g (f a x)).
(defmacro ->> [x & forms]
  (reduce (fn [acc f]
            (if (seq? f)
              `(~@f ~acc)
              `(~f ~acc)))
          x
          forms))

; More macros.

(defmacro if-not [test then & else]
  `(if ~test ~(first else) ~then))

; (when-let [pattern expr] body...): body runs, with the pattern bound, when
; expr is not nil or false.
(defmacro when-let [binding & body]
  (%check-binding binding)
  `(let [temp# ~(second binding)]
     (when temp# (let [~(first binding) temp#] ~@body))))

(defmacro if-let [binding then & else]
  (%check-binding binding else)
  `(let [temp# ~(second binding)]
     (if temp# (let [~(first binding) temp#] ~then) ~(first else))))

; (dotimes [i n] body...) runs body for i from 0 to n - 1, and gives nil.
(defmacro dotimes [binding & body]
  (%check-binding binding)
  `(let [n# ~(second binding)]
     (loop [~(first binding) 0]
       (when (< ~(first binding) n#)
         ~@body
         (recur (+ ~(first binding) 1))))))

; (doseq [pattern coll ...] body...) runs body for each element, and gives
; nil. More bindings are nested loops, and :when test, :while test and
; :let [bindings] can follow a binding.
(defmacro doseq [bindings & body]
  (if (seq bindings)
    (let [b (first bindings)
          expr (second bindings)
          split (loop [rest-bs (nthnext bindings 2)
                       mods []]
                  (if (and rest-bs
                           (or (= (first rest-bs) :when)
                               (= (first rest-bs) :let)
                               (= (first rest-bs) :while)))
                    (recur (nthnext rest-bs 2) (conj mods [(first rest-bs) (second rest-bs)]))
                    [mods (vec rest-bs)]))
          mods (first split)
          more (second split)
          s-sym (gensym "s__")
          inner (if (seq more)
                  `(do (doseq ~more ~@body) (recur (next ~s-sym)))
                  `(do ~@body (recur (next ~s-sym))))
          step (reduce (fn [acc mod]
                         (let [k (first mod)
                               v (second mod)]
                           (cond
                             (= k :let)
                               `(let ~v ~acc)
                             (= k :when)
                               `(if ~v ~acc (recur (next ~s-sym)))
                             (= k :while)
                               `(when ~v ~acc))))
                       inner
                       (reverse mods))]
      `(loop [~s-sym (seq ~expr)]
         (when ~s-sym
           (let [~b (first ~s-sym)] ~step))))
    `(do ~@body nil)))

; (for [pattern coll ...] expr) is the seq of expr for each combination. It
; takes the same bindings as doseq. It is lazy when a coll is lazy (ADR 0025).
; Each element of the first coll gives a vector (or seq) of results, and
; %for-flatten joins them. A failed :while gives %for-stop, which ends the
; walk over the coll.
(def %for-stop (atom nil))

(defn %for-bodies-while [f coll]
  (if (%lazy? coll)
    (lazy-seq
     (let [s (seq coll)]
       (when s
         (let [r (f (first s))]
           (if (identical? r %for-stop) nil (cons r (%for-bodies-while f (rest s))))))))
    (loop [s (seq coll)
           acc []]
      (if s
        (let [r (f (first s))]
          (if (identical? r %for-stop) (seq-or-empty acc) (recur (next s) (conj acc r))))
        (seq-or-empty acc)))))

(defn %for-flatten [bodies]
  (if (or (%lazy? bodies) (some %lazy? bodies))
    (%lazy-concat bodies)
    (seq-or-empty (reduce (fn [acc c] (into acc c)) [] bodies))))

(defmacro for [bindings expr]
  (let [b (first bindings)
        coll (second bindings)
        split (loop [rest-bs (nthnext bindings 2)
                     mods []]
                (if (and rest-bs
                         (or (= (first rest-bs) :when)
                             (= (first rest-bs) :let)
                             (= (first rest-bs) :while)))
                  (recur (nthnext rest-bs 2) (conj mods [(first rest-bs) (second rest-bs)]))
                  [mods (vec rest-bs)]))
        mods (first split)
        more (second split)]
    (if (and (empty? mods) (empty? more))
      `(map (fn [~b] ~expr) ~coll)
      (let [body (if (seq more) `(for ~more ~expr) `[~expr])
            step (reduce (fn [acc mod]
                           (let [k (first mod)
                                 v (second mod)]
                             (cond
                               (= k :let)
                                 `(let ~v ~acc)
                               (= k :when)
                                 `(if ~v ~acc [])
                               (= k :while)
                                 `(if ~v ~acc %for-stop))))
                         body
                         (reverse mods))
            while? (some (fn [m] (= (first m) :while)) mods)]
        `(%for-flatten ~(if while?
                          `(%for-bodies-while (fn [~b] ~step) ~coll)
                          `(map (fn [~b] ~step) ~coll)))))))

(defmacro comment [& body] nil)

(defmacro assert [test & message]
  `(when-not ~test
     (throw (ex-info ~(if (seq message) (first message) "assertion failed") {:test '~test}))))

(defmacro doto [x & forms]
  (let [g (gensym)]
    `(let [~g ~x]
       ~@(map (fn [f] (if (seq? f) `(~(first f) ~g ~@(next f)) `(~f ~g))) forms)
       ~g)))

; (case x value1 result1 (value2 value3) result2 default). The values are
; not evaluated. Without a default, no match is an error.
(defmacro case [expr & clauses]
  (let [g (gensym)
        pairs (partition 2 clauses)
        default (if (odd? (count clauses))
                  (last clauses)
                  `(throw (ex-info "no matching case clause" {:value ~g})))]
    `(let [~g ~expr]
       (cond
         ~@(mapcat (fn [[test result]]
                     [(if (seq? test)
                        `(or ~@(map (fn [t] `(= ~g '~t)) test))
                        `(= ~g '~test))
                      result])
            pairs)
           :else
         ~default))))

; Binding and threading macros

(defmacro declare [& names]
  (if (seq names) `(do ~@(map (fn [n] `(def ~n)) names) nil) nil))

(defmacro defonce [name expr] `(%defonce ~name ~expr))

; (letfn [(f [x] (g x)) (g [y] y)] body...) defines mutually recursive local functions.
(defmacro letfn [fnspecs & body]
  (let [names (map first fnspecs)
        atoms (map (fn [_] (gensym "fn__")) fnspecs)]
    `(let [~@(apply concat (map (fn [a] [a `(atom nil)]) atoms))
           ~@(apply concat
                    (map (fn [n a] [n `(fn [& args#] (apply (deref ~a) args#))]) names atoms))]
       ~@(map (fn [a spec] `(reset! ~a (fn ~@spec))) atoms fnspecs)
       (do ~@body))))

(defmacro as-> [expr name & forms]
  `(let [~name ~expr ~@(mapcat (fn [f] [name f]) forms)] ~name))

; (cond-> x test1 form1 ...) threads x through each form whose test is true.
(defmacro cond-> [expr & clauses]
  (let [g (gensym)]
    `(let [~g ~expr
           ~@(mapcat (fn [[test step]] [g `(if ~test (-> ~g ~step) ~g)]) (partition 2 clauses))]
       ~g)))

(defmacro cond->> [expr & clauses]
  (let [g (gensym)]
    `(let [~g ~expr
           ~@(mapcat (fn [[test step]] [g `(if ~test (->> ~g ~step) ~g)]) (partition 2 clauses))]
       ~g)))

; (some-> x f g) stops with nil as soon as a step gives nil.
(defmacro some-> [expr & forms]
  (let [g (gensym)]
    `(let [~g ~expr
           ~@(mapcat (fn [f] [g `(if (nil? ~g) nil (-> ~g ~f))]) forms)]
       ~g)))

(defmacro some->> [expr & forms]
  (let [g (gensym)]
    `(let [~g ~expr
           ~@(mapcat (fn [f] [g `(if (nil? ~g) nil (->> ~g ~f))]) forms)]
       ~g)))

; (condp pred expr test1 result1 test2 result2 default) tries (pred test expr).
(defmacro condp [pred expr & clauses]
  (let [p (gensym)
        e (gensym)
        default (if (odd? (count clauses))
                  (last clauses)
                  `(throw (ex-info "no matching clause" {:value ~e})))]
    `(let [~p ~pred
           ~e ~expr]
       ~(reduce (fn [else [test result]] `(if (~p ~test ~e) ~result ~else))
                default
                (reverse (partition 2 clauses))))))

(defmacro if-some [binding then & else]
  (%check-binding binding else)
  `(let [temp# ~(second binding)]
     (if (nil? temp#) ~(first else) (let [~(first binding) temp#] ~then))))

(defmacro when-some [binding & body]
  (%check-binding binding)
  `(if-some ~binding (do ~@body)))

(defmacro when-first [binding & body]
  (%check-binding binding)
  `(when-let [s# (seq ~(second binding))]
     (let [~(first binding) (first s#)] ~@body)))

(defmacro while [test & body]
  `(loop [] (when ~test ~@body (recur))))

; The threads of a program share one thread of the system, so there is no
; lock to take. The value is still evaluated.
(defmacro locking [x & body]
  `(do ~x (do ~@body)))

; (time expr) prints how long expr took, in milliseconds, and gives its value.
(defmacro time [expr]
  `(let [start# (os/clock)
         result# ~expr]
     (println (str "\"Elapsed time: " (- (os/clock) start#) " msecs\""))
     result#))

; Numbers and values

; Two tests in line, with no call. 0.0 and -0.0 are zero, NaN is not.
(defn zero? [n] (if (<= 0 n) (<= n 0) false))
(defn pos? [n] (< 0 n))
(defn neg? [n] (< n 0))
(defn even? [n] (= (bit-and n 1) 0))
(defn odd? [n] (= (bit-and n 1) 1))
(defn some? [x] (not (nil? x)))
(defn true? [x] (= x true))
(defn false? [x] (= x false))
(defn not=
  ([x] false)
  ([x y] (not (= x y)))
  ([x y & more] (not (apply = x y more))))
(defn constantly [x] (fn [& _] x))
(defn complement [f] (fn [& args] (not (apply f args))))
(defn partial [f & bound] (fn [& args] (apply f (concat bound args))))

; (comp f g) is the function that applies g, and then f to the result.
(defn comp [& fs]
  (if (seq fs)
    (let [rfs (reverse fs)
          f (first rfs)
          more (rest rfs)]
      (fn [& args] (reduce (fn [acc g] (g acc)) (apply f args) more)))
    identity))

(defn juxt [& fs] (fn [& args] (vec (map (fn [f] (apply f args)) fs))))

(defn prn [& args] (println (apply pr-str args)))

; Collections

(defn mapv
  ([f coll] (if (vector? coll) (%mapv1 f coll) (vec (map f coll))))
  ([f c1 c2 & more] (vec (apply map f c1 c2 more))))
(defn filterv [pred coll] (if (vector? coll) (%filterv1 pred coll) (vec (filter pred coll))))
(defn remove
  ([pred] (filter (complement pred)))
  ([pred coll] (filter (complement pred) coll)))
(defn not-empty [coll] (when (seq coll) coll))
(defn not-any? [pred coll] (not (some pred coll)))
(defn not-every? [pred coll] (not (every? pred coll)))
(defn butlast [coll] (let [v (vec coll)] (not-empty (take (- (count v) 1) v))))
(defn repeat
  ([x] (lazy-seq (cons x (repeat x))))
  ([n x]
   (let [n (int n)]
     (seq-or-empty (loop [i 0 acc []] (if (< i n) (recur (+ i 1) (conj acc x)) acc))))))
(defn interpose
  ([sep]
   (fn [rf]
     (let [started (atom false)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (if (deref started)
            (let [sepr (rf result sep)] (if (reduced? sepr) sepr (rf sepr input)))
            (do (reset! started true) (rf result input))))))))
  ([sep coll] (sequence (interpose sep) coll)))
(defn keep
  ([f]
   (fn [rf]
     (fn
       ([] (rf))
       ([result] (rf result))
       ([result input] (let [v (f input)] (if (nil? v) result (rf result v)))))))
  ([f coll] (sequence (keep f) coll)))
(defn mapcat
  ([f] (comp (map f) cat))
  ([f coll] (sequence (mapcat f) coll))
  ([f c1 c2 & more] (apply sequence (mapcat f) c1 c2 more)))
(defn flatten [coll]
  (seq-or-empty
   (reduce (fn [acc x] (if (or (vector? x) (seq? x)) (into acc (flatten x)) (conj acc x)))
           []
           coll)))
(defn take-while
  ([pred]
   (fn [rf]
     (fn
       ([] (rf))
       ([result] (rf result))
       ([result input] (if (pred input) (rf result input) (reduced result))))))
  ([pred coll] (seq-or-empty (into [] (take-while pred) coll))))
(defn drop-while
  ([pred]
   (fn [rf]
     (let [dv (atom true)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (if (and (deref dv) (pred input))
            result
            (do (reset! dv false) (rf result input))))))))
  ([pred coll] (sequence (drop-while pred) coll)))
(defn partition
  ([n coll] (partition n n coll))
  ([n step coll]
   (if (%lazy? coll)
     (%lazy-partition n step coll)
     (seq-or-empty (loop [s (seq coll)
                          acc []]
                     (if s
                       (let [chunk (vec (take n s))]
                         (if (= (count chunk) n) (recur (nthnext s step) (conj acc chunk)) acc))
                       acc)))))
  ([n step pad coll]
   (if (%lazy? coll)
     (%lazy-partition n step coll)
     (seq-or-empty (loop [s (seq coll)
                          acc []]
                     (if s
                       (let [chunk (vec (take n s))]
                         (if (= (count chunk) n)
                           (recur (nthnext s step) (conj acc chunk))
                           (conj acc (vec (take n (concat chunk pad))))))
                       acc))))))
(defn partition-all
  ([n]
   (fn [rf]
     (let [a (atom [])]
       (fn
         ([] (rf))
         ([result]
          (let [v (deref a)
                _ (reset! a [])
                res (if (seq v) (unreduced (rf result v)) result)]
            (rf res)))
         ([result input]
          (let [v (swap! a conj input)]
            (if (= n (count v)) (do (reset! a []) (rf result v)) result)))))))
  ([n coll] (sequence (partition-all n) coll))
  ([n step coll]
   (seq-or-empty (loop [s (seq coll)
                        acc []]
                   (if s (recur (nthnext s step) (conj acc (vec (take n s)))) acc)))))
(defn zipmap [ks vs]
  (loop [k (seq ks)
         v (seq vs)
         m {}]
    (if (and k v) (recur (next k) (next v) (assoc m (first k) (first v))) m)))
(defn distinct
  ([]
   (fn [rf]
     (let [seen (atom #{})]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (if (contains? (deref seen) input)
            result
            (do (swap! seen conj input) (rf result input))))))))
  ([coll] (sequence (distinct) coll)))
(defn frequencies [coll]
  (reduce (fn [m x] (assoc m x (+ 1 (get m x 0)))) {} coll))
(defn group-by [f coll]
  (reduce (fn [m x] (let [k (f x)] (assoc m k (conj (get m k []) x)))) {} coll))
(defn index-of [coll x]
  (loop [s (seq coll)
         i 0]
    (cond
      (nil? s)
        nil
      (= (first s) x)
        i
      :else
        (recur (next s) (+ i 1)))))

; Maps

; Sentinel value for `get-in` to tell a missing key apart from a nil value.
(def %not-found (atom nil))
(defn get-in
  ([m ks] (get-in m ks nil))
  ([m ks default]
   (loop [m m
          s (seq ks)]
     (if s
       (let [next-m (get m (first s) %not-found)]
         (if (identical? next-m %not-found) default (recur next-m (next s))))
       m))))
(defn assoc-in [m ks v]
  (let [k (first ks)
        more (next ks)]
    (if more (assoc m k (assoc-in (get m k) more v)) (assoc m k v))))
(defn update [m k f & args] (assoc m k (apply f (get m k) args)))
(defn update-in [m ks f & args] (assoc-in m ks (apply f (get-in m ks) args)))
(defn merge [& maps]
  (when (some identity maps)
    (reduce (fn [acc m] (if m (conj (or acc {}) m) acc)) maps)))
(defn merge-with [f & maps]
  (reduce
   (fn [acc m]
     (if m
       (reduce (fn [a [k v]] (assoc a k (if (contains? a k) (f (get a k) v) v))) (or acc {}) m)
       acc))
   nil
   maps))
(defn select-keys [m ks]
  (reduce (fn [acc k] (if (contains? m k) (assoc acc k (get m k)) acc)) {} ks))
(defn reduce-kv [f init coll]
  (cond
    (nil? coll)
      init
    (map? coll)
      (loop [acc init
             s (seq coll)]
        (if s
          (let [e (first s)
                r (f acc (nth e 0) (nth e 1))]
            (if (reduced? r) (unreduced r) (recur r (next s))))
          acc))
    (vector? coll)
      (let [n (count coll)]
        (loop [acc init
               i 0]
          (if (< i n)
            (let [r (f acc i (nth coll i))]
              (if (reduced? r) (unreduced r) (recur r (+ i 1))))
            acc)))
    :else
      (%type-mismatch)))

; Sorting. A comparator returns a number, or a boolean that says whether the
; first value goes before the second.

(defn merge-sorted [before? a b]
  (loop [i 0
         j 0
         out []]
    (cond
      (= i (count a))
        (into out (drop j b))
      (= j (count b))
        (into out (drop i a))
      (before? (nth b j) (nth a i))
        (recur i (+ j 1) (conj out (nth b j)))
      :else
        (recur (+ i 1) j (conj out (nth a i))))))

(defn merge-sort [before? v]
  (let [n (count v)]
    (if (< n 2)
      v
      (let [h (quot n 2)]
        (merge-sorted before?
                      (merge-sort before? (vec (take h v)))
                      (merge-sort before? (vec (drop h v))))))))

(defn sort
  ([coll] (seq-or-empty (%sort-vector (if (vector? coll) coll (vec coll)))))
  ([cmp coll]
   (let [before? (fn [a b] (let [r (cmp a b)] (if (number? r) (< r 0) r)))]
     (seq-or-empty (merge-sort before? (vec coll))))))

(defn sort-by
  ([keyfn coll]
   (let [items (if (vector? coll) coll (vec coll))]
     (seq-or-empty (%sort-vector items (mapv keyfn items)))))
  ([keyfn cmp coll] (sort (fn [a b] (cmp (keyfn a) (keyfn b))) coll)))

; More predicates

(defn any? [x] true)
(defn boolean [x] (if x true false))
(defn boolean? [x] (or (true? x) (false? x)))
(defn integer? [x] (int? x))
(defn double? [x] (float? x))
(defn nat-int? [x] (and (int? x) (>= x 0)))
(defn pos-int? [x] (and (int? x) (> x 0)))
(defn neg-int? [x] (and (int? x) (< x 0)))
(defn NaN? [x] (%math :nan? x))
(defn infinite? [x] (%math :infinite? x))

; The error that a builtin gives for an argument of the wrong type.
(defn %type-mismatch []
  (throw {:type :runtime-error :error :TypeMismatch :message "TypeMismatch"}))

; Numbers. max and min give the argument as it is, so an integer stays one.
; A NaN wins, as it does in Clojure. Both tests are false only when x or y is
; NaN, and then the sum is NaN. The tests are in line, with no call.

(defn max
  ([x] x)
  ([x y] (if (< x y) y (if (>= x y) x (+ x y))))
  ([x y & more] (reduce max (max x y) more)))

(defn min
  ([x] x)
  ([x y] (if (> x y) y (if (<= x y) x (+ x y))))
  ([x y & more] (reduce min (min x y) more)))

; Adding 0.0 makes -0.0 into 0.0.
(defn abs [x] (if (< x 0) (- 0 x) (if (float? x) (+ x 0.0) x)))

; The remainder of the division rounded down. It has the sign of d. This is
; the definition of Clojure, also for floats.
(defn mod [n d]
  (let [r (rem n d)]
    (if (or (zero? r) (= (< 0 n) (< 0 d))) r (+ r d))))

; A list is any seq here: the view of a vector counts as a list.
(defn list? [x] (seq? x))
; A type that implements the protocol is also in these tests. Sequential is a
; marker that a type can declare.
(defn coll? [x]
  (or (seq? x) (vector? x) (map? x) (set? x) (%has-protocol? IPersistentCollection x)))
(defn sequential? [x] (or (seq? x) (vector? x) (%has-protocol? Sequential x)))
(defn associative? [x] (or (map? x) (vector? x) (%has-protocol? Associative x)))
(defn seqable? [x] (or (nil? x) (coll? x) (string? x) (%has-protocol? Seqable x)))
(defn counted? [x] (or (vector? x) (map? x) (set? x) (seq? x) (%has-protocol? Counted x)))
(defn indexed? [x] (or (vector? x) (%has-protocol? Indexed x)))
(defn reversible? [x] (or (vector? x) (%has-protocol? Reversible x)))
(defn map-entry? [x] (and (vector? x) (= (count x) 2)))
; A function or multimethod (not a keyword or collection).
(defn %callable? [x] (or (fn? x) (some? (%multifn-state x))))
(defn ifn? [x]
  (or (%callable? x)
      (keyword? x)
      (symbol? x)
      (map? x)
      (set? x)
      (vector? x)
      (%has-protocol? ILookup x)
      (%has-protocol? IFn x)))

; The text before the first /, as in Clojure. The symbol / has no namespace.
(defn namespace [x]
  (if (or (keyword? x) (symbol? x))
    (let [n (if (keyword? x) (subs (str x) 1) (str x))
          i (string/index-of n "/")]
      (when (and i (not= n "/")) (subs n 0 i)))
    (%type-mismatch)))
(defn ident? [x] (or (keyword? x) (symbol? x)))
(defn simple-ident? [x] (and (ident? x) (nil? (namespace x))))
(defn qualified-ident? [x] (and (ident? x) (some? (namespace x))))
(defn simple-keyword? [x] (and (keyword? x) (nil? (namespace x))))
(defn qualified-keyword? [x] (and (keyword? x) (some? (namespace x))))
(defn simple-symbol? [x] (and (symbol? x) (nil? (namespace x))))
(defn qualified-symbol? [x] (and (symbol? x) (some? (namespace x))))

(defn parse-boolean [s]
  (if (string? s)
    (cond
      (= s "true")
        true
      (= s "false")
        false
      :else
        nil)
    (%type-mismatch)))

; More sequence functions

(defn ffirst [x] (first (first x)))
(defn fnext [x] (first (next x)))
(defn nfirst [x] (next (first x)))
(defn nnext [x] (next (next x)))
(defn nthrest [coll n]
  (loop [n n
         xs coll]
    (if (pos? n)
      (if-let [s (seq xs)]
        (recur (- n 1) (rest s))
        ())
      xs)))

; (list* a b more) is the list of a, b and the elements of more.
(defn list* [& args]
  (let [v (vec args)
        n (count v)]
    (if (= n 0)
      nil
      (reduce (fn [acc x] (cons x acc))
              (seq (nth v (- n 1)))
              (reverse (take (- n 1) v))))))

(defn take-last [n coll]
  (let [v (vec coll)
        r (drop (max 0 (- (count v) n)) v)]
    (if (seq r) r nil)))
(defn drop-last
  ([coll] (drop-last 1 coll))
  ([n coll] (let [v (vec coll)] (take (- (count v) n) v))))
(defn take-nth
  ([n]
   (fn [rf]
     (let [iv (atom -1)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (let [i (swap! iv inc)] (if (zero? (rem i n)) (rf result input) result)))))))
  ([n coll]
   (if (%lazy? coll)
     (sequence (take-nth n) coll)
     (seq-or-empty (loop [s (seq coll)
                          acc []]
                     (if s (recur (nthnext s n) (conj acc (first s))) acc))))))
(defn split-at [n coll] [(take n coll) (drop n coll)])
(defn split-with [pred coll] [(take-while pred coll) (drop-while pred coll)])

; (partition-by f coll) cuts coll where the value of f changes.
(defn partition-by
  ([f]
   (fn [rf]
     (let [a (atom [])
           pv (atom %reduced-tag)]
       (fn
         ([] (rf))
         ([result]
          (let [v (deref a)
                _ (reset! a [])
                res (if (seq v) (unreduced (rf result v)) result)]
            (rf res)))
         ([result input]
          (let [pval (deref pv)
                val (f input)]
            (reset! pv val)
            (if (or (identical? pval %reduced-tag) (= val pval))
              (do (swap! a conj input) result)
              (let [v (deref a)]
                (reset! a [input])
                (let [ret (rf result v)] (if (reduced? ret) (do (reset! a []) ret) ret))))))))))
  ([f coll] (sequence (partition-by f) coll)))

(defn dedupe
  ([]
   (fn [rf]
     (let [pv (atom %reduced-tag)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (let [prior (deref pv)]
            (reset! pv input)
            (if (= prior input) result (rf result input))))))))
  ([coll] (sequence (dedupe) coll)))

(defn distinct?
  ([x] true)
  ([x y] (not= x y))
  ([x y & more] (let [all (cons x (cons y more))] (= (count all) (count (set all))))))

(defn keep-indexed
  ([f]
   (fn [rf]
     (let [iv (atom -1)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input]
          (let [i (swap! iv inc) v (f i input)] (if (nil? v) result (rf result v))))))))
  ([f coll] (sequence (keep-indexed f) coll)))
(defn map-indexed
  ([f]
   (fn [rf]
     (let [iv (atom -1)]
       (fn
         ([] (rf))
         ([result] (rf result))
         ([result input] (rf result (f (swap! iv inc) input)))))))
  ([f coll] (sequence (map-indexed f) coll)))

(defn interleave
  ([] ())
  ([c1] (seq-or-empty (vec c1)))
  ([c1 c2 & more]
   (if (every? %lazy? (cons c1 (cons c2 more)))
     (%lazy-interleave (cons c1 (cons c2 more)))
     (loop [ss (cons (seq c1) (cons (seq c2) (map seq more)))
            acc []]
       (if (every? identity ss)
         (recur (map next ss) (into acc (map first ss)))
         (seq-or-empty acc))))))

(defn replace
  ([smap] (map (fn [x] (if (contains? smap x) (get smap x) x))))
  ([smap coll] (map (fn [x] (if (contains? smap x) (get smap x) x)) coll)))
(defn replicate [n x] (repeat n x))
(defn repeatedly
  ([f] (lazy-seq (cons (f) (repeatedly f))))
  ([n f]
   (seq-or-empty (loop [i 0 acc []] (if (< i n) (recur (+ i 1) (conj acc (f))) acc)))))

; (iterate f x) is x, (f x), (f (f x)), ... with no end.
(defn iterate [f x] (lazy-seq (cons x (iterate f (f x)))))

; (cycle coll) repeats the items of coll with no end.
(defn cycle [coll]
  (lazy-seq (let [s (seq coll)] (when s (%lazy-cycle s s)))))
; orig is the seq of the whole collection, and s the part that is left. At the
; end it starts again from orig.
(defn %lazy-cycle [orig s]
  (lazy-seq
   (let [s (if s s orig)]
     (cons (first s) (%lazy-cycle orig (next s))))))
(defn %best-key [strict? better? k x y more]
  (let [kx (k x)
        ky (k y)
        keep-x (strict? kx ky)]
    (loop [v (if keep-x x y)
           kv (if keep-x kx ky)
           s more]
      (if s
        (let [w (first s)
              kw (k w)]
          (if (better? kw kv) (recur w kw (next s)) (recur v kv (next s))))
        v))))
(defn max-key
  ([k x] x)
  ([k x y] (if (> (k x) (k y)) x y))
  ([k x y & more] (%best-key > >= k x y more)))
(defn min-key
  ([k x] x)
  ([k x y] (if (< (k x) (k y)) x y))
  ([k x y & more] (%best-key < <= k x y more)))

; (reductions f coll) or (reductions f init coll): the values of reduce along the way.
(defn reductions
  ([f coll]
   (let [s (seq coll)]
     (if s (reductions f (first s) (next s)) (list (f)))))
  ([f init coll]
   (if (%lazy? coll)
     (%lazy-reductions f init coll)
     (seq-or-empty
      (loop [s (seq coll)
             acc init
             out [init]]
        (if s
          (let [r (f acc (first s))] (recur (next s) r (conj out r)))
          out))))))

(defn tree-seq [branch? children root]
  (loop [stack [root]
         acc []]
    (if (seq stack)
      (let [node (nth stack (- (count stack) 1))
            below (subvec stack 0 (- (count stack) 1))]
        (recur (if (branch? node) (into below (reverse (children node))) below)
               (conj acc node)))
      (seq-or-empty acc))))

(defn subvec
  ([v start] (if (vector? v) (subvec v start (count v)) (%type-mismatch)))
  ([v start end]
   (when-not (vector? v) (%type-mismatch))
   (let [s (if (and (float? start) (NaN? start)) 0 (int start))
         e (if (and (float? end) (NaN? end)) 0 (int end))
         n (count v)]
     (when (or (< s 0) (< e s) (> e n))
       (throw {:type :runtime-error :error :IndexOutOfBounds :message "IndexOutOfBounds"}))
     (loop [i s
            acc []]
       (if (< i e) (recur (+ i 1) (conj acc (nth v i))) acc)))))
(defn peek [coll]
  (cond
    (nil? coll)
      nil
    (vector? coll)
      (if (seq coll) (nth coll (- (count coll) 1)) nil)
    (seq? coll)
      (first coll)
    :else
      (%type-mismatch)))
(defn pop [coll]
  (cond
    (nil? coll)
      nil
    (vector? coll)
      (if (seq coll)
        (subvec coll 0 (- (count coll) 1))
        (throw (ex-info "can't pop an empty vector" {})))
    (seq? coll)
      (if (seq coll) (rest coll) (throw (ex-info "can't pop an empty list" {})))
    :else
      (%type-mismatch)))
(defn rseq [v]
  (cond
    (vector? v)
      (if (seq v) (reverse v) nil)
    (%has-protocol? Reversible v)
      (-rseq v)
    :else
      (%type-mismatch)))

; Everything is eager, so these only give the collection.
(defn doall ([coll] coll) ([n coll] coll))
(defn dorun ([coll] nil) ([n coll] nil))
(defn run! [f coll] (reduce (fn [_ x] (f x)) nil coll) nil)

; More functions on maps

(defn find [m k] (if (contains? m k) [k (get m k)] nil))
(defn key [entry] (if (map-entry? entry) (nth entry 0) (%type-mismatch)))
(defn val [entry] (if (map-entry? entry) (nth entry 1) (%type-mismatch)))
(defn array-map [& kvs] (apply hash-map kvs))
(defn update-keys [m f] (reduce-kv (fn [acc k v] (assoc acc (f k) v)) {} m))
(defn update-vals [m f] (reduce-kv (fn [acc k v] (assoc acc k (f v))) m m))

; Collections are not changed in place, so a transient is the collection.
(defn transient [coll] (if (sorted? coll) (%type-mismatch) coll))
(defn persistent! [coll] coll)
(defn conj!
  ([] (transient []))
  ([coll] coll)
  ([coll & xs] (apply conj coll xs)))
(defn assoc! [m & kvs] (apply assoc m kvs))
(defn dissoc! [m & ks] (apply dissoc m ks))
(defn disj! [s & xs] (apply disj s xs))
(defn pop! [coll] (pop coll))

; Functions that make functions

(defn comparator [pred]
  (fn [a b]
    (cond
      (pred a b)
        -1
      (pred b a)
        1
      :else
        0)))

(defn fnil
  ([f x] (fn [a & more] (apply f (if (nil? a) x a) more)))
  ([f x y] (fn [a b & more] (apply f (if (nil? a) x a) (if (nil? b) y b) more)))
  ([f x y z]
   (fn [a b c & more] (apply f (if (nil? a) x a) (if (nil? b) y b) (if (nil? c) z c) more))))

(defn every-pred [p & ps]
  (let [preds (cons p ps)]
    (fn [& args] (every? (fn [x] (every? (fn [pr] (pr x)) preds)) args))))

(defn some-fn [p & ps]
  (let [preds (cons p ps)]
    (fn [& args]
      (if (seq args)
        (loop [ps preds
               last nil]
          (if ps
            (let [pr (first ps)
                  r (loop [as args
                           l last]
                      (if as (let [v (pr (first as))] (if v v (recur (next as) v))) l))]
              (if r r (recur (next ps) r)))
            last))
        nil))))

(defn memoize [f]
  (let [cache (atom {})]
    (fn [& args]
      (let [m (deref cache)]
        (if (contains? m args)
          (get m args)
          (let [r (apply f args)]
            (swap! cache assoc args r)
            r))))))

; (trampoline f args...) calls f, and calls what it gives while that is a function.
(defn trampoline
  ([f] (loop [r (f)] (if (fn? r) (recur (r)) r)))
  ([f & args] (trampoline (fn [] (apply f args)))))

; Atoms and volatiles. A volatile is an atom, so volatile? is true for an
; atom too.

(defn swap-vals! [a f & args]
  (loop []
    (let [old (deref a)
          new (apply f old args)]
      (if (compare-and-set! a old new) [old new] (recur)))))
(defn reset-vals! [a v]
  (loop []
    (let [old (deref a)]
      (if (compare-and-set! a old v) [old v] (recur)))))
(defn volatile! [x] (atom x))
(defn vreset! [v x] (reset! v x))
(defn vswap! [v f & args] (apply swap! v f args))

; Random numbers. Seeded once from the OS (64 bits), then stepped with xorshift64
; over two 32-bit halves [hi lo] so shifts stay within 63-bit signed integers.
; Updated with swap! so concurrent threads do not get the same value.

(def %rand-state (atom nil))

(defn %rand-seed []
  (let [hex (os/random-hex 16)
        hex-n (fn [s] (reduce (fn [acc c] (+ (* acc 16) (index-of "0123456789abcdef" c))) 0 s))
        hi (hex-n (subs hex 0 8))
        lo (hex-n (subs hex 8 16))]
    (if (and (= hi 0) (= lo 0)) [2463534242 362436069] [hi lo])))

(defn %rand-step [state]
  (let [s (if state state (%rand-seed))
        hi (nth s 0)
        lo (nth s 1)
        ; x ^= x << 13
        hi (bit-xor hi
                    (bit-and (bit-or (bit-shift-left hi 13) (bit-shift-right lo 19)) 4294967295))
        lo (bit-xor lo (bit-and (bit-shift-left lo 13) 4294967295))
        ; x ^= x >> 7
        lo (bit-xor lo (bit-or (bit-shift-right lo 7) (bit-shift-left (bit-and hi 127) 25)))
        hi (bit-xor hi (bit-shift-right hi 7))
        ; x ^= x << 17
        hi (bit-xor hi
                    (bit-and (bit-or (bit-shift-left hi 17) (bit-shift-right lo 15)) 4294967295))
        lo (bit-xor lo (bit-and (bit-shift-left lo 17) 4294967295))]
    [hi lo]))

; A random non-negative integer of 62 bits.
(defn random-bits []
  (let [s (swap! %rand-state %rand-step)]
    (+ (bit-shift-left (bit-and (nth s 0) 1073741823) 32) (nth s 1))))

(defn rand-int [n] (mod (random-bits) n))

; 53 random bits for full IEEE 754 double precision in [0.0, 1.0).
(defn rand
  ([] (/ (double (bit-shift-right (random-bits) 9)) 9007199254740992.0))
  ([n] (* n (rand))))
(defn rand-nth [coll] (if (nil? coll) nil (nth coll (rand-int (count coll)))))
(defn random-sample
  ([prob] (filter (fn [_] (< (rand) prob))))
  ([prob coll] (filter (fn [_] (< (rand) prob)) coll)))
(defn shuffle [coll]
  (when-not (or (vector? coll)
                (set? coll)
                (seq? coll)
                (contains? (deref (get Seqable :impls)) (type coll)))
    (%type-mismatch))
  (loop [v (vec coll)
         i (- (count v) 1)]
    (if (< 0 i)
      (let [j (rand-int (+ i 1))
            a (nth v i)
            b (nth v j)]
        (recur (assoc (assoc v i b) j a) (- i 1)))
      v)))

; Bits. The numbers have 63 bits.

(defn bit-and-not [x y] (bit-and x (bit-not y)))
(defn bit-set [x n] (bit-or x (bit-shift-left 1 n)))
(defn bit-clear [x n] (bit-and x (bit-not (bit-shift-left 1 n))))
(defn bit-flip [x n] (bit-xor x (bit-shift-left 1 n)))
(defn bit-test [x n] (not= 0 (bit-and (bit-shift-right x n) 1)))

; Strings. They are in the namespace string, which clojure.string names.

; The lines of s. A line ends with "\n" or "\r\n". Empty lines at the end are
; not in the result. The search for one character is fast, the search for
; "\r\n" is slow, so the replace is done only when it can change s.
(defn string/split-lines [s]
  (string/split (if (string/includes? s "\r") (string/replace s "\r\n" "\n") s) "\n"))

; s with a backslash before each backslash and each dollar sign.
(defn string/re-quote-replacement [s]
  (string/replace (string/replace s "\\" "\\\\") "$" "\\$"))

; cmap is a map or a function. It gets each character as a string of one
; character, and gives its replacement, or nil to keep the character.
(defn string/escape [s cmap]
  (if (and (string? s) (or (map? cmap) (%callable? cmap)))
    (string/join (map (fn [c] (let [r (cmap c)] (if (nil? r) c r))) s))
    (%type-mismatch)))

; Printing

(defn print
  ([] (%print))
  ([x] (if (%print-try x) nil (%print (%str-arg x))))
  ([x y] (if (%print-try x y) nil (%print (%str-arg x) (%str-arg y))))
  ([x y z] (if (%print-try x y z) nil (%print (%str-arg x) (%str-arg y) (%str-arg z))))
  ([x y z & more]
   (if (apply %print-try x y z more)
     nil
     (apply %print (%str-arg x) (%str-arg y) (%str-arg z) (%map-str-args more)))))

(defn println
  ([] (%println))
  ([x] (if (%println-try x) nil (%println (%str-arg x))))
  ([x y] (if (%println-try x y) nil (%println (%str-arg x) (%str-arg y))))
  ([x y z] (if (%println-try x y z) nil (%println (%str-arg x) (%str-arg y) (%str-arg z))))
  ([x y z & more]
   (if (apply %println-try x y z more)
     nil
     (apply %println (%str-arg x) (%str-arg y) (%str-arg z) (%map-str-args more)))))

(defn eprint
  ([] (%eprint))
  ([x] (if (%eprint-try x) nil (%eprint (%str-arg x))))
  ([x y] (if (%eprint-try x y) nil (%eprint (%str-arg x) (%str-arg y))))
  ([x y z] (if (%eprint-try x y z) nil (%eprint (%str-arg x) (%str-arg y) (%str-arg z))))
  ([x y z & more]
   (if (apply %eprint-try x y z more)
     nil
     (apply %eprint (%str-arg x) (%str-arg y) (%str-arg z) (%map-str-args more)))))

(defn eprintln
  ([] (%eprintln))
  ([x] (if (%eprintln-try x) nil (%eprintln (%str-arg x))))
  ([x y] (if (%eprintln-try x y) nil (%eprintln (%str-arg x) (%str-arg y))))
  ([x y z] (if (%eprintln-try x y z) nil (%eprintln (%str-arg x) (%str-arg y) (%str-arg z))))
  ([x y z & more]
   (if (apply %eprintln-try x y z more)
     nil
     (apply %eprintln (%str-arg x) (%str-arg y) (%str-arg z) (%map-str-args more)))))

(defn pr [& args] (print (apply pr-str args)))
(defn newline [] (println))
(defn flush [] nil)
(defn printf [fmt & args] (print (apply format fmt args)))
(defn print-str [& args] (string/join " " (map (fn [x] (if (nil? x) "nil" (str x))) args)))
(defn prn-str [& args] (str (apply pr-str args) "\n"))
(defn println-str [& args] (str (apply print-str args) "\n"))

; One slot each, which clozy.io sets so slurp reads a Reader and spit writes
; to a Writer.
(def %slurp-reader (atom nil))
(def %spit-writer (atom nil))

(defn slurp [f & opts]
  (apply (if (string? f) os/slurp (or (deref %slurp-reader) os/slurp)) f opts))

; The text that spit writes, as Clojure str gives it. str here does not quote
; the strings in a collection, so a collection goes through pr-str.
(defn %spit-str [x]
  (cond
    (string? x)
      x
    (nil? x)
      ""
    (%tostring-fn x)
      (%str-arg x)
    :else
      (pr-str x)))

; The hook gets content as it is: it converts it after it takes the Writer, so
; it closes the Writer when the conversion fails.
(defn spit [f content & opts]
  (if-let [w (and (not (string? f)) (deref %spit-writer))]
    (apply w f content opts)
    (apply os/spit f (%spit-str content) opts)))

; Loading code at run time. Only `clozy run` can do it: the program needs the
; compiler.

; Compile the file and add it to the program. The file has its own copy of the
; library. Give a map from the symbol of each public definition of the file to its
; value, so the program can call the functions of the file.
;
; `env` is a map that says what else the file sees. `:forms` is a vector of quoted
; forms, such as a `defmacro`, that are compiled in front of the file. They are in
; the module of the file, and their definitions are not in the result. `:forms` may
; start with an `ns` form to set the namespace and require libraries for `:forms`
; and the file.
(defn load-file
  ([path] (load-file path nil))
  ([path env]
   ((%closure-at (%load-module path (get env :forms [])) 0))))

; The full symbol of the definition that `sym` means, or nil. Only the compiler
; knows, so only a macro can call it. It looks in the namespace where the macro
; is used, and finds the definitions before that use.
(defn resolve [sym]
  (when-let [full (%compiler "resolve" (str sym))]
    (symbol full)))

; Hierarchies

(def %global-hierarchy (atom nil))

(defn make-hierarchy []
  {:parents {} :descendants {} :ancestors {}})

(defn %global-h []
  (or (deref %global-hierarchy) (make-hierarchy)))

(defn %check-hierarchy [h]
  (when-not (and (map? h)
                 (map? (get h :parents))
                 (map? (get h :descendants))
                 (map? (get h :ancestors)))
    (throw (ex-info "Not a hierarchy" {:hierarchy h}))))

(defn parents
  ([tag] (parents (%global-h) tag))
  ([h tag]
   (let [ps (get (get h :parents) tag)
         ps (if (and (instance? Type tag) (not (identical? tag Object)))
              (conj (or ps #{}) Object)
              ps)]
     (not-empty ps))))

(defn ancestors
  ([tag] (ancestors (%global-h) tag))
  ([h tag]
   (let [as (get (get h :ancestors) tag)
         as (if (and (instance? Type tag) (not (identical? tag Object)))
              (into (conj (or as #{}) Object) (get (get h :ancestors) Object))
              as)]
     (not-empty as))))

(defn descendants
  ([tag] (descendants (%global-h) tag))
  ([h tag] (not-empty (get (get h :descendants) tag))))

(defn isa?
  ([child parent] (isa? (%global-h) child parent))
  ([h child parent]
   (or (= child parent)
       (and (identical? parent Object) (instance? Type child))
       (contains? (get (get h :ancestors) child) parent)
       (and (instance? Type child)
            (not (identical? child Object))
            (contains? (get (get h :ancestors) Object) parent))
       (and (vector? parent)
            (vector? child)
            (= (count parent) (count child))
            (loop [i 0
                   n (count parent)]
              (if (< i n)
                (if (isa? h (nth child i) (nth parent i))
                  (recur (+ i 1) n)
                  false)
                true))))))

(defn derive
  ([tag parent]
   (when-not (or (qualified-ident? tag) (instance? Type tag))
     (throw (ex-info "derive requires a namespace-qualified keyword or symbol" {:tag tag})))
   (when-not (qualified-ident? parent)
     (throw (ex-info "derive requires a namespace-qualified keyword or symbol" {:parent parent})))
   (swap! %global-hierarchy (fn [h] (derive (or h (make-hierarchy)) tag parent)))
   nil)
  ([h tag parent]
   (%check-hierarchy h)
   (when-not (or (ident? tag) (instance? Type tag))
     (throw (ex-info "derive requires a keyword or symbol" {:tag tag})))
   (when-not (ident? parent)
     (throw (ex-info "derive requires a keyword or symbol" {:parent parent})))
   (when (= tag parent)
     (throw (ex-info (str "Cannot derive " (pr-str tag) " from itself") {:tag tag})))
   (let [tp (get h :parents)
         td (get h :descendants)
         ta (get h :ancestors)
         tf (fn [m source sources target targets]
              (reduce (fn [ret k]
                        (assoc
                         ret
                         k
                         (reduce conj (get targets k #{}) (cons target (get targets target)))))
                      m
                      (cons source (get sources source))))]
     (if (contains? (get tp tag) parent)
       h
       (do
         (when (contains? (get ta tag) parent)
           (throw (ex-info (str (pr-str tag) " already has " (pr-str parent) " as ancestor")
                           {:tag tag :parent parent})))
         (when (contains? (get ta parent) tag)
           (throw (ex-info
                   (str "Cyclic derivation: " (pr-str parent) " has " (pr-str tag) " as ancestor")
                   {:tag tag :parent parent})))
         {:parents (assoc tp tag (conj (get tp tag #{}) parent))
          :ancestors (tf ta tag td parent ta)
          :descendants (tf td parent ta tag td)})))))

(defn underive
  ([tag parent]
   (swap! %global-hierarchy (fn [h] (if h (underive h tag parent) h)))
   nil)
  ([h tag parent]
   (%check-hierarchy h)
   (let [parent-map (get h :parents)
         child-parents (get parent-map tag)]
     (if (contains? child-parents parent)
       (let [new-parents (disj child-parents parent)
             new-parent-map (if (seq new-parents)
                              (assoc parent-map tag new-parents)
                              (dissoc parent-map tag))]
         (reduce-kv (fn [acc c ps] (reduce (fn [h2 p] (derive h2 c p)) acc ps))
                    (make-hierarchy)
                    new-parent-map))
       h))))

; Multimethods

; Atoms and volatiles share the same runtime representation.
(defn %atom? [x] (volatile? x))

(defn %require-multifn [x]
  (or (%multifn-state x) (%type-mismatch)))

; Gives nil when the atom holds nil (the global hierarchy before the first
; derive). Then the cache check does not make a new map on each call.
(defn %deref-hierarchy [h]
  (if (%atom? h) (deref h) h))

(defn %prefers? [h prefer x y]
  (if (seq prefer)
    (let [xs (cons x (ancestors h x))
          ys (cons y (ancestors h y))]
      (boolean
       (some (fn [x']
               (when-let [xp (get prefer x')]
                 (some (fn [y'] (contains? xp y')) ys)))
             xs)))
    false))

(defn %dominates? [h prefer x y]
  (or (%prefers? h prefer x y) (isa? h x y)))

(defn %find-method [s h dval]
  (let [ms (get s :methods)
        matches (filter (fn [e] (isa? h dval (nth e 0))) ms)]
    (if (seq matches)
      (let [prefer (get s :prefer)
            best (reduce (fn [b e] (if (%dominates? h prefer (nth e 0) (nth b 0)) e b))
                         (first matches)
                         (next matches))
            bk (nth best 0)]
        (doseq [e matches]
          (let [k (nth e 0)]
            (when-not (%dominates? h prefer bk k)
              (throw (ex-info (str "Multiple methods in multimethod '"
                                   (get s :name)
                                   "' match dispatch value: "
                                   (pr-str dval)
                                   " -> "
                                   (pr-str k)
                                   " and "
                                   (pr-str bk)
                                   ", and neither is preferred")
                              {:multimethod (get s :name)
                               :dispatch-val dval
                               :candidates [k bk]})))))
        (nth best 1))
      (get ms (get s :default-val)))))

(defn %resolve-method [state dval]
  (let [s (deref state)
        h (%deref-hierarchy (get s :hierarchy))]
    (if (and (identical? h (get s :cached-h)) (contains? (get s :cache) dval))
      (get (get s :cache) dval)
      (let [f (%find-method s h dval)]
        (when f
          (swap! state
            (fn [cur]
              (if (and (identical? (get cur :methods) (get s :methods))
                       (identical? (get cur :prefer) (get s :prefer)))
                (if (identical? h (get cur :cached-h))
                  (assoc cur :cache (assoc (get cur :cache) dval f))
                  (assoc cur :cache {dval f} :cached-h h))
                cur))))
        f))))

(defn %dispatch-method [state dval]
  (or (%resolve-method state dval)
      (throw (ex-info (str "No method in multimethod '"
                           (get (deref state) :name)
                           "' for dispatch value: "
                           (pr-str dval))
                      {:multimethod (get (deref state) :name)
                       :dispatch-val dval}))))

(defn %new-multifn
  ([name dispatch-fn default-val]
   (%new-multifn name dispatch-fn default-val %global-hierarchy))
  ([name dispatch-fn default-val hierarchy]
   (when-not (ifn? dispatch-fn) (%type-mismatch))
   (if (%atom? hierarchy)
     (when-let [h (deref hierarchy)] (%check-hierarchy h))
     (%check-hierarchy hierarchy))
   (let [state (atom {:name name
                      :dispatch-fn dispatch-fn
                      :default-val default-val
                      :hierarchy hierarchy
                      :methods {}
                      :prefer {}
                      :cache {}
                      :cached-h false})
         invoke (fn
                  ([] (let [dval (dispatch-fn)] ((%dispatch-method state dval))))
                  ([a] (let [dval (dispatch-fn a)] ((%dispatch-method state dval) a)))
                  ([a b] (let [dval (dispatch-fn a b)] ((%dispatch-method state dval) a b)))
                  ([a b c] (let [dval (dispatch-fn a b c)] ((%dispatch-method state dval) a b c)))
                  ([a b c d]
                   (let [dval (dispatch-fn a b c d)] ((%dispatch-method state dval) a b c d)))
                  ([a b c d & more]
                   (let [dval (apply dispatch-fn a b c d more)]
                     (apply (%dispatch-method state dval) a b c d more))))]
     (%make-multifn invoke state))))

(defn %add-method [multifn dispatch-val f]
  (let [st (%require-multifn multifn)]
    (swap! st
      (fn [s]
        (assoc s
               :methods (assoc (get s :methods) dispatch-val f)
               :cache {}
               :cached-h false)))
    multifn))

(defn methods [multifn]
  (get (deref (%require-multifn multifn)) :methods))

(defn get-method [multifn dispatch-val]
  (%resolve-method (%require-multifn multifn) dispatch-val))

(defn remove-method [multifn dispatch-val]
  (let [st (%require-multifn multifn)]
    (swap! st
      (fn [s]
        (assoc s
               :methods (dissoc (get s :methods) dispatch-val)
               :cache {}
               :cached-h false)))
    multifn))

(defn remove-all-methods [multifn]
  (let [st (%require-multifn multifn)]
    (swap! st (fn [s] (assoc s :methods {} :cache {} :cached-h false)))
    multifn))

(defn prefer-method [multifn dispatch-val-x dispatch-val-y]
  (let [st (%require-multifn multifn)]
    (swap! st
      (fn [s]
        (let [h (%deref-hierarchy (get s :hierarchy))
              p (get s :prefer)]
          (when (%prefers? h p dispatch-val-y dispatch-val-x)
            (throw (ex-info (str "Preference conflict in multimethod '"
                                 (get s :name)
                                 "': "
                                 (pr-str dispatch-val-y)
                                 " is already preferred to "
                                 (pr-str dispatch-val-x))
                            {:multimethod (get s :name)
                             :x dispatch-val-x
                             :y dispatch-val-y})))
          (assoc s
                 :prefer (assoc p dispatch-val-x (conj (get p dispatch-val-x #{}) dispatch-val-y))
                 :cache {}
                 :cached-h false))))
    multifn))

(defn prefers [multifn]
  (get (deref (%require-multifn multifn)) :prefer))

(defmacro defmulti [name & options]
  (when-not (symbol? name)
    (throw (ex-info "defmulti name must be a symbol" {:name name})))
  (let [opts (if (string? (first options)) (next options) options)
        opts (if (map? (first opts)) (next opts) opts)]
    (when-not (seq opts)
      (throw (ex-info "defmulti requires a dispatch function" {:name name})))
    (let [dispatch-fn (first opts)
          kv-list (next opts)]
      (when (odd? (count kv-list))
        (throw (ex-info "defmulti options must be key-value pairs" {:name name})))
      (let [opt-map (if kv-list (apply hash-map kv-list) {})
            default-val (get opt-map :default :default)
            create
            (if (contains? opt-map :hierarchy)
              `(%new-multifn ~(str name) ~dispatch-fn ~default-val ~(get opt-map :hierarchy))
              `(%new-multifn ~(str name) ~dispatch-fn ~default-val))]
        `(def ~name
           (let [cur# (%maybe-global ~name)]
             (if (%multifn-state cur#) cur# ~create)))))))

(defmacro defmethod [multifn dispatch-val & fn-tail]
  (when-not (seq fn-tail)
    (throw (ex-info "defmethod requires a method function" {:multifn multifn})))
  `(%add-method ~multifn ~dispatch-val (fn ~@fn-tail)))

; Built-in types

(def Object (%builtin-type :object))
(def String (%builtin-type :string))
(def Long (%builtin-type :long))
(def Double (%builtin-type :double))
(def Boolean (%builtin-type :boolean))
(def Keyword (%builtin-type :keyword))
(def Symbol (%builtin-type :symbol))
(def Vector (%builtin-type :vector))
(def Map (%builtin-type :map))
(def Set (%builtin-type :set))
(def List (%builtin-type :list))
(def Fn (%builtin-type :fn))
(def Atom (%builtin-type :atom))
(def Chan (%builtin-type :chan))
(def MultiFn (%builtin-type :multifn))
(def Type (%builtin-type :type))

; Protocols

(def %protocol-tag (atom nil))

(defn %new-protocol [name sigs]
  {%protocol-tag true
   :name name
   :sigs sigs
   :impls (atom {})})

(defn %require-protocol [p]
  (if (and (map? p) (contains? p %protocol-tag))
    p
    (throw (ex-info (str (pr-str p) " is not a protocol") {:value p}))))

(defn %check-type-or-nil [t]
  (when-not (or (nil? t) (instance? Type t))
    (%type-mismatch)))

(defn %check-proto-impl [p mmap]
  (when-not (map? mmap) (%type-mismatch))
  (let [sigs (get p :sigs)]
    (doseq [entry mmap]
      (let [k (nth entry 0)
            f (nth entry 1)]
        (when-not (contains? sigs k)
          (throw (ex-info (str "Method " (pr-str k) " is not part of protocol " (get p :name))
                          {:protocol (get p :name) :method k})))
        (when-not (%callable? f) (%type-mismatch))))))

(defn %proto-lookup [tbl target proto method-kw]
  (let [m (deref tbl)
        t (type target)
        f (or (get m t)
              (let [inline (%type-inline-impls t)]
                (if (contains? inline proto)
                  (get (get inline proto) method-kw)
                  (when (and (some? t) (not (contains? (deref (get proto :impls)) t)))
                    (get m Object)))))]
    (if f
      f
      (throw (ex-info (str "No implementation of method: "
                           method-kw
                           " of protocol: "
                           (get proto :name)
                           " found for type: "
                           (if (nil? t) "nil" t))
                      {:protocol (get proto :name) :method method-kw :type t})))))

(defn %check-object-impl [mmap]
  (when-not (map? mmap) (%type-mismatch))
  (doseq [entry mmap]
    (let [k (nth entry 0)
          f (nth entry 1)]
      (when-not (= k :toString)
        (throw (ex-info (str "Method " (pr-str k) " is not supported on Object") {:method k})))
      (when-not (%callable? f) (%type-mismatch))))
  (get mmap :toString))

(defn %make-reify-type [fields proto-map]
  (let [to-string (when (contains? proto-map Object)
                    (%check-object-impl (get proto-map Object)))
        protos (dissoc proto-map Object)]
    (doseq [entry protos]
      (let [p (%require-protocol (nth entry 0))
            mmap (nth entry 1)]
        (%check-proto-impl p mmap)))
    (let [t (%make-type "reify" fields 0 protos to-string)]
      (doseq [entry protos] (%flag-protocol! t (nth entry 0)))
      t)))

(defn %init-reify-type [cache fields proto-map]
  (let [t (%make-reify-type fields proto-map)]
    (reset! cache t)
    t))

(defn %new-reify [proto-map]
  (%new-instance (%make-reify-type [] proto-map)))

; A type that implements Seqable can be read as a sequence. seq, first, rest,
; next, empty?, vec, set, cons and apply call its -seq method (ADR 0023). The
; method gives a seq, or nil when there is no item. A collection can give any
; value that seq takes.
(defprotocol Seqable
  (-seq [x]))

; Tell the VM that the type implements the protocol, if builtins hand it over
; (ADR 0023).
(defn %flag-protocol! [t p]
  (when (identical? p %Tree) (%flag-type! t 20))
  (loop [i 0]
    (when (< i (count %flagged))
      (if (identical? p (nth %flagged i)) (%flag-type! t i) (recur (inc i))))))

(defn extend [atype & proto+mmaps]
  (%check-type-or-nil atype)
  (when (odd? (count proto+mmaps))
    (throw (ex-info "extend requires protocol and method-map pairs" {})))
  (doseq [[proto mmap] (partition 2 proto+mmaps)]
    (if (identical? proto Object)
      (do
        (when (or (nil? atype) (identical? atype Object)) (%type-mismatch))
        (when-let [f (%check-object-impl mmap)]
          (%set-tostring! atype f)))
      (let [p (%require-protocol proto)]
        (%check-proto-impl p mmap)
        (swap! (get p :impls) assoc atype mmap)
        (%flag-protocol! atype p)
        (doseq [[mkw spec] (get p :sigs)]
          (let [tbl (get spec :table)]
            (if (contains? mmap mkw)
              (swap! tbl assoc atype (get mmap mkw))
              (swap! tbl dissoc atype)))))))
  nil)

(defn satisfies? [protocol x]
  (let [p (%require-protocol protocol)
        impls (deref (get p :impls))
        t (type x)]
    (or (contains? impls t)
        (contains? (%type-inline-impls t) p)
        (and (some? t) (contains? impls Object)))))

(defn extends? [protocol atype]
  (%check-type-or-nil atype)
  (let [p (%require-protocol protocol)
        impls (deref (get p :impls))]
    (or (contains? impls atype)
        (contains? (%type-inline-impls atype) p)
        (and (some? atype) (contains? impls Object)))))

(defn extenders [protocol]
  (keys (deref (get (%require-protocol protocol) :impls))))

(defn %parse-extend-methods [method-forms]
  (let [grouped (reduce
                 (fn [acc form]
                   (when-not (and (seq? form) (symbol? (first form)) (vector? (second form)))
                     (throw (ex-info "invalid method in extend-type" {:form form})))
                   (let [k (keyword (name (first form)))
                         clause (next form)]
                     (assoc acc k (conj (get acc k []) clause))))
                 {}
                 method-forms)]
    (reduce-kv (fn [acc k clauses]
                 (assoc acc
                        k
                        (if (= (count clauses) 1)
                          (cons 'fn (first clauses))
                          (cons 'fn clauses))))
               {}
               grouped)))

(defn %split-extend-specs [specs]
  (loop [s (seq specs)
         out []]
    (if s
      (let [head (first s)]
        (when (seq? head)
          (throw (ex-info "expected protocol or type name" {:form head})))
        (let [pair (loop [r (next s)
                          ms []]
                     (if (and r (seq? (first r)))
                       (recur (next r) (conj ms (first r)))
                       [ms r]))]
          (recur (nth pair 1) (conj out [head (nth pair 0)]))))
      out)))

(defmacro extend-type [t & specs]
  (let [pairs (%split-extend-specs specs)
        args (mapcat (fn [[proto ms]] [proto (%parse-extend-methods ms)]) pairs)]
    `(extend ~t
      ~@args)))

(defmacro extend-protocol [p & specs]
  (let [pairs (%split-extend-specs specs)]
    `(do ~@(map (fn [[t ms]]
                  `(extend-type ~t
                    ~p
                    ~@ms))
                pairs)
         nil)))

; The program arguments as a seq, or nil when there are none. This is the
; name that Clojure and Babashka use.
(def *command-line-args* (seq (command-line-args)))

; Protocols that builtins hand over to an instance (ADR 0023). When the first
; argument of get, count, seq, assoc and some other builtins is an instance of a
; type that implements the fitting protocol, the VM calls the function
; %inst-NAME of this file, and that function calls the method of the protocol.
; A type implements a protocol with deftype, reify or extend. Seqable (above)
; is the protocol for seq, first, rest, next, empty?, vec, set, cons and apply.
(defprotocol Counted
  (-count [x]))

; get, contains?, and calling the instance as a function.
(defprotocol ILookup
  (-lookup [x k]
           [x k nf])
  (-contains-key [x k]))

(defprotocol Associative
  (-assoc [x k v]))

; map?, dissoc, keys and vals, and = when the other value is a map.
(defprotocol IPersistentMap
  (-dissoc [x k]))

; conj and empty.
(defprotocol IPersistentCollection
  (-conj [x e])
  (-empty [x]))

; set?, disj, and = when the other value is a set.
(defprotocol IPersistentSet
  (-disjoin [x k]))

(defprotocol Indexed
  (-nth [x i]
        [x i nf]))

(defprotocol IDeref
  (-deref [x]))

; compare of two values calls -compare of the first one, which gives a number
; below, equal to or above 0. The sort functions and the sorted collections use
; compare, so they take the type too.
(defprotocol Comparable
  (-compare [x y]))

; = of two values calls -equiv of the first one, or of the second one when only
; that one has it. hash calls -hash. They give true or false, and a number. The
; maps, sets and distinct use them, so the type works as a key by content. Values
; that are equal must have the same hash.
(defprotocol IEquiv
  (-equiv [x y]))

(defprotocol IHash
  (-hash [x]))

; The printer calls -print of an instance, also when it is inside a collection.
; It gives a string, which the printer writes as it is. readable is true for
; pr-str and prn, and false for str, print and println.
(defprotocol IPrint
  (-print [x readable]))

; Calling an instance as a function, (x a b), calls -invoke with the arguments.
; The method takes 0 to 4 arguments. A call with more is an ArityMismatch.
(defprotocol IFn
  (-invoke [x]
           [x a]
           [x a b]
           [x a b c]
           [x a b c d]))

; A marker for a type whose instances have an order, like a list or a vector.
; It has no methods and no bit: only sequential? reads it.
(defprotocol Sequential)

; rseq: the items in the opposite order, or nil when there is no item. The
; sorted collections have it. It uses no protocol bit, because rseq is a core
; function and not a builtin.
(defprotocol Reversible
  (-rseq [x]))

; A marker for the types of the sorted collections. It sets the `tree` bit of
; the type: the runtime may read the comparator in field 1 and the tree in
; field 2 to print, compare and hash an instance (src/rt/layout.zig).
(defprotocol %Tree)

; The place of a protocol in this vector is its bit in the descriptor of a type.
; The list P in src/vm.zig has the same order.
(def %flagged
  [Seqable Counted ILookup Associative IPersistentMap IPersistentCollection IPersistentSet Indexed
   IDeref Comparable IEquiv IHash IPrint IFn])

(defn %inst-compare [a b] (-compare a b))
(defn %inst-equiv [a b] (-equiv a b))
(defn %inst-hash [x] (-hash x))
(defn %inst-print [x readable] (-print x readable))
(defn %inst-tostring [x] (str x))
; The REPL prints a result with this, so that the methods of an instance run in
; the VM.
(defn %repl-print [x] (pr-str x))
; count uses -count when the type has Counted, and counts the items of -seq
; otherwise.
(defn %inst-count [x]
  (cond
    (%has-protocol? Counted x)
      (-count x)
    (%lazy? x)
      (loop [s (%inst-seq x) n 0] (if s (recur (next s) (+ n 1)) n))
    :else
      (count (%inst-seq x))))
(defn %inst-seq [x] (if (%lazy? x) (%lazy-seq x) (seq (-seq x))))
; A sorted collection gives its first item without making the list of all
; items. A lazy sequence reads only its first cell (ADR 0025).
(defn %inst-first [x]
  (cond
    (%lazy? x)
      (-lfirst x)
    (sorted? x)
      (%sorted-first x)
    :else
      (first (%inst-seq x))))
(defn %inst-rest [x] (if (%lazy? x) (-lrest x) (rest (%inst-seq x))))
(defn %inst-next [x] (if (%lazy? x) (seq (-lrest x)) (next (%inst-seq x))))
; empty? asks -count when the type has it, so that it does not make the seq.
(defn %inst-empty? [x]
  (if (%has-protocol? Counted x)
    (zero? (-count x))
    (nil? (%inst-seq x))))
(defn %inst-empty [x] (-empty x))
(defn %inst-vec [x] (if (%lazy? x) (%lazy-vec x) (vec (%inst-seq x))))
(defn %inst-set [x] (if (%lazy? x) (set (%lazy-vec x)) (set (%inst-seq x))))
(defn %inst-cons [x coll] (if (%lazy? coll) (%make-cell x coll) (cons x (seq coll))))

; (apply f a b x) calls f with a, b and the items of the Seqable x.
(defn %inst-apply [f & args]
  (let [r (reverse args)
        s (first r)]
    (if (%lazy? s)
      (%apply-lazy f (vec (reverse (rest r))) s)
      (apply f (reduce (fn [acc x] (cons x acc)) (%as-seq-or-nil s) (rest r))))))

; The sequence s after n items, without a read of an item.
(defn %lazy-skip [s n]
  (loop [s s
         n n]
    (if (< 0 n) (recur (rest s) (- n 1)) s)))

; apply with a lazy sequence s after the arguments in the vector fixed (ADR
; 0025). It reads only the items that the function can take as arguments before
; its rest parameter, and one more: more items than that go to the rest
; parameter, which is then the lazy rest of s. A function that is not of the
; program (a builtin, a keyword) needs all the items.
(defn %apply-lazy [f fixed s]
  (let [ar (%fn-arity f)]
    (if (nil? ar)
      (apply f (into fixed (%lazy-vec s)))
      (let [restm (second ar)
            need (- (+ 1 (max (first ar) restm 0)) (count fixed))
            head (if (< 0 need) (take need s) ())]
        (if (or (< (count head) need) (< restm 0))
          (apply f (into fixed head))
          (let [all (into fixed head)]
            (%call-rest f
                        (subvec all 0 restm)
                        (%cons-all (subvec all restm) (%lazy-skip s need)))))))))

(defn %inst-nth
  ([x i] (-nth x i))
  ([x i nf] (-nth x i nf)))
(defn %inst-get
  ([x k] (-lookup x k nil))
  ([x k nf] (-lookup x k nf)))
(defn %inst-contains? [x k] (-contains-key x k))
(defn %inst-map? [x] true)
(defn %inst-set? [x] true)
; Only a lazy sequence is a seq (ADR 0025).
(defn %inst-seq? [x] (%lazy? x))
(defn %inst-deref [x] (-deref x))
(defn %inst-invoke
  ([x] (-invoke x))
  ([x a] (-invoke x a))
  ([x a b] (-invoke x a b))
  ([x a b c] (-invoke x a b c))
  ([x a b c d] (-invoke x a b c d)))

(defn %inst-assoc [x & kvs]
  (when (odd? (count kvs))
    (throw (ex-info "assoc expects an even number of arguments after the collection" {})))
  (loop [m x
         s (seq kvs)]
    (if s (recur (-assoc m (first s) (first (next s))) (next (next s))) m)))

; The result of a step may be another type (a record gives a plain map when a
; field goes), so a step on a value without the protocol is a call of dissoc.
(defn %inst-dissoc [x & ks]
  (reduce (fn [m k] (if (%has-protocol? IPersistentMap m) (-dissoc m k) (dissoc m k))) x ks))

(defn %inst-disj [x & ks]
  (reduce (fn [m k] (-disjoin m k)) x ks))

(defn %inst-conj [x & es]
  (reduce (fn [m e] (-conj m e)) x es))

(defn %inst-keys [x] (seq (map first (%inst-seq x))))
(defn %inst-vals [x] (seq (map second (%inst-seq x))))

; The kind, :map or :set, of a built-in map or set, or of an instance that
; implements IPersistentMap or IPersistentSet. Otherwise nil.
; The map or set with the items of an instance of a map type or a set type. The
; runtime calls it to print, compare and hash such an instance (ADR 0023).
(defn %inst-plain [x]
  (if (map? x)
    (reduce (fn [m e] (assoc m (nth e 0) (nth e 1))) {} (seq x))
    (set (seq x))))

; The seq of an instance as a native list, or nil.
(defn %as-seq-or-nil [x]
  (if (%lazy? x) (seq (%lazy-vec x)) (seq x)))

; Lazy sequences (ADR 0025). A LazySeq holds a thunk. At the first read the
; thunk runs, and the LazySeq keeps its seq: nil, a native list, or a Cell. A
; Cell is a first item and a rest that is a lazy sequence. The %Lazy methods
; are what the %inst functions above call for such an instance.
;   -lsval    the seq of the instance, made when needed: nil, a native list,
;             or a Cell (a Cell gives itself)
;   -lready?  true when the thunk has run
;   -lfirst, -lrest   the first item and the rest, as first and rest give them
(defprotocol %Lazy
  (-lsval [x])
  (-lready? [x])
  (-lfirst [x])
  (-lrest [x]))

; The seq that a thunk gave, with the nested lazy sequences taken out.
(defn %lazy-unwrap [r]
  (loop [r r]
    (if (%lazy? r)
      (let [v (-lsval r)]
        (if (identical? v r) v (recur v)))
      (seq r))))

; A Cell is a realized item. Its rest t is a lazy sequence.
(deftype Cell [h t]
  %Lazy
    (-lsval [this] this)
    (-lready? [_] true)
    (-lfirst [_] h)
    (-lrest [_] t)
  Seqable
    (-seq [this] this)
  IPrint
    (-print [this readable] (%lazy-print this readable))
  IEquiv
    (-equiv [this y] (%lazy-equiv this y))
  IHash
    (-hash [this] (hash (%lazy-vec this)))
  Indexed
    (-nth [this i] (%lazy-nth this i))
    (-nth [this i nf] (%lazy-nth this i nf))
  IPersistentCollection
    (-conj [this e] (%make-cell e this))
    (-empty [_] ())
  Sequential)

(deftype LazySeq [^:volatile-mutable f ^:volatile-mutable s]
  %Lazy
    (-lsval [_]
      (when f
        (let [r (f)]
          (set! s (%lazy-unwrap r))
          (set! f nil)))
      s)
    (-lready? [_] (nil? f))
    (-lfirst [this] (first (-lsval this)))
    (-lrest [this] (let [v (-lsval this)] (if v (rest v) ())))
  Seqable
    (-seq [this] (%lazy-seq this))
  IPrint
    (-print [this readable] (%lazy-print this readable))
  IEquiv
    (-equiv [this y] (%lazy-equiv this y))
  IHash
    (-hash [this] (hash (%lazy-vec this)))
  Indexed
    (-nth [this i] (%lazy-nth this i))
    (-nth [this i nf] (%lazy-nth this i nf))
  IPersistentCollection
    (-conj [this e] (%make-cell e this))
    (-empty [_] ())
  Sequential)

(defn %make-lazy [f] (LazySeq. f nil))
(defn %make-cell [x coll] (Cell. x coll))
(swap! %lazy-types conj (type (%make-lazy nil)) (type (%make-cell nil nil)))

; The lazy sequence itself when it has an item, or nil.
(defn %lazy-seq [x] (if (-lsval x) x nil))

(defn %lazy-vec [x]
  (loop [s (%lazy-seq x)
         acc []]
    (if s (recur (next s) (conj acc (first s))) acc)))

(defn %lazy-nth
  ([x i]
   (let [r (%lazy-nth x i %reduced-tag)]
     (if (identical? r %reduced-tag) (throw (ex-info "Index out of bounds" {:index i})) r)))
  ([x i nf]
   (if (< i 0)
     nf
     (loop [s (%lazy-seq x)
            k i]
       (if s (if (< 0 k) (recur (next s) (- k 1)) (first s)) nf)))))

(defn %lazy-equiv [x y]
  (and (or (sequential? y) (seq? y))
       (loop [a (%lazy-seq x)
              b (seq y)]
         (cond
           (and (nil? a) (nil? b))
             true
           (or (nil? a) (nil? b))
             false
           (= (first a) (first b))
             (recur (next a) (next b))
           :else
             false))))

; The printer shows the items that are already made, and ... for the rest. It
; never runs a thunk, so it ends for an infinite sequence.
(defn %lazy-print [x readable]
  (let [p (if readable pr-str str)]
    (loop [n x
           out []]
      (cond
        (not (%lazy? n))
          (str "(" (string/join " " (into out (map p n))) ")")
        (not (-lready? n))
          (str "(" (string/join " " (conj out "...")) ")")
        :else
          (let [v (-lsval n)]
            (cond
              (nil? v)
                (str "(" (string/join " " out) ")")
              (identical? v n)
                (recur (-lrest n) (conj out (p (-lfirst n))))
              :else
                (recur v out)))))))

; The lazy sequences that the functions of core make from a lazy input.

; The items of the vector v in front of the lazy sequence tail. It makes the
; cells itself, so a long sequence has no layer for each item (concat would add
; one).
(defn %cons-all [v tail]
  (loop [i (- (count v) 1)
         acc tail]
    (if (< i 0) acc (recur (- i 1) (cons (nth v i) acc)))))

; (xform conj) applied to the items of coll one at a time. The items that one
; input makes are put in front of the lazy rest. The rest is (rest s) and not
; (next s), so that no item is read before it is needed.
(defn %lazy-feed [rf coll]
  (lazy-seq
   (loop [s (seq coll)]
     (if s
       (let [r (rf [] (first s))]
         (cond
           (reduced? r)
             (seq (rf (unreduced r)))
           (seq r)
             (%cons-all r (%lazy-feed rf (rest s)))
           :else
             (recur (next s))))
       (seq (rf []))))))

(defn %lazy-sequence [xform coll]
  (%lazy-feed (xform (fn ([] []) ([acc] acc) ([acc x] (conj acc x)))) coll))

(defn %lazy-range [start step]
  (lazy-seq (cons start (%lazy-range (+ start step) step))))

(defn %lazy-concat [colls]
  (lazy-seq
   (loop [cs (seq colls)]
     (when cs
       (let [s (seq (first cs))]
         (if s
           (cons (first s) (%lazy-concat (cons (rest s) (next cs))))
           (recur (next cs))))))))

(defn %lazy-map-n [f colls]
  (lazy-seq
   (let [ss (mapv seq colls)]
     (when (every? identity ss)
       (cons (apply f (mapv first ss)) (%lazy-map-n f (mapv rest ss)))))))

(defn %lazy-interleave [colls]
  (lazy-seq
   (let [ss (mapv seq colls)]
     (when (every? identity ss)
       (%cons-all (mapv first ss) (%lazy-interleave (mapv rest ss)))))))

(defn %lazy-partition [n step coll]
  (lazy-seq
   (let [s (seq coll)]
     (when s
       (let [chunk (vec (take n s))]
         (when (= (count chunk) n)
           (cons chunk (%lazy-partition n step (nthnext s step)))))))))

(defn %lazy-reductions [f acc coll]
  (cons acc
        (lazy-seq
         (let [s (seq coll)]
           (when s (%lazy-reductions f (f acc (first s)) (rest s)))))))

; A comparator may give a number, or a boolean as < does.
(defn %sorted-comparator [cmp]
  (fn [a b]
    (let [r (cmp a b)]
      (cond
        (number? r)
          r
        r
          -1
        (cmp b a)
          1
        :else
          0))))

; The tree of a sorted map or set is a weight-balanced tree, as in Data.Map of
; Haskell. A node is the vector [key value left right size]. A set keeps nil as
; the value. The empty tree is nil. The printer, = and hash of the runtime
; (src/rt/ops.zig) read this layout.
(defn %t-size [t] (if t (nth t 4) 0))

(defn %t-node [k v l r]
  [k v l r (+ 1 (%t-size l) (%t-size r))])

(defn %t-single-l [k v l r]
  (%t-node (nth r 0) (nth r 1) (%t-node k v l (nth r 2)) (nth r 3)))

(defn %t-double-l [k v l r]
  (let [rl (nth r 2)]
    (%t-node (nth rl 0)
             (nth rl 1)
             (%t-node k v l (nth rl 2))
             (%t-node (nth r 0) (nth r 1) (nth rl 3) (nth r 3)))))

(defn %t-single-r [k v l r]
  (%t-node (nth l 0) (nth l 1) (nth l 2) (%t-node k v (nth l 3) r)))

(defn %t-double-r [k v l r]
  (let [lr (nth l 3)]
    (%t-node (nth lr 0)
             (nth lr 1)
             (%t-node (nth l 0) (nth l 1) (nth l 2) (nth lr 2))
             (%t-node k v (nth lr 3) r))))

; A node with these children, rotated when one child is more than three times
; as big as the other.
(defn %t-balance [k v l r]
  (let [sl (%t-size l)
        sr (%t-size r)]
    (cond
      (< (+ sl sr) 2)
        (%t-node k v l r)
      (> sr (* 3 sl))
        (if (< (%t-size (nth r 2)) (* 2 (%t-size (nth r 3))))
          (%t-single-l k v l r)
          (%t-double-l k v l r))
      (> sl (* 3 sr))
        (if (< (%t-size (nth l 3)) (* 2 (%t-size (nth l 2))))
          (%t-single-r k v l r)
          (%t-double-r k v l r))
      :else
        (%t-node k v l r))))

; The tree with the key k and the value v. An old key stays, and its value is
; replaced.
(defn %t-insert [cmp t k v]
  (if (nil? t)
    (%t-node k v nil nil)
    (let [c (cmp k (nth t 0))]
      (cond
        (neg? c)
          (%t-balance (nth t 0) (nth t 1) (%t-insert cmp (nth t 2) k v) (nth t 3))
        (pos? c)
          (%t-balance (nth t 0) (nth t 1) (nth t 2) (%t-insert cmp (nth t 3) k v))
        :else
          (%t-node (nth t 0) v (nth t 2) (nth t 3))))))

(defn %t-min [t] (if (nth t 2) (%t-min (nth t 2)) t))
(defn %t-max [t] (if (nth t 3) (%t-max (nth t 3)) t))

(defn %t-delete-min [t]
  (if (nth t 2)
    (%t-balance (nth t 0) (nth t 1) (%t-delete-min (nth t 2)) (nth t 3))
    (nth t 3)))

(defn %t-delete-max [t]
  (if (nth t 3)
    (%t-balance (nth t 0) (nth t 1) (nth t 2) (%t-delete-max (nth t 3)))
    (nth t 2)))

; One tree from the two trees of a deleted node.
(defn %t-glue [l r]
  (cond
    (nil? l)
      r
    (nil? r)
      l
    (> (%t-size l) (%t-size r))
      (let [m (%t-max l)]
        (%t-balance (nth m 0) (nth m 1) (%t-delete-max l) r))
    :else
      (let [m (%t-min r)]
        (%t-balance (nth m 0) (nth m 1) l (%t-delete-min r)))))

(defn %t-delete [cmp t k]
  (if (nil? t)
    nil
    (let [c (cmp k (nth t 0))]
      (cond
        (neg? c)
          (%t-balance (nth t 0) (nth t 1) (%t-delete cmp (nth t 2) k) (nth t 3))
        (pos? c)
          (%t-balance (nth t 0) (nth t 1) (nth t 2) (%t-delete cmp (nth t 3) k))
        :else
          (%t-glue (nth t 2) (nth t 3))))))

; The node with the key k, or nil.
(defn %t-find [cmp t k]
  (loop [t t]
    (if (nil? t)
      nil
      (let [c (cmp k (nth t 0))]
        (cond
          (neg? c)
            (recur (nth t 2))
          (pos? c)
            (recur (nth t 3))
          :else
            t)))))

(defn %t-entry [t] [(nth t 0) (nth t 1)])
(defn %t-key [t] (nth t 0))

; The items of the tree in order, in front of the list acc. mk makes an item
; from a node.
(defn %t-items [t acc mk]
  (if (nil? t)
    acc
    (%t-items (nth t 2) (cons (mk t) (%t-items (nth t 3) acc mk)) mk)))

; The items of the nodes with a key from the lower bound to the upper bound, in
; front of the list acc. lo? and hi? tell whether a key is not below the lower
; bound and not above the upper one. A subtree out of the bounds is not read.
(defn %t-range [t lo? hi? mk acc]
  (if (nil? t)
    acc
    (let [k (nth t 0)
          in-lo (lo? k)
          in-hi (hi? k)
          acc (if in-hi (%t-range (nth t 3) lo? hi? mk acc) acc)
          acc (if (and in-lo in-hi) (cons (mk t) acc) acc)]
      (if in-lo (%t-range (nth t 2) lo? hi? mk acc) acc))))

; Like %t-items and %t-range, but the list is in the opposite order. The tree is
; read from the smallest key and each item goes to the front, so one pass makes
; the list.
(defn %t-items-rev [t acc mk]
  (if (nil? t)
    acc
    (%t-items-rev (nth t 3) (cons (mk t) (%t-items-rev (nth t 2) acc mk)) mk)))

(defn %t-range-rev [t lo? hi? mk acc]
  (if (nil? t)
    acc
    (let [k (nth t 0)
          in-lo (lo? k)
          in-hi (hi? k)
          acc (if in-lo (%t-range-rev (nth t 2) lo? hi? mk acc) acc)
          acc (if (and in-lo in-hi) (cons (mk t) acc) acc)]
      (if in-hi (%t-range-rev (nth t 3) lo? hi? mk acc) acc))))

; A map in the order of a comparator, in a balanced tree. A change takes time
; logarithmic in the size. The printer, = and hash of the runtime know the
; names and the fields of this type and of PersistentTreeSet.
(deftype PersistentTreeMap [cmp root]
  %Tree
  Reversible
    (-rseq [m] (%sorted-rseq m))
  Seqable
    (-seq [_] (%t-items root nil %t-entry))
  Counted
    (-count [_] (%t-size root))
  ILookup
    (-lookup [m k] (-lookup m k nil))
    (-lookup [_ k nf]
      (let [n (%t-find cmp root k)]
        (if n (nth n 1) nf)))
    (-contains-key [_ k] (some? (%t-find cmp root k)))
  Associative
    (-assoc [_ k v] (PersistentTreeMap. cmp (%t-insert cmp root k v)))
  IPersistentMap
    (-dissoc [m k]
      (if (%t-find cmp root k) (PersistentTreeMap. cmp (%t-delete cmp root k)) m))
  IPersistentCollection
    (-conj [m e]
      (cond
        (nil? e)
          m
        (vector? e)
          (do (when-not (= 2 (count e))
                (throw (ex-info "Vector arg to map conj must be a pair" {})))
              (-assoc m (nth e 0) (nth e 1)))
        :else
          (reduce (fn [m2 p] (-assoc m2 (nth p 0) (nth p 1))) m (seq e))))
    (-empty [_] (PersistentTreeMap. cmp nil)))

; A set in the order of a comparator, in a balanced tree.
(deftype PersistentTreeSet [cmp root]
  %Tree
  Reversible
    (-rseq [s] (%sorted-rseq s))
  Seqable
    (-seq [_] (%t-items root nil %t-key))
  Counted
    (-count [_] (%t-size root))
  ILookup
    (-lookup [s k] (-lookup s k nil))
    (-lookup [_ k nf]
      (let [n (%t-find cmp root k)]
        (if n (nth n 0) nf)))
    (-contains-key [_ k] (some? (%t-find cmp root k)))
  IPersistentSet
    (-disjoin [s k]
      (if (%t-find cmp root k) (PersistentTreeSet. cmp (%t-delete cmp root k)) s))
  IPersistentCollection
    (-conj [s e]
      (if (%t-find cmp root e) s (PersistentTreeSet. cmp (%t-insert cmp root e nil))))
    (-empty [_] (PersistentTreeSet. cmp nil)))

(defn sorted-map-by [cmp & kvs]
  (when (odd? (count kvs))
    (throw (ex-info "No value supplied for key" {:key (last kvs)})))
  (apply assoc (PersistentTreeMap. (%sorted-comparator cmp) nil) kvs))

(defn sorted-map [& kvs] (apply sorted-map-by compare kvs))

(defn sorted-set-by [cmp & ks]
  (reduce conj (PersistentTreeSet. (%sorted-comparator cmp) nil) ks))

(defn sorted-set [& ks] (apply sorted-set-by compare ks))

(defn sorted? [x]
  (contains? (deref (get %Tree :impls)) (type x)))

;; Records (ADR 0024). defrecord makes a type with one more field after its own
; fields, the extension map for the keys that are not fields (nil when there are
; none). The methods below are the same for every record type. fks is the vector
; of the keywords of its own fields. The form (%record-extend! type fks) in the
; output of defrecord gives them to the type, except for a protocol that the
; specs of the defrecord already gave.
(defprotocol IRecord)

(defn record? [x]
  (contains? (deref (get IRecord :impls)) (type x)))

(defn %record-ext [r fks] (%field-get-idx r (count fks)))

; The position of the key k in fks, or nil.
(defn %record-index [fks k]
  (loop [i 0]
    (cond
      (= i (count fks))
        nil
      (= (nth fks i) k)
        i
      :else
        (recur (inc i)))))

; The items of a record: [key value] for each field, then the items of the
; extension map.
(defn %record-seq [r fks]
  (loop [i (dec (count fks))
         acc (seq (%record-ext r fks))]
    (if (neg? i)
      acc
      (recur (dec i) (cons [(nth fks i) (%field-get-idx r i)] acc)))))

; A new record like r, with the value v at position i (nil for no change) and the
; extension map ext.
(defn %record-copy [r fks i v ext]
  (apply %new-instance
         (type r)
         (conj (loop [j 0
                      acc []]
                 (if (= j (count fks))
                   acc
                   (recur (inc j) (conj acc (if (= j i) v (%field-get-idx r j))))))
               ext)))

(defn %record-type-name [t]
  (let [s (str t)]
    (subs s 7 (dec (count s)))))

(defn %record-print [r fks readable]
  (let [f (if readable pr-str print-str)]
    (str "#"
         (%record-type-name (type r))
         "{"
         (apply str
                (interpose ", "
                 (map (fn [e] (str (f (nth e 0)) " " (f (nth e 1)))) (%record-seq r fks))))
         "}")))

(defn %record-equiv [r o fks]
  (and (identical? (type r) (type o))
       (loop [i 0]
         (cond
           (= i (count fks))
             (= (or (%record-ext r fks) {}) (or (%record-ext o fks) {}))
           (= (%field-get-idx r i) (%field-get-idx o i))
             (recur (inc i))
           :else
             false))))

(defn %record-extend! [t fks]
  (let [add (fn [proto mmap]
              (when-not (contains? (deref (get proto :impls)) t)
                (extend t
                 proto
                 mmap)))]
    (add Seqable {:-seq (fn [r] (%record-seq r fks))})
    (add Counted {:-count (fn [r] (+ (count fks) (count (%record-ext r fks))))})
    (add ILookup
         {:-lookup (fn
                     ([r k] (-lookup r k nil))
                     ([r k nf]
                      (let [i (%record-index fks k)]
                        (if i (%field-get-idx r i) (get (%record-ext r fks) k nf)))))
          :-contains-key (fn [r k]
                           (or (some? (%record-index fks k)) (contains? (%record-ext r fks) k)))})
    (add Associative
         {:-assoc (fn [r k v]
                    (let [i (%record-index fks k)]
                      (if i
                        (%record-copy r fks i v (%record-ext r fks))
                        (%record-copy r fks nil nil (assoc (or (%record-ext r fks) {}) k v)))))})
    (add IPersistentMap
         {:-dissoc (fn [r k]
                     (if (%record-index fks k)
                       (dissoc (%inst-plain r) k)
                       (let [ext (dissoc (%record-ext r fks) k)]
                         (%record-copy r fks nil nil (if (seq ext) ext nil)))))})
    (add IPersistentCollection
         {:-conj (fn [r e]
                   (cond
                     (nil? e)
                       r
                     (vector? e)
                       (do (when-not (= 2 (count e))
                             (throw (ex-info "Vector arg to map conj must be a pair" {})))
                           (assoc r (nth e 0) (nth e 1)))
                     :else
                       (reduce (fn [m p] (assoc m (nth p 0) (nth p 1))) r (seq e))))
          :-empty (fn [r]
                    (throw (ex-info (str "Can't create empty: " (%record-type-name (type r)))
                                    {})))})
    (add IEquiv {:-equiv (fn [r o] (%record-equiv r o fks))})
    (add IHash
         {:-hash (fn [r]
                   (bit-xor (hash (%inst-plain r)) (hash (%record-type-name (type r)))))})
    (add IPrint {:-print (fn [r readable] (%record-print r fks readable))})
    (extend t
     IRecord
       {})
    nil))

; (%map->record type fks m): the record of the type with the values of m. A key
; that is not a field goes to the extension map.
(defn %map->record [t fks m]
  (let [ext (apply dissoc m fks)]
    (apply %new-instance t (conj (mapv (fn [k] (get m k)) fks) (if (seq ext) ext nil)))))

; A bound of subseq: [:lo pred] or [:hi pred], where pred tells whether a key
; is inside the bound. The test is >, >=, < or <=. It is known by what it
; gives for 1 and 2, because the function that a program passes is not always
; the same object as the one in this file.
(defn %subseq-bound [cmp test k]
  (let [a (test 1 2)
        b (test 2 1)
        c (test 1 1)]
    (cond
      (and (not a) b (not c))
        [:lo (fn [x] (pos? (cmp x k)))]
      (and (not a) b c)
        [:lo (fn [x] (not (neg? (cmp x k))))]
      (and a (not b) (not c))
        [:hi (fn [x] (neg? (cmp x k)))]
      (and a (not b) c)
        [:hi (fn [x] (not (pos? (cmp x k))))]
      :else
        (throw (ex-info "The test of subseq is <, <=, > or >=" {:test test})))))

(defn %sorted-first [sc]
  (let [t (.-root sc)]
    (when t
      (let [n (%t-min t)]
        (if (map? sc) (%t-entry n) (%t-key n))))))

(defn %sorted-rseq [sc]
  (seq (%t-items-rev (.-root sc) nil (if (map? sc) %t-entry %t-key))))

(defn %subseq-items [sc bounds rev?]
  (when-not (sorted? sc) (%type-mismatch))
  (let [cmp (.-cmp sc)
        always (fn [_] true)
        bs (map (fn [b] (%subseq-bound cmp (nth b 0) (nth b 1))) bounds)
        lo (some (fn [b] (when (= :lo (nth b 0)) (nth b 1))) bs)
        hi (some (fn [b] (when (= :hi (nth b 0)) (nth b 1))) bs)]
    (when (and (= 2 (count bs)) (not (and lo hi)))
      (throw (ex-info "subseq takes a lower and an upper bound" {})))
    (seq ((if rev? %t-range-rev %t-range)
          (.-root sc)
          (or lo always)
          (or hi always)
          (if (map? sc) %t-entry %t-key)
          nil))))

; The items of a sorted collection that are inside the bounds, in order. (subseq
; sc > 3) or (subseq sc >= 2 < 7).
(defn subseq
  ([sc test k] (%subseq-items sc [[test k]] false))
  ([sc start-test start-key end-test end-key]
   (%subseq-items sc [[start-test start-key] [end-test end-key]] false)))

; Like subseq, in the opposite order.
(defn rsubseq
  ([sc test k] (%subseq-items sc [[test k]] true))
  ([sc start-test start-key end-test end-key]
   (%subseq-items sc [[start-test start-key] [end-test end-key]] true)))
