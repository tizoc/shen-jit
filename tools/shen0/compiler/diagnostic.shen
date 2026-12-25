(shen.x.namespace shen0
  (import struct defstruct)
  (use shen-jit)
  (export site)

\\ Byte offsets are zero-based, with an exclusive end. Walk the reader
\\ tree only for a failure. Equal subexpressions can have different sites.
(defstruct source-tree node size)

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
    [Path N | (range [From To] (source-tree.size Reader))] where (cons? From)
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
