  $ . "$TESTDIR/../setup.sh"

defrecord defines a type that has fields and acts as a map of them.

  $ cat > test.clj <<'EOF'
  > (defrecord Point [x y])
  > (defrecord Point2D [x y])
  > (def p (->Point 1 2))
  > (prn p (str p) [p] (Point. 1 2) (map->Point {:x 1 :y 2}))
  > (prn (get p :x) (:y p) (:z p) (p :x) (get p :z :none) (contains? p :x) (contains? p :z))
  > (prn (map? p) (record? p) (record? {}) (count p) (keys p) (vals p) (seq p))
  > (prn (into {} p) (select-keys p [:x]) (update p :x inc) (merge p {:y 5}))
  > EOF
  $ clozy test.clj
  #user/Point{:x 1, :y 2} "#user/Point{:x 1, :y 2}" [#user/Point{:x 1, :y 2}] #user/Point{:x 1, :y 2} #user/Point{:x 1, :y 2}
  1 2 nil 1 :none true false
  true true false 2 (:x :y) (1 2) ([:x 1] [:y 2])
  {:x 1, :y 2} {:x 1} #user/Point{:x 2, :y 2} #user/Point{:x 1, :y 5}

A key that is not a field goes to the extension map. dissoc of a field gives a
plain map.

  $ cat > test.clj <<'EOF'
  > (defrecord Point [x y])
  > (def p (->Point 1 2))
  > (def q (assoc p :z 3))
  > (prn q (:z q) (count q) (dissoc q :z) (= p (dissoc q :z)) (dissoc p :x))
  > (prn (map->Point {:x 1 :y 2 :w 4}) (conj p [:q 1]) (conj p {:y 9}))
  > (prn (Point. 1 2 {:source 1} {:extra 3}) (= p (Point. 1 2 nil nil)))
  > EOF
  $ clozy test.clj
  #user/Point{:x 1, :y 2, :z 3} 3 3 #user/Point{:x 1, :y 2} true {:y 2}
  #user/Point{:x 1, :y 2, :w 4} #user/Point{:x 1, :y 2, :q 1} #user/Point{:x 1, :y 9}
  #user/Point{:x 1, :y 2, :extra 3} true

= and hash use the type and the values. A record is not equal to a map.

  $ cat > test.clj <<'EOF'
  > (defrecord Point [x y])
  > (defrecord Point2D [x y])
  > (def p (->Point 1 2))
  > (prn (= p (->Point 1 2)) (= p (->Point 2 1)) (= p (->Point2D 1 2)))
  > (prn (= p {:x 1 :y 2}) (= {:x 1 :y 2} p) (= p (assoc p :z 3)))
  > (prn (= (hash p) (hash (Point. 1 2))) {p 1} #{p (Point. 1 2)} (get {p :a} (->Point 1 2)))
  > EOF
  $ clozy test.clj
  true false false
  false false false
  true {#user/Point{:x 1, :y 2} 1} #{#user/Point{:x 1, :y 2}} :a

Method bodies see the fields and the name of the type. Protocols that the specs
give replace the generated ones.

  $ cat > test.clj <<'EOF'
  > (defprotocol Shaped (describe [this]) (scaled [this k]))
  > (defrecord Packet [label width height]
  >   Shaped
  >   (describe [this] (when (instance? Packet this) {:label label :width width}))
  >   (scaled [_ k] (Packet. label (* width k) (* height k)))
  >   IPrint
  >   (-print [_ readable] (str "<packet " label ">")))
  > (def k (->Packet :a 1 2))
  > (prn (describe k) (scaled k 2) (:width (scaled k 3)) (satisfies? Shaped k))
  > (println k)
  > EOF
  $ clozy test.clj
  {:label :a, :width 1} <packet :a> 3 true
  <packet :a>

A record cannot be emptied, and a field name is used once.

  $ clozy -e '(defrecord R [a]) (prn (try (empty (R. 1)) (catch e (ex-message e))))'
  #<type user/R>
  "Can't create empty: user/R"
  $ clozy -e '(defrecord R [a a])' 2>&1 | head -3
  compile error: repl:1:1: BadForm: duplicate defrecord field a

dissoc of several keys works when a field goes first.

  $ clozy -e '(defrecord R [a b]) (prn (dissoc (R. 1 2) :a :b) (apply dissoc (assoc (R. 1 2) :c 3) [:a :c]))'
  #<type user/R>
  {} {:b 2}
