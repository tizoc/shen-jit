(shen.x.namespace shen0
  (use shen-jit)
  (externals [handle vm.load vm.store jump-table dispatch sub ref bound arena arena-record arena-words arena-space sys.room sys.take stack-record read-field write-field field-index
              add checked-add checked-sub checked-mul checked-quot checked-rem
              address array array-view at at-i32 at-usize binary bor branch bxor byte-array bytes
              convert eq err fetch ffi ffi.callback first fl* fl+ fl- fl/ fl< fl> float fn-i32 functions halves i32 i64
              machine bswap inc indirect install into invert into.sequence invoke known le let.discard linux literal local lt main ok pair
              read-le16 read-le32 read-le64 load-le quot read-only readable rem result.error result.ok? result.t result.value rotl rotr scratch seq
              sequence shl shr size skip sle slice slt span stack-bytes stack-i32 store sys sys.boot sys.interrupt
              sys.restorer sys.sample sys.worker tag tagged u32 u8 usize usize.inc variant wide word word.t write write-bytes])
  (export diagnosed function-site site-subst trap-site inherit-site check-bodies-with select-program check-library edges prepare-plain public-form source-name
          expand-space body-events entry-keys call-info)

\\ Independently check representations before any native lowering.
(define source-type
  [rigid X] -> X
  [X | Xs] -> [(source-type X) | (source-type Xs)]
  X -> X)

(define expect
  [slice T] [[span T] Expr] -> Expr
  T [T Expr] -> Expr
  T [U _] -> (error "expected ~A, got ~A" (source-type T) (source-type U)))

(define variable
  X [[X [known _]] | _] -> (error "callback ~A must be applied directly" X)
  X [[X T _] | _] -> [T [local (kind T) X]]
  X [[X T] | _] -> [T [local (kind T) X]]
  X [_ | Rest] -> (variable X Rest)
  X [] -> (error "unbound variable ~A" X))

\\ Checking supplies a context. Inference still chooses a concrete
\\ result, so an unconstrained initializer cannot borrow its body type.
(define need
  T E Env Ctx -> (expect T (expr E T Env Ctx)))

\\ Signed division also needs evidence against minimum divided by -1.
(define negatable?
  T A -> (and (shen-jit.fixnum? A)
              (or (= (bits T) 64) (fits? T (- 0 A)))))

(define check-operands
  Op T _ B -> (error "expected a literal shift count in range for ~A" T)
    where (and (element? Op (shifts)) (not (= T word.t))
               (not (and (shen-jit.fixnum? B) (>= B 0) (< B (bits T)))))
  Op T A B -> (error "unproved divisor for ~A.~A, need a nonzero literal and proof that the quotient fits" T Op)
    where (and (element? Op [quot rem]) (signed? T)
               (or (not (shen-jit.fixnum? B)) (= B 0)
                   (and (= B -1) (not (negatable? T A)))))
  _ _ _ _ -> true)

\\ The two logical shifts cover disjoint bits of the same u32.
\\ Only immutable locals may be evaluated once instead of twice.
(define u32-or
  [binary u32 shr [local u32 X] [literal R]]
  [binary u32 shl [local u32 X] [literal L]] ->
    [binary u32 rotr [local u32 X] [literal R]] where (= (+ R L) 32)
  A B -> [binary u32 bor A B])

(define primitive
  [_ halves _ _ R] [Hi Lo] _ _ -> [R [wide (part u32 Hi) (part u32 Lo)]]
  [_ literal _ _ word.t] [N] _ _ -> [word.t (constant i64 N)]
  [_ literal _ _ R] [N] _ _ -> [R (constant R N)]
  [_ bswap T _ R] [A] Env Ctx -> [R [machine bswap (need T A Env Ctx)]]
  [_ invert T _ R] [A] Env Ctx ->
    [R [binary T bxor (need T A Env Ctx) [wide 4294967295 4294967295]]]
  [_ convert T _ R] [A] Env Ctx -> [R [convert T R (need T A Env Ctx)]]
  [_ Op T U R] [A B] Env Ctx ->
    (do (check-operands Op T A B)
        (combine Op T R (need T A Env Ctx) (need U B Env Ctx) Env Ctx))
    where (and (not (= U [])) (not (= Op halves)))
  [F | _] _ _ _ -> (error "invalid operands for ~A" F))

(define combine
  Op T R A B Env Ctx ->
    (if (safe-divisor? B Env Ctx)
        [R [binary T Op A B]]
        (error "unproved divisor for ~A.~A, guard the divisor against zero" T Op))
    where (and (element? Op [quot rem]) (not (signed? T)))
  bor u32 _ A B _ _ -> [u32 (u32-or A B)]
  Op word.t boolean A B _ _ -> [boolean [binary i64 (if (= Op slt) lt le) A B]]
    where (element? Op [slt sle])
  checked-add usize usize X [wide 0 1] Env _ ->
    [usize [binary usize add X [wide 0 1]]] where (room? (identity X Env) Env)
  checked-add usize usize [wide 0 1] X Env _ ->
    [usize [binary usize add [wide 0 1] X]] where (room? (identity X Env) Env)
  checked-sub usize usize [size B] Y Env Ctx ->
    [usize [binary usize sub [size B] Y]]
    where (element? [[] (identity Y Env) (extent (loan B Env (checker.definitions Ctx)))] Env)
  Op T R A B _ _ -> [R [binary T Op A B]])

\\ A typed operand sets the width. In its absence an unqualified
\\ rotation retains its original word.t default. The i32 count
\\ supplies no evidence about the width of the value.
(define stronger
  known _ -> known
  _ known -> known
  literal literal -> literal
  _ _ -> word)

(define evidence
  X -> literal where (shen-jit.fixnum? X)
  [if _ X Y] -> (stronger (evidence X) (evidence Y))
  [Op _ X] -> (evidence X) where (element? Op [do let.discard])
  [Op _ _ X] -> (evidence X) where (element? Op [let jump-table])
  [F X Y] -> (stronger (evidence X) (evidence Y)) where (element? F (arithmetic))
  [F X _] -> (stronger word (evidence X)) where (element? F [rotl rotr])
  [F X _] -> (evidence X) where (element? F [shl shr])
  _ -> known)

(define infer-right?
  X Y -> (prefer-right? (evidence X) Y))

(define prefer-right?
  known _ -> false
  literal Y -> (not (= (evidence Y) literal))
  word Y -> (= (evidence Y) known))

(define operator
  T F -> (let Op (assoc (op-name T F) (value *ops*))
           (if (= Op []) (error "unsupported operator ~A for ~A" F T) Op))
    where (element? T (integers))
  T F -> (error "expected an integer for ~A, got ~A" F (source-type T)))

\\ Typecheck the informative operand once. Keep both operands in source
\\ order in the IR, even when the right one supplied the type.
(define directed
  F X Y Want Env Ctx ->
    (primitive (operator Want F) [X Y] Env Ctx)
    where (and (element? Want (integers)) (not (element? F (relations))))
  F X Y _ Env Ctx ->
    (let Left (evidence X)
         Right (if (or (= Left known) (element? F (shifts))) literal (evidence Y))
      (cases (= Left known) (infer-op F X Y false Env Ctx)
             (= Right known) (infer-op F X Y true Env Ctx)
             (or (element? F [rotl rotr]) (= Left word) (= Right word))
               (primitive (operator word.t F) [X Y] Env Ctx)
             true (error "ambiguous ~A, specify an integer type" F))))

(define infer-op
  F X Y Right Env Ctx ->
    (let Known (expr (if Right Y X) [] Env Ctx)
         T (hd Known)
         Row (operator T F)
         Op (nth 2 Row)
         _ (check-operands Op T X Y)
         A (if Right (need T X Env Ctx) (nth 2 Known))
         B (if Right (nth 2 Known) (need (nth 4 Row) Y Env Ctx))
      (combine Op T (nth 5 Row) A B Env Ctx)))

(define arguments
  [T --> More] [A | Rest] Env Ctx ->
    [[(kind T) (need T A Env Ctx)] | (arguments More Rest Env Ctx)]
  [result.t _] [] _ _ -> []
  [handle _] [] _ _ -> []
  T [] _ _ -> [] where (or (view? T) (not (cons? T)))
  _ _ _ _ -> (error "wrong argument count"))

(define result
  [_ --> More] -> (result More)
  T -> T)

\\ Supply a declared slice context even on paths that normally infer
\\ their input type. A generic template still specializes on the actual.
(define contextual
  [readable] E Env Ctx -> (readable-view (expr E [readable] Env Ctx))
  [slice T] E Env Ctx -> [[slice T] (need [slice T] E Env Ctx)]
  T E Env Ctx -> (expr E T Env Ctx))

(define field-place
  Base At E [] [] _ _ -> [[At E] Base]
  Base At E N [Index] Env Ctx ->
    (array-field Base At E N (need usize Index Env Ctx)) where (number? N)
  _ _ _ _ _ _ _ -> (error "wrong number of field arguments"))

(define array-field
  Base At E N [wide 0 I] -> [[(+ At (* (field-width E) I)) E] Base] where (< I N)
  _ _ _ N [wide _ _] -> (error "field index outside length ~A" N)
  Base At E N I -> [[At E] [field-index Base N I E]])

(define template-inputs
  [] [] _ _ -> []
  [T | Ts] [A | As] Env Ctx ->
    (let Want (if (or (scalar? T) (element? T [[slice u8] [slice i32] [slice usize]])) T [])
      [(contextual Want A Env Ctx) | (template-inputs Ts As Env Ctx)]))

(define check-call
  [_ as-word [T --> U]] [X] Env Ctx -> [U (need T X Env Ctx)]
  \\ Check the source operands while the trace still names the accessor.
  \\ VM calls take only words, so no argument needs padding.
  [_ [word-address T I] _] [X] Env Ctx ->
    [usize [binary usize add (need [handle T] X Env Ctx) [wide 0 (* 8 I)]]]
  [_ [word-get T I] [_ --> E]] [X] Env Ctx ->
    [E [call vm.load [[usize (need [handle T] X Env Ctx)] [usize [wide 0 I]]]]]
  [_ [word-set T I] [_ --> [E --> _]]] [X V] Env Ctx ->
    [i32 [call vm.store [[usize (need [handle T] X Env Ctx)] [usize [wide 0 I]]
                         [usize (need E V Env Ctx)]]]]
  [_ [read-field At E N] [T --> _]] [B | Args] Env Ctx ->
    [E [read-field | (field-place (need T B Env Ctx) At (kind E) N Args Env Ctx)]]
  [_ [write-field At E N] [T --> _]] [B | Args] Env Ctx ->
    (let Rev (reverse Args)
         Place (field-place (need T B Env Ctx) At (kind E) N (reverse (tl Rev)) Env Ctx)
      [E [write-field | (append Place [(need E (hd Rev) Env Ctx)])]]) where (cons? Args)
  [F _ _ _ _ [sequence | _]] _ _ _ -> (error "~A requires an explicit into destination" F)
  D Args Env Ctx ->
    (let Rev (reverse Args)
         Ins (template-inputs (hd (template-parts (nth 3 D))) (reverse (tl Rev)) Env Ctx)
      (instance D Ins (callback (hd Rev) Env Ctx) Env Ctx))
    where (and (template? D) (= (length Args) (nth 2 D)))
  D _ _ _ -> (error "expected ~A arguments, the last a known callback" (nth 2 D)) where (template? D)
  [F N Sig _ _ | Info] Args Env Ctx ->
    (let Actual (arguments Sig Args Env Ctx)
         _ (prove-inputs (requirements Info) F Actual Env Ctx)
         _ (record-edge F Actual Env Ctx)
      [(result Sig) [call F (actuals Actual)]]) where (> N 0)
  _ _ _ _ -> (error "expected a declared function with arguments"))

\\ Want supplies the context for literal leaves. A let needs its own evidence.
(define double
  N -> (let B (shen-jit.f64! (shen-jit.bytes 8) 0 (shen-jit.float N))
         [float [wide (shen-jit.u32 B 4) (shen-jit.u32 B 0)]]))

(define equal
  [boolean [tag E]] true _ _ -> [boolean [tag E]]
  [T A] Y Env Ctx -> [boolean [binary T eq A (need T Y Env Ctx)]]
    where (element? T [boolean | (integers)])
  _ _ _ _ -> (error "equality needs a boolean or integer"))

\\ Retain the private operation until after the specialized body audit.
(define private
  Op [T Expr] -> [T [sys Op Expr]])

\\ A literal array index keeps its static offset. A computed one is an
\\ unsigned word, as for byte views.
(define element-place
  At N [wide 0 I] -> [(+ At (* 4 I))] where (< I N)
  _ N [wide _ _] -> (error "index outside an array of ~A" N)
  At N I -> [At N I])

(define static-use
  _ [get array At N] [I] Env Ctx ->
    [i32 [fetch | (element-place At N (need usize I Env Ctx))]]
  _ [set array At N] [I V] Env Ctx ->
    [i32 [store | (append (element-place At N (need usize I Env Ctx)) [(need i32 V Env Ctx)])]]
  _ [get i32 At _] [] _ _ -> [i32 [fetch At]]
  _ [set i32 At _] [V] Env Ctx -> [i32 [store At (need i32 V Env Ctx)]]
  _ [get usize At _] [] _ _ -> [usize [fetch usize At]]
  _ [set usize At _] [V] Env Ctx -> [usize [store usize At (need usize V Env Ctx)]]
  _ [set fn-i32 At _] [[fn F]] _ Ctx -> [i32 [install At F]]
    where (element? F (program.callbacks (checker.program Ctx)))
  F [set fn-i32 | _] _ _ _ -> (error "~A takes (fn F), with F from i32 to i32" F)
  F [get fn-i32 | _] _ _ _ -> (error "call ~A with invoke" F)
  F [_ byte-array | _] _ _ _ -> (error "~A is a view, use at and put-byte" F)
  F [get array | _] _ _ _ -> (error "~A takes an index" F)
  F [set array | _] _ _ _ -> (error "~A takes an index and a value" F)
  F [] _ _ _ -> (error "undefined function ~S" F)
  F [get | _] _ _ _ -> (error "~A takes no arguments" F)
  F _ _ _ _ -> (error "~A takes one value" F))

(define static-callback
  _ [get fn-i32 At _] -> At
  F _ -> (error "~A is not a static callback" F))

\\ Check even literals in bodies that may never reach the emitter.
(define checked-string
  S -> (if (> (shen-jit.bytes-length S) 65535) (error "literal exceeds 65535 bytes (got ~A)" (shen-jit.bytes-length S)) S))

\\ Restore the enclosing expression on success. On failure keep the
\\ innermost list for the definition or specialization boundary to report.
(define expr
  E Want Env Ctx ->
    (let Trace (checker.trace Ctx)
         Outer (trace.expression Trace)
         _ (trace.expression-> Trace E)
         R (infer E Want Env Ctx)
         _ (if (= (trace.sites Trace) []) skip (remember Trace (nth 2 R)))
         _ (trace.expression-> Trace Outer)
      R) where (cons? E)
  E Want Env Ctx -> (infer E Want Env Ctx))

(define readable-view
  [View V] -> [[slice (nth 2 View)] V] where (view-shape? View)
  _ -> (error "expected a readable view"))

(define borrow-slice
  [[span T] V] -> [[slice T] V]
  _ -> (error "expected a span"))

(define array-borrow
  [_ _ array At N] -> [[span i32] [array-view At N]]
  [_ _ byte-array At N] -> [[span u8] [array-view At N]]
  _ -> (error "expected a declared array"))

\\ Failure is an ordinary value here, a result or a boolean flag.
(define check-discard
  [rigid T] -> (error "ignored generic value of type ~A in do, bind _ in let" T)
  T -> (error "ignored result.t/boolean value in do; check it or bind _ in let")
    where (or (= T boolean) (and (cons? T) (= (hd T) result.t)))
  _ -> skip)

(define sequenced
  [_ A] [T B] -> [T [seq A B]])

(define infer
  [jump-table X [dispatch [] Lo Last Rows] Body] Want Env Ctx ->
    (let T (hd (variable X Env))
         _ (if (element? T (integers)) true (error "jump-table requires an integer selector"))
         _ (table-key T Lo)
         _ (table-key T (+ Lo Last))
         R (expr Body Want Env Ctx)
      [(hd R) (dispatch-expression T X Lo Last Rows (nth 2 R))])
  [ok X] [result.t [E * A]] Env Ctx ->
    [[result.t [E * A]] [variant 1 (kind A) (need A X Env Ctx)]]
  [err X] [result.t [E * A]] Env Ctx ->
    [[result.t [E * A]] [variant 0 (kind E) (need E X Env Ctx)]]
  [Op X] _ Env Ctx -> (project-result Op (expr X [] Env Ctx))
    where (element? Op [result.ok? result.value result.error])
  [type E T] _ Env Ctx ->
    [T (need T E Env Ctx)] where (sum? T (program.values (checker.program Ctx)))
  [let X V Body] Want Env Ctx ->
    (expr Body Want [[X [known (known-function V Env)]] | Env] Ctx)
    where (and (variable? X) (variable? V) (alias? (assoc V Env)))
  [F Arg] _ Env Ctx -> (apply-known (known-function F Env) Arg Env Ctx)
    where (variable? F)
  [Op | Args] _ Env Ctx -> (private Op (service (assoc Op (value *linux*)) Args Env Ctx))
    where (cons? (assoc Op (value *linux*)))
  [bytes S] _ _ _ -> [[slice u8] [bytes (checked-string S)]] where (string? S)
  [read-only B] _ Env Ctx -> (borrow-slice (expr B [] Env Ctx))
  [length B] _ Env Ctx -> [usize [size (nth 2 (contextual [readable] B Env Ctx))]]
  [Op B I] _ Env Ctx ->
    (let K (cases (= Op read-le16) 2 (= Op read-le32) 4 true 8)
      [usize [load-le K (need [slice u8] B Env Ctx) (need usize I Env Ctx)]])
    where (element? Op [read-le16 read-le32 read-le64])
  [at B I] _ Env Ctx ->
    (let View (contextual [readable] B Env Ctx)
         Base (nth 2 View)
         T (nth 2 (hd View))
      [T [(cases (= T u8) at (= T i32) at-i32 true at-usize) Base (checked-index T Base I Env Ctx)]])
  [Op B I V] _ Env Ctx ->
    (let T (put-type Op)
         Base (need [span T] B Env Ctx)
      [[span T] [Op Base (checked-index T Base I Env Ctx) (need T V Env Ctx)]])
    where (put? Op)
  [into.sequence Out [fn F] In] _ Env Ctx ->
    (check-sequence (assoc F (checker.definitions Ctx)) (need [span u8] Out Env Ctx)
                       (need [slice u8] In Env Ctx) Env Ctx)
  [into Out F In] _ Env Ctx ->
    (map-into (need [span u8] Out Env Ctx) (known-function F Env)
                  (need [slice u8] In Env Ctx) Env Ctx)
  [inc I] _ Env Ctx -> (increment I Env Ctx) where (= [] (assoc inc (checker.definitions Ctx)))
  [usize.inc I] _ Env Ctx -> (increment I Env Ctx)
  [let X [arena-words A N Failure] Body] _ Env Ctx ->
    (let _ (if (and (variable? X) (fits? i32 Failure)
                    (cons? (assoc sys.take (checker.definitions Ctx))))
               skip
               (error "arena-words requires arena service, variable and i32 failure literal"))
         Owner (need [arena u8] A Env Ctx)
         Count (need usize N Env Ctx)
         Depth (length Env)
         Inner [[X [span usize] [[bound Depth] Depth [bound Depth] []]] | Env]
         R (need i32 Body Inner Ctx)
      [i32 [bind X pair [arena-space Owner [span Count]]
             [branch [binary usize eq [first [local pair X]] [wide 0 0]] (constant i32 Failure) R]]])
  [let X [arena-record A T Failure] Body] _ Env Ctx ->
    (let Layout (assoc [ref T] (program.values (checker.program Ctx)))
         _ (if (and (variable? X) (cons? Layout) (fits? i32 Failure)
                    (cons? (assoc sys.take (checker.definitions Ctx))))
               skip
               (error "arena-record requires arena service, variable, record and i32 failure literal"))
         Owner (need [arena u8] A Env Ctx)
         R (need i32 Body [[X [ref T]] | Env] Ctx)
      [i32 [bind X usize [arena-space Owner [ref (nth 2 Layout)]]
             [branch [binary usize eq [local usize X] [wide 0 0]] (constant i32 Failure) R]]])
  [let X [stack-record T] Body] Want Env Ctx ->
    (check-record X (assoc [ref T] (program.values (checker.program Ctx))) Body Want Env Ctx)
  [let X [stack-bytes N] Body] Want Env Ctx -> (check-scratch X u8 N Body Want Env Ctx)
  [let X [stack-i32 N] Body] Want Env Ctx -> (check-scratch X i32 N Body Want Env Ctx)
  [float N] _ _ _ -> (double N) where (number? N)
  N _ _ _ -> (double N) where (and (number? N) (not (shen-jit.fixnum? N)))
  [Op A B] _ Env Ctx ->
    [(if (element? Op [fl+ fl* fl- fl/]) float boolean)
     [binary float Op (need float A Env Ctx) (need float B Env Ctx)]]
    where (element? Op [fl+ fl* fl- fl/ fl< fl>])
  [not X] _ Env Ctx -> [boolean [binary boolean eq (need boolean X Env Ctx) [literal 0]]]
    where (= (assoc not (checker.definitions Ctx)) [])
  [= N Y] _ Env Ctx -> (equal (expr Y [] Env Ctx) N Env Ctx) where (number? N)
  [= X Y] _ Env Ctx ->
    (let B (expr Y [] Env Ctx) T (hd B)
      [boolean [binary T eq (need T X Env Ctx) (nth 2 B)]])
    where (infer-right? X Y)
  [= X Y] _ Env Ctx -> (equal (expr X [] Env Ctx) Y Env Ctx)
  N [] _ _ -> (error "ambiguous literal ~S, specify its type with (type ~S i32) or another integer type" N N) where (number? N)
  N T _ _ -> [T (constant T N)] where (and (number? N) (element? T (integers)))
  true _ _ _ -> [boolean [literal 1]]
  false _ _ _ -> [boolean [literal 0]]
  X _ Env _ -> (variable X Env) where (variable? X)
  O _ _ Ctx -> (array-borrow (assoc O (program.slots (checker.program Ctx)))) where (name? O)
  [type E T] _ Env Ctx -> [T (need T E Env Ctx)] where (element? T (integers))
  [invoke F V] _ Env Ctx ->
    [i32 [indirect (static-callback F (static-cell F (program.slots (checker.program Ctx))))
                   (need i32 V Env Ctx)]]
  [write-bytes Fd S] _ _ _ -> [i32 [write Fd (checked-string S)]]
    where (and (element? Fd [1 2]) (string? S))
  [do A B] Want Env Ctx ->
    (let First (expr A [] Env Ctx)
         _ (check-discard (hd First))
      (sequenced First (expr B Want Env Ctx)))
  [let.discard A B] Want Env Ctx -> (sequenced (expr A [] Env Ctx) (expr B Want Env Ctx))
  [let X Value Body] Want Env Ctx ->
    (let V (expr Value [] Env Ctx)
         R (expr Body Want (bind-value X (hd V) (nth 2 V) Env Ctx) Ctx)
      [(hd R) [bind X (kind (hd V)) (hd (tl V)) (hd (tl R))]]) where (variable? X)
  [if Test Yes No] [] Env Ctx ->
    (let P (need boolean Test Env Ctx)
         B (expr No [] (facts (assumptions P false []) Env (checker.definitions Ctx)) Ctx)
         A (need (hd B) Yes (facts (assumptions P true []) Env (checker.definitions Ctx)) Ctx)
      [(hd B) [branch P A (nth 2 B)]])
    where (infer-right? Yes No)
  [if Test Yes No] Want Env Ctx ->
    (let P (need boolean Test Env Ctx)
         A (contextual Want Yes (facts (assumptions P true []) Env (checker.definitions Ctx)) Ctx)
         B (need (hd A) No (facts (assumptions P false []) Env (checker.definitions Ctx)) Ctx)
      [(hd A) [branch P (hd (tl A)) B]])
  [F | Args] _ Env Ctx -> (primitive (operator word.t F) Args Env Ctx)
    where (element? F (word-only))
  [F A B] Want Env Ctx -> (directed F A B Want Env Ctx) where (operator? F)
  [F | Args] _ Env Ctx ->
    (let Op (assoc F (value *ops*))
         D (if (= Op []) (assoc F (checker.definitions Ctx)) [])
      (cases (cons? Op) (primitive Op Args Env Ctx)
             (cons? D) (check-call D Args Env Ctx)
             true (static-use F (static-cell F (program.slots (checker.program Ctx))) Args Env Ctx)))
  E _ _ _ -> (error "unsupported expression ~S" E))

\\ Match the flat source annotation against Shen's right-associated signature.
(define clause
  [T --> More] [T --> | Rest] -> (clause More Rest)
  U [U } | Rest] -> Rest
  _ _ -> (error "expected a flat native signature"))

(define body
  F [T --> More] [X | Rest] Env Ctx Info ->
    (body F More Rest [[X T] | Env] Ctx Info)
    where (and (variable? X) (= [] (assoc X Env)))
  F U [Arrow Body] Env Ctx Info ->
    (let Params (reverse Env)
         _ (trace.caller-> (checker.trace Ctx) [F Params])
         Inner (assume-inputs (requirements Info) Params Env)
         E (need U Body Inner Ctx)
         _ (check-returns (guarantees Info) E Params Inner Ctx)
         Definitions (checker.definitions Ctx)
         _ (if (carries-loan? U)
               (check-owner (assoc F Definitions) E Env Definitions)
               skip)
      [F (formals Env) E])
    where (and (or (view? U) (not (cons? U)) (element? (hd U) [result.t handle])) (= Arrow (intern "->")))
  _ _ _ _ _ _ -> (error "expected one clause with distinct variable parameters"))

(define check-function
  [F N Sig _ [define F { | Rest] | Info] Ctx ->
    (body F Sig (clause Sig Rest) [] Ctx Info) where (> N 0)
  [main 0 [--> i32] _ [define main { --> i32 } Arrow Body]] Ctx ->
    (do (trace.caller-> (checker.trace Ctx) [main []]) [main [] (need i32 Body [] Ctx)]) where (= Arrow (intern "->"))
  _ _ -> (error "invalid native clause"))

(define callback-arguments
  [] -> []
  [[F 1 [i32 --> i32] _ _ | Info] | Rest] -> [F | (callback-arguments Rest)]
    where (= [] (requirements Info))
  [_ | Rest] -> (callback-arguments Rest))

\\ Keep private names out of source and the audited application body.
\\ Both reachability and instruction selection see these same two calls.
\\ Bind the owner once before checking space and advancing the cursor.
(define reserve-space
  A Bytes ->
    (let Args [[pair [local pair A]] [usize Bytes]]
      [branch [call sys.room Args] [call sys.take Args] [wide 0 0]]))

(define expand-space
  Owner [ref N] ->
    (let A (fresh-parameter Owner)
      [bind A pair Owner (reserve-space A [wide 0 N])])

  \\ Check count <= UINT64_MAX >> 3 before scaling. A zero-length
  \\ reservation succeeds with the current nonzero payload address.
  Owner [span Count] ->
    (let A (fresh-parameter Count)
         N (fresh-parameter A)
         K [local usize N]
         Fits [binary usize le K [wide 536870911 4294967295]]
         P [branch Fits (reserve-space A [binary usize shl K [literal 3]]) [wide 0 0]]
      [bind A pair Owner [bind N usize Count [pair P K]]]))

\\ Structural facts for reachability, worker checks and Datalog.
\\ A key is opaque. Only the actual arguments can contain more calls.
(define body-events
  [arena-space A Size] -> (body-events (expand-space A Size))
  [call F Args] -> [[call F] | (body-events Args)]
  [address F | _] -> [[address F]]
  [install Offset F] -> [[install Offset F]]
  [indirect Offset Arg] -> [[indirect Offset] | (body-events Arg)]
  [sys Op E] -> [[sys Op] | (body-events E)]
  [Op | Kids] -> [[Op] | (body-events Kids)]
    where (or (put? Op)
              (element? Op [load-le read-field write-field fetch store array-view write at at-i32 at-usize]))
  Xs -> (mapcan (function body-events) Xs) where (cons? Xs)
  _ -> [])

\\ clone and signals can enter these bodies without a checked call.
(define entry-keys
  Ds ->
    (let Keys (mapcan (/. F (if (cons? (assoc F Ds)) [F] []))
                      [main sys.boot sys.worker sys.interrupt sys.sample])
      (if (element? sys.sample Keys) [sys.restorer | Keys] Keys)))

\\ Installations in dead code still contribute possible pointer targets.
(define pointer
  [address F] -> [F]
  [install _ F] -> [F]
  _ -> [])

(define callee
  [call F] -> [F]
  _ -> [])

(define initial-root
  [_ _ fn-i32 _ F] -> [F]
  _ -> [])

(define call-info
  Ds Slots ->
    (let Graph (map (/. D [(hd D) | (body-events (nth 3 D))]) Ds)
         Roots (append (entry-keys Ds)
                       (mapcan (function initial-root) Slots)
                       (mapcan (/. Row (mapcan (function pointer) (tl Row))) Graph))
      [Roots (map (/. Row [(hd Row) | (mapcan (function callee) (tl Row))]) Graph)]))

\\ Direct tail cycles through other functions would still grow the stack.
\\ Keep ordinary non-tail recursion available without a constant-stack claim.
(define edges
  F [dispatch _ _ _ Body] -> (edges F Body)
  F [scratch _ [T _] E] ->
    (let Edges (edges [] E)
      (if (element? F Edges)
          (error "self tail transfer inside ~A scope in ~A" (cases (= T u8) stack-bytes (= T ref) stack-record true stack-i32) F)
          Edges))
  F [call G _] -> (if (= F G) [] [G])
  F [branch _ A B] -> (append (edges F A) (edges F B))
  F [bind _ _ _ E] -> (edges F E)
  F [seq _ E] -> (edges F E)
  _ _ -> [])

(define visit
  [] _ _ Done -> Done
  [F | Rest] Graph Path Done -> (visit Rest Graph Path Done) where (element? F Done)
  [F | _] _ Path _ -> (error "unsupported mutual tail recursion through ~A" F)
    where (element? F Path)
  [F | Rest] Graph Path Done ->
    (let Seen (visit (tl (assoc F Graph)) Graph [F | Path] Done)
      (visit Rest Graph Path [F | Seen])))

(define outgoing
  [F _ Body] -> [F | (edges F Body)])

(define functions-checked
  Ds -> (let Graph (map (function outgoing) Ds)
             _ (visit (map (function hd) Ds) Graph [] [])
          Ds))

\\ Keep the checked branch tree for analysis and proof paths. Normalize
\\ narrow selectors in 32 bits so subtraction cannot wrap at 8 or 16.
(define dispatch-expression
  T X Lo Last Rows Body ->
    (let Width (if (= (bits T) 64) T i32)
         Index [binary Width sub [local T X] (constant T Lo)]
      [dispatch Index Last Rows Body]))

\\ Equal expressions can occur at different offsets. The dictionary
\\ groups equal trees, but only the very same node owns a location.
(set *trap-sites* [])

(define track-sites
  Trace F Site Form ->
    (if (= (value *trap-sites*) []) skip (trace.sites-> Trace [F Site Form])))

(define checked-site?
  [binary _ Op _ _] -> (element? Op [checked-add checked-sub checked-mul checked-quot checked-rem])
  [field-index | _] -> true
  [fetch _ _ _] -> true
  [store _ _ _ _] -> true
  [Op | _] -> (or (element? Op [at at-i32 at-usize load-le]) (put? Op))
  _ -> false)

(define remember
  Trace [read-field _ Base] -> (remember Trace Base) where (= (hd Base) field-index)
  Trace [write-field _ Base _] -> (remember Trace Base) where (= (hd Base) field-index)
  Trace E ->
    (let Info (trace.sites Trace)
         Site (nth 2 Info)
         At (blame Site (nth 3 Info) Trace)
         File (trap-file (value *trap-sites*) Site)
      (save-site E (make-string "~A at ~A" (hd Info) (trap-location At File)))) where (checked-site? E)
  _ _ -> skip)

(define bucket
  E -> (let Hit (shen-jit.dict-find (value *trap-sites*) E)
         (if (cons? Hit) (tl Hit) [])))

(define save-site
  E At -> (shen.dict-> (value *trap-sites*) E [[E At] | (bucket E)]))

(define source-of
  E [[Node At] | Rest] -> (if (shen-jit.same? E Node) At (source-of E Rest))
  _ [] -> [])

\\ Generated checks without a reader node still name their function.
(define function-site
  F -> (if (= (value *trap-sites*) []) [] (make-string "~A at <generated>" F)))

(define trap-site
  E -> (source-of E (bucket E)) where (and (not (= (value *trap-sites*) [])) (checked-site? E))
  _ -> [])

(define inherit-site
  Old New -> (let At (trap-site Old)
               (if (= At []) New (do (save-site New At) New))))

\\ Substitution rebuilds the enclosing nodes. Carry the location of
\\ each rebuilt check, leaving the replacement's own sites alone.
(define site-subst
  New Old E -> (subst New Old E) where (= (value *trap-sites*) [])
  New Old E -> New where (= Old E)
  New Old E -> (inherit-site E (map (site-subst New Old) E)) where (cons? E)
  _ _ E -> E)

(define diagnosed
  Options Forms Work ->
    (let Old (value *trap-sites*)
         Table (shen.dict 1024)
         _ (map (remember-file Table) Forms)
         _ (set *trap-sites* Table)
         Result (trap-error (thaw Work)
                  (/. E (do (set *trap-sites* Old) (simple-error (error-to-string E)))))
         _ (set *trap-sites* Old)
      Result) where (element? "--diagnose-traps" Options)
  _ _ Work -> (thaw Work))

(define checked
  [F _ _ Site _ [sequence Rows]] P ->
    (trap-error (sequence-loop F Rows (program.proofs P))
      (/. E (error "~S: type error in ~A: ~A" (site Site) F (error-to-string E))))
  [F N Sig Site Form | Info] Program ->
    (let Ctx (checking Program)
         Trace (checker.trace Ctx)
         _ (track-sites Trace F Site Form)
      (trap-error
        (let Input (normal Sig Form Trace)
          (check-function [F N Sig Site Input | Info] Ctx))
        (/. Error (error "~S: type error in ~A: ~A" (blame Site Form Trace) F (error-to-string Error))))))

(define check-with
  [[[main 0 [--> i32] Site [define main { --> i32 } Arrow N]]] [] [] []] _ ->
    (trap-error [return i32 (part i32 N)]
                (/. E (error "~S: ~A" (site Site) (error-to-string E))))
    where (and (= Arrow (intern "->")) (number? N))
  [Definitions | _] _ -> (error "missing main") where (= [] (assoc main Definitions))
  Typed Trusted -> (check-bodies Typed Trusted))

(define check-bodies
  Typed Trusted -> (check-bodies-with Typed Trusted (function direct-proof?)))

\\ Install a trusted solver per compilation. Its only inputs are the
\\ obligation and immutable lexical facts. It cannot publish a body.
(define check-bodies-with
  [Definitions Records Arrays Values] Trusted Proofs ->
    (let Callbacks (callback-arguments Definitions)
         Layout (storage-layout (records Records Callbacks [0 []]) Arrays)
         Slots (nth 3 Layout)
      [functions (compile-defs Definitions Slots Callbacks Values Trusted Proofs) Layout]))

\\ Keep the raw interface private even when the application names a function
\\ or field that would otherwise capture one of the compiler's helpers.
(define internal?
  Name -> (and (>= (shen-jit.bytes-length Name) 4)
               (= "s" (pos Name 0))
               (= "y" (pos Name 1))
               (= "s" (pos Name 2))
               (= "." (pos Name 3))))

\\ Source never has access to sys. After checking, allow only the
\\ address node for a validated C entry when ffi was requested.
(define public
  [sys ffi.callback [address F _]] true -> (public F false)
  [sys ffi.callback _] false -> (error "ffi.callback requires the ffi service")
  [A | D] Ffi -> (do (public A Ffi) (public D Ffi))
  X _ -> (error "reserved Linux service name ~A" X)
    where (and (symbol? X) (or (= X sys) (internal? (str X))))
  _ _ -> true)

(define public-form
  [Site Form] ->
    (trap-error (public Form false)
      (/. E (error "~S: ~A" (site Site) (error-to-string E)))))

\\ Only injected definitions may contain private calls. For specialized
\\ keys the defining template determines origin, never the callback.
(define origin
  [Template _ _] -> Template
  F -> F)

\\ A generated loop is reported at its producer or callback. It never
\\ inherits that declaration's privileges.
(define source-name
  [into F] -> F
  Key -> (origin Key))

(define trusted
  [_ [define F | _]] -> [F]
  _ -> [])

(define audit-body
  Definition Trusted Ffi ->
    (if (element? (origin (hd Definition)) Trusted)
        skip
        (public Definition Ffi)))

(define audit
  [functions Bodies Layout] Trusted Ffi ->
    (do (map (/. Body (audit-body Body Trusted Ffi)) Bodies)
        [functions Bodies Layout])
  Literal _ _ -> Literal)

\\ collect has rejected duplicate declarations across both origins.
\\ Only names taken from compiler-injected forms receive privileges.
(define check-library
  Typed Library Modules ->
    (let Trusted (mapcan (function trusted) Library)
         Checked (check-with Typed Trusted)
      (audit Checked Trusted (element? ffi Modules))))

(define reachable-bodies
  [] _ Seen -> Seen
  [F | More] Graph Seen -> (reachable-bodies More Graph Seen) where (element? F Seen)
  [sys.restorer | More] Graph Seen -> (reachable-bodies More Graph [sys.restorer | Seen])
  [F | More] Graph Seen ->
    (let Calls (tl (assoc F Graph))
      (reachable-bodies (append Calls More) Graph [F | Seen])))

\\ Select bodies only after checking them all, worker isolation included.
\\ Keep what the entry point, native entries and callbacks reach, or with
\\ --keep-unused every application definition and what it reaches. Return
\\ the program with the roots and call graph it had before selection.
(define select-program
  [[Kind Ds Layout] _ Library] KeepUnused ->
    (let Calls (call-info Ds (nth 3 Layout))
         Unused (if KeepUnused (application Ds (mapcan (function trusted) Library)) [])
         Keep (reachable-bodies (append (hd Calls) Unused) (nth 2 Calls) [])
      [[Kind (live-rows Ds Keep) Layout] (hd Calls) (live-rows (nth 2 Calls) Keep)])
    where (element? Kind [functions linux])
  [Constant _ _] _ -> [Constant [main] [[main]]])

(define application
  Ds Trusted -> (mapcan (/. D (if (element? (source-name (hd D)) Trusted) [] [(hd D)])) Ds))

\\ A definition and its outgoing edges have the same key.
(define live-rows
  Rows Live -> (mapcan (/. Row (if (element? (hd Row) Live) [Row] [])) Rows))

\\ Both targets accept a plain program with no injected services.
(define prepare-plain
  Forms ->
    (let _ (map (function public-form) Forms)
         Typed (typed (source-profile Forms))
         Declarations (hd Typed)
         Main (assoc main Declarations)
      (if (and (cons? Main) (= (nth 2 Main) 2))
          (error "two-argument main needs Linux startup")
          [(audit (check-with Typed []) [] false) Declarations []]))))
