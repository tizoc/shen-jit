\\ Typed code over 64-bit words (lib/word.shen), their names imported: words in word registers, each
\\ operation an instruction, boxed only where a word leaves a definition.
(shen.x.namespace word-ops
  (use shen-jit)
  (use words)
  (externals [buffer.storage words.t])
  (import word t => word of to-fixnum + - => sub * bit-and => and-bits bit-xor => xor shl shr rotl rotr u< u<= get set hex)

  \\ xorshift64*, as next_word in tests/bench/trace.c.
  (define next {word --> word}
    X -> (let A (xor X (shr X 12))
              B (xor A (shl A 25))
           (xor B (shr B 27))))

  (define steps {word --> fixnum --> word}
    S 0 -> S
    S N -> (steps (next S) (fx- N 1)))

  \\ More bindings than word registers. A and K stay live through the
  \\ last branch. The others can go as soon as their successor is ready.
  (define chain {word --> fixnum --> fixnum}
    S N -> (let A (+ S (of 1))
                B (+ A (of 2)) C (+ B (of 3)) D (+ C (of 4))
                E (+ D (of 5)) F (+ E (of 6)) G (+ F (of 7))
                H (+ G (of 8)) I (+ H (of 9)) J (+ I (of 10))
                K (+ J (of 11)) L (+ K (of 12)) M (+ L (of 13))
                O (+ M (of 14)) P (+ O (of 15)) Q (+ P (of 16))
                R (+ Q (of 17))
             (if (= N 0) (to-fixnum (+ K (+ A R))) (chain R (fx- N 1)))))

  (define mult {--> word} -> (+ (shl (of 625341585) 32) (of 1332534557)))

  (define fraction {word --> float}
    S -> (fl* (fx->fl (to-fixnum (shr (* S (mult)) 11))) 1.1102230246251565e-16))

  \\ FNV-1a over bytes.
  (define fnv {buffer.storage --> fixnum --> fixnum --> word --> word}
    B I N H -> H where (fx>= I N)
    B I N H -> (fnv B (fx+ I 1) N (* (xor H (of (shen-jit.u8 B I))) (+ (shl (of 256) 32) (of 435)))))

  (define basis {--> word} -> (+ (shl (of 3421674724) 32) (of 2216829733)))

  (define stored {buffer.storage --> word --> buffer.storage}
    B W -> (set B 8 (rotl W 7)))

  (define larger {word --> word --> word}
    A B -> (if (u< A B) B A))

  \\ The top 24 bits of the next word of S's state: a helper of a helper (next), called by a loop
  \\ (below) inlined into a loop (total), three levels down, where typed bodies still inline.
  (define draw {buffer.storage --> fixnum}
    S -> (let X (next (get S 0))
           (do (set S 0 X) (to-fixnum (shr X 40)))))

  (define below {buffer.storage --> fixnum --> fixnum}
    S Limit -> (let X (draw S) (if (fx< X Limit) X (below S Limit))))

  (define total {buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
    _ _ 0 Acc -> Acc
    S Limit N Acc -> (total S Limit (fx- N 1) (fx+ Acc (below S Limit))))

  \\ Arrays of words read and written by element (lib/words.shen): word-load-index and
  \\ word-store-index, with no product of the index.
  (define xor-all {words.t --> fixnum --> word --> word}
    V I Acc -> Acc where (fx>= I (words.length V))
    V I Acc -> (xor-all V (fx+ I 1) (xor Acc (words.get V I))))

  (define at {words.t --> fixnum --> word}
    V I -> (words.get V I))

  (define step-all {words.t --> fixnum --> words.t}
    V I -> V where (fx>= I (words.length V))
    V I -> (step-all (words.set V I (next (words.get V I))) (fx+ I 1)))

  \\ Operations whose second operand is a constant, which an instruction can hold.
  (define rotated {word --> fixnum --> word}
    W 0 -> (rotl W 0)
    W 1 -> (rotl W 1)
    W 7 -> (rotl W 7)
    W 31 -> (rotl W 31)
    W 32 -> (rotl W 32)
    W 33 -> (rotl W 33)
    W 63 -> (rotl W 63)
    W _ -> W)

  (define rotated-right {word --> fixnum --> word}
    W 0 -> (rotr W 0)
    W 1 -> (rotr W 1)
    W 7 -> (rotr W 7)
    W 31 -> (rotr W 31)
    W 32 -> (rotr W 32)
    W 33 -> (rotr W 33)
    W 63 -> (rotr W 63)
    W _ -> W)

  (define masked {word --> fixnum --> word}
    W 0 -> (and-bits W (of 0))
    W 1 -> (and-bits W (of 1))
    W 255 -> (and-bits W (of 255))
    W 1048575 -> (and-bits W (of 1048575))
    W 34359738352 -> (and-bits W (of 34359738352))
    W -1 -> (and-bits W (of -1))
    W -8 -> (and-bits W (of -8))
    W -1000000 -> (and-bits W (of -1000000))
    W _ -> W)

  \\ A word computed in registers, boxed to be shown in hexadecimal.
  (define hex-of-steps {word --> fixnum --> string}
    S N -> (hex (steps S N)))

  \\ Repeating logical immediates and shift-pair masks.
  (define repeating-masks {word --> word}
    W -> (let Hi (shl (of 72340172838076673) 7)
              A (and-bits W Hi)
              B (and-bits W (of 71777214294589695))
              C (and-bits W (of 281470681808895))
              D (and-bits W (of 72340172838076673))
              E (shl (shr W 32) 32)
              F (shr (shl W 4) 4)
           (xor (xor (xor A B) (xor C D)) (xor E F))))

  \\ Shift-pair with a still-live intermediate must keep the intermediate intact.
  (define shift-pair-live {word --> word}
    W -> (let S (shl W 4)
              M (shr S 4)
           (xor S M)))

  \\ Five wide loop-invariant multipliers exercise hoisting and register coloring.
  (define madd-loop-h {fixnum --> word --> word --> word}
    0 H _ -> H
    N H X -> (let K0 (of 943136842107784963)
                  K1 (of 1397832177920796775)
                  K2 (of 1286495999441758381)
                  K3 (of 1335312979522083879)
                  KC (of 122609574523144009)
                  A (+ H (* X K0))
                  B (+ A (* (shr X 16) K1))
                  C (sub B (* (shr X 32) K2))
                  D (+ C (* (shr X 48) K3))
                  Next (* D KC)
               (madd-loop-h (fx- N 1) Next (+ X (of 7)))))

  (define madd-loop {fixnum --> word --> word}
    N X -> (madd-loop-h N (of 123456789) X))

  \\ The product stays live after its use in the sum.
  (define madd-live {word --> word --> word --> word}
    A B C -> (let P (* A B)
                  S (+ C P)
               (xor P S)))

  \\ Cached byte lengths, non-negative floor, and headroom bounds.
  (define scan-blocks-h {buffer.storage --> fixnum --> fixnum --> word --> word}
    B E P H -> (if (fx< P E)
                   (scan-blocks-h B E (fx+ P 8) (xor H (get B P)))
                   (+ H (of (fx+ E 8)))))

  (define scan-blocks {buffer.storage --> fixnum}
    B -> (let E (fx- (shen-jit.bytes-length B) 8)
           (if (fx< E 0)
               (fx+ E 8)
               (to-fixnum (shr (scan-blocks-h B E 0 (of 0)) 4)))))

  \\ Adding more than the proven headroom must still check overflow.
  (define headroom-overflow {fixnum --> fixnum}
    N -> (let E (fx- N 8) (fx+ E 9)))

  \\ Word-to-fixnum range checks: kept when bit 61..63 may disagree.
  (define to-fixnum-shr2 {word --> fixnum}
    W -> (to-fixnum (shr W 2)))

  (define to-fixnum-shr3 {word --> fixnum}
    W -> (to-fixnum (shr W 3)))

  \\ Empty-then and empty-else clamping in a loop (into-if branch inversion).
  (define clamp-then {fixnum --> fixnum --> fixnum --> fixnum --> fixnum}
    P E Step Acc -> (if (fx>= P E) Acc
                        (let J (fx+ P Step) I (if (fx< J E) J E)
                          (clamp-then I E Step (fx+ Acc I)))))

  (define clamp-else {fixnum --> fixnum --> fixnum --> fixnum --> fixnum}
    P E Step Acc -> (if (fx>= P E) Acc
                        (let J (fx+ P Step) I (if (fx>= J E) E J)
                          (clamp-else I E Step (fx+ Acc I)))))

  \\ Unsigned word loop exits negated through inlined let bindings.
  (define scan-high {words.t --> fixnum --> fixnum --> fixnum}
    A I N -> (if (fx>= I N) N
                 (let W (words.get A I)
                   (if (u< (of 0) (and-bits W (shl (of 1) 63))) -1
                       (scan-high A (fx+ I 1) N)))))

  (define scan-ule {words.t --> fixnum --> fixnum --> word --> fixnum}
    A I N Lim -> (if (fx>= I N) N
                     (let W (words.get A I)
                       (if (u<= W Lim) I
                           (scan-ule A (fx+ I 1) N Lim)))))

  \\ A constant-bound let in a loop condition must keep exact semantics.
  (define negate-let-const {fixnum --> fixnum --> fixnum}
    I N -> (if (let Z (fixnum 0) (fx>= I (fx+ N Z))) I
               (negate-let-const (fx+ I 1) N)))

  \\ Adding 0 to an unchecked step must still check it.
  (define step-plus-zero {buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
    B I D Acc -> (if (fx>= (fx+ I 0) 100) (fx- (fx+ I 0) 2305843009213693951)
                     (step-plus-zero B (fx+ I D) D (fx+ Acc (shen-jit.u8 B I)))))

  \\ A let of a constant word takes no register for its if to give back.
  (define constant-word-let {buffer.storage --> fixnum --> fixnum}
    B X -> (fx* X (let V (of 5) (if (fx< X 3) X (shen-jit.bytes-length B)))))

  \\ A word made from a let's constant stays a word, for a loop, a let and an operation.
  (define constant-word-again {fixnum --> word --> fixnum}
    K W -> (if (fx<= K 0) (to-fixnum W)
               (let V (fixnum 1) (constant-word-again (fx- K 1) (of V)))))

  (define constant-word-bound {fixnum --> fixnum}
    K -> (let W (let V (fixnum 255) (of V)) (fx+ (to-fixnum W) K)))

  (define constant-word-operand {word --> fixnum}
    W -> (to-fixnum (+ W (let V (fixnum 9) (of V))))))
