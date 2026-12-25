(shen.x.namespace shen0.mac
  (use shen0 => core)
  (use shen0.lower => lower)
  (use shen0.machine => machine)
  (use shen-jit)
  (export command build-forms emit names)
  (externals [c-import functions base jump kernel macos main skip status sys.argv.base write])

\\ Calls use the existing checked kernel argument slots. Resolve only the
\\ libSystem functions used by this image. The enclosing frame saves LR.
(define insn
  C Word -> (core.next C (machine.branch-le (core.code.buffer C) (core.position C) 4 Word)))

\\ Translate -1 and thread-local errno to the negative error convention
\\ used by the shared Shen/0 retry loops. C int results need sign extension.
(define call-io
  C Name Narrow ->
    (let _ (machine.arm64 C [c-import Name])
         _ (if Narrow (insn C 2470476800) skip)  \\ sxtw x0,w0
         _ (insn C 2969568287)  \\ cmn x0,#1
         Success (core.reserve C 4)
         _ (machine.arm64 C [c-import "___error"])
         _ (insn C 3107979264)  \\ ldr w0,[x0]
         _ (insn C 3405775840)  \\ neg x0,x0
      (core.patched C Success 4 (machine.arm-bcond (core.code.buffer C) Success 1 (- (core.position C) Success)))))

(define emit
  C [write Fd | _] ->
    (do (insn C 2847869921)  \\ stp x1,x2,[sp,#-16]! (short-write loop)
        (core.next C (machine.arm-movz (core.code.buffer C) (core.position C) 0 Fd))
        (call-io C "_write" false)
        (insn C 2831223777))  \\ ldp x1,x2,[sp],#16
  \\ Match the shared low-level operation tags, never issue a Linux trap.
  C [kernel 63 0] -> (call-io C "_read" false)
  C [kernel 64 1] -> (call-io C "_write" false)
  C [kernel 57 3] -> (call-io C "_close" true)
  C [kernel 56 257] ->
    (do (insn C 4162785251)  \\ variadic mode at [sp], keep 16-byte alignment
        (call-io C "_openat" true)
        (insn C 2432713727))  \\ add sp,sp,#16
  C [kernel 222 9] ->
    (do (core.next C (machine.arm-movz (core.code.buffer C) (core.position C) 3 4098))  \\ MAP_PRIVATE | MAP_ANON
        (call-io C "_mmap" false))
  C [kernel 113 228] -> (call-io C "_clock_gettime" true)
  C [kernel 226 10] -> (call-io C "_mprotect" true)
  C [kernel 215 11] -> (call-io C "_munmap" true)
  _ [kernel | _] -> (error "unsupported macOS service call")
  C [c-import Name] -> (machine.arm64 C [c-import (cn "_" Name)])
  C Op -> (machine.arm64 C Op))

\\ Capture dyld's argv before using x1 for a slot address. Jump to
\\ main without changing argc or LR. A later call to main skips this.
(define emit-entry
  C Slots ->
    (let Base (assoc sys.argv.base Slots)
      (if (cons? Base)
          (do (insn C 2852193250)   \\ mov x2,x1
              (lower.location C (nth 4 Base))
              (insn C 4177526818)   \\ str x2,[x1]
              (insn C 3103787040)   \\ str w0,[x1,#8]
              (lower.target-hole C jump main)
              true)
          false)))

\\ dyld supplies argc in w0 and an ordinary return address in x30.
\\ Enter the checked body directly. The internal convention saves both
\\ in a 16-byte stack slot and returns an i32 in w0. Return the entry
\\ offset and where each body starts.
(define program
  C [return i32 N] _ ->
    (do (core.emit C [status N])
        (core.next C (machine.arm-ret (core.code.buffer C) (core.position C)))
        [0 []])
  C [functions Ds Layout] Roots ->
    (let _ (lower.prepare-image C Layout Ds)
         HasArgs (emit-entry C (nth 3 Layout))
         Starts (lower.lower-functions C Ds Roots)
         _ (lower.patch-targets C (core.code.targets C) Starts)
      [(if HasArgs 0 (lower.function-address main Starts)) Starts]))

(define names
  [] -> ""
  [Name | More] -> (cn Name (cn " " (names More))))

(define make-image
  Code Main References ->
    (let Size (core.position Code)
         Literals (core.literal-size Code)
         _ (if (> Literals (core.code-space Code))
               (error "code and literals exceed 512 KiB")
               skip)
         Layout (core.code.layout Code)
         Slots (nth 3 Layout)
         _ (storage Slots)
         Data (nth 2 Layout)
         Entry (machine.macho.entry Data (length References))
         End (machine.macho.end Entry Size Literals)
         Names (core.patch-imports Code 183 (- End Entry) References [])
         Writable (machine.macho.data End (length Names))
         Symbols (machine.bytes (names Names))
         Length (machine.macho.size Size Literals Data Symbols)
         Image (shen-jit.bytes Length)
      (if (and (> Length 0)
               (= Length (machine.macho.write Image Size Literals Main Data Symbols)))
          (core.fill-image Code Image Entry Writable (+ Entry Size))
          (error "invalid Mach-O layout"))))

(define build
  Source Options ->
    (build-forms (core.read-input Source (element? "--program" Options)) Options))

(define build-forms
  Forms Options ->
    (core.diagnosed Options Forms (freeze (build-image Forms Options))))

(define build-image
  Forms Options ->
    (let Code (core.smt (core.code (function emit)) (element? "--smt" Options))
         Selected (core.select-program (prepare Forms (element? "--unsafe" Options))
                    (element? "--keep-unused" Options))
         Entry (program Code (hd Selected) (nth 2 Selected))
         Imports (core.code.imports Code)
         Bare (make-image Code (hd Entry) Imports)
         Header (machine.macho.entry (nth 2 (core.code.layout Code)) (length Imports))
         Image (core.name-functions Options macos Header (core.position Code) Bare (nth 2 Entry))
         _ (core.report-image Options Header Code (tl Selected) (nth 2 Entry) Bare Image)
      Image))

(define command
  [Option | Rest] Options ->
    (command Rest [Option | Options])
    where (core.option? Option Options)
  [Source Dest] Options -> (core.write-image Dest (build Source Options))
  _ _ -> (error "usage: shen-jit script tools/shen0/macos.shen [--smt] [--program] [--unsafe] [--report] [--keep-unused] [--strip] [--diagnose-traps] SOURCE OUTPUT")))
