(target "core.shen")

\\ A matching lambda shadows X. A matching let still evaluates its value
\\ outside the binding. Keep the original list when nothing can change.
(override beta)

(define beta
  X W X -> W
  _ _ Form -> Form where (not (cons? Form))
  X _ [lambda X Body] -> [lambda X Body]
  X W [let X Value Body] -> [let X (beta X W Value) Body]
  X W Form -> (shen-jit.beta-parts X W Form 32))

(target "macros.shen")

\\ Walk children in source order, leaving registered source forms intact.
(override source-macro-walk)

(define source-macro-walk
  F X [] -> (walk F X)
  F X _ -> (F X) where (not (cons? X))
  _ X H -> X where (cons? (source-form-handler X H))
  F X H -> (F (shen-jit.walk-parts F X H 32)))
