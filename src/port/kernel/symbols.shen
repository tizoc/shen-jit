(target "sys.shen")

\\ The runtime classifies a name once, including the variable case.
(override symbol?)

(define symbol?
  X -> (> (shen-jit.symbol-kind X) 0))

(override variable?)

(define variable?
  X -> (= (shen-jit.symbol-kind X) 2))

(target "reader.shen")

\\ Cache membership of the two long lists consulted for each symbol.
(override sysfunc?)

(define sysfunc?
  X -> (shen-jit.element? X (get shen external-symbols) shen-jit.*external-symbols*))

(override internal?)

(define internal?
  X Package Exports -> (and (symbol? X)
                            (not (variable? X))
                            (not (sysfunc? X))
                            (not (shen-jit.element? X Exports shen-jit.*exports*))
                            (not (sng? X))
                            (not (dbl? X))
                            (not (internal-to-shen? (str X)))
                            (not (internal-to-P? Package (str X)))))
