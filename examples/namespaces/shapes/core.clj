(ns shapes.core)

(defn- check-positive [n]
  (when-not (pos? n)
    (throw (ex-info "sizes must be positive" {:size n})))
  n)

(defn square [side] {:kind :square :w (check-positive side) :h side})
(defn rectangle [w h] {:kind :rectangle :w (check-positive w) :h (check-positive h)})

(defn area [shape] (* (:w shape) (:h shape)))

; The expansion names shapes.core/area, so it works where area is not referred.
(defmacro area-of [shape] `(area ~shape))
