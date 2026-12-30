; Read a JSON file, turn it into data, and write it to standard output.
;   clozy run examples/json.clj -- examples/sample.json
;   clozy run examples/json.clj -- --compact examples/sample.json
;   echo '{"a": [1, 2.5, null]}' | clozy run examples/json.clj -- -
; Without a file, it reads a small document that is in this program.
;
; A number with a fraction is a float, and an integer has up to 63 bits.
; The keys of an object are strings. The writer gives them back in the order
; of the map, which is not always the order of the file.
(ns user
  (:require [clojure.data.json :as json]
            [clojure.string :as str]))

(def sample
  "{\"name\": \"clozy\", \"tags\": [\"lisp\", \"wasm\"], \"stable\": false, \"version\": {\"major\": 0, \"minor\": 1}, \"ratio\": 0.75, \"parent\": null}")

(defn read-stdin []
  (loop [lines []]
    (if-some [line (read-line)]
      (recur (conj lines line))
      (str/join "\n" lines))))

(defn read-text [path]
  (cond
    (nil? path)
      sample
    (= path "-")
      (read-stdin)
    :else
      (slurp path)))

(defn describe [data]
  (cond
    (map? data)
      (str "an object with " (count data) " keys")
    (vector? data)
      (str "an array of " (count data) " items")
    :else
      (str "the value " (pr-str data))))

(defn main [arguments]
  (let [compact? (some (fn [a] (= a "--compact")) arguments)
        path (first (remove (fn [a] (= a "--compact")) arguments))
        text (read-text path)
        ;; Deserialize: the JSON text becomes maps, vectors, strings, numbers,
        ;; booleans and nil.
        data (json/read-str text)]
    (eprintln "read" (describe data))
    ;; Serialize it again, to standard output.
    (println (if compact?
               (json/write-str data)
               (json/write-str data {:indent true})))))

(try
  (main (command-line-args))
  (catch e
    (eprintln "error:" (or (:message e) (:error e)))
    (exit 1)))
