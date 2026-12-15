; Program arguments, environment, files and babashka.fs.
;   clozy run examples/files.clj one two
;   clozy build examples/files.clj -o files && ./files one two
(ns files
  (:require [babashka.fs :as fs]
            [clojure.string :as str]))

(println "arguments:" (command-line-args))
(println "HOME is" (getenv "HOME") "and the program runs on" (os/name) (os/arch))

(fs/with-temp-dir [dir]
  (let [src (fs/path dir "src")]
    (fs/create-dirs (fs/path src "util"))
    (fs/spit (fs/path src "main.clj") "(ns main)\n")
    (fs/spit (fs/path src "util" "strings.clj") "(ns util.strings)\n(defn hi [] :hi)\n")
    (fs/write-lines (fs/path dir "notes.txt") ["first" "second" "third"])
    (println "clj files:" (map (fn [p] (fs/relativize dir p)) (fs/glob dir "**.clj")))
    (println "notes:" (fs/read-all-lines (fs/path dir "notes.txt")))
    (println "size of notes.txt:" (fs/size (fs/path dir "notes.txt")) "bytes")
    (println "extension:" (fs/extension (fs/path src "main.clj"))
             "name:" (fs/file-name (fs/path src "main.clj")))
    (fs/copy-tree src (fs/path dir "backup"))
    (println "backup holds:" (map fs/file-name (fs/list-dir (fs/path dir "backup"))))
    (fs/move (fs/path dir "notes.txt") (fs/path dir "notes.old"))
    (println "after the move:" (sort (map fs/file-name (fs/list-dir dir))))
    (println "all files, by walking:"
             (let [seen (atom [])]
               (fs/walk-file-tree dir
                                  {:visit-file (fn [p attrs]
                                                 (swap! seen conj
                                                   (str (fs/relativize dir p) " " (:size attrs)))
                                                 :continue)})
               @seen))))

(try (fs/size "/no/such/file")
     (catch e (println "the error:" (:error e) (:path e))))

(eprintln "this goes to standard error")
(when (seq (command-line-args))
  (println "exiting with the number of arguments")
  (exit (count (command-line-args))))
(println "no arguments, so the exit code is 0")
