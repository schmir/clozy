  $ . "$TESTDIR/../setup.sh"

A file that load-file compiles uses the libraries that the program already
ran: the core library and each namespace that the program required. So values
of the program satisfy the protocols of the file, and the other way round.

  $ cat > mod.clj <<'EOF'
  > (ns mod (:require [clozy.io :as io]))
  > (defn sat [r] (satisfies? io/Reader r))
  > (defn rd [r] (slurp r))
  > (defn mk [s] (io/string-reader s))
  > (defn put [w s] (spit w s))
  > EOF
  $ cat > main.clj <<'EOF'
  > (ns main (:require [clozy.io :as io]))
  > (let [m (load-file "mod.clj")
  >       w (io/string-writer)]
  >   (println ((get m 'mod/sat) (io/string-reader "x"))
  >            ((get m 'mod/rd) (io/string-reader "from main"))
  >            (slurp ((get m 'mod/mk) "from mod")))
  >   ((get m 'mod/put) w "written in mod")
  >   (println (str w)))
  > EOF
  $ clozy run main.clj
  true from main from mod
  written in mod

A library that both require runs once. Its types, protocols and atoms are
the same in both. A function that the program does not use still works in
the file, also with a reify in it.

  $ mkdir -p lib/geo
  $ cat > lib/geo/core.clj <<'EOF'
  > (ns geo.core)
  > (println "geo.core runs")
  > (defprotocol Shape (area [this]))
  > (deftype Square [s] Shape (area [_] (* s s)))
  > (def registry (atom []))
  > (defn register! [x] (swap! registry conj x))
  > (defn unit [] (reify Shape (area [_] 1)))
  > EOF
  $ cat > plugin.clj <<'EOF'
  > (ns plugin (:require [geo.core :as g]))
  > (deftype Tri [b h] g/Shape (area [_] (/ (* b h) 2)))
  > (g/register! :plugin)
  > (defn make [] (->Tri 4 3))
  > (defn square? [x] (instance? g/Square x))
  > (defn measure [x] (g/area x))
  > (defn unit [] (g/unit))
  > (defn counts [xs] (frequencies xs))
  > EOF
  $ cat > host.clj <<'EOF'
  > (ns host (:require [geo.core :as g]))
  > (g/register! :host)
  > (let [m (load-file "plugin.clj")]
  >   (println (g/area ((get m 'plugin/make)))
  >            ((get m 'plugin/square?) (g/->Square 2))
  >            ((get m 'plugin/measure) (g/->Square 3))
  >            (satisfies? g/Shape ((get m 'plugin/unit)))
  >            ((get m 'plugin/counts) [:a :b :a])
  >            @g/registry))
  > EOF
  $ clozy run -I lib host.clj
  geo.core runs
  6 true 9 true {:a 2, :b 1} [:host :plugin]

Two files that define the same name each keep their own: a file does not
take the definitions of a file that was loaded before it.

  $ echo '(defn check [x] (= x 1))' > first.clj
  $ echo '(defn check [x] (= x 2))' > second.clj
  $ cat > both.clj <<'EOF'
  > (let [a (get (load-file "first.clj") 'check)
  >       b (get (load-file "second.clj") 'check)]
  >   (println (a 1) (a 2) (b 1) (b 2)))
  > EOF
  $ clozy run both.clj
  true false false true

A name that the program defines again in its own code is not taken: the file
keeps the one of the library.

  $ cat > own.clj <<'EOF'
  > (defn check [] (boolean 1))
  > EOF
  $ cat > redefine.clj <<'EOF'
  > (defn boolean [x] :mine)
  > (println (boolean 1) ((get (load-file "own.clj") 'check)))
  > EOF
  $ clozy run redefine.clj
  :mine true

A program built with --with-compiler gives the same to the files that it loads.

  $ clozy build main.clj -o main-built --with-compiler
  $ ./main-built
  true from main from mod
  written in mod
