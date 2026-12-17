  $ . "$TESTDIR/../setup.sh"

Floats.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.math :as math] [clojure.data.json :as json]))
  > (println 1.5 -0.25 1e3 2.5E10 100.0 12345678.0 0.0001 ##Inf ##NaN (pr-str 1.0 ##NaN))
  > (println (+ 1 2.5) (- 5 0.5) (* 2 1.5) (/ 1 2) (/ 6 3) (/ 4) (+ 0.1 0.2))
  > (println (< 1 1.5) (>= 1 1.0) (= 1 1.0) (== 1 1.0) (= 1.5 1.5) (max 1 2.5) (max 3 2.5) (zero? 0.0))
  > (println (quot 7.5 2) (rem 7.5 2) (mod -7.5 2) (mod 7.5 -2) (number? 1.5) (float? 1.5) (float? 1) (int? 1.5))
  > (println (double 3) (int 3.9) (int -3.9) (parse-double "2.5") (parse-double "x"))
  > (println (math/sqrt 2) (math/floor 2.7) (math/round 2.5) (math/round -2.5) math/PI)
  > (println (format "%.2f|%8.3f|%f|%.1f" 3.14159 2.5 1.5 2))
  > (println (sort [3.5 1 2.25 0]) (get {1.5 :a} 1.5) (contains? #{1.0} 1))
  > (println (json/read-str "[1.5, -2e3, 3]") (json/write-str [1.5 2.0 -0.5 7]))
  > (println (try (+ 1 "a") (catch e (:error e))) (try (/ 1 0) (catch e (:error e))) (/ 1.0 0) (try (json/write-str ##NaN) (catch e (:error e))))
  > (defmacro lit [] 2.5)
  > (println (lit) `(a ~(lit)))
  > EOF
  $ clozy run test.clj
  1.5 -0.25 1000.0 2.5E10 100.0 1.2345678E7 1.0E-4 Infinity NaN 1.0 ##NaN
  3.5 4.5 3.0 0.5 2 0.25 0.30000000000000004
  true true false true true 2.5 3 true
  3.0 1.5 0.5 -0.5 true true false false
  3.0 3 -3 2.5 nil
  1.4142135623730951 2.0 3 -2 3.141592653589793
  3.14|   2.500|1.500000|2.0
  (0 1 2.25 3.5) :a false
  [1.5 -2000.0 3] [1.5,2.0,-0.5,7]
  :TypeMismatch :DivideByZero Infinity :TypeMismatch
  2.5 (a 2.5)

clojure.math has sin, exp, log and pow. They give floats. The tests round the results, because the last digit can depend on the platform.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.math :as math]))
  > (println (format "%.6f %.6f %.6f %.6f" (math/sin 1) (math/exp 1) (math/log 10) (math/pow 2 0.5)))
  > (println (math/sin 0) (math/exp 0) (math/log 1) (math/pow 2 10) (math/pow 2 -1) (math/pow 0 0))
  > (println (math/log 0) (math/log -1) (math/pow -8 0.5))
  > (println (try (math/pow 2) (catch e (:error e))) (try (math/sin "a") (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  0.841471 2.718282 2.302585 1.414214
  0.0 1.0 0.0 1024.0 0.5 1.0
  -Infinity NaN NaN
  :ArityMismatch :TypeMismatch
