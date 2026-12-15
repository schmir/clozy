; A command line with subcommands, in the style of babashka.cli.
;   clozy run examples/cli.clj --help
;   clozy run examples/cli.clj greet --name World --times 2 -v
;   clozy run examples/cli.clj add 1 2 3
(ns user
  (:require [babashka.cli :as cli]))

(defn greet [{:keys [opts]}]
  (dotimes [_ (:times opts)]
    (println (str "Hello, " (:name opts) (when (:verbose opts) "!!")))))

(defn add [{:keys [opts]}]
  (println (reduce + (:n opts))))

(def table
  [{:cmds ["greet"]
    :fn greet
    :doc "Say hello."
    :spec {:name {:alias :n :ref "<who>" :default "you" :desc "Who to greet."}
           :times {:coerce :long :default 1 :validate pos? :desc "How often."}}}
   {:cmds ["add"]
    :fn add
    :doc "Add numbers."
    ;; The arguments are bound to :n, one after the other, and collected.
    :args->opts (repeat 64 :n)
    :coerce {:n [:long]}}
   {:cmds []
    :fn (fn [_] (println "Try --help."))
    :spec {:verbose {:alias :v :coerce :boolean :inherit true :desc "Be loud."}}}])

(cli/dispatch table (command-line-args) {:prog "cli.clj" :help true})
