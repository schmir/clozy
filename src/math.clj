; clojure.math for clozy. Use it as (:require [clojure.math :as math]).
; sqrt, floor and ceil give floats. round gives an integer. The functions
; that need a table (sin, exp, log, pow and so on) are not in clozy: they would
; add about 20 KB to every program.
(ns clojure.math)

(def PI 3.141592653589793)
(def E 2.718281828459045)

(defn sqrt [x] (%math :sqrt x))
(defn floor [x] (%math :floor x))
(defn ceil [x] (%math :ceil x))
(defn round
  "The integer nearest to `x`. A half goes up."
  [x]
  (%math :round x))
(defn nan? [x] (%math :nan? x))
(defn infinite? [x] (%math :infinite? x))
