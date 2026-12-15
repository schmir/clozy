A reader conditional takes the first branch for :clozy or :default. #?@
splices the forms of the branch into the list around it. require finds
a namespace in a .cljc file when there is no .clj file.

  $ . "$TESTDIR/../setup.sh"
  $ mkdir -p lib/app
  $ cat > lib/app/shared.cljc <<'EOF'
  > (ns app.shared
  >   (:require #?(:cljs [cljs.string :as s] :default [clojure.string :as s])))
  > (def dialect #?(:clj :jvm :clozy :clozy :default :other))
  > (def items [0 #?@(:cljs [9] :default [1 2]) #?(:lpy 6) 3])
  > (defn shout [x] (s/upper-case x))
  > EOF
  $ cat > main.clj <<'EOF'
  > (ns user (:require [app.shared :as sh]))
  > (println sh/dialect sh/items (sh/shout "hi"))
  > (println #?(:clj 1 :default 2))
  > EOF
  $ clozy run -I lib main.clj
  :clozy [0 1 2 3] HI
  2

A .clj file wins over a .cljc file of the same namespace.

  $ printf '(ns app.shared)\n(def dialect :clj-file)\n' > lib/app/shared.clj
  $ printf '(ns user (:require [app.shared :as sh]))\n(println sh/dialect)\n' > main.clj
  $ clozy run -I lib main.clj
  :clj-file

A program in a .cljc file finds the namespaces next to its own root.

  $ mkdir -p src/app
  $ printf '(ns app.util)\n(def n 7)\n' > src/app/util.cljc
  $ printf '(ns app.main (:require [app.util :as u]))\n(println u/n)\n' > src/app/main.cljc
  $ clozy run src/app/main.cljc
  7

The error names both files that require looked for.

  $ printf '(ns user (:require [no.such-ns]))\n' > main.clj
  $ clozy run main.clj
  compile error: main.clj:1:20: NamespaceNotFound: cannot find namespace no.such-ns (no/such_ns.clj or no/such_ns.cljc in a source root)
  [1]

#?@ cannot splice at the top level.

  $ printf '#?@(:default [1 2])\n' > top.clj
  $ clozy run top.clj
  compile error: top.clj:1:1: BadReaderConditional
  [1]
