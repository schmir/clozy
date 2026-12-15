; babashka.cli for clozy: turn command line arguments into data, and dispatch
; on subcommands. Use it as (:require [babashka.cli :as cli]).
;
; This follows babashka/cli (https://github.com/babashka/cli) and takes the
; main part of its behavior. What it does:
;
;   --foo bar   --foo=bar   -f bar   -fbar   -abc (flags a, b and c)   --no-foo
;   --foo a b   (a collection)   --foo a --foo b   --   (the rest are arguments)
;
; Unlike babashka/cli, the first argument that is not an option ends the
; options, also when it comes first, and a boolean option takes no value
; but true or false after =.
;
; and the keys :coerce :alias :collect :require :validate :restrict
; :restrict-args :exec-args :args->opts :repeated-opts :spec :error-fn in the
; options of parse-args and dispatch, and a dispatch table with :cmds, :fn,
; :exec-fn, :spec, :cmd-aliases, :doc, :epilog, :inherit.
;
; What it leaves out: the keyword style (:foo bar), shell completion, the
; :positional spec key, the exec namespace and Clojure vars as functions of a
; table. There is no metadata in clozy, so the arguments that are not options
; are in the result, {:opts {...} :args [...]}. `*exit-fn*` is the option
; :exit-fn of dispatch.
(ns babashka.cli)

(def- alpha "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
(def- digits "0123456789")

(defn- starts? [s prefix] (string/starts-with? s prefix))

(defn- first-char [s] (when (and (string? s) (< 0 (count s))) (subs s 0 1)))
(defn- second-char [s] (when (and (string? s) (< 1 (count s))) (subs s 1 2)))
(defn- digit? [c] (and (some? c) (string/includes? digits c)))

; Keep the namespace, as babashka.cli does: :foo/bar gives "foo/bar".
(defn- kw->str [k] (subs (str k) 1))

(defn merge-opts
  "Merges options of babashka.cli. Maps merge, collections of the same kind
  join, and otherwise the later value wins."
  [m & ms]
  (reduce (fn [acc x]
            (merge-with (fn [a b]
                          (cond
                            (and (map? a) (map? b))
                              (merge a b)
                            (and (or (sequential? a) (set? a)) (or (sequential? b) (set? b)))
                              (into a b)
                            :else
                              b))
                        acc
                        x))
          m
          ms))

(defn parse-keyword
  "A keyword from `s`. A leading colon is ignored."
  [s]
  (if (starts? s ":") (keyword (subs s 1)) (keyword s)))

(defn- simple-keyword-text? [s]
  ;; :[a-zA-Z][a-zA-Z0-9_/.-]*
  (and (starts? s ":")
       (< 1 (count s))
       (string/includes? alpha (subs s 1 2))
       (every?
        (fn [c]
          (or (string/includes? alpha c) (string/includes? digits c) (string/includes? "_/.-" c)))
        (seq (subs s 2)))))

(defn- parse-number [s]
  (let [forms (try (%read-all s) (catch e nil))]
    (if (and forms (= (count forms) 1) (number? (first forms)))
      (first forms)
      (throw (ex-info (str "Unexpected format: " s) {:s s})))))

(defn- parse-bool [s]
  (cond
    (= s "true")
      true
    (= s "false")
      false
    :else
      (throw (ex-info (str "Unexpected format: " s) {:s s}))))

(defn- parse-integer [s]
  (let [n (parse-long s)]
    (if (nil? n) (throw (ex-info (str "Unexpected format: " s) {:s s})) n)))

(defn- parse-float [s]
  (let [n (parse-double s)]
    (if (nil? n) (throw (ex-info (str "Unexpected format: " s) {:s s})) n)))

(defn auto-coerce
  "Coerces the string `s` to data, and gives anything else as it is.
  `true` and `false` are booleans, `nil` is nil, a number is a number, and
  :foo is a keyword. Anything else stays a string."
  [s]
  (if (string? s)
    (let [c (first-char s)
          lead (if (= c "-") (second-char s) c)]
      (cond
        (or (= s "true") (= s "false"))
          (= s "true")
        (= s "nil")
          nil
        (digit? lead)
          (try (parse-number s) (catch e s))
        (and (= c ":") (simple-keyword-text? s))
          (parse-keyword s)
        :else
          s))
    s))

(def- coercion-keywords
  #{:boolean :bool :int :long :double :number :symbol :keyword :string :edn :auto})

(defn- coerce-fn-of [f] (if (coll? f) (first f) f))

(defn- failure-reason [s implicit f]
  (if (and (keyword? f) (not (contains? coercion-keywords f)))
    (str "unknown coercion keyword :" (kw->str f))
    (str "cannot transform "
         (if implicit (str "(implicit) " implicit) (str "input " (pr-str s)))
         (if (keyword? f) " to " " with ")
         (if (keyword? f) (name f) f))))

(defn- throw-coerce [s implicit f]
  (throw (ex-info (str "Coerce failure: " (failure-reason s implicit f))
                  (cond-> {:input s :coerce-fn f}
                    (some? implicit) (assoc :implicit-value implicit)))))

(defn- coerce* [s f implicit]
  (let [f* (case f
             (:boolean :bool) parse-bool
             (:int :long) parse-integer
             :double parse-float
             :number parse-number
             :symbol symbol
             :keyword parse-keyword
             :string identity
             :edn (fn [x]
                    (when (some? implicit) (throw-coerce x implicit f))
                    (read-string x))
             :auto auto-coerce
             f)
        res (if (string? s)
              (if (keyword? f*)
                (throw-coerce s nil f)
                (try (f* s) (catch e (throw-coerce s implicit f))))
              s)]
    (if (and (some? implicit) (not= implicit res))
      (throw-coerce s implicit f)
      res)))

(defn coerce
  "Coerces the string `s` with `f`, a coercion keyword (:boolean, :int, :long,
  :double, :number, :symbol, :keyword, :string, :edn, :auto) or a function. A
  value that is not a string is not changed. Raises an error when `f` fails."
  [s f]
  (coerce* s f nil))

(defn spec->opts
  "The options of parse-args (:coerce, :collect, :alias, :require, :validate,
  :enum, :exec-args) that a spec stands for."
  ([spec] (spec->opts spec nil))
  ([spec opts]
   (reduce
    (fn [acc [k s]]
      (let [coerce (get s :coerce)
            collect (get s :collect)
            alias (get s :alias)
            default (get s :default)
            req (get s :require)
            validate (or (get s :validate) (when (get s :enum) (set (get s :enum))))
            enum (get s :enum)]
        (cond-> acc
          coerce (update :coerce assoc k coerce)
          collect (update :collect assoc k collect)
          enum (update :enum assoc k enum)
          alias (update :alias
                        (fn [aliases]
                          (when (contains? aliases alias)
                            (throw (ex-info (str "Conflicting alias " alias
                                                 " between " (get aliases alias)
                                                 " and " k)
                                            {:alias alias})))
                          (assoc aliases alias k)))
          req (update :require (fn [r] (conj (or r #{}) k)))
          validate (update :validate assoc k validate)
          (some? default) (update :exec-args
                                  (fn [m] (assoc m k (get (get opts :exec-args) k default)))))))
    {}
    spec)))

(defn- ->spec-map [spec]
  (cond
    (nil? spec)
      {}
    (map? spec)
      spec
    :else
      (into {} spec)))

(defn- resolve-opts
  "The options with what the spec stands for merged in. Done once."
  [opts]
  (if (:resolved opts)
    opts
    (let [spec (:spec opts)]
      (assoc (if spec (merge-opts opts (spec->opts spec opts)) opts)
             :spec-map (->spec-map spec)
             :resolved true))))

(defn- ->error-fn [spec error-fn]
  (let [f (or error-fn (fn [data] (throw (ex-info (:msg data) data))))]
    (fn [data] (f (merge {:spec spec :type :org.babashka/cli} data)))))

(defn- option-label [flags k]
  (or (get flags k) (str "--" (kw->str k))))

(defn- sort-set-values [s]
  (if (every? number? s) (sort s) (sort-by str s)))

(defn- render-choices [choices]
  (string/join ", " (map (fn [c] (if (keyword? c) (kw->str c) (str c))) choices)))

(defn- repeatable-opt? [opts k]
  (or (coll? (get-in opts [:coerce k])) (contains? (:collect opts) k)))

;; The stages after parsing. The parser keeps, besides the map of values, which
;; values were given implicitly (--foo with no value), the flag as it was typed,
;; and the order of the options. The stages take them in `ctx`.

(defn- collect-fn
  "The function that adds a value to the collection of option `k`, or nil."
  [collect-opts coerce-map k]
  (let [f (or (get collect-opts k)
              (let [c (get coerce-map k)] (when (coll? c) (empty c))))]
    (when f
      (if (coll? f)
        (fn [acc v] (conj (or acc f) v))
        f))))

(defn coerce-opts
  "Coerces the values of the map `m` as `opts` says: :coerce (a map of option to
  coercion, which a collection can wrap), :spec, and :error-fn. A value that
  is not a string stays as it is. With :auto-coerce true, an option without
  coercion is auto-coerced."
  ([m] (coerce-opts m {} nil))
  ([m opts] (coerce-opts m opts nil))
  ([m opts ctx]
   (let [spec (:spec opts)
         opts (resolve-opts opts)
         coerce-map (:coerce opts)
         implicit (:implicit ctx)
         flags (:flags ctx)
         auto? (:auto-coerce opts)
         error-fn (->error-fn spec (:error-fn opts))
         order (or (:order ctx) [])
         ks (concat order (remove (set order) (keys m)))
         coerce-1 (fn [v cf iv] (if cf (coerce* v cf iv) (auto-coerce v)))]
     (if (or (seq coerce-map) auto?)
       (reduce
        (fn [acc k]
          (if-not (contains? m k)
            acc
            (let [v (get m k)
                  ck (get coerce-map k)]
              (if ck
                (let [multi? (coll? ck)
                      empty-coll (when multi? (or (empty ck) []))
                      cf (coerce-fn-of ck)
                      iv (get implicit k)]
                  (try
                    (cond
                      (and multi? (coll? v))
                        (assoc acc k (reduce (fn [c e] (conj c (coerce-1 e cf iv))) empty-coll v))
                      multi?
                        (assoc acc k (conj empty-coll (coerce-1 v cf iv)))
                      (coll? v)
                        (assoc acc k (into (empty v) (map (fn [e] (coerce-1 e cf iv)) v)))
                      :else
                        (assoc acc k (coerce-1 v cf iv)))
                    (catch e
                      (let [data (ex-data e)
                            iv (:implicit-value data)
                            label (option-label flags k)]
                        (error-fn
                         (cond-> {:cause :coerce
                                  :msg (cond
                                         (= iv true)
                                           (str "Missing value for option " label)
                                         (= iv false)
                                           (str "Negation "
                                                  label
                                                " invalid for option "
                                                  (string/replace-first label "no-" ""))
                                         :else
                                           (str
                                            "Invalid value for option "
                                              label
                                            ": "
                                              (failure-reason (:input data) iv (:coerce-fn data))))
                                  :option k
                                  :value v
                                  :opts acc}
                           (get flags k) (assoc :flag (get flags k))
                           (some? iv) (assoc :implicit-value iv)))
                        acc))))
                (if auto? (assoc acc k (auto-coerce v)) (assoc acc k v))))))
        {}
        ks)
       m))))

(defn validate-opts
  "Validates the map `m` and gives it. `opts` takes :restrict (true, or the
  keys that are allowed), :restrict-args, :require (a collection of options),
  :validate (a map of option to a predicate, a set, or {:pred p :ex-msg f}),
  :spec, :coerce, :exec-args and :error-fn. The error function gets a map
  with :cause (:restrict, :restrict-args, :require or :validate), :msg,
  :option, :opts and, when the option was typed, :flag."
  ([m] (validate-opts m {} nil))
  ([m opts] (validate-opts m opts nil))
  ([m opts ctx]
   (let [spec (:spec opts)
         opts (resolve-opts opts)
         coerce-map (:coerce opts)
         aliases (or (:alias opts) (:aliases opts))
         spec-map (:spec-map opts)
         known (set (concat (keys spec-map) (vals aliases) (keys coerce-map)))
         restrict (or (:restrict opts) (:closed opts))
         restrict (if (true? restrict) known (when restrict (set restrict)))
         req (set (concat (:require opts)
                          (keep (fn [[k v]] (when (get v :require) k)) spec-map)))
         validate (:validate opts)
         enum (:enum opts)
         inherited (:inherited opts)
         exec-args (:exec-args opts)
         flags (:flags ctx)
         flag-for (fn [k] (option-label flags k))
         error-fn (->error-fn spec (:error-fn opts))
         cmd-names (:ignored-args opts)]
     (when (:restrict-args opts)
       (let [args (:args ctx)]
         (when-not (and cmd-names (contains? cmd-names (first args)))
           (doseq [a args]
             (error-fn
              {:cause :restrict-args :msg (str "Unexpected argument: " a) :value a :opts m})))))
     (when restrict
       (doseq [k (keys m)]
         (when (and (not (contains? restrict k))
                    (not (contains? inherited k))
                    (not (contains? exec-args k)))
           (error-fn (cond-> {:cause :restrict
                              :msg (str "Unknown option: " (flag-for k))
                              :restrict restrict
                              :option k
                              :opts m}
                       (get flags k) (assoc :flag (get flags k)))))))
     (when (seq req)
       (let [descending? (and cmd-names (contains? cmd-names (first (:args ctx))))]
         (doseq [k req]
           (when (and (not (contains? m k))
                      (not (and descending? (get (get spec-map k) :inherit))))
             (error-fn {:cause :require
                        :msg (str "Required option: " (flag-for k))
                        :require req
                        :option k
                        :opts m})))))
     (when validate
       (doseq [[k vf] validate]
         (let [f (or (and (map? vf) (:pred vf)) vf)]
           (when (contains? m k)
             (let [v (get m k)
                   check (fn [x] (if (set? f) (contains? f x) (f x)))
                   failed (if (repeatable-opt? opts k)
                            (seq (remove check v))
                            (when-not (check v) [v]))]
               (when failed
                 (let [bad (first failed)
                       choices (or (get enum k) (when (set? f) (sort-set-values f)))
                       ex-msg (or (and (map? vf) (:ex-msg vf))
                                  (fn [{:keys [flag value]}]
                                    (str "Invalid value for option "
                                         flag
                                         ": "
                                         value
                                         (when choices
                                           (str ". Expected one of: "
                                                (render-choices choices))))))]
                   (error-fn (cond-> {:cause :validate
                                      :msg (ex-msg {:option k :value bad :flag (flag-for k)})
                                      :validate validate
                                      :option k
                                      :value bad
                                      :opts m}
                               (get flags k) (assoc :flag (get flags k)))))))))))
     m)))

(defn apply-defaults
  "Fills the keys that `m` does not have from the :exec-args of `opts` and the
  :default of its :spec. The values already in `m` win. The defaults are not
  coerced."
  ([m] (apply-defaults m {}))
  ([m opts]
   (let [opts (resolve-opts opts)
         exec-args (:exec-args opts)
         inherited (:inherited opts)]
     (if (or exec-args inherited)
       (merge exec-args inherited m)
       m))))

;; Parsing

(defn- option-token?
  "Whether the argument is an option: -f or --foo. A number such as -5 is not,
  unless it is a key or an alias."
  [arg known-keys alias-keys]
  (and (string? arg)
       (starts? arg "-")
       (< 1 (count arg))
       (let [k (keyword (subs arg 1))]
         (or (contains? known-keys k)
             (contains? alias-keys k)
             (not (digit? (second-char arg)))))))

(defn- add-val [acc k collector v]
  (if collector (update acc k collector v) (assoc acc k v)))

(defn- close-open
  "Gives the open option the value true when the parse moved on to another."
  [acc open valued collector]
  (if (and open (not= open valued))
    (assoc acc open (if collector (collector (get acc open) true) true))
    acc))

(defn- track-implicit [implicit open valued]
  (if (and open (not= open valued)) (assoc implicit open true) implicit))

(defn- track-order [order k]
  (if (and k (not (some (fn [x] (= x k)) order))) (conj order k) order))

(defn- stamp [flags k lit] (if lit (assoc flags k lit) flags))

(defn- split-leading [args]
  (let [n (count (take-while (fn [t] (not (starts? t "-"))) args))]
    [(vec (take n args)) (drop n args)]))

(defn parse-opts*
  "Parses `args`, a seq of strings, into a map of the options with the values as
  they were typed. Nothing is coerced, defaulted or checked. Returns {:opts m
  :args [the arguments that are not options] :implicit :flags :order}, which
  coerce-opts and validate-opts take as their third argument.

  `opts` takes :coerce, :alias, :collect, :repeated-opts, :args->opts, :spec
  and :error-fn."
  [args opts]
  (let [popts (resolve-opts opts)
        error-fn (->error-fn (:spec popts) (:error-fn popts))
        coerce (:coerce popts)
        collect (:collect popts)
        repeated (:repeated-opts popts)
        aliases (or (:alias popts) (:aliases popts))
        spec-map (:spec-map popts)
        alias-keys (set (concat (keys aliases) (keep (fn [v] (get v :alias)) (vals spec-map))))
        known-keys (set (concat (keys spec-map) (vals aliases) (keys coerce)))
        bool-opt? (fn [k] (contains? #{:boolean :bool} (coerce-fn-of (get coerce k))))
        valued-letter? (fn [c]
                         (let [k (keyword c)
                               ck (or (get aliases k) k)]
                           (and (contains? coerce ck) (not (bool-opt? ck)))))
        ignored (or (:ignored-args popts) #{})
        a->o0 (:args->opts popts)
        [leading rest-args] (split-leading args)
        bind-leading? (and (seq a->o0) (seq leading) (not (contains? ignored (first leading))))]
    (if (and (seq leading) (not bind-leading?))
      ;; The first word is not an option, so there are no options. In dispatch
      ;; it is a command, and the caller routes it.
      {:opts {} :args (into leading rest-args) :implicit {} :flags {} :order []}
      (let [;; The leading arguments are bound to the keys of :args->opts, pairwise.
            [acc0 order0 left-over a->o last-bound]
            (if bind-leading?
              (loop [acc {}
                     order []
                     toks (seq leading)
                     ks (seq a->o0)
                     bound nil]
                (if (and toks ks)
                  (let [k (first ks)]
                    (recur (add-val acc k (collect-fn collect coerce k) (first toks))
                           (track-order order k)
                           (next toks)
                           (next ks)
                           k))
                  [acc order toks ks bound]))
              [{} [] nil (seq a->o0) nil])
            args rest-args
            out
            (if left-over
              ;; A leading argument that no key takes ends the options.
              {:acc acc0
               :open nil
               :valued nil
               :implicit {}
               :order order0
               :flags {}
               :rest (vec (concat left-over rest-args))}
              (loop [acc acc0
                     action nil
                     open last-bound
                     valued last-bound
                     args (seq args)
                     a->o a->o
                     implicit {}
                     order order0
                     flags {}]
                (if-not args
                  {:acc acc
                   :open open
                   :valued valued
                   :implicit implicit
                   :order order
                   :flags flags
                   :rest []}
                  (let [raw (first args)
                        arg (str raw)
                        collector (collect-fn collect coerce open)
                        bool? (bool-opt? open)
                        option? (option-token? arg known-keys alias-keys)]
                    (if (and option? (not= action :injected-bound-val))
                      (let [long? (starts? arg "--")]
                        (if (= arg "--")
                          {:acc acc
                           :open open
                           :valued valued
                           :implicit implicit
                           :order order
                           :flags flags
                           :rest (vec (next args))}
                          (let [opt-name (if long? (subs arg 2) (subs arg 1))
                                n (count opt-name)
                                attached (when (and (not long?) (< 1 n))
                                           (loop [i 0]
                                             (when (< i n)
                                               (let [c (subs opt-name i (+ i 1))]
                                                 (cond
                                                   (= c "-")
                                                     nil
                                                   (valued-letter? c)
                                                     {:flags (subs opt-name 0 i)
                                                      :letter c
                                                      :rest (let [r (subs opt-name (+ i 1))]
                                                              (if (starts? r "=") (subs r 1) r))}
                                                   :else
                                                     (recur (+ i 1)))))))
                                [name* opt-val]
                                (cond
                                  long?
                                    (string/split opt-name "=" 2)
                                  (and attached (= "" (:flags attached)) (seq (:rest attached)))
                                    [(:letter attached) (:rest attached)]
                                  :else
                                    [opt-name])
                                opt-kw (keyword name*)
                                alias-kw (when-not long? (get aliases opt-kw))
                                parsed (or alias-kw opt-kw)
                                literal (if long? (str "--" name*) arg)
                                composite?
                                (and (not long?) (< 2 (count arg)) (not= "-" (second-char arg)))]
                            (cond
                              ;; -ba x is -b true -a x
                              (and attached (seq (:flags attached)))
                                (recur acc
                                       :injected-attached-flags
                                       nil
                                       nil
                                       (concat (mapcat (fn [c] [(str "-" c) true])
                                                (seq (:flags attached)))
                                               [(str "-" (:letter attached) (:rest attached))]
                                               (next args))
                                       a->o
                                       implicit
                                       order
                                       flags)

                              ;; --foo=val or -fval: the value is a value, also when it starts with a hyphen
                              opt-val
                                (recur (close-open acc open valued collector)
                                       :injected-bound-val
                                       parsed
                                       nil
                                       (cons opt-val (rest args))
                                       a->o
                                       (track-implicit implicit open valued)
                                       (track-order order parsed)
                                       (stamp flags parsed literal))

                              :else
                                (let [next-args (next args)
                                      next-arg (first next-args)
                                      negated? (and (not (contains? known-keys parsed))
                                                    (starts? (name parsed) "no-"))]
                                  (if (or (option-token? (str next-arg) known-keys alias-keys)
                                          (empty? next-args)
                                          negated?)
                                    (if (and (not alias-kw) composite?)
                                      ;; -abc is -a true -b true -c true
                                      (let [cluster (name parsed)]
                                        (when (string/includes? cluster "-")
                                          (error-fn {:cause :cluster
                                                     :msg (str
                                                           "Interior hyphen in option cluster -"
                                                           cluster)
                                                     :option parsed}))
                                        (recur acc
                                               :injected-expanded-composite
                                               nil
                                               nil
                                               (concat (mapcat (fn [c] [(str "-" c) true])
                                                        (remove (fn [c] (= c "-")) (seq cluster)))
                                                       next-args)
                                               a->o
                                               implicit
                                               order
                                               flags))
                                      ;; --foo is --foo true, and --no-foo is --foo false
                                      (let [parsed
                                            (if negated? (keyword (subs (name parsed) 3)) parsed)]
                                        (recur (close-open acc open valued collector)
                                               :injected-implicit-bool
                                               parsed
                                               valued
                                               (cons (not negated?) next-args)
                                               a->o
                                               (track-implicit implicit open valued)
                                               (track-order order parsed)
                                               (stamp flags parsed literal))))
                                    (recur (close-open acc open valued collector)
                                           :found-opt-with-unparsed-val
                                           parsed
                                           nil
                                           next-args
                                           a->o
                                           (track-implicit implicit open valued)
                                           (track-order order parsed)
                                           (stamp flags parsed literal))))))))
                      ;; Not an option.
                      ;; A boolean takes only a value that the parse put there: true for
                      ;; --foo or -abc, and the value of --foo=val. A value other than
                      ;; true or false then fails to coerce.
                      (let [done?
                            (or (and bool? (not (boolean? raw)) (not= action :injected-bound-val))
                                (and (= valued open)
                                     (or (not collector) repeated (contains? ignored arg))))]
                        (if done?
                          (let [k (when-not (contains? ignored arg) (first a->o))]
                            (if k
                              (recur (add-val (close-open acc open valued collector)
                                              k
                                              (collect-fn collect coerce k)
                                              arg)
                                     :bound-positional
                                     k
                                     k
                                     (next args)
                                     (next a->o)
                                     (track-implicit implicit open valued)
                                     (track-order order k)
                                     flags)
                              {:acc acc
                               :open open
                               :valued valued
                               :implicit implicit
                               :order order
                               :flags flags
                               :rest (vec args)}))
                          (recur (add-val acc open collector arg)
                                 :added-opt-and-val
                                 open
                                 open
                                 (next args)
                                 a->o
                                 (if (boolean? raw) (assoc implicit open raw) implicit)
                                 order
                                 flags))))))))
            collector (collect-fn collect coerce (:open out))
            implicit (track-implicit (:implicit out) (:open out) (:valued out))]
        {:opts (close-open (:acc out) (:open out) (:valued out) collector)
         :args (:rest out)
         :implicit implicit
         :flags (:flags out)
         :order (:order out)}))))

(defn- user-supplied-keys [m] (set (keys m)))

(defn- parse-args*
  "parse-args, with what dispatch needs: the keys that were typed."
  [args opts]
  (let [opts (resolve-opts opts)
        parsed (parse-opts* args opts)
        ctx (dissoc parsed :opts)
        coerced (coerce-opts (:opts parsed) (assoc opts :auto-coerce true) ctx)
        supplied (user-supplied-keys coerced)
        defaulted (apply-defaults coerced opts)
        validated (validate-opts defaulted opts ctx)]
    {:opts validated :args (:args parsed) :supplied supplied}))

(defn parse-args
  "Parses `args`, a seq of strings, and returns {:opts {...} :args [...]}: the
  options, and the arguments that are not options (:args is missing when there
  are none).

  `opts` takes :coerce (a map of option to :boolean, :int, :long, :double,
  :number, :symbol, :keyword, :string, :edn, :auto or a function, which a
  collection can wrap: {:ids []} collects the values), :alias (short name to
  long name), :spec (a map or a vector of pairs of option to {:coerce :alias
  :default :desc :ref :require :validate :enum :collect :inherit}), :restrict,
  :restrict-args, :require, :validate, :exec-args, :repeated-opts,
  :args->opts (the keys that the leading arguments are bound to) and
  :error-fn (it gets {:cause :msg :option ...} and should exit or throw; the
  default throws). A value that looks like a number, a boolean, nil or a
  keyword is read as one, unless the option has a :coerce."
  ([args] (parse-args args {}))
  ([args opts]
   (let [r (parse-args* args opts)]
     (cond-> {:opts (:opts r)}
       (seq (:args r)) (assoc :args (:args r))))))

(defn parse-opts
  "Like parse-args, and returns only the options."
  ([args] (parse-opts args {}))
  ([args opts] (:opts (parse-args args opts))))

;; Printing

(defn- strip-escapes
  "The text without ANSI escape sequences."
  [s]
  (if-not (string/includes? s "\u001b")
    s
    (loop [cs (seq s)
           out []]
      (if-not cs
        (string/join "" out)
        (if (= (first cs) "\u001b")
          (let [more (next cs)]
            (if (and more (= (first more) "["))
              (recur (next (drop-while
                            (fn [c]
                              (not
                               (string/includes?
                                "@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"
                                c)))
                            (next more)))
                     out)
              (recur more out)))
          (recur (next cs) (conj out (first cs))))))))

(defn- str-width [s] (string/display-width (strip-escapes (str s))))

(defn- pad [len s] (str s (string/join "" (repeat (- len (str-width s)) " "))))

(defn- pad-cells [rows]
  (let [widths (reduce (fn [ws row] (vec (map max (map str-width row) ws)))
                       (vec (repeat (count (first rows)) 0))
                       rows)]
    (map (fn [row] (map pad widths row)) rows)))

(defn default-width-fn
  "The width of the terminal, or nil: the columns of standard output, else $COLUMNS."
  [cfg]
  (or (os/columns 1)
      (when-let [c (getenv "COLUMNS")] (parse-long c))))

(defn- word-wrap
  "`s` cut at spaces to lines of at most `width` columns. A line end in `s`
  stays. A word that is too long stays on a line of its own."
  [width s]
  (string/join
   "\n"
   (mapcat (fn [line]
             (if (<= (str-width line) width)
               [line]
               (reduce (fn [lines word]
                         (let [cur (peek lines)]
                           (cond
                             (or (nil? cur) (= "" cur))
                               (conj (pop lines) word)
                             (<= (+ (str-width cur) 1 (str-width word)) width)
                               (conj (pop lines) (str cur " " word))
                             :else
                               (conj lines word))))
                       [""]
                       (string/split line " "))))
    (string/split-lines (str s)))))

(defn- wrap-last-column [rows indent divider max-width]
  (let [cols (count (first rows))]
    (if (zero? cols)
      rows
      (let [last-idx (- cols 1)
            fixed (reduce (fn [ws row] (vec (map max ws (map str-width (take last-idx row)))))
                          (vec (repeat last-idx 0))
                          rows)
            start (+ indent (reduce + 0 fixed) (* last-idx (count divider)))
            avail (max 10 (- max-width start))]
        (mapv (fn [row]
                (let [v (vec row)]
                  (assoc v last-idx (word-wrap avail (nth v last-idx)))))
              rows)))))

(defn- expand-multiline-cells [rows]
  (if (empty? rows)
    []
    (let [cols (count (first rows))]
      (mapcat (fn [row]
                (let [row-lines (mapv (fn [c]
                                        (let [ls (string/split-lines (str c))]
                                          (if (empty? ls) [""] ls)))
                                      row)
                      max-lines (reduce max (map count row-lines))]
                  (map (fn [i] (map (fn [c] (get (nth row-lines c) i "")) (range cols)))
                       (range max-lines))))
       rows))))

(defn format-table
  "Formats `rows` (vectors of strings) into a table, a string. `cfg` takes :rows,
  :indent (default 2), :divider (default \" \"), :wrap (default true: the
  last column is wrapped to the width of the terminal) and :max-width-fn."
  [{:keys [rows indent divider wrap max-width-fn]
    :or {indent 2 divider " " wrap true max-width-fn default-width-fn}
    :as cfg}]
  (let [rows (if (and wrap (seq rows))
               (wrap-last-column rows indent divider (or (max-width-fn cfg) 80))
               rows)
        rows (pad-cells (expand-multiline-cells rows))]
    (string/join "\n"
                 (map (fn [row]
                        (string/trimr (str (string/join "" (repeat indent " "))
                                           (string/join divider row))))
                      rows))))

(defn- spec-entries
  "The spec as pairs, in the order `order` gives, else the order of the spec."
  [spec order]
  (cond
    order
      (let [m (->spec-map spec)] (map (fn [k] [k (get m k)]) order))
    (map? spec)
      (map (fn [e] [(key e) (val e)]) spec)
    :else
      spec))

(defn- choices-note [v]
  (when-let [cs (or (:enum v) (when (set? (:validate v)) (sort-set-values (:validate v))))]
    (str "(one of: " (render-choices cs) ")")))

(defn- join-desc [& parts] (string/join " " (remove string/blank? parts)))

(defn- opts->help-rows [{:keys [spec order required]}]
  (let [entries (remove (fn [e] (get (second e) :no-doc)) (spec-entries spec order))
        required (set required)
        short (fn [e] (let [a (get (second e) :alias)] (if a (str "-" (kw->str a) ", ") "")))
        sw (reduce max 0 (map (fn [e] (count (short e))) entries))]
    (mapv (fn [e]
            (let [k (first e)
                  v (second e)
                  sh (short e)
                  dflt (or (get v :default-desc)
                           (when (some? (get v :default)) (str (get v :default))))
                  note (cond
                         (or (get v :require) (contains? required k))
                           "(required)"
                         dflt
                           (str "(default: " dflt ")"))
                  inv (str sh
                           (string/join "" (repeat (- sw (count sh)) " "))
                           "--"
                           (when (get v :negatable) "[no-]")
                           (kw->str k)
                           (when (get v :ref) (str " " (get v :ref))))]
              [inv (join-desc (get v :desc) (choices-note v) note)]))
          entries)))

(defn format-opts
  "Formats the options of `:spec` into a help text. `cfg` takes :spec, :order (the
  keys, in the order to show), :indent, :wrap and :max-width-fn."
  [{:keys [indent wrap max-width-fn]
    :or {indent 2 wrap true max-width-fn default-width-fn}
    :as cfg}]
  (format-table {:rows (opts->help-rows cfg)
                 :indent indent
                 :divider "  "
                 :wrap wrap
                 :max-width-fn max-width-fn}))

;; Commands. A table is a vector of entries {:cmds ["sub" "cmd"] :fn f ...}. A
;; tree is a map with :cmd, a map (or a vector of pairs) of command name to
;; node. A node takes the options of parse-args, :fn or :exec-fn, :doc,
;; :epilog, :cmd-aliases, :cmd-order, :no-doc and :order.

(defn- cmd-name [x] (if (keyword? x) (name x) (str x)))

(defn- deep-merge [a b]
  (reduce (fn [acc k]
            (assoc acc
                   k
                   (let [v (get acc k)
                         w (get b k)]
                     (if (and (map? v) (map? w)) (deep-merge v w) w))))
          a
          (keys b)))

(defn- normalize-node
  "The node with command names as strings, and the order of the commands in :cmd-order."
  [node]
  (when (:cmds node)
    (throw (ex-info "A tree node has :cmds: put the commands under :cmd, or give a table"
                    {:node node})))
  (if-let [c (:cmd node)]
    (let [pairs (if (vector? c) c (map (fn [e] [(key e) (val e)]) c))
          names (mapv (fn [p] (cmd-name (first p))) pairs)
          children (into {}
                         (map (fn [p] [(cmd-name (first p)) (normalize-node (second p))]) pairs))]
      (assoc node
             :cmd children
             :cmd-order (or (:cmd-order node) (vec (distinct names)))))
    node))

(defn- add-entry [tree cmds cfg]
  (if (empty? cmds)
    (merge tree cfg)
    (let [head (first cmds)]
      (-> tree
          (assoc-in [:cmd head] (add-entry (get-in tree [:cmd head] {}) (rest cmds) cfg))
          (update :cmd-order
                  (fn [order]
                    (if (some (fn [x] (= x head)) order) order (conj (or order []) head))))))))

(defn table->tree
  "Turns a table of entries into a tree. A tree is normalized and returned."
  [table]
  (if (map? table)
    (normalize-node table)
    (normalize-node
     (reduce (fn [tree entry]
               (add-entry tree (mapv cmd-name (:cmds entry)) (dissoc entry :cmds)))
             {}
             table))))

(defn- cmd-children
  "The pairs of command name and node to show: not :no-doc, in order."
  [node]
  (let [m (:cmd node)
        order (or (:cmd-order node) (keys m))]
    (remove (fn [p] (get (second p) :no-doc))
            (keep (fn [k] (when-let [child (get m k)] [k child])) order))))

(defn- cmd-aliases
  "A map of alias to command name for the children of `node`."
  [node]
  (reduce
   (fn [acc p]
     (reduce (fn [a al] (assoc a (cmd-name al) (first p))) acc (get (second p) :cmd-aliases)))
   {}
   (:cmd node)))

(defn- inherited-entries
  "The entries of `spec` that go to the commands below: those with :inherit,
  and those that the :inherit of the dispatch options names (true: all)."
  [spec inherit-opt]
  (let [m (->spec-map spec)]
    (if (true? inherit-opt)
      m
      (merge (into {} (filter (fn [e] (and (map? (val e)) (:inherit (val e)))) m))
             (when (coll? inherit-opt) (select-keys m (set inherit-opt)))))))

;; Help

(defn- doc-str [s] (if (vector? s) (string/join "\n" s) s))
(defn- help-first-line [s] (when-let [s (doc-str s)] (first (string/split-lines s))))

(defn- help-description [s]
  (when-let [s (doc-str s)]
    (let [ls (->> (string/split-lines s)
                  (map string/triml)
                  (drop-while string/blank?)
                  reverse
                  (drop-while string/blank?)
                  reverse)]
      (when (seq ls) (string/join "\n" ls)))))

(defn- decorate-label [raw required? variadic?]
  (let [angled (if (or (starts? raw "<") (starts? raw "[")) raw (str "<" raw ">"))
        dots (if variadic? (str angled "...") angled)]
    (if (or required? (starts? dots "[")) dots (str "[" dots "]"))))

(defn- args->opts-labels [args->opts spec-map req-keys]
  (when (seq args->opts)
    (let [label (fn [k variadic?]
                  (decorate-label (or (get (get spec-map k) :ref) (kw->str k))
                                  (if req-keys (contains? req-keys k) true)
                                  variadic?))]
      (loop [s (seq (take 64 args->opts))
             acc []
             prev nil]
        (if-not s
          acc
          (let [k (first s)]
            (if (= k prev)
              (recur (next s) (conj (pop acc) (label prev true)) k)
              (recur (next s) (conj acc (label k false)) k))))))))

(defn- help-usage-line [prog node any-options?]
  (str "Usage:"
       (when prog (str " " prog))
       (when any-options? " [options]")
       (cond
         (seq (:cmd node))
           " <command>"
         (or (:fn node) (:exec-fn node))
           (let [spec-map (->spec-map (:spec node))
                 req (set (concat (:require node)
                                  (keep (fn [e] (when (get (val e) :require) (key e))) spec-map)))]
             (when-let [labels (args->opts-labels (:args->opts node) spec-map req)]
               (str " " (string/join " " labels))))
         :else
           "")))

(defn- help-commands-table [node]
  (mapv (fn [p] [(str (first p)) (or (help-first-line (:doc (second p))) "")])
        (cmd-children node)))

(defn- visible-spec? [spec]
  (boolean (some (fn [e] (not (get (val e) :no-doc))) (->spec-map spec))))

(defn- prog-cmd [prog path]
  (let [p (if (seq prog) (cons prog path) path)]
    (when (seq p) (string/join " " p))))

(defn- node-at [tree path]
  (reduce (fn [n k] (get-in n [:cmd k])) tree path))

(defn- command-help-context [tree cmds prog inherit global-spec]
  (let [here (set (keys (->spec-map (:spec (node-at tree cmds)))))
        ancestors (for [i (range (count cmds))
                        :let [pre (subvec cmds 0 i)
                              spec (->spec-map (:spec (node-at tree pre)))
                              inh (inherited-entries spec inherit)]]
                    {:pre pre :inh inh :own (apply dissoc spec (keys inh))})
        inherited (reduce merge (->spec-map global-spec) (map :inh ancestors))
        parents (for [{:keys [pre own]} ancestors
                      :let [own (apply dissoc own here)]
                      :when (seq own)]
                  {:prog (prog-cmd prog pre) :name (if (seq pre) (peek pre) "global")})]
    {:node (node-at tree cmds)
     :prog (prog-cmd prog cmds)
     :inherited inherited
     :parents (vec parents)}))

(defn- render-help [node {:keys [prog inherited parents]}]
  (let [spec (:spec node)
        spec-map (->spec-map spec)
        order (:order node)
        arg-keys (set (take 64 (filter (fn [k] (contains? spec-map k)) (:args->opts node))))
        opt-spec (remove (fn [e] (contains? arg-keys (first e))) (spec-entries spec order))
        arg-rows
        (mapv (fn [k] [(decorate-label (or (get (get spec-map k) :ref) (kw->str k)) true false)
                       (join-desc (get (get spec-map k) :desc) (choices-note (get spec-map k)))])
              (remove (fn [k] (get (get spec-map k) :no-doc))
                      (distinct (filter (fn [k] (contains? arg-keys k))
                                        (take 64 (:args->opts node))))))
        inherited (apply dissoc inherited (keys spec-map))
        desc (help-description (:doc node))
        cmds (help-commands-table node)
        aliases (map cmd-name (:cmd-aliases node))
        opt-spec-map (into {} opt-spec)
        sections
        (cond-> [(help-usage-line prog
                                  node
                                  (or (visible-spec? opt-spec-map) (visible-spec? inherited)))]
          desc (conj desc)
          (seq aliases) (conj (str "Aliases: " (string/join ", " aliases)))
          (seq cmds) (conj (str "Commands:\n" (format-table {:rows cmds :indent 2 :divider "  "})))
          (seq arg-rows) (conj (str "Arguments:\n"
                                    (format-table {:rows arg-rows :indent 2 :divider "  "})))
          (visible-spec? opt-spec-map) (conj (str "Options:\n"
                                                  (format-opts {:spec (vec opt-spec)
                                                                :required (:require node)})))
          (visible-spec? inherited) (conj (str "Inherited options:\n"
                                               (format-opts {:spec inherited})))
          (seq cmds) (conj (str "Run \""
                                (when prog (str prog " "))
                                "<command> --help\" for more information on a command."))
          (seq parents) (conj (string/join "\n"
                                           (for [p parents]
                                             (str "Run \""
                                                  (when (:prog p) (str (:prog p) " "))
                                                  "--help\" for "
                                                  (:name p)
                                                  " options."))))
          (:epilog node) (conj (string/trim (doc-str (:epilog node)))))]
    (string/join "\n\n" sections)))

(defn format-command-help
  "The text of `--help` for the command at the path `:cmds` of a table or a tree:
  usage, description, commands, arguments, options and the options of the
  commands above (:inherit). `cfg` takes :table, :cmds (default []), :prog,
  :inherit and :spec (the options of every level)."
  [{:keys [table cmds prog inherit spec] :or {cmds []}}]
  (let [tree (table->tree table)
        ctx (command-help-context tree (vec cmds) prog inherit spec)]
    (render-help (:node ctx) ctx)))

(defn format-command-error
  "A short message for an error of dispatch: for an unknown or missing command,
  the message and the commands, and for an error of an option, the message and
  the usage. It takes the map that dispatch gives to the :error-fn."
  [{:keys [cause dispatch wrong-input msg prog inherit tree] :as data}]
  (let [tree (table->tree tree)
        path (vec (or dispatch []))
        ctx-at (fn [p] (command-help-context tree (vec p) prog inherit (:global-spec data)))
        p (prog-cmd prog path)
        hint (str "Run \"" (when p (str p " ")) "--help\" for more information.")
        usage (fn [pp]
                (let [ctx (ctx-at pp)]
                  (help-usage-line (:prog ctx)
                                   (:node ctx)
                                   (or (seq (:spec (:node ctx))) (seq (:inherited ctx))))))]
    (if (or (= :no-match cause) (= :input-exhausted cause))
      (let [cmds (help-commands-table (:node (ctx-at path)))
            message (or msg
                        (if (= cause :no-match)
                          (str "Unknown command: " wrong-input)
                          "No command given."))]
        (string/join "\n"
                     (concat [message ""]
                             (when (seq cmds)
                               [(str "Commands:\n"
                                     (format-table {:rows cmds :indent 2 :divider "  "})) ""])
                             [hint])))
      (string/join "\n" [(str "Error: " msg) "" (usage path) "" hint]))))

;; Dispatch

(defn- has-parse-opts? [m]
  (some (fn [k] (contains? m k))
        [:spec :coerce :require :restrict :restrict-args :validate :args->opts :exec-args]))

(defn- thread-context
  "Adds the :prog, :inherit and :spec of the dispatch options to the data of an
  error or of help, so that an :error-fn can print help."
  [data {:keys [prog inherit spec]}]
  (cond-> data
    prog (assoc :prog prog)
    inherit (assoc :inherit inherit)
    spec (assoc :global-spec spec)))

(defn- dispatch-walk
  "Goes down the tree with the arguments. Gives the node that runs, with the
  options and the arguments, or an :error."
  [tree args opts]
  (loop [cmds []
         all-opts {}
         user-opts {}
         args args
         node tree
         inherited {}]
    (let [inherit-opt (:inherit opts)
          prog (:prog opts)
          help? (:help-on opts)
          should-parse? (or (has-parse-opts? node)
                            (seq inherited)
                            (and (first args) (starts? (first args) "-")))
          popts (deep-merge opts node)
          popts (if (seq inherited)
                  (assoc popts
                         :spec
                         (deep-merge (deep-merge (->spec-map (:spec opts)) inherited)
                                     (->spec-map (:spec node))))
                  popts)
          user-error-fn (:error-fn popts)
          stash (:error-stash opts)
          popts (assoc popts
                       :error-fn
                       (fn [data]
                         (let [data (thread-context
                                     (assoc data :dispatch cmds :tree tree)
                                     {:prog prog :inherit inherit-opt :spec (:spec opts)})
                               fire (fn []
                                      (if user-error-fn
                                        (user-error-fn data)
                                        (throw (ex-info (:msg data) data))))]
                           (if stash (swap! stash conj fire) (fire)))))
          aliases (cmd-aliases node)
          r (if should-parse?
              (parse-args* args
                           (assoc popts
                                  :dispatch-tree true
                                  :inherited user-opts
                                  :ignored-args (into (set (keys (:cmd node))) (keys aliases))))
              {:args (vec args) :opts {} :supplied #{}})
          rest-args (:args r)
          arg (get aliases (first rest-args) (first rest-args))
          opts* (:opts r)
          user-opts (merge user-opts (select-keys opts* (:supplied r)))
          all-opts (merge all-opts opts*)]
      (cond
        (and help? (or (:help opts*) (:h opts*)))
          {:error :help :dispatch cmds :opts all-opts}

        (get (:cmd node) arg)
          (recur (conj cmds arg)
                 all-opts
                 user-opts
                 (vec (rest rest-args))
                 (get (:cmd node) arg)
                 (merge inherited (inherited-entries (:spec node) inherit-opt)))

        (or (:fn node) (:exec-fn node))
          {:node node
           :dispatch cmds
           :opts all-opts
           :args rest-args
           :supplied (set (keys user-opts))}

        arg
          {:error :no-match
           :wrong-input arg
           :available-commands (mapv first (cmd-children node))
           :dispatch cmds
           :opts all-opts}

        :else
          {:error :input-exhausted
           :available-commands (mapv first (cmd-children node))
           :dispatch cmds
           :opts all-opts}))))

(defn- dispatch-tree [tree args opts]
  (let [stash (when (:help-on opts) (atom []))
        opts (cond-> opts stash (assoc :error-stash stash))
        res (dispatch-walk tree args opts)
        error (:error res)
        error-fn (or (:error-fn opts) (fn [data] (throw (ex-info (:msg data) data))))]
    (cond
      (= :help error)
        ((:help-fn opts)
         (thread-context {:dispatch (:dispatch res) :opts (:opts res) :tree tree}
                         (assoc opts :spec (:spec opts))))

      (and stash (seq (deref stash)))
        ((first (deref stash)))

      (or (= :no-match error) (= :input-exhausted error))
        (error-fn (thread-context
                   {:type :org.babashka/cli
                    :cause error
                    :msg (if (= error :no-match)
                           (str "Unknown command: " (:wrong-input res))
                           "No command given.")
                    :all-commands (:available-commands res)
                    :tree tree
                    :wrong-input (:wrong-input res)
                    :opts (:opts res)
                    :dispatch (:dispatch res)}
                   opts))

      :else
        (let [node (:node res)
              result {:dispatch (:dispatch res)
                      :opts (:opts res)
                      :args (:args res)
                      :supplied (:supplied res)}]
          (if (:exec-fn node)
            ((:exec-fn node) (:opts res))
            ((:fn node) result))))))

(defn- node-with-help
  "Gives a node the option --help (and -h, when that is free)."
  [{:keys [spec order] :as node}]
  (let [as-map (->spec-map spec)
        h-free? (and (not (contains? as-map :h))
                     (not (some (fn [e] (and (map? (val e)) (= :h (:alias (val e))))) as-map)))
        default (cond-> {:coerce :boolean :desc "Show this help"}
                  h-free? (assoc :alias :h))]
    (assoc node
           :spec (update as-map :help (fn [v] (merge default v)))
           :order (if order
                    (vec order)
                    (let [ks (vec (if (sequential? spec) (map first spec) (keys as-map)))]
                      (if (some (fn [k] (= k :help)) ks) ks (conj ks :help)))))))

(defn- inject-help [node]
  (let [n (node-with-help node)]
    (if (:cmd n)
      (assoc n :cmd (reduce (fn [acc e] (assoc acc (key e) (inject-help (val e)))) {} (:cmd n)))
      n)))

(defn- print-command-help [{:keys [tree dispatch prog inherit] :as data}]
  (println (format-command-help {:table tree
                                 :cmds (or dispatch [])
                                 :prog prog
                                 :inherit inherit
                                 :spec (:global-spec data)})))

(defn dispatch
  "Dispatches on the commands in `args`, and calls the :fn of the entry that
  matches the longest. `table` is a vector of entries,

    [{:cmds [\"remote\" \"add\"] :fn add :args->opts [:name :url] :spec {...}}
     {:cmds [\"copy\"] :fn copy :cmd-aliases [\"cp\"]}
     {:cmds [] :fn help}]

  or a tree, {:spec {...} :cmd {\"remote\" {:cmd {\"add\" {:fn add}}}}}. An
  entry takes the options of parse-args, :doc, :epilog, :cmd-aliases, :no-doc,
  :order and :inherit (an option with :inherit true is also accepted in the
  commands below). The options in front of a command are read with the spec
  of the level above it.

  The :fn gets {:dispatch [the commands] :opts {...} :args [...] :supplied
  #{the options that were typed}}. :exec-fn gets only the options.

  `opts` takes the options of parse-args for every level, :prog (the name that
  help shows), :inherit, :error-fn (for an unknown command or an error of an
  option; it should exit or throw, and the default throws), :help true
  (--help and -h print help and return; an error prints a message to standard
  error and calls the :exit-fn, which has {:exit 1 :cause ...} and defaults to
  `exit`), :help-fn."
  ([table args] (dispatch table args {}))
  ([table args opts]
   (let [tree (cond-> (table->tree table) (:help opts) inject-help)
         exit-fn (or (:exit-fn opts) (fn [m] (exit (:exit m))))]
     (if (:help opts)
       (dispatch-tree tree
                      args
                      (assoc opts
                             :help-on true
                             :error-fn (or (:error-fn opts)
                                           (fn [data]
                                             (eprintln (format-command-error data))
                                             (exit-fn {:exit 1
                                                       :cause (:cause data)
                                                       :dispatch (:dispatch data)
                                                       :data data})))
                             :help-fn (or (:help-fn opts) print-command-help)))
       (dispatch-tree tree args opts)))))
