require finds app.lib in app/lib.clj below a -I directory. A private
function is not visible from the outside, and a macro of the namespace
works through its alias.

  $ . "$TESTDIR/../setup.sh"
  $ mkdir -p lib/app
  $ cat > lib/app/lib.clj <<'EOF'
  > (ns app.lib)
  > (defn double [x] (* 2 x))
  > (defn- hidden [x] (+ x 1000))
  > (defn visible [x] (hidden x))
  > (defmacro twice [form] `(do ~form ~form))
  > EOF
  $ cat > main.clj <<'EOF'
  > (ns user (:require [app.lib :as lib :refer [visible]]))
  > (defn double [x] (+ x x x))
  > (println (lib/double 4) (double 4) (visible 1))
  > (lib/twice (println "x"))
  > EOF
  $ clozy run -I lib main.clj
  8 12 1001
  x
  x

A function that a macro defines belongs to the namespace where the macro is
used, so later forms of that namespace find it.

  $ mkdir -p lib/mk
  $ printf '(ns mk.gen)\n(defmacro mkfn [n] `(defn ~n [] 42))\n' > lib/mk/gen.clj
  $ printf '(ns app.made (:require [mk.gen :refer [mkfn]]))\n(mkfn made)\n(println (made) (app.made/made))\n' > made.clj
  $ clozy run -I lib made.clj
  42 42
