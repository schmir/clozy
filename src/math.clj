; clojure.math for clozy. Use it as (:require [clojure.math :as math]).
; sqrt, floor, ceil, sin, exp, log and pow give floats. round gives an integer.
; The other functions of clojure.math (cos, tan and so on) are not in clozy.
(ns clojure.math)

(def PI 3.141592653589793)
(def E 2.718281828459045)

(defn sqrt [x] (%math :sqrt x))
(defn floor [x] (%math :floor x))
(defn ceil [x] (%math :ceil x))
(defn sin [x] (%math :sin x))
(defn exp [x] (%math :exp x))
(defn log
  "The natural logarithm of `x`."
  [x]
  (%math :log x))
(defn pow [x y] (%math :pow x y))
(defn round
  "The integer nearest to `x`. A half goes up."
  [x]
  (%math :round x))
(defn nan? [x] (%math :nan? x))
(defn infinite? [x] (%math :infinite? x))
