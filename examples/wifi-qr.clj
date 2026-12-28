#!/usr/bin/env clozy
; A QR code generator for WLAN (Wi-Fi) logins, with SVG output.
;   ./examples/wifi-qr.clj --help
;   ./examples/wifi-qr.clj -c examples/wifi.edn               SVG on standard output
;   ./examples/wifi-qr.clj -c examples/wifi.edn -o wifi.svg   SVG in a file
;   ./examples/wifi-qr.clj -c examples/wifi.edn -o wifi.pdf   PDF, made by rsvg-convert
; The EDN file has :ssid, :password, and optionally :auth and :hidden.
; Phones that scan the code offer to join the network.
;
; The encoder is for byte mode, error correction level M, versions 1 to 6
; (up to 106 bytes of UTF-8 text), as in ISO/IEC 18004.
(ns wifi-qr
  (:require [babashka.cli :as cli]
            [clojure.edn :as edn]
            [clojure.string :as str]
            [clozy.process :as process]))

;;; Text

(defn- utf8-bytes
  "The bytes of the UTF-8 encoding of the string."
  [s]
  (vec
   (mapcat (fn [ch]
             (let [c (int ch)
                   n (cond
                       (< c 0x80)
                         1
                       (< c 0x800)
                         2
                       (< c 0x10000)
                         3
                       :else
                         4)
                   tail #(bit-or 0x80 (bit-and (bit-shift-right c (* 6 %)) 0x3F))]
               (if (= n 1)
                 [c]
                 (cons (bit-or ([0 0 0xC0 0xE0 0xF0] n) (bit-shift-right c (* 6 (dec n))))
                       (map tail (range (- n 2) -1 -1))))))
    (map str (seq s)))))

(defn wifi-text
  "The text of a WLAN QR code. auth is :wpa, :wep or :nopass."
  [ssid password auth hidden?]
  (let [esc #(str/replace % #"[\\;,\":]" "\\\\$0")]
    (str "WIFI:T:"
         (case auth
           :wpa "WPA"
           :wep "WEP"
           :nopass "nopass")
         ";S:"
         (esc ssid)
         (when (not= auth :nopass) (str ";P:" (esc password)))
         (when hidden? ";H:true")
         ";;")))

;;; Reed-Solomon over GF(256)

(def ^:private gf-exp
  (vec (reductions (fn [x _] (let [y (* x 2)] (if (>= y 256) (bit-xor y 0x11d) y)))
                   1
                   (range 511))))

(def ^:private gf-log
  (zipmap (take 255 gf-exp) (range 255)))

(defn- gf-mul [a b]
  (if (or (zero? a) (zero? b)) 0 (gf-exp (+ (gf-log a) (gf-log b)))))

(defn- rs-generator
  "The coefficients of the generator polynomial of the given degree, from
  the highest power down, without the leading 1."
  [degree]
  (reduce (fn [poly i]
            (let [root (gf-exp i)]
              ;; poly * (x - root)
              (mapv (fn [j] (bit-xor (gf-mul (poly j) root) (get poly (inc j) 0)))
                    (range degree))))
          (conj (vec (repeat (dec degree) 0)) 1)
          (range degree)))

(defn- rs-remainder [data degree]
  (let [gen (rs-generator degree)]
    (reduce (fn [rem b]
              (let [factor (bit-xor b (first rem))
                    rem (conj (subvec rem 1) 0)]
                (mapv (fn [r g] (bit-xor r (gf-mul g factor))) rem gen)))
            (vec (repeat degree 0))
            data)))

;;; Codewords

;; version -> [ec-codewords-per-block [[block-count data-codewords]...]]
(def ^:private blocks-m
  {1 [10 [[1 16]]]
   2 [16 [[1 28]]]
   3 [26 [[1 44]]]
   4 [18 [[2 32]]]
   5 [24 [[2 43]]]
   6 [16 [[4 27]]]})

(defn- data-capacity [version]
  (->> (second (blocks-m version))
       (map (fn [[n d]] (* n d)))
       (reduce +)))

(defn- choose-version [nbytes]
  (or (->> (sort (keys blocks-m))
           (filter #(<= (+ 2 nbytes) (data-capacity %)))
           first)
      (throw (ex-info "text is too long for version 6" {:bytes nbytes}))))

(defn- bits [n width]
  (mapv #(bit-and (bit-shift-right n %) 1) (range (dec width) -1 -1)))

(defn- data-codewords
  "The padded data of a byte-mode message, as a vector of bytes."
  [bytes version]
  (let [capacity (data-capacity version)
        ;; The 11 zeros cover the terminator (up to 4 bits) and the pad to a
        ;; whole byte. Bits that do not fill a byte, or do not fit, are dropped.
        stream (-> (bits 4 4)
                   (into (bits (count bytes) 8))
                   (into (mapcat #(bits % 8) bytes))
                   (into (repeat 11 0)))
        words (->> (partition 8 stream)
                   (map #(reduce (fn [acc b] (+ (* acc 2) b)) 0 %))
                   (take capacity)
                   vec)]
    (into words (map #(if (even? %) 0xEC 0x11) (range (- capacity (count words)))))))

(defn- all-codewords
  "Data and error correction codewords, interleaved over the blocks."
  [data version]
  (let [[ec-len groups] (blocks-m version)
        sizes (mapcat (fn [[n d]] (repeat n d)) groups)
        blocks (map (fn [size start] (subvec data start (+ start size)))
                    sizes
                    (reductions + 0 sizes))
        ecs (map #(rs-remainder % ec-len) blocks)
        weave (fn [bs] (mapcat (fn [i] (keep #(get % i) bs)) (range (apply max (map count bs)))))]
    (concat (weave blocks) (weave ecs))))

;;; Matrix. A module is 0, 1 or nil (not set yet). Indexes are [row col].

(defn- put-all [m cells]
  (reduce (fn [m [rc v]] (assoc-in m rc v)) m cells))

(defn- square
  "Cells of a pattern around [r c], with its distance from the centre."
  [n [r c] radius]
  (for [dr (range (- radius) (inc radius))
        dc (range (- radius) (inc radius))
        :let [rr (+ r dr)
              cc (+ c dc)]
        :when (and (< -1 rr n) (< -1 cc n))]
    [[rr cc] (max (abs dr) (abs dc))]))

(defn- draw-format [m mask]
  (let [n (count m)
        data mask ; the error correction level M is 00
        rem (reduce (fn [rem _]
                      (bit-xor (bit-shift-left rem 1)
                               (* (bit-shift-right rem 9) 0x537)))
                    data
                    (range 10))
        word (bit-xor (bit-or (bit-shift-left data 10) rem) 0x5412)
        bit #(bit-and (bit-shift-right word %) 1)
        first-copy (concat (for [i (range 6)] [[i 8] (bit i)])
                           [[[7 8] (bit 6)] [[8 8] (bit 7)] [[8 7] (bit 8)]]
                           (for [i (range 9 15)] [[8 (- 14 i)] (bit i)]))
        second-copy (concat (for [i (range 8)] [[8 (- n 1 i)] (bit i)])
                            (for [i (range 8 15)] [[(+ (- n 15) i) 8] (bit i)]))]
    (put-all (assoc-in m [(- n 8) 8] 1) ; the dark module
             (concat first-copy second-copy))))

(defn- function-patterns [version]
  (let [n (+ 17 (* 4 version))
        timing (mapcat (fn [i] (let [v (if (even? i) 1 0)] [[[6 i] v] [[i 6] v]])) (range n))
        finders (for [centre [[3 3] [3 (- n 4)] [(- n 4) 3]]
                      [rc d] (square n centre 4)]
                  [rc (if (#{2 4} d) 0 1)])
        ;; Versions 2 to 6 have one alignment pattern, at the bottom right.
        alignment (when (> version 1)
                    (for [[rc d] (square n [(- n 7) (- n 7)] 2)]
                      [rc (if (= d 1) 0 1)]))]
    (-> (vec (repeat n (vec (repeat n nil))))
        (put-all timing)
        (put-all finders)
        (put-all alignment)
        (draw-format 0))))

(defn- data-cells
  "The cells for data, in the order of the zigzag, from the bottom right."
  [m]
  (let [n (count m)]
    (for [right (map #(if (<= % 6) (dec %) %) (range (dec n) 0 -2))
          vert (range n)
          col [right (dec right)]
          :let [row (if (even? (quot (inc right) 2)) (- n 1 vert) vert)]
          :when (nil? (get-in m [row col]))]
      [row col])))

(defn- masked? [mask r c]
  (zero? (case mask
           0 (mod (+ r c) 2)
           1 (mod r 2)
           2 (mod c 3)
           3 (mod (+ r c) 3)
           4 (mod (+ (quot c 3) (quot r 2)) 2)
           5 (+ (mod (* r c) 2) (mod (* r c) 3))
           6 (mod (+ (mod (* r c) 2) (mod (* r c) 3)) 2)
           7 (mod (+ (mod (+ r c) 2) (mod (* r c) 3)) 2))))

;;; Penalty, to pick the mask

(defn- line-penalty [line]
  (+ (->> (partition-by identity line)
          (map count)
          (filter #(>= % 5))
          (map #(- % 2))
          (reduce +))
     (->> (partition 11 1 line)
          (map vec)
          (filter #{[1 0 1 1 1 0 1 0 0 0 0] [0 0 0 0 1 0 1 1 1 0 1]})
          count
          (* 40))))

(defn- penalty [m]
  (let [n (count m)
        cols (apply mapv vector m)
        boxes (count (for [r (range (dec n))
                           c (range (dec n))
                           :let [v (get-in m [r c])]
                           :when (= v
                                    (get-in m [r (inc c)])
                                    (get-in m [(inc r) c])
                                    (get-in m [(inc r) (inc c)]))]
                       1))
        dark (->> (flatten m) (filter #(= 1 %)) count)
        total (* n n)
        k (dec (quot (+ (abs (- (* dark 20) (* total 10))) (dec total)) total))]
    (+ (->> (concat m cols) (map line-penalty) (reduce +))
       (* 3 boxes)
       (* 10 k))))

(defn qr-matrix
  "A vector of rows of 0 and 1 for the text, a string."
  [text]
  (let [bytes (utf8-bytes text)
        version (choose-version (count bytes))
        base (function-patterns version)
        cells (data-cells base)
        words (all-codewords (data-codewords bytes version) version)
        stream (concat (mapcat #(bits % 8) words) (repeat 8 0))
        placed (put-all base (map vector cells stream))
        masked (fn [mask]
                 (-> placed
                     (put-all (for [[r c] cells
                                    :when (masked? mask r c)]
                                [[r c] (bit-xor 1 (get-in placed [r c]))]))
                     (draw-format mask)))]
    (->> (map masked (range 8)) (sort-by penalty) first)))

;;; SVG

(defn- xml-escape [s]
  (str/escape s {"&" "&amp;" "<" "&lt;" ">" "&gt;" "\"" "&quot;"}))

(defn- wifi-symbol
  "SVG elements of the Wi-Fi symbol (a dot and three arcs), centred on x."
  [x]
  (let [y 5.2
        arc (fn [r]
              (let [d (* r 0.7071)]
                (str "M" (- x d) " " (- y d) "A" r " " r " 0 0 1 " (+ x d) " " (- y d))))]
    (str "<g fill=\"none\" stroke=\"#000\" stroke-width=\"0.7\" stroke-linecap=\"round\""
         " shape-rendering=\"auto\">"
         "<path d=\""
         (str/join (map arc [1.8 3.2 4.6]))
         "\"/>"
         "<circle cx=\""
         x
         "\" cy=\""
         y
         "\" r=\"0.5\" fill=\"#000\" stroke=\"none\"/></g>\n")))

(defn svg
  "An SVG string for the matrix, with a quiet zone of 4 modules, and the
  Wi-Fi symbol and the name of the network above it."
  [matrix ssid]
  (let [n (count matrix)
        width (+ n 8)
        height (+ n 16)
        mid (/ width 2.0)
        runs (for [[r row] (map-indexed vector matrix)
                   :let [groups (partition-by identity row)
                         xs (reductions + 0 (map count groups))]
                   [x run] (map vector xs groups)
                   :when (= 1 (first run))]
               (str "M" (+ x 4) " " (+ r 12) "h" (count run) "v1h-" (count run) "z"))
        ;; A long name is squeezed to fit the width.
        fit (when (> (* 1.4 (count ssid)) (- width 2))
              (str " textLength=\"" (- width 2) "\" lengthAdjust=\"spacingAndGlyphs\""))]
    (str
     "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 "
     width
     " "
     height
     "\" width=\""
     (* 8 width)
     "\" height=\""
     (* 8 height)
     "\" shape-rendering=\"crispEdges\">\n"
     "<title>Wi-Fi "
     (xml-escape ssid)
     "</title>\n"
     "<rect width=\""
     width
     "\" height=\""
     height
     "\" fill=\"#fff\"/>\n"
     (wifi-symbol mid)
     "<text x=\""
     mid
     "\" y=\"9.2\" text-anchor=\"middle\" font-family=\"sans-serif\""
     " font-size=\"2.4\" font-weight=\"bold\" shape-rendering=\"auto\""
     fit
     ">"
     (xml-escape ssid)
     "</text>\n"
     "<path fill=\"#000\" d=\"" (str/join runs)
     "\"/>\n"
     "</svg>\n")))

;;; Main

(def ^:private cli-spec
  {:config {:alias :c :ref "<file>" :require true :desc "EDN file with the login."}
   :out
   {:alias :o
    :ref "<file>"
    :desc
    "Write the SVG here, or a PDF for a name that ends in .pdf (default: SVG on standard output)."}
   :help {:alias :h :coerce :boolean :desc "Show this help."}})

(def ^:private help-text
  (str "usage: wifi-qr.clj [options]\n\n"
       (cli/format-opts {:spec cli-spec})
       "\n\nThe config file is EDN. :auth is :wpa (default), :wep or :nopass.\n"
       ":password is not needed for :nopass. :hidden is optional. Example:\n\n"
       "  {:ssid \"Example Net\"\n"
       "   :password \"correct horse battery\"\n"
       "   :auth :wpa\n"
       "   :hidden false}"))

(defn- write-image
  "Writes the SVG to the file. A PDF is made from it by rsvg-convert."
  [out svg-text]
  (if (str/ends-with? (str/lower-case out) ".pdf")
    (let [{:keys [status err]}
          (try (process/capture ["rsvg-convert" "-f" "pdf" "-o" out] {:in svg-text})
               (catch e
                 (if (= :FileNotFound (:error e))
                   {:status 127 :err "rsvg-convert is not installed"}
                   (throw e))))]
      (when-not (zero? status)
        (eprintln "rsvg-convert failed:" (str/trim err))
        (exit 1)))
    (spit out svg-text)))

(defn -main [& args]
  (if (some #{"-h" "--help"} args)
    (println help-text)
    (let [opts (cli/parse-opts args
                               {:spec cli-spec
                                :restrict true
                                :error-fn (fn [{:keys [msg]}] (eprintln msg) (exit 2))})
          {:keys [ssid password auth hidden] :or {auth :wpa}} (edn/read-string (slurp (:config
                                                                                       opts)))
          image (svg (qr-matrix (wifi-text ssid password auth hidden)) ssid)]
      (if-let [out (:out opts)]
        (do (write-image out image)
            (println "wrote" out))
        (print image)))))

(apply -main (command-line-args))
