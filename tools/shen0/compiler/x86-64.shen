(shen.x.namespace shen0.machine
  (use shen0 => core)
  (use shen-jit)
  (externals (external shen0.instructions))
  (externals [i32])

\\ System V x86-64. rax holds results, rdi the argument.
(define x-narrow
  C i8 -> (instruction C x-sxtb)
  C u8 -> (instruction C x-uxtb)
  C i16 -> (instruction C x-sxth)
  C u16 -> (instruction C x-uxth)
  _ _ -> skip)

(define x-condition
  eq _ -> 4
  lt Signed -> (if Signed 12 2)
  le Signed -> (if Signed 14 6)
  gt Signed -> (if Signed 15 7)
  ge Signed -> (if Signed 13 3))

\\ Group 1 with sign-extended imm8, otherwise accumulator and imm32.
(define x-adjust
  C T Op 0 -> (x-direct C [zero T 0])
    where (element? Op [eq lt le gt ge])
  C T Op N ->
    (let Wide (= (core.bits T) 64)
         Group (cases (= Op add) 0 (= Op bor) 1 (= Op band) 4
                      (= Op sub) 5 (= Op bxor) 6 true 7)
         Bits (* Group 8)
      (if (< N 128)
          (instruction C x-sized Wide 3 (x-three 131 (+ 192 Bits) N))
          (instruction C x-sized Wide 5 (x-two (+ 5 Bits) N)))))

(define x-guard
  C Cond Reason ->
    (if (= (core.code.message C) [])
        (instruction C branch-le 4 (x-four Cond 2 15 11))
        (do (instruction C branch-le 2 (x-two Cond 5)) (core.defer-trap C Reason))))

\\ Replace the shared encoder's final jb +2 and ud2.
(define x-bounds
  C -> (if (= (core.code.message C) []) skip
           (do (core.next C (- (core.position C) 4)) (x-guard C 114 "index out of bounds"))))

\\ IDIV faults on zero and on MIN / -1. Test both before exchanging
\\ the numerator in rcx and divisor in rax. IDIV already clobbers rdx.
(define x-div-check
  C -> (do (instruction C branch-le 3 (x-three 72 133 192))  \\ test rax,rax
           (x-guard C 117 "division by zero")
           (instruction C branch-le 4 (x-four 72 131 248 255))  \\ cmp rax,-1
           (instruction C branch-le 2 (x-two 117 13))           \\ jne done
           (instruction C branch-le 3 (x-three 72 137 202))     \\ mov rdx,rcx
           (instruction C branch-le 3 (x-three 72 247 218))     \\ neg rdx
           (x-guard C 113 "division overflow")))

(define x-narrow-check
  C T ->
    (let Code (cases (= T i8) 190 (= T u8) 182 (= T i16) 191 true 183)
      (do (instruction C branch-le 3 (x-three 15 Code 208))     \\ movs/z edx, al/ax
          (instruction C branch-le 2 (x-two 57 208))            \\ cmp eax, edx
          (x-guard C 116 "integer overflow"))))   \\ je +2; ud2

(define x-checked
  C T Op ->
    (do (x-op C (cases (= Op checked-add) add (= Op checked-sub) sub true mul) (core.signed? T) false)
        (x-narrow-check C T))
    where (< (core.bits T) 32)
  C T checked-add ->
    (do (instruction C x-add (= (core.bits T) 64))
        (x-guard C (if (core.signed? T) 113 115) "integer overflow"))
  C T checked-sub ->
    (do (x-op C sub (core.signed? T) (= (core.bits T) 64))
        (x-guard C (if (core.signed? T) 113 115) "integer overflow"))
  C T checked-mul ->
    (if (core.signed? T)
        (do (instruction C x-mul (= (core.bits T) 64))
            (x-guard C 113 "integer overflow"))
        (do (instruction C x-sized (= (core.bits T) 64) 2 (x-two 247 225))  \\ mul ecx/rcx
            (x-guard C 115 "integer overflow"))))

(define x-op
  C Op Signed Width ->
    (do (instruction C x-cmp Width)
        (instruction C x-set (x-condition Op Signed))
        (instruction C x-uxtb))
    where (element? Op [eq lt le gt ge])
  C Op Signed Width ->
    (do (if (and (element? Op [checked-quot checked-rem]) (not (= (core.code.message C) [])))
            (x-div-check C) skip)
        (instruction C x-exchange Width)
        (if Signed (instruction C x-extend Width) (instruction C x-clear))
        (if Signed (instruction C x-sdiv Width) (instruction C x-udiv Width))
        (if (element? Op [rem checked-rem]) (instruction C x-remainder Width) skip))
    where (element? Op [quot rem checked-quot checked-rem])
  \\ RCX already holds the minuend. Subtract in place, then forward
  \\ the result to the accumulator without exchanging both inputs.
  C sub _ Width ->
    (do (instruction C x-sized Width 2 (x-two 41 193))
        (instruction C x-sized Width 2 (x-two 137 200)))
  C add  _ Width -> (instruction C x-add Width)
  C mul-high _ _ ->
    (do (instruction C branch-le 3 (x-three 72 247 225))  \\ mul rcx
        (instruction C branch-le 3 (x-three 72 137 208)))  \\ mov rax,rdx
  C mul-fold _ _ -> (x-direct C [mul-fold 1 0])
  C mul  _ Width -> (instruction C x-mul Width)
  C band _ Width -> (instruction C x-band Width)
  C bor  _ Width -> (instruction C x-bor Width)
  C bxor _ Width -> (instruction C x-bxor Width)
  C Op Signed Width ->
    (do (instruction C x-exchange Width)
        (x-ordered C Op Signed Width)))

\\ Shifts need the left operand in rax.
(define x-ordered
  C shl  _ Width -> (instruction C x-shl Width)
  C shr true  Width -> (instruction C x-sar Width)
  C shr false Width -> (instruction C x-shr Width)
  C sar  _ Width -> (instruction C x-sar Width)
  C rotl _ Width -> (instruction C x-rotl Width)
  C rotr _ Width -> (instruction C x-rotr Width))

(define x-shift-byte
  shl -> 224
  shr -> 232
  sar -> 248
  rotr -> 200)

(define x-float
  C Op ->
    (do (instruction C x-to-xmm0) (instruction C x-to-xmm1)
        (if (element? Op [fl* fl+ fl- fl/])
            (do (cases (= Op fl*) (instruction C x-fmul)
                       (= Op fl+) (instruction C x-fadd)
                       (= Op fl-) (instruction C branch-le 4 (x-four 242 15 92 193))
                       true (instruction C branch-le 4 (x-four 242 15 94 193)))
                (instruction C x-from-xmm0))
            (do (if (= Op fl<) (instruction C x-flt) (instruction C x-fgt))
                (instruction C x-set 7) (instruction C x-uxtb)))))

\\ Every site now points at the instruction start, including RIP-relative LEA.
(define x-size
  [jt-entry _] -> 4
  K -> 7 where (element? K [data data-word pointer])
  K -> 5 where (element? K [jump call leaf-return])
  _ -> 6)

(define x-test-code
  [jt-range | _] -> 7
  [taken T Op] -> (x-condition Op (core.signed? T))
  [compare T Op | _] -> (shen-jit.bit-xor 1 (x-condition Op (core.signed? T)))
  zero -> 4
  nonzero -> 5
  interrupted -> 4
  failed -> 14
  remaining -> 5)

(define x-fix
  B I [jt-entry K] D -> (branch-le B I 4 (+ D (* 4 K)))
  B I data D -> (x-data B I D)
  B I data-word D -> (x-pointer B I D)
  B I pointer D -> (x-pointer B I D)
  B I jump D -> (x-jump B I D)
  B I leaf-return _ -> (branch-le B I 5 (x-five 195 144 144 144 144))
  B I call D -> (x-call B I D)
  B I K D -> (x86-jcc B I (x-test-code K) D))

\\ A forward branch skips its own full width in the trial layout.
\\ For a back edge, measure from the two-byte instruction's end.
(define x-short?
  [jt-entry _] _ -> false
  [jt-range | _] _ -> false
  K D -> (and (>= D -126) (<= D (+ 127 (x-size K)))))

(define x-short
  C K At D ->
    (let Op (if (= K jump) 235 (+ 112 (x-test-code K)))
         Byte (shen-jit.bit-and D 255)
      (core.patched C At 2 (branch-le (core.code.buffer C) At 2 (x-two Op Byte))))
    where (and (>= D -128) (< D 128))
  _ _ At _ -> (error "short branch out of range at ~A" At))

\\ Leaf-loop invariants use r9-r11, leaving r8 for tags. D selects
\\ rax (value) or rdx (length).
(define x-cached
  C R D -> (instruction C branch-le 3 (x-three 73 139 (+ 193 R (* 8 D)))))

\\ Field loads address through rax, stores through rcx. Use disp8 where possible.
(define x-field
  C 0 [] Op Base -> (instruction C branch-le 2 (x-two Op Base))
  C 0 Prefix Op Base -> (instruction C branch-le 3 (x-three Prefix Op Base))
  C I Prefix Op Base ->
    (if (= Prefix [])
        (instruction C branch-le 3 (x-three Op (+ 64 Base) I))
        (instruction C branch-le 4 (x-four Prefix Op (+ 64 Base) I)))
    where (< I 128)
  C I [] Op Base -> (instruction C x-tail 2 (x-two Op (+ 128 Base)) I)
  C I Prefix Op Base -> (instruction C x-tail 3 (x-three Prefix Op (+ 128 Base)) I))

(define x-indexed
  C at -> (instruction C x-load-byte)
  C at-usize -> (instruction C branch-le 4 (x-four 72 139 4 193))  \\ rax <- [rcx+rax*8]
  C at-i32 -> (instruction C branch-le 3 (x-three 139 4 129)))  \\ eax <- [rcx+rax*4]

\\ System V word arguments arrive in rdi,rsi,rdx,rcx,r8,r9. The
\\ wrapper pushes rdi beside the return address, forming the first
\\ 16-byte slot. Push only middle arguments twice. After
\\ the private call and enter, [rsp+16] holds the penultimate argument.
\\ The allocator saves any r12-r15, rbx and rbp it uses, and
\\ leaf invariants occupy only volatile r9-r11.
(define x-c-args
  C 1 [R | _] ->
    (instruction C branch-le 3 (x-three (if (< R 8) 72 76) 137 (+ 199 (* 8 (shen-jit.bit-and R 7)))))
  C N [R | Rest] ->
    (let Push (+ 80 (shen-jit.bit-and R 7))
         _ (if (< R 8)
               (instruction C branch-le 2 (x-two Push Push))
               (instruction C branch-le 4 (x-four 65 Push 65 Push)))
      (x-c-args C (- N 1) Rest)))

\\ The kernel and C conventions differ at the fourth argument.
(define x-c-fourth
  C -> (instruction C branch-le 3 (x-three 76 137 209)))  \\ mov rcx,r10

\\ Reg is the ModR/M reg field, Base the register or memory operand.
(define x-rex
  Reg Base -> (+ 72 (if (< Reg 8) 0 4) (if (< Base 8) 0 1)))

(define x-fields
  Reg Base -> (+ (* 8 (shen-jit.bit-and Reg 7)) (shen-jit.bit-and Base 7)))

(define x-rr
  C Op D S ->
    (instruction C branch-le 3 (x-three (x-rex S D) Op (+ 192 (x-fields S D)))))

(define x-stack-reg
  C Op R -> (instruction C branch-le 1 (+ Op R)) where (< R 8)
  C Op R -> (instruction C branch-le 2 (x-two 65 (+ Op (- R 8)))))

(define x-copy
  _ R R -> skip
  C D A -> (x-rr C 137 D A))

\\ r12 needs a SIB byte even without an index. r13 and rbp need at least
\\ a disp8, because mod=00 and r/m=101 would be RIP relative.
(define x-address
  C Op Reg Base N ->
    (let Rex (x-rex Reg Base)
         Mode (cases (and (= N 0) (not (element? Base [5 13]))) 0
                     (and (>= N -128) (< N 128)) 64
                     true 128)
         ModRM (+ Mode (x-fields Reg Base))
         Sib (= Base 12)
         Width (if Sib 4 3)
         Prefix (if Sib (x-four Rex Op ModRM 36) (x-three Rex Op ModRM))
      (cases (= Mode 0) (instruction C branch-le Width Prefix)
             (= Mode 64) (instruction C branch-le (+ Width 1)
                           (if Sib (x-five Rex Op ModRM 36 N) (x-four Rex Op ModRM N)))
             true (instruction C x-tail Width Prefix N))))

(define x-load-narrow
  C W Reg Base N ->
    (let Rex (+ 64 (if (< Reg 8) 0 4) (if (< Base 8) 0 1))
         Mode (cases (and (= N 0) (not (element? Base [5 13]))) 0
                     (and (>= N -128) (< N 128)) 64
                     true 128)
         ModRM (+ Mode (x-fields Reg Base))
      (do (if (> Rex 64) (instruction C branch-le 1 Rex) skip)
          (if (= W 1) (instruction C branch-le 2 (x-two 15 182))
                      (instruction C branch-le 1 139))
          (instruction C branch-le 1 ModRM)
          (if (element? Base [4 12]) (instruction C branch-le 1 36) skip)
          (cases (= Mode 0) skip
                 (= Mode 64) (instruction C branch-le 1 (shen-jit.bit-and N 255))
                 true (instruction C branch-le 4 N)))))

(define x-self32
  C Op D ->
    (let Code (x-two Op (+ 192 (x-fields D D)))
      (if (< D 8) (instruction C branch-le 2 Code)
                  (instruction C branch-le 3 (x-two 69 Code)))))

\\ The destination can already hold either input of a commutative op.
(define x-direct
  C [literal D 0] -> (x-self32 C 49 D)
  C [zero T A] -> (if (= (core.bits T) 64) (x-rr C 133 A A) (x-self32 C 133 A))
  C [literal D N] ->
    (if (< D 8) (instruction C branch-le 5 (x-two (+ 184 D) N))
                 (instruction C x-tail 2 (x-two 65 (+ 176 D)) N))
  C [mov D A] -> (x-copy C D A)
  C [bswap D A] ->
    (do (x-copy C D A)
        (instruction C branch-le 3 (x-three (x-rex 0 D) 15 (+ 200 (shen-jit.bit-and D 7)))))
  C [shift D A Op N] ->
    (let Mod (+ (x-shift-byte Op) (shen-jit.bit-and D 7))
         Rex (x-rex 0 D)
      (do (x-copy C D A)
          (if (= N 1)
              (instruction C branch-le 3 (x-three Rex 209 Mod))
              (instruction C branch-le 4 (x-four Rex 193 Mod N)))))
  C [read-field W D A N] -> (x-load-narrow C W D A N)
  C [mul-fold A B] ->
    (do (x-copy C 0 B)
        (x-rr C 247 A 4)   \\ mul A (F7 /4)
        (x-rr C 49 0 2))   \\ xor rax,rdx
  C [bxor A [sys.word B N]] -> (x-direct C [bxor 0 A [sys.word B N]])
  C [bxor D A [sys.word B N]] -> (do (x-copy C D A) (x-address C 51 D B N))
  C [add A [sys.word B N]] ->
    (do (x-copy C 0 A) (x-address C 3 0 B N))
  C [binary Op D A B] ->
    (let Code (cases (= Op add) 1 (= Op sub) 41 (= Op band) 33 (= Op bor) 9 (= Op bxor) 49)
      (if (and (= D B) (not (= Op sub)))
          (x-rr C Code D A)
          (do (x-copy C D A) (x-rr C Code D B))))
  C [adjust Op D A N] -> (x-address C 141 D A (if (= Op sub) (- 0 N) N))
  C [sys.word D A N] -> (x-address C 139 D A N)
  C [sys.save S A N] -> (x-address C 137 S A N)
  C [compare A [sys.word B N]] -> (x-address C 59 A B N)
  C [compare literal [sys.word B N] M] ->
    (if (< M 128)
        (do (x-address C 131 7 B N) (instruction C branch-le 1 M))
        (do (x-address C 129 7 B N) (instruction C branch-le 4 M)))
  C [compare A B] -> (x-rr C 57 A B)
  C [compare literal A 0] -> (x-rr C 133 A A)
  C [compare literal A N] ->
    (let Rex (x-rex 0 A)
         ModRM (+ 192 (x-fields 7 A))
      (if (< N 128)
          (instruction C branch-le 4 (x-four Rex 131 ModRM N))
          (instruction C x-tail 3 (x-three Rex 129 ModRM) N)))
  \\ Only ZF is used. Test a byte when the mask fits, with REX
  \\ even for registers 4..7 to select spl..dil instead of ah..bh.
  C [mask 0 M] -> (instruction C branch-le 2 (x-two 168 M)) where (< M 256)
  C [mask A M] ->
    (let Op (x-three 246 (+ 192 (x-fields 0 A)) M)
      (if (< A 4)
          (instruction C branch-le 3 Op)
          (instruction C branch-le 4 (x-two (if (< A 8) 64 65) Op))))
    where (< M 256)
  C [mask 0 M] -> (instruction C branch-le 5 (x-two 169 M))
  C [mask A M] ->
    (let Op (x-two 247 (+ 192 (x-fields 0 A)))
      (if (< A 8)
          (instruction C x-tail 2 Op M)
          (instruction C x-tail 3 (x-two 65 Op) M))))

\\ SSE2. Keep four lane pairs in xmm0..3 and scratch in xmm4..5.
\\ All six are volatile even on Windows. MOVDQU accepts unaligned
\\ input and key addresses. The first shuffle swaps the input words,
\\ the second puts their keyed high halves in the low positions for
\\ PMULUDQ. Each PADDQ adds one contribution to the lane pair.
(define x-mix
  C R ->
    (do (instruction C branch-le 5 (x-five 243 15 111 102 (* 16 R)))  \\ movdqu xmm4,[rsi+16*R]
        (instruction C branch-le 5 (x-five 243 15 111 106 (* 16 R)))  \\ movdqu xmm5,[rdx+16*R]
        (instruction C branch-le 4 (x-four 102 15 239 236))           \\ pxor xmm5,xmm4
        (instruction C branch-le 5 (x-five 102 15 112 228 78))        \\ pshufd xmm4,xmm4,4e
        (instruction C branch-le 4 (x-four 102 15 212 (+ 196 (* 8 R))))
        (instruction C branch-le 5 (x-five 102 15 112 229 245))       \\ pshufd xmm4,xmm5,f5
        (instruction C branch-le 4 (x-four 102 15 244 229))           \\ pmuludq xmm4,xmm5
        (instruction C branch-le 4 (x-four 102 15 212 (+ 196 (* 8 R))))))

(define x-accumulators
  C Op ->
    (map (/. R (instruction C branch-le 5 (x-five 243 15 Op (+ 71 (* R 8)) (* R 16)))) [0 1 2 3]))

(define x86-64
  C sys.mix-stripes ->
    (let _ (x-accumulators C 111)
         Loop (core.position C)
      (do (map (/. R (x-mix C R)) [0 1 2 3])
          (instruction C branch-le 4 (x-four 72 131 198 64))  \\ add rsi,64
          (instruction C branch-le 4 (x-four 72 131 194 8))   \\ add rdx,8
          (instruction C branch-le 3 (x-three 73 255 202))    \\ dec r10
          (instruction C branch-le 2 (x-two 15 133))          \\ jne stripe
          (instruction C branch-le 4 (- Loop (+ 4 (core.position C))))
          (x-accumulators C 127)
          (x-self32 C 49 0)))
  C halt -> (instruction C branch-le 2 (x-two 15 11))
  _ [compact? K D] -> (x-short? K D)
  C [compact Op] ->
    (let At (x86-64 C Op)
         _ (core.next C (+ At 2))
      [compact At])
  C [patch leaf-return [compact At] _] ->
    (core.patched C At 2 (branch-le (core.code.buffer C) At 2 (x-two 195 144)))
  C [patch K [compact At] To] -> (x-short C K At (- To (+ At 2)))
  C [direct | Op] -> (x-direct C Op)
  C [hole [direct | Op]] -> (do (x-direct C Op) (core.reserve C 6))
  C registers -> [(if (= (core.code.invariants C) []) [9 10 11] []) [3 5 14 15 13 12] false]
  C [r-param R I] -> (instruction C x-stack 4 (x-four (x-rex R 4) 139 (+ 128 (x-fields R 4)) 36) I 0)
  C [r-save [R S]] -> (do (x-stack-reg C 80 R) (x-stack-reg C 80 S))
  C [r-restore [R S]] -> (do (x-stack-reg C 88 S) (x-stack-reg C 88 R))
  C [r-save R] -> (x86-64 C [r-save [R R]])
  C [r-restore R] -> (x86-64 C [r-restore [R R]])
  C [r-bind R] -> (x-copy C R 0)
  C [r-load R] -> (x-copy C 0 R)
  C [r-left R] -> (x-copy C 1 R)
  C signal-frame -> (instruction C branch-le 3 (x-three 72 137 215))  \\ mov rdi,rdx
  C sys.pc -> (instruction C x-tail 3 (x-three 72 139 128) 168)  \\ RIP
  C child-control -> (do (x86-64 C [kernel-arg 3 direct]) (x86-64 C [kernel-arg 4 direct]))
  C child-argument -> (do (instruction C x-load 0) (instruction C x-wide-argument))
  C sys.load16 -> (instruction C branch-le 3 (x-three 15 183 0))  \\ movzx eax,word [rax]
  C sys.save16 -> (instruction C branch-le 3 (x-three 102 137 1))  \\ mov [rcx],ax
  C bswap -> (instruction C branch-le 3 (x-three 72 15 200))  \\ bswap rax
  C sys.sqrt-bits ->
    (do (instruction C x-to-xmm1)
        (instruction C branch-le 4 (x-four 242 15 81 193))  \\ sqrtsd xmm0,xmm1
        (instruction C x-from-xmm0))
  C sys.store-release -> (instruction C branch-le 3 (x-three 72 137 1))
  C sys.increment ->
    (do (instruction C branch-le 3 (x-three 72 137 193))  \\ mov rcx,rax
        (instruction C branch-le 1 184)
        (instruction C branch-le 4 1)
        (instruction C branch-le 1 240)
        (instruction C branch-le 4 (x-four 72 15 193 1)))  \\ lock xadd [rcx],rax
  C sys.acquire -> (instruction C branch-le 2 (x-two 139 0))
  C sys.release -> (instruction C branch-le 2 (x-two 137 1))
  C sys.exchange -> (instruction C branch-le 2 (x-two 135 1))  \\ xchg [rcx],eax
  \\ CPUID serializes: the processor fetches again what follows it.
  C sys.publish ->
    (do (x-stack-reg C 80 3)                        \\ push rbx
        (x-self32 C 49 0)                           \\ xor eax,eax
        (instruction C branch-le 2 (x-two 15 162))  \\ cpuid
        (x-stack-reg C 88 3)                        \\ pop rbx
        (x-self32 C 49 0))                          \\ xor eax,eax
  C initial-stack -> (do (instruction C x-sp) (instruction C x-wide-argument))
  \\ Copy backwards only when the destination starts inside the source.
  \\ For short forward copies and fills the scalar loop avoids REP
  \\ startup. Both paths leave the direction flag clear.
  C sys.copy-words ->
    (do (instruction C branch-le 3 (x-three 72 137 248))    \\ movq %rdi,%rax
        (instruction C branch-le 3 (x-three 72 41 240))     \\ subq %rsi,%rax
        (instruction C branch-le 4 (x-four 72 193 232 3))   \\ shrq $3,%rax
        (instruction C branch-le 3 (x-three 72 57 208))     \\ cmpq %rdx,%rax
        (instruction C branch-le 2 (x-two 115 15))          \\ jae forward
        (instruction C branch-le 3 (x-three 72 255 202))    \\ decq %rdx
        (instruction C branch-le 4 (x-four 72 139 4 214))   \\ movq (%rsi,%rdx,8),%rax
        (instruction C branch-le 4 (x-four 72 137 4 215))   \\ movq %rax,(%rdi,%rdx,8)
        (instruction C branch-le 2 (x-two 117 243))         \\ jne backward
        (instruction C branch-le 2 (x-two 235 37))          \\ jmp copied
        (instruction C branch-le 4 (x-four 72 131 250 16))  \\ cmpq $16,%rdx
        (instruction C branch-le 2 (x-two 114 8))           \\ jb shortcopy
        (instruction C branch-le 3 (x-three 72 137 209))    \\ movq %rdx,%rcx
        (instruction C branch-le 3 (x-three 243 72 165))    \\ rep movsq
        (instruction C branch-le 2 (x-two 235 23))          \\ jmp copied
        (instruction C branch-le 2 (x-two 49 201))          \\ xorl %ecx,%ecx
        (instruction C branch-le 3 (x-three 72 133 210))    \\ testq %rdx,%rdx
        (instruction C branch-le 2 (x-two 116 16))          \\ je copied
        (instruction C branch-le 4 (x-four 72 139 4 206))   \\ movq (%rsi,%rcx,8),%rax
        (instruction C branch-le 4 (x-four 72 137 4 207))   \\ movq %rax,(%rdi,%rcx,8)
        (instruction C branch-le 3 (x-three 72 255 193))    \\ incq %rcx
        (instruction C branch-le 3 (x-three 72 57 209))     \\ cmpq %rdx,%rcx
        (instruction C branch-le 2 (x-two 117 240))         \\ jne word
        (x-self32 C 49 0))         \\ xorl %eax,%eax
  C sys.fill-words ->
    (do (instruction C branch-le 4 (x-four 72 131 250 4))   \\ cmpq $4,%rdx
        (instruction C branch-le 2 (x-two 114 58))          \\ jb shortfill
        (instruction C branch-le 3 (x-three 72 129 250))    \\ cmpq $256,%rdx
        (instruction C branch-le 4 256)
        (instruction C branch-le 2 (x-two 115 38))          \\ jae longfill
        (instruction C branch-le 5 (x-five 102 72 15 110 198))  \\ movq %rsi,%xmm0
        (instruction C branch-le 4 (x-four 102 15 108 192)) \\ punpcklqdq %xmm0,%xmm0
        (instruction C branch-le 4 (x-four 72 131 234 4))   \\ subq $4,%rdx
        (instruction C branch-le 4 (x-four 243 15 127 7))   \\ movdqu %xmm0,(%rdi)
        (instruction C branch-le 5 (x-five 243 15 127 71 16))   \\ movdqu %xmm0,16(%rdi)
        (instruction C branch-le 4 (x-four 72 131 199 32))  \\ addq $32,%rdi
        (instruction C branch-le 4 (x-four 72 131 234 4))   \\ subq $4,%rdx
        (instruction C branch-le 2 (x-two 115 237))         \\ jae fill
        (instruction C branch-le 4 (x-four 72 131 194 4))   \\ addq $4,%rdx
        (instruction C branch-le 2 (x-two 235 11))          \\ jmp shortfill
        (instruction C branch-le 3 (x-three 72 137 209))    \\ longfill: movq %rdx,%rcx
        (instruction C branch-le 3 (x-three 72 137 240))    \\ movq %rsi,%rax
        (instruction C branch-le 3 (x-three 243 72 171))    \\ rep stosq
        (instruction C branch-le 2 (x-two 235 14))          \\ jmp filled
        (instruction C branch-le 3 (x-three 72 133 210))    \\ testq %rdx,%rdx
        (instruction C branch-le 2 (x-two 116 9))           \\ je filled
        (instruction C branch-le 3 (x-three 72 255 202))    \\ decq %rdx
        (instruction C branch-le 4 (x-four 72 137 52 215))  \\ movq %rsi,(%rdi,%rdx,8)
        (instruction C branch-le 2 (x-two 117 247))         \\ jne store
        (x-self32 C 49 0))         \\ xorl %eax,%eax
  C sys.save -> (instruction C branch-le 3 (x-three 72 137 1))
  C sys.word -> (instruction C branch-le 3 (x-three 72 139 0))
  C sys.invoke -> (instruction C branch-le 2 (x-two 255 208))
  C sys.ccall ->
    (do (x-c-fourth C) (instruction C branch-le 3 (x-three 65 255 211)))  \\ call r11
  C [c-import Name] ->
    (let At (core.position C)
         _ (core.code.imports-> C [[Name At] | (core.code.imports C)])
         _ (instruction C branch-le 2 (x-two 255 21))  \\ call [rip+disp32]
      (core.reserve C 4))
  _ [c-direct N] -> (= N 1)
  C [c-entry N] ->
    (do (x86-64 C enter) (if (> N 1) (x-c-args C (- N 1) [6 2 1 8 9]) skip))
  C [c-return N] ->
    (do (if (> N 2) (x86-64 C [discard (- N 2)]) skip) (x86-64 C leave))
  \\ rdi, rsi, rdx, r10, r8, r9 and optionally the call target in r11.
  C [kernel-arg I direct] -> (x-copy C (nth (+ I 1) [7 6 2 10 8 9 11]) 0)
  C [kernel-arg I] ->
    (let R (nth (+ I 1) [95 94 90 90 88 89 91])
      (if (< I 3)
          (instruction C branch-le 2 (x-two R R))
          (instruction C branch-le 4 (x-four 65 R 65 R))))
  C sys.thread ->  \\ mov rax,fs:[32]
    (do (instruction C branch-le 4 (x-four 100 72 139 4))
        (instruction C branch-le 1 37)
        (instruction C branch-le 4 32))
  C sys.set-thread -> (do (instruction C branch-le 3 (x-three 72 137 198))  \\ mov rsi,rax
                          (instruction C branch-le 1 191) (instruction C branch-le 4 4098)
                          (x86-64 C [kernel 0 158]))  \\ arch_prctl(ARCH_SET_FS,p)
  C sys.kernel -> (do (instruction C branch-le 3 (x-three 68 137 216))  \\ mov eax,r11d
                      (instruction C x-syscall))
  C [kernel _ N] -> (do (instruction C x-literal N) (instruction C x-syscall))
  C [variant Tag T] -> (do (if (= T pair) skip (instruction C x-clear))
                           (instruction C x-variant Tag))
  C tag -> (instruction C x-tag)
  C save-tag -> (do (instruction C x-push-tag) (instruction C x-push-tag))
  C [slot tagged I] -> (do (x86-64 C [slot pair I])
                          (instruction C x-load-tag (+ I 1)))
  C view -> (instruction C x-view)
  C zeros -> (do (instruction C x-zero) (instruction C x-zero))
  C [read-field I 8 loop-get] -> (x-field C I 72 139 7)
  C [write-field I 8 loop-get] -> (x-field C I 72 137 7)
  C [read-field I 1] -> (x-field C I 15 182 0)  \\ movzx eax,byte [rax+I]
  C [write-field I 1] -> (x-field C I [] 136 1)
  C [read-field I W] -> (x-field C I (if (= W 8) 72 []) 139 0)
  C [write-field I W] -> (x-field C I (if (= W 8) 72 []) 137 1)
  C [field-index W] ->
    (instruction C branch-le 4 (x-four 72 141 4 (cases (= W 1) 1 (= W 4) 129 true 193)))
  C [scratch N] -> (do (instruction C x-sp) (instruction C x-count N))
  C check-index -> (do (instruction C x-check-index) (x-bounds C))
  C keep-left -> (instruction C x-keep-left)
  \\ Reject an offset past the end or a short remainder before reading.
  C [load-le K] ->
    (do (instruction C branch-le 5 (x-five 89 90 72 41 194))  \\ pop rcx; pop rdx; sub rdx,rax
        (instruction C x-tail 2 (x-two 114 6) (x-four 72 131 250 K))  \\ jb trap; cmp rdx,K
        (x-guard C 115 "byte range out of bounds")       \\ jae +2; ud2
        (cases (= K 2) (instruction C branch-le 4 (x-four 15 183 4 1))
               (= K 4) (instruction C branch-le 3 (x-three 139 4 1))
               (= K 8) (instruction C branch-le 4 (x-four 72 139 4 1))))
  C [project K] -> (do (instruction C branch-le 3 (x-three 69 133 192))  \\ test r8d,r8d
                       (instruction C branch-le 2 (x-two 117 5)) (instruction C x-literal K))
  C [load-view Op] -> (do (instruction C branch-le 2 (x-two 89 90)) (x-indexed C Op))
  C store-usize -> (do (instruction C branch-le 3 (x-three 72 137 198)) (instruction C x-restore-pair)
                       (instruction C branch-le 4 (x-four 72 137 52 200)))  \\ [rax+rcx*8] <- rsi
  C store-i32 -> (do (instruction C x-to-esi) (instruction C x-restore-pair)
                     (instruction C branch-le 3 (x-three 137 52 136)))  \\ [rax+rcx*4] <- esi
  C [cache R I Offset T] ->
    (let Prefix (if (or (= T pair) (= (core.bits T) 64)) 76 68)
      (instruction C x-stack 4 (x-four Prefix 139 (+ 140 (* 8 R)) 36) I Offset))
  C [cached-left R] -> (x-cached C R 1)
  C [left-slot I] -> (instruction C x-stack 4 (x-four 72 139 140 36) I 0)
  C [cached R] -> (x-cached C R 0)
  C [cached-pair R] -> (do (x-cached C R 0) (x-cached C (+ R 1) 2))
  C [cached-indexed Op R] ->
    (cases (= Op at) (instruction C branch-le 5 (x-five 65 15 182 4 (+ R 1)))
           (= Op at-usize) (instruction C branch-le 4 (x-four 73 139 4 (+ 193 R)))
           (= Op at-i32) (instruction C branch-le 4 (x-four 65 139 4 (+ 129 R))))
  C [hole [compare T Op literal N]] -> (do (x-adjust C T Op N) (core.reserve C 6))
  C [hole [compare T _ R]] ->
    (do (instruction C branch-le 3 (x-three (if (= (core.bits T) 64) 73 65) 59 (+ 193 R)))
        (core.reserve C 6))  \\ cmp rax,r(9+R) or corresponding 32-bit registers
  C [write-byte I] ->
    (do (instruction C x-stack 4 (x-four 72 139 148 36) I 0)
        (instruction C branch-le 3 (x-three 136 4 10)))  \\ mov [rdx+rcx],al
  C [length-slot I] -> (instruction C x-stack 4 (x-four 72 139 132 36) I 8)
  C [indexed at] -> (instruction C branch-le 4 (x-four 15 182 4 6))  \\ movzx eax,byte [rsi+rax]
  C [indexed Op I] ->
    (do (instruction C x-stack 4 (x-four 72 139 140 36) I 0)  \\ rcx <- base
        (x-indexed C Op))
  C store-byte -> (do (instruction C x-to-esi) (instruction C x-restore-pair)
                      (instruction C x-store-byte))
  C [binary float Op] -> (x-float C Op)
  C join -> (do (instruction C x-to-rdx) (instruction C x-from-rcx))
  C second -> (instruction C x-second)
  C [save-pair N] ->
    (instruction C branch-le 3 (x-three 106 N 86)) where (< N 128)  \\ push imm8; push rsi
  C [save-pair N] ->
    (do (instruction C x-count N) (instruction C branch-le 2 (x-two 82 86)))
  C save-pair -> (instruction C x-save-pair)
  C restore-pair -> (instruction C x-restore-pair)
  C wide-argument -> (instruction C x-wide-argument)
  C [wide 0 0] -> (x-self32 C 49 0)
  C [wide 0 L] -> (instruction C x-literal L)  \\ writing eax clears the high half
  C [wide 4294967295 L] -> (instruction C x-tail 3 (x-three 72 199 192) L)
    where (>= L 2147483648)
  C [wide H L] -> (instruction C x-wide H L)
  C [convert i64 float] ->
    (do (instruction C branch-le 5 (x-five 242 72 15 42 192))  \\ signed i64 to binary64
        (instruction C x-from-xmm0))
  C [convert T U] ->
    (cases (and (= (core.bits U) 64) (< (core.bits T) 64) (core.signed? T))
           (instruction C x-sxtw)
           (and (= (core.bits T) 64) (= (core.bits U) 32)) (instruction C x-truncate)
           true (x-narrow C U))
  _ second-cursor? -> false
  _ cache-loop? -> true
  C [shift T Op N] ->
    (let Mod (x-shift-byte Op)
         _ (if (= N 1)
               (instruction C x-sized (= (core.bits T) 64) 2 (x-two 209 Mod))
               (instruction C x-sized (= (core.bits T) 64) 3 (x-three 193 Mod N)))
      (x-narrow C T))
  C [mask T shl N] ->
    (let Wide (= (core.bits T) 64)
         K (shen-jit.shift-left 1 N)
      (if (<= K 128)
          (instruction C x-sized Wide 3 (x-three 131 224 (- 256 K)))
          (instruction C x-sized Wide 5 (x-two 37 (- 4294967296 K)))))
  C [mask T M] ->  \\ AND eax clears the upper half too.
    (do (x-adjust C i32 band M) (x-narrow C T))
  C [adjust T Op N] ->
    (do (x-adjust C T Op N)
        (instruction C x-set (x-condition Op (core.signed? T)))
        (instruction C x-uxtb))
    where (element? Op [eq lt le gt ge])
  C [adjust T Op N] ->
    (do (x-adjust C T Op N)
        (x-narrow C T))
  C [binary T Op] -> (x-checked C T Op)
    where (element? Op [checked-add checked-sub checked-mul])
  C [binary T Op] ->
    (do (x-op C Op (core.signed? T) (= (core.bits T) 64))
        (x-narrow C T))
  C [check-array N] -> (do (instruction C x-check-array N) (x-bounds C))
  C fetch-indexed -> (instruction C x-fetch-indexed)
  C store-indexed -> (instruction C x-store-indexed)
  C fetch -> (instruction C x-fetch)
  C fetch-usize -> (instruction C branch-le 3 (x-three 72 139 6))  \\ mov rax,[rsi]
  C store -> (instruction C x-store)
  C store-pointer -> (instruction C x-store-pointer)
  C indirect -> (instruction C x-indirect)
  C argc -> (instruction C x-argc)
  C argument -> (instruction C x-argument)
  C exit -> (do (instruction C x-literal 231) (instruction C x-syscall))
  C [loop-adjust Op N] ->
    (instruction C branch-le 4 (x-four 72 131 (if (= Op add) 199 239) N))  \\ rdi +/- imm8
  C loop-enter -> skip  \\ argument already in rdi
  C loop-put -> (instruction C x-wide-argument)
  C loop-left -> (instruction C branch-le 3 (x-three 72 137 249))  \\ mov rcx,rdi
  C loop-get -> (instruction C branch-le 3 (x-three 72 137 248))  \\ mov rax,rdi
  C enter -> (instruction C x-enter)
  C leaf-return -> (instruction C branch-le 1 195)
  C leave -> (instruction C x-leave)
  C save -> (instruction C x-save)
  C [discard K] -> (instruction C branch-le 4 (x-four 72 131 196 (* K 16)))  \\ add rsp,16*K
  C pop -> (instruction C x-pop)
  C [literal 0] -> (x-self32 C 49 0)
  C [literal N] -> (instruction C x-literal N)
  C [status N] -> (instruction C x-status N)
  C restore -> (instruction C x-restore)
  C [replace T I] -> (do (instruction C x-replace I)
                         (if (= T pair) (instruction C x-replace-second I) skip))
  C [slot pair I] -> (do (instruction C x-load I) (instruction C x-load-second I))
  C [slot T I] -> (if (= (core.bits T) 64) (instruction C x-load I) (instruction C x-load-low I))
  C [count N] -> (instruction C x-count N)
  C [write Fd | _] -> (do (instruction C x-status Fd) (instruction C x-literal 1) (instruction C x-syscall))
  C advance -> (do (instruction C x-advance) (instruction C x-remaining))
  C [hole [jt-range T Last]] ->
    (let _ (x-adjust C T gt Last)
         At (core.reserve C 6)
      (do (instruction C x-tail 3 (x-three 72 141 13) 9)  \\ lea rcx,[rip+9]
          (instruction C branch-le 4 (x-four 72 99 4 129)) \\ movsxd rax,[rcx+rax*4]
          (instruction C branch-le 3 (x-three 72 1 200))   \\ add rax,rcx
          (instruction C branch-le 2 (x-two 255 224))      \\ jmp rax
          At))
  C [hole [compare T _]] ->
    (do (instruction C x-cmp (= (core.bits T) 64)) (core.reserve C 6))
  C [hole zero] -> (do (x-self32 C 133 0) (core.reserve C 6))
  C [hole interrupted] -> (do (instruction C x-eintr) (core.reserve C 6))
  C [hole failed] -> (do (instruction C x-failed) (core.reserve C 6))
  C [hole Kind] -> (core.reserve C (x-size Kind))
  C [patch Kind At To] ->
    (core.patched C At (x-size Kind) (x-fix (core.code.buffer C) At Kind (- To At))))

\\ Keep the private calling convention on both systems. At a Win64
\\ boundary, reserve the four home slots and use rcx, rdx, r8 and r9.
(define win-home
  C -> (instruction C branch-le 4 (x-four 72 131 236 32)))

(define win-import
  C Name -> (x86-64 C [c-import Name]))

(define win-call
  C Name ->
    (do (if (= Name "WideCharToMultiByte")
            (instruction C branch-le 4 (x-four 106 0 106 0)) skip)  \\ no default char or flag
        (instruction C branch-le 4 (x-four 65 81 65 80))            \\ push r9, r8
        (win-home C)
        (x-copy C 9 10)
        (x-copy C 8 2)
        (x-copy C 2 6)
        (x-copy C 1 7)
        (if (= Name sys.ccall)
            (instruction C branch-le 3 (x-three 65 255 211))        \\ call r11
            (win-import C Name))
        (x86-64 C [discard (if (= Name "WideCharToMultiByte") 4 3)])))

\\ The loader enters with a return address. Align once and leave the
\\ home slots. sys.boot takes no argument, and other programs the count
\\ of arguments, which the C library parses, unexpanded (mode 1).
(define win-start
  C Kind ->
    (do (instruction C branch-le 4 (x-four 72 131 228 240))
        (win-home C)
        (if (= Kind initial-stack)
            skip
            (do (instruction C branch-le 5 (x-two 185 1))
                (win-import C ["ucrtbase.dll" "_configure_wide_argv"])
                (win-import C ["ucrtbase.dll" "__p___argc"])
                (instruction C branch-le 2 (x-two 139 56))))))  \\ mov edi, [rax]

(define windows-x86-64
  C initial-stack -> (win-start C initial-stack)
  C argc -> (win-start C argc)
  C exit ->
    (do (instruction C branch-le 4 (x-four 72 131 228 240))
        (win-home C)
        (x-copy C 1 7)
        (win-import C ["ucrtbase.dll" "exit"]))
  \\ A trap can arrive from a frameless leaf. Only this write can
  \\ discard the caller's stack alignment before calling the CRT.
  C [write Fd halt] ->
    (do (instruction C branch-le 4 (x-four 72 131 228 240))
        (windows-x86-64 C [write Fd]))
  C [write Fd] ->
    (do (instruction C branch-le 2 (x-two 82 82))  \\ preserve remaining length
        (win-home C)
        (x-copy C 8 2)
        (x-copy C 2 6)
        (instruction C branch-le 5 (x-two 185 Fd))
        (win-import C ["ucrtbase.dll" "_write"])
        (x86-64 C [discard 2])
        (instruction C branch-le 2 (x-two 90 90))
        (instruction C x-sxtw))
  C sys.ccall -> (win-call C sys.ccall)
  C [c-import Name] -> (win-call C Name)
  _ [c-direct _] -> false
  \\ rdi and rsi are nonvolatile in Win64. The third push aligns
  \\ the private call and puts incoming stack arguments at 64 and 72.
  C [c-entry N] ->
    (do (instruction C branch-le 3 (x-three 87 86 85))
        (if (> N 4) (instruction C x-load 4) skip)
        (if (> N 5) (instruction C x-stack 4 (x-four 76 139 148 36) 4 8) skip)
        (x-c-args C N [1 2 8 9 0 10]))
  C [c-return N] ->
    (do (if (> N 1) (x86-64 C [discard (- N 1)]) skip)
        (instruction C branch-le 4 (x-four 93 94 95 195)))
  _ [kernel _ N] -> (error "Linux system call ~A unavailable on Windows" N)
  C Op -> (x86-64 C Op)))
