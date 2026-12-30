; A file for the test of `load-file` in src/main.zig.
(require '[clojure.string :as str])
(def base 100)
(defn add-base [x] (+ base x))
(defn shout [s] (println (str/upper-case s)) (count s))
(defn squares [n] (map (fn [x] (* x x)) (range n)))
(defn- hidden [] 1)
