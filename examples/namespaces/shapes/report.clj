(ns shapes.report
  (:require [shapes.core :as core]))

(defn show [shape]
  (println (format "%-10s area %3d"
                   (str (name (:kind shape)) " " (:w shape) "x" (:h shape))
                   (core/area-of shape))))

(defn show-all [shapes]
  (doseq [s shapes] (show s)))
