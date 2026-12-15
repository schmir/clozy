The reader drops metadata. ::kw is a keyword of the current namespace, and
::alias/kw one of the namespace of the alias.

  $ . "$TESTDIR/../setup.sh"
  $ mkdir -p lib/app
  $ printf '(ns app.other)\n' > lib/app/other.clj
  $ cat > main.clj <<'EOF'
  > (ns app.main (:require [app.other :as o]))
  > (def ^:const limit 10)
  > (defn ^:private ^{:doc "twice"} twice [^long x] (* 2 x))
  > (println limit (twice 4) ::k ::o/k (= ::k :app.main/k) '[::k {::k 1}])
  > EOF
  $ clozy run -I lib main.clj
  10 8 :app.main/k :app.other/k true [:app.main/k {:app.main/k 1}]

clozy has no vars, or #inst or #uuid values. #'x reads as (var x), and
#inst and #uuid as code that raises :Unsupported. They fail only when they
run, so the rest of a file still works. #"re" reads as (re-pattern "re"),
which makes a regular expression.

  $ cat > unsupported.clj <<'EOF'
  > (defn f [] 1)
  > (println (try #'f (catch e (:message e))) (try #inst "2020" (catch e (:message e))) (try #uuid "0-0" (catch e (:message e))))
  > (println (try #"a\d+\"b" (catch e (:message e))) (pr-str '#"a\d"))
  > (ns user (:require [clojure.edn :as edn]))
  > (println (pr-str (edn/read-string "[#'x #\"a\\d\"]")))
  > EOF
  $ clozy run unsupported.clj
  Unsupported: var Unsupported: #inst Unsupported: #uuid
  a\d+\"b (re-pattern "a\\d")
  [(var x) (re-pattern "a\\d")]

In a branch of a reader conditional that is not taken, a tagged value
reads without a meaning and is dropped, as in Clojure. Elsewhere, a tag
other than #inst and #uuid is an error.

  $ printf '(println #?(:cljs #js {:a 1} :jank #cpp (f) :default :taken) [1 #?@(:cljs [#my/tag 2] :default [3])])\n' > tags.clj
  $ clozy run tags.clj
  :taken [1 3]
  $ printf '(println #foo 1)\n' > bad.clj
  $ clozy run bad.clj
  compile error: bad.clj:1:10: Unsupported: the reader does not support #f
  [1]
  $ printf '(println ::nope/k)\n' > bad2.clj
  $ clozy run bad2.clj
  compile error: bad2.clj:1:1: BadForm: ::nope/k has no namespace or alias nope
  [1]
