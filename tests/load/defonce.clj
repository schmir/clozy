; A file for the `defonce` test of `load-file` in src/main.zig.
(defonce hits (atom 0))
(defonce value (swap! hits inc))
(defonce value (swap! hits inc))
