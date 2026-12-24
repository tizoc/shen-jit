(shen.x.namespace shen0.machine

\\ Store the export directory after the existing relocation block.
\\ A zero entry RVA leaves initialization to the caller outside the
\\ Windows loader lock. The address table uses RVAs, even under ASLR.
(define dll-room
  Exports Name ->
    (+ 41 (length Name) (* 10 (length Exports)) (elf.strsize (map (function hd) Exports))))

(define dll-functions
  _ _ _ _ _ _ _ [] -> []
  B Entry Addresses Names Ordinals I P [[S At] | More] ->
    (do (image.le B Addresses 4 (+ Entry At))
        (image.le B Names 4 P)
        (image.le B Ordinals 2 I)
        (dll-functions B Entry (+ Addresses 4) (+ Names 4) (+ Ordinals 2)
                       (+ I 1) (write-ascii B P S) More)))

(define dll-exports
  B Base Limit Imports Entry Name Exports ->
    (let N (length Exports)
         Addresses (+ Base 40)
         Names (+ Addresses (* N 4))
         Ordinals (+ Names (* N 4))
         Id (+ Ordinals (* N 2))
      (do (image.le B 150 2 8226)
          (image.le B 168 4 0)
          (image.pair B 264 Base (- Limit Base))
          (image.le B 440 4 (- Limit Imports))
          (image.pair B (+ Base 12) Id 1)
          (image.pair B (+ Base 20) N N)
          (image.pair B (+ Base 28) Addresses Names)
          (image.le B (+ Base 36) 4 Ordinals)
          (dll-functions B Entry Addresses Names Ordinals 0 (write-ascii B Id Name) Exports))))

(define dll-image
  [C Lit Layout Exports Functions] Name ->
    (names.append 34404 (pe-image C Lit Layout Exports (bytes Name)) 4096 0 Functions)))
