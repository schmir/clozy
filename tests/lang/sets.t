  $ . "$TESTDIR/../setup.sh"

Sets and clojure.set.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.set :as set]))
  > (def s #{1 2 3})
  > (println s (count s) (set? s) (set? [1]) (contains? s 2) (get s 9) (s 3) (s 7 :d))
  > (println (conj s 4 2) (disj s 1 9) (empty s) (set [1 1 2]) (set nil) (hash-set))
  > (println (= #{1 2} #{2 1}) (= #{1} [1]) (= #{[1 2]} #{[1 2]}) (get {#{1 2} :x} #{2 1}))
  > (println (seq s) (into #{} [3 3 4]) (map inc s) (filter #{1 3} [1 2 3 4]) (count (set (range 100))))
  > (println (set/union #{1 2} #{2 3}) (set/intersection #{1 2 3} #{2 3 4}) (set/difference #{1 2 3} #{2}))
  > (println (set/subset? #{1} #{1 2}) (set/superset? #{1} #{1 2}) (pr-str #{"a"}))
  > (defmacro is-set-form? [x] (set? x))
  > (println (set? '#{1 2}) (= '(#{1 2} #{3 4}) (list #{1 2} #{3 4})) (is-set-form? #{1 2}))
  > (println (= #{1 2 3 4} `#{1 ~(+ 1 1) ~@[3 4]}))
  > (println (-> 1 #{1 2}) (->> 2 #{1 2}) (some-> 1 #{1 2}) (some->> 2 #{1 2}) (cond-> 1 true #{1 2}) (cond->> 2 true #{1 2}))
  > (println (case #{:a :b} #{:a :b} :matched :default))
  > EOF
  $ clozy run test.clj
  #{1 2 3} 3 true false true nil 3 :d
  #{1 2 3 4} #{2 3} #{} #{1 2} #{} #{}
  true false true :x
  (1 2 3) #{3 4} (2 3 4) (1 3) 100
  #{1 2 3} #{2 3} #{1 3}
  true false #{"a"}
  true true true
  true
  1 2 1 2 1 2
  :matched
