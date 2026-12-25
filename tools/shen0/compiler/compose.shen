(shen.x.namespace shen0
  (use shen-jit)
  (use shen0.expansion => macros)
  (externals [layout words handle usize jump-table bit-and bit-or bit-xor closed constant cycle enum err hex into let-constant let-ok linux macos windows missing pre.discard
              pre.failure pre.ok? pre.program pre.sequence-into pre.success put-byte shen.x.namespace shen0.machine skip source
              stack-bytes wrap* wrap+])
  (export shared-build basename read-source read-input hex-value resolve-source source-profile word-field)

\\ Collect the original definitions before managed expansion or evaluation.
\\ Box the reader tree to keep occurrences from walking byte tails.
\\ Printed sites are [path form-number start-byte end-byte]. The old seed lacks
\\ source positions, so keep the form number and leave its byte range empty.
(define locate
  _ _ [] _ _ -> []
  Path N [Form | Rest] [Node | Nodes] File ->
    (let Reader (:source-tree node <- Node file <- File)
      [[(append [Path N | (range Node (source-file.size File))] [Reader]) Form]
       | (locate Path (+ N 1) Rest Nodes File)])
  Path N [Form | Rest] [] File ->
    [[[Path N [] []] Form] | (locate Path (+ N 1) Rest [] File)])

(define read-source
  Path -> (read-forms Path false))

(define service-source
  Path -> (read-forms Path true))

\\ Keep the original child nodes and byte offsets when opening a shared
\\ encoder or writer. Application forms never take this path.
(define from-reader
  Path true [[shen.x.namespace shen0.machine | Forms]] [[_ _ _ _ | Nodes]] File ->
    (locate Path 1 Forms Nodes File)
  Path true [[shen.x.namespace shen0.machine | Forms]] [] File ->
    (locate Path 1 Forms [] File)
  Path _ Forms Nodes File -> (locate Path 1 Forms Nodes File))

(define read-forms
  Path Service ->
    (let Bytes (read-file-as-bytelist Path)
         Read (shen.x.source-positions.read-with-positions Bytes)
      (from-reader Path Service (hd Read) (nth 2 Read)
                   (:source-file size <- (length Bytes) bytes <- Bytes starts <- [])))
    where (trap-error (do (shen-jit.function shen.x.source-positions.read-with-positions) true)
                      (/. E false))
  Path Service ->
    (let Forms (read-from-string-unprocessed (read-file-as-string Path))
      (from-reader Path Service Forms [] 0)))

\\ Use only selected kernel expanders, never the ambient macro list.
\\ Ordinary definitions retain their original forms and reader trees.
(define associative?
  Op -> (element? Op [do bit-and bit-or bit-xor + * wrap+ wrap*]))

(define poly?
  [stack-bytes _ _] -> true
  [Op | _] -> true where (element? Op [jump-table cases cond and or into hex let-constant let-ok])
  [let X _ _] -> true where (= X (intern "_"))
  [let | Args] -> true where (not (= (length Args) 3))
  [Op | Args] -> true where (and (associative? Op) (not (= (length Args) 2)))
  E -> (poly-any? E) where (cons? E)
  _ -> false)

(define poly-any?
  [] -> false
  [E | Rest] -> (or (poly? E) (poly-any? Rest)))

\\ Carry each operand with its reader node through the kernel rewrite.
\\ Rebuild the parallel tree so later normalization and specialization
\\ can still distinguish identical expressions at different locations.
(define join-syntax
  Args [Start End | _] -> [(map (function hd) Args) [Start End | (map (/. A (nth 2 A)) Args)]]
  Args [] -> [(map (function hd) Args) []])

\\ A bracket literal arrives as a cons spine. Consume it here, before
\\ typechecking, leaving ordinary checked stores in source order.
(define syntax-child
  _ [] -> []
  I Node -> (nth (+ 2 I) Node))

(define literal-stores
  [] _ _ N N Body _ -> Body
  [cons V More] Node X I N Body Site ->
    (let At (syntax-child 2 Node)
         Store (join-syntax [[put-byte At] [X At] [I At] [V At]] At)
         Rest (literal-stores More (syntax-child 3 Node) X (+ I 1) N Body Site)
      (join-syntax [[do At] Store Rest] At))
    where (< I N)
  _ _ _ _ N _ Site -> (error "~S: expected a fixed literal of ~A bytes" Site N))

(define init-let
  Op [X At] [[stack-bytes N Items] Node] Body Site ->
    (let Name (if (= (occurrences X Items) 0) X (fresh-parameter [X Items (hd Body)]))
         Scope (if (= Name X) Body (join-syntax [Op [X At] [Name At] Body] Node))
         Buffer (join-syntax [[stack-bytes At] [N (syntax-child 2 Node)]] Node)
         Stores (literal-stores Items (syntax-child 3 Node) Name 0 N Scope (at-node Site Node))
      (join-syntax [Op [Name At] Buffer Stores] Node))
    where (and (shen-jit.fixnum? N) (<= 0 N) (<= N 256))
  _ _ [[stack-bytes _ _] Node] _ Site ->
    (error "~S: stack-bytes requires a literal size in 0..256" (at-node Site Node))
  Op X V Body _ -> (join-syntax [Op X V Body] (nth 2 V)))

\\ A successful payload is a local of its own. A failure is wrapped
\\ again, since the two results can differ in their success type.
(define ok-let
  [X At] V Body ->
    (let R (fresh-parameter [X (hd V) (hd Body)])
         Part (/. Op (join-syntax [[Op At] [R At]] At))
         Yes (if (= X (intern "_"))
                 Body
                 (join-syntax [[let At] [X At] (Part pre.success) Body] (nth 2 V)))
         No (join-syntax [[err At] (Part pre.failure)] (nth 2 V))
         Test (join-syntax [[if At] (Part pre.ok?) Yes No] (nth 2 V))
      (join-syntax [[let At] [R At] V Test] (nth 2 V))))

\\ An ignored binding sequences its initializer without adding a name,
\\ a stack slot or a new lifetime to the environment. Unlike do, it
\\ may drop a boolean or a result.
(define nested
  [let X V Y W | More] Op Site -> (nested [let X V [let Y W | More]] Op Site)
  [let-ok X V Y W | More] Op Site -> (nested [let-ok X V [let-ok Y W | More]] Op Site)
  [let-ok [X At] V Body] Op Site ->
    (ok-let [X At] V (nested Body Op Site))
    where (or (variable? X) (= X (intern "_")))
  [let-ok [_ At] _ _] _ Site -> (error "~S: expected a variable in let-ok" (at-node Site At))
  [let [X At] V Body] Op Site ->
    (join-syntax [[pre.discard At] V (nested Body Op Site)] (nth 2 V))
    where (= X (intern "_"))
  [let [X At] V Body] Op Site ->
    (init-let Op [X At] V (nested Body Op Site) Site)
    where (variable? X)
  [let [_ At] _ _] _ Site -> (error "~S: expected a variable in let" (at-node Site At))
  [F A B C | Rest] Op Site -> (nested [F A [F B C | Rest]] Op Site) where (or (associative? F) (element? F [and or]))
  [F A Body] [F At Node] Site ->
    (join-syntax [[F At] A (nested Body [F At Node] Site)]
                 (if (= F do) (nth 2 A) Node))
  [if P V Rest] Op Site ->
    (join-syntax [Op P V (nested Rest Op Site)] (nth 2 P))
  [and P Q] [if At] Site ->
    (join-syntax [[if At] P (nested Q [if At] Site) [false At]] (nth 2 P))
  [or P Q] [if At] Site ->
    (join-syntax [[if At] P [true At] (nested Q [if At] Site)] (nth 2 P))
  [E Node] _ _ -> [E Node])

\\ cond is a kernel special form. Feed its pairs to the same cases
\\ expander. Require a final true so it cannot introduce simple-error
\\ or silently discard an unchecked suffix after an earlier true.
\\ A row is syntax, not an application. Check its shape before
\\ expanding either operand, even if it starts with a macro name.
(define cond-pairs
  [] _ _ -> []
  [[P V] | Rest] [[_ _ Test Body] | Ns] Site ->
    [(syntax-tree P Test Site) (syntax-tree V Body Site) | (cond-pairs Rest Ns Site)]
  [[P V] | Rest] [] Site ->
    [(syntax-tree P [] Site) (syntax-tree V [] Site) | (cond-pairs Rest [] Site)]
  _ Nodes Site -> (error "~S: expected (test value) in cond"
                         (at-node Site (if (= Nodes []) [] (hd Nodes)))))

(define cases-args
  [[true _] V] _ _ -> [true V]
  [[true At] _ | _] _ Site -> (error "~S: true must be the final case" (at-node Site At))
  [P V | Rest] Node Site -> [P V | (cases-args Rest Node Site)]
  _ Node Site -> (error "~S: expected test/value pairs ending in true and a fallback" (at-node Site Node)))

\\ Up to one exact u32 half. The surrounding operation supplies the type.
(define hex-digit
  C -> (- C 48) where (and (>= C 48) (<= C 57))
  C -> (- C 55) where (and (>= C 65) (<= C 70))
  C -> (- C 87) where (and (>= C 97) (<= C 102))
  _ -> (error "invalid hexadecimal digit"))

(define hex-digits
  [] N -> N
  [C | Rest] N -> (hex-digits Rest (+ (* N 16) (hex-digit (string->n C)))))

(define hex-value
  S -> (hex-digits (explode S) 0)
    where (and (string? S) (> (shen-jit.bytes-length S) 0) (<= (shen-jit.bytes-length S) 8))
  _ -> (error "expected one to eight hexadecimal digits"))

\\ Substitute before expanding a literal-dependent form such as an
\\ initialized stack buffer. The first shadowing binder ends the scope
\\ after its initializer, even in a polyadic let.
(define replace-constant
  X N X -> N
  X N [jump-table V | Rows] ->
    [jump-table (replace-constant X N V) | (constant-arms X N Rows)]
  X N [Op | Args] -> [Op | (constant-bindings X N Args)]
    where (element? Op [let let-constant let-ok])
  X N E -> (map (/. A (replace-constant X N A)) E) where (cons? E)
  _ _ E -> E)

(define constant-arms
  X N [X A E where G | Rest] -> [X A E where G | (constant-arms X N Rest)]
  X N [Y A E where G | Rest] ->
    [Y A (replace-constant X N E) where (replace-constant X N G) | (constant-arms X N Rest)]
  X N [K A E | Rest] ->
    [(replace-constant X N K) A (replace-constant X N E) | (constant-arms X N Rest)]
  _ _ Rows -> Rows)

(define constant-bindings
  X N [X V | Rest] -> [X (replace-constant X N V) | Rest]
  X N [Y V | Rest] -> [Y (replace-constant X N V) | (constant-bindings X N Rest)]
  X N [Body] -> [(replace-constant X N Body)]
  _ _ [] -> [])

(define left-fold
  Op At Node A [B] -> (join-syntax [[Op At] A B] Node)
  Op At Node A [B | Rest] ->
    (left-fold Op At Node (join-syntax [[Op At] A B] Node) Rest))

(define syntax
  [[hex _] [S _]] Node Site ->
    (trap-error [(hex-value S) Node]
      (/. E (error "~S: ~A" (at-node Site Node) (error-to-string E))))
  [[hex _] | _] Node Site ->
    (error "~S: expected (hex Digits)" (at-node Site Node))
  [[into At] Out [[map F In] Map]] Node _ ->
    (join-syntax [[into At] Out [F (syntax-child 2 Map)] [In (syntax-child 3 Map)]] Node)
  [[into At] Out [[F In] Call]] Node _ ->
    (let Target (join-syntax [[fn At] [F (syntax-child 1 Call)]] Call)
      (join-syntax [[pre.sequence-into At] Out Target [In (syntax-child 2 Call)]] Node))
    where (name? F)
  [[into _] | _] Node Site ->
    (error "~S: expected (into Output (map (fn callback) Input)) or (into Output (function Input))"
           (at-node Site Node))
  [[cases At] | Args] Node Site ->
    (nested (shen.process-cases [cases | (cases-args Args Node Site)]) [if At] Site)
  [[Op At] A B | Rest] _ Site ->
    (nested [Op A B | Rest] [if At] Site)
    where (element? Op [and or])
  [[Op _] | _] Node Site -> (error "~S: expected at least two operands in ~A" (at-node Site Node) Op)
    where (element? Op [and or])
  [[let At] [X Pos] V Body] _ Site ->
    (nested [let [X Pos] V Body] [let At] Site)
    where (= X (intern "_"))
  [[let At] X [[stack-bytes N Items] Node] Body] _ Site ->
    (nested [let X [[stack-bytes N Items] Node] Body] [let At] Site)
  [[let At] | Args] _ Site ->
    (nested [let | Args] [let At] Site)
    where (and (> (length Args) 3) (= (shen-jit.bit-and (length Args) 1) 1))
  [[let _] | Args] Node Site ->
    (error "~S: expected binding pairs and a body in let" (at-node Site Node))
    where (not (= (length Args) 3))
  [[let-ok At] | Args] _ Site ->
    (nested [let-ok | Args] [let-ok At] Site)
    where (and (>= (length Args) 3) (= (shen-jit.bit-and (length Args) 1) 1))
  [[let-ok _] | _] Node Site ->
    (error "~S: expected binding pairs and a body in let-ok" (at-node Site Node))
  [[Op At] A B C | Rest] Node _ ->
    (left-fold Op At Node A [B C | Rest])
    where (element? Op [+ *])
  [[Op At] A B C | Rest] Node Site ->
    (nested [Op A B C | Rest] [Op At Node] Site)
    where (associative? Op)
  [[do _] | Args] Node Site ->
    (error "~S: expected at least two actions in do" (at-node Site Node))
    where (< (length Args) 2)
  [[Op _] | Args] Node Site ->
    (error "~S: expected at least two operands in ~A" (at-node Site Node) Op)
    where (and (associative? Op) (< (length Args) 2))
  Args Node _ -> (join-syntax Args Node))

(define syntax-children
  [] _ _ -> []
  [E | Rest] [N | Ns] Site -> [(syntax-tree E N Site) | (syntax-children Rest Ns Site)]
  [E | Rest] [] Site -> [(syntax-tree E [] Site) | (syntax-children Rest [] Site)])

\\ Evaluate the selector once. Use a fresh name, since a guarded
\\ clause may bind a name that is also visible in following clauses.
(define jump-arms
  _ [_ _ E] -> E
  V [X _ E where G | Rest] ->
    [if (subst V X (table-test G)) [let X V E] (jump-arms V Rest)]
  V [K _ E | Rest] -> [if [= V K] E (jump-arms V Rest)])

(define syntax-tree
  [jump-table Selector | Rows] Node Site ->
    (let Plan (trap-error (table-groups [] Rows)
                          (/. E (error "~S: ~A" (at-node Site Node) (error-to-string E))))
         X (fresh-parameter [Selector | Rows])
         Value (syntax-tree Selector (syntax-child 2 Node) Site)
         Arms (syntax-tree (jump-arms X Rows) [] Site)
         Inner (join-syntax [[jump-table Node] [X Node] [Plan []] Arms] Node)
      (join-syntax [[let Node] [X Node] Value Inner] Node))
  [let-constant X V Body] Node Site ->
    (let N (hd (syntax-tree V (syntax-child 3 Node) Site))
      (if (and (variable? X) (shen-jit.fixnum? N))
          (syntax-tree (replace-constant X N Body) (syntax-child 4 Node) Site)
          (error "~S: expected a variable and an integer literal" (at-node Site Node))))
  [let-constant | _] Node Site ->
    (error "~S: expected (let-constant Name Literal Body)" (at-node Site Node))
  [cond | Rows] [Start End At | Nodes] Site ->
    (syntax [[cases At] | (cond-pairs Rows Nodes Site)] [Start End] Site)
  [cond | Rows] [] Site -> (syntax [[cases []] | (cond-pairs Rows [] Site)] [] Site)
  E Node Site -> (syntax (syntax-children E (if (= Node []) [] (tl (tl Node))) Site) Node Site)
    where (cons? E)
  E Node _ -> [E Node])

(define syntax-site
  [Path N A B Reader] Form ->
    (let Pair (syntax-tree Form (source-tree.node Reader) [Path N A B Reader])
         Copy (:source-tree node <- (nth 2 Pair) file <- (source-tree.file Reader))
      [[Path N A B Copy] (hd Pair)])
  Site Form -> [Site (hd (syntax-tree Form [] Site))])

\\ --program reads a data manifest, never a hosted module.
\\ (pre.program app)                         ordered source roots
\\ (linux input)                             optional program-wide header
\\ (source app "app.shen0" parse print)       ordered dependencies
\\ (source parse "lib/parse.shen0" bytes)
\\ (source print "lib/print.shen0" bytes)
\\ (source bytes "lib/bytes.shen0")
\\ Rows can appear in any order. Only selected files are read. All
\\ definitions share the ordinary native namespace and main entry.

\\ Linux service rows and source rows both keep dependencies in column
\\ three. Visit them before their client. Done is in reverse output order.
(define order
  [] _ _ Done _ -> Done
  [M | More] Rows Path Done Root ->
    (order More Rows Path Done Root) where (element? M Done)
  [M | More] Rows Path Done Root ->
    (let Row (assoc M Rows)
      (cases (element? M Path) (graph-error Root Rows Path M cycle)
             (= Row []) (graph-error Root Rows Path M missing)
             true (let Seen (order (nth 3 Row) Rows [M | Path] Done Root)
                    (order More Rows Path [M | Seen] Root)))))

(define graph-error
  [] _ Path M cycle -> (error "Linux service cycle ~S" (reverse [M | Path]))
  [] _ _ M missing -> (error "unknown Linux service ~A" M)
  Root Rows Path M Kind ->
    (let Site (if (= Path []) Root (nth 4 (assoc (hd Path) Rows)))
         Chain (reverse [M | Path])
      (if (= Kind cycle)
          (error "~S: source cycle ~S" (site Site) Chain)
          (error "~S: unknown source ~S in ~S" (site Site) M Chain))))

\\ One spelling per relative path. Reject empty, dot and parent
\\ components. Paths are lexical, with no filesystem search.
(define relative?
  [] Part -> (not (element? Part [[] ["."] ["." "."]]))
  ["/" | More] Part -> (and (relative? [] Part) (relative? More []))
  [C | More] Part -> (and (not (= (string->n C) 0)) (relative? More [C | Part])))

(define unit-names
  [] _ -> true
  [M | More] Site -> (unit-names More Site) where (name? M)
  [M | _] Site -> (error "~S: invalid source name ~S" (site Site) M))

(define units
  [] Rows _ -> Rows
  [[Site [source M File | Deps]] | More] Rows Files ->
    (let _ (unit-names [M | Deps] Site)
         _ (if (and (string? File) (relative? (explode File) []))
               skip
               (error "~S: expected a relative source path, got ~S" (site Site) File))
         Old (assoc M Rows)
         Other (assoc File Files)
      (cases (cons? Old) (error "~S: duplicate source ~A, first declared at ~S"
                                (site Site) M (site (nth 4 Old)))
             (cons? Other) (error "~S: duplicate path ~S, first declared at ~S"
                                  (site Site) File (site (nth 2 Other)))
             true (units More [[M File Deps Site] | Rows] [[File Site] | Files])))
  [[Site _] | _] _ _ -> (error "~S: expected (source name file dependencies ...)" (site Site)))

\\ Source units cannot add services or change the manifest's header.
(define fragment
  [Site [Tag | _]] -> (error "~S: ~A belongs in the program manifest" (site Site) Tag)
    where (element? Tag [pre.program source linux macos windows closed])
  Pair -> Pair)

(define read-unit
  Dir [M File _ Site] ->
    (let Path (cn Dir File)
         Forms (trap-error (read-source Path)
                 (/. E (error "~S: reading ~A from ~A: ~A" (site Site) M Path (error-to-string E))))
      (map (function fragment) Forms)))

(define compose
  Dir [[Site [pre.program | Roots]] | Rest] ->
    (let _ (unit-names Roots Site)
         Header (program-header Rest)
         Rows (units (source-header (if (= Header []) Rest (tl Rest))) [] [])
         Order (reverse (order Roots Rows [] [] Site))
      (append Header (mapcan (/. M (read-unit Dir (assoc M Rows))) Order)))
    where (cons? Roots)
  _ _ -> (error "expected (pre.program root ...) with at least one source root"))

(define program-header
  [[Site [windows | Modules]] | _] -> [[Site [windows | Modules]]]
  [[Site [macos | Modules]] | _] -> [[Site [macos | Modules]]]
  [[Site [linux | Modules]] | _] -> [[Site [linux | Modules]]]
  _ -> [])

\\ Resolve program-wide names after selecting the source units. Keep
\\ reader trees intact: replacing an atom never changes its position.
(define named?
  X -> (and (symbol? X) (not (= (str X) "")) (= (pos (str X) 0) "#")))

(define declaration-name
  X -> (str X) where (and (name? X) (not (named? X)))
  X -> (error "invalid constant name ~S" X))

(define named-number
  [hex S] -> (hex-value S)
  N -> N where (shen-jit.fixnum? N)
  N -> (error "expected an exact integer constant, got ~S" N))

(define add-name
  Name N Names ->
    (let Key (intern (cn "#" Name))
      (if (cons? (assoc Key Names))
          (error "duplicate constant ~A" Key)
          [[Key N] | Names])))

(define enumerator
  [X N] _ -> [X (named-number N)]
  X Previous -> [X (+ Previous 1)])

(define enum-names
  _ [] _ _ Names -> Names
  Prefix [Member | More] Previous Values Names ->
    (let Pair (enumerator Member Previous)
         X (hd Pair)
         S (if (boolean? X) (str X) (declaration-name X))
         N (nth 2 Pair)
         New (add-name (cn Prefix S) N Names)
      (if (element? N Values)
          (error "duplicate enum value ~A for ~A~A" N Prefix S)
          (enum-names Prefix More N [N | Values] New))))

(define declare-names
  [constant X V] Names -> (add-name (declaration-name X) (named-number V) Names)
  [enum X Member | More] Names ->
    (let Prefix (cn (declaration-name X) ".")
      (enum-names Prefix [Member | More] -1 [] Names))
  Form _ -> (error "invalid constant or enum declaration ~S" Form))

(define resolve-name
  X Names Site Form ->
    (let Pair (assoc X Names)
      (if (cons? Pair)
          (nth 2 Pair)
          (error "~S: undeclared constant ~A" (name-site Site Form X) X))))

(define name-site
  [P N A B Reader] Form X ->
    (at-node [P N A B Reader] (find-node X Form (source-tree.node Reader)))
  Site _ _ -> (site Site))

(define expand-names
  Tree Names Site Form ->
    (let X (expand-names (hd Tree) Names Site Form)
         Xs (expand-names (tl Tree) Names Site Form)
      (if (and (shen-jit.same? X (hd Tree)) (shen-jit.same? Xs (tl Tree)))
          Tree
          [X | Xs]))
    where (cons? Tree)
  X Names Site Form -> (resolve-name X Names Site Form) where (named? X)
  X _ _ _ -> X)

(define named-form
  Names [Site Form] -> [Site (expand-names Form Names Site Form)])

\\ Normalize the word indices once. Packed byte layouts and machine
\\ accessors then use the same offsets as the named integer literals.
(define word-field
  [K : [handle T]] I -> [K I [handle T]]
  [K N : [handle T]] _ -> [K (named-number N) [handle T]]
  Field I -> (append (enumerator Field (- I 1)) [usize]))

(define word-indices
  [] I -> [[words I]]
  [words] I -> [[words I]]
  [Field | Rest] I ->
    (let Row (word-field Field I)
         K (hd Row)
         J (nth 2 Row)
      (cases (or (not (name? K)) (= K words)) (error "invalid word field ~S" Field)
             (< J I) (error "overlapping word field ~A" K)
             (>= J 131072) (error "layout exceeds 1 MiB")
             true [Row | (word-indices Rest (+ J 1))])))

(define declare-words
  T Fields Names ->
    (let Rows (word-indices Fields 0)
         New (declare-names [enum T | (map (/. R [(hd R) (nth 2 R)]) Rows)] Names)
      [New [layout T words | Rows]]))

(define declarations
  [] Names _ Forms -> (map (named-form Names) (reverse Forms))
  [[Site [layout T words | Fields]] | Rest] Names Enums Forms ->
    (let Pair (trap-error (declare-words T Fields Names)
                          (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (declarations Rest (hd Pair) Enums [[Site (nth 2 Pair)] | Forms]))
  [[Site [enum X | _]] | _] _ Enums _ ->
    (error "~S: duplicate enum ~A" (site Site) X) where (element? X Enums)
  [[Site [Op | Args]] | Rest] Names Enums Forms ->
    (let New (trap-error (declare-names [Op | Args] Names)
                         (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (declarations Rest New (if (= Op enum) [(hd Args) | Enums] Enums) Forms))
    where (element? Op [constant enum])
  [Pair | Rest] Names Enums Forms -> (declarations Rest Names Enums [Pair | Forms]))

(define resolve-source
  Forms -> (modules.resolve (macros.expand-all (source-header Forms))))

(define source-profile
  Forms -> (declarations (resolve-source Forms) [] [] []))

(define read-input
  Path false -> (read-source Path)
  Path true -> (compose (directory (reverse (explode Path))) (read-source Path))))

(shen.x.namespace shen0.machine
  (use shen0 => core)

\\ Only the host's shared writers and encoders use these qualified forms.
\\ Guest code always goes through syntax, including service definitions.
(defmacro constant-form
  [hex S] -> (core.hex-value S)
  [let-constant X N Body] -> [let X N Body]))
