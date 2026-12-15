(target "sys.shen")

(override integer?)

(define integer?
  X -> (shen-jit.integer? X))

(target "reader.shen")

\\ Skip zero digits so 8.0 remains exact. Fall back to decimal conversion
\\ for literals that overflow a fixnum (docs/semantics.md, section 3).
(override compute-fraction-h)

(define compute-fraction-h
  [] _ -> 0
  [0 | Ds] E -> (compute-fraction-h Ds (- E 1))
  [D | Ds] E -> (+ (* (shen.expt 10 E) D) (compute-fraction-h Ds (- E 1))))

(override compute-integer)

(define compute-integer
  Digits -> (trap-error (shen-jit.horner Digits 0)
                        (/. E (shen-jit.decimal (shen-jit.digits-text Digits "") 0))))

(override compute-E)

(define compute-E
  N Log10 -> (trap-error (* N (shen.expt 10 Log10))
                         (/. E (shen-jit.decimal (str N) Log10))))
