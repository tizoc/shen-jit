\\ The release carries the difference between two native executables.
\\ Match bytes without interpreting either platform header.
(shen.x.namespace pack-runtime
  (use shen-jit)
  (externals [*argv* wget w* wshr wfixnum])

\\ Multiply each unaligned eight-byte word by 0x9e3779b97f4a7c15
\\ modulo 2^64 and take the high 20 bits. Use two exact halves.
(define multiplier
  -> (let B (shen-jit.bytes 8)
          _ (shen-jit.u32! B 0 2135587861)
          _ (shen-jit.u32! B 4 2654435769)
       B))

(define bucket
  P B I ->
    (let W (shen-jit.word-op wget B I)
         H (shen-jit.word-op w* W P)
      (* 4 (shen-jit.word-op wfixnum (shen-jit.word-op wshr H 44) 0))))

\\ One-based links leave zero for the end of a chain.
(define index
  Base P Heads Next I ->
    (if (> (+ I 8) (shen-jit.bytes-length Base))
        Heads
        (let K (bucket P Base I)
          (do (shen-jit.u32! Next (* 4 I) (shen-jit.u32 Heads K))
              (shen-jit.u32! Heads K (+ I 1))
              (index Base P Heads Next (+ I 1))))))

(define common
  Base At Runner I N ->
    (if (and (< (+ I N) (shen-jit.bytes-length Runner))
             (< (+ At N) (shen-jit.bytes-length Base))
             (= (shen-jit.u8 Base (+ At N)) (shen-jit.u8 Runner (+ I N))))
        (common Base At Runner I (+ N 1))
        N))

\\ Bound searches through padding. On a tie keep the most recent match.
(define longest
  Base Runner I Next Link Left Best At ->
    (if (or (= Link 0) (= Left 0) (= (+ I Best) (shen-jit.bytes-length Runner)))
        (@p Best At)
        (let Pos (- Link 1)
             N (common Base Pos Runner I 0)
          (longest Base Runner I Next (shen-jit.u32 Next (* 4 Pos)) (- Left 1)
                   (if (> N Best) N Best) (if (> N Best) Pos At)))))

(define varint
  Out J N ->
    (if (< N 128)
        (do (shen-jit.u8! Out J N) (+ J 1))
        (do (shen-jit.u8! Out J (+ 128 (shen-jit.bit-and N 127)))
            (varint Out (+ J 1) (shen-jit.shift-right N 7)))))

(define literal
  Out J Runner Start I ->
    (let N (- I Start)
         Dest (varint Out J N)
      (do (shen-jit.copy-bytes Out Dest Runner Start N)
          (+ Dest N))))

\\ Zigzag the change in source minus destination, wrapping at 32 bits.
(define zigzag
  Change ->
    (let N (shen-jit.bit-and Change 4294967295)
      (if (< N 2147483648) (* N 2) (- 8589934591 (* N 2)))))

(define encode
  Base Runner P Heads Next Out Start I J Offset ->
    (let End (shen-jit.bytes-length Runner)
      (cases (>= J End) J
             (> (+ I 8) End)
               (if (= Start End) J (varint Out (literal Out J Runner Start End) 0))
             true
               (let Link (shen-jit.u32 Heads (bucket P Runner I))
                    Match (longest Base Runner I Next Link 64 0 0)
                    N (fst Match)
                 (if (< N 8)
                     (encode Base Runner P Heads Next Out Start (+ I 1) J Offset)
                     (let New (- (snd Match) I)
                          Copy (literal Out J Runner Start I)
                          After (varint Out (varint Out Copy N) (zigzag (- New Offset)))
                       (encode Base Runner P Heads Next Out (+ I N) (+ I N) After New)))))))

(define checksum
  Runner I H ->
    (if (= I (shen-jit.bytes-length Runner))
        H
        (checksum Runner (+ I 1)
                  (shen-jit.bit-and (* (shen-jit.bit-xor H (shen-jit.u8 Runner I)) 16777619)
                                    4294967295))))

(define pack
  Base Runner Path ->
    (let Size (shen-jit.bytes-length Base)
         N (shen-jit.bytes-length Runner)
         _ (if (and (> N 0) (<= N Size) (<= Size 2147483647)) true
               (simple-error "pack-runtime: expected a nonempty runner no larger than the builder"))
         P (multiplier)
         Next (shen-jit.bytes (* 4 Size))
         Heads (index Base P (shen-jit.bytes 4194304) Next 0)
         \\ One more record may contain up to N literal bytes plus three varints.
         Out (shen-jit.bytes (+ (* 2 N) 24))
         J (encode Base Runner P Heads Next Out 0 0 0 0)
         _ (if (< J N) true (simple-error "pack-runtime: expected delta smaller than runner"))
         _ (shen-jit.u32! Out J Size)
         _ (shen-jit.u32! Out (+ J 4) J)
         _ (shen-jit.u32! Out (+ J 8) N)
         _ (shen-jit.u32! Out (+ J 12) (checksum Runner 0 2166136261))
         _ (shen-jit.copy-bytes Out (+ J 16) "SJRT-END" 0 8)
         Stream (open Path out)
      (shen-jit.finally (freeze (shen-jit.write-bytes Out 0 (+ J 24) Stream))
                        (freeze (close Stream)))))

(define main
  [_ Builder Runner Delta] -> (pack (shen-jit.read-file Builder false)
                                    (shen-jit.read-file Runner false) Delta)
  _ -> (simple-error "usage: pack-runtime BUILDER RUNNER DELTA"))

(main (value *argv*)))
