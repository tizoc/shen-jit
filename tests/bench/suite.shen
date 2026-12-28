\\ The kernel's benchmark suite and Shen/Scheme's realistic benchmarks, loaded
\\ from their sources with the ordinary load, as any Shen would. Run from the
\\ Shen/Scheme source directory with bench-offset (run counts are divided by
\\ 10 to that power) and bench-samples set. Prints one line per sample.
(set *hush* true)
\\ As the kernel's benchmarks/benchmarks.shen does.
(factorise +)
(load "benchmarks/port-harness.shen")
(load "benchmarks/port-adapter.shen")
(set *port-benchmarks* [])
(load "benchmarks/realistic/core.shen")
(load "benchmarks/realistic/analysis.shen")
(load "benchmarks/realistic/optimize.shen")
(load "benchmarks/realistic/compile.shen")
(load "benchmarks/realistic/vm.shen")
(load "benchmarks/realistic/main.shen")
\\ This resets the list, so it comes before the kernel's benchmarks.
(load "benchmarks/realistic-registrations.shen")
(load "benchmarks/port/data.shen")
(load "benchmarks/port/control-flow.shen")
(load "benchmarks/port/shen-compilation.shen")
(load "benchmarks/port/pattern-matching.shen")
(load "benchmarks/port/equality-check.shen")
\\ What those leave out: bytes through streams, vectors with a vector or a
\\ byte buffer in them, and the test for a buffer.
(define bench.sum
  S N -> (let B (read-byte S) (if (= B -1) N (bench.sum S (+ N B)))))
(define bench.read
  _ R 0 -> R
  Path _ N -> (let S (open Path in) R (bench.sum S 0) _ (close S) (bench.read Path R (- N 1))))
(define bench.write
  S 0 -> (do (close S) ok)
  S N -> (do (write-byte 65 S) (bench.write S (- N 1))))
(define bench.bytes?
  _ R 0 -> R
  X _ N -> (bench.bytes? X (shen-jit.bytes? X) (- N 1)))
(define bench.four
  X -> (@v 1 "two" three X <>))
(add-benchmark data "read-byte (files)" (bench.read "benchmarks/port/pattern-matching.shen" 0) 4)
(add-benchmark data "write-byte" (/. N (bench.write (open "/dev/null" out) N)) 8)
(add-benchmark equality-check "vector in a vector equality (true)"
  (equal-values (bench.four (bench.four 4)) (bench.four (bench.four 4)) false) 8)
(if (= (implementation) "shen-jit")
    (do (add-benchmark data "shen-jit.bytes?" (bench.bytes? (shen-jit.bytes 8) false) 8)
        (add-benchmark equality-check "byte buffer in a vector equality (true)"
          (equal-values (bench.four (shen-jit.bytes 8)) (bench.four (shen-jit.bytes 8)) false) 8))
    skip)
(set *hush* false)
(port-bench.emit-header)
(port-bench.run-benchmarks (language) (value bench-offset) (value bench-samples))
