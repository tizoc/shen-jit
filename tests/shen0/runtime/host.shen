\\ Exercise the checks in one host process, including recovery from errors.
(set *argv* ["tools/shen0/runtime.shen"])
(module.load "tools/shen0/compiler.shenmod")
(module.load "tools/shen0/proofs.shenmod")

(define host-check.expect
  true _ -> true
  false Why -> (simple-error Why))

(define host-check.prefix?
  "" _ -> true
  (@s C More) (@s C Rest) -> (host-check.prefix? More Rest)
  _ _ -> false)

(define host-check.contains?
  Part Text -> true where (host-check.prefix? Part Text)
  _ "" -> false
  Part Text -> (host-check.contains? Part (tlstr Text)))

(define host-check.sites
  [] _ -> []
  [F | More] I -> [[["probe" I [] []] F] | (host-check.sites More (+ I 1))])

(define host-check.reject
  Text Why ->
    (let Forms (read-from-string-unprocessed Text)
         Input (host-check.sites Forms 1)
         Sigs (value shen.*sigf*)
         Rules (value shen.*datatypes*)
         Memory (prolog-memory -1)
         Result (trap-error (do (shen0.prepare Input 183 false) "accepted")
                            (/. E (error-to-string E)))
      (do (host-check.expect (and (host-check.contains? "probe" Result) (host-check.contains? Why Result)) Result)
          (host-check.expect (and (shen-jit.same? Sigs (value shen.*sigf*))
                                  (shen-jit.same? Rules (value shen.*datatypes*))
                                  (= Memory (prolog-memory -1)))
                             "type environment changed after rejection"))))

(host-check.reject "(define main {i32 --> i32} N -> true)" "type error")
(host-check.reject "(linux buffer)
(define fake {A : (arena u8) --> usize --> (slice u8)} {borrows A} A H -> (bytes c#34;fakec#34;))
(define main {i32 --> usize --> i32} N _ -> 0)" "cannot prove result borrows")
(do (shen0.prepare (shen0.read-source "tools/shen0/examples/choose.shen0") 183 false) true)

\\ A trusted service may have no instances. Its declaration must
\\ still hold for arbitrary input and output types.
(define host-check.bodies
  Text Trusted Proof ->
    (let Forms (host-check.sites (read-from-string-unprocessed Text) 1)
      (shen0.check-bodies-with (shen0.typed Forms) Trusted Proof)))

\\ A malformed private call must not fall through to a unary machine op.
(define host-check.invalid-service
  Code ->
    (let Reason (trap-error (do (host-check.bodies Code [f] (fn shen0.direct-proof?)) "accepted")
                            (/. E (error-to-string E)))
      (host-check.expect (host-check.contains? "invalid Linux primitive arguments" Reason) Reason)))

(host-check.invalid-service "(define f {usize --> i32} X -> (sys.save X))")
(host-check.invalid-service "(define f {usize --> usize} X -> (sys.code X))")

(let Good "(define apply-one {A --> (A --> B) --> B} X F -> (F X))"
     Bad "(define apply-one {A --> (A --> B) --> B} X F -> X)"
     Proof (fn shen0.direct-proof?)
     _ (host-check.bodies Good [apply-one] Proof)
     Unused (trap-error (do (host-check.bodies Good [] Proof) "")
                         (/. E (error-to-string E)))
     Wrong (trap-error (do (host-check.bodies Bad [apply-one] Proof) "")
                        (/. E (error-to-string E)))
  (do (host-check.expect (host-check.contains? "no concrete instance" Unused) Unused)
      (host-check.expect (host-check.contains? "type error in apply-one" Wrong) Wrong)))

\\ A failed proof affects only the compilation that installed it.
(define host-check.proofs
  Code Why ->
    (let Proof (fn shen0.direct-proof?)
         Good (host-check.bodies Code [] Proof)
         Failed (trap-error (do (host-check.bodies Code [] (/. Goal Env false)) "")
                            (/. E (error-to-string E)))
      (do (host-check.expect (and (host-check.contains? "probe" Failed)
                                  (host-check.contains? Why Failed)) Failed)
          (host-check.expect (= Good (host-check.bodies Code [] Proof)) "proof provider leaked"))))

(host-check.proofs "(define get {(slice u8) --> usize --> u8}
                      B I -> (if (< I (length B)) (at B I) 0))" "unproved byte access")
(host-check.proofs "(define divide {usize --> usize --> usize}
                      N D -> (if (= D 0) 0 (quot N D)))" "unproved divisor")
(host-check.proofs "(define next {(slice u8) --> usize --> usize}
                      B I -> (if (< I (length B)) (usize.inc I) I))" "unproved usize.inc")

(host-check.proofs "(define keep {B : (slice u8) --> I : usize --> usize}
                      {requires (< I (length B))} B I -> I)
                    (define caller {(slice u8) --> usize --> usize}
                      B I -> (if (< I (length B)) (keep B I) 0))" "cannot prove keep requires")

(host-check.proofs "(define positive {usize --> R : usize}
                      {ensures (> R 0)} N -> (if (= N 0) 1 N))" "cannot prove ensures")

(host-check.proofs "(define width {usize --> N : usize}
                      {ensures (one-of N 1 2)} X -> 1)" "cannot prove ensures")

(host-check.proofs "(define stride {W : usize --> S : usize}
                      {requires (one-of W 4 8)} {ensures (one-of S 20 24)}
                      W -> (wrap+ W 16))" "cannot prove ensures")

(host-check.proofs "(define copy {(slice u8) --> (slice u8)}
                      [] -> []
                      [X | T] -> [X | (copy T)])" "type error in copy: unproved byte access")

\\ The runtime is built without function names, so nothing else here writes them.
(shen0.load-module "arm.shenmod")
(let Build (/. Flags (shen0.build-forms (shen0.read-source "tools/shen0/examples/choose.shen0") Flags
                                       183 65536 (/. C Op (shen0.machine.arm64 C Op))))
  (host-check.expect (> (shen-jit.bytes-length (Build [])) (shen-jit.bytes-length (Build ["--strip"])))
                     "function names are missing"))

(host-check.expect (trap-error (do (fx+ 2305843009213693951 1) false)
                               (/. E (= (error-to-string E) "integer overflow")))
                   "fixnum overflow accepted")
(host-check.expect (and (= (fxquotient -7 3) -2) (= (fxremainder -7 3) -1))
                   "wrong signed division")
(host-check.expect (shen0.proof.safe? [wide 0 4] [wide 0 3] []) "valid index rejected")
(host-check.expect (not (shen0.proof.safe? [wide 0 3] [wide 0 3] [])) "invalid index accepted")

(let Query [[< i 0] [>= i 0]]
     Proof (smt.proof (smt.check Query))
  (host-check.expect (and (smt.check-proof Query Proof)
                          (not (smt.check-proof [[< i 0] [>= i -1]] Proof)))
                     "unverified arithmetic proof"))

(define host-check.poison X -> (simple-error "ambient macro ran"))
(let Old (value *macros*)
     Input (host-check.sites [[host-macros "src/runtime/syntax.shen" builder]
                              [define main [builder 1 0]]] 1)
     Trap [[host-check.poison | (function host-check.poison)]]
     _ (set *macros* Trap)
     _ (shen0.expansion.expand-all Input)
     Passed (shen-jit.same? Trap (value *macros*))
     Failed (trap-error (do (shen0.expansion.expand-all (append Input Input)) false) (/. E true))
     Restored (and Passed Failed (shen-jit.same? Trap (value *macros*)))
     _ (set *macros* Old)
  (host-check.expect Restored "ambient macros changed"))
