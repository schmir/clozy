; A file for the test of `load-file` with an environment in src/main.zig. It uses
; `define-filter` and `twice`, which the program gives to it as forms.
(def wanted "src/web")
(define-filter web [entry] (= (get entry "path") wanted))
(define-filter all [entry] true)
(define-filter doubled [n] (twice n))
(defn helper [] 1)
