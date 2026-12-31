(shen.x.namespace shen0
  (use shen-jit)
  (externals [wof wfixnum w+ w- w* wand wor wxor wshl wshr wsar wrotl wrotr])
  (externals [binary wide checked-add checked-sub checked-mul checked-quot checked-rem float.bits-usize usize.bits-float float.from-i64
              i64.checked-quot i64.checked-rem usize.mul-high mul-high usize.bswap bswap add band bit-and bit-not bit-or bit-xor bor bxor convert eq float ge gt halves i16
              i32 i64 i8 invert le literal lt mul of of-halves quot rem rotl rotr sar shl shr sle
              slt sub u16 u32 u64 u8 u< u<= u> u>= usize wide word.t wrap* wrap+ wrap-])
  (export integers bits fits? signed? compute unwrap-op)

\\ Nominal types remain distinct even when their machine operations coincide.
(define integers
  -> [i8 u8 i16 u16 i32 u32 i64 u64 usize word.t])

(define bits
  T -> 8 where (element? T [i8 u8])
  T -> 16 where (element? T [i16 u16])
  T -> 32 where (element? T [i32 u32 boolean])
  T -> 64 where (element? T [i64 u64 usize word.t float]))

(define signed?
  T -> (element? T [i8 i16 i32 i64]))

(define fits?
  T N -> false where (not (shen-jit.fixnum? N))
  T N -> (or (signed? T) (>= N 0)) where (= 64 (bits T))
  T N -> (let Signed (signed? T)
              Limit (shen-jit.shift-left 1 (- (bits T) (if Signed 1 0)))
           (and (>= N (if Signed (- 0 Limit) 0)) (< N Limit))))

(define part
  T N -> (shen-jit.bit-and N 4294967295) where (fits? T N)
  T N -> (error "~S is not an exact ~A literal" N T))

(define constant
  T N -> (let Lo (part T N)
           (if (= (bits T) 64)
               [wide (shen-jit.bit-and (shen-jit.shift-right N 32) 4294967295) Lo]
               [literal Lo])))

\\ Fold total integer operations for proofs and lowering. Use the host's
\\ wrapping words, since a fixnum cannot hold every intermediate.
\\ The machine represents signed narrow literals sign-extended to 32.
(define word-of
  N -> (shen-jit.word-op wof N 0))

(define word-value
  T [literal N] -> (word-of (if (and (signed? T) (>= N 2147483648)) (- N 4294967296) N))
  T [wide 0 L] -> (word-of L)
  T [wide H L] -> (shen-jit.word-op wor (shen-jit.word-op wshl (word-of H) 32) (word-of L)))

(define word-part
  W -> (shen-jit.word-op wfixnum (shen-jit.word-op wand W (word-of 4294967295)) 0))

(define folded
  T W -> [wide (word-part (shen-jit.word-op wshr W 32)) (word-part W)] where (= (bits T) 64)
  T W ->
    (let Limit (shen-jit.shift-left 1 (bits T))
         N (shen-jit.bit-and (word-part W) (- Limit 1))
      [literal (if (and (signed? T) (>= (+ N N) Limit)) (+ N (- 4294967296 Limit)) N)]))

(define compute
  T Op A [literal N] ->
    (let Shift (cases (= Op shl) wshl (or (= Op sar) (signed? T)) wsar true wshr)
      (folded T (shen-jit.word-op Shift (word-value T A) N)))
    where (element? Op [shl shr sar])
  T Op A [literal N] ->
    (folded T (shen-jit.word-op (if (= Op rotr) wrotr wrotl) (word-value T A) N))
    where (and (= (bits T) 64) (element? Op [rotr rotl]))
  T Op A B ->
    (let F (cases (= Op add) w+ (= Op sub) w- (= Op mul) w*
                  (= Op band) wand (= Op bor) wor true wxor)
      (folded T (shen-jit.word-op F (word-value T A) (word-value T B))))
    where (element? Op [add sub mul band bor bxor])
  T Op A B -> [binary T Op A B])

(define unwrap-op
  checked-add -> add
  checked-sub -> sub
  checked-mul -> mul)

\\ [name operation input-type second-input-or-empty result-type].
(define op-name
  T Name -> (intern (cn (if (= T word.t) "word" (str T)) (cn "." (str Name)))))

(define op
  T Name Op A B R -> [(op-name T Name) Op A B R])

(define check-conversion
  T S -> [] where (= T S)
  T S -> (let Prefix (cases (= (bits T) (bits S)) "bits-"
                            (< (bits T) (bits S)) "truncate-"
                            (or (signed? T) (not (signed? S))) "from-"
                            true "")
           (if (= Prefix "")
               []
               [(op T (intern (cn Prefix (str S))) convert S [] T)])))

(define binary-op
  T [Name Op] -> (op T Name Op T T T))

\\ Narrow shifts use 32-bit registers followed by truncation. That
\\ would rotate bits through the wrong width, so omit narrow rotations.
(define shifts
  -> [shl shr rotl rotr])

(define operations
  T -> (let Word (= T word.t)
            Math (if Word
                     [[+ add] [- sub] [* mul]]
                     [[+ checked-add] [- checked-sub] [* checked-mul]
                      [wrap+ add] [wrap- sub] [wrap* mul] [quot quot] [rem rem]])
            Logic [[bit-and band] [bit-or bor] [bit-xor bxor]]
            Rel (if Word
                    [[< slt] [<= sle] [u< lt] [u<= le] [u> gt] [u>= ge] [= eq]]
                    [[< lt] [<= le] [> gt] [>= ge] [= eq]])
            Shifts (cases Word [sar | (shifts)] (< (bits T) 32) [shl shr] true (shifts))
            Wide (if (= 64 (bits T)) [(op T of-halves halves u32 u32 T)] [])
            Unary (if Word [(op T bit-not invert T [] T)] [])
         (append [(op T of literal T [] T) | (append Unary Wide)]
          (append (map (/. P (binary-op T P)) (append Math Logic))
           (append (map (/. P (op T (hd P) (hd (tl P)) T T boolean)) Rel)
            (append (map (/. Op (op T Op Op T i32 T)) Shifts)
                    (mapcan (/. S (check-conversion T S)) (integers))))))))

(set *ops*
  (append [[float.bits-usize convert usize [] float]
           [usize.bits-float convert float [] usize]
           [float.from-i64 convert i64 [] float]
           [usize.mul-high mul-high usize usize usize]
           [usize.bswap bswap usize [] usize]
           [i64.checked-quot checked-quot i64 i64 i64]
           [i64.checked-rem checked-rem i64 i64 i64]]
          (mapcan (function operations) (integers))))

\\ Short spellings use the same nominal operations as explicit calls.
\\ Conversions remain explicitly qualified.
(define relations
  -> [< <= > >=])

(define unsigned-relations
  -> [u< u<= u> u>=])

(define arithmetic
  -> [+ - * wrap+ wrap- wrap* quot rem bit-and bit-or bit-xor])

(define word-only
  -> [sar bit-not | (unsigned-relations)])

(define operator?
  F -> (or (element? F (relations)) (element? F (arithmetic))
           (element? F (shifts)) (element? F (word-only)))))
