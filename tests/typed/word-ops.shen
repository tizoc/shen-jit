\\ Typed code over 64-bit words (lib/word.shen), their names imported: words in word registers, each
\\ operation an instruction, boxed only where a word leaves a definition.
(shen.x.namespace word-ops
  (use shen-jit)
  (use words)
  (externals [buffer.storage words.t])
  (import word t => word of to-fixnum + * bit-and => and-bits bit-xor => xor shl shr rotl rotr u< get set hex)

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
    N -> (let E (fx- N 8) (fx+ E 9))))
