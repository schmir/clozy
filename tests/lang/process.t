  $ . "$TESTDIR/../setup.sh"

Run a program and collect its output.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clozy.process :as p] [clojure.string :as str]))
  > (def env {"PATH" "/bin:/usr/bin" "FOO" "bar"})
  > (defn sh [script] (p/capture ["sh" "-c" script] {:env env}))
  > (println (sh "echo out; echo err >&2; exit 3"))
  > (println (:out (p/capture ["sh" "-c" "pwd"] {:env env :cwd "/"})))
  > (println (:out (sh "echo $FOO")))
  > (println (:status (sh "kill -9 $$")))
  > (println (count (:out (sh "i=0; while [ $i -lt 5000 ]; do echo 0123456789012345678901234567890123456789; i=$((i+1)); done"))))
  > (println (try (p/capture ["clozy-no-such-program"] {:env env}) (catch e (:error e))))
  > (println (try (p/capture ["sh"] {:env env :cwd "/clozy/no/such"}) (catch e (:error e))))
  > EOF
  $ clozy run test.clj
  {:status 3, :out out
  , :err err
  }
  /
  
  bar
  
  137
  205000
  :FileNotFound
  :FileNotFound

A program gets text as input, and its output can stay out of the result.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clozy.process :as p] [clojure.string :as str]))
  > (def env {"PATH" "/bin:/usr/bin"})
  > (defn run [args opts] (p/capture args (assoc opts :env env)))
  > (defn sh [script opts] (run ["sh" "-c" script] opts))
  > (def echo-back "while IFS= read -r l; do echo \"got:$l\"; done")
  > (println (:out (sh echo-back {:in "hello\nworld\n"})))
  > (println (:out (sh "IFS= read -r l; printf '%s' \"$l\"" {:in "héllo"})))
  > (println (count (:out (sh "IFS= read -r l; printf '%s' \"$l\"" {:in (str/join "" (repeat 20000 "0123456789"))}))))
  > (println (:status (sh "exit 3" {:in (str/join "" (repeat 200000 "0123456789"))})))
  > (println (sh "echo hidden; echo err >&2" {:out :null}))
  > (println (sh "echo hidden; echo err >&2" {:out :null :err :null}))
  > (println (p/run ["sh" "-c" "echo hidden; echo hidden2 >&2; exit 4"] {:env env :out :null :err :null}))
  > (println (p/run ["sh" "-c" "cat > /dev/null; exit 0"] {:env env :in "ignored" :out :null}))
  > EOF
  $ clozy run test.clj
  got:hello
  got:world
  
  héllo
  200000
  3
  {:status 0, :out nil, :err err
  }
  {:status 0, :out nil, :err nil}
  4
  0

The two steps of capture give the pid while the program runs.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clozy.process :as p] [clojure.string :as str]))
  > (def env {"PATH" "/bin:/usr/bin"})
  > (def opts {:env env :in "hi\n"})
  > (def child (p/start ["sh" "-c" "read l; echo got:$l"] opts))
  > (println (pos? (:pid child)))
  > (println (p/collect child opts))
  > EOF
  $ clozy run test.clj
  true
  {:status 0, :out got:hi
  , :err }
