(target "sys.shen")

\\ Build up to 64 elements directly, then reverse only the remaining
\\ result. Apply F left to right, including before an improper tail.
(override map)

(define map
  F Xs -> (shen-jit.map-prefix F Xs 32))

(override map-h)

(define map-h
  F Xs Acc ->
    (let A (F (hd Xs))
         Rest (tl Xs)
      (if (cons? Rest)
          (let B (F (hd Rest)) (map-h F (tl Rest) [B A | Acc]))
          (map-h F Rest [A | Acc]))) where (cons? Xs)
  _ [] Acc -> (reverse Acc)
  _ _ _ -> (f-error map-h))

\\ Copy the first list in one allocation.
(override append)

(define append
  X Y -> (if (= X []) Y (shen-jit.append X Y)))

\\ absvector already fills its slots with (fail).
(override vector)

(define vector
  N -> (address-> (absvector (+ N 1)) 0 N))

(override <-vector)

(define <-vector
  V N -> (if (= N 0)
             (error "cannot access 0th element of a vector~%")
             (shen-jit.vector-element (<-address V N))))

(override vector?)

(define vector?
  X -> (shen-jit.vector? X))

(override tuple?)

(define tuple?
  X -> (shen-jit.tagged? X tuple))

(override @p)

(define @p
  X Y -> (shen-jit.absvector3 tuple X Y))

(target "core.shen")

\\ Keep the first test small enough to inline into pattern matches.
(override +vector?)

(define +vector?
  X -> (and (shen-jit.vector? X) (shen-jit.nonempty-vector? X)))

(override +string?)

(define +string?
  X -> (and (string? X) (not (= X ""))))

(target "track.shen")

\\ Bound recursion on runs of retained elements as for map.
(override remove)

(define remove
  X Xs -> (shen-jit.remove-prefix X Xs 32))
