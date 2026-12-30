\\ Values held across a collection in the runtime's Shen/0 (src/runtime). The collector moves objects, so
\\ a word that holds a value, or an address inside an object, is stale after a call that may collect
\\ unless it was kept in a root and read again. The compiler sees only words. This walks its checked tree
\\ with the names that the sources give them in signatures, record fields and layouts:
\\
\\   value   a Shen value or an address inside an object: it may move
\\   fixed   a value that never moves: a symbol, a permanent object, what a function cell holds
\\   slots   the address of words that the collector updates, such as roots: a load gives a value
\\   table   the address of words that hold only fixed values
\\   work    the address of work memory, which the collector neither updates nor scans
\\   raw     bits that are no value, though they may come from inside an object
\\
\\ tools/shen0/runtime.shen turns them into usize before it compiles, so they cost nothing, and runs this
\\ as --check-values TARGET ROLE, for make check-values. (check-values.main [Name Sources Prepared]) prints
\\ what it finds in that runtime and gives true if that is nothing.
\\
\\ It walks the program from its entry points, call by call, along every path. A call is walked once for
\\ each set of words and state that it is given, so what is known at the call holds inside: which words
\\ have moved, how many roots there are, whether a failure waits. Loops are walked until nothing new
\\ comes out. It reports:
\\ - a word read before a collection and used after it, as an address, a value or a result, also one that
\\   went through work memory or a record. Comparing it with a constant or testing its tag is no use;
\\ - a value stored where the collector does not look, or in a field, passed or returned without its name,
\\   and a number or a word that may move under a name that denies it;
\\ - a root read after its window closed, and a window closed at a place that the walk does not know;
\\ - a failure that a function does not pass on, its word used as an object or kept in the state, and one
\\   that is cleared before anything looked at it.
\\ To mend one, keep the value in a root and read it again, or name the word for what it is.
\\
\\ What it does not see:
\\ - It believes names where it knows no better: a word loaded from an object or an unnamed area may be a
\\   value or a number, and a function that only returns its argument renames it.
\\ - It knows the state by its type in signatures and fields and by VM for a local word. What is read from
\\   a state that a local word of another name holds is a word like any other.
\\ - It knows an area of memory by the number in the source. One that a caller chooses is plain memory.
\\ - Work memory holds no values when an entry point is called.
\\ - A value that a collection frees because nothing keeps it, a number stored in an object, words that
\\   vm.copy moves in one go, the code that the JIT writes, and whether the collector itself is right.

(shen.x.namespace check-values
  (use shen-jit)
  (use shen0 => core)
  (export main)
  (externals [add address adapter api api.vm area at atomic band bases binary bind bor boolean branch bulk bxor
              bytes call cells closed closed.node closed.row closed.state compiler consts convert define
              defstruct record dict.table dispatch enum eq equals exception fetch ffi.call ffi.symbol files first
              fixed float flow.flow foreign.desc from ge globals gt guards handle heap.after heap.collect hp
              i32 i64 io.service isolates.builder kernel layout le limit-hp linux.syscall literal load-le
              local lt machine mapping mul natives ne next-hp nodes objects pair private props
              published put-byte quot raw read-field ref rem report roots rotl rotr runtime.raise-root
              runtime.silent sar save-word scan-large scratch second seq share shl shr size slots storage.space span stack state
              storage.address storage.base storage.contains? storage.permanent? storage.publish storage.roots
              storage.state storage.used store sub symbols symbols.reset sys table tag tagged to tracks u8
              usize value value.code value.pointer? value.ptr value.sym variant vm.load vm.store wide words
              work write-field])

\\ Lists, tables and sets of bits

(define each
  _ [] -> true
  F [X | Xs] -> (do (F X) (each F Xs)))

(define at-index
  _ [] -> []
  0 [X | _] -> X
  N [_ | Xs] -> (at-index (- N 1) Xs))

(define position
  _ [] _ -> -1
  X [X | _] N -> N
  X [_ | Xs] N -> (position X Xs (+ N 1)))

(define keep
  _ [] -> []
  F [X | Xs] -> (if (F X) [X | (keep F Xs)] (keep F Xs)))

(define new-table
  -> (shen.dict 4096))

(define lookup
  Table Key Default -> (let Entry (shen-jit.dict-find Table Key) (if (cons? Entry) (tl Entry) Default)))

(define put-row
  Table Key X -> (shen.dict-> Table Key X))

(define bits
  A B -> (shen-jit.bit-and A B))

(define with-bits
  A B -> (shen-jit.bit-or A B))

(define without-bits
  A B -> (- A (bits A B)))

(define bit
  N -> (shen-jit.shift-left 1 N))

\\ What the sources declare

(define read-names
  Sources ->
    (do (set *signatures* (new-table))
        (set *fields* (new-table))
        (set *state* [])
        (set *spaces* [])
        (each (function declaration) Sources)))

(define declaration
  [_ [define F Open | Rest]] -> (put-row (value *signatures*) F (signature Rest))
    where (= (str Open) "{")
  [_ [record T | Fields]] -> (record-row T 0 Fields)
  [_ [layout storage.state words | Words]] -> (set *state* (state-fields 0 Words))
  [_ [enum storage.space | Names]] -> (set *spaces* Names)
  _ -> skip)

(define signature
  [_ Colon | Rest] -> (signature Rest) where (= (str Colon) ":")
  [T Next | Rest] -> (if (= (str Next) "-->") [T | (signature Rest)] [T]))

(define record-row
  _ _ [] -> true
  T Offset [[X _ K] | Fields] -> (record-row T (+ Offset 4) Fields)
    where (element? K [i32 u32])
  T Offset [[X _ K] | Fields] ->
    (let At (aligned Offset)
      (do (put-row (value *fields*) [T At] (type-name (name K) K))
          (record-row T (+ At 8) Fields))))

(define aligned
  N -> (if (integer? (/ N 8)) N (+ N 4)))

\\ Keep the runtime's value annotations. Let the compiler assign word
\\ indices and interpret handle fields, including explicit gaps.
(define state-fields
  _ [] -> []
  _ [words] -> []
  N [[X : K] | Words] -> [[X N (type-name (name K) K)] | (state-fields (+ N 1) Words)]
  N [Field | Words] ->
    (let Row (core.word-field Field N)
         I (nth 2 Row)
      [[(hd Row) I (type-name none (nth 3 Row))] | (state-fields (+ I 1) Words)]))

(define name
  K -> (if (element? K [value fixed slots table work raw]) K none))

\\ Words. A word is [Value Kind Moved Tags]. Value is a number, [at N], N more than the count of roots
\\ on entry, or what is known not to be so: nonzero, set (not vm.cleared), both or any. Tags are the tags
\\ that it may have, as bits.

(define cleared
  -> 26)

(define rank
  number -> 0
  state -> 1
  [record _] -> 1
  word -> 2
  fixed -> 3
  table -> 4
  [work _] -> 5
  slots -> 6
  roots -> 6
  kept -> 7
  loaded -> 8
  value -> 9)

(define join-kind
  [work A] [work B] -> [work (with-bits A B)]
  A B -> (if (> (rank B) (rank A)) B A))

(define moves?
  K -> (element? K [value loaded kept]))

(define number-word
  V -> [V number false 255])

(define kind-word
  V K -> [V K false 255])

(define not-zero?
  V -> (not (= V 0)) where (number? V)
  V -> (element? V [nonzero both]))

(define not-cleared?
  V -> (not (= V (cleared))) where (number? V)
  V -> (element? V [set both]))

(define unknown
  true true -> both
  true _ -> nonzero
  _ true -> set
  _ _ -> any)

(define join-value
  V V -> V
  A B -> (unknown (and (not-zero? A) (not-zero? B)) (and (not-cleared? A) (not-cleared? B))))

\\ What is known of V once it is not N.
(define other-than
  0 V -> (unknown true (not-cleared? V)) where (symbol? V)
  26 V -> (unknown (not-zero? V) true) where (symbol? V)
  _ V -> V)

(define differ?
  A B -> (not (= A B)) where (and (number? A) (number? B))
  0 B -> (not-zero? B)
  26 B -> (not-cleared? B)
  A 0 -> (not-zero? A)
  A 26 -> (not-cleared? A)
  _ _ -> false)

(define join-word
  W W -> W
  [V number M T] W -> (join-constant V M T W) where (number? V)
  W [V number M T] -> (join-constant V M T W) where (number? V)
  [V K M T] [V* K* M* T*] -> [(join-value V V*) (join-kind K K*) (or M M*) (with-bits T T*)])

\\ A number in the source may stand for a value if it has the tag of an immediate or a header.
(define constant-kind
  V -> (if (element? (bits V 7) [2 7]) fixed number))

(define join-constant
  V M T [V* K M* T*] ->
    (let K* (if (number? V*) (join-kind (constant-kind V) (constant-kind V*)) K)
      [(join-value V V*) K* (or M M*) (with-bits T T*)]))

\\ A word whose tag is one of T. Numbers, symbols and other immediates do not move.
(define tagged-word
  [V K M _] T ->
    (let V* (if (number? V) V
                (unknown (or (not-zero? V) (= (bits T 1) 0)) (or (not-cleared? V) (= (bits T 4) 0))))
      (cases (not (moves? K)) [V* K M T]
             (= (bits T 42) 0) [V* fixed false T]
             (or (= T 255) (= K kept)) [V* K M T]
             true [V* value M T])))

\\ The state of a path: [Failed Collected Top Current Written Holds Stale]. Failed, an error waits in the
\\ state. Collected, since the function began. Top, the count of roots. The slots below Current, and those
\\ Written above it, hold what was last stored there or where a collection moved it. Holds and Stale, the
\\ work memory, as bits, that may hold values, and values that have moved.

(define start-state
  -> [false false [at 0] [at 0] [] 0 0])

(define below?
  A B -> (< A B) where (and (number? A) (number? B))
  [at A] [at B] -> (< A B)
  _ _ -> false)

(define least
  A B -> (if (below? A B) A B))

(define lost-slot?
  I Current Written -> (and (or (= I Current) (below? Current I)) (not (element? I Written))))

(define collected
  [Failed _ Top Current Written Holds Stale] ->
    [Failed true Top (least Current Top) (keep (/. I (below? I Top)) Written) Holds (with-bits Holds Stale)])

\\ Current once slot I is written.
(define advanced
  Current Written -> (advanced (moved-slot Current 1) (remove Current Written)) where (element? Current Written)
  Current Written -> [Current Written])

(define aged
  [] -> []
  [[X V K false T] | Env] -> [[X V K true T] | (aged Env)] where (moves? K)
  [Row | Env] -> [Row | (aged Env)])

\\ Work memory: a bit for each space, and for each type of record.

(define work-spaces
  -> [closed nodes props report compiler convert mapping share equals])

(define build-memory
  -> 31)

(define all-work
  -> 511)

(define record-bit
  T -> (let N (position T (value *records*) 0)
         (if (>= N 0) (bit (+ N 9))
             (do (set *records* (append (value *records*) [T])) (record-bit T)))))

(define keeps
  Memory [F C Top Current Written Holds Stale] -> [F C Top Current Written (with-bits Holds Memory) Stale])

(define emptied
  Memory [F C Top Current Written Holds Stale] ->
    [F C Top Current Written (without-bits Holds Memory) (without-bits Stale Memory)])

(define stale?
  Memory [_ _ _ _ _ _ Stale] -> (not (= (bits Memory Stale) 0)))

\\ Areas and the state

(define area-word
  N -> (let Name (at-index N (value *spaces*))
         (cases (= Name roots) (kind-word 0 roots)
                (element? Name [consts stack globals tracks files guards natives]) (kind-word nonzero slots)
                (element? Name [area from to]) (kind-word any value)
                (element? Name [published private cells]) (kind-word any table)
                (element? Name [symbols objects]) (kind-word any fixed)
                (element? Name (work-spaces)) (kind-word any [work (bit (position Name (work-spaces) 0))])
                true (number-word any))))

(define roots-area?
  N -> (= (at-index N (value *spaces*)) roots) where (number? N)
  _ -> false)

(define state-row
  _ [] -> [none none none]
  N [[X N K] | _] -> [X N K]
  N [_ | Fields] -> (state-row N Fields))

(define state-word
  N -> (let Bases (nth 2 (assoc bases (value *state*)))
         (if (< N Bases) (field-word (nth 3 (state-row N (value *state*)))) (area-word (- N Bases))))
    where (number? N)
  _ -> (number-word any))

(define field-word
  value -> (kind-word set value)
  Name -> (kind-word any (named Name)))

(define named
  none -> number
  raw -> number
  work -> [work (build-memory)]
  Name -> Name)

(define state-index
  X -> (nth 2 (assoc X (value *state*))))

\\ Functions. A row is [Parameters Result Type Body Defined], with a [Name Type] for each parameter.

(define function-row
  [F _ Type | _] ->
    (let Types (parameters Type)
         Names (lookup (value *signatures*) F [])
      (put-row (value *functions*) F
        (if (= (length Names) (+ (length Types) 1)) [Names Types (result-type Type)]
            [(map (/. Any none) [none | Types]) Types (result-type Type)]))))

(define parameters
  [A Arrow B] -> [A | (parameters B)] where (= (str Arrow) "-->")
  _ -> [])

(define result-type
  [_ Arrow B] -> (result-type B) where (= (str Arrow) "-->")
  T -> T)

\\ Parameters last first, with [] for a span's length. A specialized name is a list with the functions
\\ it takes.
(define formals
  Xs -> (keep (/. X (symbol? X)) (reverse Xs)))

(define declared
  F _ -> [[[none usize]] state usize] where (element? F [api.vm isolates.builder])
  [F | _] N -> (let Row (lookup (value *functions*) F [[none] [] usize])
                 (without-functions (hd Row) (nth 2 Row) (nth 3 Row) N))
  F N -> (let Row (lookup (value *functions*) F [[none] [] usize])
           (pad (name-types (hd Row) (nth 2 Row)) (at-index (length (nth 2 Row)) (hd Row)) (nth 3 Row) N)))

(define without-functions
  Names Types Result N ->
    (pad (keep (/. Row (not (function-type? (nth 2 Row)))) (name-types Names Types))
         (at-index (length Types) Names) Result N))

(define function-type?
  [_ Arrow _] -> (= (str Arrow) "-->")
  _ -> false)

(define name-types
  [X | Xs] [T | Ts] -> [[(type-name (name X) T) T] | (name-types Xs Ts)]
  _ _ -> [])

(define pad
  Rows Name Type N -> [(if (= (length Rows) N) Rows (blank N)) (type-name (name Name) Type) Type])

(define blank
  0 -> []
  N -> [[none usize] | (blank (- N 1))])

(define type-name
  none [handle T] -> (cases (= T storage.state) state
                            (element? T [dict.table value.code foreign.desc]) value
                            (= T value.sym) fixed
                            (element? T [closed.state closed.node closed.row flow.flow]) work
                            true none)
  none [ref T] -> [record T]
  Name _ -> Name)

\\ Forms. The walk reads a smaller language than the compiler's checked tree, with a number for each
\\ variable: [lit N] [text B] [var N] [let N Name E Body] [seq A B] [if Test A B] [op Op A B] [ptr E], an
\\ address without its tag, [load A I] [store A I X] [get Offset E] [put Offset E X] [record N Type Body]
\\ [call F Args] [many Kind Es]. A name for a variable, an address in its object or its tag is replaced by
\\ what it stands for, and so is a call of a small function that only computes, so that a test on them
\\ says something about the variable. Names is a list of [Variable | Form].

(define new-id
  -> (set *ids* (+ (value *ids*) 1)))

(define named-id
  X -> (let N (new-id) _ (put-row (value *names*) N X) N))

(define form
  [local _ X] Names -> (let Row (assoc X Names) (if (= Row []) [many number []] (tl Row)))
  [literal N] _ -> [lit N] where (number? N)
  [literal _] _ -> [many number []]
  [wide H L] _ -> [lit (+ L (* 4294967296 (shen-jit.bit-and H 1048575)))]
  [bytes B] _ -> [text B]
  [convert _ _ E] Names -> (let E* (form E Names) (if (= (hd E*) lit) E* [many number [E*]]))
  [binary _ Op A B] Names -> (ordered (/. Es (operation Op (hd Es) (nth 2 Es))) [(form A Names) (form B Names)])
  [call F Args] _ -> [call stop []] where (stops? F Args)
  [call F Args] Names -> (call-form F (map (/. A (form A Names)) (arguments Args)))
  [bind X _ E Body] Names -> (bind-form X (form E Names) Body Names)
  [seq A B] Names -> (let B* (form B Names) [seq (form A Names) B* (free B*)])
  [branch Test A B] Names -> (if-form (form Test Names) (form A Names) (form B Names))
  [scratch X [ref _] Body] Names -> (record-form (named-id X) X Body Names)
  [scratch X _ Body] Names -> (bind-form X [many number []] Body Names)
  [dispatch E _ _ Body] Names -> (form [seq E Body] Names)
  [read-field [Offset | _] E] Names -> [get Offset (form E Names)]
  [write-field [_ Type] E X] Names -> (form [narrow E X] Names) where (element? Type [u8 i32 u32])
  [write-field [Offset | _] E X] Names ->
    (ordered (/. Es [put Offset (hd Es) (nth 2 Es)]) [(form E Names) (form X Names)])
  \\ The collector does not look at static fields.
  [store usize _ X] Names -> [store [many static []] [lit 0] (form X Names)]
  [address | _] _ -> [many number []]
  [H | Es] Names -> (let Kind (if (element? H [pair span first second tagged variant]) join number)
                      (ordered (/. Es* [many Kind Es*]) (map (/. E (form E Names)) (operands Es))))
  _ _ -> [many number []])

(define operands
  [] -> []
  [E | Es] -> (cases (not (cons? E)) (operands Es)
                     (expression? E) [E | (operands Es)]
                     (cons? (hd E)) (append (typed-operands E) (operands Es))
                     true (operands Es)))

(define typed-operands
  [] -> []
  [[_ E] | Es] -> [E | (typed-operands Es)] where (and (cons? E) (expression? E))
  [_ | Es] -> (typed-operands Es))

(define expression?
  [H | _] -> (element? H [local literal wide call binary branch bind seq pair bytes convert sys read-field size
                          write-field address load-le first machine fetch save-word variant at scratch kernel
                          store float second dispatch put-byte atomic bulk tag tagged]))

\\ The arguments' expressions, without their types and a span's start.
(define arguments
  [] -> []
  [[pair E] [i32 [literal 0]] | Args] -> [E | (arguments Args)]
  [[_ E] | Args] -> [E | (arguments Args)])

(define bind-form
  X E Body Names -> (form Body [[X | E] | Names]) where (and (not (= X (intern "VM"))) (transparent? E))
  X E Body Names -> (let N (named-id X) (let-form N X E (form Body [[X | [var N]] | Names]))))

(define let-form
  N Name E Body -> [let N Name E Body (remove N (free Body))])

(define if-form
  [lit 0] _ B -> B
  [lit _] A _ -> A
  Test A B -> [if Test A B (union (free A) (free B))])

\\ Operands are evaluated in order. If a later one does more than compute, those before it that it may
\\ affect get a variable, so that they age as others do.
(define ordered
  Make Es -> (order Es [] Make))

(define order
  [] Done Make -> (Make (reverse Done))
  [E | Es] Done Make -> (order Es [E | Done] Make)
    where (and (pure? E) (or (not (loads? E)) (all? (/. X (pure? X)) Es)))
  [E | Es] Done Make -> (let N (new-id) (let-form N operand E (order Es [[var N] | Done] Make))))

(define loads?
  [load _ _] -> true
  [X | Xs] -> (or (loads? X) (loads? Xs))
  _ -> false)

\\ The variables that a form reads.
(define free
  [var N] -> [N]
  [lit _] -> []
  [text _] -> []
  [ptr E] -> (free E)
  [load A I] -> (union (free A) (free I))
  [store A I X] -> (union (free A) (union (free I) (free X)))
  [op _ A B] -> (union (free A) (free B))
  [let _ _ E _ Free] -> (union (free E) Free)
  [seq A _ Free] -> (union (free A) Free)
  [if Test _ _ Free] -> (union (free Test) Free)
  [get _ E] -> (free E)
  [put _ E X] -> (union (free E) (free X))
  [record N _ Body] -> (remove N (free Body))
  [call _ Es] -> (free-all Es)
  [many _ Es] -> (free-all Es)
  _ -> [])

(define free-all
  [] -> []
  [E | Es] -> (union (free E) (free-all Es)))

(define transparent?
  [var _] -> true
  [ptr E] -> (transparent? E)
  [op Op E [lit N]] -> (and (transparent? E) (or (element? Op [add sub bor]) (and (= Op band) (< N 8))))
  _ -> false)

(define record-form
  N X Body Names -> [record N (record-type X Body) (form Body [[X | [var N]] | Names])])

\\ The type of a record is that of the parameter that it is passed for.
(define record-type
  X [call F Args] -> (let T (passed-type X Args (nth 2 (lookup (value *functions*) F [[] [] usize])))
                       (if (= T none) (record-type X Args) T))
  X [E | Es] -> (let T (record-type X E) (if (= T none) (record-type X Es) T))
  _ _ -> none)

(define passed-type
  X [[_ [local _ X]] | _] [[ref T] | _] -> T
  X [_ | Args] [_ | Ts] -> (passed-type X Args Ts)
  _ _ _ -> none)

(define operation
  shl [op shr E [lit N]] [lit N] -> [op band E [lit (- 0 (bit N))]]
  Op [lit A] [lit B] -> (let N (compute Op A B) (if (number? N) [lit N] [op Op [lit A] [lit B]]))
  Op A B -> [op Op A B])

(define compute
  add A B -> (+ A B)
  sub A B -> (- A B)
  shl A B -> (shen-jit.shift-left A B) where (< B 48)
  bor A B -> (with-bits A B)
  band A B -> (bits A B)
  eq A B -> (truth (= A B))
  ne A B -> (truth (not (= A B)))
  lt A B -> (truth (< A B))
  gt A B -> (truth (> A B))
  le A B -> (truth (<= A B))
  ge A B -> (truth (>= A B))
  _ _ _ -> none)

(define truth
  true -> 1
  false -> 0)

(define call-form
  vm.load Es -> (ordered (/. Es* [load | Es*]) Es)
  vm.store Es -> (ordered (/. Es* [store | Es*]) Es)
  value.ptr [E] -> [ptr E]
  ffi.call Es -> (ordered (/. Es* [call enter Es*]) Es) where (enters? Es)
  F Es -> (let D (if (known-call? F) [] (small F))
            (if (and (cons? D) (all? (/. E (pure? E)) Es)) (form (tl D) (pair-names (hd D) Es))
                (ordered (/. Es* [call F Es*]) Es))))

\\ A call of the system that ends the process.
(define stops?
  ffi.call [[_ [call ffi.symbol [_ [_ [bytes B]] | _]]] | _] -> (leaves? B)
  ffi.call [[_ [call io.service [_ [_ Id]]]] | _] -> (= (form Id []) [lit 15])
  linux.syscall [[_ N] | _] -> (element? (form N []) [[lit 94] [lit 231]])
  _ _ -> false)

(define pair-names
  [X | Xs] [E | Es] -> [[X | E] | (pair-names Xs Es)]
  _ _ -> [])

\\ What the walk knows by name.
(define known-call?
  F -> (element? F [storage.base storage.address storage.used storage.publish storage.roots storage.contains?
                    storage.permanent? value.pointer? symbols.reset heap.collect heap.after runtime.raise-root runtime.silent ffi.call
                    ffi.symbol]))

(define all?
  _ [] -> true
  F [X | Xs] -> (and (F X) (all? F Xs)))

\\ The parameters and body of a function that only computes, or [].
(define small
  F -> (let Row (lookup (value *small*) F none)
         (if (not (= Row none)) Row
             (let _ (put-row (value *small*) F [])
                  Small (small-body F (lookup (value *definitions*) F []))
               (do (put-row (value *small*) F Small) Small)))))

(define small-body
  _ [] -> []
  F [Params Body] ->
    (let Xs (formals Params)
         Row (declared F (length Xs))
      (if (and (or (= (nth 2 Row) none) (= (nth 3 Row) boolean)) (small? Body)
               (pure? (form Body (map (/. X [X | [var 0]]) Xs))))
          [Xs | Body] [])))

(define small?
  Body -> (< (size Body 0) 120))

(define size
  [X | Xs] N -> (size Xs (size X (+ N 1))) where (< N 120)
  _ N -> N)

(define pure?
  [lit _] -> true
  [var _] -> true
  [ptr E] -> (pure? E)
  [load A I] -> (and (pure? A) (pure? I))
  [op _ A B] -> (and (pure? A) (pure? B))
  [call F Es] -> (all? (/. E (pure? E)) Es) where (element? F [storage.contains? storage.permanent?])
  [if Test A B _] -> (and (pure? Test) (pure? A) (pure? B))
  _ -> false)

\\ The walk. A path is [Word State | Env], with a row [Variable | Word] for each variable, and a form gives a
\\ list of them. Live are the variables that are read after the form: a path forgets the others, so that
\\ paths that differ in nothing else are one.

(define then
  _ [] Done -> Done
  F [[W S | Env] | Paths] Done -> (then F Paths (union-paths (F W S Env) Done)))

\\ Of two paths that differ only in what may have moved or been written, one that is as bad as both is kept.
(define union-paths
  [] Done -> Done
  [P | Ps] Done -> (union-paths Ps (add-path P Done)))

(define add-path
  P [] -> [P]
  P [Q | Qs] -> [(worse P Q) | Qs] where (alike? P Q)
  P [Q | Qs] -> [Q | (add-path P Qs)])

(define alike?
  [W [F _ Top | _] | Env] [W* [F _ Top | _] | Env*] -> (and (alike-word? W W*) (alike-rows? Env Env*))
  _ _ -> false)

(define alike-word?
  [V K _ T] [V K _ T] -> true
  [] [] -> true
  _ _ -> false)

(define alike-rows?
  [] [] -> true
  [[_ | W] | Env] [[_ | W*] | Env*] -> (and (alike-word? W W*) (alike-rows? Env Env*))
  _ _ -> false)

(define worse
  P P -> P
  [W S | Env] [W* S* | Env*] -> [(worse-word W W*) (worse-state S S*) | (worse-rows Env Env*)])

(define worse-word
  [V K M T] [_ _ M* _] -> [V K (or M M*) T]
  W _ -> W)

(define worse-rows
  [[X | W] | Env] [[_ | W*] | Env*] -> [[X | (worse-word W W*)] | (worse-rows Env Env*)]
  _ _ -> [])

(define worse-state
  [F C Top Current Written Holds Stale] [_ C* _ Current* Written* Holds* Stale*] ->
    (let Low (least Current Current*)
      [F (or C C*) Top Low
       (keep (/. I (not (or (lost-slot? I Current Written) (lost-slot? I Current* Written*))))
             (union Written Written*))
       (with-bits Holds Holds*) (with-bits Stale Stale*)]))

(define forget
  Live Paths -> (union-paths (map (/. P (forget-rows Live P)) Paths) []))

(define forget-rows
  Live [W S | Env] -> [W S | (keep (/. Row (element? (hd Row) Live)) Env)])

(define effects
  Paths -> (union-paths (map (/. P [[] | (tl P)]) Paths) []))

(define walk
  [lit N] Env S _ -> [[(number-word N) S | Env]]
  [text _] Env S _ -> [[(number-word any) S | Env]]
  [var N] Env S _ -> [[(tl (assoc N Env)) S | Env]]
  [let N Name E Body Free] Env S Live ->
    (let Live* (union Free Live)
      (then (/. W (/. S (/. Env (walk Body [[N | (bound Name W)] | Env] S Live))))
            (joined true (forget Live* (walk E Env S Live*))) []))
  [seq A B Free] Env S Live ->
    (let Live* (union Free Live)
         Paths (joined false (forget Live* (effects (walk A Env S Live*))))
      (then (/. W (/. S (/. Env (walk B Env S Live)))) Paths []))
  [if Test A B Free] Env S Live ->
    (let Tests (walk Test Env S (union Free Live))
         Paths (then (/. W (/. S (/. Env (chosen Test A B W S Env Live)))) Tests [])
      (joined false (forget Live Paths)))
  [op Op A B] Env S _ ->
    (walk-all [A B] Env S (/. Ws (/. S (/. Env (computed Op A B (hd Ws) (nth 2 Ws) S Env)))))
  [ptr E] Env S Live -> (then (/. W (/. S (/. Env [[(address W) S | Env]]))) (walk E Env S Live) [])
  [load A I] Env S _ ->
    (walk-all [A I] Env S (/. Ws (/. S (/. Env (loaded-paths A (hd Ws) (hd (nth 2 Ws)) S Env)))))
  [store A I X] Env S _ ->
    (walk-all [A I X] Env S (/. Ws (/. S (/. Env (stored A X (hd Ws) (hd (nth 2 Ws)) (nth 3 Ws) S Env)))))
  [get Offset E] Env S Live ->
    (then (/. W (/. S (/. Env [[(field-of (nth 2 W) Offset S) S | Env]]))) (walk E Env S Live) [])
  [put Offset E X] Env S _ ->
    (walk-all [E X] Env S (/. Ws (/. S (/. Env (put-field (nth 2 (hd Ws)) Offset (nth 2 Ws) S Env)))))
  [record N Type Body] Env S Live -> (record-paths N Type (record-bit Type) Body Env S Live)
  [call F Args] Env S _ -> (walk-all Args Env S (/. Ws (/. S (/. Env (called F Args Ws S Env)))))
  [many Kind Es] Env S _ -> (walk-all Es Env S (/. Ws (/. S (/. Env [[(many Kind Ws) S | Env]])))))

(define bound
  Name [V K M T] -> [V state M T] where (and (= (str Name) "VM") (element? K [number word]))
  _ W -> W)

\\ Operands: all but the first compute only.
(define walk-all
  Es Env S F -> (walk-operands Es [] Env S F))

(define walk-operands
  [] Ws Env S F -> (F (reverse Ws) S Env)
  [E | Es] Ws Env S F ->
    (then (/. W (/. S (/. Env (walk-operands Es [W | Ws] Env S F)))) (walk E Env S (map (/. R (hd R)) Env)) []))

(define many
  join Ws -> (foldl (/. A (/. B (let W (join-word A B) [any | (tl W)]))) (number-word any) Ws)
  _ Ws -> (do (each (/. W (use W "an operand")) Ws) (number-word any)))

(define foldl
  _ X [] -> X
  F X [Y | Ys] -> (foldl F (F X Y) Ys))

(define chosen
  _ _ B [0 | _] S Env Live -> (walk B Env S Live)
  [var N] A B [V | _] S Env Live ->
    (union-paths (walk A (exclude N 0 Env) S Live) (walk B (equals N 0 Env) S Live))
    where (not (not-zero? V))
  _ A _ [V | _] S Env Live -> (walk A Env S Live) where (not-zero? V)
  _ A B _ S Env Live -> (union-paths (walk A Env S Live) (walk B Env S Live)))

\\ In a function that cannot collect, paths that end in the same place are one, with what each knows of a
\\ variable joined: those with the same word or, where Any, whatever their words.
(define joined
  Any Paths -> (if (value *joining*) (join-paths Any Paths []) Paths))

(define join-paths
  _ [] Done -> Done
  Any [P | Ps] Done -> (join-paths Any Ps (join-path Any P Done)))

(define join-path
  _ P [] -> [P]
  Any [W S | Env] [[W* S* | Env*] | Ps] -> [[(join-word W W*) (worse-state S S*) | (join-env Env Env*)] | Ps]
    where (and (same-place? S S*) (or (alike-word? W W*) (and Any (not (hd S)))))
  Any P [Q | Ps] -> [Q | (join-path Any P Ps)])

(define same-place?
  [F _ Top | _] [F _ Top | _] -> true
  _ _ -> false)

(define join-env
  [] _ -> []
  [Row | Env] [Row | Env*] -> [Row | (join-env Env Env*)]
  [[X | W] | Env] [[_ | W*] | Env*] -> [[X | (join-word W W*)] | (join-env Env Env*)])

\\ What a test says of a variable

(define change-word
  _ _ [] -> []
  N F [[N | W] | Env] -> [[N | (F W)] | Env]
  N F [Row | Env] -> [Row | (change-word N F Env)])

(define equals
  N C Env -> (change-word N (/. W (equal-word C W)) Env))

(define equal-word
  _ [[at N] | W] -> [[at N] | W]
  C [_ state M T] -> [C state M T]
  C _ -> (number-word C))

(define exclude
  N C Env -> (change-word N (/. W [(other-than C (hd W)) | (tl W)]) Env))

(define tags-of
  N Env -> (nth 5 (assoc N Env)))

(define with-tags
  N T Env -> (change-word N (/. W (tagged-word W T)) Env))

(define base-variable
  [var N] -> N
  [ptr E] -> (base-variable E)
  [op Op E [lit _]] -> (base-variable E) where (element? Op [add sub bor])
  _ -> none)

(define computed
  Op A B W W* S Env -> (compared Op A B W W* S Env) where (element? Op [eq ne lt le gt ge])
  Op A B W W* S Env -> [[(arithmetic Op A B W W*) S | Env]])

(define answer
  X S Env -> [[(number-word X) S | Env]])

(define compared
  Op _ _ [A | _] [B | _] S Env -> (answer (compute Op A B) S Env) where (and (number? A) (number? B))
  Op [lit N] B W W* S Env -> (compared Op B [lit N] W* W S Env) where (element? Op [eq ne])
  eq _ _ [A | _] [B | _] S Env -> (answer 0 S Env) where (differ? A B)
  eq [op band [var N] [lit M]] [lit C] _ _ S Env ->
    (let Low (bits M 7)
      (tag-paths N (tags-where 0 Low (bits C Low)) (> M 7) S Env))
  eq [var N] _ _ [C | _] S Env -> (equal-paths N C S Env) where (number? C)
  eq _ [var N] [C | _] _ S Env -> (equal-paths N C S Env) where (number? C)
  gt [var N] [lit 0] [V | _] _ S Env ->
    (if (not-zero? V) (answer 1 S Env)
        (append (answer 1 S (exclude N 0 Env)) (answer 0 S (equals N 0 Env))))
  Op A B W W* S Env ->
    (do (if (and (not (= (hd A) lit)) (not (= (hd B) lit))) (same-age W W*) skip)
        (append (answer 1 S Env) (answer 0 S Env))))

(define equal-paths
  N C S Env -> (append (if (= (bits (tags-of N Env) (bit (bits C 7))) 0) [] (answer 1 S (equals N C Env)))
                       (answer 0 S (exclude N C Env))))

\\ A test that only the tags in Yes pass, and not always if Other.
(define tag-paths
  N Yes Other S Env ->
    (let T (tags-of N Env)
         Yes* (bits T Yes)
         No (if Other T (without-bits T Yes*))
      (append (if (= Yes* 0) [] (answer 1 S (with-tags N Yes* Env)))
              (if (= No 0) [] (answer 0 S (with-tags N No Env))))))

\\ The tags whose bits under Mask are Bits.
(define tags-where
  8 _ _ -> 0
  N Mask Bits -> (+ (if (= (bits N Mask) Bits) (bit N) 0) (tags-where (+ N 1) Mask Bits)))

(define same-age
  W W* -> (flag-if (or (aged-one? W W*) (aged-one? W* W)) "compares a word that a collection may have moved"))

(define aged-one?
  [V K true _] [V* K* _ _] -> (or (and (= K* value) (moves? K) (symbol? V*)) (and (= K value) (symbol? V*)))
  _ _ -> false)

(define arithmetic
  Op A B [V K M T] [V* K* M* T*] ->
    (let N (if (and (number? V) (number? V*)) (compute Op V V*) none)
      (cases (number? N) (number-word N)
             (= Op shl) (shifted A V* [V K M T])
             (and (= Op bor) (tagged-number? A V*)) (kind-word both fixed)
             (and (= Op bor) (= K slots) (= V* 6)) (kind-word both fixed)
             (and (= Op bor) (number? V*) (> V* 7)) (number-word (added Op V V* K))
             (element? Op [mul rotl rotr]) (do (mixed A [V K M T]) (mixed B [V* K* M* T*]) (number-word any))
             (element? Op [shr sar quot rem bxor]) (number-word any)
             (and (= Op band) (or (small-mask? V*) (number? V))) (number-word any)
             true (let W (sum-word [V K M T] [V* K* M* T*])
                    [(added Op V V* K) | (tl W)]))))

(define mixed
  A [V value _ T] -> (flag (cn "computes with an address that may move, " (shown A)))
    where (and (symbol? V) (not (= (bits T 42) 0)))
  _ _ -> skip)

\\ A test has shown that the tag may be that of an object that moves.
(define moving-tags?
  T -> (and (not (= T 255)) (not (= (bits T 42) 0))))

(define small-mask?
  N -> (and (number? N) (>= N 0) (< N 2147483648)))

(define sum-word
  [_ K M _] [_ K* M* _] -> (let J (join-kind K K*)
                             [any (if (= J state) number J)
                                  (or (and M (moves? K)) (and M* (moves? K*))) 255]))

\\ A fixnum, and a number with an immediate's tag under it.
(define shifted
  _ 2 [_ K M _] -> [any (if (= K value) value fixed) (and (= K value) M) 255]
  _ _ _ -> (number-word any))

(define tagged-number?
  [op shl _ [lit N]] T -> (and (number? T) (> N 2) (< T 256) (= (bits T 7) 2))
  _ _ -> false)

(define added
  add [at A] B K -> [at (+ A B)] where (and (number? B) (not (= K roots)))
  sub [at A] B K -> [at (- A B)] where (and (number? B) (not (= K roots)))
  add I B roots -> (moved-slot I (/ B 8)) where (number? B)
  sub I B roots -> (moved-slot I (- 0 (/ B 8))) where (number? B)
  bor V V* _ -> (cases (and (number? V*) (not (= (bits V* 5) 0))) both
                       (and (number? V*) (not (= V* 0))) (unknown true (not-cleared? V))
                       true (unknown (or (not-zero? V) (not-zero? V*)) false))
  _ _ _ _ -> any)

(define moved-slot
  [at I] N -> [at (+ I N)] where (integer? N)
  I N -> (+ I N) where (and (number? I) (integer? N))
  _ _ -> any)

\\ An object is reached only without its tag, so a word that is used as an address as it is leads to more
\\ memory of its own kind.
(define address
  [V K _ _] -> [V fixed false 255] where (element? K [number word])
  [V kept M _] -> [V loaded M 255]
  [V K M _] -> [V K M 255])


\\ Memory

(define use
  [V K true _] What -> (flag (cn What " was read before a collection")) where (and (moves? K) (symbol? V))
  _ _ -> skip)

\\ What a report calls a form.
(define shown
  [var N] -> (variable (lookup (value *names*) N operand))
  [lit N] -> (str N)
  [ptr E] -> (shown E)
  [op _ A _] -> (shown A)
  [load A _] -> (cn "what is in " (shown A))
  [get _ E] -> (cn "a field of " (shown E))
  [call F _] -> (cn "what " (cn (make-string "~A" F) " returns"))
  [many static _] -> "a static field"
  _ -> "a word")

(define variable
  X -> (if (unnamed? (explode X)) "a parameter" (str X)))

\\ The compiler names an unnamed parameter afresh each time.
(define unnamed?
  ["P" "a" "r" "a" "m" N | _] -> (and (>= (string->n N) 48) (<= (string->n N) 57))
  _ -> false)

(define hot?
  [V K _ _] -> (and (symbol? V) (element? K [value loaded])))

(define loaded-paths
  A [V K M T] I S Env ->
    (cases (and (element? V [0 26]) (not (element? K [state roots])))
             (do (flag (cn "uses as an object a failure's value, " (shown A))) [])
           true (do (use [V K M T] (shown A))
                    (if (or (number? V) (> (bits T 17) 0)) skip
                        (flag (cn "uses as an address with its tag " (shown A))))
                    [[(fetched K V I S) S | Env]])))

(define fetched
  state _ I _ -> (state-word I)
  roots V I S -> (do (read-slot (root-slot V I) S) (kind-word any value))
  slots _ _ _ -> (kind-word any value)
  K _ _ _ -> (kind-word any loaded) where (element? K [value loaded fixed])
  kept _ _ S -> [any kept (stale? (all-work) S) 255]
  [work Memory] _ _ S -> [any kept (stale? Memory S) 255]
  table _ _ _ -> (kind-word any fixed)
  _ _ _ _ -> (kind-word any word))

(define root-slot
  V I -> (moved-slot V I) where (number? I)
  0 I -> I
  _ _ -> any)

(define read-slot
  any _ -> (flag "reads a root slot whose place is not known")
  I [_ _ _ Current Written | _] ->
    (flag-if (lost-slot? I Current Written) "reads a root after its window closed"))

(define stored
  A _ [V K _ _] _ _ _ _ -> (do (flag (cn "uses as an object a failure's value, " (shown A))) [])
    where (and (element? V [0 26]) (not (element? K [state roots])))
  A X [V K M T] I W S Env ->
    (do (use [V K M T] (shown A))
        (if (or (number? V) (> (bits T 17) 0)) skip
            (flag (cn "uses as an address with its tag " (shown A))))
        (use W (shown X))
        [[(number-word any) (store A X K V I W S) | Env]]))

(define store
  _ _ state _ I [2 | _] S -> [false | (tl S)] where (= I (state-index exception))
  _ _ state _ I W S -> (do (store-field (if (number? I) (state-row I (value *state*)) [none none none]) W) S)
  _ _ roots V I _ S -> (written (root-slot V I) S)
  _ _ kept _ _ W S -> (if (hot? W) (keeps (all-work) S) S)
  _ _ [work Memory] _ _ W S -> (if (hot? W) (keeps Memory S) S)
  _ _ table _ _ [V K _ _] S -> (do (flag-if (and (symbol? V) (not (= K fixed)))
                                            "stores in a table of fixed words one that may move") S)
  _ _ fixed _ _ [V value _ _] S -> (do (flag "stores a value in a fixed object") S) where (symbol? V)
  A X K _ _ W S -> (do (flag (make-string "stores ~A, ~A, in ~A, where the collector does not look" (shown X)
                                          (if (= (nth 2 W) value) "a value" "which may be a value") (shown A))) S)
    where (and (hot? W) (element? K [number word]))
  _ X [record _] _ _ W S -> (do (flag (cn "stores in a record without a field's name " (shown X))) S)
    where (hot? W)
  _ _ _ _ _ _ S -> S)

\\ The bounds of the heap and its list of large blocks are addresses, not values that may stand for a failure.
(define store-field
  [X _ value] W -> (if (or (not-cleared? (hd W)) (element? X [hp limit-hp next-hp scan-large])) skip
                       (flag (make-string "may keep a failure's value in ~A" X)))
  _ W -> (flag-if (and (hot? W) (= (nth 2 W) value)) "stores a value in a field without its name"))

(define written
  any S -> S
  I [F C Top Current Written Holds Stale] ->
    (if (lost-slot? I Current Written)
        (let Slots (advanced Current [I | Written]) [F C Top (hd Slots) (nth 2 Slots) Holds Stale])
        [F C Top Current Written Holds Stale]))

\\ Records

(define record-field
  [record T] Offset -> (lookup (value *fields*) [T Offset] none)
  _ _ -> none)

(define field-of
  K Offset S ->
    (let Name (record-field K Offset)
         W (kind-word any (if (= Name state) state (named Name)))
      (if (moves? (nth 2 W)) [any (nth 2 W) (stale? (record-bit (nth 2 K)) S) 255] W)))

(define put-field
  K Offset W S Env ->
    (let Name (record-field K Offset)
         _ (use W "a stored word")
         _ (cases (and (= Name fixed) (hot? W)) (flag "stores as fixed a word that may move")
                  (element? Name [none raw state]) (store-field [none none none] W)
                  (and (= Name slots) (hot? W)) (flag "stores a value as root slots")
                  true skip)
      [[(number-word any) (if (hot? W) (keeps (if (cons? K) (record-bit (nth 2 K)) (all-work)) S) S) | Env]]))

\\ A record begins empty.
(define record-paths
  N Type Bit Body Env S Live ->
    (let Held (bits (nth 6 S) Bit)
         Old (bits (nth 7 S) Bit)
         Paths (walk Body [[N | (kind-word nonzero [record Type])] | Env] (emptied Bit S) Live)
      (forget Live (map (/. P [(hd P) (put-back Held Old (emptied Bit (hd (tl P)))) | (tl (tl P))]) Paths))))

(define put-back
  Held Old [F C Top Current Written Holds Stale] ->
    [F C Top Current Written (with-bits Holds Held) (with-bits Stale (if C Held Old))])

\\ Whether the address W of E is in a permanent area. If so, it stays where it is.
(define permanent
  E W S Env ->
    (let _ (use W "an address")
         N (base-variable E)
      (append (answer 1 S (if (symbol? N) Env (change-word N (/. W (fixed-word W)) Env))) (answer 0 S Env))))

\\ Calls that the walk knows

(define called
  storage.base [_ [_ I]] _ S Env -> [[(area-word I) S | Env]]
  storage.address _ [_ [N | _] [I | _]] S Env ->
    [[(if (roots-area? N) (kind-word (if (or (number? I) (cons? I)) I any) roots) (area-word N)) S | Env]]
    where (number? N)
  storage.used _ [_ [N | _]] S Env -> [[(number-word (if (roots-area? N) (nth 3 S) any)) S | Env]]
  storage.publish _ [_ [N | _] [End | _]] S Env -> [[(number-word any) (published N End S) | Env]]
  storage.roots _ [_ [N | _] [End | _]] S Env ->
    [[(number-word 1) (filled (published N End S)) | Env] [(number-word 0) S | Env]] where (roots-area? N)
  symbols.reset _ [_ [N | _] _] S Env -> [[(number-word any) (published N 0 S) | Env]]
  storage.contains? [_ [lit Area] E] [_ _ W] S Env -> (permanent E W S Env)
    where (element? (at-index Area (value *spaces*)) [symbols objects])
  storage.permanent? [_ E] [_ W] S Env -> (permanent E W S Env)
  \\ Tags 1, 3, 5 and 6.
  value.pointer? [[var N]] _ S Env -> (tag-paths N 106 false S Env)
  value.pointer? _ _ S Env -> (append (answer 1 S Env) (answer 0 S Env))
  heap.after _ [[V roots M T] [I | _]] S Env -> [[[(slot-after V I) roots M T] S | Env]]
  heap.collect _ _ S Env -> (append (answer 1 (collected S) (aged Env)) (answer 0 (collected S) (aged Env)))
  runtime.raise-root Args Ws S Env ->
    (let _ (invoke runtime.raise-root Args Ws S Env)
         S* (collected S)
      [[(number-word (cleared)) [true | (tl S)] | Env]
       [(number-word (cleared)) [true | (tl S*)] | (aged Env)]])
  runtime.silent _ _ S Env -> [[(number-word (cleared)) [true | (tl S)] | Env]]
  stop _ _ _ _ -> []
  enter _ _ S Env -> (entered S Env)
  F _ Ws S Env -> (do (each (/. W (use W (make-string "an operand of ~A" F))) Ws)
                      (flag-if (and (= F ffi.call) (stale? (all-work) S) (any-work? Ws))
                               "gives C work memory with values that have moved")
                      [[(number-word any) S | Env]])
    where (or (= F ffi.call) (= (lookup (value *definitions*) F []) []))
  F Args Ws S Env -> (invoke F Args Ws S Env))

(define leaves?
  B -> (= (text-start (explode B)) (explode "_Exit")))

(define text-start
  [A B C D E | _] -> [A B C D E]
  _ -> [])

(define any-work?
  [[_ [work _] | _] | _] -> true
  [_ | Ws] -> (any-work? Ws)
  _ -> false)

(define fixed-word
  [V K _ T] -> (if (moves? K) [V fixed false T] [V K false T]))

(define slot-after
  V I -> (moved-slot V I) where (number? I)
  0 [at I] -> [at I]
  _ _ -> any)

(define published
  N End [F C Top Current Written Holds Stale] ->
    (cases (not (number? N)) [F C Top Current Written Holds Stale]
           (roots-area? N) (let _ (flag-if (symbol? End) "closes a window at a place not known")
                             [F C (if (symbol? End) Top End) Current Written Holds Stale])
           (= End 0) (emptied (memory-of (nth 2 (area-word N))) [F C Top Current Written Holds Stale])
           true [F C Top Current Written Holds Stale]))

(define filled
  [F C Top Current Written Holds Stale] -> [F C Top (if (below? Current Top) Top Current) Written Holds Stale])

(define memory-of
  [work Memory] -> Memory
  _ -> 0)

\\ A call of C that may run Shen code: through the adapter, or with the table of the C API.
(define enters?
  [[load _ [lit N]] | _] -> true where (= N (state-index adapter))
  [_ | Args] -> (takes-api? Args)
  _ -> false)

(define takes-api?
  [[op add _ [lit N]] | _] -> true where (= N (* 8 (state-index api)))
  [_ | Args] -> (takes-api? Args)
  _ -> false)

(define entered
  S Env ->
    (let _ (flag-if (hd S) "clears a failure before anything looked at it")
         S* (collected S)
         Env* (aged Env)
      [[(kind-word set value) S* | Env*] [(number-word (cleared)) [true | (tl S*)] | Env*]]))

\\ Calls. What a function does is found once for each set of words and state that it is called with, a
\\ context: [Function Parameters State Base]. A context has its outcomes, [Word State], its reports, and
\\ the contexts that asked for it, which are walked again when either changes.

(defstruct context
  id key body
  (mutable outcomes)
  (mutable reports)
  (mutable callers)
  (mutable waiting))

(define invoke
  F Args Ws S Env ->
    (let Row (declared-row F)
         Passed (map (/. W (rebased (nth 3 S) W)) (pass-to F (hd S) (nth 3 S) (hd Row) Args Ws))
         Context (context-of F Passed (entry-state F Passed S))
         _ (if (and (moved-argument? Passed) (not (= (context.reports Context) [])))
               (flag (make-string "passes ~A a word read before a collection" F)) skip)
      (union-paths (map (/. O (returned F Passed S O Env)) (context.outcomes Context)) [])))

(define declared-row
  F -> (let D (lookup (value *definitions*) F [[] []]) (declared F (length (formals (hd D))))))

(define moved-argument?
  [[_ _ true _] | _] -> true
  [_ | Ws] -> (moved-argument? Ws)
  _ -> false)

(define pass-to
  F Failed Top Rows Args Ws ->
    (do (set *constants* (or Failed (collects? F) (element? roots (map (/. W (nth 2 W)) Ws))))
        (set *top* Top)
        (pass-each F 1 Rows Args Ws)))

(define pass-each
  F N [[none [handle _]] | Rows] As Ws -> (pass-each F N [[handle handle] | Rows] As Ws)
  F N [[Name _] | Rows] [A | As] [W | Ws] -> [(pass F N Name A W) | (pass-each F (+ N 1) Rows As Ws)]
  _ _ _ _ _ -> [])

(define passes-if
  true F N What -> (flag (make-string "passes ~A ~A ~A" F N What))
  false _ _ _ -> skip)

\\ A word under a parameter's name. A handle whose type has no name is not for values.
(define pass
  F N value A [V number _ _] ->
    (do (passes-if (and (symbol? V) (collects? F)) F N "a number as a value") (given-word (given A V) value))
  _ _ value _ [_ roots _ _] -> (kind-word both value)
  F N value A [V K M _] ->
    (do (passes-if (and M (moves? K) (symbol? V)) F N "a value read before a collection")
        (given-word (given A V) (if (= K fixed) fixed value)))
  F N raw A [V K _ _] ->
    (do (passes-if (and (symbol? V) (element? K [value roots])) F N "a value as a number") (number-word (given A V)))
  F N fixed A [V K _ _] ->
    (do (passes-if (and (symbol? V) (moves? K)) F N "as fixed a word that may move") (given-word (given A V) fixed))
  _ _ Name _ [V roots M _] -> [V roots M 255] where (element? Name [slots none])
  F N slots A [V K _ _] ->
    (do (passes-if (and (symbol? V) (moves? K) (collects? F)) F N "a value as root slots")
        (given-word (given A V) slots))
  F N Name A [V number _ _] -> (given-word (given A V) (if (number? V) (constant-kind V) number))
    where (element? Name [none handle])
  F N Name A [V K M T] ->
    (do (passes-if (and (= K value) (symbol? V) (or (= Name handle) (collects? F) (moving-tags? T)))
                   F N "a value without its name")
        (let W (given-word (given A V) K) [(hd W) (nth 2 W) (and M (moves? (nth 2 W))) 255]))
    where (element? Name [none handle])
  _ _ state A [V _ _ _] -> (given-word (given A V) state)
  _ _ work A [V [work Memory] _ _] -> (given-word (given A V) [work Memory])
  F N Name A [V K M T] ->
    (do (passes-if (hot? [V K M T]) F N "as other memory what may be a value") (given-word (given A V) (named Name))))

(define given-word
  V K -> (if (number? V) (number-word V) (kind-word V K)))

\\ A number is worth a context of its own only if the source says it, or if it is a status or near the
\\ count of roots.
(define given
  _ V -> (given-count V (value *top*)) where (cons? V)
  _ 26 -> 26
  _ V -> V where (and (symbol? V) (value *constants*))
  _ V -> (unknown false (not-cleared? V)) where (not (value *constants*))
  [lit N] _ -> N
  _ V -> (given-count V (value *top*)) where (and (> V 1) (cons? (given-count V (value *top*))))
  _ V -> V where (element? V [0 1 2 10 18])
  _ V -> (let Count (given-count V (value *top*)) (if (= Count any) (unknown true true) Count)))

(define given-count
  [at I] [at N] -> (near (- I N))
  V Top -> any where (or (cons? V) (cons? Top) (> V (+ Top 1)) (< V (- Top 1)))
  V Top -> (if (> Top 2) [at (- V Top)] V))

\\ Roots are counted from those that a function finds, or from the bottom while they are few, and slots
\\ far from there are as good as one another.
(define rebased
  Top [I roots M T] -> [(entry-slot Top I) roots M T]
  _ W -> W)

(define entry-slot
  [at N] [at I] -> (near (- I N))
  Top I -> (near (- I Top)) where (and (number? Top) (number? I) (> Top 2))
  _ I -> I)

(define near
  N -> [at 8] where (> N 8)
  N -> [at -1000] where (< N -8)
  N -> [at N])

\\ A function is given only the parts of the state that it can reach.
(define entry-state
  F Ws [Failed _ Top Current Written Holds Stale] ->
    (let Kinds (map (/. W (nth 2 W)) Ws)
         Roots (roots-reach? F Kinds)
         Work (work-reach F Kinds)
      (append (if Roots [Failed false (entry-slot Top Top) (entry-slot Top Current)
                         (map (/. I (entry-slot Top I)) Written)]
                  [Failed false [at 0] [at 0] []])
              [(bits Holds Work) (bits Stale Work)])))

(define roots-reach?
  F Kinds -> (or (element? roots Kinds) (lookup (value *roots*) F false)))

(define work-reach
  F Kinds -> (with-bits (kinds-work Kinds) (reached-work F (value *works*) 1)))

(define kinds-work
  [] -> 0
  [[work _] | Ks] -> (with-bits (all-work) (kinds-work Ks))
  [kept | Ks] -> (with-bits (all-work) (kinds-work Ks))
  [[record T] | Ks] -> (with-bits (record-bit T) (kinds-work Ks))
  [_ | Ks] -> (kinds-work Ks))

(define reached-work
  _ [] _ -> 0
  F [Table | Tables] Bit -> (+ (if (lookup Table F false) Bit 0) (reached-work F Tables (* 2 Bit))))

(define exit-slot
  [at N] [at I] -> [at (+ I N)]
  Top [at I] -> (+ I Top) where (number? Top)
  _ I -> I)

(define returned
  F Ws [_ C Top Current Written Holds Stale] [[V K M T] [F* C* Top* Current* Written* Holds* Stale*]] Env ->
    (let Kinds (map (/. W (nth 2 W)) Ws)
         Work (work-reach F Kinds)
         V* (if (or (= K roots) (cons? V)) (exit-slot Top V) V)
      [[V* K M T]
       (append [F* (or C C*)]
               (if (roots-reach? F Kinds)
                   (returned-roots C* Current Written (exit-slot Top Top*) (exit-slot Top Current*)
                                   (map (/. I (exit-slot Top I)) Written*))
                   [Top Current Written])
               [(with-bits Holds* (without-bits Holds Work))
                (with-bits Stale* (without-bits (if C* (with-bits Holds Stale) Stale) Work))])
       | (if C* (aged Env) Env)]))

(define returned-roots
  true _ _ Top Current Written -> [Top Current Written]
  _ Before Written Top Current Written* ->
    (let Slots (advanced (if (below? Current Before) Before Current) (union Written Written*)) [Top | Slots]))

(define context-of
  F Ws S ->
    (let Table (contexts F)
         Key [Ws S]
         Known (lookup Table Key none)
      (if (= Known none) (new-context F Table Key) (do (asked Known) Known))))

(define contexts
  F -> (let Table (lookup (value *contexts*) F none)
         (if (= Table none) (let New (shen.dict 16) _ (put-row (value *contexts*) F New) New) Table)))

(define new-context
  F Table Key ->
    (let C (context.make (new-id) [F | Key] (body-of F) [] [] [] false)
      (do (put-row Table Key C) (asked C) (examine C) C)))

(define asked
  C -> (let Caller (value *context*)
         (if (or (= Caller none) (last-caller? Caller (context.callers C))) skip
             (context.callers-> C [Caller | (context.callers C)]))))

(define last-caller?
  Caller [C | _] -> (= (context.id C) (context.id Caller))
  _ _ -> false)

\\ [Variables Body], with the forms for the walk.
(define body-of
  F -> (let Known (lookup (value *bodies*) F none)
         (if (not (= Known none)) Known
             (let D (lookup (value *definitions*) F [])
                  Xs (formals (hd D))
                  Vs (map (function named-id) Xs)
                  New [Xs Vs (form (nth 2 D) (pair-names Xs (map (/. V [var V]) Vs)))]
               (do (put-row (value *bodies*) F New) New)))))

(define examine
  C ->
    (let Caller (value *context*)
         Reports (value *reports*)
         _ (set *context* C)
         _ (set *reports* [])
         Key (context.key C)
         Body (context.body C)
         Env (environment (hd Body) (nth 2 Body) (nth 2 Key))
         S (nth 3 Key)
         _ (set *joining* (not (collects? (hd Key))))
         Paths (walk (nth 3 Body) Env S [])
         New (joined true (outcomes (hd Key) (hd S) (ordinary Paths) Paths []))
         Old (context.outcomes C)
         Quiet (= (context.reports C) [])
         _ (context.outcomes-> C (union-paths New Old))
         _ (context.reports-> C (value *reports*))
         _ (if (and (= (context.outcomes C) Old) (= Quiet (= (value *reports*) []))) skip
               (each (function wait) (context.callers C)))
         _ (set *context* Caller)
         _ (set *joining* (and (not (= Caller none)) (not (collects? (hd (context.key Caller))))))
      (set *reports* Reports)))

(define environment
  [X | Xs] [V | Vs] [W | Ws] -> [[V | (bound X W)] | (environment Xs Vs Ws)]
  _ _ _ -> [])

(define wait
  C -> (if (context.waiting C) skip
           (do (context.waiting-> C true) (set *waiting* [C | (value *waiting*)]))))

(define settle
  -> (let Cs (reverse (value *waiting*))
       (if (= Cs []) true
           (do (set *waiting* [])
               (each (/. C (do (context.waiting-> C false) (examine C))) Cs)
               (settle)))))

(define outcomes
  _ _ _ [] Done -> Done
  F Failed Values [[W S | _] | Paths] Done ->
    (let O [(result F Failed Values W S) S] (outcomes F Failed Values Paths (add-path O Done))))

\\ What a function returns when nothing failed.
(define ordinary
  [] -> []
  [[_ [true | _] | _] | Paths] -> (ordinary Paths)
  [[[V | _] | _] | Paths] -> [V | (ordinary Paths)])

(define result
  F Failed Values [V K M T] S ->
    (let Row (declared-row F)
         Name (nth 2 Row)
         Type (nth 3 Row)
         Unknown (symbol? V)
         _ (flag-if (and (hd S) (not Failed) (not (failure? Type V Values))) "loses a failure")
         _ (cases (element? Type [i32 boolean]) skip
                  (and Unknown M (moves? K)) (flag-if (or (= K value) (element? Name [value fixed slots]))
                                                      "returns a value read before a collection")
                  (or (not Unknown) (cast? F)) skip
                  (and (= Name fixed) (moves? K)) (flag "returns as fixed a word that may move")
                  (and (= Name value) (= K number)) (flag "returns a number as a value")
                  (and (= Name raw) (= K value)) (flag "returns a value as a number")
                  true skip)
         V* (if (or Unknown (cons? V) (= K roots) (= Name state) (< V 32)) V (unknown true true))
      (cases (or (element? Type [i32 boolean]) (= Name raw)) (number-word V*)
             (= K roots) [V* K M 255]
             (= Name state) (kind-word any state)
             (= Name value) (kind-word V* (if (= K fixed) fixed value))
             (element? Name [none slots]) [V* (if (= Name none) K slots) (and M (moves? K)) 255]
             true (kind-word V* (if (= Name work) (if (cons? K) K [work (build-memory)]) Name)))))

\\ A caller sees a failure in a word that says so, or in a number that is returned for nothing else.
(define failure?
  boolean 0 _ -> true
  i32 1 _ -> true
  Type 26 _ -> true where (not (element? Type [boolean i32]))
  _ V Values -> (and (number? V) (all? (/. X (differ? X V)) Values)))

\\ A function that only returns its argument gives it another name.
(define cast?
  F -> (cast-body? (lookup (value *definitions*) F [])))

(define cast-body?
  [[X] [local _ X]] -> true
  _ -> false)

\\ Which functions may collect

(define callees
  [call F Args] -> [F | (append (if (cons? F) F []) (callees Args))]
  [X | Xs] -> (append (callees X) (callees Xs))
  _ -> [])

(define reaching
  Ds ->
    (let Callers (new-table)
         _ (each (/. D (each (/. G (put-row Callers G [(hd D) | (lookup Callers G [])]))
                             (append (callees (nth 3 D)) (if (cons? (hd D)) (hd D) [])))) Ds)
         _ (set *collects* (new-table))
         _ (spread [heap.collect | (those (function enters-shen?) Ds)] (value *collects*) Callers)
         _ (put-row (value *collects*) ffi.call true)
         _ (set *roots* (new-table))
         _ (spread [heap.collect | (append (those (function enters-shen?) Ds) (those (names-area? roots) Ds))]
                   (value *roots*) Callers)
      (set *works* (map (/. Name (let Table (new-table)
                                      _ (spread (those (names-area? Name) Ds) Table Callers)
                                   Table))
                        (work-spaces)))))

(define those
  P Ds -> (mapcan (/. D (if (P (nth 3 D)) [(hd D)] [])) Ds))

(define names-area?
  Name [call F [_ [_ [wide 0 N]] | Args]] -> (or (= (at-index N (value *spaces*)) Name) (names-area? Name Args))
    where (area-call? F)
  Name [X | Xs] -> (or (names-area? Name X) (names-area? Name Xs))
  _ _ -> false)

(define area-call?
  F -> (element? F [storage.base storage.address storage.used storage.publish storage.roots symbols.reset]))

(define enters-shen?
  [call ffi.call Args] -> (or (enters? (map (/. A (form A [])) (arguments Args))) (enters-shen? Args))
  [X | Xs] -> (or (enters-shen? X) (enters-shen? Xs))
  _ -> false)

(define spread
  [] _ _ -> true
  [F | Fs] Table Callers -> (spread Fs Table Callers) where (lookup Table F false)
  [F | Fs] Table Callers -> (let _ (put-row Table F true)
                              (spread (append (lookup Callers F []) Fs) Table Callers)))

(define collects?
  F -> (lookup (value *collects*) F false))

(define taken-addresses
  [address F _] -> [F]
  [X | Xs] -> (append (taken-addresses X) (taken-addresses Xs))
  _ -> [])

\\ A function called from outside, by C, by what the JIT writes or by nothing, gets what its names say.
(define from-outside
  F -> skip where (= (lookup (value *definitions*) F []) [])
  F -> (let Row (declared-row F)
            Ws (map (/. R (outside-word (hd R))) (hd Row))
         (context-of F Ws (start-state))))

(define outside-word
  none -> (number-word any)
  state -> (kind-word any state)
  [record T] -> (kind-word nonzero [record T])
  slots -> (kind-word any slots)
  Name -> (kind-word any (named Name)))

\\ Reports

(define flag
  What -> (if (element? What (value *reports*)) skip (set *reports* [What | (value *reports*)])))

(define flag-if
  true What -> (flag What)
  false _ -> skip)

(define report-row
  C -> (let Key (context.key C)
         (if (moved-argument? (nth 2 Key)) []
             (map (/. What [(hd Key) What (from-text (context.callers C))]) (context.reports C)))))

(define from-text
  [C | _] -> (make-string " (from ~A)" (hd (context.key C)))
  _ -> "")

(define all-contexts
  -> (mapcan (/. F (shen.dict-values (contexts F))) (shen.dict-keys (value *contexts*))))

(define distinct
  [] Done -> (reverse Done)
  [[F What From] | Rows] Done -> (distinct Rows (if (known-report? F What Done) Done [[F What From] | Done])))

(define known-report?
  F What [[F What _] | _] -> true
  F What [_ | Rows] -> (known-report? F What Rows)
  _ _ _ -> false)

(define check-target
  [Target Sources Prepared] ->
    (let Ds (nth 2 (hd Prepared))
         _ (each (/. T (set T (new-table)))
                 [*names* *functions* *definitions* *small* *bodies* *contexts* *sites*])
         _ (each (/. X (set X [])) [*records* *waiting* *reports*])
         _ (set *context* none)
         _ (read-names Sources)
         _ (each (function function-row) (nth 2 Prepared))
         _ (each (/. D (put-row (value *definitions*) (hd D) [(nth 2 D) (nth 3 D)])) Ds)
         _ (each (/. D (put-row (value *sites*) (hd D) (nth 4 D))) (nth 2 Prepared))
         _ (reaching Ds)
         _ (each (function from-outside) [(intern "main") | (taken-addresses Ds)])
         _ (settle)
         _ (each (/. D (never-called (hd D))) (reverse Ds))
         Contexts (all-contexts)
         Rows (distinct (mapcan (function report-row) Contexts) [])
         _ (each (/. Row (output "~A: ~A ~A~A~%" (site (hd Row)) (hd Row) (nth 2 Row) (nth 3 Row))) Rows)
         _ (output "~A: ~A functions, ~A contexts, ~A reports~%"
                   Target (length Ds) (length Contexts) (length Rows))
      (= Rows [])))

(define never-called
  F -> (if (= (lookup (value *contexts*) F none) none) (do (from-outside F) (settle)) skip))

(define site
  F -> (place (lookup (value *sites*) (if (cons? F) (hd F) F) [])))

(define place
  [Path _ From | _] -> (make-string "~A:~A" Path (+ 1 (newlines From (read-file-as-bytelist Path) 0)))
    where (number? From)
  [Path | _] -> Path
  _ -> "?")

(define newlines
  0 _ N -> N
  I [10 | Bs] N -> (newlines (- I 1) Bs (+ N 1))
  I [_ | Bs] N -> (newlines (- I 1) Bs N))

(define main
  Row -> (do (set *ids* 1) (check-target Row))))
