(define embedded.increment X -> (+ X 1))

\\ How many bytes of S follow the pattern 0 to 250, repeated.
(define embedded.in-order
  S N -> (let B (read-byte S)
           (if (= B (shen-jit.remainder N 251)) (embedded.in-order S (+ N 1))
               (do (close S) (if (= B -1) N [wrong B at N])))))
