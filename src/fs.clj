; babashka.fs for clozy: https://github.com/babashka/fs
;
; This file is a derivative of babashka/fs, Copyright 2020-2026 Michiel
; Borkent. It is distributed under the Eclipse Public License 1.0. See
; THIRD-PARTY-NOTICES.md for the license text.
;
; The functions have the names, the arguments and the options of babashka.fs.
; Use it as (:require [babashka.fs :as fs]).
;
; What is different, because clozy has no Java objects:
; - A path is a string. `path`, `file`, `parent` and the others return strings.
; - A file time is a number of milliseconds since 1970. There are no Instants,
;   so file-time->instant and instant->file-time are not here.
; - Permissions are strings like "rwxr-xr-x". A number such as 493 (0755) is
;   accepted where a string is, and `posix-file-permissions` gives a string.
; - There are no byte arrays. Strings hold bytes, so read-all-bytes gives a
;   string and write-bytes takes one.
; - `list-dir` and the walks give the names sorted.
; - `match` and `glob` know glob: patterns, not regex: patterns.
; - read-attributes, get-attribute and set-attribute know the basic
;   attributes size, isDirectory, isRegularFile, isSymbolicLink, isOther,
;   lastModifiedTime and lastAccessTime, and posix:permissions.
; - Not here: zip, unzip, gzip, gunzip, owner, creation-time,
;   set-creation-time, delete-on-exit, file-time->instant and
;   instant->file-time.
(ns babashka.fs)

(def path-separator ":")
(def file-separator "/")

(defn windows? [] false)

(defn- throw-error [kind p]
  (throw {:type :runtime-error :error kind :message (name kind) :path p}))

(defn- path-str [p]
  (if (string? p) p (throw (ex-info "a path must be a string" {:path p}))))

; Repeated slashes become one, and a slash at the end goes, except for the root.
(defn- squeeze [s]
  (loop [s s]
    (if (string/includes? s "//") (recur (string/replace s "//" "/")) s)))

(defn- tidy [s]
  (let [s (squeeze s)]
    (if (and (> (count s) 1) (string/ends-with? s "/")) (subs s 0 (- (count s) 1)) s)))

; The names in a path, without the root and without empty ones.
(defn- parts [p]
  (vec (remove empty? (string/split (path-str p) "/"))))

;; Paths

(defn path
  "Combines paths. The first is the parent, the others are below it."
  ([p] (tidy (path-str p)))
  ([parent child]
   (let [a (tidy (path-str parent))
         b (tidy (path-str child))]
     (cond
       (= a "")
         b
       (= b "")
         a
       :else
         (tidy (str a "/" b)))))
  ([parent child & more] (reduce path (path parent child) more)))

(def file path)

(defn absolute? [p] (string/starts-with? (path-str p) "/"))
(defn relative? [p] (not (absolute? p)))
(defn root [p] (when (absolute? p) "/"))
(defn cwd [] (os/cwd))
(defn unixify [p] (path-str p))

(defn components
  "The names in the path, in order."
  [p]
  (let [s (tidy (path-str p))]
    (if (= s "") [""] (parts s))))

(defn file-name
  "The last name in the path."
  [p]
  (let [s (tidy (path-str p))
        i (string/last-index-of s "/")]
    (cond
      (= s "/")
        ""
      (nil? i)
        s
      :else
        (subs s (+ i 1)))))

(defn parent
  "The path without its last name, or nil."
  [p]
  (let [s (tidy (path-str p))
        i (string/last-index-of s "/")]
    (cond
      (nil? i)
        nil
      (= s "/")
        nil
      (= i 0)
        "/"
      :else
        (subs s 0 i))))

(defn normalize
  "Removes . and name/.. from the path."
  [p]
  (let [s (path-str p)
        abs (absolute? s)
        names (reduce (fn [acc c]
                        (cond
                          (or (= c "") (= c "."))
                            acc
                          (= c "..")
                            (cond
                              (and (seq acc) (not= (last acc) ".."))
                                (vec (butlast acc))
                              abs
                                acc
                              :else
                                (conj acc c))
                          :else
                            (conj acc c)))
                      []
                      (string/split s "/" -1))]
    (str (if abs "/" "") (string/join "/" names))))

(defn absolutize
  "The path below the current directory, if it is relative."
  [p]
  (if (absolute? p) (path p) (path (cwd) p)))

(defn relativize
  "The path to `other-path` from `base-path`."
  [base-path other-path]
  (let [b (path-str base-path)
        o (path-str other-path)]
    (when (not= (absolute? b) (absolute? o))
      (throw (ex-info "cannot relativize an absolute path and a relative one" {:base b :other o})))
    (let [bc (parts b)
          oc (parts o)
          n (loop [i 0]
              (if (and (< i (count bc)) (< i (count oc)) (= (nth bc i) (nth oc i)))
                (recur (+ i 1))
                i))]
      (string/join "/" (concat (repeat (- (count bc) n) "..") (drop n oc))))))

(defn starts-with?
  "True when the names of `other-path` come first in `this-path`."
  [this-path other-path]
  (let [a (path-str this-path)
        b (path-str other-path)]
    (and (= (absolute? a) (absolute? b))
         (let [ac (parts a)
               bc (parts b)]
           (and (<= (count bc) (count ac)) (= (vec (take (count bc) ac)) bc))))))

(defn ends-with?
  "True when the names of `other-path` come last in `this-path`."
  [this-path other-path]
  (let [a (path-str this-path)
        b (path-str other-path)]
    (if (absolute? b)
      (= (path a) (path b))
      (let [ac (parts a)
            bc (parts b)
            n (count bc)]
        (and (<= n (count ac)) (= (vec (drop (- (count ac) n) ac)) bc))))))

(defn split-ext
  "Splits the path at the extension, to [name ext]. ext is nil when there is none."
  ([p] (split-ext p nil))
  ([p {:keys [ext]}]
   (let [s (tidy (path-str p))
         fname (file-name s)]
     (if ext
       (let [dotted (str "." ext)]
         (if (and (not= fname dotted) (string/ends-with? fname dotted))
           [(subs s 0 (- (count s) (count dotted))) ext]
           [s nil]))
       (let [i (string/last-index-of fname ".")]
         (if (and i (pos? i))
           [(subs s 0 (- (count s) (- (count fname) i))) (subs fname (+ i 1))]
           [s nil]))))))

(defn extension [p] (second (split-ext p)))
(defn strip-ext
  ([p] (first (split-ext p)))
  ([p opts] (first (split-ext p opts))))

(defn split-paths
  "Splits what a PATH variable holds."
  [joined-paths]
  (vec (string/split (path-str joined-paths) ":")))

(defn exec-paths
  "The directories in the PATH of the program."
  []
  (if-let [p (getenv "PATH")]
    (split-paths p)
    []))

(defn home
  "The home directory, or the one of `user`."
  ([] (or (getenv "HOME") "/"))
  ([user] (path (or (parent (home)) "/") user)))

(defn expand-home
  "Replaces a ~ at the start of the path by the home directory."
  [p]
  (let [s (path-str p)]
    (cond
      (= s "~")
        (home)
      (string/starts-with? s "~/")
        (path (home) (subs s 2))
      (string/starts-with? s "~")
        (let [i (string/index-of s "/")]
          (if i
            (path (home (subs s 1 i)) (subs s (+ i 1)))
            (home (subs s 1))))
      :else
        s)))

(defn temp-dir [] (path (or (getenv "TMPDIR") "/tmp")))

(defn- xdg [variable default-names app]
  (let [v (getenv variable)
        base (if (and v (absolute? v)) v (apply path (home) default-names))]
    (if app (path base app) base)))

(defn xdg-cache-home ([] (xdg-cache-home nil)) ([app] (xdg "XDG_CACHE_HOME" [".cache"] app)))
(defn xdg-config-home ([] (xdg-config-home nil)) ([app] (xdg "XDG_CONFIG_HOME" [".config"] app)))
(defn xdg-data-home ([] (xdg-data-home nil)) ([app] (xdg "XDG_DATA_HOME" [".local" "share"] app)))
(defn xdg-state-home
  ([] (xdg-state-home nil))
  ([app] (xdg "XDG_STATE_HOME" [".local" "state"] app)))

;; Questions about files

(defn- stat-of [p opts]
  (if (:nofollow-links opts) (os/lstat p) (os/stat p)))

(defn- stat! [p opts]
  (or (stat-of p opts) (throw-error :FileNotFound p)))

(defn exists?
  ([p] (exists? p nil))
  ([p opts] (some? (stat-of p opts))))

(defn directory?
  ([p] (directory? p nil))
  ([p opts] (= :directory (:type (stat-of p opts)))))

(defn regular-file?
  ([p] (regular-file? p nil))
  ([p opts] (= :file (:type (stat-of p opts)))))

(defn sym-link? [p] (= :link (:type (os/lstat p))))
(defn hidden? [p] (string/starts-with? (file-name p) "."))
(defn readable? [p] (os/access p :read))
(defn writable? [p] (os/access p :write))
(defn executable? [p] (os/access p :execute))

(defn same-file?
  "True when both paths are the same file."
  [this-path other-path]
  (or (= (path this-path) (path other-path))
      (= (os/realpath this-path) (os/realpath other-path))))

(defn size
  "The size of the file, in bytes."
  [p]
  (:size (stat! p nil)))

(defn last-modified-time
  "When the file was last changed, in milliseconds since 1970."
  ([p] (last-modified-time p nil))
  ([p opts] (:modified (stat! p opts))))

(defn file-time->millis [ft] ft)
(defn millis->file-time [millis] millis)

;; Permissions

(defn- rwx [d]
  (str (if (>= d 4) "r" "-") (if (>= (rem d 4) 2) "w" "-") (if (odd? d) "x" "-")))

(defn posix->str
  "Permissions as a string such as \"rwxr-xr-x\". A number is taken as the mode bits."
  [p]
  (if (string? p)
    p
    (let [m (rem p 512)]
      (str (rwx (quot m 64)) (rwx (rem (quot m 8) 8)) (rwx (rem m 8))))))

(defn str->posix
  "The permissions in `s`, which must look like \"rwxr-xr-x\"."
  [s]
  (let [ok (and (string? s)
                (= (count s) 9)
                (every? (fn [i]
                          (let [c (subs s i (+ i 1))]
                            (or (= c "-") (= c (nth ["r" "w" "x"] (rem i 3))))))
                        (range 9)))]
    (when-not ok (throw (ex-info "permissions must look like rwxr-xr-x" {:permissions s})))
    s))

(defn- triple [s i]
  (+ (if (= (subs s i (+ i 1)) "r") 4 0)
     (if (= (subs s (+ i 1) (+ i 2)) "w") 2 0)
     (if (= (subs s (+ i 2) (+ i 3)) "x") 1 0)))

(defn- perms->mode [p]
  (let [s (if (string? p) (str->posix p) (posix->str p))]
    (+ (* 64 (triple s 0)) (* 8 (triple s 3)) (triple s 6))))

(defn- mode-option [opts]
  (when-let [p (:posix-file-permissions opts)] (perms->mode p)))

(defn posix-file-permissions
  ([p] (posix-file-permissions p nil))
  ([p opts] (posix->str (:mode (stat! p opts)))))

(defn set-posix-file-permissions
  "Sets the permissions of the file, and gives the path."
  [p posix-file-permissions]
  (os/chmod p (perms->mode posix-file-permissions))
  p)

;; Attributes

(defn- attribute-map [st view]
  (merge {"size" (:size st)
          "isDirectory" (= :directory (:type st))
          "isRegularFile" (= :file (:type st))
          "isSymbolicLink" (= :link (:type st))
          "isOther" (= :other (:type st))
          "lastModifiedTime" (:modified st)
          "lastAccessTime" (:accessed st)}
         (when (= view "posix") {"permissions" (posix->str (:mode st))})))

(defn read-attributes*
  "The attributes that `attributes` names, such as \"*\", \"posix:*\" or
  \"size,isDirectory\", as a map with string keys."
  ([p attributes] (read-attributes* p attributes nil))
  ([p attributes opts]
   (let [colon (string/index-of attributes ":")
         view (if colon (subs attributes 0 colon) "basic")
         names (if colon (subs attributes (+ colon 1)) attributes)]
     (when-not (or (= view "basic") (= view "posix"))
       (throw (ex-info "only the views basic and posix are supported" {:view view})))
     (let [all (attribute-map (stat! p opts) view)]
       (if (= names "*")
         all
         (reduce (fn [m n]
                   (if (contains? all n)
                     (assoc m n (get all n))
                     (throw (ex-info "unknown attribute" {:attribute n}))))
                 {}
                 (string/split names ",")))))))

(defn read-attributes
  "Like read-attributes*, with keyword keys. :key-fn changes how they are made."
  ([p attributes] (read-attributes p attributes nil))
  ([p attributes opts]
   (let [key-fn (or (:key-fn opts) keyword)]
     (reduce-kv (fn [m k v] (assoc m (key-fn k) v)) {} (read-attributes* p attributes opts)))))

(defn get-attribute
  "The value of one attribute, such as \"size\" or \"posix:permissions\"."
  ([p attribute] (get-attribute p attribute nil))
  ([p attribute opts]
   (let [colon (string/index-of attribute ":")
         n (if colon (subs attribute (+ colon 1)) attribute)]
     (get (read-attributes* p attribute opts) n))))

(defn set-last-modified-time
  "Sets when the file was last changed, in milliseconds, and gives the path."
  ([p time] (set-last-modified-time p time nil))
  ([p time opts]
   (os/set-times p nil time (not (:nofollow-links opts)))
   p))

(defn set-attribute
  "Sets lastModifiedTime, lastAccessTime or posix:permissions, and gives the path."
  ([p attribute value] (set-attribute p attribute value nil))
  ([p attribute value opts]
   (let [colon (string/index-of attribute ":")
         n (if colon (subs attribute (+ colon 1)) attribute)]
     (cond
       (= n "lastModifiedTime")
         (set-last-modified-time p value opts)
       (= n "lastAccessTime")
         (do (os/set-times p value nil (not (:nofollow-links opts))) p)
       (= n "permissions")
         (set-posix-file-permissions p value)
       :else
         (throw (ex-info "this attribute cannot be set" {:attribute attribute}))))))

;; Links and real paths

(defn read-link
  "Where the symbolic link points to."
  [sym-link-path]
  (os/readlink sym-link-path))

(defn real-path
  "The path with every link resolved. The file must be there."
  ([p] (real-path p nil))
  ([p opts]
   (if (:nofollow-links opts)
     (do (stat! p opts) (normalize (absolutize p)))
     (os/realpath p))))

(defn canonicalize
  "Like real-path, for a file that need not be there."
  ([p] (canonicalize p nil))
  ([p opts]
   (let [abs (normalize (absolutize p))]
     (if (:nofollow-links opts)
       abs
       (loop [dir abs
              tail []]
         (cond
           (exists? dir)
             (let [real (os/realpath dir)] (if (seq tail) (apply path real tail) real))
           (nil? (parent dir))
             abs
           :else
             (recur (parent dir) (into [(file-name dir)] tail))))))))

;; Making things

(defn create-dir
  "Makes one directory. The parents must be there."
  ([dir] (create-dir dir nil))
  ([dir opts] (os/mkdir dir (mode-option opts)) dir))

(defn create-dirs
  "Makes a directory and its parents. It is no error when it is there."
  ([dir] (create-dirs dir nil))
  ([dir opts] (os/mkdirs dir (mode-option opts)) dir))

(defn create-file
  "Makes an empty file. It is an error when it is there."
  ([file] (create-file file nil))
  ([file opts] (os/create-file file (mode-option opts)) file))

(defn create-sym-link [link target-path] (os/symlink target-path link) link)
(defn create-link [link existing-file] (os/hardlink existing-file link) link)

(defn create-temp-dir
  "Makes a directory with a name that nothing has. Options: :dir, :prefix and
  :posix-file-permissions. Nothing deletes it."
  ([] (create-temp-dir nil))
  ([opts]
   (let [base (or (:dir opts) (:path opts) (temp-dir))
         mode (or (mode-option opts) 448)]
     (loop [tries 0]
       (let [candidate (path base (str (or (:prefix opts) "") (os/random-hex 16)))
             made (try (os/mkdir candidate mode)
                       candidate
                       (catch e (if (and (= (:error e) :FileExists) (< tries 10)) nil (throw e))))]
         (if made made (recur (+ tries 1))))))))

(defn create-temp-file
  "Makes an empty file with a name that nothing has. Options: :dir, :prefix,
  :suffix and :posix-file-permissions. Nothing deletes it."
  ([] (create-temp-file nil))
  ([opts]
   (let [base (or (:dir opts) (:path opts) (temp-dir))
         mode (or (mode-option opts) 384)]
     (loop [tries 0]
       (let [candidate
             (path base (str (or (:prefix opts) "") (os/random-hex 16) (or (:suffix opts) "")))
             made (try (os/create-file candidate mode)
                       candidate
                       (catch e (if (and (= (:error e) :FileExists) (< tries 10)) nil (throw e))))]
         (if made made (recur (+ tries 1))))))))

(defn touch
  "Sets the last modified time (:time, or now), and makes the file when it is not there."
  ([p] (touch p nil))
  ([p opts]
   (when-not (exists? p opts) (os/spit p ""))
   (os/set-times p nil (or (:time opts) (os/time)) (not (:nofollow-links opts)))
   p))

;; Deleting

(defn delete
  "Deletes a file, a link or an empty directory. It is an error when it is not there."
  [p]
  (os/remove p)
  nil)

(defn delete-if-exists
  "Like delete. Gives true when something was deleted."
  [p]
  (if (os/lstat p)
    (do (os/remove p) true)
    false))

(defn- make-deletable [p]
  (when (= :directory (:type (os/lstat p)))
    (os/chmod p 448)
    (doseq [n (os/list-dir p)] (make-deletable (path p n)))))

(defn delete-tree
  "Deletes a directory and what is in it, like rm -rf. Gives the path, or nil when it
  was not there. With :force, read-only directories go too."
  ([root-path] (delete-tree root-path nil))
  ([root-path opts]
   (when (os/lstat root-path)
     (when (:force opts) (make-deletable root-path))
     (os/rm-rf root-path)
     root-path)))

;; Copying and moving

(defn copy
  "Copies a file to `target-path`, or into it when it is a directory. Gives the new
  path. Options: :replace-existing, :copy-attributes and :nofollow-links."
  ([source target-path] (copy source target-path nil))
  ([source target-path {:keys [replace-existing copy-attributes nofollow-links]}]
   (let [target
         (if (directory? target-path) (path target-path (file-name source)) (path target-path))
         st (stat! source {:nofollow-links nofollow-links})]
     (when (and (os/lstat target) (not replace-existing)) (throw-error :FileExists target))
     (cond
       (= :link (:type st))
         (do (when (os/lstat target) (os/remove target))
             (os/symlink (os/readlink source) target))
       (= :directory (:type st))
         (when-not (directory? target) (os/mkdir target))
       :else
         (os/copy-file source target true))
     (when (and copy-attributes (not= :link (:type st)))
       (os/chmod target (:mode st))
       (os/set-times target (:accessed st) (:modified st)))
     target)))

(defn copy-tree
  "Copies a directory and what is in it to `target-dir`. Gives `target-dir`.
  The options of copy work, and :posix-file-permissions for `target-dir`."
  ([source-dir target-dir] (copy-tree source-dir target-dir nil))
  ([source-dir target-dir opts]
   (when-not (directory? source-dir opts) (throw-error :NotDir source-dir))
   (os/mkdirs target-dir (mode-option opts))
   (doseq [n (os/list-dir source-dir)]
     (let [from (path source-dir n)
           to (path target-dir n)]
       (if (and (directory? from) (not (and (:nofollow-links opts) (sym-link? from))))
         (copy-tree from to opts)
         (copy from to opts))))
   target-dir))

(defn move
  "Moves a file or directory to `target-path`, or into it when it is a directory.
  Gives the new path. Options: :replace-existing and :atomic-move."
  ([source target-path] (move source target-path nil))
  ([source target-path {:keys [replace-existing]}]
   (let [target
         (if (directory? target-path) (path target-path (file-name source)) (path target-path))]
     (when (and (os/lstat target) (not replace-existing)) (throw-error :FileExists target))
     (try (os/rename source target)
          (catch e
            ;; Another file system: copy, and then delete.
            (if (= (:error e) :CrossDevice)
              (do (if (directory? source)
                    (copy-tree source target {:replace-existing true :copy-attributes true})
                    (copy source target {:replace-existing true :copy-attributes true}))
                  (delete-tree source))
              (throw e))))
     target)))

;; Reading and writing

(defn slurp
  "The text of the file."
  ([file] (os/slurp file))
  ([file opts] (os/slurp file)))

(defn spit
  "Writes `content` to the file. With :append, adds to it."
  ([file content] (os/spit file content))
  ([file content opts]
   (if (:append opts) (os/spit file content :append true) (os/spit file content))))

(defn read-all-bytes [file] (os/slurp file))

(defn read-all-lines
  "The lines of the file, as a vector, without the line ends."
  ([file] (read-all-lines file nil))
  ([file opts]
   (let [text (os/slurp file)]
     (if (= text "")
       []
       (let [lines (string/split text "\n" -1)
             lines (if (= (last lines) "") (vec (butlast lines)) lines)]
         (mapv (fn [l] (if (string/ends-with? l "\r") (subs l 0 (- (count l) 1)) l)) lines))))))

(defn write-bytes
  "Writes the string to the file, and gives the path. With :append, adds to it."
  ([file bytes] (write-bytes file bytes nil))
  ([file bytes opts]
   (if (:append opts) (os/spit file bytes :append true) (os/spit file bytes))
   file))

(defn write-lines
  "Writes the lines, each with a line end, and gives the path."
  ([file lines] (write-lines file lines nil))
  ([file lines opts]
   (write-bytes file (string/join "" (map (fn [l] (str l "\n")) lines)) opts)))

(defn update-file
  "Sets the text of the file to (f old-text & xs), and gives the new text.
  The second argument may be an options map."
  [file & args]
  (let [[opts f & xs] (if (map? (first args)) args (cons {} args))
        new-text (apply f (os/slurp file) xs)]
    (os/spit file new-text)
    new-text))

;; Looking at directories

(defn list-dir
  "The paths in the directory. `glob-or-accept` is a glob for the names, or a
  function of the path that says whether to keep it."
  ([dir] (list-dir dir nil))
  ([dir glob-or-accept]
   (let [entries (mapv (fn [n] (path dir n)) (os/list-dir dir))]
     (cond
       (nil? glob-or-accept)
         entries
       (string? glob-or-accept)
         (filterv (fn [p] (string/glob-match? glob-or-accept (file-name p))) entries)
       :else
         (filterv glob-or-accept entries)))))

(defn list-dirs
  "Like list-dir, for several directories."
  [dirs glob-or-accept]
  (vec (mapcat (fn [d] (list-dir d glob-or-accept)) dirs)))

(defn- matching [root matcher opts]
  (let [hidden (:hidden opts)
        follow (:follow-links opts)
        recursive (:recursive opts)
        limit (or (:max-depth opts) 2147483647)
        found (atom [])
        walk (fn walk [dir prefix depth]
               (doseq [n (os/list-dir dir)]
                 (when (or hidden (not (string/starts-with? n ".")))
                   (let [full (path dir n)
                         rel (if (= prefix "") n (str prefix "/" n))]
                     (when (matcher rel n) (swap! found conj full))
                     (when (and recursive
                                (< depth limit)
                                (directory? full {:nofollow-links (not follow)}))
                       (walk full rel (+ depth 1)))))))]
    (walk root "" 1)
    @found))

(defn match
  "The paths below `root-dir` that the pattern matches, on the path and on the
  name. The pattern starts with glob:. Options: :hidden, :follow-links,
  :recursive and :max-depth."
  ([root-dir pattern] (match root-dir pattern nil))
  ([root-dir pattern opts]
   (cond
     (string/starts-with? pattern "regex:")
       (throw (ex-info "regex patterns are not supported, use glob:" {:pattern pattern}))
     (string/starts-with? pattern "glob:")
       (let [body (subs pattern 5)]
         (matching root-dir
                   (fn [rel n] (or (string/glob-match? body rel) (string/glob-match? body n)))
                   opts))
     :else
       (throw (ex-info "the pattern must start with glob:" {:pattern pattern})))))

(defn glob
  "The paths below `root-dir` that the glob pattern matches. A pattern with ** or /
  looks in all subdirectories. One that starts with a dot matches hidden files.
  Options: :hidden, :follow-links, :recursive and :max-depth."
  ([root-dir pattern] (glob root-dir pattern nil))
  ([root-dir pattern opts]
   (let [recursive (if (contains? opts :recursive)
                     (:recursive opts)
                     (or (string/includes? pattern "**") (string/includes? pattern "/")))
         hidden (if (contains? opts :hidden) (:hidden opts) (string/starts-with? pattern "."))]
     (match root-dir (str "glob:" pattern) (assoc opts :recursive recursive :hidden hidden)))))

(defn walk-file-tree
  "Visits `root-path` and what is below it. The options :pre-visit-dir,
  :post-visit-dir, :visit-file and :visit-file-failed are functions. The first
  two get the directory and its attributes (or an error), the others the file
  and its attributes (or an error). Each gives :continue, :skip-subtree,
  :skip-siblings or :terminate. Also :follow-links and :max-depth."
  [root-path opts]
  (let [{:keys [pre-visit-dir post-visit-dir visit-file visit-file-failed follow-links max-depth]}
        opts
        pre (or pre-visit-dir (constantly :continue))
        post (or post-visit-dir (constantly :continue))
        visit (or visit-file (constantly :continue))
        failed (or visit-file-failed (constantly :continue))
        limit (or max-depth 2147483647)
        check (fn [r]
                (if (some (fn [k] (= k r)) [:continue :skip-subtree :skip-siblings :terminate])
                  r
                  (throw
                   (ex-info
                    "a visitor must give :continue, :skip-subtree, :skip-siblings or :terminate"
                    {:gave r}))))
        walk (fn walk [p depth]
               (let [st (if follow-links (os/stat p) (os/lstat p))]
                 (cond
                   (nil? st)
                     (check (failed p {:error :FileNotFound :path p}))
                   (and (= :directory (:type st)) (< depth limit))
                     (let [r (check (pre p st))]
                       (case r
                         :continue
                           (let [end (loop [names (seq (os/list-dir p))]
                                       (if names
                                         (let [c (walk (path p (first names)) (+ depth 1))]
                                           (cond
                                             (= c :terminate)
                                               :terminate
                                             (= c :skip-siblings)
                                               :continue
                                             :else
                                               (recur (next names))))
                                         :continue))]
                             (if (= end :terminate) :terminate (check (post p nil))))
                         :skip-subtree
                           :continue
                         :skip-siblings
                           :skip-siblings
                         :terminate
                           :terminate))
                   :else
                     (check (visit p st)))))]
    (walk root-path 0)
    root-path))

(defn- files-below [p]
  (let [st (os/lstat p)]
    (cond
      (nil? st)
        []
      (= :directory (:type st))
        (vec (mapcat (fn [n] (files-below (path p n))) (os/list-dir p)))
      (= :file (:type st))
        [p]
      :else
        [])))

(defn modified-since
  "The regular files in `path-set` (a path or a collection of paths, directories are
  searched) that changed after `anchor-path`. For a directory as the anchor, that is
  the latest change of a file in it."
  [anchor-path path-set]
  (let [anchor (reduce max 0 (map last-modified-time (files-below anchor-path)))
        roots (if (string? path-set) [path-set] path-set)]
    (filterv (fn [f] (> (last-modified-time f) anchor)) (mapcat files-below roots))))

;; Programs

(defn which-all
  "Every executable file with the name `program` in the directories of PATH, or in
  the :paths of the options. A program with a / in it is only looked for as it is."
  ([program] (which-all program nil))
  ([program opts]
   (let [candidates (if (string/includes? program "/")
                      [program]
                      (map (fn [d] (path d program))
                           (remove empty? (or (:paths opts) (exec-paths)))))]
     (filterv (fn [c] (and (regular-file? c) (executable? c))) candidates))))

(defn which
  "The first executable file with the name `program`, or nil."
  ([program] (which program nil))
  ([program opts] (first (which-all program opts))))

(defmacro with-temp-dir
  "(with-temp-dir [dir opts] body...) runs body with `dir` a new temporary directory,
  and deletes it afterwards, unless the options have :keep."
  [[sym & more] & body]
  `(let [opts# ~(or (first more) {})
         ~sym (create-temp-dir opts#)]
     (try ~@body
          (finally (when-not (:keep opts#) (delete-tree ~sym))))))
