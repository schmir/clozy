; Call the functions of a file that the program loads at run time. The program
; needs the compiler, so this works with `clozy run`, and not in a packed program.
;
;   clozy run examples/load.clj
;
; `load-file` compiles the file and gives a map from the symbol of each public
; definition to its value. The values are ordinary values: the program can call
; the functions, and pass its own functions and data to them.
(def stats (load-file "examples/scripts/stats.clj"))

(println (sort (keys stats)))
(println ((get stats 'user/mean) [2 4 6 9]))
(println ((get stats 'user/spread) [2 4 6 9]))
