(shen.x.namespace shen0
  (use shen-jit)
  (externals [dispatch jump-table in-range one-of skip u>= u<= word.t])

\\ One group per non-default clause. Check the source guard before
\\ ordinary syntax expansion turns and/or into general conditionals.
(define table-key
  [] K -> K where (shen-jit.fixnum? K)
  [] K -> (error "expected an exact integer table key, got ~S" K)
  T K -> K where (fits? T K)
  T K -> (error "expected an exact ~A table key, got ~S" T K))

(define table-range
  K K -> [K]
  K Hi -> [K | (table-range (+ K 1) Hi)] where (and (< K Hi) (< (- Hi K) 256))
  K Hi -> (error "invalid table range ~A through ~A (maximum 256 slots)" K Hi))

(define table-guard
  T X [= X K] -> [(table-key T K)]
  T X [one-of X K | More] -> (map (/. A (table-key T A)) [K | More])
  T X [in-range X Lo Hi] -> (table-range (table-key T Lo) (table-key T Hi))
  T X [and [u>= X Lo] [u<= X Hi]] -> (table-range (table-key T Lo) (table-key T Hi))
    where (or (= T word.t) (= T []))
  T X [and [>= X Lo] [<= X Hi]] -> (table-range (table-key T Lo) (table-key T Hi))
  T X [or A B | More] -> (mapcan (/. G (table-guard T X G)) [A B | More])
  _ X G -> (error "unsupported table guard on ~A: ~S" X G))

(define table-rows
  _ [P Arrow _] -> [] where (and (= P (intern "_")) (= Arrow (intern "->")))
  T [X Arrow _ where G | Rest] ->
    [(table-guard T X G) | (table-rows T Rest)]
    where (and (variable? X) (= Arrow (intern "->")))
  T [K Arrow _ | Rest] -> [[(table-key T K)] | (table-rows T Rest)]
    where (and (= Arrow (intern "->")) (not (= K (intern "_"))))
  _ _ -> (error "expected integer table clauses and a final wildcard"))

(define table-limits
  [K | Rest] Lo Hi Seen ->
    (if (element? K Seen)
        (error "overlapping table key ~A" K)
        (table-limits Rest (if (< K Lo) K Lo) (if (> K Hi) K Hi) [K | Seen]))
  [] Lo Hi Seen ->
    (let Last (- Hi Lo)
      (if (>= Last (* 2 (length Seen)))
          (error "sparse table (at least half the slots must have keys)")
          [Lo Last (difference (table-range Lo Hi) Seen)])))

(define table-plan
  [_ { | Rest] -> (error "define-table does not accept labels or contracts, use define with jump-table")
    where (or (element? : Rest) (element? { Rest))
  [_ { T --> _ } | Body] -> (table-groups T Body) where (element? T (integers))
  _ -> (error "define-table requires a single integer argument"))

(define table-groups
  T Body ->
    (let Rows (table-rows T Body)
         Keys (mapcan (/. Row Row) Rows)
         _ (if (= Keys []) (error "table requires at least one key") skip)
         Limits (table-limits Keys (hd Keys) (hd Keys) [])
         Lo (hd Limits)
         Groups (append Rows [(nth 3 Limits)])
      [dispatch T Lo (nth 2 Limits) (map (/. Row (map (/. K (- K Lo)) Row)) Groups)]))

\\ Translate only guards whose shape has already been checked.
(define table-test
  [one-of X K] -> [= X K]
  [one-of X | Keys] -> [or | (map (/. K [= X K]) Keys)]
  [in-range X Lo Hi] -> [and [<= Lo X] [<= X Hi]]
  [or | Guards] -> [or | (map (function table-test) Guards)]
  G -> G)

(define table-tests
  [X Arrow E where G | More] -> [X Arrow E where (table-test G) | (table-tests More)]
  [K Arrow E | More] -> [K Arrow E | (table-tests More)]
  [] -> [])

(define table-form
  [F { T --> U } | Body] -> [define F { T --> U } | (table-tests Body)]))
