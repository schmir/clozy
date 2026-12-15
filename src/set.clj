; clojure.set for clozy. Use it as (:require [clojure.set :as set]).
(ns clojure.set)

(defn union
  "The set of all members of the sets."
  ([] #{})
  ([a] a)
  ([a b]
   (if (< (count a) (count b))
     (reduce conj b a)
     (reduce conj a b)))
  ([a b & more] (reduce union (union a b) more)))

(defn intersection
  "The set of the members that are in all the sets."
  ([a] a)
  ([a b]
   (if (< (count b) (count a))
     (intersection b a)
     (reduce (fn [acc x] (if (contains? b x) acc (disj acc x))) a a)))
  ([a b & more] (reduce intersection (intersection a b) more)))

(defn difference
  "The members of the first set that are not in the others."
  ([a] a)
  ([a b] (reduce disj a b))
  ([a b & more] (reduce difference (difference a b) more)))

(defn subset?
  "Whether every member of `a` is in `b`."
  [a b]
  (and (<= (count a) (count b))
       (every? (fn [x] (contains? b x)) a)))

(defn superset?
  "Whether every member of `b` is in `a`."
  [a b]
  (subset? b a))

(defn select
  "The set of the members for which `pred` is true."
  [pred s]
  (reduce (fn [acc x] (if (pred x) acc (disj acc x))) s s))

(defn map-invert
  "The map with the values as keys and the keys as values."
  [m]
  (reduce-kv (fn [acc k v] (assoc acc v k)) {} m))
