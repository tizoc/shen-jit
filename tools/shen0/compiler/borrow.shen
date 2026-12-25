(shen.x.namespace shen0
  (import struct defstruct)
  (use shen-jit)
  (externals [borrows nonzero one-of dispatch ref add sub mul checked-add checked-sub checked-mul
              arena argument array-view at binary bound branch byte bytes eq fixed fl< fl>
              forward ge gt i32 image into le literal local lt pair pool put-byte put-i32 put-usize
              read-only result.t scratch separate seq size skip sle slice slt span static sys
              sys.expect sys.len sys.payload sys.span tagged u8 usize variant whole wide])
  (export direct-proof? assumptions put? put-type)

(defstruct instances
  (mutable keys)
  (mutable bodies)
  (mutable obligations)
  (mutable calls))

\\ Program data and the registry live for one compilation. Each function
\\ and callback instance gets its own trace, including recursive instances.
(defstruct program definitions summaries slots callbacks values registry abstract proofs)
(defstruct checker program definitions trace)

\\ Only direct calls produce facts. Avoid searching the full definition
\\ list again at every let when most functions have no guarantees.
(define summaries
  [] -> []
  [[F _ _ _ _ | Info] | Rest] ->
    [[F | (guarantees Info)] | (summaries Rest)] where (cons? (guarantees Info))
  [_ | Rest] -> (summaries Rest))

(define checking-program
  Definitions Slots Callbacks Values Abstract Proofs ->
    (:program summaries <- (summaries Definitions) abstract <- Abstract proofs <- Proofs definitions <- Definitions
              slots <- Slots
              callbacks <- Callbacks
              values <- Values
              registry <- (:instances keys <- [] bodies <- [] obligations <- [] calls <- [])))

(define checking
  Program ->
    (:checker program <- Program definitions <- (program.definitions Program) trace <- (trace)))

\\ A view has the private two-word representation [base, element count].
\\ Plain view returns are whole. A tagged success can be a prefix.
\\ A template can bind a view before its element type is concrete.
(define view-shape?
  [K _] -> (element? K [slice span])
  _ -> false)

(define data-view?
  T -> (and (view-shape? T) (element? (nth 2 T) [u8 i32 usize])))

(define view?
  T -> (or (data-view? T) (element? T [[pool u8] [arena u8]])))

\\ Only the success arm can carry this borrow. A tagged result is
\\ never a view itself and cannot satisfy a whole-view contract.
(define into-type
  -> [result.t [i32 * [span u8]]])

(define carries-loan?
  T -> (or (view? T) (= T (into-type))))

\\ Only these stable operations may occur in a guard. Substitute fresh
\\ parameters and immutable projections so successive clauses refer to
\\ the same input, even when their pattern variables differ.
(define guard
  X Env _ -> (hd (tl (tl (assoc X Env)))) where (and (variable? X) (cons? (assoc X Env)))
  \\ Keep boolean literals distinct from names resolved as static arrays.
  X _ _ -> X where (or (number? X) (element? X [true false]) (name? X))
  E Env Trace -> (rewrite Trace E (freeze (guard-call E Env Trace))) where (cons? E)
  E _ _ -> (error "unsupported guard variable ~S" E))

\\ Numeric guards use the same comparison table as expression checking.
\\ The native checker still validates each operand and its access facts.
(define comparison?
  [_ Op T T boolean] -> (element? Op [eq lt le gt ge slt sle])
  _ -> false)

(define guard-call
  [F | Args] Env Trace -> [F | (map (/. A (guard A Env Trace)) Args)]
    where (or (element? F [if = fl< fl> length at read-only])
              (element? F (relations)) (element? F (unsigned-relations))
              (comparison? (assoc F (value *ops*))))
  E _ _ -> (error "unsupported or effectful guard ~S" E))

\\ Names resolve to a parameter or a lexical binding depth. Aliasing
\\ a local copies its identity. A fresh expression never reuses a proof.
(define identity
  [local _ X] Env -> (key (assoc X Env))
  [wide H L] _ -> [wide H L]
  [literal N] _ -> [literal N]
  _ _ -> [])

(define key
  [X _] -> X
  [_ _ Key] -> Key)

(define borrow-type
  [] _ -> skip
  [[borrows static]] Sig -> skip where (data-view? (result Sig))
  [[borrows static]] _ -> (error "static requires a slice or span result")
  [[borrows 1]] [[arena u8] --> [_ --> [slice u8]]] -> skip
  [[borrows | Ks]] Sig -> (map (/. K (borrow-input K Sig (result Sig))) Ks))

(define borrow-input
  1 [[span u8] --> _] R -> skip where (= R (into-type))
  1 [T --> _] T -> skip where (view? T)
  1 [[span T] --> _] [slice T] -> skip
  1 _ _ -> (error "borrow argument must supply the result view")
  K [_ --> More] T -> (borrow-input (- K 1) More T))

\\ A loan is [storage lifetime range origins], entirely in the checker. A
\\ parameter identifies one incoming view, not a unique allocation.
\\ Lifetime 0 covers this invocation. Larger depths expire earlier.
\\ Origins list the possible parameters or static storage. [] is unknown.
\\ Range keys identify both base and count. [] means no evidence.
(define local-loan
  [X _] -> [[argument X] 0 [whole X] [X]]
  [_ _ Loan] -> Loan)

(define storage
  [Storage _ _ _] -> Storage)

(define extent
  [_ _ Range _] -> Range)

(define outlives?
  [_ Life _ _] Depth -> (and (not (= Life [])) (< Life Depth)))

(define shorter
  [] _ -> []
  _ [] -> []
  A B -> (if (> A B) A B))

\\ At a join, lifetime can survive even when the exact range or
\\ allocation is unknown. Never transfer bounds between alternatives.
(define join-loans
  [A L R X] [B M S Y] ->
    [(if (= A B) A []) (shorter L M) (if (= R S) R [])
     (if (or (= X []) (= Y [])) [] (union X Y))]
  \\ A record or result local has a key in place of a loan.
  _ _ -> [[] [] [] []])

\\ A checked put returns its destination with both identity and extent
\\ intact.
(define put-type
  put-byte -> u8
  put-i32 -> i32
  put-usize -> usize
  _ -> [])

(define put?
  Op -> (not (= (put-type Op) [])))

\\ Follow checked expressions after read-only coercion. Inner bindings
\\ leave no reusable local keys when replayed outside their scope.
(define prefix-loan
  [Storage Life _ Xs] -> [Storage Life [] Xs])

(define loan
  [dispatch _ _ _ Body] Env Ds -> (loan Body Env Ds)
  [local T X] Env _ -> (local-loan (assoc X Env)) where (element? T [pair tagged])
  [variant 1 pair V] Env Ds -> (loan V Env Ds)
  [variant 0 _ _] _ _ -> [[] 0 [] []]
  [call [into _] [[pair Dest] | _]] Env Ds -> (prefix-loan (loan Dest Env Ds))
  [bytes S] _ _ -> [image 0 [fixed image (shen-jit.bytes-length S)] [static]]
  [array-view At N] _ _ -> [[static At] 0 [fixed [static At] N] [static]]
  [Op B _ _] Env Ds -> (loan B Env Ds) where (put? Op)
  [seq _ E] Env Ds -> (loan E Env Ds)
  [bind X T V Body] Env Ds ->
    (let Loan (if (element? T [pair tagged]) (loan V Env Ds) [])
      (loan Body [[X T Loan] | Env] Ds))
  [scratch X _ Body] Env Ds -> (loan Body [[X pair [[] [] [] []]] | Env] Ds)
  [branch _ A [variant 0 _ _]] Env Ds -> (loan A Env Ds)
  [branch _ [variant 0 _ _] B] Env Ds -> (loan B Env Ds)
  [branch _ A B] Env Ds -> (join-loans (loan A Env Ds) (loan B Env Ds))
  [call F Args] Env Ds -> (call-loan (assoc F Ds) Args Env Ds)
  _ _ _ -> [[] [] [] []])

\\ Different handles in one arena share only the mapping lifetime.
(define arena-loan
  [_ Life _ _] -> [[] Life [] []])

\\ Only a checked whole-view contract forwards the range. Calls
\\ still use logical argument positions before the trailing ABI dummy.
(define call-loan
  [_ 2 [[arena u8] --> [_ --> [slice u8]]] _ _ [borrows 1] | _] [[pair A] | _] Env Ds ->
    (arena-loan (loan A Env Ds))
  [_ _ _ _ _ [borrows static] | _] _ _ _ -> [[] 0 [] [static]]
  [_ _ Sig _ _ [borrows | Ks] | _] Args Env Ds ->
    (let Loan (argument-loans Ks Args Env Ds)
      (if (= (result Sig) (into-type)) (prefix-loan Loan) Loan))
  _ _ _ _ -> [[] [] [] []])

(define argument-loans
  [K] Args Env Ds -> (loan (nth 2 (nth K Args)) Env Ds)
  [K | Ks] Args Env Ds ->
    (join-loans (argument-loans [K] Args Env Ds) (argument-loans Ks Args Env Ds)))

\\ Delegation follows declarations backwards, so even a self call
\\ cannot provide its own witness. Every chain ends at a checked lookup.
(define earlier-loan?
  _ _ [] -> false
  F _ [[F | _] | _] -> false
  _ G [[G 2 [[arena u8] --> [_ --> [slice u8]]] _ _ [borrows 1] | _] | _] -> true
  F G [_ | More] -> (earlier-loan? F G More))

(define check-owner
  \\ Only the checked descriptor of an immutable buffer can lend
  \\ its initialized payload. No caller can name the sys operations.
  [_ 2 [[arena u8] --> [usize --> [slice u8]]] _ _ [borrows 1] | _]
  [bind D usize Lookup Result] [[H usize] [A [arena u8]]] _ -> skip
    where (= [Lookup Result]
             [[call sys.expect [[pair [local pair A]] [usize [local usize H]] [usize [wide 0 4]]]]
               [branch [binary usize eq [local usize D] [wide 0 0]] [bytes ""]
                 [sys sys.span [pair [call sys.payload [[usize [local usize D]]]]
                                     [call sys.len [[usize [local usize D]]]]]]]])
  [F 2 [[arena u8] --> [_ --> [slice u8]]] _ _ [borrows 1] | _]
  [call G [[pair [local pair A]] | _]] [_ [A [arena u8]]] Ds -> skip
    where (earlier-loan? F G Ds)
  [_ 2 [[arena u8] --> [_ --> [slice u8]]] _ _ [borrows 1] | _] _ _ _ ->
    (error "cannot prove result borrows a sealed buffer")
  [_ _ _ _ _ [borrows static] | _] E Env Ds ->
    (check-origins (loan E Env Ds) [static])
  [_ N Sig _ _ [borrows K] | _] E Env Ds ->
    (let Expected (local-loan (nth (+ 1 (- N K)) Env))
         Actual (loan E Env Ds)
         Prefix (= (result Sig) (into-type))
      (if (if Prefix (= (prefix-loan Expected) (prefix-loan Actual)) (= Expected Actual))
          skip
          (error "cannot prove result borrows argument ~A on every return" K)))
  [_ N _ _ _ [borrows | Ks] | _] E Env Ds ->
    (check-origins (loan E Env Ds) (map (/. K (hd (nth (+ 1 (- N K)) Env))) Ks))
  _ _ _ _ -> (error "missing borrows contract"))

(define check-origins
  [_ 0 _ Xs] Allowed -> skip where (and (cons? Xs) (= [] (difference Xs Allowed)))
  _ _ -> (error "cannot prove result borrows only the declared origins"))

\\ A stable binding can support its own length checks even when its
\\ origin is unknown. Naming the range grants no extra lifetime.
(define bind-loan
  [Storage Life [] Xs] Depth -> [Storage Life [bound Depth] Xs]
  Loan _ -> Loan)

(define binding
  X T E Env Ds ->
    [X T (bind-loan (loan E Env Ds) (length Env))] where (or (element? T [pair tagged]) (view-shape? T) (carries-loan? T))
  X T E Env _ ->
    (let K (identity E Env)
      [X T (if (= K []) (length Env) K)]))

\\ Facts describe unsigned index < length, never the contents of a byte.
\\ Only a true conjunction or a false disjunction guarantees both
\\ tests ran with the same outcome. Share these implications with
\\ lowering and SMT. Never replay the expressions themselves.
(define assumptions
  [branch P Q [literal 0]] true More -> (assumptions Q true (assumptions P true More))
  [branch P [literal 1] Q] false More -> (assumptions Q false (assumptions P false More))
  E Truth More -> [[Truth E] | More])

(define facts
  [] Env _ -> Env
  [[Truth P] | Rest] Env Ds -> (facts Rest (fact P Truth Env Ds) Ds))

\\ Nonzero evidence is distinct from a length bound. Only immutable
\\ locals and aliases share this key. Negation lowers to equality with false.
(define excludes-zero?
  eq false -> true
  gt true -> true
  le false -> true
  _ _ -> false)

(define integer-literal?
  [literal _] -> true
  [wide _ _] -> true
  _ -> false)

(define fact
  [binary boolean eq P [literal 0]] Truth Env Ds -> (fact P (not Truth) Env Ds)
  [binary T eq [local T X] N] true Env _ ->
    [[one-of (key (assoc X Env)) [N]] | Env]
    where (and (contract-integer? T) (integer-literal? N))
  [binary T eq N [local T X]] true Env Ds ->
    (fact [binary T eq [local T X] N] true Env Ds) where (integer-literal? N)
  [binary T Op [local T X] Zero] Truth Env _ ->
    [[nonzero (key (assoc X Env))] | Env]
    where (and (excludes-zero? Op Truth) (element? Zero [[literal 0] [wide 0 0]])
               (element? T (integers)) (not (signed? T)))
  [binary T Op Zero [local T X]] Truth Env Ds ->
    (fact [binary T (cases (= Op lt) gt (= Op ge) le true eq) [local T X] Zero] Truth Env Ds)
    where (and (element? Op [lt ge eq]) (element? Zero [[literal 0] [wide 0 0]]))
  [binary usize Op I [size B]] Truth Env Ds ->
    (let Index (identity I Env)
         Range (extent (loan B Env Ds))
      (if (or (= Index []) (= Range [])) Env [[[] Index Range] | Env]))
    where (or (and Truth (= Op lt)) (and (not Truth) (= Op ge)))
  [binary usize Op [size B] I] Truth Env Ds ->
    (fact [binary usize (if (= Op gt) lt ge) I [size B]] Truth Env Ds)
    where (element? Op [gt le])
  _ _ Env _ -> Env)

(define room?
  _ [] -> false
  I [[[] I _] | _] -> true
  I [_ | Rest] -> (room? I Rest))

\\ Map a single set through a literal operation. Unknown operands produce
\\ no fact. Never multiply set sizes or evaluate a source expression.
\\ Checked operations agree with wrapping ones on every normal return.
\\ Overflow checks stay in the IR, even if a wrapped value is in the set.
(define known-set
  Key _ -> [Key] where (integer-literal? Key)
  Key [[one-of Key Ns] | _] -> Ns
  Key [_ | Rest] -> (known-set Key Rest)
  _ [] -> [])

(define finite-values
  [binary T Op A B] Env ->
    (let F (if (element? Op [add sub mul]) Op (unwrap-op Op))
      (cases (integer-literal? B) (map (/. N (compute T F N B)) (finite-values A Env))
             (integer-literal? A) (map (/. N (compute T F A N)) (finite-values B Env))
             true []))
    where (and (element? Op [add sub mul checked-add checked-sub checked-mul]) (contract-integer? T))
  [local _ X] Env -> (known-set (key (assoc X Env)) Env)
  E _ -> [E] where (integer-literal? E)
  _ _ -> [])

(define arithmetic-facts
  E Key Env ->
    (let Ns (finite-values E Env)
      (if (= Ns []) Env [[one-of Key Ns] | Env])))

\\ A single known set must suffice. A common member is no proof that
\\ every possible value is allowed.
(define set-proves?
  _ _ [] -> false
  Key nonzero [[one-of Key Ns] | _] -> true
    where (not (or (element? [literal 0] Ns) (element? [wide 0 0] Ns)))
  Key Allowed [[one-of Key Ns] | _] -> true
    where (and (cons? Allowed) (= [] (difference Ns Allowed)))
  Key Goal [_ | Rest] -> (set-proves? Key Goal Rest))

(define fixed-index?
  [wide 0 I] [fixed _ N] -> (< I N)
  _ _ -> false)

\\ The query sees only stable identities and scoped hypotheses. The
\\ compiler owns their derivation. A replacement must be trusted.
(define direct-proof?
  [at Key Range] Env -> (or (fixed-index? Key Range) (element? [[] Key Range] Env))
  [add Key] Env -> (room? Key Env)
  [nonzero Key] Env -> (or (element? [nonzero Key] Env) (set-proves? Key nonzero Env))
  [one-of Key Ns] Env -> (or (element? Key Ns) (set-proves? Key Ns Env))
  _ _ -> false)

(define proved?
  Goal Env Ctx -> ((program.proofs (checker.program Ctx)) Goal Env))

(define safe-divisor?
  E Env Ctx -> (scalar-proved? [nonzero] E (identity E Env) Env Ctx))

(define scalar-proved?
  [nonzero] [literal N] _ _ _ -> (not (= N 0))
  [nonzero] [wide H L] _ _ _ -> (not (= [H L] [0 0]))
  [Op | Rest] [binary T F A B] [] Env Ctx ->
    (let Key (length Env)
      (proved? [Op Key | Rest] (arithmetic-facts [binary T F A B] Key Env) Ctx))
  _ _ [] _ _ -> false
  [Op | Rest] _ Key Env Ctx -> (proved? [Op Key | Rest] Env Ctx))

\\ Parameters are in source order, before ABI padding. Seed only
\\ lexical facts, keeping the parameter list intact for loan checks.
(define assume-inputs
  [] _ Env -> Env
  [[I [at B] _] | More] Params Env ->
    (assume-inputs More Params [[[] (hd (nth I Params)) [whole (hd (nth B Params))]] | Env])
  [[I [Op | Rest] _] | More] Params Env ->
    (assume-inputs More Params [[Op (hd (nth I Params)) | Rest] | Env]))

(define prove-inputs
  [] _ _ _ _ -> skip
  [[I Goal P] | More] F Args Env Ctx ->
    (if (input-proved? Goal (nth 2 (nth I Args)) Args Env Ctx)
        (prove-inputs More F Args Env Ctx)
        (error "cannot prove ~A requires ~S" F P)))

(define input-proved?
  [at B] E Args Env Ctx ->
    (let Key (identity E Env)
         Range (extent (loan (nth 2 (nth B Args)) Env (checker.definitions Ctx)))
      (proved? [at Key Range] Env Ctx))
  Goal E _ Env Ctx -> (scalar-proved? Goal E (identity E Env) Env Ctx))

\\ Instantiate a guarantee against the arguments in the outer scope,
\\ before the result binding can shadow one of them.
(define stable-range
  [local pair X] Env Ds -> (extent (local-loan (assoc X Env)))
  [bytes S] Env Ds -> (extent (loan [bytes S] Env Ds))
  [array-view A N] Env Ds -> (extent (loan [array-view A N] Env Ds))
  _ _ _ -> [])

(define result-facts
  [binary T Op A B] Key Env _ -> (arithmetic-facts [binary T Op A B] Key Env)
  [call F Args] Key Env Ctx ->
    (let Entry (assoc F (program.summaries (checker.program Ctx)))
      (if (= Entry []) Env (instantiate-result (tl Entry) Key Args Env (checker.definitions Ctx))))
  _ _ Env _ -> Env)

(define instantiate-result
  [] _ _ Env _ -> Env
  [[_ [at B] _] | More] Key Args Env Ds ->
    (let Range (stable-range (nth 2 (nth B Args)) Env Ds)
         Rest (instantiate-result More Key Args Env Ds)
      (if (= Range []) Rest [[[] Key Range] | Rest]))
  [[_ [Op | Rest] _] | More] Key Args Env Ds ->
    [[Op Key | Rest] | (instantiate-result More Key Args Env Ds)])

(define bind-value
  X T V Env Ctx ->
    (let Entry (binding X T V Env (checker.definitions Ctx))
      [Entry | (result-facts V (key Entry) Env Ctx)]))

\\ Follow only return positions in checked code. Branch hypotheses and
\\ bindings are lexical. A shadowed formal cannot change the promised range.
(define check-returns
  [] _ _ _ _ -> skip
  Goals [branch P A B] Params Env Ctx ->
    (let Ds (checker.definitions Ctx)
      (do (check-returns Goals A Params (facts (assumptions P true []) Env Ds) Ctx)
          (check-returns Goals B Params (facts (assumptions P false []) Env Ds) Ctx)))
  Goals [dispatch _ _ _ Body] Params Env Ctx -> (check-returns Goals Body Params Env Ctx)
  Goals [seq _ E] Params Env Ctx -> (check-returns Goals E Params Env Ctx)
  Goals [bind X T V E] Params Env Ctx ->
    (check-returns Goals E Params (bind-value X T V Env Ctx) Ctx)
  Goals [scratch X _ E] Params Env Ctx ->
    (check-returns Goals E Params [[X pair [[] [] [] []]] | Env] Ctx)
  Goals [call F Args] Params Env Ctx ->
    (let Key (length Env)
         E [call F Args]
      (prove-result Goals E Key Params (result-facts E Key Env Ctx) Ctx))
  Goals E Params Env Ctx -> (prove-result Goals E (identity E Env) Params Env Ctx))

(define prove-result
  [] _ _ _ _ _ -> skip
  [[_ Goal P] | More] E Key Params Env Ctx ->
    (if (result-proved? Goal E Key Params Env Ctx)
        (prove-result More E Key Params Env Ctx)
        (error "cannot prove ensures ~S" P)))

(define result-proved?
  [at B] _ Key Params Env Ctx -> (proved? [at Key [whole (hd (nth B Params))]] Env Ctx)
  Goal E Key _ Env Ctx -> (scalar-proved? Goal E Key Env Ctx))

(define checked-index
  T B I Env Ctx ->
    (let Index (need usize I Env Ctx)
         Key (identity Index Env)
         Range (extent (loan B Env (checker.definitions Ctx)))
      (if (proved? [at Key Range] Env Ctx)
          Index
          (error "unproved ~A access ~S, ~A"
                 (if (= T u8) byte T) (active (checker.trace Ctx))
                 (if (and (room? Key Env) (not (element? [[] Key Range] Env)))
                     "this index is guarded for another range, check the length of this view"
                     "need (usize.< index (length view)) for this same index and view")))))

(define increment
  I Env Ctx ->
    (let E (need usize I Env Ctx)
      (if (proved? [add (identity E Env)] Env Ctx)
          [usize [binary usize add E [wide 0 1]]]
          (error "unproved usize.inc of ~S, first prove the index is below a view length" I))))

\\ Every possible loan must outlive this scope boundary.
\\ An unresolved origin might include the new stack allocation.
(define reference?
  [ref _] -> true
  _ -> false)

(define check-record
  _ [[ref T] N | _] _ _ _ _ -> (error "record ~A exceeds 256 bytes on stack" T) where (> N 256)
  X [[ref T] Bytes | _] Body Want Env Ctx ->
    (let Words (shen-jit.shift-right (+ Bytes 3) 2)
         R (expr Body Want [[X [ref T]] | Env] Ctx)
      (if (reference? (hd R))
          (error "a borrow cannot leave a record scope")
          [(hd R) [scratch X [ref Words] (nth 2 R)]]))
    where (variable? X)
  _ _ _ _ _ _ -> (error "expected a variable and a declared mutable record"))

(define check-scratch
  X T N Body Want Env Ctx ->
    (let Depth (+ 1 (length Env))
         Inner [[X [span T] [[scratch Depth] Depth [fixed Depth N] []]] | Env]
         R (expr Body Want Inner Ctx)
      (if (and (carries-loan? (hd R))
               (not (outlives? (loan (nth 2 R) Inner (checker.definitions Ctx)) Depth)))
          (error "a stack view cannot leave its lexical scope")
          [(hd R) [scratch X [T N] (hd (tl R))]]))
    where (and (variable? X) (shen-jit.fixnum? N) (<= 0 N) (<= N (if (= T i32) 64 256)))
  _ i32 _ _ _ _ _ -> (error "stack-i32 requires a literal size in 0..64")
  _ _ _ _ _ _ _ -> (error "stack-bytes requires a literal size in 0..256"))

\\ Only the closed forward sequence loop accepts an exact alias.
\\ Equal storage alone says nothing about the lengths. A bound
\\ prefix has its own range and cannot stand in for its parent.
(define compatible?
  forward [A L R _] [A L R _] -> true where (and (not (= A [])) (not (= R [])))
  _ A B -> (separate? (storage A) (storage B)))

\\ Only whole incoming ranges can transfer the exact-alias option
\\ to callers. Derived ranges still permit a proof of separation.
\\ Include the policy in the key when the same pair feeds two loops.
(define obligation
  Mode [[argument X] _ R _] [[argument Y] _ S _] [F Params] At ->
    (let Names (map (function hd) Params)
         Policy (if (and (= R [whole X]) (= S [whole Y])) Mode separate)
      [[F (+ 1 (index-of X Names)) (+ 1 (index-of Y Names)) Policy] At])
    where (not (= X Y))
  _ _ _ _ _ -> [])

(define require-storage
  Mode A B _ -> skip where (compatible? Mode A B)
  Mode A B Ctx ->
    (let M (program.registry (checker.program Ctx))
         Trace (checker.trace Ctx)
         Q (obligation Mode A B (trace.caller Trace) (active Trace))
      (if (= Q [])
          (error "cannot prove separate input and output storage or safe overlap for into")
          (instances.obligations-> M [Q | (instances.obligations M)]))))

\\ Retain the checked operands only on direct calls with at least
\\ two potential loans. Include the context of a partial application.
(define two-views?
  [] _ -> false
  [[T _] | Rest] Seen ->
    (if (element? T [pair tagged])
        (or Seen (two-views? Rest true))
        (two-views? Rest Seen)))

(define record-edge
  F Args Env Ctx ->
    (let M (program.registry (checker.program Ctx))
         Trace (checker.trace Ctx)
         Edge [F Args Env (trace.caller Trace) (active Trace)]
      (instances.calls-> M [Edge | (instances.calls M)]))
    where (two-views? Args false)
  _ _ _ _ -> skip)

(define edge-error
  [F _] At Ds ->
    (let D (assoc (source-name F) Ds)
         Site (nth 4 D)
         Form (nth 5 D)
         T (trace)
         _ (trace.expression-> T At)
      (error "~S: in ~A: cannot prove separate input and output storage or safe overlap for into"
             (blame Site Form T) F)))

(define propagate
  [F I J Mode] [F Args Env Caller At] Ds ->
    (let A (loan (nth 2 (nth I Args)) Env Ds)
         B (loan (nth 2 (nth J Args)) Env Ds)
      (if (compatible? Mode A B)
          [local]
          (let Q (obligation Mode A B Caller At)
            (if (= Q []) (edge-error Caller At Ds) [Q]))))
  _ _ _ -> [])

\\ A recursive cycle cannot establish its own premise. Remove pairs
\\ with a concrete witness, then those supported by a removed pair.
\\ Propagation has already checked every call, including back edges.
(define unsupported?
  [] _ -> true
  [local | _] _ -> false
  [[Key _] | More] Pending ->
    (and (not (= (assoc Key Pending) [])) (unsupported? More Pending)))

(define require-witness
  [] _ -> skip
  Pending Ds ->
    (let Remaining (mapcan (/. Row (if (unsupported? (nth 3 Row) Pending) [Row] [])) Pending)
         First (hd Pending)
      (if (= Remaining Pending)
          (edge-error [(hd (hd First)) []] (nth 2 First) Ds)
          (require-witness Remaining Ds))))

\\ Each ordered pair and policy at each function is discharged once. Inspect
\\ recursive calls too, since they can permute or duplicate parameters.
(define check-separation
  [] _ Ds Seen -> (require-witness Seen Ds)
  [local | Rest] Edges Ds Seen -> (check-separation Rest Edges Ds Seen)
  [[Key At] | Rest] Edges Ds Seen ->
    (if (not (= (assoc Key Seen) []))
        (check-separation Rest Edges Ds Seen)
        (let More (mapcan (/. Edge (propagate Key Edge Ds)) Edges)
          (check-separation (append More Rest) Edges Ds [[Key At More] | Seen])))))
