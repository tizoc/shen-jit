(shen.x.namespace buffer
  (use shen-jit)
  (export read-view read-only read-make)

\\ The same immutable descriptor, with no conversion back to a writable view.
(define source-address B -> (shen-jit.pointer-address B))
(declare source-address [source --> number])
(define read-only V -> V)
(define read-make B A E -> (make B A E))
(define read-base V -> (view.owner V))
(define read-start V -> (view.start V))
(define read-stop V -> (view.end V))
(declare read-only [view --> read-view])
(declare read-make [source --> [fixnum --> [fixnum --> read-view]]])
(declare read-base [read-view --> source])
(declare read-start [read-view --> fixnum])
(declare read-stop [read-view --> fixnum])
)

\\ Each alias reads exactly the corresponding view field. Keep its position and register
\\ kind tied to the installed reader, just as defstruct does.
(map (/. Pair (shen-jit.struct.record-reader (fst Pair)
                (tl (get (snd Pair) shen-jit.struct.field))
                (tl (get (snd Pair) shen-jit.struct.field-kind))))
     [(@p buffer.read-base buffer.view.owner) (@p buffer.read-start buffer.view.start)
      (@p buffer.read-stop buffer.view.end)])
