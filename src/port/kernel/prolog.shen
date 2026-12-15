(target "macros.shen")

\\ Reuse a completed query's binding vector if its size still fits.
(override prolog-vector)

(define prolog-vector
  -> (let Free (trap-error (value shen-jit.*free-prolog-vectors*) (/. E []))
       (if (cons? Free)
           (do (set shen-jit.*free-prolog-vectors* (tl Free))
               (shen-jit.reuse-prolog-vector (hd Free) (value *prolog-memory*)))
           (shen-jit.new-prolog-vector))))

(target "prolog.shen")

\\ A variable holds its binding offset directly. Allocation and
\\ backtracking update the vector in the same order as the kernel.
(override make-prolog-variable)

(define make-prolog-variable
  N -> (shen-jit.pvar N))

(override pvar?)

(define pvar?
  X -> (shen-jit.pvar? X))

(override newpv)

(define newpv
  Bindings -> (shen-jit.newpv Bindings -null-))

(override gc)

(define gc
  Bindings Computation -> (shen-jit.gc Bindings Computation))

(override bindv)

(define bindv
  X Value Bindings -> (address-> Bindings (shen-jit.pvar-offset X) Value))

(override unwind)

(define unwind
  X Bindings Compute -> (do (address-> Bindings (shen-jit.pvar-offset X) -null-) Compute))

\\ Inline the common one-step lookup. Only full dereferencing walks pairs.
(override lazyderef)

(define lazyderef
  X Bindings -> (shen-jit.deref X Bindings -null-))

(override deref)

(define deref
  X Bindings -> (let Value (lazyderef X Bindings)
                  (if (cons? Value) (shen-jit.deref-pair Value Bindings) Value)))

\\ Both unifiers return a trail to unwind if the continuation fails.
(override lzy=)

(define lzy=
  X Y Bindings C -> (shen-jit.unified (shen-jit.unify= X Y Bindings []) Bindings C))

(override lzy=!)

(define lzy=!
  X Y Bindings C -> (shen-jit.unified (shen-jit.unify=! X Y Bindings []) Bindings C))
