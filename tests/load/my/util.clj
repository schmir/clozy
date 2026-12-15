; A namespace that tests/load/app.clj requires. Its definitions are not in the
; result of `load-file`.
(ns my.util)
(defn helper [] :util)
(defn util-only [] 1)
