  $ . "$TESTDIR/../setup.sh"

clojure.data.json.

  $ cat > test.clj <<'EOF'
  > (ns user (:require [clojure.data.json :as json] [clojure.string :as str]))
  > (def doc (json/read-str "{\"path\": \"a/b\", \"tier\": 3, \"tags\": [\"x\", true, null, -7], \"n\": {\"k\": []}}"))
  > (println (get doc "path") (get doc "tier") (get doc "tags") (get-in doc ["n" "k"]))
  > (println (:a (json/read-str "{\"a\": 1}" {:keywords true})))
  > (println (json/write-str {:a 1 "b" [1 nil true] :c {:d "x"} :e :kw}))
  > (println (= doc (json/read-str (json/write-str doc))))
  > (println (json/write-str {:a [1 {:b 2}] :c []} {:indent true}))
  > (println (json/read-str "\"a\\nb \\u00e9 \\ud83d\\ude00\""))
  > (println (json/write-str "q\" \\ \n é"))
  > (println (try (json/read-str "[1,]") (catch e (:error e))) (try (json/read-str "99999999999999999999") (catch e (:error e))) (try (json/write-str {1 2}) (catch e (:error e))))
  > ;; Large objects (> 8 and > 32 keys), duplicate keys, escaped keys, and recovery after syntax errors
  > (let [s12 "{\"a\":1,\"b\":2,\"c\":3,\"d\":4,\"e\":5,\"f\":6,\"g\":7,\"h\":8,\"i\":9,\"j\":10,\"a\":11,\"j\":12}"
  >       m-str (json/read-str s12)
  >       m-kw (json/read-str s12 {:keywords true})]
  >   (println (count m-str) (get m-str "a") (get m-str "j") (count m-kw) (:a m-kw) (:j m-kw)))
  > (let [s-dup "{\"a\":1,\"b\":2,\"a\":3}"
  >       m-str (json/read-str s-dup)
  >       m-kw (json/read-str s-dup {:keywords true})]
  >   (println (count m-str) (get m-str "a") (count m-kw) (:a m-kw)))
  > (let [entries (map (fn [i] (str "\"k" i "\":" i)) (range 40))
  >       s40 (str "{" (str/join "," (concat entries ["\"k0\":999" "\"k39\":888"])) "}")
  >       m-str (json/read-str s40)
  >       m-kw (json/read-str s40 {:keywords true})]
  >   (println (count m-str) (get m-str "k0") (get m-str "k20") (get m-str "k39")
  >            (count m-kw) (:k0 m-kw) (:k20 m-kw) (:k39 m-kw)))
  > (let [ek (json/read-str "{\"a\\nb\": 42}" {:keywords true})]
  >   (println (get ek (keyword "a\nb"))))
  > ;; Arrays around stack/scratch thresholds and nested large collections
  > (let [mk (fn [n] (str "[" (str/join "," (range n)) "]"))]
  >   (println (mapv #(count (json/read-str (mk %))) [0 1 31 32 33 64 65 100]))
  >   (let [nested (json/read-str (str "[" (mk 40) "," (mk 40) "]"))]
  >     (println (count nested) (nth (nth nested 0) 39) (nth (nth nested 1) 0))))
  > ;; Integer bounds & float fast/fallback paths
  > (println (json/read-str "4611686018427387903") (json/read-str "-4611686018427387904"))
  > (println (try (json/read-str "4611686018427387904") (catch e (:error e)))
  >          (try (json/read-str "-4611686018427387905") (catch e (:error e))))
  > (println (json/read-str "0.0") (json/read-str "12.345") (json/read-str "-0.125")
  >          (= (json/read-str "1e22") 1e22) (= (json/read-str "1e-22") 1e-22)
  >          (= (json/read-str "1e23") 1e23) (= (json/read-str "1.234567890123456789") 1.234567890123456789))
  > ;; Long SIMD strings & syntax errors + recovery
  > (println (= (json/read-str "\"0123456789abcdef0123456789abcdef\\nend\"")
  >             "0123456789abcdef0123456789abcdef\nend"))
  > (println (try (json/read-str "01") (catch e (:error e)))
  >          (try (json/read-str "1.") (catch e (:error e)))
  >          (try (json/read-str "1e+") (catch e (:error e)))
  >          (try (json/read-str "\"a\nb\"") (catch e (:error e)))
  >          (try (json/read-str "1 2") (catch e (:error e)))
  >          (:ok (json/read-str "{\"ok\": true}" {:keywords true})))
  > EOF
  $ clozy run test.clj
  a/b 3 [x true nil -7] []
  1
  {"a":1,"b":[1,null,true],"c":{"d":"x"},"e":"kw"}
  true
  {
    "a": [
      1,
      {
        "b": 2
      }
    ],
    "c": []
  }
  a
  b é 😀
  "q\" \\ \n é"
  :JsonSyntax :JsonNumber :TypeMismatch
  10 11 12 10 11 12
  2 3 2 3
  40 999 20 888 40 999 20 888
  42
  [0 1 31 32 33 64 65 100]
  2 39 0
  4611686018427387903 -4611686018427387904
  :JsonNumber :JsonNumber
  0.0 12.345 -0.125 true true true true
  true
  :JsonSyntax :JsonSyntax :JsonSyntax :JsonSyntax :JsonSyntax true
