; clojure.string for clozy. Use it as (:require [clojure.string :as str]).
(ns clojure.string)

(defn join
  "Returns a string of all elements in `coll`, as returned by (seq coll),
  separated by an optional separator."
  ([coll]
   (let [coll (%as-seq coll)
         r (%join-try coll)]
     (if r r (%str-join (%map-str-args coll)))))
  ([sep coll]
   (let [coll (%as-seq coll)
         r (%join-try sep coll)]
     (if r r (%str-join (%str-arg sep) (%map-str-args coll))))))

(defn split
  "Splits string `s` on a string or regular expression `re`. Optional argument
  `limit` is the maximum number of splits."
  ([s re] (%str-split s re))
  ([s re limit] (%str-split s re limit)))

(defn trim
  "Removes white space from both ends of string `s`."
  [s]
  (%str-trim s))

(defn triml
  "Removes white space from the left side of string `s`."
  [s]
  (%str-triml s))

(defn trimr
  "Removes white space from the right side of string `s`."
  [s]
  (%str-trimr s))

(defn trim-newline
  "Removes all trailing newline or return characters from string `s`."
  [s]
  (%str-trim-newline s))

(defn blank?
  "True if `s` is nil, empty, or contains only white space."
  [s]
  (%str-blank? s))

(defn upper-case
  "Converts string `s` to all upper-case."
  [s]
  (%str-upper-case s))

(defn lower-case
  "Converts string `s` to all lower-case."
  [s]
  (%str-lower-case s))

(defn capitalize
  "Converts the first character of string `s` to upper-case, all other
  characters to lower-case."
  [s]
  (%str-capitalize s))

(defn starts-with?
  "True if `s` starts with `substr`."
  [s substr]
  (%str-starts-with? s substr))

(defn ends-with?
  "True if `s` ends with `substr`."
  [s substr]
  (%str-ends-with? s substr))

(defn includes?
  "True if `s` includes `substr`."
  [s substr]
  (%str-includes? s substr))

(defn index-of
  "Return the index of `value` in `s`, optionally searching forward from
  `from-index`. Return nil if not found."
  ([s value] (%str-index-of s value))
  ([s value from-index] (%str-index-of s value from-index)))

(defn last-index-of
  "Return the last index of `value` in `s`, optionally searching backward from
  `from-index`. Return nil if not found."
  ([s value] (%str-last-index-of s value))
  ([s value from-index] (%str-last-index-of s value from-index)))

; The text with each match of re (or the first, when n is 1) replaced by what f
; gives for the match. f gets what re-find gives.
(defn- replace-fn [s re f n]
  (let [p (%re-parts re s n)
        gaps (nth p 0)
        found (nth p 1)]
    (loop [i 0
           acc []]
      (if (< i (count found))
        (recur (+ i 1) (conj (conj acc (nth gaps i)) (str (f (nth found i)))))
        (%str-join "" (conj acc (nth gaps i)))))))

(defn replace
  "Replaces all instances of `match` with `replacement` in `s`. The
  replacement is a string, or with a regular expression, a function."
  [s match replacement]
  (if (fn? replacement)
    (replace-fn (str s) match replacement -1)
    (%str-replace s match replacement)))

(defn replace-first
  "Replaces the first instance of `match` with `replacement` in `s`. The
  replacement is a string, or with a regular expression, a function."
  [s match replacement]
  (if (fn? replacement)
    (replace-fn (str s) match replacement 1)
    (%str-replace-first s match replacement)))

(defn reverse
  "Returns `s` with its characters reversed."
  [s]
  (%str-reverse s))

; The lines of s. A line ends with "\n" or "\r\n". Empty lines at the end are
; not in the result. The search for one character is fast, the search for
; "\r\n" is slow, so the replace is done only when it can change s.
(defn split-lines
  "Splits `s` into a vector of lines at newline or return-newline."
  [s]
  (split (if (includes? s "\r") (replace s "\r\n" "\n") s) "\n"))

(defn re-quote-replacement
  "Given a replacement string that you wish to be a literal replacement for a
  pattern match in replace or replace-first, do the necessary escaping of
  special characters in the replacement."
  [s]
  (replace (replace s "\\" "\\\\") "$" "\\$"))

; cmap is a map or a function. It gets each character as a string of one
; character, and gives its replacement, or nil to keep the character.
(defn escape
  "Return a new string, using `cmap` to escape each character `c` from `s`."
  [s cmap]
  (if (and (string? s) (or (map? cmap) (%callable? cmap)))
    (join (map (fn [c] (let [r (cmap c)] (if (nil? r) c r))) s))
    (%type-mismatch)))

(defn glob-match?
  "True if `s` matches the glob `pattern`."
  [pattern s]
  (%str-glob-match? pattern s))

(defn display-width
  "Return the columns that the text `s` takes on a terminal."
  [s]
  (%str-display-width s))

(defn slice-width
  "Return the longest start of `s` that fits in `columns` terminal columns."
  [s columns]
  (%str-slice-width s columns))
