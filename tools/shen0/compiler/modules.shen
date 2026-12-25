(shen.x.namespace shen0
  (use shen-jit)
  (externals [record borrows requires ensures c-export namespace export import define-table main pre.record pre.bind fn-i32 constant enum
              layout words handle size-of words-of offset-of make base subview ref stack-record arena-record])
  (export modules.resolve modules.nested)

\\ Functions, constants, records and layouts share a visibility rule.
\\ A record owns its accessors, and a word layout also its offsets.
\\ Resolve names before typechecking so the normal call graph sees
\\ direct edges, including references through fn and static callback slots.
(define modules.resolve
  Forms -> (modules.resolve-groups (modules.groups Forms) (/. F F)) where (modules.any? Forms)
  Forms -> Forms)

(define modules.resolve-groups
  Groups Link ->
    (let Names (shen.dict 256)
         Owners (shen.dict 32)
         _ (map (/. G (modules.index G Owners Names)) Groups)
      (mapcan (/. G (modules.open G Owners Names Link)) Groups)))

(define modules.any?
  [] -> false
  [[_ [namespace | _]] | _] -> true
  [_ | More] -> (modules.any? More))

\\ Preserve the positions of nested definitions. A header with no
\\ body instead covers the rest of its file, up to another namespace.
(define modules.nested
  [P N _ _ Reader] Forms ->
    (modules.children P N Forms (source-tree.node Reader) (source-tree.file Reader))
  Site Forms -> (map (/. F [Site F]) Forms))

(define modules.children
  P N Forms [_ _ _ _ | Kids] File -> (locate P N Forms Kids File))

(define modules.groups
  [] -> []
  [[Site [namespace M | Body]] | More] ->
    (let _ (modules.name Site M)
         Block (modules.header (modules.nested Site Body) [] [])
         Pair (if (= (nth 3 Block) [])
                  (modules.file (hd Site) More [])
                  [(nth 3 Block) More])
      [[Site M (hd Block) (nth 2 Block) (hd Pair)] | (modules.groups (nth 2 Pair))])
  [[Site [namespace]] | _] -> (error "~S: expected namespace name" (site Site))
  [[Site Form] | More] ->
    (let Pair (modules.file (hd Site) More [[Site Form]])
      [[Site [] [] [] (hd Pair)] | (modules.groups (nth 2 Pair))]))

(define modules.file
  Path [[Site Form] | More] Acc ->
    (modules.file Path More [[Site Form] | Acc])
    where (and (= Path (hd Site)) (not (and (cons? Form) (= (hd Form) namespace))))
  _ More Acc -> [(reverse Acc) More])

(define modules.name
  _ M -> M where (and (name? M) (not (named? M)))
  Site M -> (error "~S: invalid namespace name ~S" (site Site) M))

(define modules.header
  [[Site [export | Names]] | More] Exports Imports ->
    (let _ (map (/. F (modules.name Site F)) Names)
      (modules.header More (append Names Exports) Imports))
  [[Site [import | Names]] | More] Exports Imports ->
    (modules.header More Exports (append (map (/. F (modules.import Site F)) Names) Imports))
  Forms Exports Imports -> [Exports Imports Forms])

(define modules.import
  Site [N F | More] -> (map (/. X (modules.name Site X)) [N F | More])
  Site N -> [(modules.name Site N)])

(define modules.get
  D F -> (let Pair (shen-jit.dict-find D F) (if (cons? Pair) (tl Pair) [])))

\\ Index every block before resolving any body. A namespace can span
\\ files and mutually recursive imports do not need a load order.
(define modules.index
  [_ [] _ _ _] _ _ -> []
  [_ M Exports _ Forms] Owners Names ->
    (let Old (modules.get Owners M)
         Local (if (= Old []) (shen.dict 16) (hd Old))
         Public (if (= Old []) (shen.dict 8) (nth 2 Old))
         _ (shen.dict-> Owners M [Local Public])
         _ (map (/. F (shen.dict-> Public F true)) Exports)
      (map (/. Pair (modules.add Pair M Names Local Public)) Forms)))

\\ Store each binding under its source spelling and its complete name.
\\ A group export grants access to all generated members together.
(define modules.add
  [Site [Op F | Args]] M Names Local Public ->
    (let _ (modules.name Site F)
         Full (if (and (= F main) (= Op define)) main (member M F))
         Register (/. X Y (modules.register Site M F Public Names Local X Y))
      (modules.bind Op Args F Full Register))
    where (element? Op [define define-table subview constant enum record layout])
  _ _ _ _ _ -> [])

(define modules.register
  Site M F Public Names Local X Y ->
    (if (cons? (modules.get Names Y))
        (error "~S: duplicate definition of ~A" (site Site) Y)
        (do (shen.dict-> Local X Y)
            (shen.dict-> Local [export F] [X | (modules.get Local [export F])])
            (shen.dict-> Names Y [M F Public]))))

(define modules.hash
  X -> (intern (cn "#" (str X))))

(define modules.key
  [K | _] -> K
  K -> K)

(define modules.bind
  constant _ F Full Register -> (Register (modules.hash F) (modules.hash Full))
  enum Fields F Full Register ->
    (do (Register [enum F] [enum Full])
        (map (/. X (Register (modules.hash (member F (modules.key X)))
                             (modules.hash (member Full (modules.key X))))) Fields))
  record Fields F Full Register ->
    (do (Register [record F] [record Full])
        (map (/. X (modules.access (modules.key X) F Full Register)) Fields))
  layout [words | Fields] F Full Register ->
    (do (Register [layout F] [layout Full])
        (Register (member F make) (member Full make))
        (Register (member F base) (member Full base))
        (Register (modules.hash (member F words)) (modules.hash (member Full words)))
        (map (/. X (modules.accessors (modules.key X) F Full Register)) Fields))
  layout _ F Full Register -> (Register [layout F] [layout Full])
  _ _ F Full Register -> (Register F Full))

(define modules.access
  K F Full Register ->
    (let X (member F K) Y (member Full K)
      (do (Register X Y)
          (Register (intern (cn (str X) "->")) (intern (cn (str Y) "->"))))))

(define modules.accessors
  words _ _ _ -> []
  K F Full Register ->
    (let X (member F K) Y (member Full K)
      (do (modules.access K F Full Register)
          (Register (modules.hash X) (modules.hash Y))
          (Register (intern (cn (str X) "-address")) (intern (cn (str Y) "-address"))))))

\\ Each import enables qualified access. Only the requested roots
\\ contribute short names, including all the members registered above.
\\ Keep them in a block-local table so another file cannot inherit them.
(define modules.select
  Site [N | Roots] Owners Local Short ->
    (let Owner (modules.get Owners N)
      (if (= Owner [])
          (error "~S: unknown namespace ~A" (site Site) N)
          (do (map (/. F (modules.expose Site N F Owner Local Short)) Roots)
              N))))

(define modules.expose
  Site N F [Bindings Public] Local Short ->
    (let Keys (modules.get Bindings [export F])
      (cases (= Keys []) (error "~S: unknown import ~A.~A" (site Site) N F)
             (= (modules.get Public F) []) (error "~S: ~A is private to ~A" (site Site) F N)
             true (map (/. X (modules.alias Site X (modules.get Bindings X) Local Short)) Keys))))

(define modules.alias
  Site X Y Local Short ->
    (if (and (= (modules.get Local X) []) (= (modules.get Short X) []))
        (shen.dict-> Short X Y)
        (error "~S: conflicting import ~S" (site Site) X)))

(define modules.open
  [Site M Exports Imports Forms] Owners Names Link ->
    (let Local (if (= M []) [] (hd (modules.get Owners M)))
         Short (shen.dict 16)
         Scope (map (/. I (modules.select Site I Owners Local Short)) Imports)
         _ (map (/. F (if (= (modules.get Local [export F]) [])
                          (error "~S: unknown export ~A" (site Site) F) F)) Exports)
      (map (/. Pair (modules.form Pair M Local Short Scope Names Link)) Forms)))

(define modules.form
  [Site Form] M Local Short Scope Names Link ->
    (let Resolve (/. F (Link (modules.lookup F Site M Local Short Scope Names)))
      [Site (modules.rewrite Form Resolve M)]))

(define modules.lookup
  F Site M Local Short Scope Names ->
    (let Full (if (= M []) [] (modules.get Local F))
         Alias (if (= Full []) (modules.get Short F) Full)
      (if (= Alias [])
          (modules.reference F Site M Scope (modules.get Names F))
          Alias)))

(define modules.reference
  F _ _ _ [] -> F
  F _ M _ [M _ _] -> F
  F Site M Imports [Owner Root Public] ->
    (cases (= (modules.get Public Root) [])
             (error "~S: ~A is private to ~A" (site Site) F Owner)
           (or (= M []) (element? Owner Imports)) F
           true (error "~S: import ~A to use ~A" (site Site) Owner F)))

\\ Only declarations get a prefix unconditionally. In an expression,
\\ field paths and ordinary symbols never inherit the namespace.
(define modules.rewrite
  [c-export Name F] Resolve _ -> [c-export Name (Resolve F)]
  [Op F | Body] Resolve _ -> [Op (Resolve F) | (modules.args Body Resolve)]
    where (element? Op [define define-table])
  [subview F Kind G] Resolve _ -> [subview (Resolve F) Kind (Resolve G)]
  [pre.record O | Fields] Resolve _ ->
    [pre.record O | (map (/. X (modules.field X Resolve)) Fields)]
  [record T | Fields] Resolve M ->
    [record (if (record-name? T) (modules.decl M T) T) | (map (/. X (modules.member X Resolve)) Fields)]
  [layout F words | Fields] Resolve M ->
    [layout (modules.decl M F) words | (map (/. X (modules.member X Resolve)) Fields)]
  [layout F | Fields] Resolve M ->
    [layout (modules.decl M F) | (map (/. X (modules.width X Resolve)) Fields)]
  [Op F | Fields] _ M -> [Op (modules.decl M F) | Fields] where (element? Op [constant enum])
  Form Resolve _ -> (modules.values Form Resolve))

(define modules.member
  [K : [handle T]] Resolve -> [K : (modules.call [handle T] Resolve)]
  [K I : [handle T]] Resolve -> [K I : (modules.call [handle T] Resolve)]
  Field Resolve -> (modules.values Field Resolve))

(define modules.values
  [H | T] Resolve -> [(modules.values H Resolve) | (modules.values T Resolve)]
  X Resolve -> (Resolve X) where (named? X)
  X _ -> X)

(define modules.decl
  [] F -> F
  M F -> (member M F))

(define modules.width
  [K W] Resolve -> [K (Resolve W)] where (named? W)
  [K W] Resolve -> [K (nth 2 (Resolve [layout W]))] where (name? W)
  X _ -> X)

(define modules.field
  [K fn-i32 F] Resolve -> [K fn-i32 (Resolve F)]
  X Resolve -> (modules.values X Resolve))

\\ A bare name in a signature is a mistake if it names a record. Resolve
\\ it for the declaration reader, which says to write a reference.
(define modules.args
  [} { Op | More] Resolve ->
    [} { Op | (modules.contract More Resolve)]
    where (element? Op [borrows requires ensures])
  [T Sep | More] Resolve ->
    [(nth 2 (Resolve [record T])) | (modules.args [Sep | More] Resolve)]
    where (and (name? T) (element? Sep [--> }]) (not (element? T [{ --> }])))
  [] _ -> []
  [X | More] Resolve ->
    [(modules.call X Resolve) | (modules.args More Resolve)])

\\ Only constants in predicates need resolution. Leave a missing closing
\\ brace to the declaration reader, which has the definition's site.
(define modules.contract
  [} | More] Resolve -> (modules.args [} | More] Resolve)
  [X | More] Resolve -> [(modules.values X Resolve) | (modules.contract More Resolve)]
  [] _ -> [])

(define modules.call
  [fn F] Resolve -> [fn (Resolve F)]
  [pre.bind O K F] Resolve -> [pre.bind O K (Resolve F)]
  [handle T] Resolve -> [handle (nth 2 (Resolve [layout T]))] where (name? T)
  [Op T] Resolve -> [Op (nth 2 (Resolve [record T]))]
    where (and (element? Op [ref stack-record]) (name? T))
  [arena-record A T E] Resolve ->
    [arena-record (modules.call A Resolve) (nth 2 (Resolve [record T])) (modules.call E Resolve)]
    where (name? T)
  [Op T | Path] Resolve -> [Op (nth 2 (Resolve [layout T])) | Path]
    where (element? Op [size-of words-of offset-of])
  [type X T] Resolve -> [type (modules.call X Resolve) T] where (element? T (integers))
  [F | Args] Resolve -> [(modules.call F Resolve) | (modules.args Args Resolve)] where (cons? F)
  [F | Args] Resolve -> [(Resolve F) | (modules.args Args Resolve)]
  X Resolve -> (Resolve X) where (named? X)
  X _ -> X))
