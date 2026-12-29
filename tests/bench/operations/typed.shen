\\ Typed loops, which a typed build compiles with integers, words and floats in registers.

(define ops.fill
  {buffer.storage --> fixnum --> fixnum --> fixnum}
  _ I N -> I where (fx>= I N)
  B I N -> (do (shen-jit.u8! B I (shen-jit.bit-and I 255))
               (ops.fill B (fx+ I 1) N)))

(define ops.fill-32
  {buffer.storage --> fixnum --> fixnum --> fixnum}
  _ I N -> I where (fx>= I N)
  B I N -> (do (shen-jit.u32! B I I)
               (ops.fill-32 B (fx+ I 4) N)))

(define ops.copy
  {buffer.storage --> buffer.storage --> fixnum --> fixnum --> fixnum}
  _ _ I N -> I where (fx>= I N)
  A B I N -> (do (shen-jit.u8! B I (shen-jit.u8 A I))
                 (ops.copy A B (fx+ I 1) N)))

(define ops.sum
  {buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  _ I N S -> S where (fx>= I N)
  B I N S -> (ops.sum B (fx+ I 1) N (fx+ S (shen-jit.u8 B I))))

(define ops.view-sum
  {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  _ I N S -> S where (fx>= I N)
  V I N S -> (ops.view-sum V (fx+ I 1) N (fx+ S (buffer.u8 V I))))

(define ops.view-fill
  {buffer.view --> fixnum --> fixnum --> fixnum}
  _ I N -> I where (fx>= I N)
  V I N -> (do (buffer.u8-> V I (shen-jit.bit-and I 255))
               (ops.view-fill V (fx+ I 1) N)))

(define ops.elements
  {buffer.storage --> fixnum --> fixnum --> float --> float}
  _ I N S -> S where (fx>= I N)
  B I N S -> (ops.elements B (fx+ I 1) N (fl+ S (shen-jit.f64 B (fx* I 8)))))

(define ops.elements-and-bytes
  {buffer.storage --> fixnum --> fixnum --> float --> float}
  _ I N S -> S where (fx>= I N)
  B I N S -> (ops.elements-and-bytes B (fx+ I 1) N
                                     (fl+ S (fl+ (shen-jit.f64 B (fx* I 8)) (shen-jit.f64 B (fx+ I 16))))))

(define ops.rotate
  {fixnum --> word.t --> word.t}
  0 H -> H
  N H -> (ops.rotate (fx- N 1) (word.bit-xor (word.rotl H 13) (word.shr H 7))))

(define ops.mask
  {fixnum --> word.t --> word.t}
  0 H -> H
  N H -> (ops.mask (fx- N 1) (word.+ (word.bit-and H (word.of 1048575)) (word.of 77777))))

\\ Each step waits for the one before, so a word that is not in a register shows.
(define ops.chain
  {buffer.storage --> fixnum --> fixnum --> word.t --> word.t --> word.t --> word.t}
  _ I N X Y Z -> (word.+ X (word.+ Y Z)) where (fx>= I N)
  B I N X Y Z -> (let X1 (word.+ X Z)
                      Y1 (word.bit-xor Y X1)
                      Z1 (word.+ Z Y1)
                      X2 (word.bit-xor X1 Z1)
                      Y2 (word.+ Y1 X2)
                      Z2 (word.bit-xor Z1 (word.of (shen-jit.u8 B I)))
                   (ops.chain B (fx+ I 1) N X2 Y2 Z2)))

(define ops.zeros
  {fixnum --> fixnum --> fixnum}
  0 S -> S
  N S -> (ops.zeros (fx- N 1) (fx+ S (shen-jit.ctz N))))

(define ops.leading
  {fixnum --> fixnum --> fixnum}
  0 S -> S
  N S -> (ops.leading (fx- N 1) (fx+ S (shen-jit.clz N))))

(define ops.ones
  {fixnum --> fixnum --> fixnum}
  0 S -> S
  N S -> (ops.ones (fx- N 1) (fx+ S (shen-jit.popcount N))))

(define ops.floats
  {(list float) --> float --> float}
  [] S -> S
  [X | Xs] S -> (ops.floats Xs (fl+ S X)))
