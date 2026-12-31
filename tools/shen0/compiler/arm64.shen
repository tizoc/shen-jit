(shen.x.namespace shen0.machine
  (use shen0 => core)
  (use shen-jit)
  (externals (external shen0.instructions))

\\ ARM64 selection. x0 holds the result. Preserve the link beside the argument.
(define immediate
  \\ MOVN fills the upper halfwords with ones, W writes clear bits 32..63.
  C Hi Lo ->
    (instruction C branch-le 4 (+ (if (= Hi 0) 310378496 2457862144)
                                  (* (- 4294967295 Lo) 32)))
    where (and (>= Lo 4294901760) (or (= Hi 0) (= Hi 4294967295)))
  C 0 Lo -> (instruction C arm-movz 0 Lo) where (< Lo 65536)
  C Hi Lo ->
    (halfwords C [(shen-jit.bit-and Lo 65535) (shen-jit.shift-right Lo 16)
                  (shen-jit.bit-and Hi 65535) (shen-jit.shift-right Hi 16)] 0 3531603968))

\\ Start with MOVZ at the first nonzero halfword, then use MOVK.
(define halfwords
  _ [] _ _ -> skip
  C [0 | Rest] Shift Op -> (halfwords C Rest (+ Shift 2097152) Op)
  C [N | Rest] Shift Op ->
    (do (instruction C branch-le 4 (+ Op (+ Shift (* N 32))))
        (halfwords C Rest (+ Shift 2097152) 4068474880)))

(define arm-narrow
  C i8 -> (instruction C arm-sxtb)
  C u8 -> (instruction C arm-uxtb)
  C i16 -> (instruction C arm-sxth)
  C u16 -> (instruction C arm-uxth)
  _ _ -> skip)

(define arm-condition
  eq _ -> 1
  lt Signed -> (if Signed 10 2)
  le Signed -> (if Signed 12 8)
  gt Signed -> (if Signed 13 9)
  ge Signed -> (if Signed 11 3))

\\ EXTR with equal inputs rotates. SBFM and UBFM shift with sign
\\ or zero fill. The 64-bit forms set both sf and N.
(define arm-shift
  rotr Count Width -> (shift-word 327155712 Width 0 Count)
  sar Count Width -> (shift-word 318767104 Width Count (- Width 1))
  shl 0 Width -> (shift-word 1392508928 Width 0 (- Width 1))
  shl Count Width -> (shift-word 1392508928 Width (- Width Count) (- (- Width 1) Count))
  shr Count Width -> (shift-word 1392508928 Width Count (- Width 1)))

(define shift-word
  Base Width R S ->
    (+ Base (if (= Width 64) 2151677952 0) (* R 65536) (* S 1024)))

(define mask-top
  1 -> 0
  M -> (+ 1 (mask-top (shen-jit.shift-right M 1))))

(define arm-compare
  C T N -> (instruction C arm-sized (if (= (core.bits T) 64) 1 0)
                         (+ 1895825439 (* N 1024))))  \\ cmp w0/x0,#N

\\ Logical immediates encode a low mask rotated right by R.
(define arm-logical
  T Op N ->
    (let Width (if (= (core.bits T) 64) 64 32)
         Base (cases (= Op band) 301989888 (= Op bor) 838860800 true 1375731712)
         Zeros (mask-top (shen-jit.bit-and N (- 0 N)))
         R (if (= Zeros 0) 0 (- Width Zeros))
      (shift-word Base Width R (- (mask-top N) Zeros))))

(define arm-fail
  C Reason -> (if (= (core.code.message C) [])
                  (instruction C branch-le 4 3558866944)
                  (core.defer-trap C Reason)))

\\ Replace the shared encoder's final BRK with a branch of the same size.
(define arm-bounds
  C -> (if (= (core.code.message C) []) skip
           (do (core.next C (- (core.position C) 4)) (core.defer-trap C "index out of bounds"))))

(define arm-narrow-check
  C T ->
    (let Ext (cases (= T i8) 318774274 (= T u8) 1392516098 (= T i16) 318782466 true 1392524290)
      (do (instruction C branch-le 4 Ext)        \\ sxt/uxt w2,w0
          (instruction C branch-le 4 1795162207) \\ cmp w2,w0
          (instruction C branch-le 4 1409286208) \\ b.eq +8
          (arm-fail C "integer overflow")))) \\ brk #0

(define arm-checked
  C T Op ->
    (do (arm-op C (cases (= Op checked-add) add (= Op checked-sub) sub true mul) (core.signed? T) 0)
        (arm-narrow-check C T))
    where (< (core.bits T) 32)
  C T checked-add ->
    (let Wide (if (= (core.bits T) 64) 1 0)
      (do (instruction C arm-sized Wide 721420320)                                \\ adds w0/x0,w1/x1,w0/x0
          (instruction C branch-le 4 (if (core.signed? T) 1409286215 1409286211)) \\ b.vc / b.cc +8
          (arm-fail C "integer overflow")))                                \\ brk #0
  C T checked-sub ->
    (let Wide (if (= (core.bits T) 64) 1 0)
      (do (instruction C arm-sized Wide 1795162144)                               \\ subs w0/x0,w1/x1,w0/x0
          (instruction C branch-le 4 (if (core.signed? T) 1409286215 1409286210)) \\ b.vc / b.cs +8
          (arm-fail C "integer overflow")))                                \\ brk #0
  C T checked-mul ->
    (cases (= (core.bits T) 32)
             (if (core.signed? T)
                 (do (instruction C branch-le 4 2602597410)  \\ smull x2,w1,w0
                     (instruction C branch-le 4 704775136)   \\ mov w0,w2
                     (instruction C branch-le 4 3944792159)  \\ cmp x2,w0,sxtw
                     (instruction C branch-le 4 1409286208)  \\ b.eq +8
                     (arm-fail C "integer overflow")) \\ brk #0
                 (do (instruction C branch-le 4 2610986018)  \\ umull x2,w1,w0
                     (instruction C branch-le 4 704775136)   \\ mov w0,w2
                     (instruction C branch-le 4 3942645855)  \\ cmp x2,x0
                     (instruction C branch-le 4 1409286208)  \\ b.eq +8
                     (arm-fail C "integer overflow")))
           (core.signed? T)
             (do (instruction C branch-le 4 2604694562)      \\ smulh x2,x1,x0
                 (instruction C arm-mul 1)                   \\ mul x0,x1,x0
                 (instruction C branch-le 4 3951098975)      \\ cmp x2,x0,asr #63
                 (instruction C branch-le 4 1409286208)      \\ b.eq +8
                 (arm-fail C "integer overflow"))     \\ brk #0
           true
             (do (instruction C branch-le 4 2613083170)      \\ umulh x2,x1,x0
                 (instruction C arm-mul 1)                   \\ mul x0,x1,x0
                 (instruction C branch-le 4 3019898946)      \\ cbz x2,+8
                 (arm-fail C "integer overflow"))))   \\ brk #0

(define arm-op
  C Op Signed Width ->
    (do (instruction C arm-cmp Width)
        (instruction C arm-cset (arm-condition Op Signed)))
    where (element? Op [eq lt le gt ge])
  C Op Signed Width ->
    (do (instruction C branch-le 4 3036676160)  \\ cbnz x0,+8
        (arm-fail C "division by zero")  \\ brk #0
        (instruction C branch-le 4 2969568287)  \\ cmn x0,#1
        (instruction C branch-le 4 1409286273)  \\ b.ne done
        (instruction C branch-le 4 3942712290)  \\ negs x2,x1
        (instruction C branch-le 4 1409286215)  \\ b.vc done
        (arm-fail C "division overflow")  \\ brk #0
        (arm-op C (if (= Op checked-rem) rem quot) Signed Width))
    where (element? Op [checked-quot checked-rem])
  C rem Signed Width ->
    (do (if Signed
            (instruction C arm-sdiv-temp Width)
            (instruction C arm-udiv-temp Width))
        (instruction C arm-msub Width))
  C rotl _ Width ->
    (do (instruction C arm-neg-count)
        (instruction C arm-rotr Width))
  C quot true  Width -> (instruction C arm-sdiv Width)
  C quot false Width -> (instruction C arm-udiv Width)
  C shr  true  Width -> (instruction C arm-sar Width)
  C shr  false Width -> (instruction C arm-shr Width)
  C add  _ Width -> (instruction C arm-add Width)
  C sub  _ Width -> (instruction C arm-sub Width)
  C mul-high _ _ -> (instruction C branch-le 4 2613083168)  \\ umulh x0,x1,x0
  C mul  _ Width -> (instruction C arm-mul Width)
  C band _ Width -> (instruction C arm-band Width)
  C bor  _ Width -> (instruction C arm-bor Width)
  C bxor _ Width -> (instruction C arm-bxor Width)
  C shl  _ Width -> (instruction C arm-shl Width)
  C sar  _ Width -> (instruction C arm-sar Width)
  C rotr _ Width -> (instruction C arm-rotr Width))

(define arm-float
  C Op ->
    (do (instruction C arm-to-d0) (instruction C arm-to-d1)
        (if (element? Op [fl* fl+ fl- fl/])
            (do (cases (= Op fl*) (instruction C arm-fmul)
                       (= Op fl+) (instruction C arm-fadd)
                       (= Op fl-) (instruction C branch-le 4 509687808)
                       true (instruction C branch-le 4 509679616))
                (instruction C arm-from-d0))
            (do (instruction C arm-fcmp)
                (if (= Op fl<) (instruction C arm-mi) (instruction C arm-gt))))))

(define arm-fix
  B I [jt-range | _] D -> (arm-bcond B I 8 D)
  B I [jt-entry K] D -> (branch-le B I 4 (+ D (* 4 K)))
  B I data D -> (arm-adr B I 1 D)
  B I data-word D -> (arm-adr B I 0 D)
  B I pointer D -> (arm-adr B I 0 D)
  B I [taken T Op] D -> (arm-bcond B I (shen-jit.bit-xor 1 (arm-condition Op (core.signed? T))) D)
  B I [compare T Op | _] D -> (arm-bcond B I (arm-condition Op (core.signed? T)) D)
  B I zero D -> (arm-test-zero B I true D)
  B I nonzero D -> (arm-test-zero B I false D)
  B I interrupted D -> (arm-bcond B I 0 D)
  B I failed D -> (arm-bcond B I 13 D)
  B I remaining D -> (arm-bcond B I 1 D)
  B I jump D -> (arm-jump B I false D)
  B I leaf-return _ -> (branch-le B I 4 3596551104)
  B I call D -> (arm-jump B I true D))

(define field-base
  loop-get -> 10
  cursor-get -> 11
  R -> R)

(define arm-indexed
  C at -> (instruction C arm-load-byte)
  C at-usize -> (instruction C branch-le 4 4167071776)  \\ ldr x0,[x1,x0,lsl #3]
  C at-i32 -> (instruction C arm-fetch-indexed))

\\ The wrapper saves x0 beside LR. This is already the first word
\\ argument's 16-byte slot. Push only the middle arguments in order
\\ and leave the last in x0.
(define arm-c-args
  C I I -> (arm64 C [r-load I])
  C I Last -> (do (arm64 C [r-save I]) (arm-c-args C (+ I 1) Last)))

\\ Words counts from SP in a signed seven-bit field.
(define arm-pair
  C Op Words [R S] -> (instruction C branch-le 4 (+ Op (* 32768 Words) (* 1024 S) R))
  C Op Words R -> (arm-pair C Op Words [R 31]))  \\ xzr

(define arm-pairs
  _ _ _ [] -> skip
  C Op I [Pair | Rest] -> (do (arm-pair C Op (* 2 I) Pair) (arm-pairs C Op (+ I 1) Rest)))

\\ A direct operand names a physical register. Word offsets are in
\\ bytes in the tape and scaled by eight in LDR and STR.
(define arm-direct
  [band D A M] -> (+ 1392508928 (* 1024 (mask-top M)) (* 32 A) D)
  [shift Op D A B Shift N] ->
    (+ (arm-direct [binary Op D A B]) (if (= Shift shr) 4194304 0) (* N 1024))
  [mask D A N] -> (+ (shift-word 301989888 64 (- 64 N) (- 63 N)) (* 32 A) D)
  [shift D A rotr N] -> (+ (arm-shift rotr N 64) (* 65568 A) D)  \\ A twice
  [shift D A Op N] -> (+ (arm-shift Op N 64) (* 32 A) D)
  [mov D A] -> (+ 2852127712 (* A 65536) D)
  [binary Op D A B] ->
    (+ (cases (= Op add) 2332033024 (= Op sub) 3405774848
              (= Op band) 2315255808 (= Op bor) 2852126720 (= Op bxor) 3388997632
              (= Op mul) 2600500224 (= Op mul-high) 2613083136)
       (* B 65536) (* A 32) D)
  [adjust Op D A N] -> (+ (if (= Op add) 2432696320 3506438144) (* N 1024) (* A 32) D)
  [bswap D A] -> (+ 3670019072 (* 32 A) D)
  [read-field W D A N] ->
    (+ (if (= W 1) 943718400 3091202048) (* (if (< N 0) (+ N 512) N) 4096) (* A 32) D)
    where (and (>= N -256) (< N 256) (or (< N 0) (not (= (shen-jit.bit-and N (- W 1)) 0))))
  [read-field W D A N] ->
    (+ (if (= W 1) 960495616 3107979264) (* 32 A) (* (shen-jit.shift-right N (if (= W 1) 0 2)) 1024) D)
    where (and (>= N 0) (= (shen-jit.bit-and N (- W 1)) 0) (< N (* 4096 W)))
  [sys.word D A N] ->
    (+ 4164943872 (* (if (< N 0) (+ N 512) N) 4096) (* A 32) D)
    where (and (>= N -256) (< N 256))
  [sys.word D A N] -> (+ 4181721088 (* N 128) (* A 32) D)
    where (and (>= N 0) (= (shen-jit.bit-and N 7) 0) (< N 32768))
  [sys.save S A N] -> (+ 4177526784 (* N 128) (* A 32) S)
  [compare A B] -> (+ 3942645791 (* B 65536) (* A 32))
  [compare literal A N] -> (+ 4043309087 (* N 1024) (* A 32))
  [mask A M] -> (+ (arm-logical i64 band M) 1610612767 (* A 32)))

\\ NEON. R = 0 or 2 selects four lanes at byte offset R * 16.
\\ UZP1 and UZP2 gather low and high halves for products in v0..3.
\\ Sum inputs independently in v16..19. Swapping adjacent lanes
\\ once after the loop is equivalent to swapping on every load.
(define arm-mix
  C R ->
    (do (instruction C branch-le 4 (+ 2906657828 (* R 32768)))  \\ ldp q4, q5, [x1,#16*R]
        (instruction C branch-le 4 (+ 2906659910 (* R 32768)))  \\ ldp q6, q7, [x2,#16*R]
        (instruction C branch-le 4 1847860422)  \\ eor.16b v6, v6, v4
        (instruction C branch-le 4 1847925991)  \\ eor.16b v7, v7, v5
        (instruction C branch-le 4 (+ 1323599376 (* R 33)))  \\ add.2d v16+R, v16+R, v4
        (instruction C branch-le 4 (+ 1323664945 (* R 33)))  \\ add.2d v17+R, v17+R, v5
        (instruction C branch-le 4 1317476548)  \\ uzp1.4s v4, v6, v7
        (instruction C branch-le 4 1317492933)  \\ uzp2.4s v5, v6, v7
        (instruction C branch-le 4 (+ 782598272 R))  \\ umlal.2d vR, v4, v5
        (instruction C branch-le 4 (+ 1856340097 R))))  \\ umlal2.2d vR+1, v4, v5

(define arm64
  C sys.mix-stripes ->
    (let _ (instruction C branch-le 4 2906653696)  \\ ldp q0,q1,[x0]
         _ (instruction C branch-le 4 2906721282)  \\ ldp q2,q3,[x0,#32]
         _ (map (/. R (instruction C branch-le 4 (+ 1862329360 R))) [0 1 2 3])
         Loop (core.position C)
      (do (arm-mix C 0)
          (arm-mix C 2)
          (instruction C branch-le 4 2432761889)  \\ add x1,x1,#64
          (instruction C branch-le 4 2432704578)  \\ add x2,x2,#8
          (instruction C branch-le 4 4043310179)  \\ subs x3,x3,#1
          \\ B.NE has a signed word displacement in bits 5..23.
          (instruction C branch-le 4 (- 1426063361 (* 8 (- (core.position C) Loop))))
          \\ EXT #8 exchanges the two words, then ADD merges their sums.
          (map (/. R (do (instruction C branch-le 4 (+ 1846559248 (* R 65569)))
                         (instruction C branch-le 4 (+ 1324385280 (* R 65569))))) [0 1 2 3])
          (instruction C branch-le 4 2902459392)  \\ stp q0,q1,[x0]
          (instruction C branch-le 4 2902526978)  \\ stp q2,q3,[x0,#32]
          (instruction C branch-le 4 706675680)))  \\ mov w0,wzr
  C halt -> (instruction C branch-le 4 3558866944)
  C [direct literal D N] -> (instruction C arm-movz D N)
  \\ Carry the register and width to patch time. A short-circuit
  \\ branch can take either sense. Preserve the full imm19 reach.
  C [hole [direct zero T R]] -> [T R (core.reserve C 4)]
  C [hole [compare T eq literal 0]] -> [T 0 (core.reserve C 4)]
  C [patch [Kind | _] [T R At] To] ->
    (let D (- To At)
         Width (if (= (core.bits T) 64) 2147483648 0)
         Op (if (= Kind taken) 872415232 889192448)
      (if (or (< D -1048576) (> D 1048572) (not (= (shen-jit.bit-and D 3) 0)))
          (error "unaligned or out-of-range ARM64 zero branch")
          (core.patched C At 4 (branch-le (core.code.buffer C) At 4 (+ Width Op (arm-imm19 D) R)))))
  _ [direct mov R R] -> skip
  C [direct | Op] -> (instruction C branch-le 4 (arm-direct Op))
  C [hole [direct | Op]] -> (do (instruction C branch-le 4 (arm-direct Op)) (core.reserve C 4))
  C registers -> [(append [12 13 14 15 7 9]
                          (append (if (= (core.code.loop-depth C) 0) [10] [])
                                  (if (= (core.code.cursor-depth C) 0) [11] [])))
                  [19 20 21 22 23 24 25 26 27 28] true]
  C [r-param R I] -> (instruction C arm-stack (+ 4181722080 R) I)
  C [r-save [R S]] -> (instruction C branch-le 4 (+ 2847867872 (* 1024 S) R))  \\ stp xR,xS,[sp,#-16]!
  C [r-restore [R S]] -> (instruction C branch-le 4 (+ 2831221728 (* 1024 S) R))  \\ ldp xR,xS,[sp],#16
  \\ Slots run up from SP. STP makes room as it fills the first, and
  \\ LDP reads that last, dropping More slots above the frame as well.
  C [frame [Pair | Rest]] ->
    (do (arm-pair C 2843739104 (- 126 (* 2 (length Rest))) Pair)
        (arm-pairs C 2835350496 1 Rest))
  C [unframe [Pair | Rest] More] ->
    (do (arm-pairs C 2839544800 1 Rest)
        (arm-pair C 2831156192 (* 2 (+ 1 More (length Rest))) Pair))
  C [r-save R] -> (instruction C branch-le 4 (+ 4162785248 R))
  C [r-restore R] -> (instruction C branch-le 4 (+ 4165011424 R))
  C [r-bind R] -> (instruction C branch-le 4 (+ 2852127712 R))
  C [r-load R] -> (instruction C branch-le 4 (+ 2852127712 (* 65536 R)))
  C [r-left R] -> (instruction C branch-le 4 (+ 2852127713 (* 65536 R)))
  C signal-frame -> (instruction C arm-second)  \\ x2 = ucontext
  C sys.pc -> (instruction C branch-le 4 4181777408)  \\ ldr x0,[x0,#440]
  C child-control -> (do (arm64 C [kernel-arg 3 direct]) (arm64 C [kernel-arg 4 direct]))
  C child-argument -> (instruction C arm-load 0)
  C sys.load16 -> (instruction C branch-le 4 2034237440)  \\ ldrh w0,[x0]
  C sys.save16 -> (instruction C branch-le 4 2030043168)  \\ strh w0,[x1]
  C bswap -> (instruction C branch-le 4 3670019072)  \\ rev x0,x0
  C sys.sqrt-bits ->
    (do (instruction C arm-to-d1)
        (instruction C branch-le 4 509722656)  \\ fsqrt d0,d1
        (instruction C arm-from-d0))
  C sys.store-release -> (instruction C branch-le 4 3365927968)  \\ stlr x0,[x1]
  C sys.increment ->
    (do (instruction C branch-le 4 3361733633)  \\ ldaxr x1,[x0]
        (instruction C branch-le 4 2432697378)  \\ add x2,x1,1
        (instruction C branch-le 4 3355704322)  \\ stlxr w3,x2,[x0]
        (instruction C branch-le 4 905969571)   \\ cbnz w3,-12
        (instruction C branch-le 4 2852193248)) \\ mov x0,x1
  C sys.acquire -> (instruction C branch-le 4 2296380416)  \\ ldar w0,[x0]
  C sys.release -> (instruction C branch-le 4 2292186144)  \\ stlr w0,[x1]
  C sys.exchange ->
    (do (instruction C branch-le 4 2287991842)  \\ ldaxr w2,[x1]
        (instruction C branch-le 4 2281962528)  \\ stlxr w3,w0,[x1]
        (instruction C branch-le 4 905969603)  \\ cbnz w3,-8
        (instruction C branch-le 4 704775136)) \\ mov w0,w2
  C initial-stack -> (instruction C arm-sp)
  \\ Copy backwards only when the destination starts inside the source.
  C sys.copy-words ->
    (do (instruction C branch-le 4 3019899618)   \\ cbz x2, done
        (instruction C branch-le 4 3405840387)   \\ sub x3, x0, x1
        (instruction C branch-le 4 3942780031)   \\ cmp x3, x2, lsl #3
        (instruction C branch-le 4 1409286338)   \\ b.hs forward
        (instruction C branch-le 4 4043310146)   \\ subs x2, x2, #1
        (instruction C branch-le 4 4167202851)   \\ ldr x3, [x1, x2, lsl #3]
        (instruction C branch-le 4 4163008515)   \\ str x3, [x0, x2, lsl #3]
        (instruction C branch-le 4 1426063265)   \\ b.ne backward
        (instruction C branch-le 4 335544335)    \\ b done
        (instruction C branch-le 4 4043313247)   \\ cmp x2, #4
        (instruction C branch-le 4 1409286435)   \\ b.lo single
        (instruction C branch-le 4 2831237155)   \\ ldp x3, x16, [x1], #16
        (instruction C branch-le 4 2827042819)   \\ stp x3, x16, [x0], #16
        (instruction C branch-le 4 2831237155)   \\ ldp x3, x16, [x1], #16
        (instruction C branch-le 4 2827042819)   \\ stp x3, x16, [x0], #16
        (instruction C branch-le 4 3506442306)   \\ sub x2, x2, #4
        (instruction C branch-le 4 4043313247)   \\ cmp x2, #4
        (instruction C branch-le 4 1426063170)   \\ b.hs pair
        (instruction C branch-le 4 3019899042)   \\ cbz x2, done
        (instruction C branch-le 4 4164977699)   \\ ldr x3, [x1], #8
        (instruction C branch-le 4 4160783363)   \\ str x3, [x0], #8
        (instruction C branch-le 4 4043310146)   \\ subs x2, x2, #1
        (instruction C branch-le 4 1426063265)   \\ b.ne single
        (instruction C branch-le 4 706675680))   \\ mov w0, wzr
  C sys.fill-words ->
    (do (instruction C branch-le 4 4043313247)   \\ cmp x2, #4
        (instruction C branch-le 4 1409286339)   \\ b.lo tail
        (instruction C branch-le 4 2827027457)   \\ stp x1, x1, [x0], #16
        (instruction C branch-le 4 2827027457)   \\ stp x1, x1, [x0], #16
        (instruction C branch-le 4 3506442306)   \\ sub x2, x2, #4
        (instruction C branch-le 4 4043313247)   \\ cmp x2, #4
        (instruction C branch-le 4 1426063234)   \\ b.hs fill
        (instruction C branch-le 4 3019899010)   \\ cbz x2, exit
        (instruction C branch-le 4 4160783361)   \\ str x1, [x0], #8
        (instruction C branch-le 4 4043310146)   \\ subs x2, x2, #1
        (instruction C branch-le 4 1426063297)   \\ b.ne rest
        (instruction C branch-le 4 706675680))   \\ mov w0, wzr
  C sys.save -> (instruction C arm-store-pointer)
  C sys.word -> (instruction C branch-le 4 4181721088)  \\ ldr x0,[x0]
  C sys.invoke -> (instruction C branch-le 4 3594452992)  \\ blr x0
  C sys.ccall -> (instruction C branch-le 4 3594453184)  \\ blr x6
  C [c-import Name] ->
    (let At (core.reserve C 4)  \\ adr x16,slot
         _ (core.code.imports-> C [[Name At] | (core.code.imports C)])
         _ (instruction C branch-le 4 4181721616)  \\ ldr x16,[x16]
      (instruction C branch-le 4 3594453504))  \\ blr x16
  _ [c-direct N] -> (= N 1)
  C [c-entry N] ->
    (do (arm64 C enter) (if (> N 1) (arm-c-args C 1 (- N 1)) skip))
  C [c-return N] ->
    (do (if (> N 2) (arm64 C [discard (- N 2)]) skip) (arm64 C leave))
  C sys.cache-info -> (instruction C branch-le 4 3577413664)  \\ mrs x0,ctr_el0
  C sys.clean -> (instruction C branch-le 4 3574299424)  \\ dc cvau,x0
  C sys.invalidate -> (instruction C branch-le 4 3574297888)  \\ ic ivau,x0
  C sys.barrier -> (instruction C branch-le 4 3573758879)  \\ dsb ish
  C sys.publish -> (do (arm64 C sys.barrier) (instruction C branch-le 4 3573759967))  \\ isb
  C [kernel-arg Reg direct] -> (arm64 C [direct mov Reg 0])
  C [kernel-arg Reg] -> (instruction C branch-le 4 (+ 4165011424 Reg))
  C sys.thread -> (instruction C branch-le 4 3577466944)  \\ mrs x0,tpidr_el0
  C sys.set-thread -> (instruction C branch-le 4 3575369792)  \\ msr tpidr_el0,x0
  C sys.kernel -> (do (arm64 C [direct mov 8 6]) (instruction C arm-svc))
  C [kernel N _] -> (do (instruction C arm-movz 8 N) (instruction C arm-svc))
  C [variant Tag T] -> (do (if (= T pair) skip (instruction C arm-movz 2 0))
                           (instruction C arm-movz 3 Tag))
  C tag -> (instruction C arm-tag)
  C save-tag -> (instruction C arm-save-tag)
  C [slot tagged I] -> (do (arm64 C [slot pair I])
                          (instruction C arm-load-tag (+ I 1)))
  C view -> (instruction C arm-view)
  C zeros -> (instruction C arm-zeros)
  \\ Unsigned scaled offsets. The checker aligns At and bounds it below 4096.
  C [read-field At W] -> (arm64 C [read-field At W 0])
  C [write-field At W] -> (arm64 C [write-field At W 1])
  C [read-field At W Base] ->
    (instruction C branch-le 4 (+ (cases (= W 1) 960495616 (= W 4) 3107979264 true 4181721088)
                                 (* 32 (field-base Base)) (* At (/ 1024 W))))
  C [write-field At W Base] ->
    (instruction C branch-le 4 (+ (cases (= W 1) 956301312 (= W 4) 3103784960 true 4177526784)
                                 (* 32 (field-base Base)) (* At (/ 1024 W))))
  C [field-index W] -> (instruction C branch-le 4 (+ 2332033056 (cases (= W 1) 0 (= W 4) 2048 true 3072)))
  C [scratch N] -> (do (instruction C arm-sp) (instruction C arm-movz 2 N))
  C check-index -> (do (instruction C arm-check-index) (arm-bounds C))
  C keep-left -> (instruction C arm-keep-left)
  \\ Pop base and length. Subtracting the byte offset must not borrow,
  \\ and the remaining unsigned length must cover the full load.
  C [load-le K] ->
    (do (instruction C branch-le 4 2831223777)              \\ ldp x1,x2,[sp],#16
        (instruction C branch-le 4 3942645826)              \\ subs x2,x2,x0
        (instruction C branch-le 4 (+ 4198508608 (* K 65536)))  \\ ccmp x2,#K,#0,hs
        (instruction C branch-le 4 1409286210)              \\ b.hs +8
        (arm-fail C "byte range out of bounds")              \\ brk
        (instruction C branch-le 4 (cases (= K 2) 2019584032 (= K 4) 3093325856 (= K 8) 4167067680)))
  C [project K] -> (do (instruction C branch-le 4 889192515) (instruction C arm-movz 0 K))  \\ cbnz w3,+8
  C [load-view Op] -> (do (instruction C arm-pop) (arm-indexed C Op))
  C store-usize -> (do (instruction C branch-le 4 2852127715) (instruction C arm-restore-pair)
                       (instruction C branch-le 4 4162942979))  \\ str x3,[x0,x1,lsl #3]
  C store-i32 -> (do (instruction C arm-to-w3) (instruction C arm-restore-pair)
                     (instruction C branch-le 4 3089201155))  \\ str w3,[x0,x1,lsl #2]
  C [write-byte I] ->
    (do (instruction C arm-stack 4181722082 I)
        (instruction C branch-le 4 941713472))  \\ strb w0,[x2,x1]
  C [length-slot I] -> (instruction C arm-stack 4181723104 I)  \\ ldr x0,[sp,#16*I+8]
  C [indexed at] -> (arm-indexed C at)
  C [indexed Op I] -> (do (instruction C arm-stack 4181722081 I)  \\ ldr x1,[sp,#16*I]
                          (arm-indexed C Op))
  C store-byte -> (do (instruction C arm-to-w3) (instruction C arm-restore-pair)
                      (instruction C arm-store-byte))
  C [binary float Op] -> (arm-float C Op)
  C join -> (do (instruction C arm-to-x2) (instruction C arm-view))
  C second -> (instruction C arm-second)
  C [save-pair N] ->
    (do (arm64 C [count N])
        (instruction C branch-le 4 2847869921))  \\ stp x1,x2,[sp,#-16]!
  C save-pair -> (instruction C arm-save-pair)
  C restore-pair -> (instruction C arm-restore-pair)
  C wide-argument -> C
  C [wide H L] -> (immediate C H L)
  C [convert i64 float] ->
    (do (instruction C branch-le 4 2657222656)  \\ signed i64 to binary64
        (instruction C arm-from-d0))
  C [convert T U] ->
    (cases (and (= (core.bits U) 64) (< (core.bits T) 64) (core.signed? T))
           (instruction C arm-sxtw)
           (and (= (core.bits T) 64) (= (core.bits U) 32)) (instruction C arm-truncate)
           true (arm-narrow C U))
  _ second-cursor? -> true
  _ cache-loop? -> false
  C [shift T Op N] ->
    (do (instruction C branch-le 4 (arm-shift Op N (if (= (core.bits T) 64) 64 32)))
        (arm-narrow C T))
  C [mask T shl N] ->
    (let Width (if (= (core.bits T) 64) 64 32)
         Run (- Width N)
      (do (instruction C branch-le 4 (shift-word 301989888 Width Run (- Run 1)))
          (arm-narrow C T)))
  C [mask T M] ->
    (do (instruction C branch-le 4 (+ 1392508928 (* 1024 (mask-top M))))
        (arm-narrow C T))
  C [adjust T Op N] ->
    (do (arm-compare C T N)
        (instruction C arm-cset (arm-condition Op (core.signed? T))))
    where (element? Op [eq lt le gt ge])
  C [adjust T Op N] ->
    (do (instruction C branch-le 4 (arm-logical T Op N)) (arm-narrow C T))
    where (element? Op [band bor bxor])
  C [adjust T Op N] ->
    (do (instruction C arm-sized (if (= (core.bits T) 64) 1 0)
                     (+ (if (= Op add) 285212672 1358954496) (* N 1024)))
        (arm-narrow C T))
  C [binary T Op] -> (arm-checked C T Op)
    where (element? Op [checked-add checked-sub checked-mul])
  C [binary T Op] ->
    (do (arm-op C Op (core.signed? T) (if (= (core.bits T) 64) 1 0))
        (arm-narrow C T))
  C [check-array N] -> (do (instruction C arm-check-array N) (arm-bounds C))
  C fetch-indexed -> (instruction C arm-fetch-indexed)
  C store-indexed -> (instruction C arm-store-indexed)
  C fetch -> (instruction C arm-fetch)
  C fetch-usize -> (instruction C branch-le 4 4181721120)  \\ ldr x0,[x1]
  C store -> (instruction C arm-store)
  C store-pointer -> (instruction C arm-store-pointer)
  C indirect -> (do (instruction C arm-load-pointer) (instruction C arm-indirect))
  C argument -> C
  C [status N] -> (immediate C 0 N)
  C argc -> (instruction C arm-argc)
  C exit -> (do (instruction C arm-movz 8 94) (instruction C arm-svc))
  C [loop-adjust Op N] ->
    (instruction C branch-le 4 (+ (if (= Op add) 2432696650 3506438474) (* N 1024)))  \\ x10 +/- imm
  C cursor-enter -> (instruction C arm-stack 4181722091 1)  \\ ldr x11,[sp,#16]
  C cursor-left -> (arm64 C [r-left 11])
  C loop-left -> (arm64 C [r-left 10])
  C cursor-get -> (instruction C branch-le 4 2852848608)  \\ mov x0,x11
  C cursor-put -> (instruction C branch-le 4 2852127723)  \\ mov x11,x0
  C loop-enter -> (arm64 C loop-put)
  C loop-put -> (instruction C branch-le 4 2852127722)  \\ mov x10,x0
  C loop-get -> (instruction C branch-le 4 2852783072)  \\ mov x0,x10
  C enter -> (instruction C arm-enter)
  C leaf-return -> (instruction C arm-ret)
  \\ LDP post-index counts signed doublewords. The first slot
  \\ holds the saved link and the remaining ones hold arguments.
  C [leave N] ->
    (do (instruction C branch-le 4 (+ 2831252449 (* 65536 (- N 1))))
        (instruction C arm-ret))
  C leave -> (do (instruction C arm-unlink) (instruction C arm-ret))
  C save -> (instruction C arm-save)
  C [discard K] -> (instruction C branch-le 4 (+ 2432697343 (* K 16384)))  \\ add sp,sp,#16*K
  C pop -> (instruction C arm-pop)
  C [literal N] -> (immediate C 0 N)
  C restore -> (instruction C arm-restore)
  C [replace T I] -> (do (instruction C arm-replace I)
                         (if (= T pair) (instruction C arm-replace-second I) skip))
  \\ LDP x0,x2,[sp,#16*I] uses a signed seven-bit count of eight-byte units.
  C [left-slot I] -> (instruction C arm-stack 4181722081 I)  \\ ldr x1,[sp,#16*I]
  C [slot pair I] -> (instruction C branch-le 4 (+ 2839546848 (* I 65536)))
    where (and (>= I 0) (< I 32))
  C [slot T I] -> (do (instruction C arm-load I)
                      (if (= T pair) (instruction C arm-load-second I) skip))
  C [count N] -> (instruction C arm-movz 2 N) where (< N 65536)
  C [count N] -> (do (immediate C 0 N) (instruction C arm-to-x2))
  C [write Fd | _] -> (do (instruction C arm-movz 0 Fd)
                      (instruction C arm-movz 8 64) (instruction C arm-svc))
  C [hole [jt-range T Last]] ->
    (let W (if (= (core.bits T) 64) 2147483648 0)
         _ (instruction C branch-le 4 (+ W (+ 1895825439 (* Last 1024))))
         At (core.reserve C 4)
      (do (instruction C arm-adr 1 16)
          (instruction C branch-le 4 3097516064)  \\ ldrsw x0,[x1,w0,uxtw #2]
          (instruction C branch-le 4 2332033056)  \\ add x0,x1,x0
          (instruction C branch-le 4 3592355840)  \\ br x0
          At))
  C [hole [compare T _ literal N]] -> (do (arm-compare C T N) (core.reserve C 4))
  C [hole [compare T _]] ->
    (do (instruction C arm-cmp (if (= (core.bits T) 64) 1 0)) (core.reserve C 4))
  C [hole interrupted] -> (do (instruction C arm-eintr) (core.reserve C 4))
  C [hole failed] -> (do (instruction C arm-test) (core.reserve C 4))
  C advance -> (do (instruction C arm-advance) (instruction C arm-remaining))
  C [hole _] -> (core.reserve C 4)
  C [patch Kind At To] ->
    (core.patched C At 4 (arm-fix (core.code.buffer C) At Kind (- To At)))))
