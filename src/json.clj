; clojure.data.json for clozy.
; Use it as (:require [clojure.data.json :as json]).
;
; An object is a map and an array is a vector. A number with a fraction or an
; exponent is a float. An integer too large for clozy raises an error with
; :error :JsonNumber, and so does a bad text with :JsonSyntax. A float that is
; NaN or infinite cannot be written.
(ns clojure.data.json)

(defn read-str
  "Read the JSON text `s`. The keys of an object are strings. With the option
  {:keywords true}, they are keywords."
  ([s] (%json-read s false))
  ([s opts] (%json-read s (if (:keywords opts) true false))))

(defn write-str
  "The JSON text of `x`. A key of a map is a string, a keyword or a symbol. A
  keyword or a symbol as a value is a string. A vector, a list, a sequence or a
  set is an array. With the option {:indent true}, the text has lines and two
  spaces for each level."
  ([x] (%json-write x false))
  ([x opts] (%json-write x (if (:indent opts) true false))))
