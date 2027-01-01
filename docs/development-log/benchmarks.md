# Benchmark workloads and results

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Ratios are geometric means of Shen/JIT's time over the other implementation's, so below 1 means Shen/JIT is faster.
Open is the default, with kernel functions sealed and user definitions not; sealed is `shen-jit --seal`. The campaign
and Prolog comparisons used harnesses and recorded data that are not published: `make bench` and
`make bench-independent` are what a reader can run.

## Whole programs after the work on speed for 0.24 (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

0.21, the last release with the C runtime, against the build before the last simplifications and the one after them, run
in turn. Elapsed ms, medians of 7 runs on the M3 Max and of 7 or 11 on the Ryzen VM:

| | M3 Max, 0.21 | Before | After | Ryzen VM, 0.21 | Before | After |
| --- | --- | --- | --- | --- | --- | --- |
| `parallel.map`, JSON values back | 26.8 | 24.3 | 24.6 | 57.3 | 48.0 | 44.8 |
| `parallel.map`, lists of rows back | 159.5 | 158.5 | 159.5 | 295.4 | 223.1 | 219.4 |
| Three isolates that pass lists on | 206.8 | 197.9 | 203.9 | 368.4 | 401.4 | 343.8 |
| HyperLogLog, 2.4 million strings | 139.3 | 157.0 | 156.7 | 209.1 | 228.0 | 226.7 |
| HyperLogLog, 8 million in four isolates | 116.5 | 136.2 | 135.9 | 185.0 | 226.1 | 213.1 |
| 12 million calls to C, a third with a string | 123.4 | 167.4 | 158.1 | 219.8 | 235.4 | 232.7 |
| 400,000 names in four isolates | 101.6 | 169.5 | 105.1 | 113.2 | 123.9 | 152.4 |
| Strings of 0.3 to 3 MB from four isolates | 159.7 | 229.7 | 236.9 | 708.0 | 848.5 | 845.3 |
| Load and typecheck `smt` and `refine` | 50.5 | 44.1 | 44.0 | 60.3 | 53.6 | 54.3 |
| Build a typed program | 28.3 | 24.9 | 24.3 | 33.0 | 29.2 | 29.0 |
| Typed numeric programs | 130.1 | 130.9 | 131.3 | 156.5 | 162.2 | 155.3 |

The Ryzen VM's first runs varied by up to a third. The suite of `make bench` takes 0.86 of 0.21's time on the M3 Max and
0.82 on the Ryzen VM, and 1.00 of the build before on both. On the M3 Max the kernel's tests take 0.86, the standard library 0.96
and THORN 0.87 to 0.95.

**Large strings from isolates** had not been timed before. They take 1.2 to 1.5 times what they took in 0.21, and no
more than in 0.23. The peak is 1.1 to 1.4 GB instead of 1.9 to 2.3. Such a string is in memory twice on its way:

| | 0.21 | Now |
| --- | --- | --- |
| The original, and the buffer it is made from, in the sender's heap | `malloc`, or a dead block of its size | a mapping of its own, or a dead block up to twice its size |
| The copy that is sent | `malloc` | `malloc` |
| The receiver | adopts the copy and calls `free` when it is dead | the same |

The parts were timed apart, 800 strings each time. Medians of 5 runs, in ms:

| | M3 Max, 0.21 | Now | Ryzen VM, 0.21 | Now |
| --- | --- | --- | --- | --- |
| One isolate makes the strings | 200 | 206 | 392 | 466 |
| Four make them and turn each into bytes again, and send a number | 124 | 94 | 304 | 310 |
| Four make them and send them | 115 | 157 | 369 | 490 |
| Four send new buffers, without a string | 77 | 129 | 196 | 129 |

These rows suggest that the sending costs more. It does not: strings that are made once and sent again and again take as
long as in 0.21. An isolate keeps a dead block for one collection only, and so maps every other string or buffer anew.
[Keeping it for longer](collector.md#keeping-an-isolates-dead-blocks-for-longer-taken-out-again-2026-12-30-apple-m3-max-and-ryzen-5-5600x)
gained nothing in ordinary programs, so the difference is accepted.

## How the comparisons were done

- **The campaign, from 2026-11-01.** We reran the earlier prototype's last complete campaign, recorded 2026-10-27, on its
  own drivers, beside its recorded medians for Shen/Scheme 0.50 on Chez 10.3.0 and for the prototype, both on kernel 42.2.
- **156 timed rows:** 122 canonical kernel cases in one process, compilation outside the timer; 23 warmed `eval`s including
  their compilation; 11 prepared controls, with preparation out of the means. Each Shen/JIT cell is the median of six fresh processes.
- **Sealed covers 155 rows,** as `kernel-yacc` defines `<as>` twice. The recorded Shen/Scheme ran in its normal mode. Results
  are checked: all match the expected values or Shen/Scheme's, apart from six opaque values printed differently.
- **Machine drift is measured,** since the recording cannot be rerun: a saved binary before and after a campaign, then
  Shen/Scheme 0.52 timed each time. A rerun on a busy machine, every row about 1.05 times as long, was not used (2026-11-03).
- **Single rows move with placement.** `vector create (big)` took 0.24 s to 0.43 s with the heap pointer's parity on an Apple
  M3 Max. Identical code took 0.098 s or 0.151 s on a Ryzen 5 5600X. Slower rows are timed alone before anyone acts on them.
- **Before the campaign, 2026-11-01, Apple M3 Max, against Shen/Scheme 0.52.** `make bench`, 79 benchmarks of 2 ms or more, best of
  3: 1.35 (2.38 for the first build with a kernel image, the same day); the realistic compile pipeline 2.0 (4.4) and bytecode VM
  2.2 (6.4). Startup 3.0 ms (3.4) against 188 ms. Kernel test suite 0.46 s (0.83) against 0.78 s.

## Campaign reruns (Apple M3 Max, against the recording)

"Earlier" is the earlier prototype. Each change is described under its own topic.

| Date | Changes since the row before | Open / Scheme | Open / earlier | Sealed / Scheme | Sealed / earlier |
| --- | --- | ---: | ---: | ---: | ---: |
| 2026-11-01 | First full run | 1.24 | 2.33 | - | - |
| 2026-11-01 | Dictionaries, constant operands, sealing, tail-call arguments, registers, quiet handlers | 0.71 | 1.33 | 0.64 | 1.20 |
| 2026-11-02 | First argument and loop slots in registers, collector copies | 0.62 | 1.16 | 0.55 | 1.03 |
| 2026-11-02 | Overrides, Prolog, loading, collector | 0.55 | 1.02 | 0.47 | 0.89 |
| 2026-11-02 | Calls, list literals, patterns, handlers, strings, reals | 0.52 | 0.97 | 0.44 | 0.83 |
| 2026-11-03 | Allocation, open loops, equality, patterns | 0.46 | 0.87 | 0.43 | 0.80 |
| 2026-11-03 | Calls through `fn`, pattern parts, leaves, cons runs | 0.44 | 0.83 | 0.42 | 0.78 |
| 2026-11-03 | Inlining open callees, exact traces, closures, `cn`, `=` | 0.43 | 0.80 | 0.41 | 0.77 |
| 2026-11-03 | List walking; machine about 2% slower | 0.42 | 0.79 | 0.41 | 0.78 |
| 2026-11-03 | Patched branches, loop registers, exit tests; about 3% of it is the machine | 0.39 | 0.74 | 0.38 | 0.72 |
| 2026-11-03 | Type tests leave the value in a register; machine 1.7% slower | 0.40 | 0.75 | 0.39 | 0.73 |
| 2026-11-04 | Prolog variables as immediates, trail unifier, growing in place | 0.38 | 0.70 | 0.37 | 0.69 |
| 2026-11-04 | C function alignment, kernel 43.2, threads, Ctrl-C; machine about 2% faster | 0.37 | 0.70 | 0.37 | 0.69 |

- **Open / Scheme through 2026-11-01, change by change:** 1.24, 1.18, 1.14, 1.00, 0.93, 0.85, 0.79, 0.77, 0.74, 0.72, 0.71.
- **Rows faster than both, open:** 7 on 2026-11-01, 58 and 60 on 2026-11-02, 78, 95, 99 and 105 on 2026-11-03, 127 on 2026-11-04. On
  2026-11-04, 148 against Shen/Scheme and 131 against the earlier prototype open, 147 and 133 sealed.
- **Caught by a rerun, 2026-11-03:** pattern sharing turned a frozen failure continuation into a closure made on every call, so
  the realistic pipelines took 1.15 to 1.22 times as long. Fixed in the lowerer.
- **Threads and Ctrl-C cost nothing the campaign can see, 2026-11-04:** 0.997 open and 1.004 sealed against the rerun before.
- **`kernel-interpreter` is not pinned down, 2026-11-04.** One cold `eval` of about 2 ms read 1.13 and 1.17 on the M3 Max and 1.36
  and 1.38 on a Ryzen 5 5600X VM against the rerun before. Warm, over a million iterations, it reads 1.00 and 1.06.
- **Open / Scheme by group, 2026-11-04:** control flow 0.13, compilation 0.27, Prolog 0.37, equality 0.42, warm calls 0.46, patterns 0.50, data
  0.54, arithmetic 0.61, applications 0.61, prepared applications 0.72.
- **Behind both, open, 2026-11-04:** list patterns with several clauses that match (1.19 and 1.25), a nested list pattern's late mismatch
  (1.21 and 1.08), the recursive list rebuild (1.04 and 1.01), `kernel-interpreter` (1.04 and 1.08).

## Shen/Scheme sealed (2026-11-06, Apple M3 Max, 0.54)

Never run until now: every "Sealed / Scheme" above is against its normal mode. `compile --mode sealed` binds calls within one file, so the 14 files of `tests/bench/suite.shen` were joined into one, with `(factorise +)` set while compiling, and run at 10 times the suite's run counts, 2 rounds of 3 samples, best sample, in alternation, load about 2. Results match on every row. Sealing Shen/Scheme gives 0.92 of its normal time over 95 rows, and it is a compile step with a different program unit, where `--seal` needs neither.

| Group | Rows | Scheme sealed / normal | Shen/JIT open / Scheme sealed | Shen/JIT sealed / Scheme sealed |
| --- | ---: | ---: | ---: | ---: |
| compile pipeline | 3 | 0.93 | 1.16 | 1.08 |
| bytecode VM | 2 | 0.68 | 1.36 | 1.43 |
| data | 22 | 0.92 | 0.47 | 0.47 |
| control flow | 23 | 0.97 | 0.11 | 0.11 |
| Shen compilation | 9 | 0.91 | 0.26 | 0.26 |
| pattern matching | 17 | 0.90 | 0.42 | 0.42 |
| equality | 19 | 0.90 | 0.35 | 0.36 |
| all | 95 | 0.92 | 0.30 | 0.30 |

- **`bytecode VM` is where it gains:** depth 9 610 to 413 ms. It is the only group behind by much once both are sealed.
- **`--seal` made `bytecode VM` slower on the M3, and not on x86-64.** Alone, 10^6 runs at depth 9, best of 7: M3 open 0.552 to 0.566 s and sealed 0.585 to 0.594, at each of 6 shifts by unrelated definitions; Ryzen 5 5600X VM open 0.852 to 0.861 and sealed 0.828 to 0.842. It helps `compile pipeline` on the M3, 68 to 62 ms at depth 5.
  - **What it was not.** The sealed bytecode is the open one less its guards, and in native code the same sequences, with fewer jumps. Self time by function is the same, and sealing `vm.shen` alone gives all of it, so it is in `exec`. 0 to 12 nops before the loop's aligned body, which run only on entry, move neither mode much.
  - **What moved it.** A taken jump added before each `cons` and each `+`, `-` and `*`, the jumps open code has between its inlined bodies, took sealed from about 0.590 to 0.572 and open from about 0.555 to 0.581. That pointed at straight-line code reloading slots it stored a few instructions before, and registers for those removed the gap: see "Two more registers" under Registers and caching.

## Hardware counters on bare metal (2026-11-07, Ryzen 5 5600X, against Shen/Scheme 0.54)

The VM has no counters, so this ran `perf` from a Linux booted from USB, pinned to one core, with Shen/JIT's static build from CI. Per run, median of 3, a nearly empty run subtracted, open:

| | `bytecode VM` depth 9, Shen/JIT | Shen/Scheme | `compile pipeline` depth 7, Shen/JIT | Shen/Scheme |
| --- | ---: | ---: | ---: | ---: |
| Cycles | 3,443 | 4,176 | 67,545 | 66,255 |
| Instructions | 13,034 | 15,263 | 257,341 | 241,063 |
| IPC | 3.79 | 3.66 | 3.81 | 3.64 |
| Loads | 3,611 | 3,812 | 63,426 | 54,027 |
| Stores | 2,144 | 1,086 | 35,962 | 19,542 |
| Branch misses | 6.3 | 8.9 | 150 | 141 |

- **The lower IPC measured in the VM does not hold here:** Shen/JIT's is the higher on both. Mispredicted returns and memory-order flushes, the candidates that reading left, are out: returns almost never mispredict, and store-to-load retries are about 2% of cycles on both. An earlier callgrind count of 334,368 instructions for Shen/Scheme's pipeline run remains unexplained; this count is the one to use.
- **The pipeline's gap, 1.02 where Shen/Scheme's own runs vary by 4.5%, is more work and not stalls:** 7% more instructions, 17% more loads, 84% more stores.
- **Real programs show no such gap.** Cycles over Shen/Scheme's, whole process, median of 5, with test results and inference counts the same: kernel suite 0.25, extension tests 0.14, startup 0.03, THORN set 0.19, L 0.36, schubert 0.30, ec 0.44. These include loading and compiling, so they don't show THORN's search alone.
- **Dead stores: not tried, for that reason.** The stores above are the one lead left on the two rows, but they are synthetic, and removing stores risks the collector. How many are dead was not measured.
- **Where the time goes in those programs,** Shen/JIT with symbols. First-call compilation, by the cycle counter: kernel suite 12.2%, THORN set 7.9%, schubert 6.5%, L 5.4%, ec 3.9%, about 20 microseconds a code object. Installing definitions 0.6% to 3.4%. Loading THORN alone is 24% compilation. The IPC is 2.3 to 2.8, against 3.8 on the two rows, with 1.7 to 4.2 branch misses and 8 to 27 instruction-cache misses per 1,000 instructions and 8% to 17% of cycles in frontend stalls. Samples spread thin: the top function is at most 11% of `ec` (`shen-jit.occurs-in?`) and 19% of L (THORN's `prv`), and samples of cache misses and branch misses follow those of cycles, so they name no hot spot.
- **Not tried: keeping native code in images,** which would remove some of that compilation in short runs. It would make images position-dependent, for at most 4% to 12%.

## x86-64 Linux

A Hyper-V VM with 4 cores of a Ryzen 5 5600X, Ubuntu 20.04, gcc 9.4. Against Shen/Scheme 0.52 run alongside on each machine, six
rounds; on x86-64 both ran in one Debian 13 container, as its Linux binary needs glibc 2.38. Shen/Scheme 0.52 takes 1.05 times
the recorded 0.50's time on the M3 Max. The earlier prototype has no x86-64 numbers.

| Date | M3 Max open, sealed | Ryzen VM open, sealed | Rows ahead on the VM, open, sealed | VM / M3 Max: Shen/Scheme, Shen/JIT |
| --- | ---: | ---: | ---: | ---: |
| 2026-11-03, first | 0.39, - | 0.50, 0.46 | 108, 128 | 1.11, 1.43 |
| 2026-11-03 | 0.38, 0.37 | 0.45, 0.43 | 129, 136 | 1.10, 1.30 |
| 2026-11-03 | 0.38, 0.37 | 0.44, 0.43 | 138, 139 | 1.08, 1.27 |
| 2026-11-04 | 0.36, 0.35 | 0.43, 0.42 | 136, 139 | 1.08, 1.32 |
| 2026-11-04 | 0.36, 0.35 | 0.43, 0.42 | 134, 134 | 1.11, 1.31 |

- **Each change, interleaved on the VM, 2026-11-03, open and sealed:** patched branches 0.931 and 0.999, loop registers 0.988 and
  0.985, exit tests 0.982 and 0.975 (0.954 and 0.972 on the M3 Max, with the realistic pipelines losing 2 to 5%).
- **Behind Shen/Scheme on the VM, open, 2026-11-04:** `tuple create` 1.71, list patterns with several clauses that match 1.48,
  `reverse` 1.41, `closure allocation` 1.31.
- **`trap-error` with an error raised looks 3 to 7 times worse there, from Shen/Scheme's side:** raising takes it 0.65 s on macOS
  against 0.13 s on Linux for the basic row.
- **Those four rows, 2026-11-05, against Shen/Scheme 0.53, the kernel's benchmarks in one process, before and after one allocation area:** `tuple create`
  1.73 to 1.20, `reverse (32 items)` 1.38 to 1.28, `closure allocation` 1.32 to 1.26, `match list (multiple clauses, matching)` 1.47 to 1.47. All rows 0.410 to 0.402.
- **`match list` is measured against an unsound test, 2026-11-05.** Shen/Scheme 0.53 compiles `(= X 5)` to `(eqv? X 5)`, so `(= (* 2.5 2) 5)` through a literal
  is false. Its next commit compiles it to `(kl:= X 5)`. With that emulated by shadowing `eqv?` in user code, `match list` reads 0.26, `literal integer equality (false)` 0.30 and all rows 0.27,
  control loops taking Shen/Scheme about 2.2 ns more a turn; `compile pipeline` 0.85 to 0.89 and `bytecode VM` 0.94 to 0.96. That charges a whole call per test, which an inline sound test would not, so these are bounds.
- **What x86-64 costs, 2026-11-05, Ryzen VM over M3 Max, 103 rows:** Shen/JIT 1.30, Shen/Scheme 1.14. `bytecode VM` 1.48 and 1.12, on Shen/JIT with 78% of its samples in `exec` and 3.1% of its time collecting. Not memory, slots, constant loads
  or padding (each above). `exec` makes real calls, so loop registers would not apply. Counted below.
- **`bytecode VM` counted, 2026-11-05,** per run, by the difference of two run counts: on the M3 Max from `time -l`, and on the Ryzen VM under Valgrind's callgrind in a container, as `perf` is blocked there, with IPC taken at 4.6 GHz.
  | Per run | Instructions, M3 Max | IPC | Instructions, Ryzen VM | Loads, stores | Time | IPC |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | Shen/JIT | 14,284 | 6.6 | 13,981 | 4,230, 2,018 | 859 ns | 3.5 |
  | Shen/Scheme 0.53 | 20,814 | 7.1 | 17,226 | 4,169, 1,659 | 895 ns | 4.2 |
  - **Instructions explain most of the gap between the machines.** Cycles on the VM over the M3 are 1.83 for Shen/JIT and 1.40 for Shen/Scheme, 1.31 relatively. Shen/Scheme takes 17% fewer instructions on x86-64, and Shen/JIT 2% fewer: about 1.18 of that 1.31. The rest is IPC, with 45% of Shen/JIT's instructions touching memory against 34%.
  - **Shen/JIT is still ahead on the count on both,** 0.69 and 0.81 of Shen/Scheme's instructions.
  - **Not allocation.** Time outside collections stays 816 to 854 ns with a semispace from 512 MB down to the image's floor of about 3 MB, past and within the L3, and the M3 Max reads 554 to 568. A size that fits L2 could not be tried.
  - **Not tried:** registers in loops that make real calls, spilling around them, which `exec` is, and which outnumber loops that call nothing about 2.4 to 1 on the kernel suite. x86-64's memory operands: the next entry.
- **Memory operands, and the moves around CACHE, 2026-11-06,** a Ryzen 5 5600X VM with gcc 9.4, idle, and an Apple M3 Max at load 2 to 3, against the build before. Counted by callgrind, per instruction, on `bytecode VM` and `compile pipeline`, a load and a compare of the same value are only 1% to 3% of what runs, as most values are read again or stored. More goes on moves: a load to R0, a store and a move to CACHE, or CACHE to R0 and back. Now a result goes to CACHE first and is stored from it, `=` with a constant compares where the value is, and a Boolean test reads CACHE. 6 fewer lines.
  - **Counted on the VM:** `bytecode VM` 13,731 to 13,054 instructions and `compile pipeline` 277,984 to 262,089, 0.951 and 0.943, with the same loads and stores, and generated code 1.1% smaller.
  - **Time, alone,** with 0 to 8 definitions compiled first, best of 5 at each. On the VM `compile pipeline` at depths 7 and 5 0.928 and 0.931 (0.91 to 0.97), and `bytecode VM` at depths 9 and 7 1.004 and 1.004. On the M3 1.010 and 1.006, and 0.965 and 0.967. In the suites, best of 5: kernel rows 1.006 and 1.009, port rows 0.993 and 0.993. Workloads never used for tuning, best of 7: 0.93 to 1.00 and 0.89 to 1.00. `numeric equality (integer/fractional)` read 1.26 on the M3 from one low sample, and alone 0.993.
  - **The pipeline moved less with placement.** On the VM at depth 7 it read 156 to 167 ms before, by what compiled first, and now 150 to 153. In the suite it read 1.015, so one placement can hide the gain. NOPs after each loop head are no way to try more placements: they run each turn, and took it to 155 to 235 ms.
  - **That corrects the entry above.** 5% fewer instructions left `bytecode VM` alone on the VM, and 5.7% fewer took 7% from `compile pipeline`, while the M3 reads the other way round. So the count does not predict time here, and how much of the gap between the machines it explains is less sure than the 1.18 there says.
  - **Rejected: a load based on CACHE going straight to it,** `ldr x21, [x21, #5]`. On the VM instructions 0.931 and 0.904 and no better in time, kernel rows 1.004 and port rows 1.001. On the M3 `match list` 1.16 and 1.09 at every placement, flat as NOPs were added where the build before grew with them, against 1.00 for a load to another register and a move. A load from any other base straight to CACHE does not do this. Why is not known.
- **Against Shen/Scheme 0.54, 2026-11-06,** both on kernel 43.4 with user code open, on the Ryzen VM, idle, and an Apple M3 Max at load 2 to 4. Rows are the best of 5 in alternation, and the realistic programs alone are the best of 7.
  | Shen/JIT over Shen/Scheme | Ryzen VM | M3 Max |
  | --- | ---: | ---: |
  | Kernel rows (0.53 before) | 0.348 (0.377) | 0.332 (0.366) |
  | Port rows (0.53 before) | 0.359 (0.413) | 0.367 (0.430) |
  | `compile pipeline` alone, depths 7, 5 and 9 | 1.02, 1.06, 1.01 | 1.02, 1.03, 0.96 |
  | `bytecode VM` alone, depths 9 and 7 | 1.05, 1.04 | 0.88, 0.92 |
  - **The rows gained where Shen/Scheme now pays for a sound `=`.** A test against a numeric literal was `eqv?`, and is now guarded. On the VM its control loops take 1.66 times as long, `literal integer equality (false)` 1.80 and `match list (multiple clauses, matching)` 2.10, which now reads 0.70, where it read 1.47. The M3 reads the same: 1.48, 1.72 and 1.91.
  - **The realistic programs lost their lead.** Its Boolean checks and equality paths gave Shen/Scheme, against the same programs under 0.53 in the same suite, `compile pipeline` 0.83 to 0.87 on the VM and 0.88 and 0.90 on the M3, `bytecode VM` 0.94 and 0.98 on the VM and 0.78 and 0.82 on the M3, `symbol equality (true)` 0.66 to 0.71 and `list membership (last item)` 0.43 to 0.51. On the VM it is now ahead of Shen/JIT on both programs, by 1% to 6%. On the M3 `compile pipeline` is level, and Shen/JIT keeps 8% to 12% on `bytecode VM`. In the suite, the same programs read 1.03 to 1.07 on the VM, and 0.91 to 1.02 on the M3.
  - **Rows still behind, on the VM:** `list equality (early mismatch)` 1.27, `list allocation (three live generations)` 1.19, `allocating recursive call` 1.16, `closure allocation` 1.11. On the M3: `numeric equality (integer/fractional)` 1.12, and four rows at 1.08 to 1.10.
  - **Not measured:** Shen/Scheme with user code sealed, and why these programs differ by machine.
- **`bytecode VM` and `compile pipeline` profiled, 2026-11-06,** to find why Shen/Scheme 0.54 leads them on the VM with more instructions. Valgrind on the VM, by the difference of two run counts and over the last 100 M instructions of a trace, and `sample` on the M3 Max. Valgrind's low addresses save Shen/JIT about 4% of its instructions here, in constant loads.
  | Per run on the VM | `bytecode VM` | Shen/Scheme | `compile pipeline` | Shen/Scheme |
  | --- | ---: | ---: | ---: | ---: |
  | Instructions | 13,056 | 15,223 | 262,096 | 334,368 |
  | Loads, stores | 4,220, 2,012 | 3,660, 1,369 | 67,173, 35,345 | 74,723, 38,056 |
  | Taken branches per 1000 instructions | 74 | 106 | 76 | 111 |
  | Instructions in a straight run | 13.5 | 9.4 | 13.2 | 9.0 |
  | Code touched | 2.9 KB | 24 KB | 17 KB | 35 KB |
  | Stores overwritten unread | 16.6% | 21.9% | 29.8% | 21.5% |
  | IPC, at 4.55 GHz | 3.3 | 4.1 | 3.8 | 5.0 |
  - **Where it goes, instructions on the VM and samples on the M3:** in `bytecode VM`, `exec` 75% and 80%, `env-lookup` 22% and 16%. In `compile pipeline`, `free-vars` 30% and 33%, `union-vars` 15% and 12%, `append` in C 9% and 12%, `normalise` 9% and 8%, `simplify` 9% and 7%, `member?` 6% and 7%, the collector about 2.5%. `append` costs about 211 instructions a call, and its loop is already tight.
  - **Frame traffic is large, and not what costs on Zen 3.** 30% of `exec`'s instructions load or store a slot, and `free-vars` reloads a term's head for each clause, up to five times. Yet a chain through a slot takes 0.22 ns a turn, as through a register, for any base register, and 0.44 ns with the base moved between store and load, a longer loop: the store's value reaches the load with no latency. On the M3 the same chain takes 1.82 ns against 0.27. So the M3 pays for slots and the VM does not, and Shen/JIT still does better on the M3. Fewer slots should not be expected to close the gap on x86-64. **Rejected before:** spare registers as copies of slots, above.
  - **Nor is it the front end, as far as a trace can tell.** Shen/JIT has fewer taken branches and longer runs, and touches less code. Two simple predictors, by address alone, miss about as much on both: 2-bit counters 164 and 156 a run, 4,198 and 4,393, and last targets 0 and 26, 1,908 and 1,735.
  - **Not known:** what holds its IPC down. The VM's guest has no hardware counters, as `/sys/bus/event_source/devices` has no `cpu`, so `perf` would not help whatever `perf_event_paranoid` says. Mispredicted returns and memory-order flushes are candidates that only counters can tell apart.

## Native Windows (2026-11-04)

Windows 10 Pro on the VM's Hyper-V host, all 12 threads of the Ryzen 5 5600X, gcc 16 in MSYS2's UCRT64, against the VM's last rows above:
the same processor, though one is a guest and one the host. No Shen/Scheme beside it.

- **All rows:** 0.961 open (median 0.989), 0.939 sealed (median 0.981). Canonical 0.93, applications 1.10, prepared execution 1.03.
- **Small loops gain:** eight saved registers against six, so four loop registers against two. Many control loops take 0.67 to 0.75 of their time.
- **The loss is a fixed cost per process.** Long rows are level or better (`realistic-vm-9` 1.00, `kernel-n-queens` 0.86). First writes to
  the semispaces cost about 13 ms against 3, without huge pages; a process that does nothing takes 2.3 ms against 0.26.
- **Left as it is:** large pages need a privilege a user must be granted, and a smaller start would trade the one payment for more collections.

## Prolog, against SWI-Prolog and Shen/Scheme (2026-11-04, Apple M3 Max)

Microseconds of CPU time per iteration, best of the rounds, timed inside each process after a warm-up, collection included. SWI-Prolog
10.0.2 with -O, Shen/Scheme 0.52 on kernel 43.1. Each program in Prolog and as `defprolog`; `zebra`'s `.shen` file is Prolog syntax and
`qsort` has no Prolog file, so both are left out. Last recording:

| Program | SWI -O | Shen/Scheme | Shen/JIT | JIT / SWI -O | JIT / Scheme | Peak MB: SWI -O, Scheme, JIT |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| coloring | 216.8 | 151.0 | 104.8 | 0.48 | 0.69 | 9, 64, 71 |
| einstein | 1871.1 | 3302.9 | 805.3 | 0.43 | 0.24 | 8, 63, 71 |
| hamilton | 72.3 | 194.5 | 62.5 | 0.86 | 0.32 | 8, 62, 71 |
| nreverse | 12.3 | 32.3 | 12.2 | 1.00 | 0.38 | 8, 62, 71 |
| queens-8 | 79.9 | 133.8 | 66.1 | 0.83 | 0.49 | 8, 60, 71 |
| subset | 30.2 | 48.3 | 19.5 | 0.65 | 0.40 | 9, 60, 71 |
| tak | 3360.8 | 6063.2 | 1787.2 | 0.53 | 0.29 | 26, 136, 124 |
| Geometric mean | | | | 0.65 | 0.38 | |

- **Geometric means through the day, against SWI -O and Shen/Scheme:** first recording 0.85 and 0.50, inline `lazyderef` 0.72 and 0.42,
  walking two lists in the unifiers 0.71 and 0.42, inline `deref` 0.68 and 0.40, a later closure 0.66 and 0.39, last 0.65 and 0.38.
- **With the occurs check off,** as SWI-Prolog does none: 0.65 of SWI -O and 0.40 of Shen/Scheme with its check off too.
- **A recording at a load average of about 7 read about 10% slower on every row, a control binary included.** It was thrown away, and
  the driver now refuses to record above a load of 3.
- **`tak` is not evidence for runtime changes.** It needs `(prolog-memory 1000000)` on both Shen engines and allocates that per query,
  needlessly, and a kernel hook could fix that.
- **The campaign's Prolog rows, against the recorded Shen/Scheme:** 1.79 on 2026-11-01, 0.73 on 2026-11-02, 0.37 on 2026-11-04.

## Workloads never used for tuning

`make bench-independent`, added 2026-11-03: the kernel's test suite (38 programs), its extension tests, the standard library install (22 files),
the contract examples and startup. They mostly load, compile and typecheck, which the campaign hardly measures. Median wall time of nine
rounds, in ms. Shen/Scheme cannot install the standard library, which defines a name its port already has.

| Machine, date, build | Startup | Kernel tests | Extensions | Stdlib | Contract |
| --- | ---: | ---: | ---: | ---: | ---: |
| M3 Max, build of 2026-11-01, timed 2026-11-03 | 4 | 468 | 32 | 142 | 24 |
| M3 Max, 2026-11-03, with exit tests | 3 | 268 | 20 | 76 | 12 |
| M3 Max, 2026-11-04, Prolog and heap work | 4 | 215 | 21 | 69 | 13 |
| M3 Max, 2026-11-04, kernel 43.2 | 4 | 190 | 20 | 67 | 13 |
| Shen/Scheme, M3 Max, 2026-11-03 | 185 | 969 | 256 | - | - |
| Ryzen VM, 2026-11-04 | 2 | 277 | 23 | 84 | 13 |
| Shen/Scheme 0.52, Ryzen VM, 2026-11-04 | 241 | 1305 | 342 | - | - |
| Windows 10 on the Ryzen, 2026-11-04 | 7 | 309 | 37 | 111 | 21 |
| M3 Max, 2026-11-06, kernel 43.4 | 5 | 193 | 27 | 71 | 14 |
| Shen/Scheme 0.54, M3 Max, 2026-11-06 | 58 | 808 | 156 | - | - |
| Ryzen VM, 2026-11-06, kernel 43.4 | 2 | 274 | 30 | 84 | 14 |
| Shen/Scheme 0.54, Ryzen VM, 2026-11-06 | 70 | 1049 | 200 | - | - |

- **The gains hold outside the benchmarks.** On 2026-11-04 the kernel's test suite takes 0.20 of Shen/Scheme's 964 ms on the M3 Max and 0.21
  on the Ryzen VM, against 0.36 and 0.43 for the campaign.
- **It caught what the campaign could not.** Reserving 1 TiB per semispace on macOS read 1.52 at startup and 1.15 to 1.18 on the short
  workloads, 2026-11-04; the campaign times inside the process. The reservation went to 64 GiB.
- **It shows compile costs.** Open inlining and exact traces (2026-11-03) cost these workloads 3 to 5% of compile time while the benchmarks
  gained: open inlining 1%, the rest most likely the bookkeeping for exact backtraces.
- **THORN rows, added 2026-11-06.** Nothing above runs for long, so these time a prover searching, with its wall-clock limit taken away, on the problems of `tests/thorn.expected` that take it long enough: `set`, `L`, `schubert` and `ec`. The other three take little more than loading it, which is 42 ms on the M3 Max and 48 ms on the Ryzen VM. Median of nine rounds, in ms, at the build of that date: M3 Max 268, 217, 212 and 268, Ryzen VM 334, 293, 273 and 347. Each binary makes its own executable with the standard library, and each run is checked against that file. Not quite never used for tuning: profiling THORN is how `get-time`'s interning was found. Against Shen/Scheme 0.54, the same day, median of nine: on the M3 0.22, 0.38, 0.32 and 0.47, and on the VM 0.20, 0.38, 0.32 and 0.47. Loading THORN takes it 190 and 244 ms; less that on both sides, 0.23, 0.46, 0.37 and 0.61, and 0.20, 0.47, 0.37 and 0.60.

## Release builds compared with 0.17 (2026-12-14)

Built the 0.17 tag and the tree with direct substitution and tail checks using
`make release` on the same M3 Max (macOS arm64) and Ryzen 5 5600X (Linux x86-64
VM). Each used its own libraries and generated files. Both manifests matched.
These figures include all changes since 0.17, including changes to the libraries
being loaded. The kernel tests and numeric sources were the same for both builds.

Median process CPU in ms and peak RSS in MiB, 0.17 → current. Each pair ran in
random order after a warm-up pair. Used 13 pairs except for startup on Linux
(61) and repeats on macOS (41 for startup, both test suites, THORN set and
the numeric run). Startup evaluates `1`. Module loads evaluate `(+ 1 2)`.
The independent suite supplied the kernel, extension and THORN checks. Each
binary built its own standard library executable for THORN. The numeric rows
build `tests/bench/numeric-typed.shenmod` closed and run it separately, checking
all five results.

| Workload | M3 CPU | Ryzen CPU | M3 RSS | Ryzen RSS |
| --- | ---: | ---: | ---: | ---: |
| Startup | 2.82 → 2.63 | 2.03 → 1.74 | 3.9 → 3.4 | 7.3 → 7.3 |
| Kernel tests | 172.8 → 156.7 | 228.1 → 212.6 | 48.6 → 47.4 | 48.9 → 48.8 |
| Extension tests | 30.0 → 26.7 | 35.6 → 32.0 | 31.3 → 17.5 | 32.6 → 19.0 |
| THORN set | 234.1 → 194.0 | 298.5 → 258.0 | 202.8 → 197.2 | 202.3 → 197.9 |
| THORN L | 181.0 → 168.7 | 245.9 → 236.4 | 50.4 → 47.9 | 51.1 → 48.4 |
| THORN schubert | 176.7 → 165.8 | 234.2 → 224.4 | 47.3 → 46.9 | 49.1 → 47.9 |
| THORN ec | 212.7 → 205.7 | 282.1 → 280.3 | 42.0 → 41.9 | 45.2 → 44.6 |
| Load Datalog | 70.6 → 64.7 | 90.0 → 79.7 | 44.3 → 39.7 | 47.3 → 42.3 |
| Load HTTP | 64.8 → 60.3 | 84.8 → 77.5 | 40.9 → 40.3 | 41.9 → 40.8 |
| Load Git | 136.3 → 123.6 | 181.6 → 162.0 | 44.2 → 43.5 | 47.2 → 44.7 |
| Build numeric | 30.5 → 29.3 | 37.9 → 36.3 | 23.6 → 18.8 | 25.7 → 21.0 |
| Run numeric | 125.1 → 125.2 | 148.5 → 148.6 | 15.7 → 15.0 | 17.4 → 16.8 |

The initial 13 pairs put the numeric run 0.3% slower on the M3. Repeating
reduced the difference to 0.1%. Median startup wall time fell from 3.57 to
3.39 ms on the M3 and from 2.17 to 1.86 ms on the Ryzen.

| Executable size in bytes | macOS arm64 | Linux x86-64 |
| --- | ---: | ---: |
| Shen/JIT | 1,849,056 → 1,806,193 | 1,878,568 → 1,832,433 |
| Closed numeric | 374,672 → 320,584 | 404,184 → 368,840 |

### Repeating the release comparison (2026-12-14)

`tests/bench/releases.py` runs the
same twelve workloads on demand. It shares the independent suite's kernel and
THORN setup and checks. It alternates the order of each timed pair and keeps
the raw samples in JSON. The regular benchmark and CI keep their existing jobs.

Ran 13 timed pairs after warm-up on each machine above, comparing 0.17 with
the same compiler and runtime as in the first comparison. All executable
sizes matched the earlier measurements exactly. Median kernel CPU fell from
172.6 to 159.3 ms on the M3 Max and from 229.4 to 212.5 ms on the Ryzen.
Numeric CPU differed by at most 0.2% on each machine.

Linux can count the launcher's memory between fork and exec in the peak.
Holding an extra 15 MiB in Python raised the peak reported for `/bin/true`
by 15 MiB on the Ryzen VM. The tool reports that reference separately.
It measured 9.82 MiB alongside 9.83 MiB at startup for both builds, so
neither this run nor the earlier Linux startup row resolves the memory
used by Shen/JIT alone.

### A performance history across releases (2026-12-14)

The guide gains a Performance history page, written by `tools/perf_history.py` from
`perf-history/`, and `tests/bench/history.py`, which measures releases for it.

Considered and rejected:

- **Running the comparison in release CI and chaining the ratios.** Each pairwise ratio
  carries the runner's noise, a few percent. Multiplying them across releases makes that
  noise drift like a random walk, and a chart of it shows trends nobody caused. The
  hardware of GitHub's runners also changes underneath, and the macOS runner throttles
  processes.
- **Fetching the data from release assets when the guide renders.** Release downloads
  cannot be read cross-origin, and the offline guide could not show the page.
- **Measuring every release again for each new one.** Every published number would move
  with each refresh, and each refresh would take longer than the last. Nor would it be
  more exact. The Mac measured 0.10 to 0.18 twice, an hour apart. Between the two runs,
  medians moved by up to 6.5% (THORN set in 0.17). Each release's ratio to 0.17 moved by
  up to 4.3% (THORN set in 0.12), and startup's by about 10%. Each run's own noise, from
  repeating its newest release, was under 1% for those. A run's noise thus understates how
  far another run differs. Native code's size moved by up to 4%; collections, code objects
  and the peak heap were identical.

What was kept:

- **Runs that are never rewritten, a file per release.** A machine's first run measures
  every release, each round running every release once, each round starting from a
  different one. A later run measures only the releases the machine lacks, beside its
  newest and oldest on record. The page scales the new releases' timings by how that run
  measured the newest against its record, which takes out a uniform shift such as the
  6.5% above. The run is kept only if the oldest then matches its record, within 5% or
  twice the noise, and the exact counts agree. Otherwise the machine has changed, and
  every release is measured again, as a new series. The two runs above pass the check:
  taking the second run's 0.9 as added to the first, beside 0.18 and 0.10, 0.10 then
  differed from its record by at most 3.3% (THORN ec's wall time), and the exact counts
  agreed. Memory is not scaled, and is compared by its smallest sample, as a peak's noise
  only adds pages: a trial run of 0.18 against the Mac's record, on a busy machine, moved
  0.9's median peak in the kernel tests by 5.1%, but its smallest by 1.8%. Each release a
  run adds is a file of its own, `perf-history/runs/MACHINE-PLATFORM/SERIES/VERSION.json`,
  with one line per figure and times to the microsecond, so a refresh adds files and
  changes none. Runs are made on the owner's machines, on request, from the published
  archives as users install them.
- **The newest release runs twice in each run, under two labels.** The difference between
  its two medians is that run's noise, which the page states. For a run that adds
  releases, the page takes how far the oldest reference moved as noise too.
- **Exact data first.** Executable sizes come from the archives alone, for every platform.
  Each workload also runs once with `SHEN_JIT_STATS=1`, for counts that do not depend on
  the machine's speed. Before 0.18, releases report only collections and code objects
  compiled; peak heap and native code start with 0.18.
- **Charts, not tables.** A table with a column per release would soon be too wide.
  Executable sizes are a grid of small panels, one per platform, with the releases along
  the axis, each value relative to the newest release on a scale all the panels share.
- **An interactive view of each machine's runs.** The view reads the raw runs. The reader
  picks a measure (wall time, CPU time, memory or one of the runtime's counts) and two
  releases. For every workload it shows the median change, the spread of the second
  release's runs and the run's noise, and says "within noise" when the change is smaller
  than that. Choosing a workload shows every run of it in each release, with a line
  through the medians. Releases measured in different runs compare through the scaling,
  with the check's error in the noise. The view is a small script with no libraries, in
  `site/perf-history.js`. Without JavaScript, the page shows static panels of time and
  memory instead.
- **The charts are made when the guide is, from the data, which alone is committed.** They
  are files in `build/perf-history/`: SVG for the sizes, and for each machine its static
  panels with its runs as JSON; the script is in a file of its own. They inline as fenced
  blocks marked `chart`, which both pandoc's filter and `tools/guide.shen` put in the page as
  they are. That way the charts use the guide's colour variables, follow its light and dark
  themes, work offline, and need no image or raw HTML support in the `markdown` library.
  The page is written by hand, and names the text made from the data, the size section and
  each machine's, in fenced blocks marked `include`, which both renderers parse in place.
  Its headings stay in the source, so the search index and the table of contents keep them;
  the machines' headings are not in the index. `make guide` writes the files first, so the
  Pages job, the native renderer and `make dist` need no step of their own, and
  `make check-docs` checks that the data renders and that the page includes each section.
  Until 2026-12-15 the page and charts were generated into `docs/` and
  `perf-history/charts/` and committed, and `make check-docs` failed if they were not what
  the data gave. That showed what a measurement did to the charts in its diff, but each run
  rewrote a few thousand lines of HTML that no one reads, so only the data is committed
  now. A commit of data alone still counts as documentation in `tools/ci-mode.sh`.
- **Windows is measured too, through `GetProcessTimes` and `K32GetProcessMemoryInfo`.**
  Its peak working set is not comparable with peak resident memory elsewhere. That path
  is untested so far.

A workload a release cannot run is recorded as unavailable, with its error, from the
warm-up round. Paths are stripped from the error, as the data is public. Measuring
0.1's executable, standing in for two releases, showed that this works. That run was
only a check of the tool, and nothing was kept: `load datalog` and the closed build
were unavailable there, and the stats gave collections and code objects only.

The first recorded runs, on 2026-12-14, timed 0.9 to 0.18, 7 rounds, with the tests of
kernel 43.7. One ran on an Apple M3 Max with macOS 15.8.3. The other ran on a Hyper-V
virtual machine with 4 cores of a Ryzen 5 5600X, running Ubuntu 20.04. Timings start at
0.9, the first release on kernel 43.7 with modules: earlier releases run an older
kernel and load libraries with `-l`, so only startup and THORN would compare. Sizes need
neither, and go back to 0.1. All ten timed releases ran the kernel's tests. 0.9 and 0.10
have no `git` library, and 0.9 to 0.11 cannot build the closed numeric program. Only 0.18
reports the peak heap and native code, so the page offers each count only for the
releases that report it. The noise from repeating 0.18 was under 1.5% for every workload
but startup: 5.7% on the Mac and 3.4% on the virtual machine, for a run of about 3 ms.

0.19 was added on 2026-12-15, the first run to add a release to a series: on each machine
it timed 0.19 beside 0.18 and 0.9, 7 rounds. They ran the tests of kernel 43.7 from
`.deps/kernel-43.7`, as `make deps` now gives 43.8 and another kernel needs a full run.
Both runs were first refused. The check took the peak heap for a count that every run gives
exactly, and 0.18's was 1 KB off its record in three workloads, and 1.3% off in the closed
numeric build on the Mac. Three runs of THORN schubert on 0.18 gave 32767 KB once and 32768
twice. The numeric build gave 11676 KB each time, against 11823 on record: the program's
paths are in the heap, and each run works in a new temporary folder. The peak heap left the
exact counts, as native code's size had already. Collections and code objects agreed on
both machines, and the times did: 0.9 was within 3% of its record after scaling, except
startup's CPU time on the Mac, 6.7% for a run of about 2.5 ms, within twice its noise. The
two runs were then kept from their measurements, without timing them again.

0.19 is within about 2% of 0.18 in every workload, and no move repeats on the other machine.
It compiles 7 more code objects in the kernel's tests and 10 more in the extension tests,
and its peak resident set in the kernel's tests is about 1.1 MiB higher on both machines,
with type error locations in the image. The macOS executable grew 1.0%, from 1.81 to
1.82 MB.

0.20, on 2026-12-15, was timed on each machine beside 0.19 and 0.9. On the Mac the run was
kept, but on the virtual machine it was refused twice, by startup's peak resident set alone: every release
read 16.5 MiB, and then 14.8 MiB, in all seven samples, against 12.5 for 0.9 and 13.1 for
0.19 on record. On Linux a child's peak starts from the size of the process that forks it,
and the measuring Python process held more than shen-jit needs to start, more or less as it
had loaded and allocated by then: with 40 MiB held in it, startup read about 4 to 6 MiB
through the fix below. The startup memory recorded on Linux since 2026-12-14 was the
launcher's; the other workloads' peaks are well above it, and were the releases' own.
Leaving startup's memory out of the check and the page would have kept the series, but the
figure was wrong, so each run is now started by `tests/bench/rusage.c`, a few lines of C
that fork it, wait for it and write its wall time, CPU time and peak to a file. Python only
starts the helper. `/bin/true` now reads 1.05 MiB, where it read 14 to 16.5. The helper is
part of the harness, so both machines measured every release again, 0.9 to 0.20, in new
series: startup's peak on the virtual machine is now 4.65 MiB for 0.9 and 4.17 for 0.20.
On the Mac, where the peak never included the launcher, memory is as before, and startup's
wall time fell from 3.14 to 2.80 ms for 0.20, as Python's fork is no longer timed; its noise
fell from 5.7% to 0.6%. The Mac's earlier run of 0.20 was not kept, as its new series has
0.20. The comparison of two builds, `tests/bench/releases.py`, measures through the helper
too.

0.20 is within 1.4% of 0.19 in time on both machines. Its memory is within 2% of 0.19's
except loading `http` on the virtual machine, 3.7% higher, beyond its noise of 0.3%; on the
Mac it moved 0.1%. Its executables grew by 72 bytes.

One of 0.20's seven startup runs on the Mac took 20.7 ms, against 2.80 ms for its median and
2.6 to 3.8 ms for the other thirteen, its repeat's included, with 2.5 ms of CPU time, as
usual: the process waited, as a run of 3 ms can on a desktop with other work, here at a load
of about 2.7. The old series has one too, 14.6 ms for 0.16 with 3.3 ms of CPU. Startup's
runs over the releases alone, in fresh processes, gave such a round once in three. The
medians are unaffected, but the view sized its scale to every run, so comparing 0.20 with
an older release ran the scale to ±690% and flattened every other workload, and startup's
chart of every run was squashed the same way. The comparison's scale now fits the medians
and the noise, and the runs within twice as far; a run beyond stops at the edge with an
arrow. The chart of every run fits the medians and the runs within as far again as the
medians spread, or a tenth of the largest, and draws one beyond as an arrow at the edge.
Each mark's title still gives every run.

0.21, 0.22 and 0.23 were added on 2026-12-29, all three in one run on each machine, beside
0.20 and 0.9 and with the tests of kernel 43.7. Both runs were kept at the first attempt:
after scaling, 0.9 was within 3.2% of its record on the Mac and 3.6% on the virtual machine.
The three were missing because `HISTORY_VERSIONS` still ended at 0.20, so AGENTS.md now
names it under Releasing.

Of 0.23 against 0.20:

- **Most workloads take less time on both machines:** the kernel's tests 6% less on the Mac
  and 8% on the virtual machine, THORN set 10 and 13%, loading `datalog`, `http` and `git` 5
  to 10%, and the closed numeric build 14 and 16%. Most of that came with 0.21. THORN ec is
  the same.
- **The closed numeric program takes 47% longer on x86-64,** 219 ms from 149, since 0.22,
  which brought the code generator written in Shen/0. The Mac's time is within 2%. Three
  runs of each part, pinned to a core, in ms, 0.21 and then 0.23: spectral 20.7 and 53.4,
  n-body 2.7 and 4.5, mandelbrot 13.9 and 22.5, heat 60.0 and 82.9, matmul 45.5 and 49.6.
  The new generator copied float registers with `movsd`, which SLJIT had been patched not to
  do, and keeps a loop's buffer bounds in the frame. The first is fixed after 0.23, and the
  second is not ([numeric.md](numeric.md)).
- **Startup on x86-64 went from 1.6 to 2.1 ms** in 0.22. On the Mac it is as it was.
- **Executables are smaller,** by 1.6% on macOS, 6% on Linux x86-64, 8% on Windows and 28
  and 37% for the static Linux ones. The dynamic Linux arm64 one is 2.6% larger.

0.24 was added on 2026-12-30, from its published archives, beside 0.23 and 0.9. After scaling, 0.9 was
within 3.4% of its record on the Mac and 1.9% on the virtual machine, but for startup, 8.5 and 4.8%.
Of 0.24 against 0.23, and against 0.21, the last with the C runtime:

| Workload | M3 Max | Ryzen VM |
| --- | --- | --- |
| Startup | -11%, -10% | -11%, +17% |
| The kernel's tests | -12%, -13% | -10%, -12% |
| Extension tests | -12%, -13% | -6%, -7% |
| THORN set | -7%, -12% | -8%, -15% |
| THORN L, schubert, ec | -5, -9, -4%; -6, -8, -3% | -7, -7, -6%; -8, -8, -4% |
| Loading `datalog`, `http`, `git` | -11, -13, -12%; -12, -15, -11% | -12, -8, -9%; -11, -9, -9% |
| Closed numeric build | -15%, -16% | -7%, -8% |
| Closed numeric program | 0%, +1% | -33%, -1% |

- **The closed numeric program is back where 0.21 had it on x86-64,** 148 ms from 219.
- **Startup on x86-64 is the one workload still behind 0.21,** 1.9 ms from 1.6.
- **Memory and code are level.** The peak differs by at most 1.2 MiB, and native code by 1% or less, or 2 KB in the two smallest.
- **Executables grew** by 2.0% on macOS, 2.3% on Linux x86-64, 2.5% on Windows and 3.5 to 3.7% on Linux arm64.

0.25 was added on 2027-01-01, from its draft's archives, beside 0.24 and 0.9. After scaling, 0.9 was
within 4.1% of its record on the Mac and 1.6% on the virtual machine, but for startup, 11.4 and 9.4%.
Of 0.25 against 0.24, and against 0.21, the last with the C runtime:

| Workload | M3 Max | Ryzen VM |
| --- | --- | --- |
| Startup | -3%, -12% | 0%, +17% |
| The kernel's tests | -2%, -14% | -2%, -14% |
| Extension tests | -2%, -15% | -2%, -9% |
| THORN set | -4%, -16% | -3%, -17% |
| THORN L, schubert, ec | -2, -2, -1%; -8, -10, -4% | -2, -2, -1%; -10, -10, -5% |
| Loading `datalog`, `http`, `git` | -4, -1, -4%; -15, -16, -14% | -3, -2, -2%; -13, -11, -11% |
| Closed numeric build | -4%, -19% | -3%, -11% |
| Closed numeric program | -2%, -1% | -1%, -2% |

- **The gains are small but on every workload except startup,** whose change is within its noise.
  Several are too, such as the kernel's tests on the Mac, where the second run differed by 3.4%.
- **Startup on x86-64 is still the one workload behind 0.21,** 1.9 ms from 1.6.
- **Memory and code are about level.** The peak of THORN set is 2.7 and 3.2 MiB higher, of some 180,
  and the others differ by at most 1.2. Native code differs by 1.5% or less, but for the closed numeric
  build, 2.0 to 2.7% more, and its program, 2 to 3 KB less.
- **Executables grew** by 0.7 to 1.0% on every platform.

## Single operations against the C runtime (2026-12-29)

The program benchmarks do not show what one operation costs. 0.22 replaced the C runtime,
and some of what that did for speed was lost without a benchmark noticing: a call to C from
four isolates at once took 66 times as long. Reading the C sources beside today's as a
checklist, 622 techniques, found 176 that are absent or only partly there. Many of those
cost nothing that can be timed. `tests/bench/operations.py` holds the timings that told
which do, so that each fix is measured by the same rows.

0.21 and then the day's `main`, in ns, the best of 5 rounds, on the M3 Max and on the Ryzen
VM, pinned to a core but for the isolates:

| Operation | M3 Max | Ryzen VM |
| --- | --- | --- |
| A call to C; from four isolates at once | 7.4, 26; 8.1, 538 | 16, 37; 17, 76 |
| A call to C with a string of 1,024 | 67, 386 | 47, 519 |
| `pointer->bytes` of 256 | 13, 28 | 15, 31 |
| Receiving `[1 2 3]`; 1,000 numbers, in µs | 229, 443; 14, 49 | 300, 536; 23, 65 |
| Sending 100,000 numbers in rows, in one run; with gaps between, in ms | 1.6, 4.6; 2.0, 10.8 | 3.7, 6.3; 4.4, 12.1 |
| Polling an empty channel | 12, 47 | 16, 69 |
| Starting one of 500 isolates that stay, in µs | 153, 151 | 37, 90 |
| A float divided by 2 | 4.1, 16 | 8.2, 19 |
| `(= X 5)`, X a string | 1.3, 2.0 | 1.5, 2.8 |
| `(absvector 9)` | 1.5, 2.8 | 2.9, 3.7 |
| A global set after the code was compiled | 0.91, 1.39 | 0.65, 1.53 |
| XXH64 of 8 bytes; `gensym` | 8, 19; 80, 147 | 11, 25; 131, 223 |
| Typed loops, a byte: storing; summing a view | 0.37, 0.93; 0.42, 1.33 | 0.43, 1.08; 0.66, 1.54 |
| `clz` in typed code | 0.56, 0.68 | 0.76, 1.73 |

Faster than 0.21: catching `simple-error` (14, 7.8 and 21, 11), dividing an integer by 2 (8.9,
1.4 and 12, 1.2), and `write-byte` on macOS (18, 9.3).
