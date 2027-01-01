# Numeric types, registers, inlining and checked access

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

## A byte index on the last round (2027-01-01, M3 Max)

In `tests/typed/loops.shen`, `loop-strided` ends when the first index
reaches its limit. The next read would catch an overflow of the second
index, but on the last round there is no next read. Starting the second
index at 8 and stepping by the greatest fixnum, a dot product of one pair
of zeros gave 0.0. The same rule let a sum inside a difference overflow
and come back into range before anything checked it.

Checking every such addition took matrix multiplication from 40.45 to
44.33 ms (ten alternating rounds). Instead, `stride-loop` keeps the step
unchecked when it goes straight back to the index and the next round
must either access bytes at it or leave through a single exit. The test
must be a comparison of fixnums independent of that index. The exit
checks the index before computing the result. In `loop-strided` the only
new instruction is a second `fix+` of 0 after the loop. Other shapes
check the addition itself.

Against 48cfafd7, medians in ms over 20 alternating rounds of the typed
numeric programs after warmup, every check equal. Matrix multiplication
40.40 to 40.48, Mandelbrot 16.34 to 16.39, spectral 11.89 in both,
n-body 1.624 to 1.630 and heat 46.12 to 46.08.

### Nested tests, and an index that the test reads

That shape was too narrow. It allowed one test, which could not read the
index, so other loops checked each step. Of 2,803 typed definitions in
the libraries 12 had lost their unchecked steps, most of them through
`net-ipv4.sum-storage`, the checksum, which has two tests and two calls
of itself. None of the numeric programs has such a loop.

`loop-body` now follows any nest of comparisons of fixnums. A step stays
unchecked where every own call accesses bytes at the index, and each exit
checks it, unless a test on the way there bounds it or has checked it
(`enter-branch`). All 12 have their unchecked steps again, and matrix
multiplication has the code it had.

Medians in ms over eight alternating rounds, sealed and optimised,
collecting after warmup.

| Work | 48cfafd7 | One test only | Nested tests |
| --- | ---: | ---: | ---: |
| `net-ipv4.sum16`, 64 KB, 6,000 times | 52.4 | 66.9 | 52.5 |
| `net-ipv4.sum16`, 1,500 bytes, 200,000 times | 43.8 | 54.3 | 43.9 |
| `net-ipv4.sum16`, 20 bytes, 3,000,000 times | 45.1 | 45.6 | 45.2 |
| Sum of bytes, a variable step, the index tested | 19.5 | 26.8 | 19.6 |
| The same with a second test | 25.4 | 32.5 | 25.5 |

Random loops with up to four nested tests, several own calls and two
indices, stepped near the greatest fixnum, agree with an exact model in
Python over 172,800 calls. At 48cfafd7 each of 40 files of 12 such loops
had a wrong value.

### Tests that compute or read

The tests before the index's access could still only compare registers
and constants, so a bound such as `E - 1` or a test of the byte at the
index brought the check back at each step. A test, or a let before one,
may now be anything that only computes and reads (`only-reads?`). It may
see an index past the greatest fixnum, or raise, but every way on from
there ends in an access or a check, so the loop ends in an error
whatever it found. Writes, calls and loops are still refused.

Medians in ms over six alternating rounds, sealed and optimised.

| Loop | 48cfafd7 | Comparisons only | Reading tests |
| --- | ---: | ---: | ---: |
| 16-bit scan, `E - 1` in the test | 18.4 | 24.1 | 18.4 |
| Byte scan with a sentinel | 21.0 | 24.9 | 21.0 |
| Byte scan, `bytes-length` in the test | 24.6 | 25.6 | 24.5 |
| `word-ops.step-plus-zero` | 18.0 | 22.5 | 17.9 |

No typed definition in the libraries changes. Three test loops stay
16 to 30% slower than at 48cfafd7, as nothing else would catch the overflow
of their sums: `loop-nested-step`, `loop-unread-step` and
`buffer-guarded.span-next`. So does `loop-marks`, whose store would
catch it. A rule for that alone is not worth its code.

### Exits go by what the branches emitted

`checked-exits` first worked out which tests settle the index by reading
them again with the facts at the loop's head. The branches are emitted
with the facts of the tests around them, and more facts can make a bound
less exact: once a test finds `N` below `E`, `N + 1` is `word+`, which
counts as a sum that may pass the greatest fixnum and bounds nothing. In
`loop-bound-after-test` the branch then emitted no check, the exit relied
on one, and the loop returned 0. Random loops had missed it.

`enter-branch` now records each index that it bounds or checks
(`settled`), and an exit checks the others. All 3,072 loops with two
tests, the second against a bound made from the first's variable, agree
with the model over nine inputs each, where 192 of the 27,648 calls were
wrong. So do 820,800 calls of random loops with such pairs of tests.

### A fact about no register

Fuzzing those tests found a wrong answer that came with the headroom
facts, after 0.24. In `loop-fact-of-none`, `(fx+ (fx+ J D) 1)` lost its
outer check and the loop returned 0.

What a test compares may be a let's variable whose value has no register
yet. `let-env` binds it to `[word none]`, and `highest-of` recorded its
headroom under `none`. `headroom-of` binds the variables of lets to
`[word none]` too, so the next sum held by one took that headroom for its
own. `word-of` now gives a register only when it has a number, so that
no fact is recorded or found under `none`.

626,400 calls of random loops agree with the model. They have computed,
reading and `and` tests, lets, and sums of sums near the greatest
fixnum. Without the change to `word-of`, 8 of 150 files had a wrong
value.

## Constants in word registers, and a headroom of 0 (2027-01-01, M3 Max)

Running random typed programs beside an exact model in Python, and
reading the changes since 0.24, found three mistakes in the lowerer.

- `headroom-of` gives 0 for a value it knows nothing of, and
  `headroom-sum?` took adding 0 to be within that. An unchecked step
  past the greatest fixnum, plus 0, then counted as a fixnum, and what
  was computed from it was not checked. Starting at 1 with a step of
  the greatest fixnum, a loop returned 1 where it should have raised
  "integer overflow". It came with the headroom facts, after 0.24. The
  constant must now be above 0. Adding 0 to such a step is checked
  again, as in 0.24.
- `kind` counts a let's constant as a word, but `let-bound` keeps the
  constant in a slot. In `(let V (fixnum 1) (word.of V))` the let was
  taken for a 64-bit word and its body, lowered later, for a boxed
  value, which was then read as a fixnum and not as 8 bytes. 0.24 has
  this too. `register-of` now keeps the kind it was asked for. The word
  is still boxed on the way. Binding the constant as a register operand
  would avoid that, but would change the code of every let of a
  constant for a case that is rare.
- `reusable` compared a let's register with the next free one without
  asking whether it was a register. `(word.of 5)` gives a constant
  operand, so a let of it around an `if` did not compile. 0.24 has this
  too.

`tests/typed.shen` has a case of each.

One difference from the model remained, as in 0.24. A step past the
greatest fixnum raised nothing when the loop ended without using it.
[The next change](#a-byte-index-on-the-last-round-2027-01-01-m3-max) fixed it.

## Module load time after word register allocation (2026-12-31, M3 Max and Ryzen VM)

Building the lowerer and the JIT separately against their earlier
counterparts put most of the extra TCP load time in the lowerer. On
ARM64 the JIT also cost time on smaller modules. Turning off register
coloring did little for loading and would lose the gains in word loops.

Sampling TCP loading on the Mac found list membership, association
searches and register kind inference high in the profile. Changing
the kernel's general list searches did not help. The biggest saving
came from how the lowerer builds the list of bound names. It made
a list for each child and took unions of those lists, including
when checking which parameters a loop keeps. Callers only test
membership, so one accumulator suffices. On the Ryzen VM this alone
took TCP loading from 330 to 314 ms in six rounds with the faster
let guard, against 324 ms before the word changes.

The lowerer also handles atoms before matching compound forms, matches
a primitive once before checking its operands, and tests whether a let
can be nested before asking again what register its value needs. The
occurrence checks follow the rest of the list in tail position. The
small-body check stops past 48 leaves before checking whether the
body can be inlined. On ARM64 the common tag masks, such as 7, encode
by counting the low ones directly. The general encoder counted the
61 zeros above them in the complement.

Lowering the typed definitions again with the same modules loaded
gave identical bytecode for all 1,455 definitions checked.

Ten rounds, shuffling the builds and reversing the order on alternate
rounds. Each load starts in a fresh process with sealing and optimization
enabled. The table gives median paired changes in elapsed time. The
first two columns compare with the simplified word JIT. The last two
compare with the build before the word optimizations. Negative means
less time.

| Work | M3 vs simplified | Ryzen vs simplified | M3 vs earlier | Ryzen vs earlier |
| --- | ---: | ---: | ---: | ---: |
| Load TCP window | −9.9% | −8.1% | −6.7% | −5.5% |
| Load JSON | −6.4% | −3.7% | −3.5% | −2.9% |
| Load Markdown | −5.7% | −2.9% | −3.6% | −1.9% |
| Load regex | −4.8% | −3.2% | −3.0% | −2.1% |
| Load network marks | −8.4% | −3.9% | −2.6% | −1.8% |
| Network marks scan | +0.1% | 0.0% | −2.5% | −1.2% |
| TCP window, 200 runs | +0.6% | +0.7% | −1.5% | −1.4% |
| Typed helper, short | +0.4% | 0.0% | −22.0% | −32.2% |
| Typed helper, long | −0.4% | −0.1% | −38.0% | −35.8% |
| Typed single loop, short | +0.6% | +0.1% | −22.0% | −33.1% |
| Typed single loop, long | −1.0% | +0.2% | −37.7% | −40.9% |

The network and word loops collected after warmup. TCP loading now
reached nine collections instead of eight on both machines. With a
512 MiB semispace and no collections, the four modules still took
2.5–5.7% less time on the Mac and 1.4–4.1% less on Ryzen than before
the word changes (six rounds).

The small difference in TCP execution came with more collections.
On the Mac the semispace after warmup and collection shrank from
47,090 KB to 32,768 KB. In eight rounds of 500 runs with the normal
heap, the timed work collected six times instead of four on both machines. It took 0.8%
more time on the Mac and 0.2% more on Ryzen than with the simplified
JIT, still 1.8% and 2.0% less than before the word changes. In 25
runs with no collections, the change from the simplified JIT was
under 0.1% on the Mac and −0.6% on Ryzen. Leave the heap policy alone.

## Simpler word code and shift counts (2026-12-31, M3 Max and Ryzen VM)

A shift pair could use a stale constant. With D initially 3, shifting 16
right by 3 into D makes D equal to 2. Shifting D left by D must give 8.
The JIT used the old count of 3, combined the instructions into a mask
and returned 16. The opposite order failed too, on x86-64 for counts
from 33. The two examples are in `tests/native.shen`.
`tests/word_aliases.py` compares 107 native functions on eight inputs
each with Python arithmetic modulo 2^64, including the exact error
when boxing an out-of-range word. It covers overwritten counts,
live intermediates, multiply and accumulate, copies, a join and a
loop under register pressure. Before the fix, 117 checks failed on ARM64
and 59 on x86-64. Refusing either fold when the count came from the
first destination fixed all of them.

### What pays for itself

Starting with that correction, turn off one optimization at a time.
Five rounds, shuffled order reversed on alternate rounds. The largest
costs of removing an optimization on the typed word loops were these.

- Without coloring, the three forms took 30–31% longer on short keys
  and 32–39% longer on long ones on the Ryzen VM. Keep coloring.
  Giving a copy partner priority over the first available register
  made little difference in a separate comparison. Drop that preference.
- Without ARM64 constant hoisting the long loops took 10–15% longer.
  Keep it, counting constants in the existing register walk.
- Without lowerer bounds the single-loop form took 9–11% longer on
  Ryzen. Keep the bounds and the lowerer's reuse and branch layout.
- Materializing constants immediately instead of deferring them cost
  at most 3% on the typed loops on ARM64 and 6% on Ryzen. Removing the
  ARM64 multiply-add folds moved the helper loop by +3% on short keys
  and −4% on long ones. Drop both, the register constant table and the
  search for dead temporaries.
- A smaller candidate also dropped JIT fixnum facts and cached
  lengths. It took 24% longer than the corrected build on short
  keys in the helper loop on ARM64 and 12% longer on Ryzen.
  Keep one bit per register for values known to fit a fixnum, cleared
  at joins, and reuse positive cached byte bounds for lengths. Drop
  the special length/unbox pair and its separate loop-slot scan.

Only ARM64 still combines opposite logical shifts. Both counts must
be the same literal and the second instruction must overwrite the
first result. This needs no register-value or liveness prediction.
In all, the JIT lost 339 lines net, 259 in `scalar.shen0`.

### Combined results

Nine rounds with all three builds, reversing the order on alternate
rounds. Median paired changes in elapsed time, negative for less time.
The first two columns compare with the full optimization set before
the fix. The last two compare with the runtime before the two word
optimization commits. All used the same libraries and sealed, optimized
code. Short keys are 1,171 ASCII names. Long keys repeat each name
with a separator five times.
The word loops check their answers against a Python implementation.

| Work | M3 vs full | Ryzen vs full | M3 vs earlier | Ryzen vs earlier |
| --- | ---: | ---: | ---: | ---: |
| Typed helper, short | +11.5% | +3.2% | −21.6% | −32.1% |
| Typed helper, long | +1.9% | +2.1% | −41.4% | −35.9% |
| Typed single loop, short | +6.1% | +2.9% | −20.7% | −33.1% |
| Typed single loop, long | +6.4% | +2.5% | −38.6% | −41.4% |
| Native, short | +2.4% | +0.7% | −4.8% | −10.0% |
| Native, long | +0.3% | +0.6% | −7.7% | −0.5% |
| Network marks scan | +0.2% | −1.3% | −2.9% | −1.1% |
| TCP window transfer | +1.0% | 0.0% | +5.5% | +2.5% |
| Load TCP window | −1.6% | −0.1% | +4.2% | +2.9% |
| Load JSON | −1.2% | −0.3% | +2.9% | +0.9% |
| Load Markdown | −2.1% | −1.6% | +3.0% | +0.9% |
| Load regex | −1.3% | −1.0% | +3.0% | 0.0% |

The short helper loop on ARM64 gave up the most. It took 6.08 ns/key
against 6.02 for native. The simpler code recovered some of the cost of
loading modules. The apparent TCP slowdown prompted a check of when
the collector ran.

### TCP window transfers and collection timing

On both machines, `SHEN_JIT_STATS=1` showed eight collections through
warmup for all three builds. After 25 timed runs the earlier build
still had eight, while the full and simplified builds had nine.
On the Mac, after an explicit collection following warmup, the
semispace was 52,194 KB in the earlier build and 47,090 KB in both
newer builds. The same work could reach the next collection sooner.

Median paired change in elapsed time for the simplified build versus
the earlier runtime. Each run transfers 128 KiB at each of three
simulated round-trip times. The short comparisons used 12 rounds
each and the longer one used six. Negative means less time.

| Timed work after warmup | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| 25 runs, original procedure repeated | +4.5% | +3.4% |
| 25 runs, collect before timing | −2.0% | −2.0% |
| 25 runs, 512 MiB semispace, zero collections | −2.6% | −1.6% |
| 500 runs, collect before timing, normal heap | −2.1% | −3.2% |

Collecting before timing kept collections out of the short test.
The simplified build was faster in all 12 rounds of each controlled
short comparison on both machines. Over 500 runs it was still faster
with four timed collections to the earlier build's three. A collection
falling inside the short timing window explains the apparent slowdown.

## Lowerer branch layout for unboxed tests and `into-if` (2026-12-31, M3 Max and Ryzen VM)

Follow-up inspection of unboxed word loops on ARM64 and x86-64 found two
small branch-layout gaps in `src/lowerer/`:

- In `into-if` (`src/lowerer/registers.shen`), when one arm of an `if`
  was already a variable residing in the target register `R` (as in
  `let J = P + 8; I = if J < E then J else E` after dead-binding reuse),
  emission still generated a branch over an unconditional `jump` to skip
  the empty arm (`b.ge L1; b L2; L1: mov; L2:`). Checking `already-in?`
  in `into-if` omits the `jump` — negating the test when the `then` arm
  is already in `R` and branching directly to `End` when the `else` arm
  is.
- In `negatable?` (`src/lowerer/emit.shen`), loop-exit branch inversion
  excluded unsigned word comparisons (`wu<`, `wu<=`) even though
  `word-unless-u>=` and `word-unless-u>` already exist in the instruction
  set and JIT, and only looked through variable-to-variable `let`
  bindings (`[let X [var Y] C]`) rather than general unboxed `let`
  bindings created by inlining helper calls like `word.u<`. As a result,
  loops guarded by an unsigned word exit test placed the cold exit inline
  at the top of the loop and jumped over it with a taken branch on every
  iteration. Extending `negatable?` to `wu<`/`wu<=` and general `let`
  bindings (matching `let-bound`'s `unboxed?` rule) moves the cold exit
  out of line so the loop body falls straight through (`cbnz`/`test+jne`).

Rejected in the same investigation:

- **JIT `CSEL`/`CMOV` conversion for single-move diamonds**: converting
  `word-unless-*` + `word-move` into `csel`/`cmovcc` placed the compare
  and select on the loop-carried index and address-generation critical
  path for predictable clamping branches, regressing the `define-native`
  long-input kernel by +11.9% on M3 Max and short-input variants by
  +2.5–4.2% on the Ryzen VM. Keeping the predictable single branch from
  `into-if` alone gave the gains with zero regression.
- **Caching a second maximum-width read bound in `scalar.shen0`**:
  storing `len - (MaxW - 1)` in the unused write-limit slot of mixed-width
  read-only buffers reduced wide loads from two bounds checks to one, but
  computing it in the function prologue added an unpredictable length
  branch on mixed short/long keys (+8–11% on short keys on both machines)
  and displaced one hoisted constant register on ARM64 (+4.4% on long
  keys).

Measured against the preceding commit across 11 alternating rounds
(negative means less time):

| Work | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| Typed word-loop kernels, helper form (short / long) | −6.7% / −9.4% | −1.9% / −5.8% |
| Typed word-loop kernels, single-loop form (short / long) | −6.6% / −21.1% | −3.8% / −14.1% |
| `net/marks` scan (`marks.shen`) | −0.2% | +1.1% |
| `tcp-window` transfer (`tcp.shen`) | −0.3% | −0.8% |

Combined with the preceding commit, idiomatic typed word-loop kernels
reached parity with or beat `define-native` on both architectures (short
and long inputs on M3 Max and the Ryzen VM).

## Word register allocation, range facts and ARM64 code generation (2026-12-31, M3 Max and Ryzen VM)

Typed code that already lowered into unboxed word registers still trailed
`define-native` on loops that mix 64-bit word arithmetic, byte loads and
fixnum bounds. Inspecting the generated code on both architectures found
five general causes:

- Short-lived unboxed `let` bindings kept distinct virtual word registers
  until 12 of the 16 were taken, and constant arguments to inlined loops
  entered through a boxed slot and dynamic `word-number` tag check.
- `word.to-fixnum` and `word-box` repeated signed 62-bit range checks on
  values already bounded by masks, logical shifts, narrow loads or
  `bytes-length`; `bytes-length` followed by `word-number` tagged, stored,
  reloaded and untagged the length even when the slot was dead and the
  cached buffer bound already held it.
- Non-negative lengths and subtractions of a positive constant (`E = N - K`)
  did not record a floor or headroom in the lowerer, leaving `fx- N K`,
  `fx+ E K` and `fx+ P K` under `P < E` with overflow checks.
- The JIT assigned physical word registers purely by static use count with
  no live-range sharing, spilling live loop variables on x86-64 (4 GPRs)
  and inflating register usage on ARM64.
- ARM64 only encoded contiguous masks and three popcount constants as
  logical immediates, reconstructed repeated 64-bit multipliers inside
  loops on every iteration, and emitted separate `mul` + `add`/`sub` and
  `lsl`/`lsr` mask pairs.

Implemented in `src/lowerer/` and `src/runtime/jit/`. The constant
tracking and `bytes-length` fusion in 2 and the `madd`/`msub` folds in 5
were [dropped later](#what-pays-for-itself):

1. **Lowerer reuse and constant loop parameters**: reuse a dead unboxed
   binding's register once four word registers are live (`nest-let?`), and
   place constant numeric arguments to inlined loops directly into their
   target registers without a temporary boxed slot.
2. **JIT straight-line word tracking and `bytes-length` fusion**: track
   known fixnums and lazy 64-bit constants across the 16 word registers in
   straight-line blocks, folding constant word ops, eliding redundant
   zero-offset `fix+`/`fix-` and `word-box` range checks, simplifying
   unsigned comparisons against zero (`cbz`/`cbnz`), improving loop-slot
   liveness across `again`, and fusing `bytes-length` + dead-slot
   `word-number` using cached byte bounds when non-zero.
3. **Lowerer non-negative floor and headroom bounds**: record `floor = 0`
   for `bytes-length` and unsigned narrow loads (`u8`/`u16`/`u32`), and
   `headroom` from `X - K` (`K > 0`) and `P < E`/`P <= E` guards, omitting
   provably safe overflow checks while keeping checks where overflow
   remains possible.
4. **16-register word liveness, move coalescing and priority coloring**
   (`scalar.shen0`): build the 16-bit interference graph across loops,
   coalesce non-interfering `word-move` pairs within the physical budget,
   and re-rank color classes by combined loop-weighted use.
5. **ARM64 repeating logical immediates, loop constant hoisting and word
   peepholes**: generalize `logical-imm` for all valid ARM64 repeating
   bitmask immediates (for `and`, `tst` and `imm`), hoist loop-used wide
   constants into unused ARM64 GPRs (reloaded in `scalar.refresh` after
   calls), and fuse dead-temp `word*` + `word+`/`word-` into `madd`/`msub`
   and matching `shl K; shr K` / `shr K; shl K` pairs into single masks.

Rejected:

- **ARM64 shifted-register `add`/`sub`/`and`/`or`/`xor` fusion**: fusing
  `lsr #7` + `eor` in `ops.rotate` (`tests/bench/operations/typed.shen`)
  regressed `rotate a word` from 0.50 to 0.75 ns (+48%) on M3 Max because
  the 2-cycle shifted ALU operation serialized after `ror` instead of
  running the shift in parallel. Dropping it restored `rotate a word` to
  0.51 ns while keeping `madd`/`msub` and shift-pair mask gains.
- **x86-64 memory-operand folding**: after 16-register word coloring cut
  loop spills sharply on x86-64 (shrinking typed word loops by ~30–33% in
  code size), the remaining stack operands did not justify adding
  x86-specific memory-operand encodings.

Measured across 11 alternating rounds (negative means less time):

| Work | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| `net/marks` scan (`marks.shen`) | −3.2% | −0.9% |
| `tcp-window` transfer (`tcp.shen`) | −6.1% | +0.9% |
| Typed `matmul` (`numeric-typed`) | −6.2% | — |
| Typed `trace` (`trace-typed`) | −2.4% | — |
| Typed word-loop kernels (short / long) | −26.9% / −32.5% | −32.9% / −33.2% |
| Module load (`json`, `markdown`, `regex`, `tcp`) | +3.0% to +5.9% | +0.8% to +3.2% |

All `bench-operations` rows in `typed`, `values` and `primitives` stayed
within 0.97–1.06×, and `independent.py` (kernel tests, extension tests,
contract examples and THORN) remained within 1.00–1.03×.

## JSON escapes and the input view (2026-12-31, M3 Max and Ryzen VM)

The earlier experiment removing the string's input view made an array
of 200 escaped strings look slower. Repeating it after 400,000 scalar
parses, 80,000 small objects and 375 object arrays reproduced a 2.0%
loss on M3 Max and 4.1% on the Ryzen VM. With the escaped row shortened
to one parse, the original program had collected seven times and the
one without the view six. With all 540 parses both had collected seven
times. Allocating less earlier moved a collection into this row.

With 256 MiB semispaces there were no collections. The difference fell
to −0.1% and +0.6%. In one process alternating the two paths into the
same parser, with a collection before timing each, the difference was
under 0.4% on both machines. The original row measured where the work
fell in the sequence, including GC.

Pass the checked input range straight to the grammar. An eight-digit
number now takes five allocations instead of six, measured with a
collection at each allocation. Check for u first and compare simple
escapes directly. The grammar already requires four hexadecimal digits
for a Unicode escape, so decode the four positions without a second
validation loop. Keep the surrogate checks and stream offsets. In the
original order the escaped row now took 17.8% and 15.7% less time.

Median elapsed time changes in 15 alternating pairs, sealed and
optimised, collecting after warmup before timing each row. Negative
means less time. Each array of strings has 200 elements. The mixed case
has two escaped BMP letters, a newline and an escaped surrogate pair.

| Work | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| Eight-digit number | −20.0% | −17.5% |
| 70-byte object | −3.8% | −1.2% |
| Mixed escapes | −20.1% | −16.3% |
| Simple escapes | −5.9% | −5.9% |
| Unicode escapes | −24.7% | −22.5% |
| Lines of the grammar guide as JSON | −4.1% | −3.1% |
| Mixed escapes through a reader | −16.7% | −13.1% |
| Simple escapes through a reader | −4.7% | −2.9% |
| 200 objects | 0.0% | +3.6% |
| Plain strings | +1.2% | +5.6% |
| Repository paths | +4.3% | +5.3% |

The losses without escapes varied with the run. In separate processes
per workload with the default heap, eight pairs, the object array took
0.1% and 1.4% longer, plain strings −1.0% and +1.3%, paths +1.2% and
+2.1%. With 128 MiB semispaces the path list still cost 1.7% more on the
VM. Mixed escapes gained 18–20% in both isolated runs.

## Checked range copies (2026-12-31, M3 Max and Ryzen VM)

`buffer.bytes-range` and `buffer.string-range` check the logical view and
relative range once, then copy straight from the backing storage. This
saves a temporary slice and its second view check. Both cursor captures
use them, as do the Git library's copies of text from a larger view.
Git still borrows views where it needs to keep or pass on a range.

With collection at each allocation in a saved program, subtracting one
iteration from 21, a four-byte cursor string followed by a four-byte
byte capture went from four allocations to two on both machines.
Each iteration seeks back to the beginning. The packet example reads
a six-byte header and copies a 256-byte payload. The Git line splitter
reads a 95 KB Markdown file. These three timings exclude loading.

For full commands, build the closed Shen Git client against each library
tree with the same launcher. The test repository contains the 411 files
under lib, src and docs. Replace the middle line of each top-level Shen
file in lib and Markdown file in docs/development-log longer than 50
lines. Stage the 25 documentation changes and leave the 39 library
changes unstaged. Output matched Git byte for byte on both machines.

Median change in elapsed time within 25 alternating pairs after warmup.
Negative means less time. Commands include startup and output.

| Work | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| 500,000 cursor capture pairs | −17.4% | −23.5% |
| 200,000 packets | −3.1% | −6.5% |
| 450 patch line splits | −15.3% | −19.5% |
| `diff` | −1.7% | −1.1% |
| `diff --cached` | −1.9% | −0.8% |
| `status --short` | +0.8% | −2.1% |
| `ls-files -s -z` | −2.8% | +1.1% |
| `ls-tree -r -z HEAD` | −0.4% | +2.2% |

The unstaged diff was faster in 21 and 23 pairs respectively. Treat
status and listing results as inconclusive. With 12 copies of the tree
under separate prefixes, 4,932 entries and 31 pairs, listing the index
took 1.1% and 1.8% less time, listing the tree 0.5% and 0.1% less.

## Loading grammar and measuring temporary views (2026-12-31, M3 Max and Ryzen VM)

JSON's grammar rules have no type signatures. Omitting the two extra
typed clients per rule in a diagnostic build did little for TCP either.
Keep those entry points. Load only the descriptor, range operations and
byte reader with grammar. The full buffer/read module adds the multi-byte
readers and word. A client can load it later and use the same descriptor.

Against the original read-only API, medians of 15 alternating pairs on
the M3 Max and Ryzen VM respectively. Loading grammar alone took 3.5%
and 2.8% less time open, 2.7% and 3.9% less sealed and optimised. With
sealing and optimisation on, JSON loaded 2.3% and 2.7% faster, TCP 1.0% and
2.8% faster. JSON parsing changed by less than 1% either way. The short
TCP window run took 3.4% and 1.6% longer over 25 repetitions, even with
similar losses after shifting code. Heap growth differed. Starting with
64 MiB semispaces and collecting before timing removed the difference
on the Mac but still cost 2.0% on the VM. At 250 repetitions after a
collection with the default heap, 11 pairs, the differences were +0.5%
and +0.1%. The short-run loss remains unexplained on the VM.

### Temporary view experiments

Under collection at every allocation, subtracting one iteration from 21
in a saved program, a typed little-endian 32-bit read allocates once
through a fresh string view or a fresh slice, zero times on a view
already made or directly from a source. The sealed string-view read
still calls buffer.make and then buffer.read-u32-le. The source version
emits word-load32. Median ns per call including dispatch over 11 shuffled
rounds of 1.5 million reads on the same eight-byte string:

| Input | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| Fresh string view | 10.24 | 15.02 |
| Fresh slice of a view | 13.83 | 21.48 |
| Existing view | 5.28 | 7.19 |
| String as source | 1.93 | 2.07 |

In separate library experiments, copying four bytes to a string and four
to bytes from a cursor, then resetting it, took 23% and 32% less time
when each copy used the checked range directly. The pair went from four
allocations to two. The Git patch line splitter over a 95 KB Markdown
file took 12% and 23% less time with a direct checked string capture,
measured in isolation over 12 alternating pairs.

Passing the input range straight to the JSON grammar removed one of six
allocations parsing an eight-digit number. Over 15 alternating pairs that
saved 15% and 16%, and a 70-byte object took 6% and 3% less time. The
array of escaped strings took 2% and 5% longer. The experiment changed
the call path as well as the allocation. Only JSON constructs a string
view in the libraries so far, and its grammar crosses an untyped call.
Leave general scalar replacement aside. A checked range copy has more
callers and also works in untyped code.

## Read-only byte sources and views (2026-12-31, M3 Max and Ryzen VM)

Typed code can pass a string or writable storage to the same byte reader
through an explicit identity conversion. A bounded read-only view reuses
the existing view layout. Giving its field readers the struct's field
positions and register kinds lets a sealed loop check the view once and
load bytes in registers. A grammar can borrow a read-only capture from
the original input. Writable captures from such input copy their bytes.

An ASCII symbol hash over 1,171 names, including the loop and symbol name
lookup, took 18.90 to 8.28 ns/key on the M3 Max and 25.64 to 15.23 on the
Ryzen VM when the typed caller stopped copying each string. Passing the
same string directly from untyped code already took 8.05 and 15.06.
These are medians of 15 shuffled rounds. The hash arithmetic is unchanged.

Elapsed time changes, medians of 13 alternating pairs against the previous libraries
with the same executable on each machine. Negative means less time.
Loading and compilation are timed separately from running the workload.

| Work | M3 Max | Ryzen VM |
| --- | ---: | ---: |
| JSON, one 70-byte object | −0.8% | −2.2% |
| JSON, array of 200 objects | +1.8% | −2.0% |
| JSON, 200 strings with escapes | −2.9% | −2.3% |
| JSON, 42 KB of repository paths | −2.1% | −3.7% |
| JSON, one 256 KiB string in an array | −20.8% | −19.2% |
| HyperLogLog++ string updates | +1.0% | +0.5% |
| Markdown guide parsing | −0.3% | 0.0% |
| TCP window transfers | −0.1% | −0.1% |

The decoder avoids one input copy. Building objects, decoded strings and
number tokens still costs the same work. HyperLogLog++ already hashed
strings in place through an untyped helper. Loading all read accessors
with buffer cost Markdown and HyperLogLog++ 7–9% in load time. With the
bounded operations in the optional buffer/read module the cost fell below
2%. Grammar loads it, so JSON still took 4.4% and 5.5% longer to load,
and the TCP benchmark 3.5% and 4.2%.

## Short-lived word bindings (2026-12-31, M3 Max and Ryzen VM)

The lowerer kept each binding's register until the end of its scope.
A chain of dependent lets could exhaust all 16 word registers and send
the whole loop back to boxed arithmetic. With four or fewer left, when
the next binding is the last use of a computed value, emit the computation
inside that binding. This keeps evaluation order and lets the existing
register stack reclaim the temporary. In the typed regression test, 37
word primitive calls become register operations and a back edge.

Medians of eleven alternating rounds against 5e72ad6c. The hash is an
ASCII loop over 1,171 names with the mixer written out. The window scan
reads 536 consecutive bits from a full 1,024-bit TCP presence map, varying
the start position. The transfer runs the three delays in the TCP window
benchmark 25 times after warmup.

| Work | M3 before | After | Ryzen before | After |
| --- | ---: | ---: | ---: | ---: |
| Expanded mixer, ns/name | 620.91 | 8.06 | 787.61 | 13.03 |
| Same hash using helpers, ns/name | 7.70 | 7.71 | 14.03 | 14.04 |
| 600,000 window scans, ms | 25.94 | 24.96 | 43.30 | 41.54 |
| TCP transfers, ms | 26.18 | 26.27 | 44.87 | 44.65 |
| Load the TCP benchmark, ms | 227.72 | 233.27 | 303.95 | 309.32 |

The scanner now qualifies for inlining. Suppressing its inline body in
a diagnostic build saved about 1% of TCP load time on Ryzen. The full
suite's geometric mean was 1.00 on both machines with no result differences.
Independent workloads other than startup were within 2% in seven rounds.

Rejected a whole-function retry with shortened scopes. It recovered the
hash loop but increased TCP load time by 6% on the Mac and 4% on Ryzen.

## Typed loops over buffers, against the C runtime (2026-12-29)

Times are ns an element, on an Apple M3 Max (macOS arm64) and the Ryzen
VM (Linux x86-64), from `make bench-operations` with its typed group.
The C runtime is that of 0.21, the last release with it, whose machine
code for these loops was compared instruction by instruction. "Before"
is the commit before the one described.

- **Stores of fixnums use the limits a loop keeps.** A loop keeps the
  address of each buffer and the first index past its end, but a store
  that checks that its value fits left this out and looked at the
  buffer's header each round.

  | | Before | After | C |
  | --- | --- | --- | --- |
  | Fill bytes | 0.94, 1.09 | 0.37, 0.49 | 0.37, 0.43 |
  | Fill words of 32 bits | 0.96, 0.87 | 0.37, 0.44 | 0.37, 0.44 |
  | Copy bytes | 1.05, 1.10 | 0.50, 0.71 | 0.51, 0.62 |

- **One limit for elements and bytes.** A buffer read both as doubles at
  an index and at a byte offset kept nothing. Now an element is an access
  of eight bytes at its offset. The limit is in bytes, so an element's
  index below it can be multiplied without overflow, and a second
  comparison checks its last byte. The sum of an element and a double at
  a byte goes from 1.59 to 0.68 and from 1.97 to 0.73. C took 0.69 and
  0.73.

- **Calls on the way to an error cost nothing until they happen.** Any
  call made the JIT keep neither slots nor limits in registers, and most
  loops over a view contain one, in the message of its range error. C
  kept both, as the lowerer allows a call in a loop only where every way
  on from it leaves the loop. The slots are stored before the call and
  loaded after it, and the limits worked out again, as the call may have
  collected or freed a pointer. A slot above the call's window then holds
  what the callee left, which is always a value, as a collection clears
  what is above the top of the stack.
- A buffer that a view holds is in a slot written once before the loop.
  It kept its limits only if no jump came between, since they were worked
  out at the loop's head. They are now worked out right after the write,
  so tests before the loop, or a loop in each branch, do not matter.

  | | Before | After | C |
  | --- | --- | --- | --- |
  | Sum a view | 1.33, 1.54 | 0.42, 0.69 | 0.43, 0.66 |
  | Fill a view | 4.74, 5.28 | 3.27, 5.05 | 3.22, 4.66 |
  | Copy a view to another (M3 Max) | 5.78 | 4.12 | 4.00 |
  | Compare two views (M3 Max) | 5.49 | 4.01 | 3.44 |
  | Sum 32-bit big-endian fields (M3 Max) | 1.32 | 0.62 | 0.56 |

  A view that the loop writes to is still checked each round, in all
  three.

- **Fewer x86-64 instructions for the same work.** The Ryzen takes in six
  operations a cycle, so in loops of 13 to 20 instructions each one
  counts. The limit was loaded and then compared, where a comparison can
  read memory. The index was added to the address, where an access can
  add it. A sum of two registers into a third took a move and an add,
  where `lea` does it. Comparisons without a sign, and an `and`, loaded
  their constant first.

  | Ryzen | Before | After | C |
  | --- | --- | --- | --- |
  | Fill bytes | 0.49 | 0.43 | 0.43 |
  | Copy bytes | 0.71 | 0.64 | 0.62 |
  | Sum bytes | 0.65 | 0.54 | 0.51 |
  | Sum a view | 0.69 | 0.65 | 0.66 |
  | Rotate a word | 0.65 | 0.54 | 0.54 |
  | Mask a word | 0.65 | 0.43 | 0.43 |
  | popcount | 1.87 | 1.72 | 1.72 |

  An immediate mask alone had been tried and taken back, as it gave
  nothing. That loop had 14 operations and needed 12 to go from three
  cycles to two. The M3 Max gains 5% there and nothing elsewhere.
- The typed programs of `make bench-numeric` gain from this on the Ryzen:
  nbody 3.82 to 3.02 ms, heat 83.1 to 74.2, matmul 48.9 to 45.7 and the
  path tracer 632 to 610. **One loses:** spectral written by hand goes
  from 30.1 to 33.5. Its inner loop has the same instructions but two
  fewer. A copy of both loops in assembly took 2.96 or 3.31 ns by where
  the new one starts, and 2.96 with one `nop` more, while the old one
  took 2.97 to 3.13 the same way. Its five conversions of integers to
  floats a round fill the few units that do them, so its time depends on
  how they line up. Typed spectral does not change.
- **An address in a register on x86-64.** Typed heat was still 23% behind
  C and nbody 11%. A loop with more than two words borrows two saved
  registers for them, and the address of the buffer was loaded at each
  access, five times a round in heat. C let addresses and limits compete
  with words by use. Now the address of the first buffer takes the fourth
  register if it is used more than the word there, counting half, as it
  is only read. The word goes to the frame. The limits stay there too, as
  a comparison reads memory in the same instruction.

  | Ryzen | Before | After | C |
  | --- | --- | --- | --- |
  | Typed heat, ms | 74.0 | 60.1 | 60.1 |
  | Typed nbody, ms | 3.03 | 2.54 | 2.73 |
  | Heat by hand, ms | 86.8 | 73.3 | 71.2 |
  | Copy bytes, ns | 0.64 | 0.56 | 0.62 |
  | A double by element and one by byte, ns | 0.78 | 0.66 | 0.72 |

  The rest is level. Always giving the address the register is simpler
  and times the same here, but two loops that read one byte a round and
  carry three or four words, each step waiting for the last, went from
  0.96 to 1.11 ns and from 1.28 to 1.41. By use they do not change. The
  row "chain three words and a byte" of `make bench-operations` is such a
  loop. A second buffer gets no register. arm64 has enough for all.

- **A test in typed code branches without a Boolean.** To fuse a test
  with its branch the JIT must know that nothing else reads the result.
  The pass that finds this took every slot as read by a float, word or
  vector instruction. It now goes by the operand roles that the loader
  uses. Unboxing also looks for a float first and converts an integer out
  of the way. A sum of a list of floats goes from 1.31 to 0.95 on the
  Ryzen, where C took 0.98, and stays at 1.25 on the M3 Max.
- **Left.** Filling a view on x86-64, 4 to 8% behind C, comparing two views on
  arm64, 15%, and `clz`, which needs a test for LZCNT when starting.

## Two wrong limits in typed loops (2026-12-30, macOS arm64 and Linux x86-64)

A loop keeps the first index past the end of each buffer it uses, and a second one for stores, which is 0 when the
buffer may not be written. A pass over the loop decides which of the two each buffer needs.

- **`shen-jit.s64!` was left out of the list of stores** that this pass had of its own, since 0.22. For a loop that stored
  one in a buffer it otherwise only read, the limit for stores was never set. The store still compared its index with that
  limit, and so with what was left in the register or stack slot. It could write past the end, or into a string or a
  shared buffer, without an error.
- **The result of a call did not count as a write to its slot.** This came with the limits kept in loops with calls on
  the way out, and was never released. If the slot had held the loop's buffer, the next access used that buffer's address
  and limits.

The primitives that access a buffer are now named once, by their ranges in the inventory. The pass and the
choice of what to emit both ask there, so a new width cannot be known to only one of them. `tests/typed.shen`
runs each access in a loop at every edge, and with a value of every type in the buffer's place, private and
shared. Each must do what the primitive does outside typed code.

**Affected versions: 0.22 and 0.23.** The seven stores ran in such a loop with an index in range, one past the end,
a string and a shared buffer. Only `s64!` went wrong. On macOS arm64 it did so each time in both versions. On x86-64
the slot often holds a small number and the store is refused, but after a loop over a larger buffer it went through, on
Linux and on Windows in both. Release 0.21 and the same code without types refuse
these stores, and so does the fixed build on macOS arm64 and Linux x86-64.

## `shen-jit.apply` is a call (2026-12-25, Apple M3 Max, macOS arm64)

The proof that no register is live across a call, and the checker of
code written by hand, looked for call instructions and missed the one
primitive that calls a function. A float kept across an apply inlined
into typed code came back as whatever the callee left there. The C
runtime hid this, as it ran the callee inside a helper that saves the
registers. Both now count it as a call, so such typed code is compiled
boxed and such native code is refused.

Saving the registers around the call in the JIT was rejected: there is
one save area for all guest code, so a callee that saves its own
overwrites it, and a nested case still gave wrong numbers.

## Scheduling arguments (2026-12-17, Apple M3 Max, macOS arm64)

Compared with the build that stores foreign arity in the header. The
lowerer used to order pairs of expressions and destinations, making a
list of expressions for each dependency check, then split the ordered
pairs into two lists to emit them. Keep the pairs and emit each as soon
as it is chosen. A single walk looks for reads through any name bound to
the slot or register. The search can stop at the first available
destination until it passes over an argument that might raise or write.
Only pure arguments may pass that one.

- Ordering the pairs first and emitting them as chosen initially timed
  much alike. Emitting immediately lets the search say when a temporary
  is needed, saving a second scan. Precomputing every expression's
  bindings helped a chain of dependencies but spent most of the
  allocation savings on the recursive sample below.
- Pairing named tail arguments with their slots cost another 192 bytes
  for six arguments. Instead count the slots from 2. Looking for later
  reads before checking for an unchanged slot more than doubled the
  time to lower a call forwarding 16 arguments unchanged. Checking the
  slot first kept forwarding two to sixteen arguments within 5% of the
  original time and saved one cons per argument.
- Over 24 pairs, five passes lowering 340 recursive definitions from
  the kernel, port, libraries and loop tests took 50.90 ms against
  53.32 ms. Estimated allocation per pass from occupied heap without
  collection fell from 7.12 to 6.80 MB. A mixed sample took 2.4% less
  time and a nonrecursive one changed by less than 1%. A cycle among
  fixnum registers took 28% less time to lower. One four-argument loop
  mixing slots and a fixnum took 6.5% longer in the sequence. Run alone
  with a larger heap and zero, three or seven other definitions compiled
  first, it took 3–6% less time.
- Bytecode and normalized SLJIT traces agreed across 4,713 unchanged
  definitions and 2,358 extra cases with permutations, aliases and
  effects. Only the lowerer itself changed in the generated files.
  The first benchmark run took 5% longer overall. Four alternating
  pairs gave a geometric mean of 1.001 across 65 rows. Creating a
  large vector took 24% longer in the suite and literal float equality
  25% less time. Neither difference held in isolation with varying
  preceding allocations.

## Classifying register operations (2026-12-16, Apple M3 Max, macOS arm64)

Inferring a sum's kind and emitting it into a fresh or specified register
each had a list of operations to accept. Some checks built a copy of the
outer expression just to ask its kind. Use the instruction mappings to
recognize operations and ask once whether the operands agree. Keep
overflow proofs separate. A checked and an unchecked sum have the same
kind. A fixnum and a raw word use the same register bank but differ in
which operations accept them.

- Tried sharing just the arithmetic guards and then using the mappings
  to recognize operations. Neither moved lowering time appreciably.
  Reusing a binding's kind and checking comparisons without rebuilding
  their operands saved allocation. Keeping the test for a register
  binding in two places gave no consistent advantage over sharing it.
- In one trial, the emitter read the name of a register kind in its
  own namespace. It stopped inverting loop exit tests. A guarded loop
  took half as long again, even with unrelated functions compiled
  first. Keep the kind names together in the register lowerer and
  check the direction of a counter's exit test in the typed suite.
- Against the preceding build, 20 alternating pairs gave −0.4% for
  lowering 17 repeated workloads and +0.01% running ten loops.
  Neither difference was clear. Lowering each definition once took
  about 1,894 KB of heap against 1,924 KB, measured over 40 batches
  without a collection. The 3,089 typed definitions compared gave
  identical bytecode, including register exhaustion and boxed fallback.

## Omit joins after raising branches (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the single release scope for raising branches below, the ordinary conditional emitter
now decides once whether to allocate a join. If the first arm emitted raises, the second needs no
jump over it. This also removes the unused label left when emitting for effect. A final negated
test in an `and` can put the else arm first.

Across 3,016 typed library and program definitions including their nested code, this removed 2,160
jumps and 2,698 labels from 158,853 instructions. The remaining instructions matched after renumbering
labels and adjusting inline spans. The register emitter gained only one more pair in this corpus
when tried separately. Kept it unchanged. Testing the last instruction of a slot branch instead
saved the additional expression walks but needed nine more lines, delayed label allocation and
coupled the decision to the builder. It gave no clear timing advantage. In a separate probe over
typed tests, pressure cases and module loads, the semantic test increased visits to `raises?`
from 163,722 to 323,074.

Over 24 balanced rounds, time to lower twelve inputs moved +0.13% and six focused inputs −0.41%,
both within noise. Allocation fell by about 3 KB in 1.77 MB and 4.8 KB in 1.01 MB respectively.
Installing 1,200 fresh copies of the code for `buffer.offset` took 5.6% less time. First calls less
warm calls, an estimate of native compilation time, took 2.9% less. The JIT conservatively treats
a primitive as falling through. In the arm64 code for `buffer.u16-be`, two jumps disappeared and
one load appeared on the successful path. Its time moved −0.02% in 24 rounds with six different
amounts of code compiled first. No general runtime speedup established.

## Release raising branches once (2026-12-16, Apple M3 Max, macOS arm64)

Compared three changes to the direct branch emitter below. Each used the release scope already in
`into-if` and called `expr` for effect on a raising arm. This saved 987 temporary closures in typed
tests, buffer loops and library loads. All three made the same bytecode as before for 3,016 typed
definitions and took the same retries in the pressure tests.

Moving the test to the start of `into-h` saved two lines but made `raises?` visit 241,682 nodes
instead of 163,722. A sequence of 32 bindings took 432 visits instead of eight. This version also
changed an exit of a frozen expression outside the intended branch path, dropping a conversion
and move after an error. Inlining the test in both arms added a line and duplicated the decision.
It lowered a batch of six check-heavy and nested cases 1.72% faster than the baseline over 24
balanced rounds, but the paired difference from keeping the helper was inconclusive.

Kept `branch-into` with its arguments in the order of `into-h`. The lowerer lost three instructions
and stayed the same length in source. Lowering twelve inputs together allocated about 505 fewer
bytes in 1.77 MB. Paired median batch time moved −0.71% over 24 rounds, and nine buffer loops
together moved −0.04% over 32 pairs with different amounts of code compiled first. Both intervals
included zero.

## Write branch results directly (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the separate register traversals after the experiment below, the returning arm of
`branch-into` now uses `into-h`. Each branch already has a release scope in `into-if`.
A branch that raises still runs for effect. The general case in
`into-h` handles results that still need a move. The lowerer stays the same length.

Of 4,672 functions compared from unchanged KLambda, 369 changed. They lost 568 word moves and
20 float moves, with the same 9,012 frame slots. In `buffer-guarded.span-branch` the checked add
writes the accumulator, also its first operand. The native loop loses one move and keeps its overflow
check. The code for the function shrank from 1,332 to 1,328 bytes, with six word registers either way.

Over 24 alternating pairs that loop took 4.2% less time. With eight different amounts of code
compiled first over 32 more pairs, it took 4.1% less and the nine buffer loops together took 0.6%
less. Typed spectral norm and path tracing showed no clear change over 16 pairs. Lowering twelve
functions took about 350 ms per batch either way and allocated about 1,649 fewer bytes per set of
twelve in 1.77 MB. The general benchmarks had a time ratio of 1.00 across 65 rows of at least 2 ms.

## Rejected sharing the two register traversals (2026-12-16, Apple M3 Max, macOS arm64)

Against the single release scope for fixed destinations, tried one emitter for acquiring an operand
and writing a particular register. A second version kept direct arithmetic and bit operations ahead
of the shared rules. In typed tests, buffer loops and library loads, the four rules shared by the two
paths accounted for 4,692 of 59,578 visits. Of those, 4,047 were inlining markers, 642 conditionals
and three frozen bindings. Separate tests exercised both single and repeated thaws on both paths.

Both versions gave identical application bytecode and the same retries. They saved six and four lines,
246 and 245 instructions from the lowerer itself. Both needed a dispatcher to resume after an inline
marker or thaw. The shared marker closure captured the destination too. Lowering twelve functions
allocated about 358 more bytes in 1.77 MB. Over 24 balanced rounds, paired median lowering times moved
−0.25% and −0.39%, seven byte loops −0.04% and −0.80%, all within noise. Kept the separate traversals.
They make explicit when an operand can be borrowed and when a register must be written. In the combined
one, a catch-all conversion rule had to intercept every request for an operand before the rules that
assume a register number.

## Temporary registers when the destination is known (2026-12-16, Apple M3 Max, macOS arm64)

Against the build that shares emission for discarded expressions, measured both register counts before and
after `into` on typed tests, buffer loops and library loads. All 11,034 normal returns restored both counts.
Removing redundant releases in `down` and arithmetic reduced calls to `released` from 42,476 to 39,393.
Keeping one scope around the whole expression instead reduced them to 34,570. This still releases operand
and branch temporaries as soon as the next computation can use them. Lowering twelve functions once each
allocated 1,782,351 bytes before, about 1,776,930 with individual removals and 1,767,431 with one scope.

Kept the single scope, one rule for moving results and one allocator for new and fixed destinations.
A binding can look up the next free register without taking it. The shared helpers cost 0.6% in a separate
comparison with the scope change alone. Against the original, over 24 balanced rounds the paired median
time for repeated lowering fell 0.56% and seven buffer loops moved +0.27% within noise. The lowerer lost
nine source lines and 130 instructions. Of 4,672 functions with unchanged KLambda, only the lowerer's
own `exit` changed code, inlining the new wrapper around `into-h`. The 72 additional buffer and register
pressure cases gave byte-for-byte identical definitions.

## Numbers by operator, not by subtype (2026-11-14 and 16, Apple M3 Max)

`numbers` provides separate `fixnum` and `float` types with `fx` and `fl` operators. Distinct operators give
arithmetic a single type. Loading the module added about 1% inferences to ten kernel typed programs in one
process (1,838,779 to 1,860,901), with best-of-five times of 124.4 and 121.1 ms. Its prefixed operators and the
type names the lowerer recognizes stay global after loading.

- **Rejected: subtypes of `number`.** The ten programs took 2,430,349 inferences and 138.4 ms, against 1,838,779
  and 124.4. In the n-body force function a chain of float bindings took 2,036,363 against 4,869 as `number`.
  Ascriptions cut it to 13,505, while distinct operators took 5,885 without them.
- **Rejected: rules typing ordinary sums.** A curried `(+ X Y)` or subtraction in a rule conclusion was mistaken
  for a Prolog mode. The `shen.cons-form-respect-modes` override fixed that case but was unnecessary with
  separate operators, whose bodies inline to the arithmetic the lowerer recognizes. See "Bytes counted in
  fixnums" below for the later attempt to widen results and overload sums.

## Floats, not reals (2026-11-16)

- **Why.** The docs called a non-integer number a real, and so did the instructions, the native DSL and the C API
  of release 0.8, while the type typed code writes is `float`, with `fl+`, `fx->fl`, `floats` and `shen-jit.float`,
  and the kernel's reader parses one as `shen.<float>`. Two words for one thing confused a reader, and a double is
  no real number anyway: it rounds, and has NaN and infinities.
- **What.** "float" everywhere but this log's earlier entries and released sections of the changelog: the docs; the
  instructions `real-number` to `word-from-real`, now `float-number` to `word-from-float`; the native DSL's `real`,
  `real-box` and `return-real`, now `float`, `float-box` and `return-float`; the C API's `shen_is_real` and
  `shen_make_real`, now `shen_is_float` and `shen_make_float`, in the same slots of the function table; the
  runtime's own names, such as `T_FLOAT` and `float_place`; the heap type's name in the out-of-memory message; test
  names, and the contract examples' and Shen/Scheme's results for them with them. Old names are not kept as
  aliases: the libraries' moves into directories kept none either. Left as they were: other senses, `realloc`,
  "real-time", `realpath`, a real server or clock, SQLite's REAL storage class, `(get-time real)`, which
  Shen/Scheme accepts, and stlib's `real`, a complex number's real part.
- **Checked.** Names only: the kernel's lowered code is the same. `make test-core`, `test-libs` and
  `test-differential` pass; generated files match under the earlier release and Shen/Scheme.

## Typed definitions compiled with their types (2026-11-14 and 16, Apple M3 Max)

Under `optimise +`, the port runs the kernel's annotator on checked definitions after factorising and marks the
body before lowering. Unmarked `type` syntax cannot authorize unchecked struct reads. Using the presence of
`type` as the signal made an untyped reader crash when given an integer and changed the result of arithmetic
on a hand-written ascription. The mark also excludes definitions emitted by macros or datatypes that did not
themselves typecheck.

- Strip annotation wrappers before the ordinary lowering recognizers. They had obscured a final `true` and
  pushed small functions past the inlining limit. All 152 tested kernel definitions lowered identically with
  and without annotations. Annotating the ten typed programs took 125.0 versus 120.5 ms without it (best of
  five alternating runs).
- Keep typed analyses off the untyped path. Applying them to 548 kernel definitions added about 27% to
  lowering time (115–124 to 148–152 ms) and about 3% when loading Datalog.
- Scope the marker only around definitions. Wrapping ordinary expressions in the restoring error handler
  loses their backtrace. Annotations on shadowed variables cannot be trusted without checking their binding.
- **Rejected: one pass for a typed definition's kinds, registers and body** (2026-11-22, Apple M3 Max, load 2.5 to
  4.3). From an outside agent's branch, reviewed and measured that day. Fusing `param-kinds`, `registers-for?` and
  `untyped` gave the same kinds and body on 100,000 generated trees, but set the registers flag only from a `type`
  form or a typed field's read, where `registers-for?` takes `float`, `fixnum` or `word.t` anywhere: a definition that
  only calls the numbers library's `fixnum` or `float` stopped trying registers, and a typed callee was no longer
  inlined into it in float registers. `tests/typed.shen` has the case. Kept from the same commit: walks that stop at
  the first match (`reads?`, `reads-register?`, `frozen-binds?`, `var-occurs?`), and `mark` without its
  non-tail-recursive insert.

## Floats in registers in typed definitions (2026-11-14, 15 and 16, Apple M3 Max, against the commit before)

The third step towards typed programs: the lowerer keeps floats unboxed where the types say a parameter is one.

- **What is unboxed.** A definition with annotations whose parameters include a `float`, or that has a float
  literal, `shen-jit.f64` or `shen-jit.float`, is lowered first with its floats in the float registers hand-written
  native code has: `float` parameters read with `float-number` on entry, arithmetic and comparisons of two floats,
  reads and stores of floats in bytes, and `let`, `do` and `if` whose value is a float, each boxed only where it
  goes into a slot. Its own sealed tail calls go back to a `loop` with `again`, the float arguments moved to their
  parameters' registers after all are computed. About 230 lines of code in the lowerer, with no change to the JIT,
  which already compiled those instructions for code written by hand.
- **When it is kept.** Registers keep nothing across a function call or into a handler, so code with a `call`,
  `call-sealed`, `call-value` or `push-handler` is lowered again as usual, but for calls on the way out ("Calls on
  the way out of register code", below). So is code that computes nothing with a float in a register: a typed
  `(map (/. X (* K X)) Xs)` only read `K` to box it again for the closure. Deciding from the code made rather than
  from the source needs no second account of what inlining and the factoriser's jumps make of a definition; an
  ineligible one is lowered twice. Running out of registers, and a loop value no register can take, raise
  `no-register`, and only that makes the code again boxed; any other error raises, so that a bug in the lowerer
  does not give boxed code quietly, only slower.
- **Reads stay checked.** Every float read from a slot is `float-number`, which checks and converts, so the types
  choose what goes to registers and never what memory is read. An untyped caller passing an integer for a `float`
  gets it converted at entry, and a string raises there, as arithmetic on it would; a typed caller cannot. The
  proposal had a `float` parameter read unchecked; a check per call costs nothing in a loop, which reads its
  parameters once.
- **Two floats or two fixnums.** Arithmetic and comparisons in registers take two floats or two fixnums
  (`float-kind?`, the `float` walker and `into`). A mix is boxed, as `+` does it, and its result, if a float is
  needed, read with `float-number`; a sum of fixnums stays fixnum arithmetic, checked. Typed code mixes kinds only
  through `number`, as `float` and `fixnum` are no `number`, and the typed programs never do. Converting the other
  operand to a double, or sending an integer operand of float arithmetic back through the float walker, would give
  other results than untyped code: the float 9007199254740992 below the fixnum 9007199254740993 false for `<`; in
  `(+ (fl->number X) (+ (fx->number A) (fx->number B)))`, the inner sum of two fixnums added as doubles, so 0.5 plus
  2^53 + 1 plus 1 9007199254740992.0, where untyped code gives …994.0, and at the fixnum limit 2.3e18 where untyped
  code raises integer overflow; and the same for a C function of doubles given `(+ P Q)` or `(* P Q)` of numbers
  (2026-11-15 and 16). Tests cover all four relations in both orders, positive and negative precision boundaries,
  fixnum limits, an operand known only as `number`, and the mixed sums and C calls, through `shen-jit.apply` rather
  than inlined.
- **A value's kind in one walk** (2026-11-16, load near 4). One `kind` gives float, word or slot in one walk, and
  `float-kind?`, `word-kind?` and `kind-of` ask it; the tests for unboxing and for comparisons in registers ask it
  once for each operand. **Rejected: the two predicates walking a `let` by asking `kind-of`** the bound value's
  kind, which asks both of them again, so each level of `let`s nested in a value doubles the work, and inlined
  calls' arguments are such `let`s: a float definition with d nested value `let`s took 0.25 ms to lower at d = 8,
  3.1 at 12, 12 at 14, and 73% of lowering the tracer's `trace.samples` was in these functions. The typed code of
  the 83 benchmark and test definitions is the same either way, but for variable names.
- **float is a primitive.** `float` had a branch raising its error, a call, and a float literal, which kept it from
  inlining, so every function converting an integer called it. `shen-jit.float` does the conversion in C, and in a
  register `float-number` does it. The module defines `float` as it, which inlines where it is sealed.
- **`flsqrt`** is a primitive, `shen-jit.sqrt`, `float-sqrt` in a register, so the n-body force function, which
  called C's `sqrt` through the FFI, keeps its floats there.
- **`shen-jit.float` inline.** The float operators pass each operand through `shen-jit.float`. A definition that
  stays boxed, such as the spectral norm's row loop, which calls the element function, then called C for every
  operand: 147 ms against 84.1 with the subtypes' `+` and `*`. Compiled code passes a float on with a type test
  and leaves integers and errors to C: 94.0. The rest is that test per operand. Dropping `shen-jit.float` where the
  operand is known to be a float would need the kinds of the variables inlining binds, in boxed code too; not
  tried.
- **Float literals inline outside stage 0.** A body with a float literal was never inlined, for stage 0's sake,
  whose host may print the literal's last bits differently. Code compiled at run time has no such problem, and typed
  helpers such as the spectral norm's matrix element have floats. The boxed numeric programs did not move (below).
- **Measured** with `make bench-numeric`'s programs written as typed Shen, built with `shen-jit build`
  (`tests/bench/numeric-typed.shenmod`), with the `fl` operators, `flsqrt` and `shen-jit.float` inline: best of
  three alternating rounds, load near 3, in ms, every check equal to the last digit.

  | Program | C | Boxed | Typed | Registers by hand |
  | --- | --- | --- | --- | --- |
  | matmul | 35.9 | 324.2 | 94.9 | 41.4 |
  | mandelbrot | 14.0 | 76.9 | 23.1 | 15.4 |
  | spectral | 7.0 | 122.3 | 94.0 | 13.1 |
  | nbody | 1.0 | 35.4 | 15.7 | 1.5 |
  | heat | 22.1 | 525.3 | 154.3 | 44.1 |

  The matrix product's dot product, the Mandelbrot iteration and the grid's cells are register loops. What is left
  against the hand-written versions is integer index arithmetic in tagged slots, with overflow checks, and the
  loops around the inner one, which call it. The spectral norm's element function, 33 nodes with `fl` and `fx`
  operators, is past the inlining limit, so the row loop calls it, and only the element is in registers; at a limit
  of 48 for bodies of primitives it inlines, and its row loop takes 40.0 ms ("Up to 48 nodes", under the lowerer's
  "Sealing and inlining"). With the subtypes' `+` and `*` (rejected, above) and C's `sqrt` through the FFI, best of
  three alternating rounds at load near 4, with the boxed programs before and after this step:

  | Program | C | Boxed, before | Boxed | Typed | Registers by hand |
  | --- | --- | --- | --- | --- | --- |
  | matmul | 36.5 | 321.4 | 327.2 | 95.4 | 43.0 |
  | mandelbrot | 14.2 | 77.5 | 77.1 | 22.8 | 15.7 |
  | spectral | 6.9 | 124.5 | 123.2 | 84.1 | 13.1 |
  | nbody | 1.0 | 35.4 | 35.4 | 35.0 | 1.6 |
  | heat | 22.4 | 524.8 | 528.2 | 157.1 | 44.0 |

  Spectral took less there, as `+` and `*` passed no operand through `shen-jit.float`, and n-body far more, as its
  force function called C and stayed boxed.
- **Elsewhere** (`make bench` and `make bench-independent`, against the commit before, load average 2 to 4). The
  suite's 67 benchmarks: geometric mean 1.00, each from 0.93 to 1.05, no result different. Startup 3.79 against
  3.82 ms, medians of 40; the kernel's tests 182 ms on both; extension tests, the standard library and THORN within
  1%. The contract examples, which mostly compile, took 14.24 against 14.17 ms (medians of 40) with each definition
  walked once for type forms, and 14.71 against 14.42 walked twice, once to take them out and once for float
  parameters. The executable is 18 KB larger.

## Fixnums in word registers in typed definitions (2026-11-14, Apple M3 Max, against the commit before)

Typed numeric loops were 2 to 10 times the hand-written register versions, with only their floats in registers:
every index was a tagged fixnum in a slot.

- **First, what words would gain.** The grid relaxation's cell loop written by hand, under the typed program's
  outer loops: indices in slots as tagged fixnums 170 to 180 ms, in word registers 53, typed 165.
- **Overflow.** Word arithmetic wraps where fixnums raise, so the JIT has three instructions, `fix+`, `fix-` and
  `fix*`, that raise "integer overflow" for a result that is no fixnum: a range check, and for a product the 64-bit
  overflow flag too. The lowerer keeps `fixnum` parameters, and `+`, `-`, `*` and the bit operations over two
  fixnums, in word registers, beside the floats.
- **What the checks cost.** The typed loop, copied and edited: 132 ms as lowered, 117 with its constant 0.25 read as
  a constant rather than from a slot, 53 with no overflow checks at all, and 67 to 72 with only the loop counter's
  checked. The last sum or difference of an index into bytes has no check: of two fixnums it cannot leave 64
  bits, and one past the fixnum range is past the end of any bytes, which the access raises for; the message is
  the access's rather than `integer overflow`. A product keeps its check, as it can wrap into range. `fix+` and
  `fix-` test only the range, as fixnum operands cannot overflow 64 bits.
- **Registers as a stack.** The n-body force function ran out of float registers once each store kept the registers
  its inlined `nb.put` bound: registers taken by an expression's temporaries, by a statement, or by a value boxed
  into a slot go back once it is done, and statements see through the `let`s an inlined body binds its
  parameters with, so a stored float stays unboxed.
- **Loop arguments straight into their registers** when no later argument reads that parameter: the matrix
  product's accumulator had gone through a new register and a move each time round, 94 against 69 ms.
- **Constants.** A number argument replaces its parameter in an inlined body, as an integer did, so the
  constant of `(fl* 0.25 X)` is the code's and not a variable; `(shen-jit.float K)` of a literal folds; an inlined
  body that is then a constant, with no parameter left, is that constant. The last of these also shortens the
  kernel's own code at stage 0, where an inlined `(fail)` was loaded into a slot before being compared.
- **Measured** with `make bench-numeric`, best of three alternating rounds, load near 4, in ms, every check equal
  to the last digit; boxed programs unchanged.

  | Program | C | Typed before | Typed | Registers by hand |
  | --- | --- | --- | --- | --- |
  | matmul | 37.5 | 96.6 | 55.8 | 44.3 |
  | mandelbrot | 15.2 | 23.1 | 18.5 | 15.6 |
  | spectral | 6.9 | 39.4 | 20.4 | 13.5 |
  | nbody | 1.2 | 16.1 | 12.3 | 1.7 |
  | heat | 22.8 | 154.9 | 51.7 | 44.5 |

  `make bench`, three rounds: geomean 0.99, no result differences. `make bench-independent`, 7 rounds: every row
  within 2%. The n-body force function is in registers but called once per pair, and its loop is not, which is
  what stands between it and the hand-written version.
- **Shifts by a computed count, and counts of bits** (2026-11-20, Apple M3 Max, against 43f4ae5). Register code
  shifted only by a constant and had no `clz`, `ctz` or `popcount`, so each of those boxed its words, called
  the primitive and read its result back. A presence map's walk on the networking branch, `net/marks`, does all
  of them at every read of the map, which then cost about 11 ns. The JIT has five more instructions: `fix-shl`
  and `fix-sar`, which test the count as unsigned against 63 and raise the primitive's error out of line, as
  `fix+` raises for overflow, and `fix-clz`, `fix-ctz` and `fix-popcount`, which count as the primitives do in a
  fixnum's word, the last by adding counts side by side, as SLJIT has no instruction for it. A constant count in
  range keeps `word-shl` and `word-sar`; one past it is tested as any other. A typed loop of a computed shift
  right and left and a `ctz` each round, 20 million rounds sealed: 55 to 60 ms against 25. On the networking
  branch's own code, built by each compiler, seven rounds alternated at load 10 to 15 (another job ran), ns per
  idle poll and deadline query: 256 slots with 4 open 294 against 270, 4 of 8 open 346 against 327, all 256 open
  7507 against 7452, TCP's lossy run 160.4 against 159.9 ms: the maps are read seldom there, as each scan tests
  the next slot before reading one. On the Ryzen 5 5600X (Hyper-V guest, Ubuntu 20.04, gcc 9.4), pinned to one
  core at load 0.5, seven rounds alternated: the loop 77.8 against 43.3 ms, and the same networking rows level
  within 5% either way (396.5 against 380.2 ns, 459.5 against 481.3, TCP's lossy run 304.2 against 305.7 ms).
  So the gain is in typed loops that do such bit work themselves; the code that showed the gap no longer leans
  on it. `test-core` passes there and under Rosetta, with cases that compare each instruction with the
  primitive, a count of 64 and of -1 among them. Boxed code and the generated files but the lowerer's own are
  unchanged.

## C functions of doubles called in registers, and registers across calls (2026-11-14 and 15, Apple M3 Max, against the commit before)

- **Through the stub,** a foreign call in a typed loop cost about 15 ns: the loop stayed boxed, as it called a
  function, and the stub converted each argument and boxed the result. 10 million calls of `sin` took 243 ms
  against 44 in C; of C's `sqrt` 150 ms, against 6.4 for `flsqrt` in a register.
- **Directly.** `lib/ffi.shen` marks a function of one to three doubles giving a double, neither blocking nor
  variadic, with the property `shen-jit.foreign-floats`, and in typed code a sealed call of one is
  `(float-call1 R F A)`, `float-call2` or `float-call3`: the JIT loads the address from the function in the cell,
  found at the first call as the stub does (`ffi_address`), saves the registers C does not keep, and calls it with
  the arguments in float registers. As it is a call to C, which keeps nothing of the program's, the definition
  keeps its registers. `sin` 52 ms, `sqrt` 13.3. A direct call does not save `errno`; libm sets it seldom, and
  saving it would cost another call.
- **The claim is the procedure's** (2026-11-15). The property pairs it with the installed procedure, as a struct
  reader's field does ("Struct fields read with no check in typed definitions", below): a property of the name
  alone would have an ordinary function that replaced a foreign one, and was sealed, called as a native one.
- **Calls of no arguments taken for C calls** (2026-11-19). The lowerer compared a sealed call's argument count
  with the property, taking 0 where there was none, and `lib/ffi.shen` recorded 0 for a C function not of
  doubles. A sealed call of no arguments that was not inlined, as one written before its definition is not, or
  of a C function of none, was then taken for a call of doubles, and `float-call`, which knows one to three,
  failed as a partial function, whose question, whether to track it, waited on standard input: a test run from
  a terminal hung. Both now take -1, which no call matches, and `tests/typed.shen` calls one of each.
- **Registers across calls of functions: not built.** All guest code runs in one native frame, guest calls being
  jumps with the guest frame pointer, so the words where the JIT saves raw registers around C are shared by
  every function, and a callee would overwrite its caller's. Keeping them would mean saving them in the guest
  frame, where the collector reads every slot as a value, a float as two fixnums, and working the memory caches
  out again after each call. What it was to help went otherwise: the spectral norm's element now inlines, and
  the n-body force function calls `flsqrt`. What is left of the n-body gap, about 30 ns a pair against 4 by
  hand, is the call of the force function itself and its entry, which saving registers would not remove.

## Struct fields read with no check in typed definitions (2026-11-14 and 15, Apple M3 Max, against the commit before)

The fourth step towards typed programs: a call of a struct's reader that typechecked reads the field with no check.

- **First, what it could gain.** A measurement-only build whose JIT left out the check of every `<-address` at a
  constant index: 10,000 passes over 1,000 structs, reading four fields of each, 33.6 ms against 23.9 (best of
  five, three alternating rounds). The check is the combined type and length test ("One test for a vector and its
  length", under "Allocation, lists, vectors and strings"), a header load, a subtraction, a test and a branch for
  each read.
- **How.** `defstruct` records each reader's field's place as the property `shen-jit.struct.field`. While the
  lowerer normalises an annotated definition, `shen-jit.lower.*typed*` is set, and it stays set in the inlined
  body of a definition that was annotated too; a call of a sealed reader there becomes `(prim D shen-jit.field O
  (const K))`. `shen-jit.field` follows `raise-cond` past the primitive table, as a primitive only the lowerer
  makes: every analysis of `prim` in the JIT already covers it, where an instruction of its own would have needed
  six places. The JIT makes it one load; the checker of hand-written code refuses it, having no arity for it.
- **The claim is the procedure's** (2026-11-15). The property pairs the field's place with the installed procedure,
  whose identity the lowerer checks, and struct expansion records the places after installing the readers, so even
  a raw KL replacement invalidates the claim: one of the name alone would outlive a replaced and then sealed open
  reader, and a reader returning 42 would still read field 7 in a typed caller. The annotations
  follow the same rule and are published once the definition is installed, so a rejected redefinition does not mark
  the old untyped body as checked or replace its recorded source. Saved-image tests compile fresh clients after a
  reload and still read fields unchecked and call C directly.
- **Not checked.** The proposal also refused datatype rules that conclude a struct type and checked the results
  of untyped functions declared to return one. The owner decided against both: a program's rules and
  declarations are its own claims. Untyped code passing a non-struct to a typed definition then reads the wrong
  memory; `docs/modules.md` says so.
- **Writes keep their check,** which is also what refuses a store into a vector shared between isolates; storing a
  heap pointer there would leave other isolates holding one into a heap they cannot see.
- **Measured** on the same loop written as typed Shen, its structs typed `fixnum`: 30.1 ms against 40.9 untyped,
  best of five in three alternating rounds, about a quarter less. The vector of structs is read with
  `<-vector`, whose index is a `number`, so the typed loop writes `(fx->number (fx+ I 1))`, the conversion
  costing nothing.

## Struct reads checked once per value, rejected for typed code (2026-11-16 and 17, Apple M3 Max at load 3.5 to 5.8, against the build without it)

- **Why.** A typed definition reads a struct's field with no check, so untyped code that passes it something else
  can crash it. Checking each read costs 0.25 ns a read, 40% on a loop that only reads fields. The question was
  whether checking each value once, as `cons?` makes `hd` and `tl` free, would come close enough to drop the
  unchecked read, and with it any trust in what untyped callers pass.
- **The prototype.** A primitive, `shen-jit.struct-ref`, reads field K of a struct with tag T, testing that the
  value is a vector longer than K whose element 0 is T; readers used it, typed and untyped. The JIT kept, per slot,
  the tag that a read or a `shen-jit.tagged?` test had found, as it keeps known pairs, and through register code,
  so that later reads from the slot were one load. Every case that crashed raised instead, a struct of another
  kind too, and the suites passed but for the tests of the old code.
- **Measured,** eight alternating rounds against the build without it. Typed: four fields of each of 1,000 structs,
  10,000 times, +13% with fixnum fields and +15% with numbers; the typed loop over a buffer view +20%, and +25% with
  its length read once; the typed list workloads, the numeric programs and the tracer unchanged. Untyped and sealed:
  the four fields -16%, buffer building -5%, a view's length -15%, JSON and HTTP parsing -1 to -3%. Untyped and
  open: buffer building +10 to +16%, a view's length +20%, JSON encoding +6%: a reader that is not inlined runs
  its own body at every call, which now compared the tag as well, with nothing known across calls.
- **Rejected:** typed code paid one check for each value where it paid none, all of the cost where it uses structs
  most. Facts that end at a loop's head made the view loop check its view each round; a check before the loop
  would recover that, but only the lowerer could place it, as it raises earlier, and a loop over many structs
  still checks each. Typed code keeps the unchecked read; untyped callers check what they pass, in wrappers that
  `docs/modules.md` describes.
- **Also considered** (2026-11-16): checking a struct parameter's tag at a typed definition's entry. It would cost
  once a call, but covers only structs passed directly, not those reached through a list or a field.
- **Done for untyped code instead:** "Known struct lengths", under "Registers and caching", tests that the value is
  a vector at least as long as its struct, without the tag, so that open code loses nothing.

## Unboxing in typed code without its test, rejected (2026-11-17, Apple M3 Max at load near 3, against the build with it)

- **Why.** A typed program is trusted to be what its types say, and the only tests of a type left in its
  register code are where it takes a value from a slot: `float-number`, that it is a float, and `word-number`, that
  it is a fixnum. The other tests there are what the types do not give: overflow, division by zero, a word too big
  for a fixnum.
- **Measured** with a build whose JIT left both tests out, `make bench-numeric`'s typed programs and the tracer,
  twenty alternating rounds, medians, every check equal: matmul 42.30 -> 42.10 ms, mandelbrot 17.34 -> 16.84 with
  minimums of 16.60 and 16.55, spectral 11.23 -> 11.09, n-body and heat unchanged, the tracer 411.1 -> 411.5. The
  tests run where a value enters a definition or comes back from a call, not in its loops, so they stay.
- **Found on the way:** without the tests the tracer crashed. Its untyped driver passes `(* 1.0 N)` to a float
  parameter, which the reader makes an integer, and the test converts it, as `docs/modules.md` says.
- **Checked at the same time:** one program built with and without `(typed)`. Typed, its typechecked definitions
  and a library's (`buffer.index`) are compiled with their types, its struct read has no check and its loop is in
  registers; untyped, none of them. `tests/cli.sh` builds both.

## Tests that types prove, in typed code that calls functions (2026-11-17, Apple M3 Max at load near 3, against the build with them)

- **Why.** A typed definition that calls a function keeps no registers, and the lowerer erases its types, so it
  compiles as untyped code: its fixnum arithmetic tests both operands' tags, a list match tests `cons?` after
  `= []` has failed, and a Boolean from a call is compared with `false`, then with `true`. The types prove all three.
- **Workloads,** typed, built with `(typed)`, every list pattern testing `[]` first: `fib` 34; `tak` 24 16 8 ten
  times; naive reverse of 300 numbers 600 times; a non-tail sum of 20,000, 1,500 times; merge sort of 20,000, 20
  times; counting 24 symbols in 20,000, in a list of structs, 60 times; membership of 20,000 symbols, 300 times.
- **Measured** with a JIT that left those tests out of these definitions alone, twenty alternating rounds, every
  check equal, in two layouts and once with only the arithmetic's tests left out: `fib` 31.5 -> 29.0 ms, `tak`
  48.5 -> 43.5, from the arithmetic alone; naive reverse, merge sort, counting and membership within 2%, and the
  sum 2 to 6% slower in every run, also with only the arithmetic's tests left out, not looked into.
- **Rejected:** leaving out the `cons?` and Boolean tests, which gain nothing. The arithmetic's tests gain 8 to 11%
  on recursion over fixnums that calls functions, and nothing on lists; a fixnum operator in typed code compiled
  without them would take a primitive of its own in the lowerer and the JIT. Not built.
- **Fixnums in registers across calls** would remove little more for such code: a fixnum in a slot is the machine
  word shifted by two, so its addition, subtraction and comparison need no untagging, and what registers would
  save beyond the tag tests is reloading a slot. Floats are another matter, boxed at every call; not measured.

## Calls on the way out of register code (2026-11-16, Apple M3 Max, against the commit before)

- **Why.** A typed loop that checked its input with `(error "negative index ~A" I)` was boxed: the message is made
  by calls, `shen.arg->str` among them, and code with any call went back to boxed code, as registers keep
  nothing across one. Validation inside loops is ordinary code, and a typed program calling the untyped libraries
  meets it too: `buffer.u8` raises so.
- **What.** After a call, nothing needs the registers if every way on leaves the definition, by a return, a tail
  call or `simple-error`, before it reads or writes one or goes back to a loop. The lowerer walks the code from each
  call, following jumps, up to 4000 instructions, past which it takes the call to need them. The JIT needed nothing:
  it keeps its own state across calls from the code it sees, and nothing reads a raw value after such a call. A
  typed body whose code calls so is marked `calling` rather than `typed`, and inlines two levels deep, not at any
  depth as a typed body that calls nothing does ("64-bit words, and typed bodies inlined at any depth", below): its
  calls could reach it again, where a typed body that calls nothing cannot.
- **Measured,** a typed loop of 50 million rounds with such a check, built as a typed program, three runs each: 0.35
  -> 0.031 s. Of 126 typed definitions in the benchmarks and the tests, only the three new ones differ.
- **Also looked at.** Of the numeric programs only `sn.power` is boxed, calling its row loop 40 times a run, which
  costs nothing measurable.
- Tests in `tests/typed.shen`: such a loop, its result and its message, and a helper raising so, inlined into a
  loop that keeps its registers.

## Typed access to memory and vectors, fixnum division, and inlining into typed loops (2026-11-14 and 16, Apple M3 Max, against the commit before)

- **Typed access.** Every typed numeric program had declared the byte primitives itself, over a type of its own, and
  wrapped vector indices in `fx->number`. `numbers` types `shen-jit.u8` to `shen-jit.f64!` over
  `buffer.storage`, `lib/buffer.shen`'s name for a byte buffer or a pointer to memory, with fixnum offsets, and adds
  `fx<-vector`, `fxvector->` and `fxlimit`; `memory` types `memory.alloc` as giving `buffer.storage`. Both namespaces
  list `buffer.storage` as external: unlisted, it became `numbers.buffer.storage` and `memory.buffer.storage`, and
  the benchmark failed to typecheck. Reads of integers at a fixnum index go to word registers as `word-load8` and
  the others.
- **`fxquotient` and `fxremainder`,** truncating as C does, over the primitives `shen-jit.quotient` and
  `shen-jit.remainder`. In code with registers the primitives are boxed, as any other, with the same results and
  errors, which `tests/typed.shen` checks. **Rejected** (2026-11-16): instructions of their own in word registers,
  `fix-quotient` and `fix-remainder`, with SLJIT's signed divide and a slow path for a zero divisor and the overflow
  of the least fixnum by -1: two opcodes, about 35 lines in the JIT and the lowerer, which no program or log entry
  measured, as none of the typed programs divides fixnums in a loop.
- **Inlining into typed loops.** The n-body force function is in registers but has `let`s, so it is no body of
  primitives alone, and at 200 nodes past any limit: its loop called it once per pair and stayed boxed. A typed
  definition whose code keeps values in registers, and so calls nothing, carries an inline body of up to 400
  nodes, marked typed, which only a definition with `float` or `fixnum` parameters inlines. Each statement of an
  inlined `do` gives its registers back once done, as that loop runs out of them if they are kept until the
  outermost is done. Constant products fold, as sums do, so `(fx* 3 8)` in an inlined offset is 24.
- **Measured** with `make bench-numeric`, typed, best of three alternating rounds, load near 3: nbody 12.5 -> 4.3 ms
  (by hand 1.7, C 1.2), the others and every boxed program unchanged, every check equal. `make bench`: geomean
  1.00, no result differences; `make bench-independent`: every row within 2%.

## Three faults of hoisting invariant word ops, fixed after review (2026-12-01, Apple M3 Max, against `simplifications` `b8f6831d`)

- **A register a let shares, given back.** In `into`, `(let X V (if C Then Else))` where Else does not read X let Else take back X's register when it was the last taken. `bound-to` binds X to V's register, and for V a variable that is the variable's own register: Else then wrote over a variable still read after the `if`. With `(let X Y (if (fx> X 3) 7 (fx+ (fx* A A) 100)))` before a read of `Y`, `main` `063db586` gave 200 for 101 as an operand and 0 for 1 as a loop's argument, and the clause is the same in 0.13. The `[let X [var Y] Body]` clause added to `in-register` below mended the operand but made an inlined call that gives its argument such a share too: `(let X (same Y) ...)` gave 218 for 110. Now Else takes the register back only when binding X took it (`took?`, against the registers' counts before `bound-to`).
- **Too few registers left, boxed.** The cap of 12 word registers counted the parameters and fields but not what the body needs: three values computed before a loop over six byte reads made the whole definition boxed, where without them it ran in registers. `unboxed` now makes such a loop again without values computed before it when it runs out of registers (`unboxed-ahead`), which costs a second lowering only then.
- **Checked before the loop, unchecked in it.** A value computed before the loop is checked (`fix-`, `fix+`, `fix*`), but the loop computed some of them unchecked: the difference an index of bytes ends with (`index-of`, `word-`), which the access's own test raises for after a store's value is computed, and a `+` among the loop call's arguments over a variable they read bytes at (`indexed`) or into a stepped parameter (`stepping`). A store `(u8! B (fx- Hi Lo) V)` whose `V` writes, with `Hi - Lo` past the fixnums, raised "integer overflow" before `V`'s write instead of the index error after it. The walk (`pure-prefix`) now takes no op that an index ends with (`index-tail`), stops at an access after its index, and takes no `+` among the own call's arguments (mode `own`).
- **Checked.** Each fault has a case that fails on `79204115` and passes now (`tests/typed/loops.shen`, `tests/buffer_guarded.shen`); the code of 57 typed definitions (`tests/bench/numeric-typed.shen`, `trace-typed.shen`, `tests/buffer_loop.shen`) is the same as at `79204115`, `buffer-loop.sum16` included, so the bytecode and timings of the entry below stand.
- **Against 0.13**, for the changelog: ns a byte over 1 MiB, 200 passes, sealed under `(optimise +)`, 5 interleaved runs, medians, at load 2.5. A sum with `buffer.u8` 3.44 to 0.76, a fill with `buffer.u8->` 3.48 to 0.78: about a fifth of the time, where the view's check, then its fields and then its length came out of the loop.
- **Against 0.13 again, at the release** (2026-12-03, Apple M3 Max, load 2.2 to 2.5), for 0.14's changelog, which
  had restated each step against the one before. v0.13 built from its tag, against `902c6acf`.
  - Typed view loops as above, `tests/buffer_loop.shen`'s shapes, 5 interleaved runs, medians, ns a byte: a sum
    3.43 to 0.40, a fill 3.47 to 0.42, a sum counting down to `(fx< I 0)` 3.60 to 0.42, down to 0 by `=` 3.81 to
    0.50, 16-bit fields 2.73 to 0.28, 32-bit fields 1.39 to 0.14, `net-ipv4.sum16` 0.249 to 0.131.
  - JSON, 6,000 objects of 4 members (559 KB), 40 rounds a run, 5 interleaved runs, medians: `json.encode` 11.94
    to 4.31 ms, `json.decode` 4.23 to 3.52.
  - `shen-git` of each version, its own adapters beside it, in a clone of this repository (547 commits, one
    pack), hyperfine, 10 runs, 3 rounds alternated, the rounds' medians: `log` 30.6-35.2 to 17.3-20.9 ms, `log
    -n 50` 10.0-12.3 to 8.2-9.9, `status` 33.3-41.7 to 17.0-20.2, the diff of one commit (`691c99f9`) 38.1-52.1
    to 29.1-41.2, `diff HEAD~300 HEAD` 1119-1122 to 106-117, `ls-tree -r` 20.4-29.2 to 9.2-11.6. The diffs
    differ in text and not in size, +91,722 -13,934 lines for the 300 commits at both (Git's own: +89,190 -11,402).
    Run from this checkout, 0.13's client took the head's `fs` adapter from `./build` and refused it.

## Hoisting must-execute loop-invariant fixnum word ops out of guarded loops (2026-11-29, Apple M3 Max, against `simplifications` `421342c7`)

- **Why.** Scanning `tests/buffer_loop.shen` with `tools/scan-bytecode.shen` showed that although `ahead` already hoisted `buffer.check` and `view.start`/`view.end`/`view.owner`, every typed buffer loop still recomputed `Length = (fx- (view.end Checked) Start)` via `fix-` on every iteration (`buffer-loop.pairs` computed it twice per iteration). Checking the arithmetic with `tools/check-opt.shen` confirmed that `end - start` is fixnum-safe under the buffer invariant `0 <= start <= end < m`, but arbitrary fixnum subtraction `a - b` can overflow (`m = 2, a = -2, b = 1`), so hoisting for arbitrary guarded structs must not speculate past the loop test, a branch, a write, or an earlier raise.
- **What.** Extended `hoisted-branch` and `ahead` in `src/lowerer/registers.shen` (+92 net lines, sharing one mode-parameterized `pure-prefix` walker between `check` and `inv`, and adding `inv` mode to `before-call`):
  - After hoisting `P`'s guard check and fields, walks the branch's must-execute pure prefix (the same rules as guard hoisting: variables, constants, headed `0`/`1` steps and `steps-headed?` self-call args, stopping at the first `if`, write, call, or other non-invariant op) to collect loop-invariant binary fixnum ops (`+`, `-`, `*`, `bit-and`, `bit-or`, `bit-xor`) over hoisted `field-word`s, kept fixnum parameters, and fixnum constants (capped to leave headroom below the 16-word-register limit).
  - Computes them once in `ahead` right after `place-fields` (preserving overflow checks and 0-iteration non-speculation) and substitutes every pre-call occurrence in the branch via `before-call inv`.
  - Also avoided redundant `word-move` copies when aliasing an unboxed variable (`[let X [var Y] Body]` in `in-register`) and elided self-moves in `branch-into`.
- **Bytecode (`tools/scan-bytecode.shen`).** Loop back-edge cycles shrank across every `buffer-loop` kernel (`fix-` removed from every byte loop): `buffer-loop.sum` 8 -> 6 instructions, `buffer-loop.fill` 7 -> 6, `buffer-loop.pairs` 14 -> 10 (both `fix-` ops gone), `buffer-loop.sum16` 15 -> 14, `buffer-loop.with-ends` 22 -> 20.
- **Measured (7 alternated A/B runs, 200x 1 MiB, sealed `(optimise +)`, normal / shifted by 3 extra definitions).**
  - `buffer-loop.fill`: `215.6 -> 161.2 ms` (**-25.2%**, 1.34x) / shifted `222.9 -> 166.4 ms` (**-25.4%**)
  - `buffer-loop.pairs`: `267.8 -> 217.9 ms` (**-18.6%**, 1.23x) / shifted `268.0 -> 223.9 ms` (**-16.4%**)
  - `buffer-loop.sum16`: `127.7 -> 112.1 ms` (**-12.3%**, 1.14x) / shifted `127.7 -> 112.1 ms` (**-12.2%**)
  - `buffer-loop.sum`: `167.1 -> 157.7 ms` (**-5.6%**) / shifted `167.8 -> 162.8 ms` (**-3.0%**)
  - `bench.sum32` (C-call bound on `bswap32`): `284.8 -> 286.4 ms` (-0.5%) / shifted `284.8 -> 285.4 ms` (-0.2%).
- **Checked.** Added regression tests in `tests/buffer_registers.shen`, `tests/buffer_loop.shen`, and `tests/buffer_guarded.shen` (verifying `fix-` is hoisted out of `sum`/`pairs`/`span-sum`, 0-iteration non-speculative overflow, conditional-branch non-hoisting, and post-write raise ordering); ran `make test-core`, `make test-buffer`, `make test-hyperloglog`, `make test-datalog`, `make test-smt`, `make bench-numeric`, and `make check-docs`.

## Simplifying `registers.shen` walkers and dispatch (2026-11-29, Apple M3 Max, against `main` `063db586`)

- **What.** Collapsed duplicated machinery in `src/lowerer/registers.shen` (-67 source lines; stage 0 shrinks from 69,615 to 68,408 instructions, -1,207 and -6 functions, with all 23 other stage-0 `.sbc` files and test programs bit-for-bit unchanged):
  - Unified `without-check`, `field-reads`, and `with-fields` into one pre-call alias-tracking walker (`before-call` / `hoist-step`), also collecting and replacing hoisted field reads in one pass instead of two, and merged `value-root` and `renamed` into `root-of`.
  - Unified `byte-index` and `element-index` into `index-of`, and collapsed the four duplicated scaled/byte-index load and store paths (`f64`, `wget`, `u8`/`u16`/`u32`/`s32`, `stored`) through `memory-index` and `indexed-load`.
  - Replaced `box-h`, `to-slot`, `to-register`, `float-from`, `word-from`, `bits-from`, and `float-from-word` with `emit-to-slot`, `emit-to-register`, and `load-register` (removing duplicated `bits` branches in `place` and `spill` and collapsing `layout`, `converted`, `kinds-env`, and `result-kind`), reused `new-register`, `move-op`, `register-of`, and `unbox` in `box`, `place`, `loop-args`, and `into`, and removed repeated `assoc` lookups in `kind` and `exact-in?`.
- **Checked.** Verified with `tools/scan-bytecode.shen` that all 16 scanned functions in `tests/buffer_loop.shen`, `lib/buffer.shen`, and `lib/hyperloglog/` emit identical instruction counts, loop cycle sizes, and cycle primitives; `make check-lowerer`, `make check-generated` (only `port/lower.kl`, `stage0/lower.forms`, and `stage0/lower.sbc` changed), `make test-core`, `make test-buffer`, `make test-hyperloglog`, `make test-datalog`, `make test-smt`, and `make check-docs`.

## A checked view's fields read before the loop, again (2026-11-27, Apple M3 Max at load 3.3, against the commit before)

- **What.** The field hoist taken back after the review (below), redone so that each of its wrong answers is ruled
  out. Reads of the checked parameter's fields are collected and replaced exactly where `without-check` rewrites:
  before any call but an error's message, not in a loop inlined in the body nor in a closure. Nothing writes into an
  object in such a body, as the hoist is refused there, so no field changes between rounds. A branch that tests the
  parameter's type again (`shen-jit.tagged?`), as a match among several structs does, hoists no field, as one
  struct's field may be past the end of another. Fixnums go into word registers, the rest into slots of their own,
  and the JIT again keeps memory in a slot that one `move` or `prim` writes before the first `loop`, worked out
  just after the write (sound by the review's reading). Also: in the loop's own call, a step of the counter the
  head test bounds by any constant that is not negative now passes before a check, as register code leaves it
  unchecked until that test; a loop over `buffer.u16-be`, stepping by 2, had kept its check.
- **Measured.** ns a byte over 1 MiB: a sum with `buffer.u8` 1.54 to 0.80, a fill with `buffer.u8->` 1.62 to
  1.05, a loop over `buffer.u16-be` 1.94 to 0.62 and over `buffer.u32-be` 1.14 to 0.63. The sum over the storage
  itself is 0.51.
- **Checked.** `tests/buffer_registers.shen`, 24, also under `SHEN_JIT_GC_STRESS=1`: no field read is left in the
  loop; a 16-bit loop stepping by 2 is checked before it; a branch that tests the view's type again keeps its field
  reads; a field read after a call on a way out sees what the call changed (the review's second wrong answer); a
  loop inlined in the body whose view changes reads its own (the first).

## Typed bodies whose calls only raise, inlined at any depth (2026-11-27, Apple M3 Max at load 5, against the commit before)

- **What.** A typed body was inlined at any depth only if its code called nothing but, in tail position, what was
  made before it; one whose error's message was made by calls was `calling`, inlined two levels deep. So a loop over
  `buffer.u16-be` inlined it, but not `buffer.field-offset` under it, which stayed a call whose value the loop used,
  and the loop was boxed. Code that calls only on its way to a raise is now `typed` too: nothing comes back from such
  a call, so it cannot call back into what inlines it. The review's idea.
- **Measured.** ns a byte over 1 MiB, alternated: a loop over `buffer.u16-be` 2.83 to 2.03, and now in registers;
  over `buffer.u32-be` 1.44 to 1.18. Loading `buffer`, `json`, `grammar` and `http/server` (5 runs, medians): 34.4,
  108.7, 93.2 and 143.6 ms before, 34.3, 107.4, 92.4 and 144.4 after. `bench-numeric`'s typed programs and tracer,
  built by each and alternated 7 times, and mandelbrot and matmul 15 times more: unchanged, the checks equal.

## A byte's index tested by one unsigned comparison (2026-11-27, Apple M3 Max at load 2.7 to 4.6, against the commit before)

- **What.** `buffer.u8` and `buffer.u8->` tested the index with `buffer.index`, a `bit-or` with 0 and `>= 0`, then
  `< length`: three instructions and two branches each byte. A view's length is now never negative, as
  `buffer.make` refuses a start below 0 or past the end (`wrap` and `slice` already made only such views), so
  `0 <= I < length` is `I < length` as unsigned words, one `word-unless-u<` (`buffer.below?`), and only where it
  fails is it told which error. The review's idea.
- **Measured.** Interleaved, 5 runs each, medians, ns a byte over 1 MiB: a typed loop with the check hoisted 1.66
  to 1.54; one whose head test keeps the check in the loop 3.56 to 3.47; untyped code calling `buffer.u8` each byte
  4.79 to 4.68.
- **Rejected first: testing `0 <= start <= end` in `buffer.check`.** The same comparison, but the check read the
  view's start and end twice more and built a Boolean for `not`: the hoisted loop gained as much, the loop that
  checks each round lost 28% (3.58 to 4.60) and untyped calls 35% (4.84 to 6.53). Every view is made once and read
  many times, so the test went to `buffer.make`.
- **Left:** the length's overflow test each round. Without it, `end - start` would need word arithmetic whose way back
  to a fixnum is checked too, which saves nothing.
- **Then `buffer.field-offset`,** which the wider accessors use: `Width <= Length` and `I <= Length - Width` as one
  unsigned comparison, in place of `buffer.index` and a subtraction. Loops over `buffer.u16-be` 2.01 to 1.98 ns a byte
  and over `u32-be` 1.19 to 1.17, alternated 5 times at load 3.6.
- **Then code outside registers,** where `buffer.below?` made both words, 8 new bytes each, at every call: untyped
  code calling `buffer.u8` where the library's typed code is not in registers (not sealed, or without `optimise`)
  took 60.4 ns a byte, where `buffer.index` had taken 8.5. Two fixnum comparisons in `below?` brought it to 7.6, but
  cost the hoisted typed loop 0.81 to 1.02 and `u16-be`'s 0.62 to 0.65. The lowerer instead makes `wu<` and `wu<=`
  of two `wof`s outside word registers `<` or `<=` of the fixnums with their sign bits flipped by `bit-xor`, in the
  same order: 7.6 ns a byte there, and the rest unchanged (hoisted 0.80, checked each round 3.48, `u16-be` 0.61,
  sealed untyped 4.75), alternated 5 times at load 2.9 to 4.0 against the commit before.

## A review of the hoisted check (2026-11-27, Apple M3 Max at load 3.7, against the commit before)

- **What it found in the check's hoist,** besides the fields (below): a check after a call on a way out was taken out
  too, though the call may change what it finds; a check of a struct that the loop writes into, by `address->` or the
  primitives of dictionaries and Prolog's bindings, was hoisted; `shen-jit.guard` took a function of any arity, and
  an inlined call of one with a number argument has the shape of a check of one; and a let of anything but another
  name kept its own name as what it named, so that it could stand for a parameter of that name outside.
- **Fixed.** Nothing that runs after a call is rewritten, but after the calls that make an error's message, which
  then raises; a body that kills a pointer or writes into an object keeps its checks; `shen-jit.guard` refuses a
  function that does not take one argument; a let of anything else names `[local X]`. Only the hoisted check, by the
  same function, is taken out of the loop, where before any declared check of the parameter was. A let of a check's
  result names the parameter too, so a second check of it goes, and a let that only renames the parameter binds it
  itself, which drops a move each round.
- **Checked.** `tests/buffer_registers.shen`, 21: a check after a call on a way out stays and raises (it fails with
  the barrier taken away), two reads of one view a round both lose their checks, a loop that sets a struct's field
  keeps its check, a function of three arguments is refused, and a loop inlined in the body whose view starts as the
  checked one and changes each round reads its own. A view's sum, 1.68 ns a byte, and fill, 1.67, as before.

## Calls that only raise keep registers in typed loops (2026-11-27, Apple M3 Max at load 2.5 to 3.5, against the commit before)

- **What.** The JIT kept no slot in registers and no memory for a definition with any call, though in register code
  every call leads out, to a raise or a return, as an error's message is made. Code with a `loop` instruction now
  keeps both across such calls: a call stores the slots first, and loads them and works the memory out again after
  it. Raw registers are not kept across it: a call is a jump that shares the native frame, so nothing saved there
  survives, and register code reads none after a call, as the lowerer makes it, while code written by hand that has
  them cannot call (`lib/native.shen`). About 25 lines of the JIT.
- **Measured.** A loop over the storage with the view's start and length as parameters, its range error's message made
  by calls: 1.03 to 0.82 ns a byte, the same as with constant messages, so calls on the way out now cost nothing. A
  typed view loop gains nothing yet: it reads the storage from the view each round, which is no parameter.
  `bench-numeric`'s typed programs and tracer, alternated against the commit before: unchanged, the checks equal.
- **Tried and taken back: the checked view's fields read before the loop**, fixnums into word registers and the
  storage into a slot the JIT kept memory in, which it worked out again after that slot's one write. A view sum went
  from 1.75 to 1.05 ns a byte, a fill from 1.70 to 1.05. A review found, and reproduced here, two wrong answers: a
  loop inlined in the body whose view parameter starts as the checked one and changes each round read the hoisted
  fields (404 for 416), and a call on a way out that renames a struct's field was followed by the hoisted, stale value
  (0 for 100); a fixnum field there instead sent the whole loop back to boxed code. Reads in branches that might not
  run were hoisted too, which for a check over several struct types reads past a smaller one. Doing it soundly needs
  reads only where the first round makes them, fields known immutable from `defstruct`, and barriers at calls and at
  inlined loops: left for later, after the accessors' own work each round, which comes first.

## A view's check hoisted out of typed loops (2026-11-27, Apple M3 Max at load 2 to 3, against the commit before)

- **What.** A typed loop that reads a view with `buffer.u8` each round ran `buffer.check` each round: the view's tag,
  its storage's type tests, the closed-pointer test and the length compare, about 96 of the loop's 118 arm64
  instructions a byte, against 12 for the same loop over the storage. `(shen-jit.guard F)` now declares F a check: it
  gives its one argument back or raises, and what it finds holds while a loop runs that calls nothing and kills no
  pointer. Where a definition's own loop passes a parameter on as it is, the test at its head cannot raise, and the
  branch that goes round meets a check of that parameter before anything that may raise or write, the lowerer runs
  the check once before the loop, when the test would go round, and makes it its argument in that branch.
  `buffer.check` is declared one. About 110 lines of the lowerer, and a port function.
- **Measured.** 100 passes over a 1 MiB view, sealed, under `(optimise +)`, at load 4.6, interleaved, each loop
  against the same loop with a head test the hoist does not take: summing with `buffer.u8` 3.63-3.67 to 1.75 ns a
  byte, filling with `buffer.u8->` 3.56 to 1.70-1.71. The sum over the storage itself: 0.54.
- **Left.** What each round still does, measured on loops hoisted by hand: the view's three fields, read into slots
  and then registers, and the byte read without the JIT's kept memory, which the range error's message, made by
  calls, turns off for the whole definition. The fields and storage as loop parameters, the message still made by
  calls: 1.03 ns; with a constant message, so no calls: 0.51; the view checked at entry and a loop over the storage,
  as `lib/grammar.shen` does: 0.79. Hoisting the fields needs registers kept round the loop that no parameter holds;
  keeping memory needs the JIT to accept calls that only raise, and a slot written only before the loop. Testing the
  storage when a view is made, so that each access tests the view and the index only, gave 2.05: not taken.
- **Checked.** `tests/buffer_registers.shen`: the check is before the loop and not in it, for a read and for a
  write, a view that is not whole raises the first round's error, a loop that goes round no time raises nothing, and
  a check that a write comes before stays in the loop, after the write. `buffer.u16-be` and the wider accessors are
  not inlined into such a loop, so they keep their calls and their checks.

## Loops inlined into typed loops (2026-11-14 and 16, Apple M3 Max)

- **What.** Each numeric program's inner loop is a definition of its own, called once for each pass of the outer
  loop, which then boxed what it passed and was given, and kept nothing in registers across the call. A typed
  definition whose code is a loop, calling nothing else, carries `(Params Body loop Kinds)`, and a definition that
  keeps registers inlines it, where it is sealed and two levels deep at most, as a loop of its own: the parameters
  it changes get registers or slots of their own, its calls of itself go back to its head, and its other tail
  positions give its value to a register, a slot, or nothing, and jump past it, or return when it is in tail
  position. What it gives, a float, a fixnum or neither, comes from its exits. `shen.f-error`, where a partial
  function's clauses end, stays a tail call at an exit, or a loop over a list would call. A definition that keeps
  no registers in the end is normalised again without typed bodies or loops, which it would box. About 200 lines,
  and the exit target in the emitter.
- **A parameter's alias.** An argument waits when a later one reads its parameter's register through any variable,
  as the loops of floats and fixnums in registers, above, do: a `let` of the parameter shares its register, so
  were it to wait only for a later argument naming the parameter, `(let M N (f (fx- N 1) (fx+ Acc M)))` would add
  N - 1, and summing 4 down to 1 would give 6.
- **What they are worth** (2026-11-16, load near 4, against the build without them): built with `inline-of` giving
  no loop form, five alternating rounds, medians, every check equal.

  | Program | Loops inlined | Not inlined |
  | --- | ---: | ---: |
  | trace | 815 ms | 1260 |
  | mandelbrot | 16.9 | 19.0 |
  | spectral | 16.3 | 18.5 |
  | matmul | 52.5 | 54.1 |
  | heat | 51.0 | 51.7 |
  | nbody | 2.0 | 2.0 |

  The tracer, which nests its loops three deep, takes 55% longer without them, as its bounce and sample loops would
  make calls and box what they pass, and spectral 13% longer. Kept.
- **On x86-64,** see "Typed numeric programs on x86-64" below.
- **A loop with an exit of its own** (`[exit ...]`), inlined where its result goes on to code after it, is lowered
  with the loops around it hidden (`alone`, in `src/lowerer/registers.shen`), as a tail call in its body of an
  enclosing loop's function, the definition itself included, would otherwise become `again` to that loop's head,
  and the code after the inner loop be lost. `tests/typed/loops.shen` has the case (`loop-outer`, `loop-inner`).

## Loop steps unchecked where they cannot go wrong (2026-11-14, 16, 17 and 22, Apple M3 Max at load near 2 and the idle Ryzen VM, against the commit before)

- **What.** Two sums of a fixnum variable P, as loops step their counters, are `word+`, with no overflow check:
  - in the branch where a test found P below a fixnum E, P plus a constant that is not negative;
  - in the arguments of a loop's own call that read or write bytes at P itself wherever they run, P plus a
    fixnum, as such an access succeeds only for P from 0 to the length.

  E, and what such a P is added to, must be exact (`exact?`), not possibly such a sum: a constant, a call's
  result, a checked primitive's, a variable in a slot, or one in a register that no such sum, nor a bit operation
  or shift of one, may have reached. A register that may hold one, a loop's parameter that an own call passes
  such a value or a variable bound to one, carries the fact `[past W]` in the lowering's environment. A checked
  primitive's value is a fixnum whatever it read, as such a sum stays below 2^62, so nothing computed from it
  passes 64 bits unseen.
- **Why it cannot go wrong.** P is a fixnum when either holds, so the sum is exact in 64 bits, and it cannot be
  stepped so again until a test or an access finds it a fixnum once more, so nothing accumulates towards 2^63.
  Without the exactness it would: a loop whose bound is its other parameter, stepped by such a sum, would have sums
  of sums wrap 64 bits and come back as a fixnum, a wrong result where untyped code raises "integer overflow". For
  the same reason `exact-in?` follows a let of a variable, which inlining `fx+` leaves in chains, as emission does
  (`alias-of`): such a let shares the variable's register and its facts, so binding it afresh would take a sum over
  it for an exact bound while its code is an unchecked `word+`; `tests/typed/loops.shen` has `loop-aliased`.
  Past the greatest fixnum the value raises where it leaves the registers, as `word-box` checks ("the word ...
  does not fit in an integer"), or at the access; comparisons see its exact value. A counter stepped past the
  greatest fixnum thus raises later than untyped code would, or not at all if its loop then ends, and flows on as
  its true value through arithmetic in registers, `fx->fl` and `shen-jit.s64!`, which stores it as the 64-bit
  integer it is: `(fx- I N)` of one gave 90, and `fx->fl` its value, where untyped code raises at the step. The
  "Typed programs" section of `docs/modules.md` lists both.
- **P plus 1 alone** (2026-11-14, load 3 to 5, best of four alternating rounds, against a build without either
  rule): spectral 20.4 -> 16.4 ms (by hand 14.0, C 7.3), its inner sum having no other check in its loop;
  mandelbrot 17.4 in both, matmul 53.0 -> 52.8, heat 51.1 -> 51.4, n-body 4.3. Every check equal.
- **Measured** with `make bench-numeric`'s typed programs on 2026-11-16, both rules against P plus 1 alone,
  alternating rounds, medians, every check equal:

  | Program | arm64 before | arm64 after | x86-64 before | x86-64 after |
  | --- | ---: | ---: | ---: | ---: |
  | matmul | 52.3 | 41.8 | 86.7 | 59.2 |
  | heat | 51.1 | 44.0 | 71.0 | 59.7 |
  | spectral | 16.4 | 16.4 | 40.6 | 40.1 |
  | mandelbrot | 17.1 | 17.0 | 17.9 | 17.9 |
  | nbody | 1.95 | 1.98 | 3.5 | 3.5 |

  arm64 six rounds, x86-64 five. Both now match the hand-written versions on arm64 (matmul 42, heat 44), and on
  x86-64 heat is faster than the hand-written one (70.8). The first rule alone gave heat its gain (50.8 -> 43.4)
  but matmul 1%: its second index steps by a variable stride and is never tested, which the second rule covers.
  The tracer is unchanged on arm64 (813 ms both) and too noisy on the VM to call.
- Tests in `tests/typed.shen` pin down both rules, a counter stepped past the greatest fixnum that then ends its
  loop, one returned, and an index stepped past it.
- **The first rule let a large step escape** (2026-11-22, load 2 to 4). Its sum was `word+` wherever it stood in
  the branch, so a value past the greatest fixnum could reach what checks only its own result, or nothing. Under
  `(fx< I N)`, `(fx- (fx+ I K) K)` with K the greatest fixnum gave I back, and `(fx->fl (fx+ I K))` 2.3e18,
  where untyped code raises "integer overflow"; a counter so stepped ended its loop unseen when the exit did not
  read it (`word-count-up` gave `done`, as a test then expected). Found in review.
  - **Now** P plus 0 or 1, a fixnum, is `word+` anywhere in the branch, and P plus a larger constant only as a
    loop's own call passes it, alone but for inlining's lets, to a parameter that the test at the loop's head
    finds below a fixnum (`head-tested` and `step-env` in `src/lowerer/registers.shen`); anywhere else it is
    `fix+`. Each branch of an `if` first checks, with `fix+` of 0, a register that may hold such a sum and that the
    test finds below a fixnum only in the other branch (`past-checked`). The head's test runs before anything
    else of the loop reads the parameter, so a counter stepped past the greatest fixnum raises "integer overflow"
    there, once per exit and not per step, after the call's other arguments rather than at the step. The second
    rule is unchanged. `word-count-up`, `word-count-to` and `word-count-outer`, which inlines such a loop, now
    raise; `word-past-difference`, `word-past-float`, `word-past-other` and `word-past-nested` in
    `tests/typed/float-registers.shen` are the sums that go elsewhere.
  - **Rejected: the first rule for 0 and 1 alone.** Correct and the smallest, but heat steps by 16, n-body by 56,
    matmul's row by 8 and the tracer's spheres by 88, and their gains above came from those steps.
  - **Rejected: checking the operands of `fix+`, `fix-`, `fix*` and `float-from-word` that may be past.** It
    leaves comparisons, bit operations, shifts and stores, which see the value as it is, and a counter that the
    loop's end drops, which nothing reads, so each of those would need a check too.
  - **Measured** with `make bench-numeric`'s typed programs built by each lowerer, ten alternating rounds,
    medians, every check equal: matmul 39.5 -> 39.6 ms, mandelbrot 16.7 -> 16.7, spectral 10.9 -> 10.9, n-body
    1.64 -> 1.60, heat 43.5 -> 43.6, the tracer 387 -> 390; a second run of ten agreed within 1.2%. The code of
    their loops differs only by a check at each exit, and n-body's inner loop starting at `(fx+ I 56)`, checked
    once per outer step. A loop of four steps by 8, inlined into one run 20 million times, where an exit's
    check weighs most: 70.2 -> 70.7 ms, eight alternating rounds, medians; one of 100 million steps 49.9 in both.
- **Rejected: a test's bounds in the branches of an `if` to a register** (2026-11-22, Apple M3 Max, load 2.5 to 4.3).
  From an outside agent's branch, reviewed and measured that day, before the rule above changed. `into-if` passed its
  branches what the test proves, as `if` to a slot does, and `in-register` sent its `if` there, so under the first
  rule, in `(fx- (if (fx< I N) (fx+ I 2305843009213693951) 0) 2305843009213693951)`, the sum became an unchecked
  `word+` and its value past the greatest fixnum reached `fix-`, `fx->fl` and `fx<`, which do not check their
  operands: 1, 2.3e18 and false where `+` raises. The rule as it is now checks such a sum anyway, but the bounds
  changed no library's code, so `into-if` still passes none. `tests/typed.shen` has the three cases.

## A shorter overflow test for a constant step: rejected (2026-11-16, Apple M3 Max, load near 5, against the commit before)

- **Why it was tried.** A review of the work removed the overflow check from the steps of matmul's and
  heat's inner loops by editing the lowered code: matmul 52.5 -> 42.7 ms and heat 51.6 -> 44.4, level with the
  hand-written versions. `fix+` adds, shifts left and right by 2, compares and branches.
- **What was tried.** For a constant step only one end of the range can be passed, so the sum shifted right by
  61 is 1 above the greatest fixnum and -2 below the least: add, shift, compare, branch, one instruction fewer.
- **Measured** with the same source under both JITs, six alternating rounds, medians: heat 50.6 -> 50.1 ms,
  matmul 52.2 -> 52.4, spectral 16.25 -> 16.23, mandelbrot and n-body unchanged; every check equal. The check's
  cost is not its instruction count, so the gain the review saw needs the check gone from the loop, which would
  change when a program raises. Not adopted.
- **Kept:** tests of a fixnum stepped by a constant up to and past both ends of the range, each way round, which
  nothing tested before.

## Products reused, rejected (2026-11-15 and 16, Apple M3 Max and the idle Ryzen VM, against the commit before)

The n-body force between two bodies read and wrote their fields through `nb.get` and `nb.put`, each of which
multiplied the body's index by 56, with an overflow check: 20 checked products for every pair, where the
hand-written version computes each offset once.

- **What was tried** (2026-11-15, load near 3). In code with registers, a product, quotient or remainder of fixnums
  that a stretch of code computed more than once from the same values was computed once, into a word register of
  its own, where it first ran; the later ones read that register. Values were the same when they were in the same
  register, or bound to variables that were, as an inlined body's parameters are. The first one had to run before
  any test in the stretch, so it ran before every other one, and nothing was moved: an overflow raised where it
  did, after whatever ran before it. The stretches were the body, an inlined loop's body and each branch of an `if`
  that never falls through. Four word registers were kept for the rest. Sums were left alone: an index's last sum
  is one unchecked add, as cheap as reading a register.
- **Measured** with `make bench-numeric`, typed, best of three alternating rounds: nbody 4.18 -> 2.03 ms (by hand
  1.6, C 1.0), its 20 products down to 2; matmul, mandelbrot, spectral, heat and the tracer within 1%. Every check
  equal. On x86-64 (best of three): nbody 5.8 -> 3.6 ms (by hand 3.1, C 1.8), the others and the tracer unchanged.
- **Rejected with it: a branch giving its registers back when done,** for the other branch. It cost the typed
  tracer 10% on x86-64 (1.42 -> 1.55 s, best of three, idle machine), and nothing on arm64: registers numbered anew
  are placed worse among x86-64's few. **Not tried: computing a product where the stretch starts,** as a `let`
  would. It would raise an overflow before a store or another error that comes first; moving it only past code that
  cannot raise would leave the second body's products, as each read of its fields comes after a read of the
  first's, which can raise.
- **Rejected** (2026-11-16, load near 4). `src/lowerer/products.shen`, about 185 lines with its hooks (keys,
  aliases, stretches and the `first` node), gained only on n-body, a gain seen only in a benchmark, and its compile
  time grew with the square of nested tail `if`s. The typed n-body computes each body's offset once instead, in
  `nb.pair` and `nb.move`, as its hand-written and C versions do: four alternating runs, 1.98 ms against 2.03 with
  the products reused, and 4.2 ms for the old source without them; every check equal.
- **Offsets stepped in the source** (2026-11-16, load near 3). At 1.27 times the hand-written version on arm64, all
  of the rest was the offsets: `nb.pair` computed `I * 56` and `J * 56` for each pair, two checked products, about
  20 of its 123 instructions, where the hand-written loops step byte offsets by 56 and C's compiler does the same
  with its indices. The typed source steps them as the hand-written one does: `nb.forces`, `nb.with` and `nb.move`
  count byte offsets by 56 up to the count times 56, and `nb.pair` takes the offsets. Alternating rounds, medians,
  the check equal: arm64, ten rounds, 1.871 -> 1.590 ms, against 1.55 by hand; x86-64, seven, 3.257 -> 2.734.
- **Hoisting and strength reduction, left** (2026-11-16). Doing that in the lowerer means hoisting `(fx* I 56)` out
  of the inner loop and turning `(fx* J 56)` into a step. Both are checked products: hoisted, one would raise in a
  loop that runs no rounds or a branch that never computes it, and a step raises at another round than the product
  would. Doing it right needs bounds proved from the loop's tests or a computation that defers its raise, and
  induction variables: machinery out of proportion, where the source can step offsets, as the benchmarks do. Float
  arithmetic, which never raises but by `fl/`, could be hoisted safely, but no numeric program here has a
  loop-invariant float expression its source does not already compute outside.
