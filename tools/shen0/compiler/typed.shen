(shen.x.namespace shen0
  (use shen-jit)
  (externals [handle sys.layout define-table jump-table mutable arena arena-record arena-words stack-record ref at bytes closed defstruct err ffi.callback fl* fl+ fl- fl/ fl< fl> float hex i16 i32
              i64 i8 inc into let-constant let-ok main ok pre.array pre.bind pre.destination pre.discard pre.failure pre.get
              pre.invoke pre.ok? pre.put pre.record pre.sequence-into pre.success put-byte
              put-i32 put-usize read-le16 read-le32 read-le64 read-only result.t returns-from sequence
              skip slice span stack-bytes stack-i32 u16 u32 u64 u8 usize usize.inc word.t
              write-bytes])
  (export typed)

\\ Only known signatures enter Shen's temporary table. Keep the original
\\ form, including clause syntax, alongside the normalized signature.
(define count-args
  [[ref T] --> More] Vs C -> (+ 1 (count-args More Vs C))
    where (cons? (assoc [ref T] Vs))
  [T --> More] Vs C -> (+ 1 (count-args More Vs C))
    where (or (view? T) (payload? T Vs) (sum? T Vs))
  T _ [_] -> 0 where (or (data-view? T) (= T (into-type)))
  T _ [] -> (error "borrowed results require a lifetime contract") where (carries-loan? T)
  T _ [_] -> (error "returns-from requires a slice or span result, or an initialized span result, got ~S" T)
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
         _ (borrow-type C Sig N)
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
\\ slice. The hosted signature keeps this distinction even for fn.
(define producer-type
  -> [[slice u8] --> [pre.destination u8]])

(define decl
  Site [define-table | Rest] Vs [] ->
    (let Plan (trap-error (table-plan Rest)
                 (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (append (decl Site (table-form Rest) Vs []) [Plan]))
  Site Form Vs C ->
    (let Pair (if (poly? Form) (syntax-site Site Form) [Site Form])
      (typed-decl (hd Pair) (nth 2 Pair) Vs C)))

(define typed-decl
  Site [define F { [slice u8] --> [slice u8] } [] | Rest] Vs [] ->
    (let Sig [[slice u8] --> [slice u8]]
         Arity (signature-arity F Sig Vs [sequence])
         Form [define F { [slice u8] --> [slice u8] } [] | Rest]
      [F Arity (producer-type) Site Form (sequence-rule F [[] | Rest] Site)])
  Site Form Vs C ->
    (trap-error (definition (shen.typetable Form) Site Form Vs C)
                (/. E (error "~S: ~A" (site Site) (error-to-string E)))))

\\ The expected type selects a rule. Native checking enforces its range.
(set *arrays* [])

(define array-element?
  X T -> (= (nth 2 (assoc X (value *arrays*))) T)
    where (and (symbol? X) (cons? (assoc X (value *arrays*))))
  _ _ -> false)

(datatype integer-literal
  if (array-element? X i32)
  _____________________________
  X : (span i32);

  if (array-element? X u8)
  ____________________________
  X : (span u8);

  X : (span T);
  ______________
  X : (slice T);

  if (shen-jit.fixnum? X)
  _______________________
  X : i32;

  if (shen-jit.fixnum? X)
  _______________________
  X : u32;

  if (shen-jit.fixnum? X)
  _______________________
  X : i64;

  if (shen-jit.fixnum? X)
  _______________________
  X : u64;

  if (shen-jit.fixnum? X)
  _______________________
  X : usize;

  if (shen-jit.fixnum? X)
  _______________________
  X : word.t;

  if (shen-jit.fixnum? X)
  _______________________
  X : i8;

  if (shen-jit.fixnum? X)
  _______________________
  X : u8;

  if (shen-jit.fixnum? X)
  _______________________
  X : i16;

  if (shen-jit.fixnum? X)
  _______________________
  X : u16;

  if (and (number? X) (not (shen-jit.fixnum? X)))
  ______________________________________________
  X : float;)

(preclude [integer-literal])

(define assume
  [F _ Sig _ _ | _] -> [F Sig])

\\ Diagnose the offending call or callback before Shen reports a
\\ mismatch on the entire definition. The producer clause grammar
\\ already checks its own tail calls.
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

(define verify
  [F N Sig Site Form [sequence Rows]] _ _ -> [F N Sig Site Form [sequence Rows]]
  [F N Sig Site Form | C] Vs Producers ->
    (let Trace (trace)
      (trap-error
        \\ Each definition has its own proof search. Earlier definitions
        \\ must not consume the inference budget of a later one.
        (let _ (set shen.*infs* 0)
             _ (if (= Producers []) skip (destination-use Form Producers Trace))
             Input (if (and (= Vs []) (= 0 (occurrences result.t Sig)))
                       Form
                       (normal Sig Form Vs Trace))
             Hosted (if (= (occurrences jump-table Input) 0) Input (host-tables Input))
          (if (= (shen.typecheck Hosted (protect A)) Sig)
              [F N Sig Site Form | C]
              (error "signature mismatch")))
        (/. E (error "~S: Shen type error in ~A: ~A"
                     (blame Site Form Trace) F (error-to-string E))))))

(define restore-types
  Sigs Rules Memory Arrays Inferences ->
    (do (set shen.*infs* Inferences)
        (set *arrays* Arrays)
        (set shen.*sigf* Sigs)
        (set shen.*datatypes* Rules)
        (prolog-memory Memory)))

\\ Shen takes alternating names and arrow types. Only names are atoms,
\\ so the same list reserves these operations in signature-arity.
(set *builtins*
  [= [(protect A) --> [(protect A) --> boolean]]
   float [number --> float]
   fl+ [float --> [float --> float]]
   fl- [float --> [float --> float]]
   fl/ [float --> [float --> float]]
   fl* [float --> [float --> float]]
   fl< [float --> [float --> boolean]]
   fl> [float --> [float --> boolean]]
   ok [(protect A) --> [result.t [(protect E) * (protect A)]]]
   err [(protect E) --> [result.t [(protect E) * (protect A)]]]
   pre.ok? [[result.t [(protect E) * (protect A)]] --> boolean]
   pre.success [[result.t [(protect E) * (protect A)]] --> (protect A)]
   pre.failure [[result.t [(protect E) * (protect A)]] --> (protect E)]
   pre.discard [(protect A) --> [(protect B) --> (protect B)]]
   bytes [string --> [slice u8]]
   stack-bytes [number --> [span u8]]
   stack-i32 [number --> [span i32]]
   arena-words [[arena u8] --> [usize --> [number --> [span usize]]]]
   arena-record [[arena u8] --> [symbol --> [number --> [ref (protect A)]]]]
   stack-record [symbol --> [ref (protect A)]]
   read-only [[span (protect T)] --> [slice (protect T)]]
   length [[slice (protect T)] --> usize]
   at [[slice (protect T)] --> [usize --> (protect T)]]
   read-le16 [[slice u8] --> [usize --> usize]]
   read-le32 [[slice u8] --> [usize --> usize]]
   read-le64 [[slice u8] --> [usize --> usize]]
   put-usize [[span usize] --> [usize --> [usize --> [span usize]]]]
   put-i32 [[span i32] --> [usize --> [i32 --> [span i32]]]]
   put-byte [[span u8] --> [usize --> [u8 --> [span u8]]]]
   pre.sequence-into [[span u8] --> [(producer-type) -->
                      [[slice u8] --> (into-type)]]]
   into [[span u8] --> [[u8 --> u8] --> [[slice u8] --> (into-type)]]]
   usize.inc [usize --> usize]
   write-bytes [number --> [string --> i32]]
   pre.get [symbol --> [(protect A) --> i32]]
   pre.put [symbol --> [(protect A) --> [i32 --> i32]]]
   pre.invoke [symbol --> [symbol --> [i32 --> i32]]]
   pre.bind [symbol --> [symbol --> [symbol --> i32]]]])

(define install-signatures
  Defs Api ->
    (do (shen.assumetypes (value *builtins*))
        (shen.assumetypes (operator-signatures))
        \\ Existing programs may supply their own inc callback.
        (if (= [] (assoc not Defs)) (shen.assumetypes [not [boolean --> boolean]]) skip)
        (if (= [] (assoc inc Defs)) (shen.assumetypes [inc [usize --> usize]]) skip)
        (shen.assumetypes (mapcan (function sys-sig) (value *linux*)))
        (shen.assumetypes (mapcan (function signature) (used Defs [])))
        (shen.assumetypes (mapcan (/. Op [(hd Op) (hd (tl (tl Op)))]) Api))
        (shen.assumetypes (mapcan (function assume) Defs))))

(define typecheck
  Defs Vs Arrays ->
    (let Old (value *arrays*)
         Api (mapcan (function api) Vs)
         Producers (mapcan (function producers) Defs)
         Sigs (value shen.*sigf*)
         Rules (value shen.*datatypes*)
         Memory (prolog-memory -1)
         Inferences (inferences)
         Checked (trap-error
                   (do (set *arrays* Arrays)
                       (set shen.*sigf* [(assoc if Sigs) (assoc do Sigs)])
                       (set shen.*datatypes* [(assoc (shen.intern-type integer-literal)
                                                     (value shen.*alldatatypes*))])
                       (install-signatures Defs Api)
                       \\ Large conditionals can fill the default 10000 slots before emission.
                       (if (< Memory 65536) (prolog-memory 65536) skip)
                       (map (/. D (verify D Vs Producers)) Defs))
                   (/. E (do (restore-types Sigs Rules Memory Old Inferences) (simple-error (error-to-string E)))))
         _ (restore-types Sigs Rules Memory Old Inferences)
      Checked))

\\ Keep the first source site even for names generated by a value
\\ declaration. Only service requests, never declarations, coalesce.
(define claim-names
  [] _ Seen -> Seen
  [F | _] Site Seen -> (error "~S: duplicate definition of ~A, first declared at ~S"
                             (site Site) F (site (hd (tl (assoc F Seen)))))
    where (cons? (assoc F Seen))
  [F | Rest] Site Seen -> (claim-names Rest Site [[F Site] | Seen]))

\\ This entry also accepts located forms supplied by a hosted tool.
(define collect
  [[Site [closed | _]] | _] _ _ _ _ _ ->
    (error "~S: invalid or duplicate closed declaration" (site Site))
  [] Defs Records Arrays _ Values ->
    [(typecheck (reverse Defs) Values Arrays) (reverse Records) (reverse Arrays) Values]
  [[Site [sys.layout T | Fields]] | Rest] Ds Rs As Seen Vs ->
    (let V [[handle T] | Fields]
         Names (trap-error (map (function hd) (api V))
                 (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (collect Rest Ds Rs As (claim-names [T | Names] Site Seen) [V | Vs]))
    where (and (record-name? T) (cons? Fields))
  [[Site [defstruct T | Fields]] [_ [Mode T]] | Rest] Ds Rs As Seen Vs ->
    (let V (trap-error (if (= Mode mutable) (record-type T Fields) (value-type T Fields))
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
  [[At [returns-from F K]] [Site [define F | Body]] | Rest] Ds Rs As Seen Vs ->
    (let D (decl Site [define F | Body] Vs [K])
      (collect Rest [D | Ds] Rs As (claim-names [F] Site Seen) Vs))
    where (and (= (hd At) (hd Site)) (= (+ 1 (nth 2 At)) (nth 2 Site)))
  [[At [returns-from | _]] | _] _ _ _ _ _ ->
    (error "~S: expected (returns-from function argument-number) immediately before its definition" (site At))
  [[Site Form] | Rest] Ds Rs As Seen Vs ->
    (let D (decl Site Form Vs [])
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
