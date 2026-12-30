In a macro, resolve gives the full symbol of the definition that a name
means where the macro is used, or nil. It finds only the definitions before
that use. A macro also sees &form, the form of the call, and &env, a map
with the names of the locals where it is used.

  $ . "$TESTDIR/../setup.sh"
  $ mkdir -p lib/app
  $ cat > lib/app/util.clj <<'EOF'
  > (ns app.util)
  > (defn helper [] 1)
  > (defmacro where [s] (pr-str (resolve s)))
  > EOF
  $ cat > main.clj <<'EOF'
  > (ns app.main (:require [app.util :as u :refer [where]] [clojure.string :as str]))
  > (defn mine [] 1)
  > (println (where abs) (where mine) (where u/helper) (where str/join) (where when) (where /))
  > (println (where later) (where no-such) (where if))
  > (defn later [] 2)
  > (println (where later))
  > (defmacro info [x] (pr-str [&form (sort (keys &env))]))
  > (let [a 1 b 2] (fn [c] (println (info (+ 1 2)))))
  > ((let [a 1 b 2] (fn [c] (println (info (+ 1 2))))) 3)
  > EOF
  $ clozy run -I lib main.clj
  clojure.core/abs app.main/mine app.util/helper clojure.string/join clojure.core/when clojure.core//
  nil nil nil
  app.main/later
  [(info (+ 1 2)) (a b c)]

The macro when-var-exists of the clojure.core test suite works.

  $ cat > wve.clj <<'EOF'
  > (defmacro when-var-exists [var-sym & body]
  >   (let [cljs? (some? (:ns &env))
  >         exists? (boolean (if cljs? nil (resolve var-sym)))]
  >     (if exists?
  >       `(do ~@body)
  >       `(println "SKIP -" '~var-sym))))
  > (when-var-exists abs (println "abs" (abs -1)))
  > (when-var-exists no-such-fn (println "never"))
  > EOF
  $ clozy run wve.clj
  abs 1
  SKIP - no-such-fn

A running program has no compiler, so resolve is an error there.

  $ printf '(println (try (resolve (quote abs)) (catch e (:error e))))\n' > rt.clj
  $ clozy run rt.clj
  :Unsupported
