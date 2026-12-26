\\ A program's module, which uses stlib's find by its name and the library's by its full one.
(set stm.own (shen.sysfunc? find))

(shen.x.namespace own
  (use finds)
  (define both
    Xs -> [(find (/. X (> X 1)) Xs) (finds.find 1 Xs)]))
