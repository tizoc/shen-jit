(shen.x.namespace shen0
  (use shen-jit)
  (externals [handle array byte-array fn-i32 i32 ref region usize literal pair result.t tagged wide])
  (export name? index-of offset static-word? argument-slots physical push-slots slot-count)

\\ Private calls keep the last scalar in a register. A pair occupies one
\\ aligned slot. A tagged result takes a payload slot and a tag slot.
\\ A final aggregate gets a dummy scalar so it stays entirely on the stack.
\\ For (f N Result) the caller stages N, tag, payload, then zero.
\\ The callee sees [[] Result [] N] from the top, including the dummy.
(define kind
  [handle _] -> usize
  [ref _] -> usize
  region -> usize
  [result.t _] -> tagged
  Type -> (if (scalar? Type) Type pair))

(define padded?
  Kind -> (element? Kind [pair tagged]))

(define actuals
  [[Kind Value]] -> [[Kind Value] [i32 [literal 0]]] where (padded? Kind)
  [Arg | More] -> [Arg | (actuals More)]
  [] -> [])

(define physical
  [tagged Value] -> [[pair Value] [i32 []]]
  Arg -> [Arg])

(define slot-count
  tagged -> 2
  _ -> 1)

(define argument-slots
  [] -> 0
  [[Kind _] | More] -> (+ (slot-count Kind) (argument-slots More)))

(define push-slots
  tagged Name Stack -> [Name [] | Stack]
  _ Name Stack -> [Name | Stack])

(define formal-slots
  [Name Type] -> (push-slots (kind Type) Name []))

(define formals
  Env ->
    (let Names (mapcan (function formal-slots) Env)
         Last (kind (nth 2 (hd Env)))
      (if (padded? Last) [[] | Names] Names)))

\\ Static layout. Record fields precede the zero-filled arrays.
\\ Each slot is [object field type byte-offset initializer-or-count].
(define index-of
  X [X | _] -> 0
  X [_ | Rest] -> (+ 1 (index-of X Rest)))

(define align
  N A -> (shen-jit.bit-and (+ N (- A 1)) (- 0 A)))

(define name?
  X -> (and (symbol? X) (not (variable? X))))

(define field-size
  i32 _ _ _ _ -> 4
  usize _ _ _ _ -> 8
  fn-i32 Init Callbacks _ _ -> 8 where (element? Init Callbacks)
  _ _ _ Object Key -> (error "invalid field type or function in ~A.~A" Object Key))

(define fields
  _ [] _ _ At Slots -> [At Slots]
  Obj [[Key Type Init] | More] Fs Seen At Slots ->
    (let Size (field-size Type Init Fs Obj Key)
         Offset (align At Size)
         Value (if (= Type fn-i32) Init (constant Type Init))
      (fields Obj More Fs [Key | Seen] (+ Offset Size)
              [[Obj Key Type Offset Value] | Slots]))
    where (and (name? Key) (not (element? Key Seen)))
  Obj _ _ _ _ _ -> (error "invalid or duplicate field in ~A" Obj))

(define records
  [] _ Layout -> Layout
  [[Obj Fields] | Rest] Fs [At Slots] ->
    (records Rest Fs (fields Obj Fields Fs [] (align At 8) Slots)))

(define arrays
  [] At Slots -> [At Slots]
  [[Obj T N] | Rest] At Slots ->
    (let Width (if (= T i32) 4 1)
         Offset (align At Width)
         Kind (if (= T i32) array byte-array)
      (arrays Rest (+ Offset (* Width N)) [[Obj [] Kind Offset N] | Slots])))

(define storage-layout
  [File Slots] Arrays ->
    (let Layout (arrays Arrays File Slots)
      (if (> (hd Layout) 262144)
          (error "static storage exceeds 256 KiB (~A bytes requested)" (hd Layout))
          [File | Layout])))

(define static-word?
  O K [[O K usize _ _] | _] -> true
  O K [_ | Rest] -> (static-word? O K Rest)
  _ _ _ -> false)

(define offset
  O Key Type [[O Key Type At _] | _] -> At
  O I i32 [[O [] array At N] | _] ->
    (if (and (shen-jit.fixnum? I) (<= 0 I) (< I N))
        (+ At (* 4 I))
        (error "invalid index ~S for ~A" I O))
  O K T [_ | Rest] -> (offset O K T Rest)
  O K i32 [] -> (error "no i32 or usize location ~S in ~S" K O)
  O K T [] -> (error "no ~A location ~S in ~S" T K O)))
