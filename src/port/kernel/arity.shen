(target "declarations.shen")

\\ Keep arities beside function cells so isolates can use them too.
(override arity)

(define arity
  F -> (shen-jit.arity F))

(override initialise-arity-table)

(define initialise-arity-table
  [] -> []
  [F N | Rest] -> (do (shen-jit.set-arity F N) (initialise-arity-table Rest))
  _ -> (simple-error "implementation error in shen.initialise-arity-table"))

(target "sys.shen")

\\ Discard stale closures when a function changes arity.
(override update-lambda-table)

(define update-lambda-table
  F N -> (do (shen-jit.set-arity F N) (unput F lambda-form) F))

(override update-lambda-table/precompiled)

(define update-lambda-table/precompiled
  F N Lambda Precompiled -> (if Precompiled
                               (do (shen-jit.set-arity F N) (thaw Lambda) (update-lambda-table F N))
                               (update-lambda-table F N)))

(target "reader.shen")

(override execute-store-arity)

(define execute-store-arity
  F 0 -> (shen-jit.set-arity F 0)
  F N -> (do (shen-jit.set-arity F N) (update-lambdatable F N)))

\\ Defer compilation until fn needs the closure, but advance gensym as
\\ though the kernel had built the lambda immediately.
(override update-lambdatable)

(define update-lambdatable
  F N -> (do (set *gensym* (+ (value *gensym*) N)) (unput F lambda-form) N))

\\ Isolates build closures from templates. Honour an existing lambda
\\ form even when the function has no recorded arity.
(override fn)

(define fn
  F -> (let Arity (shen-jit.arity F)
         (if (= Arity 0)
             (F)
             (let Form (trap-error (get F lambda-form) (/. E []))
               (cases (not (= Form [])) Form
                      (> Arity 0) (shen-jit.make-form F Arity)
                      true (error "fn: ~A is undefined~%" F))))))
