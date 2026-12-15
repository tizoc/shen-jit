(target "sys.shen")

\\ Only the builder has the compiler's globals.
(override eval)

(define eval
  X -> (eval-kl (shen->kl (process-applications (macroexpand X) (find-types X))))
       where (shen-jit.builder?)
  _ -> (shen-jit.not-builder eval))

(target "core.shen")

\\ Let record-and-evaluate recognise definitions that are safe to factorise.
(replace-expressions shendef->kldef-h
  (match (factorise-code (compile-to-kl F Unprotect Arity)))
  (with (set shen-jit.defined (original-expression))))

\\ Compile the optimised form but retain the original KLambda for ps.
(override record-and-evaluate)

(define record-and-evaluate
  [defun F Args Body] ->
    (let Kl [defun F Args Body]
      (do (if (sysfunc? F) (error "~A is not a legitimate function name~%" F) skip)
          (store-arity F (length Args))
          (let Factor (= Kl (value shen-jit.defined))
               Annotate (and (optimise?) (= F (value shen-jit.*checked*)))
            (do (set shen-jit.defined [])
                (eval-kl (shen-jit.compiled-kl Kl Factor Annotate))
                (record-kl F Kl)
                (put F shen-jit.factorised Factor)
                (put F shen-jit.annotated [(shen-jit.function F) | Annotate])
                (fn-print F)))))
  X -> X)

\\ Avoid scanning all user definitions for a fresh name. Bundled libraries
\\ omit source properties to keep their KLambda out of the live heap.
(override record-kl)

(define record-kl
  F Kl -> (do (set *userdefs* (if (shen-jit.recorded? F)
                                  (adjoin F (value *userdefs*))
                                  [F | (value *userdefs*)]))
              (if (trap-error (value shen-jit.module.*library*) (/. E false))
                  F
                  (put F source Kl))))
