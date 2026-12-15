; A file without ns that replaces assoc and hash-map, for the test of `load-file`
; in src/main.zig.
(defn assoc [m & kvs] :not-a-map)
(defn hash-map [& kvs] :not-a-map)
(defn hello [] "hi")
