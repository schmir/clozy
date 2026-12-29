; clojure.edn for clozy. Use it as (:require [clojure.edn :as edn]).
;
; The reader reads EDN: nil, booleans, integers, floats, strings, keywords,
; symbols, lists, vectors, maps, sets, comments, #_ and ##Inf, ##-Inf, ##NaN.
; It also reads the other syntax of the language, so that a program can read
; code: 'x, `x, ~x, ~@x, @x, ^meta (dropped) and #(... %1 ...).
;
; Not supported: tagged values such as #inst and #uuid. They raise an error
; with :error :ReadError. So does text that is not complete. Numbers are read
; as in the source reader, so 10N, 1M and ratios are numbers. A character
; is read as a string of one character, and #"re" as a regular expression.
(ns clojure.edn)

(defn read-string
  "Read the first form of `s`. With the option {:eof value}, text that has no
  form (empty, or only white space and comments) gives `value`. Without it,
  that is an error. Only the first form is read."
  ([s] (%read-string s))
  ([opts s]
   (if (contains? opts :eof)
     (%read-string s (:eof opts))
     (%read-string s))))

(defn read-all
  "A vector of all the forms in `s`."
  [s]
  (%read-all s))
