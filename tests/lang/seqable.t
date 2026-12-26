  $ . "$TESTDIR/../setup.sh"

A deftype that implements Seqable can be read as a sequence. Its -seq
method gives a seq, or nil when there is no item.

  $ cat > test.clj <<'EOF'
  > (deftype Bag [items]
  >   Seqable
  >   (-seq [_] (seq items)))
  > (def b (->Bag [3 1 2]))
  > (def e (->Bag []))
  > (prn (seq b) (first b) (rest b) (next b) (seq e) (first e) (next e))
  > (prn (empty? b) (empty? e))
  > (prn (vec b) (set b) (cons 0 b) (vec e))
  > (prn (apply + b) (apply + 1 b) (apply + e) (let [f +] (apply f b)))
  > (prn (map inc b) (reduce + b) (sort b) (into [] b) (some even? b))
  > (prn (sorted-set 2 1) (seq (sorted-set 2 1)))
  > EOF
  $ clozy test.clj
  (3 1 2) 3 (1 2) (1 2) nil nil nil
  false true
  [3 1 2] #{3 1 2} (0 3 1 2) []
  6 7 0 6
  (4 2 3) 6 (1 2 3) [3 1 2] true
  #{1 2} (1 2)

A deftype without Seqable is not a sequence.

  $ clozy -e '(deftype Other [a]) (prn (:error (try (seq (Other. 1)) (catch e e))))'
  #<type Other>
  :TypeMismatch
