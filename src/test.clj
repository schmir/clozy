; This file is a derivative of clojure.test, Copyright (c) Rich Hickey. It is
; distributed under the Eclipse Public License 1.0. See
; THIRD-PARTY-NOTICES.md for the license text.
(ns clojure.test)

; The parts of clojure.test that the clojure.core test suite uses. clozy has
; no vars and no *ns*, so deftest registers each test with the name of its
; namespace, which the macro gets from the compiler. A macro sees only the core
; library, not the functions of this file, so the macros do their work
; themselves and expand to calls of the public functions below.

(def- tests (atom []))
(def- fixtures (atom {}))
; The counts of the tests that run now, or nil outside of run-tests.
(def- counters (atom nil))
; The arguments of the testing forms around the current assertion, innermost first.
(def- contexts (atom ()))
(def- current-test (atom nil))

(defn testing-contexts-str []
  (string/join " " (reverse @contexts)))

(defn push-context! [s]
  (swap! contexts conj s))

(defn pop-context! []
  (swap! contexts rest))

(defn inc-report-counter [k]
  (when @counters
    (swap! counters update k (fnil inc 0))))

(defn- print-problem [label m]
  (println)
  (println (str label " in (" (or @current-test "") ")"))
  (when (seq @contexts) (println (testing-contexts-str)))
  (when (:message m) (println (:message m)))
  (println "expected:" (pr-str (:expected m)))
  (println "  actual:" (pr-str (:actual m))))

; A map with :type :pass, :fail or :error, and :message, :expected and :actual.
(defn do-report [m]
  (case (:type m)
    :pass (inc-report-counter :pass)
    :fail (do (inc-report-counter :fail) (print-problem "FAIL" m))
    :error (do (inc-report-counter :error) (print-problem "ERROR" m))
    nil)
  nil)

(defn report [m]
  (do-report m))

(defn register-test! [ns test-name f]
  (swap! tests conj {:ns ns :name test-name :fn f}))

(defn set-fixtures! [ns kind fs]
  (swap! fixtures assoc-in [ns kind] fs))

(defn compose-fixtures [f1 f2]
  (fn [g] (f1 (fn [] (f2 g)))))

(defn join-fixtures [fs]
  (reduce compose-fixtures (fn [g] (g)) fs))

; Define a function of no arguments that runs the body, and register it as a
; test of the namespace where deftest is used.
(defmacro deftest [test-name & body]
  `(do (defn ~test-name [] ~@body nil)
       (register-test! ~(%compiler "ns" "") '~test-name ~test-name)))

; Check that form is true, report the result, and give the value of form.
; (thrown? body...) checks that the body throws. Any thrown value counts,
; because clozy has no classes: a class as the first argument is ignored. A
; call of a function, such as (= a b), reports its evaluated arguments, as
; in Clojure: actual: (not (= 1 2)).
(defmacro is
  ([form] `(is ~form nil))
  ([form msg]
   (let [head (when (seq? form) (first form))
         ; thrown?, t/thrown? or p/thrown?
         thrown? (and (symbol? head) (= (name head) "thrown?"))
         function? (and (symbol? head)
                        (%compiler "resolve" (str head))
                        (not (%compiler "macro" (str head))))]
     (cond
       thrown?
         (let [body (rest form)
               body (if (and (next body) (symbol? (first body))) (rest body) body)]
           `(try
              (do ~@body)
              (do-report {:type :fail :message ~msg :expected '~form :actual nil})
              nil
              (catch e#
                (do-report {:type :pass :message ~msg :expected '~form :actual e#})
                e#)))

       function?
         `(try
            (let [args# (list ~@(rest form))
                  result# (apply ~head args#)]
              (if result#
                (do-report
                 {:type :pass :message ~msg :expected '~form :actual (cons '~head args#)})
                (do-report {:type :fail
                            :message ~msg
                            :expected '~form
                            :actual (list '~'not (cons '~head args#))}))
              result#)
            (catch e#
              (do-report {:type :error :message ~msg :expected '~form :actual e#})
              nil))

       :else
         `(try
            (let [result# ~form]
              (if result#
                (do-report {:type :pass :message ~msg :expected '~form :actual result#})
                (do-report {:type :fail :message ~msg :expected '~form :actual result#}))
              result#)
            (catch e#
              (do-report {:type :error :message ~msg :expected '~form :actual e#})
              nil))))))

; (are [x y] (= x y) 1 1 2 2) is (do (is (= 1 1)) (is (= 2 2))). The symbols of
; argv are replaced everywhere in expr, as clojure.template does.
(defmacro are [argv expr & args]
  (let [n (count argv)
        walk (fn walk [smap f]
               (cond
                 (symbol? f)
                   (get smap f f)
                 (seq? f)
                   (apply list (map (fn [x] (walk smap x)) f))
                 (vector? f)
                   (mapv (fn [x] (walk smap x)) f)
                 (map? f)
                   (into {} (map (fn [[k v]] [(walk smap k) (walk smap v)]) f))
                 (set? f)
                   (set (map (fn [x] (walk smap x)) f))
                 :else
                   f))]
    (if (or (and (zero? n) (empty? args))
            (and (pos? n) (zero? (rem (count args) n))))
      (cons 'do
            (map (fn [vals] (list 'clojure.test/is (walk (zipmap argv vals) expr)))
                 (partition n args)))
      (throw (ex-info "The number of args doesn't match are's argv." {:argv argv})))))

(defmacro testing [s & body]
  `(do (push-context! ~s)
       (try ~@body (finally (pop-context!)))))

; (use-fixtures :once f...) or (use-fixtures :each f...) for the tests of the
; namespace where it is used. A fixture is a function of the function that runs
; the tests.
(defmacro use-fixtures [kind & fs]
  `(set-fixtures! ~(%compiler "ns" "") ~kind [~@fs]))

(defn- run-test [t]
  (reset! current-test (:name t))
  (inc-report-counter :test)
  (try
    ((:fn t))
    (catch e
      (do-report {:type :error
                  :message "Uncaught exception, not in assertion."
                  :expected nil
                  :actual e})))
  (reset! contexts ())
  (reset! current-test nil))

; Run the tests of the namespaces, which are symbols or strings. Print a
; summary, and give the counts as a map.
(defn run-namespaces [namespaces]
  (reset! counters {:test 0 :pass 0 :fail 0 :error 0})
  (doseq [ns (map str namespaces)]
    (println)
    (println "Testing" ns)
    (let [ts (filter (fn [t] (= ns (:ns t))) @tests)
          once (join-fixtures (get-in @fixtures [ns :once]))
          each (join-fixtures (get-in @fixtures [ns :each]))]
      (try
        (once (fn [] (doseq [t ts] (each (fn [] (run-test t))))))
        (catch e
          (do-report {:type :error
                      :message "Uncaught exception in a fixture."
                      :expected nil
                      :actual e})))))
  (let [c @counters]
    (reset! counters nil)
    (println)
    (println "Ran" (:test c) "tests containing" (+ (:pass c) (:fail c) (:error c)) "assertions.")
    (println (:fail c) "failures," (:error c) "errors.")
    (assoc c :type :summary)))

; Without arguments, run the tests of the namespace where run-tests is used.
(defmacro run-tests [& namespaces]
  (if (seq namespaces)
    `(run-namespaces [~@namespaces])
    `(run-namespaces [~(%compiler "ns" "")])))

; Run the tests of all namespaces, in the order in which they were defined.
(defn run-all-tests []
  (run-namespaces (distinct (map :ns @tests))))

(defn successful? [summary]
  (and (zero? (get summary :fail 0))
       (zero? (get summary :error 0))))
