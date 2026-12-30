\\ Primitives that run in the runtime.

(define ops.apply
  0 _ X -> X
  N F _ -> (ops.apply (- N 1) F (F N)))

(define ops.primitive
  Name N F -> (ops.row Name N (/. K (ops.apply K F 0))))

(define ops.key
  N -> (cn "a-rather-long-key-" (str N)))

(define ops.fill
  D 0 -> D
  D N -> (do (shen-jit.dict-put D N N)
             (shen-jit.dict-put D (+ N 0.5) N)
             (shen-jit.dict-put D (ops.key N) N)
             (ops.fill D (- N 1))))

(let D (ops.fill (shen.dict 64) 500)
     S "0123456789abcdef"
     Key (ops.key 77)
     B8 (shen-jit.bytes 8)
     Hash (shen-jit.bytes 8)
     B256 (shen-jit.bytes 256)
     Null (open (if (= (value *os*) "Windows") "NUL" "/dev/null") out)
  (do (ops.primitive "a call of a closure" 10000000 (/. N N))
      (ops.primitive "XXH64 of 8 bytes" 3000000 (/. N (shen-jit.xxh64 Hash B8 0 8 1)))
      (ops.primitive "bytes->string of 256" 2000000 (/. N (shen-jit.bytes->string B256 0 256)))
      (ops.primitive "string->bytes of 16" 3000000 (/. N (shen-jit.string->bytes S)))
      (ops.primitive "str of 18 digits" 3000000 (/. N (str 123456789012345678)))
      (ops.primitive "str of a string" 3000000 (/. N (str S)))
      (ops.primitive "gensym" 300000 (/. N (gensym a)))
      (ops.primitive "a dictionary, by integer" 5000000 (/. N (tl (shen-jit.dict-find D 77))))
      (ops.primitive "a dictionary, by float" 3000000 (/. N (tl (shen-jit.dict-find D 77.5))))
      (ops.primitive "a dictionary, by string" 3000000 (/. N (tl (shen-jit.dict-find D Key))))
      (ops.primitive "dict-put and dict-remove" 3000000 (/. N (do (shen-jit.dict-put D a 1)
                                                                   (shen-jit.dict-remove D a))))
      (ops.primitive "a buffer of 64" 5000000 (/. N (shen-jit.bytes 64)))
      (ops.primitive "write-byte" 5000000 (/. N (write-byte 65 Null)))
      (ops.primitive "write-bytes of 16" 3000000 (/. N (shen-jit.write-bytes S 0 16 Null)))
      (ops.primitive "get-time unix" 3000000 (/. N (ops.shown (> (get-time unix) 0))))
      (ops.primitive "catch a type error" 3000000 (/. N (trap-error (+ N a) (/. E 0))))
      (ops.primitive "catch simple-error" 3000000 (/. N (trap-error (simple-error "x") (/. E (error-to-string E)))))))
