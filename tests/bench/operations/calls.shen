\\ Calls to C, and memory that C or the system gives.

(define ops.strlen-loop
  _ 0 X -> X
  S N _ -> (ops.strlen-loop S (- N 1) (ops.strlen S)))

(define ops.doubled
  S 0 -> S
  S N -> (ops.doubled (cn S S) (- N 1)))

(define ops.copies
  _ _ 0 -> ok
  P Bytes N -> (do (shen-jit.pointer->bytes P 0 Bytes)
                   (ops.copies P Bytes (- N 1))))

(define ops.large
  0 -> ok
  N -> (do (shen-jit.bytes (+ 300000 (* 4096 (shen-jit.bit-and N 63))))
           (ops.large (- N 1))))

(define ops.strings
  Name S N -> (ops.row Name N (/. K (ops.strlen-loop S K 0))))

(let S "0123456789abcdef"
     P (memory.alloc 70000)
  (do (ops.row "call C" 5000000 (/. N (ops.abs-loop N 0)))
      (ops.strings "call C with a string of 0" "" 3000000)
      (ops.strings "call C with a string of 7" "0123456" 3000000)
      (ops.strings "call C with a string of 16" S 3000000)
      (ops.strings "call C with a string of 1,024" (ops.doubled S 6) 300000)
      (ops.strings "call C with a string of 65,536" (ops.doubled S 12) 6000)
      (ops.row "pointer->bytes of 256" 2000000 (/. N (ops.copies P 256 N)))
      (ops.row "pointer->bytes of 65,536" 20000 (/. N (ops.copies P 65536 N)))
      (ops.row "a buffer of 300 to 550 KB" 2000 (/. N (ops.large N)))))
