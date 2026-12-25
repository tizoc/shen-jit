(shen.x.namespace shen0
  (use shen-jit)
  (externals [handle sys.layout define-table jump-table mutable arena arena-record arena-words stack-record ref at bytes closed defstruct err ffi.callback fl* fl+ fl- fl/ fl< fl> float hex i16 i32
              i64 i8 inc into let-constant let-ok main ok pre.array pre.bind pre.destination pre.discard pre.failure pre.get
              pre.invoke pre.ok? pre.put pre.record pre.sequence-into pre.success put-byte
              put-i32 put-usize read-le16 read-le32 read-le64 read-only result.t borrows requires ensures nonzero static sequence
              skip slice span stack-bytes stack-i32 u16 u32 u64 u8 usize usize.inc word.t
              write-bytes])
  (export typed)

\\ Keep the original form, including clause syntax, alongside the normalized signature.
(define count-args
  [[ref T] --> More] Vs C -> (+ 1 (count-args More Vs C))
    where (cons? (assoc [ref T] Vs))
  [T --> More] Vs C -> (+ 1 (count-args More Vs C))
    where (or (view? T) (payload? T Vs) (sum? T Vs))
  T _ [_] -> 0 where (or (data-view? T) (= T (into-type)))
  T _ [] -> (error "borrowed results require a lifetime contract") where (carries-loan? T)
  T _ [_] -> (error "borrows requires a slice or span result, or an initialized span result, got ~S" T)
  T Vs [] -> 0 where (or (payload? T Vs) (sum? T Vs))
  T _ _ -> (error "unsupported native type ~S" T))

(define signature-arity
  main [i32 --> i32] _ [] -> 1
  main [i32 --> [usize --> i32]] _ [] -> 2
  F [T --> U] Vs C ->
    (if (and (= C []) (callback-sig? [T --> U]))
        2
        (count-args [T --> U] Vs C))
    where (and (name? F)
               (not (= F main))
               (not (operator? F))
               (= [] (assoc F (value *ops*)))
               (not (element? F [ffi.callback fn if let let-ok jump-table hex let-constant cases cond and or type do]))
               (not (element? F (value *builtins*))))
  main [--> i32] _ [] -> 0
  F Type _ _ -> (error "unsupported signature for ~A: ~S" F Type))

(define definition
  [F Sig] Site Form Vs C ->
    (let N (signature-arity F Sig Vs C)
         _ (borrow-type C Sig)
      [F N Sig Site Form | C])
  _ _ Form _ _ -> (error "expected a typed definition, got ~S" Form))

\\ Each row consumes one or two literal bytes and emits zero or one.
\\ Only the matched tail may be passed on. The fallback copies one byte.
(define sequence-rule
  F [[] Arrow [] | Rules] Site ->
    [sequence (sequence-rows F Rules Arrow Site)] where (= Arrow (intern "->"))
  F _ Site -> (error "~S: expected an empty clause in ~A" (site Site) F))

(define sequence-rows
  F [[cons X T] Arrow [cons X [F T]]] Arrow _ -> []
    where (and (variable? T) (variable? X) (not (= X T)))
  F [[cons A [cons B T]] Arrow E | More] Arrow Site ->
    [[A B (replacement F T E Site)] | (sequence-rows F More Arrow Site)]
    where (and (fits? u8 A) (fits? u8 B) (variable? T))
  F [[cons A T] Arrow E | More] Arrow Site ->
    [[A [] (replacement F T E Site)] | (sequence-rows F More Arrow Site)]
    where (and (fits? u8 A) (variable? T))
  F _ _ Site -> (error "~S: expected byte prefixes and a final identity clause in ~A" (site Site) F))

(define replacement
  F T [F T] _ -> []
  F T [cons C [F T]] _ -> C where (fits? u8 C)
  F _ _ Site -> (error "~S: expected at most one output byte and the matched tail in ~A" (site Site) F))

\\ A producer describes output bytes but cannot supply a standalone
\\ slice. The internal signature keeps this distinction even for fn.
(define producer-type
  -> [[slice u8] --> [pre.destination u8]])

(define decl
  Site [define-table | Rest] Vs ->
    (let Plan (trap-error (table-plan Rest)
                 (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (append (decl Site (table-form Rest) Vs) [Plan]))
  Site [define F { | Rest] Vs ->
    (trap-error (signature-labels F Rest 1 [] [] Site Vs)
                (/. E (error "~S: ~A" (site Site) (error-to-string E))))
    where (or (element? : Rest) (element? { Rest))
  Site Form Vs ->
    (let Pair (if (poly? Form) (syntax-site Site Form) [Site Form])
      (typed-decl (hd Pair) (nth 2 Pair) Vs)))

(define typed-decl
  Site [define F { [slice u8] --> [slice u8] } [] | Rest] Vs ->
    (let Sig [[slice u8] --> [slice u8]]
         Arity (signature-arity F Sig Vs [sequence])
         Form [define F { [slice u8] --> [slice u8] } [] | Rest]
      [F Arity (producer-type) Site Form (sequence-rule F [[] | Rest] Site)])
  Site Form Vs ->
    (trap-error (definition (shen.typetable Form) Site Form Vs [])
                (/. E (error "~S: ~A" (site Site) (error-to-string E)))))

\\ Labels belong to the signature, independently of clause patterns.
\\ Keep ordinary definitions on the original reader path.
(define signature-labels
  main [--> | More] 1 [] [] Site Vs ->
    (signature-labels main More 1 [] [-->] Site Vs)
  F [X : T Sep | More] K Names Rev Site Vs ->
    (signature-labels F [T Sep | More] K [[X K T] | Names] Rev Site Vs)
    where (and (variable? X) (= [] (assoc X Names)) (element? Sep [--> }]))
  _ [X : | _] _ _ _ _ _ -> (error "invalid or duplicate signature label ~S" X)
  F [T --> | More] K Names Rev Site Vs ->
    (signature-labels F More (+ K 1) Names [--> T | Rev] Site Vs)
  F [T } | More] K Names Rev Site Vs ->
    (let Header (append [define F {] (reverse [} T | Rev]))
         Parts (contracts More Names K [] [] [])
         Body (nth 4 Parts)
         Form (append Header Body)
         Source (header-site Site (length Header) (length Body))
         Pair (if (poly? Form) (syntax-site Source Form) [Source Form])
         Input (nth 2 Pair)
         D (definition (shen.typetable Input) (hd Pair) Input Vs (hd Parts))
      (attach-guarantees (attach-requirements D (nth 2 Parts)) (nth 3 Parts)))
  _ _ _ _ _ _ _ -> (error "expected a flat native signature"))

(define contract-block
  [} | Body] Rev -> [(reverse Rev) Body]
  [X | More] Rev -> (contract-block More [X | Rev])
  [] _ -> (error "unterminated contract"))

(define contracts
  [{ borrows | More] Names K [] R G ->
    (let Block (contract-block More [])
         Ks (borrow-names (hd Block) Names K)
      (contracts (nth 2 Block) Names K [[borrows | Ks]] R G))
  [{ requires } | _] _ _ _ _ _ -> (error "requires needs a predicate")
  [{ requires | More] Names K B [] G ->
    (let Block (contract-block More [])
         Goals (map (/. P [(requirement P Names K) P]) (hd Block))
      (contracts (nth 2 Block) Names K B Goals G))
  [{ ensures } | _] _ _ _ _ _ -> (error "ensures needs a predicate")
  [{ ensures | More] Names K B R [] ->
    (let Block (contract-block More [])
         Goals (map (/. P [(guarantee P Names K) P]) (hd Block))
      (contracts (nth 2 Block) Names K B R Goals))
  [{] _ _ _ _ _ -> (error "unterminated contract")
  [{ Op | _] _ _ _ _ _ -> (error "unknown or duplicate contract ~S" Op)
  Body _ _ B R G -> [B R G Body])

\\ Resolve only parameter labels. Predicates never enter expression
\\ expansion or code generation. Keep the original spelling for errors.
(define required-input
  X Names K -> (assoc X Names)
    where (and (cons? (assoc X Names)) (< (nth 2 (assoc X Names)) K))
  X _ _ -> (error "requires needs a parameter label, got ~S" X))

(define requirement
  [< I [length B]] Names K ->
    (let Index (required-input I Names K)
         View (required-input B Names K)
      (if (and (= usize (nth 3 Index)) (data-view? (nth 3 View)))
          [at (nth 2 Index) (nth 2 View)]
          (error "requires needs a usize index and a slice or span")))
  [not [= D 0]] Names K ->
    (let Arg (required-input D Names K)
      (if (element? (nth 3 Arg) [u8 u16 u32 u64 usize])
          [nonzero (nth 2 Arg)]
          (error "requires needs an unsigned divisor")))
  [> D 0] Names K -> (requirement [not [= D 0]] Names K)
  P _ _ -> (error "unsupported requires predicate ~S" P))

(define result-label
  X Names K -> (nth 3 (assoc X Names))
    where (and (cons? (assoc X Names)) (= K (nth 2 (assoc X Names))))
  X _ _ -> (error "ensures needs the result label, got ~S" X))

(define guarantee
  [< R [length B]] Names K ->
    (let T (result-label R Names K)
         View (assoc B Names)
      (if (and (= T usize) (cons? View) (< (nth 2 View) K) (data-view? (nth 3 View)))
          [at (nth 2 View)]
          (error "ensures needs a usize result and a slice or span input")))
  [not [= R 0]] Names K ->
    (if (element? (result-label R Names K) [u8 u16 u32 u64 usize])
        [nonzero]
        (error "ensures needs an unsigned result"))
  [> R 0] Names K -> (guarantee [not [= R 0]] Names K)
  P _ _ -> (error "unsupported ensures predicate ~S" P))

(define attach-guarantees
  D [] -> D
  D _ -> (error "ensures is unavailable on callback templates") where (template? D)
  D Goals -> (append D [[ensures | Goals]]))

(define guarantees
  [[ensures | Goals]] -> Goals
  [[requires | _] [ensures | Goals]] -> Goals
  _ -> [])

(define attach-requirements
  D [] -> D
  [F | _] _ -> (error "requires is unavailable on entry ~A" F)
    where (or (= F main) (internal? (str F)))
  D _ -> (error "requires is unavailable on callback templates") where (template? D)
  D Goals -> (append D [[requires | Goals]]))

(define requirements
  [[requires | Goals] | _] -> Goals
  [[borrows | _] [requires | Goals]] -> Goals
  _ -> [])

(define unrestricted
  [F _ _ _ _ | Info] -> (error "~A has a precondition and needs a direct call" F)
    where (cons? (requirements Info))
  [F N Sig Site Form [ensures | _]] -> [F N Sig Site Form]
  D -> D)

(define borrow-names
  [static] _ _ -> [static]
  [] _ _ -> (error "borrows needs at least one origin")
  Xs Names K -> (borrow-positions Xs Names K))

(define borrow-positions
  [] _ _ -> []
  [X | More] Names K ->
    [(nth 2 (assoc X Names)) | (borrow-positions More Names K)]
    where (and (not (element? X More)) (cons? (assoc X Names))
               (< (nth 2 (assoc X Names)) K))
  [X | _] _ _ -> (error "unknown or duplicate borrow parameter ~S" X))

(define skip-items
  0 Xs -> Xs
  N [_ | More] -> (skip-items (- N 1) More)
  _ [] -> [])

\\ Body nodes must stay aligned with their original byte offsets.
(define header-site
  [Path N A B Reader] H M ->
    (let Node (source-tree.node Reader)
         Tail (skip-items (- (length Node) M) Node)
         Copy (:source-tree node <- [(hd Node) (nth 2 Node) | (pad-header H Tail)]
                            file <- (source-tree.file Reader))
      [Path N A B Copy]) where (cons? (source-tree.node Reader))
  Site _ _ -> Site)

(define pad-header
  0 Tail -> Tail
  N Tail -> [[] | (pad-header (- N 1) Tail)])

\\ Check producer uses at their source sites. The producer clause
\\ grammar already checks its own tail calls.
(define producers
  [F _ _ _ _ [sequence | _]] -> [F]
  _ -> [])

(define destination-use
  E Names Trace ->
    (do (trace.expression-> Trace E)
        (destination-node E Names Trace)
        (trace.expression-> Trace []))
    where (cons? E)
  _ _ _ -> skip)

(define destination-node
  [pre.sequence-into Out [fn F] In] Names Trace ->
    (do (destination-use Out Names Trace) (destination-use In Names Trace))
    where (element? F Names)
  [pre.sequence-into Out [fn F] In] _ _ ->
    (error "~A does not produce bytes for into" F)
  [fn F] Names _ -> (error "~A requires an explicit into destination" F) where (element? F Names)
  [F _] Names _ -> (error "~A requires an explicit into destination" F) where (element? F Names)
  E Names Trace -> (map (/. X (destination-use X Names Trace)) E))

(define check-producers
  Defs ->
    (let Names (mapcan (function producers) Defs)
         _ (if (= Names []) skip (map (/. D (producer-use D Names)) Defs))
      Defs))

(define producer-use
  [_ _ _ _ _ [sequence _]] _ -> skip
  [F _ _ Site Form | _] Names ->
    (let T (trace)
      (trap-error (destination-use Form Names T)
        (/. Err (error "~S: type error in ~A: ~A" (blame Site Form T) F (error-to-string Err))))))

(set *builtins*
  [= float fl+ fl- fl/ fl* fl< fl> ok err pre.ok? pre.success pre.failure pre.discard
   bytes stack-bytes stack-i32 arena-words arena-record stack-record read-only length at
   read-le16 read-le32 read-le64 put-usize put-i32 put-byte pre.sequence-into into
   usize.inc write-bytes pre.get pre.put pre.invoke pre.bind])

\\ Keep the first source site even for names generated by a value
\\ declaration. Only service requests, never declarations, coalesce.
(define claim-names
  [] _ Seen -> Seen
  [F | _] Site Seen -> (error "~S: duplicate definition of ~A, first declared at ~S"
                             (site Site) F (site (hd (tl (assoc F Seen)))))
    where (cons? (assoc F Seen))
  [F | Rest] Site Seen -> (claim-names Rest Site [[F Site] | Seen]))

\\ A field can refer to its own layout or one declared later.
(define check-word-fields
  [] _ _ -> true
  [[K _ E] | Rest] Vs Site ->
    (if (payload? E Vs) (check-word-fields Rest Vs Site)
        (error "~S: unsupported word field ~A of type ~S" (site Site) K E)))

\\ This entry also accepts located forms supplied by a hosted tool.
(define collect
  [[Site [closed | _]] | _] _ _ _ _ _ ->
    (error "~S: invalid or duplicate closed declaration" (site Site))
  [] Defs Records Arrays _ Values ->
    [(check-producers (reverse Defs)) (reverse Records) (reverse Arrays) Values]
  [[Site [sys.layout T | Fields]] | Rest] Ds Rs As Seen Vs ->
    (let V [[handle T] | Fields]
         Names (trap-error (map (function hd) (api V))
                 (/. E (error "~S: ~A" (site Site) (error-to-string E))))
         Result (collect Rest Ds Rs As (claim-names [T | Names] Site Seen) [V | Vs])
      (do (check-word-fields Fields (nth 4 Result) Site) Result))
    where (and (record-name? T) (cons? Fields))
  [[Site [defstruct T | Fields]] [_ [Mode T]] | Rest] Ds Rs As Seen Vs ->
    (let V (trap-error (if (= Mode mutable) (record-type T Fields Vs) (value-type T Fields))
                       (/. E (error "~S: ~A" (site Site) (error-to-string E))))
         Names (map (function hd) (api V))
      (collect Rest Ds Rs As (claim-names [T | Names] Site Seen) [V | Vs]))
    where (element? Mode [mutable value])
  [[Site [defstruct T | _]] | _] _ _ _ _ _ ->
    (error "~S: follow defstruct with (value ~A) or (mutable ~A)" (site Site) T T)
  [[Site [pre.record O | Fields]] | Rest] Ds Rs As Seen Vs ->
    (collect Rest Ds [[O Fields] | Rs] As (claim-names [O] Site Seen) Vs)
    where (and (name? O) (cons? Fields))
  [[Site [pre.array O T N]] | Rest] Ds Rs As Seen Vs ->
    (collect Rest Ds Rs [[O T N] | As] (claim-names [O] Site Seen) Vs)
    where (and (name? O) (not (element? O [true false])) (element? T [u8 i32])
               (shen-jit.fixnum? N) (< 0 N) (<= N (if (= T i32) 65536 262144)))
  [[Site [Tag | _]] | _] _ _ _ _ _ -> (error "~S: invalid ~A declaration" (site Site) Tag)
    where (element? Tag [pre.record pre.array])
  [[Site Form] | Rest] Ds Rs As Seen Vs ->
    (let D (decl Site Form Vs)
         F (hd D)
      (collect Rest [D | Ds] Rs As (claim-names [F] Site Seen) Vs)))

\\ The only closed sum is part of the language on every target.
\\ Consume its historical header before layout expansion can hide a
\\ preceding declaration. Any closed form left for collect is invalid.
(define source-header
  [[_ [closed result.t ok err]] | Forms] -> (no-header Forms)
  Forms -> (no-header Forms))

(define no-header
  [[Site [closed | _]] | _] ->
    (error "~S: invalid or duplicate closed declaration" (site Site))
  Forms -> Forms)

(define typed
  Forms ->
    (do (map (function source-api) Forms)
        (collect Forms [] [] [] [] []))))
