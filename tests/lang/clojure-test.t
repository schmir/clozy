clojure.test has deftest, is, are, testing, use-fixtures and run-tests. A
failure prints the form, and for a function call such as (= a b) the
evaluated arguments.

  $ . "$TESTDIR/../setup.sh"
  $ cat > main.clj <<'EOF'
  > (ns my.test (:require [clojure.test :as t :refer [deftest is are testing use-fixtures]]))
  > (def log (atom []))
  > (use-fixtures :each (fn [f] (swap! log conj :before) (f) (swap! log conj :after)))
  > (deftest arithmetic
  >   (testing "addition"
  >     (is (= 2 (+ 1 1)))
  >     (is (= 3 (+ 1 1)) "a message")
  >     (testing "nested"
  >       (are [x y] (= x (inc y)) 2 1 5 3)))
  >   (is (thrown? (throw (ex-info "x" {}))))
  >   (is (thrown? Exception (+ 1 1)))
  >   (is (when true 1))
  >   (is (nil? (no-such-fn 1))))
  > (deftest uncaught (throw (ex-info "boom" {})))
  > (let [summary (t/run-tests)]
  >   (println summary (t/successful? summary) @log))
  > EOF
  $ clozy run main.clj
  
  Testing my.test
  
  FAIL in (arithmetic)
  addition
  a message
  expected: (= 3 (+ 1 1))
    actual: (not (= 3 2))
  
  FAIL in (arithmetic)
  addition nested
  expected: (= 5 (inc 3))
    actual: (not (= 5 4))
  
  FAIL in (arithmetic)
  expected: (thrown? Exception (+ 1 1))
    actual: nil
  
  ERROR in (arithmetic)
  expected: (nil? (no-such-fn 1))
    actual: {:type :runtime-error, :error :UndefinedGlobal, :message "UndefinedGlobal: no-such-fn"}
  
  ERROR in (uncaught)
  Uncaught exception, not in assertion.
  expected: nil
    actual: {:message "boom", :data {}}
  
  Ran 2 tests containing 9 assertions.
  3 failures, 2 errors.
  {:test 2, :pass 4, :fail 3, :error 2, :type :summary} false [:before :after :before :after]

A test is a function too, and run-tests takes namespaces. clojure.core is
the namespace of the core functions.

  $ mkdir -p lib/app
  $ cat > lib/app/checks.clj <<'EOF'
  > (ns app.checks (:require clojure.core [clojure.test :refer [deftest is]]))
  > (deftest small (is (= 1 (clojure.core/inc 0))))
  > EOF
  $ cat > runner.clj <<'EOF'
  > (ns runner (:require [clojure.test :as t] [app.checks]))
  > (app.checks/small)
  > (println (:pass (t/run-tests 'app.checks)))
  > EOF
  $ clozy run -I lib runner.clj
  
  Testing app.checks
  
  Ran 1 tests containing 1 assertions.
  0 failures, 0 errors.
  1
