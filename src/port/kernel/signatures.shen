\\ Every checked call looks up a signature, in a list that each declaration
\\ copied to add at its end. Keep the list, and a dictionary of it.
(target "t-star.shen")

(override lookupsig)

(define lookupsig
  X A Bindings Lock Key Continuation ->
    (if (unlocked? Lock)
        (do (incinfs)
            (sigf (shen-jit.signature X (value *sigf*)) A Bindings Lock Key Continuation))
        false))

(target "types.shen")

(replace-expressions declare-with-signature
  (match (assoc-> F Abstraction (value *sigf*)))
  (with (shen-jit.add-signature F Abstraction (value *sigf*))))

(target "sys.shen")

(replace-expressions destroy
  (match (unassoc F (value *sigf*)))
  (with (shen-jit.remove-signature F (value *sigf*))))
