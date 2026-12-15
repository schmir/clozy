; A program of several namespaces. The namespace of this file is shapes.main,
; so the source root is the directory above shapes/, and shapes.core is
; shapes/core.clj there. Run it from anywhere:
;   clozy run examples/namespaces/shapes/main.clj
(ns shapes.main
  (:require [clojure.string :as str]
            [shapes.core :as core :refer [area]]
            [shapes.report :as report]))

(defn- banner [text] (println (str/upper-case text)))

(banner "shapes")
(def all [(core/square 3) (core/rectangle 2 5) (core/square 1)])
(report/show-all all)
(println "total area:" (reduce + (map area all)))
(println "largest:" (area (last (sort-by area all))))

; A private name cannot be used from another namespace:
;   (core/check-positive 1)
