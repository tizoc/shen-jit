(shen.x.namespace shen0
  (use shen-jit)
  (externals [sys.layout vm-memory words define-table layout layout.consume offset-of size-of words-of slice span subview])
  (export prepare-layout)

\\ Layout wrappers join the injected library. The rewritten application
\\ stays public, even when its declarations supplied the wrapper names.
(define prepare-layout
  Source Modules ->
    (let Templates (map (function layout-template) (library [["memory" "sys.layout"]]))
      (layout-prepare (layout-order (reverse Source) [] []) Templates [] [] [] (element? vm-memory Modules)))
    where (element? layout Modules)
  Source _ -> [[] Source])

\\ Packed byte layouts. Widths are positive byte counts or earlier
\\ layouts. No alignment, implicit padding or choice of byte order.
\\ A word layout appends its word count to [Name RelativeOffset ByteCount Children].
(define layout-lookup
  Key Table -> (let Row (assoc Key Table)
                 (if (= Row []) (error "unknown layout or field ~S" Key) Row)))

(define layout-width
  N _ -> [N []] where (and (shen-jit.fixnum? N) (> N 0) (<= N 1048576))
  T Types -> (tl (tl (layout-lookup T Types))) where (name? T)
  W _ -> (error "invalid layout width ~S" W))

(define layout-fields
  [] _ At Fields -> [At Fields]
  [[Key Width] | Rest] Types At Fields ->
    (let Info (layout-width Width Types)
         End (+ At (hd Info))
      (if (> End 1048576)
          (error "layout exceeds 1 MiB")
          (layout-fields Rest Types End [[Key At | Info] | Fields])))
    where (and (name? Key) (= (assoc Key Fields) []))
  _ _ _ _ -> (error "expected distinct named layout fields"))

(define layout-declare
  [Name | Fields] Types -> [Name 0 | (layout-fields Fields Types 0 [])]
    where (and (name? Name) (cons? Fields) (= [] (assoc Name Types)))
  _ _ -> (error "expected a fresh layout name and at least one field"))

(define layout-resolve
  [Key | Path] Rows Base ->
    (let Field (layout-lookup Key Rows)
         At (+ Base (nth 2 Field))
      (if (= Path []) [At (nth 3 Field)] (layout-resolve Path (nth 4 Field) At))))

\\ Resolve only explicit queries, including literal pattern positions.
(define layout-words
  [_ _ _ _ N] -> N
  [Name | _] -> (error "words-of requires a word layout, got ~A" Name))

(define layout-expand
  [words-of Name] Types -> (layout-words (layout-lookup Name Types))
  [size-of Name | Path] Types -> (nth 2 (layout-resolve [Name | Path] Types 0))
  [offset-of Name Key | Path] Types -> (hd (layout-resolve [Name Key | Path] Types 0))
  [Op | _] _ -> (error "invalid layout query ~A" Op) where (element? Op [size-of words-of offset-of])
  [Kind F | _] _ -> (error "reserved layout query ~A" F)
    where (and (element? Kind [define define-table]) (element? F [size-of words-of offset-of]))
  E Types -> (map (/. X (layout-expand X Types)) E) where (cons? E)
  E _ -> E)

\\ Substitute only a public callback name into a compiler-owned body.
\\ The function name is separate, even if it matches a template symbol.
(define layout-wrapper
  [Name Kind Use] Templates ->
    (let Key (member layout Kind)
         Body (tl (layout-lookup Key Templates))
      [define Name | (subst Use layout.consume Body)])
    where (and (name? Name) (name? Use)
               (not (element? Name [size-of words-of offset-of])) (element? Kind [slice span]))
  _ _ -> (error "expected (subview name slice|span callback)"))

(define layout-template
  [_ [define Name | Body]] -> [Name | Body])

(define word-row
  [K I _] -> [K (* 8 I) 8 []])

(define word-layout
  T [[words N] | Rev] Types ->
    [T 0 (* 8 N) (map (function word-row) Rev) N]
    where (and (cons? Rev) (= (assoc T Types) []))
  T _ _ -> (error "expected a fresh word layout and at least one field in ~A" T))

\\ Word handle signatures can refer to layouts in later modules.
\\ Keep the order of the executable declarations unchanged.
(define layout-order
  [] Types Code -> (append Types Code)
  [[Site [layout T words | Row]] | More] Types Code ->
    (layout-order More [[Site [layout T words | Row]] | Types] Code)
  [Form | More] Types Code -> (layout-order More Types [Form | Code]))

(define layout-prepare
  [] _ _ Helpers Forms _ -> [(reverse Helpers) (reverse Forms)]
  [[Site [layout T words | _]] | _] _ _ _ _ false ->
    (error "~S: word layout ~A requires vm-memory" (site Site) T)
  [[Site [layout T words | Fields]] | Rest] Templates Types Helpers Forms Memory ->
    (let Rev (reverse Fields)
         Row (trap-error (word-layout T Rev Types)
               (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (layout-prepare Rest Templates [Row | Types] Helpers
                      [[Site [sys.layout T | (tl Rev)]] | Forms] Memory))
  [[Site [layout | Args]] | Rest] Templates Types Helpers Forms Memory ->
    (let T (trap-error (layout-declare Args Types)
             (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (layout-prepare Rest Templates [T | Types] Helpers Forms Memory))
  [[Site [subview | Args]] | Rest] Templates Types Helpers Forms Memory ->
    (let F (trap-error (layout-wrapper Args Templates)
             (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (layout-prepare Rest Templates Types [[Site F] | Helpers] Forms Memory))
  [[Site Form] | Rest] Templates Types Helpers Forms Memory ->
    (let F (trap-error (layout-expand Form Types)
             (/. E (error "~S: ~A" (site Site) (error-to-string E))))
      (layout-prepare Rest Templates Types Helpers [[Site F] | Forms] Memory))))
