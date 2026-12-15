(def person {:name "Ada" :born 1815 :langs ["analytical-engine" "notes"]})

(println "person:" person)
(println "name:" (:name person))
(println "first language:" (nth (:langs person) 0))

; Collections are immutable. assoc and conj return new versions.
(def older (assoc person :born 1800))
(println "old born:" (:born person) " new born:" (:born older))
(println "same?" (= person older))

(def squares
  (loop [i 0
         v []]
    (if (< i 10)
      (recur (+ i 1) (conj v (* i i)))
      v)))
(println "squares:" squares (count squares))

(def counts
  (loop [i 0
         m {}]
    (if (< i 100000)
      (recur (+ i 1) (assoc m i (* i 2)))
      m)))
(println "map size:" (count counts) " get 99999:" (get counts 99999))
(println "keys of a small map:" (keys {:x 1 :y 2}))
