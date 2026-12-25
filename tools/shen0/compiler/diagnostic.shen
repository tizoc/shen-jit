(shen.x.namespace shen0
  (import struct defstruct)
  (use shen-jit)
  (export site)

\\ Byte offsets are zero-based, with an exclusive end. Walk the reader
\\ tree only for a failure. Equal subexpressions can have different sites.
(defstruct source-file size bytes (mutable starts))
(defstruct source-tree node file)

\\ Build the line index only when formatting a trap. Use the bytes the
\\ reader saw, including any skipped comments and carriage returns.
(define line-starts
  [] _ Acc -> (reverse Acc)
  [10 | Rest] I Acc -> (line-starts Rest (+ I 1) [(+ I 1) | Acc])
  [_ | Rest] I Acc -> (line-starts Rest (+ I 1) Acc))

(define line-column
  [Start Next | Rest] Offset Line ->
    (line-column [Next | Rest] Offset (+ Line 1)) where (<= Next Offset)
  [Start | _] Offset Line -> (make-string "~A:~A" Line (+ 1 (- Offset Start))))

\\ A host macro drops child nodes but keeps the range of its invocation.
(define remember-file
  Table [[Path _ _ _ Reader] _] -> (shen.dict-> Table Path (source-tree.file Reader))
  _ _ -> [])

(define trap-file
  _ [_ _ _ _ Reader] -> (source-tree.file Reader)
  Table [Path | _] -> (let Hit (shen-jit.dict-find Table Path) (if (cons? Hit) (tl Hit) []))
  _ [] -> [])

(define trap-location
  [Path _ Offset _ | _] File ->
    (let _ (if (= (source-file.starts File) [])
               (source-file.starts-> File (line-starts (source-file.bytes File) 0 [0]))
               [])
      (make-string "~A:~A" Path (line-column (source-file.starts File) Offset 1)))
    where (and (number? Offset) (not (= File [])))
  [Path N | _] _ -> (make-string "~A (form ~A)" Path N)
  _ _ -> "<generated>")

(define range
  [From To | _] Size -> [(- Size (length From)) (- Size (length To))])

(define site
  [Path N A B | _] -> [Path N A B])

\\ Code that a rewrite generated, such as the arms of a jump table, has
\\ no reader node. An expression inside it is not found.
(define find-node
  E Form Node -> Node where (shen-jit.same? E Form)
  E Form [_ _ | Kids] -> (find-child E Form Kids)
  _ _ [] -> [])

(define find-child
  E [X | Xs] [Node | Ns] ->
    (let Hit (find-node E X Node)
      (if (= Hit []) (find-child E Xs Ns) Hit))
  _ _ _ -> [])

(define at-node
  [Path N _ _ Reader] [From To | _] ->
    [Path N | (range [From To] (source-file.size (source-tree.file Reader)))] where (cons? From)
  Site _ -> (site Site))

\\ Each definition and each specialization gets its own trace. Keep
\\ the active expression on failure and restore its parent on success.
\\ A rewrite records list identity without annotating the hosted syntax.
(defstruct trace
  (mutable expression)
  (mutable rewrites)
  (mutable caller)
  (mutable sites))

(define trace
  -> (:trace expression <- [] rewrites <- [] caller <- [] sites <- []))

(define rewrite
  T Old Work ->
    (let Parent (trace.expression T)
         _ (trace.expression-> T Old)
         New (thaw Work)
         _ (trace.rewrites-> T [[New Old] | (trace.rewrites T)])
         _ (trace.expression-> T Parent)
      New))

(define original
  E [] -> E
  E [[New Old] | Rest] ->
    (if (shen-jit.same? E New) Old (original E Rest)))

(define active
  T -> (original (trace.expression T) (trace.rewrites T)))

(define blame
  [Path N A B Reader] Form T ->
    (at-node [Path N A B Reader] (find-node (active T) Form (source-tree.node Reader)))
    where (cons? (trace.expression T))
  Site _ _ -> (site Site)))
