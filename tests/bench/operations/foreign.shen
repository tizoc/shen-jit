\\ The C functions that calls.shen and isolates.shen call.

(shen-jit.library ops.c ["libc.so.6" "libSystem.dylib" "ucrtbase.dll"])
(define-foreign ops.abs ops.c "abs" (int32) --> int32)
(define-foreign ops.strlen ops.c "strlen" (string) --> int64)

(define ops.abs-loop
  0 X -> X
  N _ -> (ops.abs-loop (- N 1) (ops.abs N)))
