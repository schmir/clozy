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

A later ns form of the same file can require an earlier one.

  $ cat > two-ns.clj <<'EOF'
  > (ns app.util)
  > (defn helper [] 42)
  > (ns app.main (:require [app.util :as u]))
  > (println (u/helper))
  > EOF
  $ clozy run two-ns.clj
  42

A real cycle between files is still found, and so is a namespace that requires
itself.

  $ mkdir -p cyc
  $ cat > cyc/p.clj <<'EOF'
  > (ns cyc.p (:require [cyc.q]))
  > EOF
  $ cat > cyc/q.clj <<'EOF'
  > (ns cyc.q (:require [cyc.p]))
  > EOF
  $ cat > cyc-main.clj <<'EOF'
  > (ns a)
  > (ns b (:require [cyc.p]))
  > EOF
  $ clozy run cyc-main.clj 2>&1 | head -1
  compile error: cyc/q.clj:1:21: ImportCycle: namespace cyc.p requires itself
  $ cat > self.clj <<'EOF'
  > (ns self (:require [self]))
  > EOF
  $ clozy run self.clj 2>&1 | head -1
  compile error: self.clj:1:20: ImportCycle: namespace self requires itself

The same namespace twice, and a later require of the last namespace of a
library.

  $ cat > twice.clj <<'EOF'
  > (ns twice)
  > (def x 1)
  > (ns twice (:require [twice]))
  > (println :ok)
  > EOF
  $ clozy run twice.clj
  :ok
  $ cat > lib2.clj <<'EOF'
  > (ns lib2)
  > (def y 1)
  > (ns lib2.x)
  > (def z 2)
  > EOF
  $ cat > app2.clj <<'EOF'
  > (ns app2 (:require [lib2]))
  > (require '[lib2.x :as x])
  > (println x/z)
  > EOF
  $ clozy run app2.clj
  2

A name must be defined or declared before another function uses it, as in
Clojure.

  $ cat > use-before.clj <<'EOF'
  > (ns my.app)
  > (defn f [] (g))
  > (defn g [] 1)
  > (println (f))
  > EOF
  $ clozy run use-before.clj 2>&1 | head -1
  compile error: use-before.clj:3:1: UsedBeforeDefinition: g is used before its definition in my.app; declare it first
  $ cat > declared.clj <<'EOF'
  > (ns my.app)
  > (declare g)
  > (defn f [] (g))
  > (defn g [] 1)
  > (println (f))
  > EOF
  $ clozy run declared.clj
  1

A library that uses a name before it defines it does not call a global of the
program.

  $ mkdir -p lib/lib
  $ cat > lib/lib/leak.clj <<'EOF'
  > (ns lib.leak)
  > (defn pub [] (helper))
  > (defn helper [] :lib)
  > EOF
  $ cat > leak.clj <<'EOF'
  > (require '[lib.leak :as l])
  > (defn helper [] :user)
  > (println (l/pub))
  > EOF
  $ clozy run -I lib leak.clj 2>&1 | head -1
  compile error: lib/lib/leak.clj:3:1: UsedBeforeDefinition: helper is used before its definition in lib.leak; declare it first

A function of the code generator, such as read-line, is a core name. A
namespace can define it after a use.

  $ cat > core-name.clj <<'EOF'
  > (ns a)
  > (defn f [] (read-line))
  > (defn read-line [] "mine")
  > (println (read-line))
  > EOF
  $ clozy run core-name.clj
  mine

The user namespace follows the same rules as named namespaces: forward
references fail with UsedBeforeDefinition unless declared, private definitions
are hidden from other namespaces, and redefining core names does not affect
clojure.core, destructuring, or syntax-quote.

  $ cat > user-before.clj <<'EOF'
  > (defn f [] (g))
  > (defn g [] 1)
  > EOF
  $ clozy run user-before.clj 2>&1 | head -1
  compile error: user-before.clj:2:1: UsedBeforeDefinition: g is used before its definition in user; declare it first
  $ cat > user-ns-before.clj <<'EOF'
  > (ns user)
  > (defn f [] (g))
  > (defn g [] 1)
  > EOF
  $ clozy run user-ns-before.clj 2>&1 | head -1
  compile error: user-ns-before.clj:3:1: UsedBeforeDefinition: g is used before its definition in user; declare it first
  $ cat > user-declared.clj <<'EOF'
  > (declare g)
  > (defn f [] (g))
  > (defn g [] 1)
  > (println (f))
  > EOF
  $ clozy run user-declared.clj
  1
  $ cat > leak-first.clj <<'EOF'
  > (defn helper [] :user)
  > (require '[lib.leak :as l])
  > (println (l/pub))
  > EOF
  $ clozy run -I lib leak-first.clj 2>&1 | head -1
  compile error: lib/lib/leak.clj:3:1: UsedBeforeDefinition: helper is used before its definition in lib.leak; declare it first
  $ cat > user-priv.clj <<'EOF'
  > (defn- secret [] :no)
  > (ns other)
  > (println (user/secret))
  > EOF
  $ clozy run user-priv.clj 2>&1 | head -1
  compile error: user-priv.clj:3:10: PrivateName: user/secret is private
  $ cat > user-pub.clj <<'EOF'
  > (defn pub [] :yes)
  > (ns other (:require [user :refer [pub]]))
  > (println (user/pub) (pub))
  > EOF
  $ clozy run user-pub.clj
  :yes :yes
  $ cat > user-redef.clj <<'EOF'
  > (defn concat [& _] :mine)
  > (defn seq [_] :mine)
  > (defn reverse [_] :mine)
  > (println `(a ~@[1 2] b) (let [[a & more] [1 2 3]] [a more]) (clojure.core/reverse [1 2]) (reverse [1 2]))
  > EOF
  $ clozy run user-redef.clj
  (a 1 2 b) [1 (2 3)] (2 1) :mine

Built-in namespaces cannot be entered with ns.

  $ printf '(ns clojure.core)\n' > bad-core.clj
  $ clozy run bad-core.clj 2>&1 | head -1
  compile error: bad-core.clj:1:1: BadNs: cannot use built-in namespace clojure.core
  $ printf '(ns clojure.string)\n' > bad-str.clj
  $ clozy run bad-str.clj 2>&1 | head -1
  compile error: bad-str.clj:1:1: BadNs: cannot use built-in namespace clojure.string
