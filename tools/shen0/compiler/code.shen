\\ The lowerer and both instruction selectors exchange these symbols as
\\ data. Group names by operation so a new instruction has one home.
(shen.x.namespace shen0.instructions
  (externals
    [diagnose halt i8 u8 i16 u16 float pair tagged
     literal wide variant tag project second join convert
     i64 checked-add checked-sub checked-mul checked-quot checked-rem overflow binary add sub mul mul-high mul-fold bswap quot rem band bor bxor mask shift shl shr sar rotl rotr
     fl+ fl* fl- fl/ fl< compare eq lt le gt ge zero nonzero adjust

     status initial-stack argc enter leave leaf-return signal-frame exit
     argument wide-argument child-argument child-control indirect pointer
     hole patch compact compact? jump taken skip jt-range jt-entry
     slot left-slot cached-left length-slot save-pair save-tag restore restore-pair replace pop discard
     loop-enter loop-get loop-left cursor-left loop-put loop-adjust second-cursor? cursor-enter cursor-get cursor-put
     cache-loop? cache cached cached-pair cached-indexed

     direct mov registers r-save r-restore frame unframe r-param r-bind r-load r-left v-def v-read v-left v-end v-drop tail-jump
     read-field write-field field-index load-view scratch view data data-word count zeros at at-i32 at-usize indexed check-array check-index
     fetch fetch-usize fetch-indexed store store-indexed store-byte store-i32 store-usize
     load-le keep-left store-pointer
     c-direct c-entry c-return c-import sys.ccall sys.kernel sys.thread sys.set-thread kernel kernel-arg write interrupted failed advance remaining
     sys.copy-words sys.fill-words sys.mix-stripes sys.sqrt-bits sys.load16 sys.save16 sys.save sys.word sys.invoke sys.pc sys.exchange sys.increment sys.store-release sys.acquire sys.release
     sys.barrier sys.cache-info sys.clean sys.invalidate sys.publish]))

(shen.x.namespace shen0
  (import struct defstruct)
  (use shen-jit)
  (use module)
  (externals [hole jump *argv* shen0.proof.safe?])
  (export code.message code.message-> code.failures code.failures-> defer-trap certified? code code-in code.buffer code-space emit load-module next patched position reserve smt
          code.imports code.imports-> code.targets code.targets-> code.literals code.literals-> code.layout code.layout->
          code.writable code.writable-> code.verifier-> code.verifier
          code.loop-depth code.loop-depth-> code.invariants code.invariants->
          code.returns code.returns-> code.fast code.fast-> code.cursor-depth code.cursor-depth-> code.leaves code.leaves->)

(define path
  [] -> ""
  [X | Xs] -> (cn X (path Xs)))

(define directory
  [] -> ""
  [C | Rest] -> (path (reverse [C | Rest])) where (element? C ["/" "c#92;"])
  [_ | Rest] -> (directory Rest))

\\ Compiler-owned paths only. User programs go through read-input.
(define sibling
  File -> (cn (directory (reverse (explode (hd (value *argv*))))) File))

(define load-module
  File -> (module.load (sibling File)))

\\ Each output has its own buffer, relocation lists and proof procedure.
(defstruct code
  buffer
  (mutable position)
  encoder
  (mutable imports)
  (mutable targets)
  (mutable literals)
  (mutable writable)
  (mutable layout)
  (mutable verifier)
  (mutable leaves)
  (mutable loop-depth)
  (mutable cursor-depth)
  (mutable returns)
  (mutable fast)
  (mutable message)
  (mutable failures)
  (mutable invariants))

(define code
  Emit -> (code-in (shen-jit.bytes 524288) Emit))

(define code-in
  Buffer Emit ->
    (:code buffer <- Buffer
           position <- 0
           encoder <- Emit
           imports <- []
           targets <- []
           literals <- []
           writable <- []
           layout <- [0 0 []]
           verifier <- []
           leaves <- []
           loop-depth <- 0
           cursor-depth <- 0
           returns <- []
           fast <- []
           message <- [] failures <- []
           invariants <- []))

(define position Code -> (code.position Code))

(define code-space
  C -> (- (shen-jit.bytes-length (code.buffer C)) (position C)))

(define reserve
  Code Size ->
    (let Start (position Code)
         End (+ Start Size)
      (if (> End (shen-jit.bytes-length (code.buffer Code)))
          (error "code and literals exceed 512 KiB")
          (do (code.position-> Code End) Start))))

(define cursor
  -1 -> (error "code and literals exceed 512 KiB")
  -2 -> (error "invalid instruction operand")
  -3 -> (error "unaligned ARM64 instruction or target")
  -4 -> (error "displacement out of range")
  -5 -> (error "stack slot beyond ARM64's 32 KiB range")
  I -> I)

(define next
  C R -> (code.position-> C (cursor R)))

(define patched
  C At Size R ->
    (if (and (= (cursor R) (+ At Size)) (<= R (position C)))
        C
        (error "patch size mismatch at ~A" At)))

(define emit
  C Op -> (let Emit (code.encoder C) (Emit C Op)))

\\ The fault path never returns. Keep the branches local to the code
\\ buffer until the final branch widths and instruction offsets are known.
(define defer-trap
  C Reason ->
    (let At (emit C [hole jump])
         Text (make-string "Shen/0 trap: ~A in ~Ac#10;" Reason (code.message C))
      (code.failures-> C [[At Text] | (code.failures C)])))

\\ Optional per-image proof procedure. A failed or inconclusive query
\\ must always leave the original guarded operation available.
(define smt
  Code false -> Code
  Code true ->
    (do (load-module "proofs.shenmod")
        (code.verifier-> Code (function shen0.proof.safe?))))

(define certified?
  Code Limit Index Path ->
    (let Check (code.verifier Code)
      (if (= Check [])
          false
          (trap-error (= true (Check Limit Index Path)) (/. Error false))))))
