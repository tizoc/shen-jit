\\ Hosted Linux/glibc experiment. Keep the freestanding writer shared
\\ with guests unchanged. PT_INTERP follows eight program headers at
\\ 512. Literals start at 544, then code and the GOT on fresh pages.
(shen.x.namespace shen0.machine
  (use shen-jit)
  (export elf.dynamic elf.got)

(define elf.got
  Machine Code -> (image.align Code (elf.page Machine)))

(define elf.segment
  B I Type Flags Start Size Align ->
    (do (elf.load B I Flags Start Size Size Align)
        (image.le B I 4 Type)))

\\ Strings and all reserved entries use the image's initial zeroes.
(define elf.string
  _ I [] -> (+ I 1)
  B I [X | Xs] -> (elf.string B (image.le B I 1 X) Xs))

(define elf.tags
  _ _ [] -> []
  B I [Tag Value | Rest] ->
    (do (image.le B I 8 Tag)
        (image.le B (+ I 8) 8 Value)
        (elf.tags B (+ I 16) Rest)))

\\ A single SysV hash bucket for the short, compiler-owned import
\\ list. Symbol zero is reserved. Each undefined global function has
\\ one eager GLOB_DAT relocation with zero addend and no PLT.
(define elf.imports
  _ _ _ _ _ _ _ _ _ [] -> []
  B Kind Got Sym Rela Chain Str I Name [S | Rest] ->
    (let _ (image.pair B Sym Name 18)
         _ (image.le B Rela 8 Got)
         _ (image.pair B (+ Rela 8) Kind I)
         _ (image.le B Chain 4 (if (= Rest []) 0 (+ I 1)))
         Next (elf.string B (+ Str Name) S)
      (elf.imports B Kind (+ Got 8) (+ Sym 24) (+ Rela 24) (+ Chain 4)
                   Str (+ I 1) (- Next Str) Rest)))

(define elf.strsize
  [] -> 0
  [S | Rest] -> (+ (+ (length S) 1) (elf.strsize Rest)))

\\ The loader can write the GOT and dynamic tables until relocation.
\\ End GNU_RELRO on a page boundary before mutable program data.
(define elf.dynamic
  Machine Page Code Lit File Mem Names ->
    (elf.layout Machine Page Code Lit File Mem Names [] []))

(define elf.layout
  Machine Page Code Lit File Mem Names Exports Soname ->
    (let Arm (= Machine 183)
         Loader (bytes (if Arm "/lib/ld-linux-aarch64.so.1" "/lib64/ld-linux-x86-64.so.2"))
         Imports (map (function bytes) Names)
         N (length Imports)
         Count (+ N (length Exports))
         Entry (image.align (+ 544 Lit) Page)
         Got (+ Entry (elf.got Machine Code))
         Sym (+ Got (* 8 N))
         Rela (+ Sym (* 24 (+ 1 Count)))
         Hash (+ Rela (* 24 N))
         Str (+ Hash (+ 16 (* 4 Count)))
         Lib (bytes "libc.so.6")
         Dl (bytes "libdl.so.2")
         \\ On older glibc libdl needs pthread symbols at initial relocation.
         Threads (bytes "libpthread.so.0")
         Second (+ 2 (length Lib))
         Third (+ Second (+ 1 (length Dl)))
         First (+ Third (+ 1 (length Threads)))
         Next (+ First (elf.strsize Imports))
         Id (+ Next (elf.strsize (map (function hd) Exports)))
         Size (if (= Exports []) Id (+ Id (+ 1 (length Soname))))
         Dyn (image.align (+ Str Size) 8)
         Common [1 Third 1 Second 1 1 4 Hash 5 Str 10 Size 6 Sym 11 24 7 Rela 8 (* 24 N) 9 24 0 0]
         Tags (if (= Exports []) Common [14 Id | Common])
         Table (* 8 (length Tags))
         RW (image.align (+ Dyn Table) Page)
         B (shen-jit.bytes (if (= Exports []) (+ RW File) (+ 448 (image.align (+ RW File) 8))))
         _ (elf.header B Machine Entry 8)
         _ (elf.segment B 64 6 4 64 448 8)
         _ (elf.segment B 120 3 4 512 (+ 1 (length Loader)) 1)
         _ (elf.load B 176 4 0 (+ 544 Lit) (+ 544 Lit) Page)
         _ (elf.load B 232 5 Entry Code Code Page)
         _ (elf.load B 288 6 Got (+ (- RW Got) File) (+ (- RW Got) Mem) Page)
         _ (elf.segment B 344 2 6 Dyn Table 8)
         _ (elf.segment B 400 1685382481 6 0 0 16)
         _ (elf.segment B 456 1685382482 4 Got (- RW Got) 1)
         _ (elf.string B 512 Loader)
         _ (elf.string B (+ Str 1) Lib)
         _ (elf.string B (+ Str Second) Dl)
         _ (elf.string B (+ Str Third) Threads)
         _ (image.pair B Hash 1 (+ Count 1))
         _ (image.pair B (+ Hash 8) 1 0)
         _ (elf.imports B (if Arm 1025 6) Got (+ Sym 24) Rela (+ Hash 16) Str 1 First Imports)
         _ (elf.tags B Dyn Tags)
         _ (if (= Exports []) []
               (elf.exports B Entry Code Sym Str Size Hash Dyn Table (+ RW File)
                            Imports Exports Soname Next Id))
      [B Entry RW])))

(shen.x.namespace shen0
  (use shen0.machine => machine)
  (use shen-jit)
  (externals [array byte-array data data-word fn-i32 i32 literal patch payload usize wide])
  (export patch-imports fill-image literal-size write-image)

\\ Resolve every reference relative to the start of code. Immutable bytes
\\ follow code in compact programs and follow the headers in split programs.
(define strings
  _ _ _ _ [] -> []
  C B Entry To [[At S | Kind] | Rest] ->
    (let N (shen-jit.bytes-length S)
         _ (emit C [patch (if (= Kind []) data (hd Kind)) At (- To Entry)])
         _ (shen-jit.copy-bytes B To S 0 N)
      (strings C B Entry (+ To N) Rest)))

(define initial
  _ _ [] -> []
  B RW [[payload At Start Bytes] | Rest] ->
    (let N (shen-jit.bytes-length Bytes)
         _ (shen-jit.u32! B (+ RW At) (- Start At))
         _ (shen-jit.u32! B (+ RW (+ At 4)) N)
         _ (shen-jit.copy-bytes B (+ RW Start) Bytes 0 N)
      (initial B RW Rest))
  B RW [[_ _ i32 At [literal N]] | Rest] ->
    (do (shen-jit.u32! B (+ RW At) N) (initial B RW Rest))
  B RW [[_ _ usize At [wide Hi Lo]] | Rest] ->
    (do (shen-jit.u32! B (+ RW At) Lo) (shen-jit.u32! B (+ RW (+ At 4)) Hi) (initial B RW Rest))
  \\ Arrays start at zero. The entry code installs callbacks.
  B RW [[_ _ Kind _ _] | Rest] -> (initial B RW Rest) where (element? Kind [array byte-array fn-i32])
  _ _ [[F _ Kind | _] | _] -> (error "no initial value for ~A of type ~A" F Kind))

(define writable
  _ _ [] -> []
  C Base [[At Offset] | Rest] ->
    (do (emit C [patch data At (+ Base Offset)])
        (writable C Base Rest)))

\\ Both formats patch references relative to Entry before copying code.
\\ The writer supplies the file offsets for writable and literal bytes.
(define fill-image
  C Image Entry RW Literals ->
    (do (initial Image RW (nth 3 (code.layout C)))
        (writable C (- RW Entry) (code.writable C))
        (strings C Image Entry Literals (reverse (code.literals C)))
        (shen-jit.copy-bytes Image Entry (code.buffer C) 0 (position C))
        Image))

(define make-image
  Machine Align C N [File Mem _] ->
    (let Code (position C)
         Size (machine.elf.size Machine Code N File Mem)
         Entry (machine.elf.entry Machine N Mem)
         RW (- Size File)
         B (shen-jit.bytes Size)
      (if (and (> Size 0) (= Align (machine.elf.page Machine))
               (= Size (machine.elf.write B Machine Code N File Mem)))
          (fill-image C B Entry RW (machine.elf.literals Code Mem))
          (error "invalid ELF layout"))))

(define literal-size
  C -> (string-size (code.literals C)))

(define string-size
  [] -> 0
  [[_ S | _] | Rest] -> (+ (shen-jit.bytes-length S) (string-size Rest)))

\\ Each imported function has one pointer, shared across all call sites.
\\ ARM64 addresses it from ADR, x86-64 from the end of CALL [rip+disp32].
(define patch-imports
  _ _ _ [] Names -> Names
  C Machine Base [[Name At] | Rest] Names ->
    (let All (if (element? Name Names) Names (append Names [Name]))
         D (- (+ Base (* 8 (index-of Name All))) At)
         B (code.buffer C)
         _ (if (= Machine 183)
                (patched C At 4 (machine.arm-adr B At 16 D))
                (shen-jit.u32! B (+ At 2) (- D 6)))
      (patch-imports C Machine Base Rest All)))

(define dynamic-elf
  Machine Align C Lit [File Mem _] ->
    (let Code (position C)
         Base (machine.elf.got Machine Code)
         Names (patch-imports C Machine Base (code.imports C) [])
      (if (and (= Align (machine.elf.page Machine))
               (> (machine.elf.size Machine Code Lit File Mem) 0))
          (let Layout (machine.elf.dynamic Machine Align Code Lit File Mem Names)
            (fill-image C (hd Layout) (nth 2 Layout) (nth 3 Layout) 544))
          (error "invalid dynamic ELF layout"))))

(define elf
  Machine Align C ->
    (let N (literal-size C)
      (cases (> N (code-space C))
               (error "code and literals exceed 512 KiB (~A code bytes + ~A literal bytes)" (position C) N)
             (= Machine 34404) (machine.pe C N (code.layout C))
             (= (code.imports C) []) (make-image Machine Align C N (code.layout C))
             true (dynamic-elf Machine Align C N (code.layout C)))))

\\ Use a fresh path. Both write-bytes and close raise on I/O failure.
(define write-image
  Path B -> (let S (open Path out)
                 _ (trap-error (shen-jit.write-bytes B 0 (shen-jit.bytes-length B) S)
                     (/. E (do (close S) (simple-error (error-to-string E)))))
              (close S))))

(shen.x.namespace shen0
  (use shen0.lower => lower)
  (use shen-jit)
  (export build-forms option? report-image)

\\ Authorize the whole program before selecting bodies. Reporting
\\ describes the same image as compilation without the flag.
(define build-forms
  Forms Options Machine Align Emit ->
    (diagnosed Options Forms (freeze (build-image Forms Options Machine Align Emit))))

(define build-image
  Forms Options Machine Align Emit ->
    (let Code (smt (code Emit) (element? "--smt" Options))
         Selected (select-program (prepare Forms Machine (element? "--unsafe" Options))
                    (element? "--keep-unused" Options))
         Starts (lower.emit-program Code (hd Selected) (nth 2 Selected))
         Bare (elf Machine Align Code)
         Header (cases (= Machine 34404) 4096
                       (cons? (code.imports Code)) 544
                       (= (nth 3 (code.layout Code)) []) 176
                       true 288)
         \\ The code can start on a page after the headers. ELF's e_entry says
         \\ where. COFF symbols are relative to .text and don't need it.
         Entry (shen-jit.u32 Bare 24)
         Image (name-functions Options Machine Entry (position Code) Bare Starts)
         _ (report-image Options Header Code (tl Selected) Starts Bare Image)
      Image))

(define report-image
  Options Header Code Calls Starts Bare Image ->
    (if (element? "--report" Options)
        (do (load-module "report.shenmod") (report Header Code Calls Starts Bare Image))
        skip))

\\ The drivers take each flag at most once, before positional arguments.
(define option?
  Flag Options -> (and (element? Flag ["--smt" "--program" "--unsafe" "--report" "--keep-unused" "--strip" "--diagnose-traps"])
                       (not (element? Flag Options)))))
