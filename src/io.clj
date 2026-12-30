; clozy.io: text readers, writers and closeable resources.
; Use it as (:require [clozy.io :as io]).
;
; Requiring this namespace registers hooks so `clojure.core/slurp` reads any
; `Reader` and `clojure.core/spit` writes to any `Writer`. Both close the
; stream when it satisfies `Closeable`.
(ns clozy.io
  (:require [clojure.string :as str]))

(defprotocol Closeable
  "A resource that can be closed."
  (close [this]
   "Close the resource and return nil."))

(defprotocol Reader
  "A source of text that can be read."
  (read-all [this]
   "Read the remaining text and return it as a string.")
  (read-char [this]
   "Read the next character as a one-character string, or nil at end.")
  (read-line [this]
   "Read the next line without its line ending, or nil at end."))

(defprotocol Writer
  "A destination for text that can be written."
  (write [this s]
   "Write string `s` and return nil."))

; Split s into two vectors: the text of each line and its line ending
; ("\n", "\r", "\r\n", or "" for a last line with no ending). Joining them
; in turn gives s again. Done once, so each read after it is O(1).
(defn- split-lines-keep [s]
  (let [parts (str/split s "\n" -1)
        n (count parts)]
    (loop [i 0
           texts []
           ends []]
      (if (= i n)
        (let [k (count texts)]
          (if (and (pos? k) (= (nth texts (- k 1)) "") (= (nth ends (- k 1)) ""))
            [(subvec texts 0 (- k 1)) (subvec ends 0 (- k 1))]
            [texts ends]))
        (let [nl (if (< (+ i 1) n) "\n" "")
              cr (str/split (nth parts i) "\r" -1)
              m (count cr)
              ; A part that ends in \r before \n gives "" last: join it as \r\n.
              crlf? (and (= nl "\n") (> m 1) (= (nth cr (- m 1)) ""))
              m2 (if crlf? (- m 1) m)
              [texts ends] (loop [j 0
                                  texts texts
                                  ends ends]
                             (if (= j m2)
                               [texts ends]
                               (recur (+ j 1)
                                      (conj texts (nth cr j))
                                      (conj ends
                                            (cond
                                              (< (+ j 1) m2)
                                                "\r"
                                              crlf?
                                                "\r\n"
                                              :else
                                                nl)))))]
          (recur (+ i 1) texts ends))))))

(defn- closed! []
  (throw (ex-info "Stream closed" {})))

; s holds the text until the first read-char or read-line splits it into
; texts and ends. Both nil means closed. i is the next line. chars holds the
; characters of line i (text and ending) while read-char is inside it, and ci
; is the next of them.
(deftype StringReader [^:unsynchronized-mutable s
                       ^:unsynchronized-mutable texts
                       ^:unsynchronized-mutable ends
                       ^:unsynchronized-mutable i
                       ^:unsynchronized-mutable chars
                       ^:unsynchronized-mutable ci]
  Closeable
    (close [_]
      (set! s nil)
      (set! texts nil)
      (set! ends nil)
      (set! chars nil)
      nil)
  Reader
    (read-all [_]
      (cond
        (some? s)
          (let [out s]
            (set! s "")
            out)
        (nil? texts)
          (closed!)
        :else
          (let [head (if chars (str/join (subvec chars ci)) "")
                from (if chars (+ i 1) i)
                n (count texts)]
            (set! chars nil)
            (set! i n)
            (if (< from n)
              (str head (str/join (interleave (subvec texts from) (subvec ends from))))
              head))))
    (read-char [_]
      (when (some? s)
        (let [[t e] (split-lines-keep s)]
          (set! s nil)
          (set! texts t)
          (set! ends e)))
      (when (nil? texts) (closed!))
      (when (and (nil? chars) (< i (count texts)))
        (set! chars (str/split (str (nth texts i) (nth ends i)) "" -1))
        (set! ci 0))
      (when chars
        (let [c (nth chars ci)]
          (set! ci (+ ci 1))
          (when (= ci (count chars))
            (set! chars nil)
            (set! i (+ i 1)))
          c)))
    (read-line [_]
      (when (some? s)
        (let [[t e] (split-lines-keep s)]
          (set! s nil)
          (set! texts t)
          (set! ends e)))
      (when (nil? texts) (closed!))
      (when (< i (count texts))
        (let [line (if chars
                     (let [k (- (count chars) (count (nth ends i)))]
                       (if (< ci k) (str/join (subvec chars ci k)) ""))
                     (nth texts i))]
          (set! chars nil)
          (set! i (+ i 1))
          line))))

(defn string-reader
  "Return a StringReader that reads from string `s`."
  [s]
  (when-not (string? s) (%type-mismatch))
  (StringReader. s nil nil 0 nil 0))

(defn ->StringReader
  "Return a StringReader that reads from string `s`."
  [s]
  (string-reader s))

(defn reader?
  "Return true when `x` satisfies Reader."
  [x]
  (satisfies? Reader x))

(deftype StringWriter [^:unsynchronized-mutable chunks]
  Closeable
    (close [_] nil)
  Writer
    (write [_ s]
      (when-not (string? s) (%type-mismatch))
      (set! chunks (conj chunks s))
      nil)
  Object
    (toString [_]
      (str/join chunks)))

(defn string-writer
  "Return a StringWriter that collects written text."
  []
  (StringWriter. []))

(defn ->StringWriter
  "Return a StringWriter that collects written text."
  []
  (string-writer))

(defn writer?
  "Return true when `x` satisfies Writer."
  [x]
  (satisfies? Writer x))

; Run f, then close stream when it satisfies Closeable. If f fails, an error
; from close must not hide the error from f.
(defn- with-close [stream f]
  (let [closeable? (satisfies? Closeable stream)
        result (try
                 (f)
                 (catch e
                   (when closeable? (try (close stream) (catch _ nil)))
                   (throw e)))]
    (when closeable? (close stream))
    result))

(defn- slurp-reader [r & opts]
  (if (satisfies? Reader r)
    (let [s (with-close r
                        (fn []
                          (apply os/check-io-opts false opts)
                          (read-all r)))]
      (when-not (string? s) (%type-mismatch))
      s)
    (apply os/slurp r opts)))

; A Writer always appends, so :append has no effect here, as in Clojure.
(defn- spit-writer [w content & opts]
  (if (satisfies? Writer w)
    (with-close w
                (fn []
                  (apply os/check-io-opts true opts)
                  (write w (%spit-str content))
                  nil))
    (apply os/spit w (%spit-str content) opts)))

(reset! %slurp-reader slurp-reader)
(reset! %spit-writer spit-writer)
