(shen.x.namespace shen0
  (externals [handle argument at binary branch err first forward ge i32 image into into-capacity known
              borrows literal local lt pair pre.discard pre.failure pre.ok? pre.sequence-into pre.success put-byte
              result.t scratch separate sequence size skip slice span static tag u8 usize usize.<
              usize.inc variant wide])

\\ Ordinary payloads are single words. Only the exact into result carries a loan.
(define payload?
  [handle T] Vs -> (cons? (assoc [handle T] Vs))
  T _ -> (scalar? T))

(define sum?
  T _ -> true where (= T (into-type))
  [result.t [E * A]] Vs -> (and (payload? E Vs) (payload? A Vs))
  _ _ -> false)

(define callback-sig?
  [_ --> [[_ --> _] --> _]] -> true
  [_ --> [_ --> [[_ --> _] --> _]]] -> true
  _ -> false)

\\ One or two values precede the callback: [Values Callback Result].
(define template-parts
  [[T --> U] --> R] -> [[] [T --> U] R]
  [T --> More] -> (let Parts (template-parts More) [[T | (hd Parts)] | (tl Parts)]))

(define template?
  [_ _ Sig _ _] -> (callback-sig? Sig)
  _ -> false)

\\ No user expression may bypass a successful tag test.
(define source-api
  [Site Form] -> (error "~S: private sequence operation requires into" (site Site))
    where (> (occurrences pre.sequence-into Form) 0)
  [Site Form] -> (error "~S: private result projections are only available through patterns" (site Site))
    where (or (> (occurrences pre.ok? Form) 0)
              (> (occurrences pre.success Form) 0)
              (> (occurrences pre.failure Form) 0))
  [Site Form] -> (error "~S: private discard requires (let _ Value Body)" (site Site))
    where (> (occurrences pre.discard Form) 0)
  _ -> true)

\\ Match a template against concrete types, with no representation coercions.
(define unify
  T T Env -> Env
  V T Env -> [[V T] | Env] where (and (variable? V) (= [] (assoc V Env)))
  V T Env -> Env where (and (variable? V) (= [V T] (assoc V Env)))
  [A | As] [B | Bs] Env -> (unify As Bs (unify A B Env))
  A B _ -> (error "cannot specialize ~S at ~S" (source-type A) (source-type B)))

(define concrete
  X Env -> (hd (tl (assoc X Env))) where (and (variable? X) (cons? (assoc X Env)))
  X _ -> (error "unresolved type ~A" X) where (variable? X)
  [X | Xs] Env -> [(concrete X Env) | (concrete Xs Env)]
  X _ -> X)

(define known-function
  [fn F] _ -> F where (name? F)
  X Env -> (target-name (assoc X Env)) where (variable? X)
  _ _ -> (error "expected a statically known unary callback"))

(define target-name
  [_ [known F]] -> F
  _ -> (error "callback target is unknown"))

(define alias?
  [_ [known _]] -> true
  _ -> false)

(define callback-type
  [_ 1 Sig _ _] -> Sig
  _ -> (error "callback must name a concrete unary definition"))

\\ A callback is a known unary function or a binary function with
\\ its first argument supplied. Check this argument once at the call.
(define callback
  [fn F] _ Ctx -> [F (callback-type (unrestricted (assoc F (checker.definitions Ctx)))) []]
    where (name? F)
  [F V] Env Ctx -> (with-context (unrestricted (assoc F (checker.definitions Ctx))) V Env Ctx)
    where (and (name? F) (not (= F fn)))
  X Env Ctx -> (forward-callback (target-name (assoc X Env)) Env Ctx) where (variable? X)
  _ _ _ -> (error "expected a known callback or a binary function applied to its context"))

(define with-context
  [F 2 [T --> Sig] _ _] V Env Ctx ->
    [F Sig [T (need T V Env Ctx)]]
    where (not (callback-sig? [T --> Sig]))
  [F 2 _ _ _ [borrows | _]] _ _ _ ->
    (error "partially applied callback ~A cannot return a loan" F)
  _ _ _ _ -> (error "expected a concrete binary callback"))

\\ A captured target is [Name Parameter]. Keep the formal callback
\\ distinct even if a source program defines a function named shen0.formal.
(define forward-callback
  [formal T U] _ _ -> [[formal T U] [T --> U] []]
  Target Env Ctx -> (callback (if (cons? Target) Target [fn Target]) Env Ctx))

(define apply-known
  [formal T U] Arg Env Ctx ->
    [U [call formal [[(kind T) (need T Arg Env Ctx)]]]]
  [F V] Arg Env Ctx -> (check-call (assoc F (checker.definitions Ctx)) [V Arg] Env Ctx)
  F Arg Env Ctx -> (check-call (assoc F (checker.definitions Ctx)) [Arg] Env Ctx))

\\ Forward the fresh parameter when the template passes its callback
\\ on. Only the target name enters the key, never the context value.
(define special-body
  Key [In | Ins] Out Target Capture [X | Rest] Ctx ->
    (special-inputs Key Ins Out Target Capture Rest [[X In]] Ctx) where (variable? X)
  _ _ _ _ _ _ _ -> (error "unsupported callback parameter pattern"))

\\ Inputs has the last one first, as an environment does. The trace needs
\\ them in declaration order, since obligations name them by position.
(define special-inputs
  Key [In | Ins] Out Target Capture [X | Rest] Params Ctx ->
    (special-inputs Key Ins Out Target Capture Rest [[X In] | Params] Ctx)
    where (and (variable? X) (= [] (assoc X Params)))
  Key [] Out Target Capture [F Arrow Body] Inputs Ctx ->
    (let V (if (= Capture []) [] (fresh-parameter [Inputs F Body]))
         Extra (if (= Capture []) [] [[V (hd Capture)]])
         Params (append Extra Inputs)
         Known (if (= Capture []) Target [Target V])
         _ (trace.caller-> (checker.trace Ctx) [Key (reverse Params)])
      [Key (formals Params) (need Out Body [[F [known Known]] | Params] Ctx)])
    where (and (variable? F) (= [] (assoc F Inputs)) (= Arrow (intern "->")))
  _ _ _ _ _ _ _ _ -> (error "unsupported callback parameter pattern"))

(define special-form
  [define _ { | Rest] Sig -> (clause Sig Rest))

\\ Declaration variables are constants during the abstract walk. A
\\ callee matches its own signature against them with a fresh substitution.
(define rigid
  X -> [rigid X] where (variable? X)
  [X | Rest] -> [(rigid X) | (rigid Rest)]
  X -> X)

(define validate-templates
  [] _ -> skip
  [D | Rest] P ->
    (do (if (template? D) (validate-template D P) skip)
        (validate-templates Rest P)))

(define validate-template
  [F _ Sig Site Form] P ->
    (let Local (checking-program (program.definitions P) (program.slots P)
                  (program.callbacks P) (program.values P) true (program.proofs P))
         Ctx (checking Local)
         Trace (checker.trace Ctx)
      (trap-error
        (let Input (normal Sig Form Trace)
          (abstract-body F (rigid Sig) (special-form Input Sig) Ctx))
        (/. Err (error "~S: type error in ~A: ~A" (blame Site Form Trace) F (error-to-string Err))))))

(define abstract-body
  F Sig Args Ctx ->
    (let Parts (template-parts Sig) Fun (nth 2 Parts)
      (special-body F (hd Parts) (nth 3 Parts) [formal (hd Fun) (nth 3 Fun)] [] Args Ctx)))

\\ Reserve a key before checking its body, including recursive calls.
(define reserve?
  Key M -> false where (element? Key (instances.keys M))
  Key M -> (error "specialization limit 32 reached at ~S" Key) where (>= (length (instances.keys M)) 32)
  Key M -> (do (instances.keys-> M [Key | (instances.keys M)]) true))

(define require-instance
  Key Ins Out Target Capture Sig Form Ctx ->
    (let Program (checker.program Ctx)
         Registry (program.registry Program)
      (if (reserve? Key Registry)
          (let Input (normal Sig Form (checker.trace Ctx))
               Args (special-form Input Sig)
               Body (special-body Key Ins Out Target Capture Args Ctx)
            (instances.bodies-> Registry [Body | (instances.bodies Registry)]))
          skip)))

(define context-argument
  [] -> []
  [T E] -> [[(kind T) E]])

(define instance
  [_ _ Sig _ _] Ins [_ Actual _] _ Caller ->
    (let Parts (template-parts Sig)
      [(concrete (nth 3 Parts) (unify (nth 2 Parts) Actual (unify (hd Parts) (map (function hd) Ins) [])))
       [call formal []]])
    where (program.abstract (checker.program Caller))
  [F _ Sig Site Form] Ins [Target Actual Capture] Scope Caller ->
    (let Program (checker.program Caller)
         Ctx (checking Program)
         Parts (template-parts Sig)
         Types (map (function hd) Ins)
      (trap-error
        (let Env (unify (nth 2 Parts) Actual (unify (hd Parts) Types []))
             Out (concrete (nth 3 Parts) Env)
             _ (map (/. In (if (= 1 (count-args [In --> Out] (program.values Program) []))
                               skip
                               (error "residual function result ~S" Out))) Types)
             Key [F (if (= (tl Types) []) (hd Types) Types) Target]
             _ (if (element? Key (instances.keys (program.registry Program))) skip
                    (track-sites (checker.trace Ctx) Key Site Form))
             _ (require-instance Key Types Out Target Capture Sig Form Ctx)
             Args (append (map (/. In [(kind (hd In)) (nth 2 In)]) Ins) (context-argument Capture))
             _ (record-edge Key Args Scope Caller)
          [Out [call Key (actuals Args)]])
        (/. Err (error "~S: ~A with ~A: ~A" (blame Site Form (checker.trace Ctx))
                       F Target (error-to-string Err))))))

\\ Distinct parameters might alias. A fresh local allocation cannot
\\ alias an incoming view. Only whole-view contracts preserve these keys.
(define separate?
  _ image -> true
  [static D] [static S] -> (not (= D S))
  [static _] [scratch _] -> true
  [scratch _] [static _] -> true
  [scratch D] [scratch S] -> (not (= D S))
  [scratch _] [argument _] -> true
  [argument _] [scratch _] -> true
  _ _ -> false)

\\ Only check-into enters these private loops, after checking the full
\\ destination against the source and passing zero indices. Both
\\ descriptors are immutable and forwarded unchanged, even in place.
\\ Map increments both cursors by one. Sequence reads one or two,
\\ writes one, and guards the second read. Thus W <= R throughout,
\\ so entry to Step proves W <= R < source length <= destination
\\ length. Mark the checked test for lowering, keeping its path fact.
(define capacity-test
  [branch [binary usize lt I [size B]] Step Fail] I B ->
    [branch [into-capacity [binary usize lt I [size B]]] Step Fail]
  More _ _ -> More)

(define into-loop
  Key Env Ctx Test Step D W ->
    (let P (need boolean Test Env Ctx)
         More (need (into-type) Step (facts (assumptions P true []) Env (checker.definitions Ctx)) Ctx)
         Dest (need [span u8] D Env Ctx)
         Count (need usize W Env Ctx)
         StepIR (capacity-test More Count Dest)
      [Key (formals Env) [branch P StepIR [variant 1 pair [pair [first Dest] Count]]]]))

\\ Check an ordinary self-tail loop once per concrete byte callback.
\\ Use the existing specialization budget and direct call convention.
(define map-loop
  Key Target Caller ->
    (let Program (checker.program Caller)
         M (program.registry Program)
      (if (reserve? Key M)
          (let D (protect Dest)
               S (protect Source)
               I (protect Index)
               Env [[I usize] [S [slice u8]] [D [span u8]]]
               Sig [[span u8] --> [[slice u8] --> [usize --> (into-type)]]]
               Ctx (:checker program <- Program
                            definitions <- [[Key 3 Sig [] []] | (checker.definitions Caller)]
                            trace <- (checker.trace Caller))
               Step [if [usize.< I [length D]]
                        [do [put-byte D I [Target [at S I]]] [Key D S [usize.inc I]]]
                        [err 1]]
               Loop (into-loop Key Env Ctx [usize.< I [length S]] Step D I)
            (instances.bodies-> M [Loop | (instances.bodies M)]))
          skip)))

\\ Read before writing. Since each step consumes at least one byte
\\ and emits at most one, W <= R holds even for in-place deletion.
\\ J is R+1. Read and advance past J only in the guarded pair arm.
(define sequence-steps
  [] Key D S W X J -> [do [put-byte D W X] [Key D S J [usize.inc W]]]
  [[A B C] | More] Key D S W X J ->
    (let Match (if (= B [])
                   [= X A]
                   [if [= X A] [if [usize.< J [length S]] [= [at S J] B] false] false])
         Next (if (= B []) J [usize.inc J])
         Step (if (= C [])
                  [Key D S Next W]
                  [do [put-byte D W C] [Key D S Next [usize.inc W]]])
      [if Match Step (sequence-steps More Key D S W X J)]))

(define sequence-loop
  F Rows Proofs ->
    (let Key [into F]
         D (protect Dest)
         S (protect Source)
         R (protect Read)
         W (protect Written)
         X (protect Byte)
         J (protect Next)
         Result (into-type)
         Sig [[span u8] --> [[slice u8] --> [usize --> [usize --> Result]]]]
         Env [[W usize] [R usize] [S [slice u8]] [D [span u8]]]
         Ctx (checking (checking-program [[Key 4 Sig [] []]] [] [] [] false Proofs))
         Step [if [usize.< W [length D]]
                  [let X [at S R]
                    [let J [usize.inc R] (sequence-steps Rows Key D S W X J)]]
                  [err 1]]
      (into-loop Key Env Ctx [usize.< R [length S]] Step D W)))

\\ Stage both operands once in source order. A short destination fails
\\ before calling the loop, including before any callback effects.
(define check-into
  Mode Out In Env Ctx Key Indices ->
    (let Ds (checker.definitions Ctx)
         D (fresh-parameter In)
         S (protect Source)
         Dest [local pair D]
         Src [local pair S]
         _ (require-storage Mode (loan Out Env Ds) (loan In Env Ds) Ctx)
      [(into-type)
       [bind D pair Out
        [bind S pair In
         [branch [binary usize ge [size Dest] [size Src]]
                 [call Key [[pair Dest] [pair Src] | Indices]]
                 [variant 0 i32 [literal 1]]]]]]))

(define check-sequence
  [F _ _ _ _ [sequence _]] Out In Env Ctx ->
    (check-into forward Out In Env Ctx [into F] [[usize [wide 0 0]] [usize [wide 0 0]]])
  _ _ _ _ _ -> (error "expected a byte sequence definition in into"))

(define map-into
  Out [formal u8 u8] In Env Ctx ->
    (check-into separate Out In Env Ctx [into formal] [[usize [wide 0 0]]])
    where (program.abstract (checker.program Ctx))
  Out Target In Env Ctx ->
    (let Ds (checker.definitions Ctx)
         Key [into Target]
         _ (if (= [u8 --> u8] (callback-type (unrestricted (assoc Target Ds))))
               skip
               (error "expected a u8 --> u8 callback"))
         _ (map-loop Key Target Ctx)
      (check-into separate Out In Env Ctx Key [[usize [wide 0 0]]])))

\\ Every template was checked at its declaration. Only compiler-owned services
\\ can be requested without a concrete call. Each actual specialization
\\ still goes through require-instance and the final origin audit.
(define check-instance
  [F | _] Keys Trusted ->
    (if (or (cons? (assoc F Keys)) (element? F Trusted))
        skip
        (error "no concrete instance for ~A" F)))

(define compile-defs
  Defs Slots Callbacks Values Trusted Proofs ->
    (let All (append (mapcan (function api) Values) Defs)
         Program (checking-program All Slots Callbacks Values false Proofs)
         Registry (program.registry Program)
         _ (validate-templates Defs Program)
         Normal (mapcan (/. D (if (template? D) [] [(checked D Program)])) Defs)
         _ (map (/. D (if (template? D) (check-instance D (instances.keys Registry) Trusted) skip)) Defs)
         _ (check-separation (instances.obligations Registry) (instances.calls Registry) All [])
      (functions-checked (append Normal (reverse (instances.bodies Registry))))))

(define project-result
  pre.ok? [[result.t [_ * _]] E] -> [boolean [tag E]]
  pre.success [[result.t [_ * A]] E] -> [A E]
  pre.failure [[result.t [E * _]] X] -> [E X]
  _ _ -> (error "expected a closed result")))
