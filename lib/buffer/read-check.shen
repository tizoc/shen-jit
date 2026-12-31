(shen.x.namespace buffer
  (use shen-jit)
  (export read-check)

(define read-check
  {read-view --> read-view}
  V -> (if (view? V)
           (let B (read-base V)
             (if (and (shen-jit.pointer? B) (= (source-address B) 0))
                 (error "buffer: storage is closed")
                 (if (fx<= (read-stop V) (source-length B))
                     V
                     (error "buffer: backing storage is shorter than the view"))))
           (error "buffer: ~S is not a view" V)))
)
