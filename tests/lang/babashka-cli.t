  $ . "$TESTDIR/../setup.sh"

babashka.cli parses arguments.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [babashka.cli :as cli]))
  > (defn t [label f] (println label (try (f) (catch e [:ERR (or (ex-message e) (:message e) (:error e))]))))
  > (defn pa [args & [opts]] (cli/parse-args args (or opts {})))
  > (t "leading args" (fn [] [(pa ["foo" "--bar" "1"]) (pa ["git" "status" "-s"])]))
  > (t "alias" (fn [] (pa ["-p" "8080"] {:alias {:p :port} :coerce {:port :long}})))
  > (t "=" (fn [] [(pa ["--foo=bar"]) (pa ["--header=k=v"]) (pa ["--n=-5"])]))
  > (t "flags" (fn [] [(pa ["--verbose"]) (pa ["--no-verbose"]) (pa ["-abc"]) (pa ["--a" "--b"])]))
  > (t "bool then positional" (fn [] (pa ["--verbose" "x"] {:coerce {:verbose :boolean}})))
  > (t "bool true/false" (fn [] [(pa ["--v" "false"] {:coerce {:v :boolean}}) (pa ["-v" "true" "x"] {:coerce {:v :boolean}})]))
  > (t "bool =" (fn [] [(pa ["--v=false" "x"] {:coerce {:v :boolean}}) (pa ["--v=true"] {:coerce {:v :boolean}})]))
  > (t "err bool =" (fn [] (pa ["--v=no" "x"] {:coerce {:v :boolean}})))
  > (t "no coerce consumes" (fn [] (pa ["--force" "ssh://foo"])))
  > (t "collection" (fn [] [(pa ["--paths" "src" "test"] {:coerce {:paths []}})
  >                         (pa ["--paths" "src" "--paths" "test"] {:coerce {:paths []}})
  >                         (pa ["--paths" "src" "test" "--" "ssh://foo"] {:coerce {:paths []}})
  >                         (pa ["--paths" "src" "--paths" "test" "x"] {:coerce {:paths []} :repeated-opts true})
  >                         (pa ["--ids" "1" "2" "3"] {:coerce {:ids [:long]}})
  >                         (pa ["--ids" "1" "2"] {:coerce {:ids #{:long}}})]))
  > (t "negative" (fn [] [(pa ["--offset" "-5"]) (pa ["-5"]) (pa ["-"]) (pa ["--x" "1" "--" "--y" "z"])]))
  > (t "-ba x" (fn [] [(pa ["-ba" "x"] {:coerce {:a :string :b :boolean}}) (pa ["-fbar"] {:coerce {:f :string}}) (pa ["-f=bar"] {:coerce {:f :string}})]))
  > (t "args->opts" (fn [] [(pa ["add" "x.txt" "--force"] {:args->opts [:cmd :file]})
  >                        (pa ["x" "y" "z"] {:args->opts [:a :b]})
  >                        (pa ["--force" "x" "y"] {:args->opts [:file] :coerce {:force :boolean}})
  >                        (pa ["a" "b" "c"] {:args->opts (cons :first (repeat 5 :rest)) :coerce {:rest []}})]))
  > (t "coerce kinds" (fn [] (pa ["--a" "1" "--b" "2.5" "--c" "x" "--d" ":k" "--e" "[1 2]" "--f" "yes"]
  >                               {:coerce {:a :long :b :double :c :symbol :d :keyword :e :edn :f :string}})))
  > (t "auto" (fn [] (pa ["--a" "007" "--b" "1e3" "--c" "nil" "--d" ":a/b" "--e" "1abc" "--f" "-3" "--g" "true"])))
  > (t "defaults" (fn [] [(pa [] {:exec-args {:a 1}}) (pa ["--a" "2"] {:exec-args {:a 1}}) (pa [] {:spec {:x {:default 5 :coerce :long}}})]))
  > (t "spec" (fn [] (pa ["-d" "3" "--bare"] {:spec {:depth {:alias :d :coerce :long :desc "Depth"} :bare {:coerce :boolean}}})))
  > (t "err coerce" (fn [] (pa ["--port" "abc"] {:coerce {:port :long}})))
  > (t "err missing value" (fn [] (pa ["--port"] {:coerce {:port :long}})))
  > (t "err negation" (fn [] (pa ["--no-port"] {:coerce {:port :long}})))
  > (t "err unknown coercion" (fn [] (pa ["--x" "1"] {:coerce {:x :bogus}})))
  > (t "err restrict" (fn [] (pa ["--x" "1" "--y"] {:spec {:x {:coerce :long}} :restrict true})))
  > (t "err restrict-args" (fn [] (pa ["a" "b"] {:args->opts [:a] :restrict-args true})))
  > (t "err require" (fn [] (pa [] {:spec {:depth {:require true}}})))
  > (t "err validate" (fn [] (pa ["--n" "0"] {:coerce {:n :long} :validate {:n pos?}})))
  > (t "err enum" (fn [] (pa ["--env" "x"] {:spec {:env {:coerce :keyword :enum [:dev :prod]}}})))
  > (t "enum ok" (fn [] (pa ["--env" "prod"] {:spec {:env {:coerce :keyword :enum [:dev :prod]}}})))
  > (t "err cluster" (fn [] (pa ["-a-b"])))
  > (t "error-fn" (fn [] (pa ["--n" "x"] {:coerce {:n :long} :error-fn (fn [d] (throw (ex-info (str "custom:" (:cause d) ":" (:option d) ":" (:flag d)) d)))})))
  > (t "alias conflict" (fn [] (pa [] {:spec {:a {:alias :x} :b {:alias :x}}})))
  > EOF
  $ clozy run test.clj
  leading args [{:opts {}, :args [foo --bar 1]} {:opts {}, :args [git status -s]}]
  alias {:opts {:port 8080}}
  = [{:opts {:foo bar}} {:opts {:header k=v}} {:opts {:n -5}}]
  flags [{:opts {:verbose true}} {:opts {:verbose false}} {:opts {:a true, :b true, :c true}} {:opts {:a true, :b true}}]
  bool then positional {:opts {:verbose true}, :args [x]}
  bool true/false [{:opts {:v true}, :args [false]} {:opts {:v true}, :args [true x]}]
  bool = [{:opts {:v false}, :args [x]} {:opts {:v true}}]
  err bool = [:ERR Invalid value for option --v: cannot transform input "no" to boolean]
  no coerce consumes {:opts {:force ssh://foo}}
  collection [{:opts {:paths [src test]}} {:opts {:paths [src test]}} {:opts {:paths [src test]}, :args [ssh://foo]} {:opts {:paths [src test]}, :args [x]} {:opts {:ids [1 2 3]}} {:opts {:ids #{1 2}}}]
  negative [{:opts {:offset -5}} {:opts {}, :args [-5]} {:opts {}, :args [-]} {:opts {:x 1}, :args [--y z]}]
  -ba x [{:opts {:b true, :a x}} {:opts {:f bar}} {:opts {:f bar}}]
  args->opts [{:opts {:cmd add, :file x.txt, :force true}} {:opts {:a x, :b y}, :args [z]} {:opts {:force true, :file x}, :args [y]} {:opts {:first a, :rest [b c]}}]
  coerce kinds {:opts {:a 1, :b 2.5, :c x, :d :k, :e [1 2], :f yes}}
  auto {:opts {:a 7, :b 1000.0, :c nil, :d :a/b, :e 1abc, :f -3, :g true}}
  defaults [{:opts {:a 1}} {:opts {:a 2}} {:opts {:x 5}}]
  spec {:opts {:depth 3, :bare true}}
  err coerce [:ERR Invalid value for option --port: cannot transform input "abc" to long]
  err missing value [:ERR Missing value for option --port]
  err negation [:ERR Negation --no-port invalid for option --port]
  err unknown coercion [:ERR Invalid value for option --x: unknown coercion keyword :bogus]
  err restrict [:ERR Unknown option: --y]
  err restrict-args [:ERR Unexpected argument: b]
  err require [:ERR Required option: --depth]
  err validate [:ERR Invalid value for option --n: 0]
  err enum [:ERR Invalid value for option --env: :x. Expected one of: dev, prod]
  enum ok {:opts {:env :prod}}
  err cluster [:ERR Interior hyphen in option cluster -a-b]
  error-fn [:ERR custom::coerce::n:--n]
  alias conflict [:ERR Conflicting alias :x between :a and :b]

babashka.cli dispatches and prints help.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [babashka.cli :as cli]))
  > (defn t [label f] (println label (try (f) (catch e [:ERR (or (ex-message e) (:message e) (:error e))]))))
  > (defn show [x] (fn [m] [(:dispatch m) (:opts m) (:args m)]))
  > (def table
  >   [{:cmds ["copy"] :fn (show :copy) :args->opts [:file] :spec {:dry-run {:coerce :boolean}} :cmd-aliases ["cp"] :doc "Copy a file"}
  >    {:cmds ["remote" "add"] :fn (show :add) :args->opts [:name :url] :doc "Add a remote"}
  >    {:cmds ["remote" "ls"] :fn (show :ls)}
  >    {:cmds ["run"] :fn (show :run) :spec {:jobs {:coerce :long :alias :j :desc "Jobs"}} :doc "Run a command"}
  >    {:cmds [] :fn (show :root) :spec {:verbose {:coerce :boolean :inherit true :alias :v :desc "Be loud"} :config {:alias :c :desc "The configuration" :ref "<path>"}}}])
  > (t "copy" (fn [] (cli/dispatch table ["copy" "a.txt" "--dry-run"])))
  > (t "alias" (fn [] (cli/dispatch table ["cp" "a.txt"])))
  > (t "nested" (fn [] (cli/dispatch table ["remote" "add" "origin" "http://x"])))
  > (t "global before" (fn [] (cli/dispatch table ["--config" "my.edn" "-v" "run" "--jobs" "3" "git" "status" "-s"])))
  > (t "global after (inherit)" (fn [] (cli/dispatch table ["run" "-v" "-j" "2" "ls" "-la"])))
  > (t "root fn" (fn [] (cli/dispatch table ["--verbose" "stray"])))
  > (t "rest after cmd" (fn [] (cli/dispatch table ["run" "git" "-C" "x" "--jobs" "9"])))
  > (t "no match" (fn [] (cli/dispatch [{:cmds ["a"] :fn identity}] ["bogus"])))
  > (t "input exhausted" (fn [] (cli/dispatch [{:cmds ["remote" "add"] :fn identity}] ["remote"])))
  > (t "option error" (fn [] (cli/dispatch table ["run" "--jobs" "x"])))
  > (t "exec-fn" (fn [] (cli/dispatch [{:cmds ["go"] :exec-fn (fn [o] [:exec o]) :spec {:n {:coerce :long}}}] ["go" "--n" "4"])))
  > (t "tree" (fn [] (cli/dispatch {:spec {:fmt {}} :cmd {"outdated" {:fn (show :outdated)} "cache" {:cmd {"clean" {:fn (show :clean)}}}}} ["--fmt" "edn" "cache" "clean"])))
  > (def opts {:prog "mygit" :help true :exit-fn (fn [m] (throw (ex-info "exit" m)))})
  > (t "help root" (fn [] (cli/dispatch table ["--help"] opts)))
  > (println "-----")
  > (t "help copy" (fn [] (cli/dispatch table ["copy" "-h"] opts)))
  > (println "-----")
  > (t "help run" (fn [] (cli/dispatch table ["run" "--help"] opts)))
  > (println "-----")
  > (t "help nested" (fn [] (cli/dispatch table ["remote" "--help"] opts)))
  > (println "-----")
  > (t "help error unknown" (fn [] (cli/dispatch table ["bogus"] opts)))
  > (t "help error option" (fn [] (cli/dispatch table ["run" "--jobs" "x"] opts)))
  > (t "help wins over error" (fn [] (cli/dispatch [{:cmds ["a"] :fn identity :spec {:x {:require true}}}] ["a" "--help"] opts)))
  > (println (cli/format-opts {:spec [[:from {:ref "<format>" :desc "The input format. <format> can be edn, json or transit." :coerce :keyword :alias :i :default :edn :default-desc "edn"}]
  >                                   [:to {:ref "<format>" :desc "The output format." :alias :o :default :json}]
  >                                   [:paths {:coerce [] :default ["src" "test"]}]
  >                                   [:pretty {:desc "Pretty-print output." :alias :p}]]}))
  > EOF
  $ clozy run test.clj
  copy [[copy] {:file a.txt, :dry-run true} []]
  alias [[copy] {:file a.txt} []]
  nested [[remote add] {:name origin, :url http://x} []]
  global before [[run] {:config my.edn, :verbose true, :jobs 3} [git status -s]]
  global after (inherit) [[run] {:verbose true, :jobs 2} [ls -la]]
  root fn [[] {:verbose true} [stray]]
  rest after cmd [[run] {} [git -C x --jobs 9]]
  no match [:ERR Unknown command: bogus]
  input exhausted [:ERR No command given.]
  option error [:ERR Invalid value for option --jobs: cannot transform input "x" to long]
  exec-fn [:exec {:n 4}]
  tree [[cache clean] {:fmt edn} []]
  Usage: mygit [options] <command>
  
  Commands:
    copy    Copy a file
    remote
    run     Run a command
  
  Options:
    -v, --verbose        Be loud
    -c, --config <path>  The configuration
    -h, --help           Show this help
  
  Run "mygit <command> --help" for more information on a command.
  help root nil
  -----
  Usage: mygit copy [options] [<file>]
  
  Copy a file
  
  Aliases: cp
  
  Options:
        --dry-run
    -h, --help     Show this help
  
  Inherited options:
    -v, --verbose  Be loud
  
  Run "mygit --help" for global options.
  help copy nil
  -----
  Usage: mygit run [options]
  
  Run a command
  
  Options:
    -j, --jobs  Jobs
    -h, --help  Show this help
  
  Inherited options:
    -v, --verbose  Be loud
  
  Run "mygit --help" for global options.
  help run nil
  -----
  Usage: mygit remote [options] <command>
  
  Commands:
    add  Add a remote
    ls
  
  Options:
    -h, --help  Show this help
  
  Inherited options:
    -v, --verbose  Be loud
  
  Run "mygit remote <command> --help" for more information on a command.
  
  Run "mygit --help" for global options.
  help nested nil
  -----
  help error unknown [[] {} [bogus]]
  Error: Invalid value for option --jobs: cannot transform input "x" to long
  
  Usage: mygit run [options]
  
  Run "mygit run --help" for more information.
  help error option [:ERR exit]
  Usage: mygit a [options]
  
  Options:
        --x     (required)
    -h, --help  Show this help
  help wins over error nil
    -i, --from <format>  The input format. <format> can be edn, json or transit.
                         (default: edn)
    -o, --to <format>    The output format. (default: :json)
        --paths          (default: [src test])
    -p, --pretty         Pretty-print output.

babashka.cli with the options of herd.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [babashka.cli :as cli]))
  > (defn t [label f] (println label (try (f) (catch e [:ERR (or (ex-message e) (:message e) (:error e))]))))
  > (def selecting
  >   [[:at {:alias :C :ref "PATH" :desc "Select repositories using PATH as the working location." :coerce :string}]
  >    [:all-anchors {:alias :a :coerce :boolean :desc "Consider repositories from every configuration anchor."}]
  >    [:filter {:alias :f :ref "NAME" :coerce [:string] :desc "Select only repositories kept by the named filter."}]
  >    [:exclude {:alias :x :ref "NAME" :coerce [:string]}]])
  > (def run-spec (into selecting [[:jobs {:alias :j :ref "N" :coerce :long :validate pos? :desc "Run at most N repository operations at the same time."}]
  >                                [:show-output {:ref "WHEN" :coerce :keyword :enum [:never :on-failure :on-success :always]}]]))
  > (def top-spec [[:config {:alias :c :ref "PATH" :coerce :string :desc "Read the configuration from PATH."}]
  >                [:version {:alias :V :coerce :boolean :desc "Show the version and exit."}]])
  > (defn handler [name] (fn [m] [name (:dispatch m) (:opts m) (:args m)]))
  > (def table
  >   [{:cmds ["run"] :fn (handler :run) :spec run-spec :doc "Run a command in each configured repository."}
  >    {:cmds ["list"] :fn (handler :list) :spec selecting :doc "Print the configured repositories."}
  >    {:cmds ["status"] :fn (handler :config-command) :spec run-spec :doc "A command from the configuration."}   ; config-defined
  >    {:cmds [] :fn (handler :top) :spec top-spec :restrict-args false}])
  > (def o {:prog "herd" :help true :exit-fn (fn [m] (throw (ex-info "exit" m))) :restrict true})
  > (t "run" (fn [] (cli/dispatch table ["-c" "/etc/herd" "run" "-f" "a" "-f" "b" "-x" "c" "-j" "4" "git" "status" "-s"] (assoc o :repeated-opts true))))
  > (t "-hV" (fn [] (cli/parse-args ["-hV"] {:spec top-spec :coerce {:h :boolean}})))
  > (t "--flag=no" (fn [] (cli/dispatch table ["list" "--all-anchors=no"] o)))
  > (t "jobs invalid" (fn [] (cli/dispatch table ["run" "--jobs" "0" "ls"] o)))
  > (t "show-output enum" (fn [] (cli/dispatch table ["run" "--show-output" "sometimes" "ls"] o)))
  > (t "unknown option" (fn [] (cli/dispatch table ["run" "--nope" "ls"] o)))
  > (t "dyn cmd" (fn [] (cli/dispatch table ["status" "-a"] o)))
  > (t "version" (fn [] (cli/dispatch table ["-V"] o)))
  > (t "top help" (fn [] (cli/dispatch table ["--help"] o)))
  > EOF
  $ clozy run test.clj
  run [:run [run] {:config /etc/herd, :filter [a b], :exclude [c], :jobs 4} [git status -s]]
  -hV {:opts {:h true, :version true}}
  Error: Invalid value for option --all-anchors: cannot transform input "no" to boolean
  
  Usage: herd list [options]
  
  Run "herd list --help" for more information.
  --flag=no [:ERR exit]
  Error: Invalid value for option --jobs: 0
  
  Usage: herd run [options]
  
  Run "herd run --help" for more information.
  jobs invalid [:ERR exit]
  Error: Invalid value for option --show-output: :sometimes. Expected one of: never, on-failure, on-success, always
  
  Usage: herd run [options]
  
  Run "herd run --help" for more information.
  show-output enum [:ERR exit]
  Error: Unknown option: --nope
  
  Usage: herd run [options]
  
  Run "herd run --help" for more information.
  unknown option [:ERR exit]
  dyn cmd [:config-command [status] {:all-anchors true} []]
  version [:top [] {:version true} []]
  Usage: herd [options] <command>
  
  Commands:
    run     Run a command in each configured repository.
    list    Print the configured repositories.
    status  A command from the configuration.
  
  Options:
    -c, --config PATH  Read the configuration from PATH.
    -V, --version      Show the version and exit.
    -h, --help         Show this help
  
  Run "herd <command> --help" for more information on a command.
  top help nil
