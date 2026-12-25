\\ A compiler loaded into a running host must leave its vocabulary alone.
(define ok X -> [accepted X])
(define at X Y -> [X Y])
(define invoke X -> [existing X])

(module.load "tools/shen0/compiler.shenmod")
(module.load "tools/shen0/arm.shenmod")
(module.load "tools/shen0/x86.shenmod")

(if (and (= (ok 7) [accepted 7])
         (= (at 3 4) [3 4])
         (= (invoke 5) [existing 5]))
    true
    (error "the compiler replaced host functions"))

\\ Interleave two output buffers in one host. A failed reservation must
\\ leave the cursor and both images' patch lists untouched.
(shen.x.namespace shen0.test
  (use shen0 => core)
  (use shen0.lower => lower)
  (use shen0.machine => machine)
  (externals [main])

(let Arm (core.code (function machine.arm64))
     X86 (core.code (function machine.x86-64))
     _ (lower.target-hole Arm call main)
     Next (core.position Arm)
     Failed (trap-error (do (core.reserve Arm 524288) false) (/. Error true))
     _ (core.reserve X86 1)
  (if (and Failed
           (> Next 0)
           (= Next (core.position Arm))
           (= (core.code.targets Arm) [[call main 0]])
           (= (core.position X86) 1)
           (= (core.code.targets X86) []))
      true
      (error "inconsistent per-image emission state"))))
