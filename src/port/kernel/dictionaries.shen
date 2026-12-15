(target "dict.shen")

\\ Keep the kernel tag for dict? and the printer. Native buckets start
\\ small even for the property vector and grow with the entry count.
(override dict)

(define dict
  N -> (error "invalid initial dict size: ~S" N) where (< N 1)
  _ -> (let D (absvector 3)
         (do (address-> D 0 dictionary)
             (address-> D 1 0)
             (address-> D 2 (shen-jit.filled-vector 8 [])))))

(override dict-count)

(define dict-count
  D -> (<-address D 1))

(override dict->)

(define dict->
  D K V -> (shen-jit.dict-put D K V))

(override dict-rm)

(define dict-rm
  D K -> (shen-jit.dict-remove D K))

\\ Fold over a snapshot so F may update the dictionary.
(override dict-fold)

(define dict-fold
  F D Acc -> (shen-jit.fold-entries F (shen-jit.dict-entries D) Acc))

\\ Avoid formatting a missing key when the handler discards the error.
(override <-dict)

(define <-dict
  D K -> (let Entry (shen-jit.dict-find D K)
           (cases (cons? Entry) (tl Entry)
                  (shen-jit.quiet?) (simple-error "")
                  true (error "value ~A not found in dict~%" K))))

(target "sys.shen")

(override hash)

(define hash
  X Bound -> (shen-jit.hash X Bound))

\\ Look up the entry directly so a missing property raises only once.
(override get)

(define get
  X P D -> (let Entry (trap-error (shen-jit.dict-find D X) (/. E []))
             (if (cons? Entry)
                 (let A (assoc P (tl Entry))
                   (cases (not (empty? A)) (tl A)
                          (shen-jit.quiet?) (simple-error "")
                          true (error "attribute ~S not found for ~S~%" P X)))
                 (if (shen-jit.quiet?)
                     (simple-error "")
                     (error "~A has no attributes: ~S~%" X P)))))
