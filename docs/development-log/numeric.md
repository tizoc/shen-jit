# Path tracing, numeric compilation and arrays

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

## A typed path tracer, and what it needed (2026-11-14 and 16, Apple M3 Max, load 3 to 5, against the commit before)

`tests/bench/trace-typed.shen` is the path tracer of `trace.shen` as typed Shen, giving the same image to the last
bit, written as typed Shen is: loops as definitions calling themselves, a definition giving one value, so the
nearest hit's distance and the drawn direction go through memory. Its random numbers' 64-bit state and its hash are
words ("64-bit words", below), and a byte of the image comes from `fl->fx` ("Floats truncated to fixnums", below);
the measurements before those entries are of 32-bit halves, as fixnums have 62 bits, and of a byte found by
halving. `make bench-numeric` builds and runs it after the others.

- **What it found.** Without what follows, it took 3.5 s, where the hand-written one takes 0.33 and C 0.22:
  - A definition over memory with no `float` or `fixnum` parameter, as the random step is, never tried registers,
    so it had no inline body, and its callers called it. Registers are tried for a typed definition with
    `float` or `fixnum` anywhere among its annotations.
  - The random step's 13 fixnum `let`s, inlined three times into one value, used up the 16 word registers, as an
    expression's `let` kept its register until the statement around it was done; the bounce loop then compiled
    boxed. A value that is a `let`, as an inlined body is, is computed into the first register free, and what
    its variables took goes back. Moving the value down at each `let` instead added a move to every inlined
    operator; reserving its register first used one more register for each level of nesting, and the bounce loop
    ran out of floats.
  - `shen-jit.shift-left` and `shift-right` were boxed primitive calls: by a constant count they are `word-sar`,
    and for a shift left `word-shl` by the count and 2 more first, which drops what leaves the 62 bits.
  - A definition calling one defined after it calls it, and two definitions calling each other are no loop, so the
    tracer's bounce calls itself and defines its helpers first.
- **Measured:** typed 0.80 s, by hand 0.33, C 0.22. The random numbers alone, 24.4 million of them, take 0.36 s as
  32-bit halves, where a 64-bit word does each in a few instructions; without them the typed tracer would be near
  0.45 s. The numeric programs: unchanged, every check equal. On x86-64, the same day: typed 1414 ms, by hand 568,
  C 366 ("Typed numeric programs on x86-64", below).
- **Calls to a later definition, and mutual recursion, left** (2026-11-16). A typed definition's callees typecheck
  only once they are defined or declared, so in a typed program they come first; a declared forward call, or mutual
  recursion, compiles as a sealed call bound at its first run, and is not inlined. Inlining it needs the program
  compiled again once loaded. No typed program here has one.
  Looked at again on 2026-12-03: the typed sources of 26 modules now call a later definition, and those of `io`,
  `http`, `http/request`, `http/response`, `fs`, `smt`, `curl`, `net/ipv6-headers` and `net/ndp` have mutual
  recursion. Those of `io`, `fs` and `http` go round once a read or a write, a system call each; those of `smt` and
  `net` walk a formula's or a packet's parts, a few each. The loops that go round once a byte, as `http`'s
  `head-scan`, call only themselves and are loops already. Still left.

## Typed stores of integers from registers (2026-11-16, Apple M3 Max at load near 3 and the idle Ryzen VM, against the commit before)

- **Why.** Before a type of 64-bit words, the tracer was to be measured with typed integer stores in registers,
  which words would need anyway for their stores into bytes. Typed code kept doubles there, but a
  `shen-jit.u32!` boxed its index and its value, each with a fixnum check, and took the primitive's boxed path,
  which checked them again: the tracer's random numbers, kept as two 32-bit halves in bytes, make six a number.
- **What.** Four instructions for the lowerer, `fix-store8`, `fix-store16`, `fix-store32` and `fix-store-s32`: as
  the word stores, but a value the width does not hold raises "bytes: V does not fit" from a slow path, after the
  buffer and index are checked, as the primitives check them in that order. `shen-jit.s64!` is `word-store64`, as
  any fixnum fits. The lowerer stores a fixnum at a fixnum index, either a constant or not, so (`stored`, shared
  with the doubles' stores), and a store for its value, the bytes, is the store and then them, so the tracer's
  store of a store stays in registers. Doubles' stores in that position gain too.
- **Measured,** alternating rounds, medians, checks equal: the tracer, arm64, eight rounds, 793 -> 729 ms; x86-64,
  ten, 1481 -> 1316, minimums 1463 -> 1300. The numeric programs, which store doubles only, are unchanged. The
  tracer by hand takes 339 to 351 ms on arm64, so its random numbers in halves still cost a good part of the rest.
- Tests in `tests/typed.shen`: each width, for its effect and nested for its value, the instructions chosen, a
  negative 32-bit value and the greatest fixnum in 64 bits, and the errors of a value that does not fit and of an
  index past the end, compared with what the primitives say. `make test-core` passes on both machines.

## The tracer's sample loop in registers, and constants folded, rejected (2026-11-16, Apple M3 Max at load near 2 and the idle Ryzen VM, against the commit before)

- **Why.** `trace.samples` was boxed code calling `trace.path` for each sample, boxing its twelve floats. A probe in
  the lowerer, recording why each typed definition fell back, found two causes in turn: `trace.path`, 480 nodes,
  was over the 400 a typed body may have to get an inline form, and with a larger limit `trace.samples` then ran
  out of the 48 float registers: its own floats, `trace.path`'s twelve parameters and two dozen `let`s, and
  `trace.draw`'s, all live at once.
- **What.** 64 float registers and typed bodies up to 800 nodes, two constants. A float register beyond the
  machine's is a place in the one native frame each entry into native code makes, so the frame grows by 128
  bytes, once, and code that uses fewer is unchanged. Of every typed definition in the benchmarks and the tests,
  only `trace.samples` changes, 80 to 677 instructions.
- **Measured,** alternating rounds, medians, the image's check equal: the tracer on arm64, seven rounds, 0.430 ->
  0.414 s; on x86-64, seven, 0.703 -> 0.698, where its float registers mostly live in the frame. The numeric
  programs are unchanged on x86-64, three rounds.
- **Constant folding of words and floats, rejected.** The tracer computes its multiplier, `(word.+ (word.shl (word.of
  625341585) 32) (word.of 1332534557))`, at each random number, two instructions, and its FNV prime at each pixel.
  A word wider than a fixnum cannot be a constant of the code as the lowerer keeps them, so folding them needs a
  constant of a new kind, and no typed program here has an operation on two float constants. Not worth the code.
  Measured on 2026-12-03 (Apple M3 Max, load about 3, four alternating rounds) in a copy of the source: the FNV
  prime written as the one constant it is, 1099511628211, a fixnum, ran the tracer in 0.379 to 0.400 s against
  0.380 to 0.389, the image's check equal; the multiplier replaced by a fixnum, no shift or add, was no faster
  either, 0.384 to 0.406 against 0.379 to 0.402.

## The typed tracer's remaining gap (2026-11-16, Apple M3 Max at load near 2.5 and the idle Ryzen VM, against the commit before)

- **Where it goes.** Profiled with `SHEN_JIT_PERF_MAP` and `sample`, at 128 samples a pixel: typed 3.15 s, by hand
  2.75. The sphere loop takes about 1.9 s in both, and the draw loop 0.79 against 0.72; the code outside the inner
  loops, run once a bounce or a sample, takes 0.44 s typed against 0.14 by hand. There, typed code has about twice
  as many float registers as hand code has names, as each `let` and each loop's next value is a register of its
  own where hand code writes a name again: the JIT, which places registers by how much they are used, not by
  when they are live, keeps the per-bounce ones in the frame. A loop inlined with constant arguments, as the
  nearest sphere's 0, 1e30 and -1 are, gets them through guest slots, read back with tag checks, as a `let` of a
  constant is a slot in register code. The random state and a second result go through memory, `Tmp`, where
  hand code keeps them in registers. Closing that needs places given by liveness, or a `let` and the loop
  parameter it becomes sharing a register; not done.
- **Constant offsets as word indices.** A read or store of a double at a constant offset, as `Tmp`'s, took the
  tagged path, testing and untagging the constant at run time: the lowerer took only an index already in a
  register as a word. Now any fixnum is. Of every typed definition in the benchmarks and the tests, only the
  tracer's had such accesses. Its time is the same: 0.414 -> 0.412 s on arm64, six rounds, and 0.698 -> 0.700 on
  x86-64, seven.
- **The sphere test written as C writes it, rejected.** The typed source made a distance of 0 for a miss and then
  tested it, eight instructions more on the commonest path; branching on the discriminant, as C and the hand
  version do, makes the sphere loop the hand version's, instruction for instruction. 0.412 -> 0.402 s on arm64,
  but 0.698 -> 0.706 on x86-64, seven rounds: a matter of where code lies more than of what it runs. The source
  stays as it was.

## Typed numeric programs on x86-64 (2026-11-14, the idle Ryzen VM, Linux, gcc 9.4)

x86-64 has few integer registers to spare, so word registers there mostly live in the native frame. Two runs the same
day, in ms, every check equal to the last digit. The first, best of two `make bench-numeric` runs, came after word
registers and direct C calls; `make test-core`, `test-ffi` and `test-libs` passed there, and `make test-x86` under
Rosetta. The second, best of three, came after typed access to memory, inlining into typed loops and loops inlined
into loops, with "Typed before" the commit before the typed access to memory, timed with it; `make test-typed`
passed there. C, boxed and hand-written times are the second run's.

| Program | C | Boxed | Registers by hand | Typed, first run | Typed before | Typed |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| matmul | 41.1 | 420.8 | 44.9 | 88.3 | 88.0 | 86.6 |
| mandelbrot | 13.3 | 98.9 | 18.3 | 21.5 | 21.4 | 17.8 |
| spectral | 15.1 | 150.2 | 32.6 | 36.4 | 36.2 | 39.6 |
| nbody | 1.8 | 59.2 | 3.0 | 19.8 | 9.2 | 5.8 |
| heat | 32.6 | 668.0 | 70.8 | 83.2 | 82.6 | 71.0 |
| trace | 366 | | 568 | | | 1414 |

In the first run, whose boxed times were 411.1, 100.5, 150.9, 56.7 and 668.2 ms, typed took 2.9 to 8 times less time
than boxed, as on arm64, and the matrix product stayed furthest from the hand-written version, twice its time, where
on arm64 it was 1.3 times. In the second, mandelbrot is below the hand-written version and heat level with it; the
spectral norm lost 9%, where on arm64 it gained a fifth, not looked into then: x86-64 has few registers for the inner
loop that now sits inside the outer one. The tracer is 2.5 times the hand-written one, as against 2.4 on arm64. The
entries below take the typed programs on x86-64 the rest of the way.

## Loop arguments that cannot raise computed last (2026-11-16 and 17, the idle Ryzen VM and Apple M3 Max, against the commit before)

- **Why.** On x86-64, typed matmul took 59 ms against 45 for the version written with registers by hand. Their
  inner loops made the same loads, bounds tests, multiply and add, but the typed one computed the next indices
  first, into two new word registers, as the sum after them still read the old ones, and moved them into place at
  the end. That made six words in the loop, and x86-64 has four registers for them, so the end and the stride
  stayed in the native frame: two more loads and three more moves in each iteration.
- **What.** `again` orders a loop's arguments before `loop-args` computes them. One that cannot raise or write, a
  variable, a constant, a sum, difference or product of floats, or a sum of fixnums that `word-op-of` leaves
  unchecked, through the lets that inlining leaves, waits until no other argument reads its register, and is then
  computed into it. The others keep their order, left to right, so nothing a program can see changes. matmul's
  indices now step in place after the sum, as the hand-written loop's do, and its four words all have registers.
- **Measured** on x86-64 with `make bench-numeric`'s typed programs, seven alternating rounds, medians, every
  check equal: matmul 59.2 -> 46.8 ms, against 44.8 by hand; heat 59.6 -> 59.6, spectral 40.4 -> 40.5,
  mandelbrot 17.9 -> 17.9, n-body 3.52 -> 3.47. The tracer's code is the same byte for byte. Every function of the
  numeric programs whose code changed got smaller, `mat.rows` from 2,679 bytes to 2,620.
- **On arm64,** with registers to spare, the moves are all it saves. Timed on 2026-11-17 on Apple M3 Max at load
  near 2, against the build without it, thirty alternating rounds and twenty more with the code shifted by five
  and by ten unrelated definitions compiled first, every check equal: spectral 11.66 -> 11.36 ms in all three,
  matmul unchanged unshifted and 42.7 -> 43.2 shifted, the rest and the tracer unchanged. It stays.
- **Left:** the typed loop's exit test still jumps over the exit to the body, so each iteration takes two jumps
  where the hand-written one takes one; turning it round was tried and rejected, in the next entry.
- Tests in `tests/typed.shen`: a strided dot product's loop has no `word-move` (two before), arguments that read
  each other's registers in a cycle, fixnums and floats, and an effect in an argument that sees the counter as it
  was.

## A loop's exit after its body, rejected (2026-11-16 and 17, the idle Ryzen VM and Apple M3 Max at load near 2, against the build without it)

- **Why.** A definition's clauses put a loop's exit first, `Acc where (fx>= AI End)`, and an `if` falls through
  into its first branch, so the test jumped over the exit to the body and the body jumped back to the test: two
  taken jumps each round, where the hand-written loop's test falls through into the body and jumps out only at
  the end.
- **What was tried.** In `shen-jit.lower.if`, an `if` in tail position whose first branch never went back to a
  loop's head and whose second did, with a test that compared two fixnums, through the lets that inlining
  leaves, was lowered as the `if` of the opposite comparison with its branches swapped. Its facts stayed the
  same: the opposite comparison holding is the original failing, so the body still found the counter below the
  end. Floats were left alone: the opposite of `<` is not its negation when one side is a NaN. matmul's inner
  loop became the hand-written one's, instruction for instruction. About 30 lines.
- **Measured** on x86-64 with `make bench-numeric`'s typed programs, seven alternating rounds, medians, every
  check equal: matmul 46.9 -> 45.5 ms, against 44.8 by hand; heat 59.4 -> 54.2, against 70.8 by hand; spectral
  40.2 -> 40.1, mandelbrot 17.9 -> 17.8, n-body 3.44 -> 3.47. The tracer, whose `trace.develop` and `trace.path`
  changed, gave 1,522 -> 1,447 ms as medians and 1,417 -> 1,408 as minimums, within the VM's noise.
- **On arm64 it lost.** On 2026-11-17, thirty alternating rounds against the build without it, and twenty more
  with the code shifted by five and by ten unrelated definitions compiled first, every check equal, the same in
  all three layouts: heat 43.7 -> 44.7 ms with it, spectral 11.08 -> 11.36, matmul 42.0 -> 42.6, n-body 1.71 ->
  1.68, mandelbrot and the tracer unchanged. One taken jump fewer a round does not show on the M3, and the
  turned-round code was slower on three of the five.
- **Rejected:** 3% on one program on x86-64 against a loss on three on arm64 does not pay for its lines. The test
  of a loop whose exit compares floats, with a NaN, which turned round would leave at once, stays.

## Float division tested out of line (2026-11-16, the idle Ryzen VM and Apple M3 Max at load near 2.4, against the commit before)

- **Why.** On x86-64, typed spectral took 39.5 ms against 33.1 written with registers by hand. Without the test
  for a divisor of zero, which the lowerer put before each `float/`, it took 32.7. The test was `float-unless=`
  against zero, which SLJIT makes on x86-64 as `cmpeqsd` and then `ucomisd` of the mask, with the raise inline
  after it, so every division jumped over the raise. The hand-written version divides with no test.
- **What.** A new instruction, `float-divide`, as `float/` but raising "division by zero" for a divisor of zero, out
  of line, as `fix+` raises "integer overflow". Its test is for zero alone where that is one machine test, as on
  arm64, and for zero or a NaN where SLJIT says it is not (`sljit_cmp_info`), as on x86-64, which is `ucomisd`
  and `je`; the slow path sends a NaN back to divide. Only the lowerer uses the instruction: the checker of code
  written by hand has no form for it, as for `fix+`.
- **Measured** with `make bench-numeric`'s typed programs, alternating rounds, medians, every check equal. On
  x86-64, seven rounds: spectral 40.4 -> 32.3 ms, now faster than by hand; n-body 3.46 -> 3.34; matmul, mandelbrot
  and the tracer unchanged. On arm64, ten rounds: spectral 15.64 -> 15.54, n-body 1.89 -> 1.86, the rest unchanged.
- **Heat moved with where things lie, not with this.** On x86-64 heat went 54.4 -> 59.7, though it divides
  nowhere and its code is the same instruction for instruction. In this build alone it takes 54.4 or 59.8 by what
  ran before it: 54.4 after matmul, 59.8 when only mandelbrot, spectral or n-body did, whatever its code's
  alignment, so it is where its data lies. arm64's heat did not move.
- Tests in `tests/typed.shen`: a quotient uses `float-divide` and no `float-unless=`, and a divisor of zero, of
  either sign, raises as `/` does while a NaN divides, which also runs the slow path's way back on x86-64; those
  pass there and here.

## x86-64 float registers written whole (2026-11-16, the idle Ryzen VM, against the commit before)

- **Why.** Making a constant flag of an inlined loop a constant (the next entry) took typed spectral on x86-64 from
  32.4 to 59.9 ms, with shorter code. Two SSE instructions write only the low half of a register and so wait for
  whatever last wrote it: `cvtsi2sd`, and `movsd` between registers, which SLJIT uses for every copy, such as a
  division's dividend into its destination. With the flag's test gone, the round's first `cvtsi2sd` wrote the
  register that held the last round's quotient, and every round waited for the division before.
- **What.** SLJIT copies one float register to another with `movaps` (a patch in `vendor/sljit`, recorded in its
  `UPSTREAM.md`), and the JIT clears a register with `pxor` before `cvtsi2sd` (`convert_word`), in register code and
  in the boxed path's conversions. arm64's instructions write the whole register, so nothing changes there.
- **Measured** on x86-64, seven alternating rounds, every check equal. Typed: mandelbrot 17.86 -> 13.87 ms, against
  13.3 in C; spectral 32.49 -> 25.12; n-body 3.34 -> 3.26; matmul and heat unchanged. The tracer, twelve rounds:
  medians 1530 and 1501 ms, minimums 1430 and 1458, within its spread. Untyped boxed code within 2%, but n-body
  59.9 -> 56.6.
- `make test-core` passes on the VM and here.

## A constant flag of an inlined loop made a constant (2026-11-16, Apple M3 Max at load near 3 and the idle Ryzen VM, against the commit before)

- **Why.** On arm64, typed spectral took 15.4 ms against 12.9 to 13.7 written with registers by hand. `sn.at-a-t`
  calls `sn.times` with `false`, then `true`, and the loops inlined from it still loaded that flag from a slot and
  tested it against both Booleans each round. Written as two row loops, as the hand-written version is, it took
  13.8.
- **What.** In `inline-loop`, a parameter that every call of the loop's function passes on as it is, never
  rebound, and that the call gives `true` or `false`, is that constant in the loop's KLambda before it is
  normalised, but for the loop's calls of itself, which go on passing the parameter. `norm` makes an `if` of a
  literal Boolean its branch. A loop inlined into this one then gets the constant as its own argument, and so on.
  Only the Booleans, so that no constant can be taken for a variable.
- **Measured,** alternating rounds, medians, every check equal. arm64, ten rounds: spectral 15.39 -> 13.96 ms, the
  rest unchanged. x86-64, seven rounds, with the float registers written whole (previous entry): spectral 25.12 ->
  21.91; heat 59.8 -> 54.7, its swing with where things lie; the rest unchanged.
- Tests in `tests/typed.shen`: a loop inlined twice with constant flags has no `jump-if-false` left, and one that
  flips its flag each round keeps it.

## Numeric compilation as a library, tried twice and not adopted (2026-11-15, Apple M3 Max and the Ryzen VM, against the typed path of the same day)

Two attempts moved the typed numeric optimizations out of the lowerer into `lib/numeric-compiler.shen`.

- **The whole optimizer as a library.**
  - A module opted in with `(compiler numeric-compiler.compile)`. Executables left the compiler out through a
    new `(build-requires ...)` and about 260 lines of C in `image.c` that copy only what the program still reaches.
  - It made the same code for the 113 definitions compared. Runtimes were equal within noise on the M3 and the
    Ryzen VM; the tracer was 2.6% slower there, with overlapping ranges.
  - The lowerer fell from 2,459 to 1,388 lines, but the library had 1,466, so about 400 lines more in all. The
    library kept its own copy of the emitter's walk over expressions, as merging it back would have needed an
    extension point in the emitter for each kind of expression. It also called about 50 of the lowerer's
    internal functions.
  - The default executable shrank from 1,684,552 to 1,616,848 bytes, but the numeric programs grew from
    1,944,128 to 2,030,160, and building them took twice as long: 26 to 56 ms for the numeric programs on the M3.
- **A small explicit library.**
  - `define-numeric`, a definition form of its own, was typechecked with `float` and `fixnum` erased to `number`.
    Entry guards sent other arguments to an ordinary fallback, and a two-process build wrote the compiled code
    to a file, so that executables never loaded the compiler. It had 594 lines.
  - It had no loop inlining, product reuse or C calls in registers. Only 14 of the 26 numeric definitions and 7
    of the 16 tracer definitions qualified, and the programs ran 1.48 to 4.60 times as long, medians of seven
    rounds in milliseconds:

    | Program | Typed path | Explicit library |
    | --- | ---: | ---: |
    | matmul | 48.356 | 110.398 |
    | mandelbrot | 16.601 | 27.615 |
    | spectral | 15.606 | 23.101 |
    | nbody | 1.920 | 8.825 |
    | heat | 49.939 | 128.957 |
    | trace | 772.542 | 3370.692 |

- **Why neither was adopted.** The trouble with the lowerer was how it was organized, not where it lived. A
  library needs a way to select the compiler, image machinery to keep it out of executables, and the lowerer's
  internals as its interface, and its emitter cannot call back into the core's. The lowerer's split into files
  gives the separation without any of that ("The lowerer split into files", under "Kernel pins and reproducible
  stage 0").
- The small library's edge cases found one difference in the typed path: `(= X X)` is false in typed code
  when X is a NaN, and true in ordinary code, where a NaN equals itself when both sides are the same object.
  A float in a register has no identity, so the typed path cannot match that cheaply.

## Arrays of doubles, and doubles read at an index of doubles (2026-11-16, Apple M3 Max at load near 2.5 and the idle Ryzen VM, against the commit before)

- **Why.** Typed code over doubles indexes bytes with `(fx* I 8)`, a checked product, ten instructions on arm64, for
  each access; that was what kept typed spectral behind the hand-written version on arm64. Arrays of doubles
  and of 64-bit words were to be ergonomic, each in a namespace of its own; this is the first.
- **What.**
  - Two instructions, `float-load-index` and `float-store-index`, read and write the double at an index of
    doubles: the check compares the index with the length in doubles, and the access scales it. A buffer that a
    loop reaches only so keeps that length, `length >> 3`, worked out on the way in, as kept memory keeps a
    limit for a width; one reached both ways takes the general path. The slow path tells the index of bytes, as
    an access at that index would have, or the element's when that is past 64 bits.
  - The lowerer reads and writes a double at X times 8, X a fixnum, so (`scaled-index?`), through the lets of
    inlining. Not at X shifted left by 3, which keeps 62 bits where the access would not. An X whose product
    would overflow raises as an index past the end, as typed code already does for an index of bytes.
  - `lib/floats.shen`, module `floats`, in namespace `floats`: `floats.t`, a byte buffer as doubles, with `new`,
    `get`, `set`, `length`, `of-list`, `to-list`, `bytes` and `of-bytes`, each small enough to inline. It shadows
    `get`, `set` and `length`, so a namespace that imports them reads `(get V I)`; nothing is global.
- **Measured** with `make bench-numeric`'s typed programs, which already read `(shen-jit.f64 V (fx* J 8))`,
  alternating rounds, medians, every check equal. arm64, ten rounds: spectral 14.04 -> 11.05 ms, now faster than by
  hand (12.9 to 13.7); the rest unchanged. x86-64, seven: spectral 21.83 -> 20.70; heat 54.7 -> 59.8, its swing
  with where things lie; the tracer, whose rendering is the same code, within its spread.
- Tests in `tests/typed.shen`: scaled reads in a loop and out of one, stores, an index past either end, which
  says what untyped code says, one past 64 bits, and a typed module over `floats` with its names imported.
  `make test-core` passes on both machines.

## 64-bit words, and typed bodies inlined at any depth (2026-11-16, Apple M3 Max at load near 2 and the idle Ryzen VM, against the commit before)

- **Why.** Typed code had fixnums of 62 bits, overflow checked, so the tracer computed its xorshift64* random numbers
  and its FNV-1a hash as 32-bit halves in bytes, much of its time. Words were to be ergonomic, in a
  namespace of their own, and to stay in registers: they exist to compute, and leave as bytes or a fixnum.
- **A word boxed as 8 bytes.** A boxed word is a byte buffer of 8, little-endian, so equality, hashing, printing
  and images take it as they take bytes, and `word.get` and `word.set` are a load and a store. A heap type
  of its own was weighed and left: all it would save is the box, which typed code makes only where a word leaves
  its registers, and that is rare. Untyped code allocates for each operation.
- **What.**
  - One primitive, `shen-jit.word-op`, its operation named by a symbol, `wof`, `w+`, `wshr` and so on, so the port
    adds one name, not twenty. `lib/word.shen`, module `word`, defines each function as one call of it, small
    enough to inline anywhere; `word.set` is a copy of 8 bytes, `(shen-jit.copy-bytes B I W 0 8)`. Its namespace
    shadows `+`, `-`, `*`, the comparisons, `get` and `set`, so a namespace that imports them reads `(+ A B)`.
  - In the lowerer, a third kind, `bits`, a 64-bit word in a word register, beside `word`, a fixnum there: a
    `word.t` parameter is read with `word-load64`, each operation is the word instruction that hand-written code
    has, a comparison a `word-unless` jump, `word.to-fixnum` is `fix+` of the word and 0, which checks it, and a
    word leaves as 8 new bytes, `shen-jit.bytes` and `word-store64`. No instruction is new.
  - **Typed bodies at any depth.** The tracer rewritten with words was slower, 0.896 s against 0.725 on arm64:
    `trace.path` had gone back to boxed code. Its `rnd.next`, a typed body with `let`s, now lay three levels below
    it, past the inline depth of two, so it stayed a call, and code with a call keeps nothing in registers. A
    typed body exists only where its own code calls nothing, and inlines only into code that keeps registers;
    where it is sealed it cannot be redefined and was made after all it calls, so inlining it at any depth copies
    no more than its own code held, and no cycle can form. Sealed typed bodies inline at any depth; loops stay
    two levels deep. Of the typed benchmarks, only `trace.path` and n-body's `nb.steps` change (19 -> 228
    instructions, 1.666 -> 1.672 ms over fifteen alternating rounds, the same); untyped code, the kernel's
    lowered code among it, does not.
  - The tracer keeps its random state and its hash as words.
- **Measured,** alternating rounds, medians, the image's check equal: the tracer, arm64, five rounds, 0.73 -> 0.42 s,
  against 0.34 to 0.35 by hand and 0.22 in C; x86-64, seven, 1.40 -> 0.71, against 0.55 by hand and 0.37 in C. The
  numeric programs are unchanged on arm64, five rounds.
- Tests: `tests/typed/words.shen`, a typed module over `word`, checked in `tests/typed.shen` against values worked
  out apart: xorshift64* and its float, FNV-1a of "hello", a word stored and an unsigned comparison, the
  instructions chosen and no `shen-jit.word-op` left in the loops, the same results untyped, and a helper of a
  helper three levels into a loop, which keeps registers only with the depth rule. `make test-differential`
  runs the primitive with the others: 21954798 checks.

## Arrays of words, read by element (2026-11-16, Apple M3 Max, on one build)

- **Why.** Arrays of 64-bit words were asked for with arrays of doubles: hash tables, bit sets and random states
  keep words in arrays, and reading one at `(fx* I 8)` costs a checked product each time.
- **What.** `lib/words.shen`, module `words`, in namespace `words`, as `floats` is: `words.t`, a byte buffer as
  words, with `new`, `get`, `set`, `length`, `of-list`, `to-list`, `bytes` and `of-bytes`. Two lowered-only
  instructions, `word-load-index` and `word-store-index`, read and write the word at an index of words, as
  `float-load-index` does doubles, with the same check against the length in elements and the same kept length
  in a loop. The lowerer takes `wget`, `shen-jit.s64!` and the 8-byte copy of `word.set` at X times 8 so.
  `words.get` and `words.set` call the primitives themselves: written over `word.get`, the product was bound to
  a variable by inlining before the access, which then read at it.
- **Measured.** A typed loop xoring a million words, 200 times, on one build: 56 ms by element against 109 at the
  product, `(word.get V (fx* I 8))`.
- Tests in `tests/typed.shen`: a fold and a stepping loop over an array, their instructions, no product and no
  primitive left, the same results untyped, and an index past the end, typed and untyped.

## Floats truncated to fixnums (2026-11-16, Apple M3 Max, against the commit before)

- **Why.** `numbers` had no conversion from a float to a fixnum, so the typed tracer found each byte of its image
  by halving, eight compares, where C truncates; numeric code that bins, indexes a grid or makes a pixel needs one.
- **What.** A primitive, `shen-jit.truncate`: a number truncated towards zero, a fixnum as it is, and a float
  outside the fixnums, a NaN or an infinity among them, raising "integer overflow". `numbers` defines `fl->fx` as
  it, beside `fx->fl`. In registers it is a lowered-only instruction, `fix-from-float`: two float compares with
  the least fixnum and 2^61, which a NaN fails, a branch not taken to an out-of-line raise, then the conversion.
  One compare of the magnitude would have refused the least fixnum, which then needed its own slow path. Not
  folded when constant, as that would raise while compiling.
- **Measured.** The tracer's bytes are made once a pixel, so its time is the same, 0.42 s on arm64, and its image's
  check too; the source is shorter.
- Tests in `tests/typed.shen`, in registers and through the primitive: truncation of positive and negative floats,
  the least fixnum, a pixel's byte, and the raises for 1e300, 2^61, a NaN and a symbol; and in
  `tests/kl/eval-cases.kl`.

## Bytes counted in fixnums, and typed loops over buffer views in registers (2026-11-16 and 17, Apple M3 Max)

Byte indices, lengths and limits use `fixnum` across the library boundaries that process them. They had used
`number`, so a fractional byte index could typecheck and fail at runtime. Typed callers also boxed their
loop counters and converted them at every access.

- **Rejected: implicit subtyping and ordinary sums.** Widening `fixnum` to `number` increased the kernel's
  12-program inference total from 1,853,050 to 2,136,098 and the time from 120 to 131 ms. Library clients
  rose 7 to 26%. Widening floats too took 2,419,146 and 143 ms. Adding rules for sums, differences and products
  gave each open binding two proofs. Four sums took 62,792 inferences and eight took over two minutes.
  Guarding widening and excluding literals and sums kept the search manageable at 2,120,930 inferences,
  but early sums still inferred as `number`. Distinct operators require no change to rule priority in the kernel.
- **Kept: the typed buffer view.** Typed checks and accessors load before their consumers. Three million
  `copy!` calls took 0.088 s against 0.104 on main and 0.236 with accessors loaded late. Encoding 360 KB of JSON
  took 0.153 s against 0.20 on main and 0.29 with late accessors. Register lowering picks up typed numeric
  fields and `bytes-length`, infers the kind of a branch whose sibling raises, and boxes error arguments
  before formatting. Inlining the pointer tag test also avoids a C call on every access.
- **Measured against the preceding build.** Over 100 scans of a 1 MiB view, three alternating rounds went
  from 1.32–1.33 to 0.37 s with length saved, and 1.97–2.02 to 0.62 s with length read each round. Direct
  storage access stayed at 0.042 s. Typechecking the accessors increased buffer load time from 16.8 to 20.0 ms
  and client inferences by 3 to 8%. Numeric results and timings held, independent workloads stayed within
  2%, and all 21,956,280 differential checks passed.
- **Boundaries left in place.** A call to the shared storage check kept readers boxed; their hot path tests
  storage directly. Raising through a helper also prevented loop lowering, so the accessors raise inline.
  A typed `cond` failed on both hosts, so the storage check uses nested `if`s. Hoisting repeated view checks
  remains an option because the fields are immutable and the loop does not call out.

## Literals by expected kind, and `fx=` (2026-11-18, Apple M3 Max, on one executable)

- **What.** The `fixnum` and `float` rules for a literal ("Numbers by operator, not by subtype", above) apply only
  where that kind is expected, and an open literal follows the kernel's `number` rule, so a `let` that binds a
  literal before its use writes `(fixnum 1)` or `(float 1.5)`. **Rejected: the rules applying where no type is
  expected too,** which make an integer a `fixnum` as well as a `number`, so that a type error after open integer
  payloads is searched for once for each choice. The filesystem copy counters take their type from a constructor
  typed to give a vector of fixnums (the typed filesystem client 6,738 inferences), the HTTP head scanner's state
  from a local type ascription, and the I/O guide writes `(type [] io.buffer-options)` for an empty options binding.
  `fx=` gives both its operands an expected `fixnum`, where `=` and `element?` infer their arguments from left to
  right.
- **Measured.** With `result` and `numbers` loaded, six and eight rejected literal bindings took 6,725 and 10,517
  inferences against 133,150 and 686,302; twenty report their error after 50,405 with `numbers` and 74,563 with
  HTTP's server stack, where both reached the default limit. The grammar client took 12,663 against 12,793 and the
  HTTP request client 7,146 against 7,166.
- **The head scanner's state.** 8,000 HTTP head captures in 1,024- and 32-byte chunks: the state expression passed as
  an argument took 24.21 and 62.65 ms against 22.96 and 61.39, and typing the existing local binding 23.04 and
  61.06 against 23.05 and 61.40 (seven alternated runs). With `fx=` (11 alternated runs), a typed helper for the next
  state took 27.15 and 65.92, the state as the recursive call's first argument 23.99 and 63.04, and the local
  ascription 23.27 and 62.12, which stays.

## x86-64 float registers written whole again (2026-12-29, the idle Ryzen VM, against the commit before)

- **Why.** The performance history showed the typed numeric programs taking 47% longer on x86-64 since 0.22, whose
  generator, written in Shen/0, replaced SLJIT. It cleared a register before `cvtsi2sd` but copied one to another with
  `movsd`, so it had lost half of the fix of 2026-11-16 ("x86-64 float registers written whole", above).
- **What.** A register copy is `movaps` in moves, arguments and the first operand of arithmetic. A load from the frame
  stays `movsd`, which writes the whole register. arm64 is unchanged.
- **Measured** with the typed programs built closed, 16 alternating rounds pinned to a core, medians in ms, every
  check equal:

  | | 0.21 | before | after |
  | --- | ---: | ---: | ---: |
  | matmul | 45.6 | 49.8 | 49.8 |
  | mandelbrot | 13.9 | 22.6 | 14.0 |
  | spectral | 20.7 | 53.2 | 19.8 |
  | n-body | 2.76 | 4.46 | 3.84 |
  | heat | 60.1 | 83.0 | 82.9 |

  The typed tracer did not move: 634 ms before and 633 after, against 648 in 0.21.
- **Rejected: the same for `sqrtsd`,** which also writes only the low half. Copying its operand into the destination
  first left n-body no faster, at 3.93.
- **What is left** of heat, matmul and n-body is where a loop keeps a buffer's address and limits. The C runtime let
  them compete with the loop's words for registers. Here x86-64 keeps them in the frame and loads two at each access,
  while arm64 gives them its spare registers ("An addition and a move at every access" in [jit.md](jit.md)).
- `tests/shen0/runtime/publication.c` reads the bytes of each kind of copy on x86-64, and fails without the change.
