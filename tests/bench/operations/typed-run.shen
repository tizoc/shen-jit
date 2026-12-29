\\ Runs the loops of typed.shen, each K times over N operations.

(define ops.repeat
  0 _ X -> X
  K F _ -> (ops.repeat (- K 1) F (F K)))

(define ops.loop
  Name K N F -> (let _ (ops.repeat 2 F 0)
                     Start (get-time unix)
                     X (ops.repeat K F 0)
                     Seconds (- (get-time unix) Start)
                  (output "row|~A|~A|~A~%" Name (/ (* 1000000000 Seconds) (* K N)) X)))

(define ops.halves
  0 -> []
  N -> [(+ N 0.5) | (ops.halves (- N 1))])

(define ops.main
  -> (let A (shen-jit.bytes 65536)
          B (shen-jit.bytes 65536)
          V (buffer.wrap (shen-jit.bytes 65536))
          D (shen-jit.bytes 65536)
          Fs (ops.halves 1000)
          K 1000000
       (do (ops.loop "fill bytes" 300 65536 (/. N (ops.fill A 0 65536)))
           (ops.loop "fill words of 32 bits" 1000 16384 (/. N (ops.fill-32 A 0 65536)))
           (ops.loop "copy bytes" 300 65536 (/. N (ops.copy A B 0 65536)))
           (ops.loop "sum bytes" 300 65536 (/. N (ops.sum A 0 65536 0)))
           (ops.loop "fill a view" 100 65536 (/. N (ops.view-fill V 0 65536)))
           (ops.loop "sum a view" 300 65536 (/. N (ops.view-sum V 0 65536 0)))
           (ops.loop "sum doubles by element" 2000 8000 (/. N (ops.elements D 0 8000 (float 0))))
           (ops.loop "sum doubles by element and byte" 2000 8000 (/. N (ops.elements-and-bytes D 0 8000 (float 0))))
           (ops.loop "rotate a word" 20 K (/. N (word.to-fixnum (word.shr (ops.rotate K (word.of 12345)) 8))))
           (ops.loop "mask a word" 20 K (/. N (word.to-fixnum (ops.mask K (word.of 12345)))))
           (ops.loop "chain three words and a byte" 2000 8000
             (/. N (word.to-fixnum (word.shr (ops.chain D 0 8000 (word.of 1) (word.of 2) (word.of 3)) 8))))
           (ops.loop "ctz" 20 K (/. N (ops.zeros K 0)))
           (ops.loop "clz" 20 K (/. N (ops.leading K 0)))
           (ops.loop "popcount" 20 K (/. N (ops.ones K 0)))
           (ops.loop "sum a list of floats" 10000 1000 (/. N (ops.floats Fs (float 0)))))))
