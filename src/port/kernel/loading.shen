(target "load.shen")

\\ Track the source file during checking and restore it after nested loads.
(replace-expressions load
  (match (load-help TC? (read-file File)))
  (with (shen-jit.module.load-forms File TC? (read-file File))))

\\ Unwind the assumed types even when evaluating a checked form fails.
(override check-eval-and-print)

(define check-eval-and-print
  Forms -> (let Table (mapcan (/. X (typetable X)) Forms)
                Assume (trap-error (assumetypes Table) (/. E (unwind-types E Table)))
             (shen-jit.on-error (freeze (work-through Forms))
                                (freeze (shen-jit.destroy-types Table)))))

(override work-through)

(define work-through
  Forms -> (shen-jit.work-through Forms (address-> (absvector 2) 0 Forms)
                                  (= [] (shen-jit.module.loading-list))))

(target "sequent.shen")

\\ Record module ownership only after the datatype compiles successfully.
(replace-expressions rules->prolog
  (match (eval Prolog))
  (with (let Result (original-expression)
          (do (shen-jit.module.note-datatype D) Result))))

(target "reader.shen")

\\ Let libraries participate in checking typed input just as in a load.
(override input-h+)

(define input-h+
  Type Stream ->
    (let Mono? (monotype Type)
         Input (read Stream)
         Check (shen-jit.typecheck Input Type (address-> (absvector 2) 0 [Input]) false)
      (if (= false (hd Check))
          (error "type error: ~R is not of type ~R~%" Input Type)
          (let Result (eval-kl (hd (tl Check)))
            (do (thaw (tl (tl Check))) Result)))))
