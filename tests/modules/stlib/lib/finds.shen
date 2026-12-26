\\ A library with a find of its own, which stlib exports too.
(set stm.finds (shen.sysfunc? find))

(shen.x.namespace finds
  (externals [found missing])
  (define find
    X [X | _] -> found
    X [_ | Ys] -> (find X Ys)
    _ _ -> missing))
