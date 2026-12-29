\\ Operations that the JIT compiles inline, in ordinary Shen.

(define ops.half
  0 X -> X
  N X -> (ops.half (- N 1) (+ 0.5 (/ X 2))))

(define ops.eighth
  0 X -> X
  N X -> (ops.eighth (- N 1) (+ 0.5 (/ X 8))))

(define ops.third
  0 X -> X
  N X -> (ops.third (- N 1) (+ 0.5 (/ X 3))))

(define ops.halved
  0 X -> X
  N X -> (ops.halved (- N 1) (+ 1000 (/ X 2))) where (integer? (/ X 2))
  N X -> (ops.halved (- N 1) (+ X 1)))

(define ops.twice
  _ 0 X -> X
  Y N _ -> (ops.twice Y (- N 1) (* 2.0 Y)))

(define ops.above
  _ 0 K -> K
  X N K -> (ops.above X (- N 1) (if (> X 0) (+ K 1) K)))

(define ops.five
  _ 0 K -> K
  X N K -> (ops.five X (- N 1) (if (= X 5) K (+ K 1))))

(define ops.vector-8
  0 V -> (<-address V 0)
  N _ -> (ops.vector-8 (- N 1) (address-> (absvector 8) 0 N)))

(define ops.vector-9
  0 V -> (<-address V 0)
  N _ -> (ops.vector-9 (- N 1) (address-> (absvector 9) 0 N)))

(define ops.vector-15
  0 V -> (<-address V 0)
  N _ -> (ops.vector-15 (- N 1) (address-> (absvector 15) 0 N)))

(define ops.vector-16
  0 V -> (<-address V 0)
  N _ -> (ops.vector-16 (- N 1) (address-> (absvector 16) 0 N)))

\\ Compiled, by its first call, before *ops.late* has a value.
(define ops.late
  0 -> 0
  N -> (do (set *ops.late* N)
           (if (= (value *ops.late*) N) (ops.late (- N 1)) wrong)))

(set *ops.early* 0)

(define ops.early
  0 -> 0
  N -> (do (set *ops.early* N)
           (if (= (value *ops.early*) N) (ops.early (- N 1)) wrong)))

(define ops.same
  _ _ 0 X -> X
  A B N _ -> (ops.same A B (- N 1) (= A B)))

(define ops.same-lists
  Name K N -> (let A (ops.ints K)
                   B (ops.ints K)
                (ops.row Name N (/. M (ops.same A B M false)))))

(define ops.chain
  X -> 1 where (< X 10)
  X -> 2 where (< X 20)
  X -> 3 where (< X 30)
  X -> 4 where (< X 40)
  _ -> 5)

(define ops.chains
  0 K -> K
  N K -> (ops.chains (- N 1) (+ K (ops.chain (shen-jit.bit-and N 63)))))

(define ops.command
  "add" -> 1
  "sub" -> 2
  "mul" -> 3
  "div" -> 4
  "load" -> 5
  "store" -> 6
  _ -> 0)

(define ops.commands
  _ 0 K -> K
  V N K -> (ops.commands V (- N 1) (+ K (ops.command (<-address V (shen-jit.bit-and N 7))))))

(define ops.both
  [] _ K -> K
  [X | Xs] [Y | Ys] K -> (ops.both Xs Ys (+ K (- X Y))))

(define ops.boths
  _ _ 0 K -> K
  Xs Ys N K -> (ops.boths Xs Ys (- N 1) (+ K (ops.both Xs Ys 0))))

(do (ops.row "float / 2" 3000000 (/. N (ops.half N 1.5)))
    (ops.row "float / 8" 3000000 (/. N (ops.eighth N 1.5)))
    (ops.row "float / 3" 3000000 (/. N (ops.third N 1.5)))
    (ops.row "integer / 2" 3000000 (/. N (ops.halved N 1)))
    (ops.row "2.0 * float" 5000000 (/. N (ops.twice 0.3 N 0)))
    (ops.row "float > 0" 5000000 (/. N (ops.above 1.5 N 0)))
    (ops.row "string = 5" 5000000 (/. N (ops.five "abc" N 0)))
    (ops.row "float = 5" 5000000 (/. N (ops.five 5.5 N 0)))
    (ops.row "integer = 5" 5000000 (/. N (ops.five 6 N 0)))
    (ops.row "absvector 8" 5000000 (/. N (ops.vector-8 N 0)))
    (ops.row "absvector 9" 5000000 (/. N (ops.vector-9 N 0)))
    (ops.row "absvector 15" 5000000 (/. N (ops.vector-15 N 0)))
    (ops.row "absvector 16" 5000000 (/. N (ops.vector-16 N 0)))
    (ops.row "a global set after compiling" 10000000 (/. N (ops.late N)))
    (ops.row "a global set before compiling" 10000000 (/. N (ops.early N)))
    (ops.same-lists "= on lists of 3" 3 5000000)
    (ops.same-lists "= on lists of 32" 32 1000000)
    (ops.same-lists "= on lists of 200" 200 200000)
    (ops.row "five tests of a number" 5000000 (/. N (ops.chains N 0)))
    (let V (absvector 8)
      (do (map (/. P (address-> V (hd P) (tl P)))
               [[0 | "add"] [1 | "sub"] [2 | "mul"] [3 | "div"] [4 | "load"] [5 | "store"] [6 | "none"] [7 | "add"]])
          (ops.row "six tests of a string" 5000000 (/. N (ops.commands V N 0)))))
    (let A (ops.ints 1000)
         B (ops.ints 1000)
      (ops.row "two lists of 1,000 at once" 10000 (/. N (ops.boths A B N 0)))))
