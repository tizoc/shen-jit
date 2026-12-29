\\ What the other files here share. operations.py loads this one first.

(define ops.shown
  X -> X where (or (number? X) (string? X) (boolean? X))
  _ -> ok)

\\ Prints a row: its name, the ns that one of N operations takes, and what (F N), which runs them, gives.
\\ A smaller run comes first, to compile it.
(define ops.row
  Name N F -> (let _ (F (+ 1 (shen-jit.shift-right N 7)))
                   Start (get-time unix)
                   X (F N)
                   Seconds (- (get-time unix) Start)
                (output "row|~A|~A|~A~%" Name (/ (* 1000000000 Seconds) N) (ops.shown X))))

(define ops.ints
  0 -> []
  N -> [N | (ops.ints (- N 1))])
