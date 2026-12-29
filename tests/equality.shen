\\ = on random terms, against a plain definition of it. A recipe is built twice, so that nothing is
\\ shared, and half of the time one side is changed first. Wide vectors and deep terms outgrow the
\\ room that compiled code has, which then hands over to the runtime. The runtime makes more room, which
\\ a trim takes back now and then, so that both sizes are tried. SHEN_JIT_SLOW_PRIMS=1 runs the
\\ runtime's walk alone. (eq.run N Seed) compares N pairs.

(set eq.seed 1)
(set eq.failed 0)

(define eq.random
  N -> (do (set eq.seed (shen-jit.remainder (* 48271 (value eq.seed)) 2147483647))
           (shen-jit.remainder (shen-jit.quotient (value eq.seed) 7) N)))

(define eq.atom
  -> (eq.atom-of (eq.random 13)))

(define eq.atom-of
  0 -> [integer (eq.random 3)]
  1 -> [float (eq.random 3)]
  2 -> [half (eq.random 3)]
  3 -> [string (eq.random 40) (eq.random 3)]
  4 -> [bytes (eq.random 40) (eq.random 3)]
  5 -> [symbol (eq.random 3)]
  6 -> [large (eq.random 3)]
  7 -> [large-float (eq.random 2)]
  8 -> [nil]
  9 -> [boolean (eq.random 2)]
  10 -> [function]
  11 -> [vector]
  _ -> [string 0 0])

(define eq.recipe
  0 -> (eq.atom)
  Depth -> (eq.recipe-of (eq.random 10) (- Depth 1)))

(define eq.recipe-of
  K Depth -> [list | (eq.recipes (eq.random 5) Depth)] where (< K 3)
  K Depth -> [vector | (eq.recipes (eq.random 6) Depth)] where (< K 6)
  6 Depth -> [improper (eq.recipe Depth) (eq.recipe Depth)]
  7 Depth -> [wide (eq.random 400) (eq.atom) (eq.recipe Depth)]
  8 Depth -> [deep (eq.random 400) (eq.recipe Depth)]
  _ _ -> (eq.atom))

(define eq.recipes
  0 _ -> []
  N Depth -> [(eq.recipe Depth) | (eq.recipes (- N 1) Depth)])

(define eq.build
  [integer N] -> N
  [float N] -> (/ (* N 2.5) 2.5)
  [half N] -> (+ N 0.5)
  [string N C] -> (eq.string N (n->string (+ 65 C)) "")
  [bytes N C] -> (shen-jit.string->bytes (eq.string N (n->string (+ 65 C)) ""))
  [symbol N] -> (intern (cn "eq.s" (str N)))
  [large N] -> (+ 9007199254740992 N)
  [large-float N] -> (shen-jit.float (+ 9007199254740992 (* 2 N)))
  [nil] -> []
  [boolean N] -> (= N 0)
  [function] -> (fn hd)
  [list | Rs] -> (map (/. R (eq.build R)) Rs)
  [vector | Rs] -> (eq.fill (absvector (length Rs)) 0 Rs)
  [improper A B] -> [(eq.build A) | (eq.build B)]
  [wide N A B] -> (address-> (eq.repeat (absvector (+ N 1)) 0 N A) N (eq.build B))
  [deep N A] -> (eq.nest N (eq.build A)))

(define eq.string
  0 _ S -> S
  N C S -> (eq.string (- N 1) C (cn C S)))

(define eq.fill
  V _ [] -> V
  V I [R | Rs] -> (eq.fill (address-> V I (eq.build R)) (+ I 1) Rs))

(define eq.repeat
  V N N _ -> V
  V I N R -> (eq.repeat (address-> V I (eq.build R)) (+ I 1) N R))

(define eq.nest
  0 X -> X
  1 X -> [X]
  N X -> (eq.nest (- N 2) (address-> (address-> (absvector 2) 0 [X a]) 1 b)))

(define eq.change
  [K R | Rs] -> [K | (eq.change-one [R | Rs])] where (element? K [list vector improper])
  [wide N A B] -> [wide N A (eq.change B)]
  [deep N A] -> [deep N (eq.change A)]
  _ -> (eq.recipe 1))

(define eq.change-one
  [R] -> [(eq.change R)]
  [R | Rs] -> (if (= (eq.random 2) 0) [(eq.change R) | Rs] [R | (eq.change-one Rs)]))

\\ Only atoms are given to = here.
(define eq.same
  [A | As] [B | Bs] -> (and (eq.same A B) (eq.same As Bs))
  A B -> false where (or (cons? A) (cons? B))
  A B -> (and (absvector? A) (absvector? B) (eq.fields A B 0)) where (or (absvector? A) (absvector? B))
  A B -> (= A B))

(define eq.fields
  A B I -> (let X (eq.field A I) Y (eq.field B I)
             (cases (= X eq.none) (= Y eq.none)
                    (= Y eq.none) false
                    true (and (eq.same X Y) (eq.fields A B (+ I 1))))))

(define eq.field
  V I -> (trap-error (<-address V I) (/. E eq.none)))

(define eq.pairs
  0 Equal -> Equal
  N Equal ->
    (let R (eq.recipe 4)
         Q (if (= (eq.random 2) 0) R (eq.change R))
         A (eq.build R)
         B (eq.build Q)
         Same (eq.same A B)
         _ (if (= (shen-jit.remainder N 100) 0) (shen-jit.trim-heap) skip)
         _ (if (and (= (= A B) Same) (= (= B A) Same) (= A A)) ok
               (do (set eq.failed (+ 1 (value eq.failed)))
                   (output "FAIL = should be ~A: ~S and ~S~%" Same R Q)))
      (eq.pairs (- N 1) (if Same (+ Equal 1) Equal))))

(define eq.run
  N Seed -> (do (set eq.seed Seed)
                (let Equal (eq.pairs N 0)
                  (output "~A passed, ~A failed (equality, ~A pairs equal)~%" (- N (value eq.failed)) (value eq.failed) Equal))))
