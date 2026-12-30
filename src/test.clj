; This file is a derivative of clojure.test, Copyright (c) Rich Hickey. It is
; distributed under the Eclipse Public License 1.0. See
; THIRD-PARTY-NOTICES.md for the license text.
(ns clojure.test
  (:require [clojure.string :as str]))

; The parts of clojure.test that the clojure.core test suite uses. clozy has
; no vars and no *ns*, so deftest registers each test with the name of its
; namespace, which the macro gets from the compiler. The macros of this file do
; their work themselves and expand to calls of the public functions below, so
; that a program that uses them has the functions at run time.

(def- tests (atom []))
(def- fixtures (atom {}))
; The counts of the tests that run now, or nil outside of run-tests.
(def- counters (atom nil))
; The arguments of the testing forms around the current assertion, innermost first.
(def- contexts (atom ()))
(def- current-test (atom nil))

(defn testing-contexts-str []
  (str/join " " (reverse @contexts)))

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

; Handle a report map. The :type of the map picks the method. Add methods with
; defmethod to change the output.
(defmulti report :type)

(defmethod report :default [m] nil)

(defmethod report :pass
  [m]
  (inc-report-counter :pass))

(defmethod report :fail
  [m]
  (inc-report-counter :fail)
  (print-problem "FAIL" m))

(defmethod report :error
  [m]
  (inc-report-counter :error)
  (print-problem "ERROR" m))

(defmethod report :begin-test-ns
  [m]
  (println)
  (println "Testing" (:ns m)))

(defmethod report :summary
  [m]
  (println)
  (println "Ran" (:test m) "tests containing" (+ (:pass m) (:fail m) (:error m)) "assertions.")
  (println (:fail m) "failures," (:error m) "errors."))

; A map with :type :pass, :fail or :error, and :message, :expected and :actual.
(defn do-report [m]
  (report m)
  nil)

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

; Like deftest. There are no private vars, so the test is public.
(defmacro deftest- [test-name & body]
  `(do (defn ~test-name [] ~@body nil)
       (register-test! ~(%compiler "ns" "") '~test-name ~test-name)))

; (with-test (defn f ...) (is ...)) defines f and registers a test of f that
; runs the body. The test has the name of the definition.
(defmacro with-test [definition & body]
  `(do ~definition
       (register-test! ~(%compiler "ns" "") '~(second definition) (fn [] ~@body nil))))

; Check that form is true, report the result, and give the value of form.
; (thrown? body...) checks that the body throws. Any thrown value counts,
; because clozy has no classes: a class as the first argument is ignored.
; (thrown-with-msg? re body...) also checks that re matches the message of
; the thrown value (see ex-message). A
; call of a function, such as (= a b), reports its evaluated arguments, as
; in Clojure: actual: (not (= 1 2)).
(defmacro is
  ([form] `(is ~form nil))
  ([form msg]
   (let [head (when (seq? form) (first form))
         ; thrown?, t/thrown? or p/thrown?
         thrown? (and (symbol? head) (= (name head) "thrown?"))
         thrown-msg? (and (symbol? head) (= (name head) "thrown-with-msg?"))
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

       thrown-msg?
         (let [body (rest form)
               ; an optional class comes first, then the pattern
               body (if (and (next body) (symbol? (first body))) (rest body) body)
               re (first body)
               body (rest body)]
           `(try
              (do ~@body)
              (do-report {:type :fail :message ~msg :expected '~form :actual nil})
              nil
              (catch e#
                (let [m# (ex-message e#)]
                  (if (and (string? m#) (re-find ~re m#))
                    (do-report {:type :pass :message ~msg :expected '~form :actual e#})
                    (do-report {:type :fail :message ~msg :expected '~form :actual e#})))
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
  (report {:type :begin-test-var :var (:fn t)})
  (try
    ((:fn t))
    (catch e
      (do-report {:type :error
                  :message "Uncaught exception, not in assertion."
                  :expected nil
                  :actual e})))
  (report {:type :end-test-var :var (:fn t)})
  (reset! contexts ())
  (reset! current-test nil))

; Run the tests ts of the namespace ns with its fixtures.
(defn- run-ns-tests [ns ts]
  (let [once (join-fixtures (get-in @fixtures [ns :once]))
        each (join-fixtures (get-in @fixtures [ns :each]))]
    (try
      (once (fn [] (doseq [t ts] (each (fn [] (run-test t))))))
      (catch e
        (do-report {:type :error
                    :message "Uncaught exception in a fixture."
                    :expected nil
                    :actual e})))))

; Print the summary of the run that is going, and give the counts as a map.
(defn- finish-run []
  (let [c @counters]
    (reset! counters nil)
    (let [summary (assoc c :type :summary)]
      (report summary)
      summary)))

(defn- start-run []
  (reset! counters {:test 0 :pass 0 :fail 0 :error 0}))

; Run the tests of the namespaces, which are symbols or strings. Print a
; summary, and give the counts as a map.
(defn run-namespaces [namespaces]
  (start-run)
  (doseq [ns (map str namespaces)]
    (report {:type :begin-test-ns :ns ns})
    (run-ns-tests ns (filter (fn [t] (= ns (:ns t))) @tests)))
  (finish-run))

; The test that a function is. A test is the function that deftest defines
; (there are no vars, so there is no #'name).
(defn- find-test [f]
  (or (first (filter (fn [t] (identical? (:fn t) f)) @tests))
      (throw (ex-info "Not a test: give the function that deftest defines" {:value f}))))

; Run one test without fixtures. The counts and the output are those of the
; run that goes on, if there is one.
(defn test-var [f]
  (run-test (find-test f)))

; Run the tests with the fixtures of their namespaces. Output only.
(defn test-vars [fs]
  (let [ts (map find-test fs)]
    (doseq [ns (distinct (map :ns ts))]
      (run-ns-tests ns (filter (fn [t] (= ns (:ns t))) ts)))))

; Like run-tests for the given tests: fixtures, then a summary.
(defn run-test-vars [fs]
  (start-run)
  (test-vars fs)
  (finish-run))

(defn run-test-var [f]
  (run-test-vars [f]))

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
