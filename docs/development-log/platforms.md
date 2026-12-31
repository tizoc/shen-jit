# Platforms, releases, documentation and test infrastructure

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

## Shen/0 leaf tail calls, codegen and lookup cleanup (2026-12-31, M3 Max and Ryzen 5 5600X)

Added general Shen/0 compiler optimizations and two small runtime
cleanups:

- Keep 64-bit `wide` constants bound in `inline.shen` when read
  more than once, avoiding repeated four-instruction materializations
  (such as the multiplier in `xxhash.rrmxmx`).
- Retarget `keep-left` directly into `x1`/`rcx` when the next
  operation does not absorb it, emit direct `bswap` (`REV`/`BSWAP`),
  direct 1-byte and 4-byte loads (`read-field`), and direct x86-64
  register shifts and `x ^ (x >> k)` sequences without redundant
  copies.
- Emit `data-word` (`adr x0` on ARM64, `lea (%rip), %rax` on x86-64)
  for `vm.address` of byte literals, saving a move and leaving `%rsi`
  intact so functions referencing literal tables can stay leaves on
  x86-64.
- Patch unconditional jumps to a frameless leaf's epilogue directly
  to `ret`/`retq`.
- Support sibling tail calls from leaf register-call functions to
  register-call callees of up to four words, thread branches directly
  to frameless leaf tail jumps (`b.hi` on ARM64, `ja` on x86-64), and
  allow `mul-high` in x86-64 leaves of at most three words (where
  `rdx` is not an argument).
- Add `x9`, plus `x10` outside loops and `x11` outside cursors, to
  ARM64's volatile register pool.
- Split `xxhash.bytes-hash` into `0..16`, `17..128` (`larger`) and
  `129+` (`over-128`) using sibling tail calls, and accumulate
  `mix-ends` directly into one running accumulator with early returns
  at `<= 32` and `<= 64` so neither `0..16` nor `17..128` saves
  callee-saved registers on ARM64, and `17..128` drops from seven
  pushes/pops to two on x86-64 without stack spills.
- Move symbol/pointer unpacking inside the tag-match branch of
  `isolates.cached` and test `#type.string` once in `dict.lookup`.

Together these shrank the macOS ARM64 runtime `__text` section by
2,756 bytes (337,524 to 334,768) and the Linux x86-64 executable
segment by 2,954 bytes (359,281 to 356,327).

Direct XXH3, medians of twelve rotating rounds in ns per hash,
against vendored C at `-O3 -march=native` (one virtual CPU on Ryzen):

| Bytes | Mac base | Mac after | Mac C-nat | Ryzen base | Ryzen after | Ryzen shifted | Ryzen C-nat |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 1.76 | 1.50 | 2.14 | 2.81 | 1.95 | 1.95 | 2.38 |
| 1–3 | 2.33 | 1.76 | 2.41 | 3.67 | 2.59 | 2.38 | 2.81 |
| 4–8 | 1.96 | 1.33 | 1.34 | 3.03 | 1.94 | 1.94 | 2.17 |
| 9–16 | 1.88 | 1.33 | 1.33 | 3.03 | 1.94 | 1.73 | 1.95 |
| 17 | 2.13 | 1.60 | 1.91 | 3.68 | 2.59 | 2.38 | 2.39 |
| 32 | 2.14 | 1.60 | 1.87 | 3.68 | 2.59 | 2.38 | 2.39 |
| 64 | 2.95 | 2.27 | 2.79 | 4.58 | 3.25 | 3.26 | 3.25 |
| 128 | 4.54 | 3.87 | 5.07 | 7.63 | 5.02 | 4.99 | 5.62 |
| 200 | 7.10 | 6.87 | 7.49 | 8.98 | 9.36 | 8.90 | 9.22 |
| 241 | 16.14 | 16.28 | 7.77 | 18.23 | 18.22 | 18.41 | 16.11 |

Through Shen (medians of twelve alternating rounds; millions of
cycles on Mac, milliseconds on vCPU 2 on Ryzen):

| Work | Mac before | After | Ryzen before | After |
| --- | ---: | ---: | ---: | ---: |
| Hash 0 bytes | 39.31 | 39.07 | 14.03 | 13.01 |
| Hash 12 bytes | 35.32 | 34.97 | 12.48 | 12.14 |
| Hash 17 bytes | 40.55 | 39.14 | 14.39 | 13.23 |
| Hash 32 bytes | 40.38 | 39.17 | 14.39 | 13.23 |
| Hash 64 bytes | 43.45 | 42.19 | 15.49 | 13.89 |
| Hash 128 bytes | 49.45 | 46.06 | 18.61 | 15.62 |
| Look up 128 hot keys | 61.45 | 55.43 | 20.34 | 18.87 |
| Look up 2 to 8 bytes | 79.65 | 76.41 | 23.71 | 22.74 |
| Look up 9 to 16 bytes | 64.90 | 60.81 | 21.24 | 19.84 |
| Look up 1,171 names | 83.47 | 79.51 | 25.91 | 24.77 |
| Look up 1,346 paths | 96.36 | 88.11 | 29.38 | 27.06 |
| Look up 1,346 paths (shifted) | 98.26 | 90.35 | 29.37 | 27.49 |
| Look up guide words | 177.57 | 175.94 | 54.50 | 53.81 |
| Count guide words | 87.91 | 87.27 | 29.78 | 29.56 |
| Build and intern 4,096 short names | 78.28 | 75.29 | 25.55 | 24.63 |
| Build and intern 4,096 names | 79.95 | 77.19 | 29.09 | 28.22 |
| Parse JSON | 250.68 | 249.11 | 89.21 | 87.91 |
| Parse Markdown | 121.38 | 120.37 | 42.97 | 42.43 |
| Load Datalog | 209.43 | 208.15 | 67.97 | 67.27 |
| Load Git | 413.38 | 409.15 | 146.82 | 144.80 |

Independent workloads (seven rounds) ran at 0.97 to 1.01 on Mac and
0.95 to 1.01 on Ryzen. Two alternating runs of the full benchmark
suite had geometric mean 0.99 on both Mac (median 0.99, n=68) and
Ryzen (median 1.00, n=70), with zero result differences.

Rejected: flipping `bytes-hash` to `(if (> N 16) ...)` reduced
direct 17-byte time on Mac from 2.68 to 2.42 ns before leaf-return
patching and direct branch threading, but added a taken branch to
0..8 bytes (4..8 went from 1.60 to 1.88 ns). Reducing
`isolates.probes` from 4 to 2 cut `many4096` by another 3% on Mac
but regressed `ihot` by 12% (46.33 to 52.22M cycles) and `ishort`
by 4.4%.

## Short strings in hashing, interning and dictionaries (2026-12-31, M3 Max and Ryzen 5 5600X)

The compiled dictionary read already checks a cached hash and the
first entry for a one-word string. After a miss it used the general
hash and equality paths. Use the header we have to call the short
hash cache directly and compare strings through the bucket walk,
as for longer keys. Empty strings still take the general path.
For `shen-jit.hash`, inline the 9 to 16 byte mix when the string
is too long for the one-word cache and fits two words.

A private symbol found in the index on a compiled `intern` used to
miss the recent names cache again on the next call. Fill the empty
slot where the search stopped, using its probe key. This is a weak
entry like the others. The symbol slot must still be live and its
full name must match. Leave a full group of four alone. Inserting
on every hit in the index made cycling through 2,048 short names
about 20% slower on Ryzen. Together the changes add 404 bytes of
code on macOS ARM64 and 500 on Linux x86-64.

Medians of twelve alternating rounds, including startup. Millions
of cycles on the Mac, milliseconds on one virtual CPU on Ryzen.
One million operations for fixed strings, about a million across
847 names of 2 to 8 bytes and 305 of 9 to 16. Dictionary reads use
distinct copies of the keys. The guide rows use 80,000 words from
the documentation, 3,912 distinct, twelve passes looking up the
words and four building a frequency table.

| Work | Mac before | After | Ryzen before | After |
| --- | ---: | ---: | ---: | ---: |
| Hash 4 bytes | 33.95 | 34.14 | 12.55 | 12.60 |
| Hash 12 bytes | 37.04 | 34.89 | 14.31 | 13.00 |
| Intern one private name | 65.81 | 35.33 | 23.01 | 13.46 |
| Intern 2 to 8 bytes | 82.72 | 49.68 | 23.28 | 17.66 |
| Intern 9 to 16 bytes | 85.55 | 47.32 | 24.89 | 16.21 |
| Look up 2 to 8 bytes | 110.79 | 79.65 | 33.55 | 25.06 |
| Look up 9 to 16 bytes | 64.37 | 64.64 | 21.99 | 21.83 |
| Look up 1,171 names | 113.44 | 83.29 | 34.44 | 26.85 |
| Look up 1,346 paths | 94.04 | 96.37 | 30.03 | 30.25 |
| Look up guide words | 197.61 | 177.65 | 60.57 | 55.09 |
| Count guide words | 95.27 | 88.98 | 32.35 | 30.53 |
| Build and intern 128 names in turn | 73.14 | 51.84 | 24.00 | 18.90 |
| Build and intern 4,096 names in turn | 73.98 | 77.71 | 25.56 | 26.48 |

Each generated-name run builds and interns 500,000 strings. The gain fades
as the working set outgrows the 1,024 slots. At 4,096 names both
short and long prefixes cost 5% more cycles on the Mac and 4 to 6% more time
on Ryzen. File path lookups cost 2 to 3% more cycles on the Mac,
also when shifting the generated code. The independent workloads and
the full benchmark suite showed no consistent gain.

The standalone Shen/0 XXH3 timing executables were byte-identical
before and after on both machines. Tried splitting the dispatcher
after 16 bytes. On Ryzen that cut 12 bytes from 3.02 to 2.16 ns,
but raised 17 bytes from 3.68 to 4.11. On the Mac 17 bytes went
from 2.15 to 2.97 ns. Precomputing the empty hash helped that one
length. Kept neither. Inlining the 9 to 16 byte mix in dictionary
reads too improved those reads, but building and interning 2,048
short names on Ryzen then took 29.57 ms against 25.06, a loss
that held after moving the generated code.

## Trying a separate XXH3 path for 241 to 1,024 bytes (2026-12-31, M3 Max and Ryzen 5 5600X)

Kept the existing loop. Counted calls to `xxhash.one-word` and
`xxhash.bytes-hash` in a separate build. Loading JSON, Markdown,
Datalog and Git, parsing JSON and Markdown, the kernel and extension
tests, installing the standard library, the contract examples and
four THORN problems gave the same counts on both machines. Of
375,369 calls, 340,962 were at most 16 bytes, 34,373 were 17 to
128 and 30 were 129 to 240. Just four reached the long path, two
in JSON parsing and two in the extension tests. None exceeded 1,024.

The existing code already skips scrambling through 1,024 bytes.
Bypassing the recursive helper barely moved the Mac and cost about
4% at 241 bytes on Ryzen. The larger cost on the Mac is setting up
eight lanes on the stack and going through `vm.mix-stripes` twice,
once for the ordinary stripes and once for the final one. Each call
loads and stores the lanes. Clang loads four initial vectors and
keeps the lanes in NEON registers through the final stripe. On
Ryzen the native C build uses AVX2 while Shen/0 uses SSE2.

Without a scramble the initial lane values can be added after
accumulation. Tried this in a separate path starting from zero.
Direct nanoseconds per hash, medians of twelve rotating rounds on
macOS and on one virtual CPU under Linux. The C columns are from
a separate run of the vendored source at `-O3 -march=native`.

| Bytes | Mac usual | Add late | C | Ryzen usual | Add late | C |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 241 | 16.85 | 11.43 | 7.85 | 18.35 | 17.59 | 16.13 |
| 512 | 19.78 | 15.83 | 12.76 | 27.17 | 26.58 | 16.98 |
| 1,024 | 26.53 | 24.76 | 23.69 | 38.91 | 38.63 | 27.20 |
| 8,192 | 177.17 | 181.40 | 183.70 | 272.19 | 273.14 | 123.56 |

At 241 bytes a million calls through `shen-jit.hash` saved only
2.7% of cycles on the Mac and 1.3% of elapsed time on Ryzen. At
1,024 bytes both moved less than 1%. Looking up 1,000 documentation
paragraphs of 241 to 1,024 bytes a thousand times each cost 0.7%
more cycles on the Mac and 2.3% less time on Ryzen. The separate
path added 492 and 473 bytes of code respectively and slowed the
direct 12-byte case on the Mac from 1.93 to 2.44 ns. Neither
the independent workloads nor the benchmark suite justified it.

## Unrolling XXH3 for 129 to 240 bytes (2026-12-31, M3 Max and Ryzen 5 5600X)

Mix eight 16-byte windows before the first avalanche. Restart at
byte 3 of the secret for up to seven more. Group them in threes
and fours so shorter inputs can skip several tests. The last 16
bytes always get their own mix at secret byte 119, even when they
coincide with a whole window. Passing both word indices as literals
keeps the helper small enough to inline and gives the loads fixed
offsets. This adds 624 bytes of code on ARM64 and 418 on x86-64.

Nanoseconds per direct hash in a Shen/0 loop, medians of twelve
alternating rounds on macOS and on one virtual CPU under Linux.
Both builds already unroll the 17 to 128 byte case.

| Bytes | Mac loop | Unrolled | Ryzen loop | Unrolled |
| ---: | ---: | ---: | ---: | ---: |
| 128 | 4.24 | 4.51 | 7.40 | 7.62 |
| 129 | 10.22 | 5.52 | 11.62 | 6.99 |
| 144 | 10.67 | 5.37 | 11.31 | 7.42 |
| 176 | 12.93 | 6.65 | 12.62 | 8.34 |
| 200 | 13.30 | 7.35 | 13.27 | 8.99 |
| 240 | 15.30 | 8.58 | 15.21 | 10.56 |

Moving a callback ahead of the hash reduced the Mac gain at 224
bytes from 48% to 18%. The 128-byte loss held on the Mac and went
away on Ryzen, where small losses at 12 and 64 bytes reversed.
In a separate comparison with the vendored C at `-O3 -march=native`,
the unrolled code took 0.88 to 0.99 times the C time on the Mac
and 0.95 to 1.08 times on Ryzen across the sampled 129 to 240 bytes.

Three million calls of `shen-jit.hash` at six lengths from 129 to
240 saved 33 to 38% of the cycles on the Mac and 22 to 23% of the
time on Ryzen. At 128 bytes the Mac spent 2.6% more cycles and
Ryzen took the same time.

Used 553 distinct documentation paragraphs as dictionary keys,
covering every length from 129 to 240. Reading them afresh and
looking each up 1,000 times saved 12% of the cycles on the Mac
and 9% of the time on Ryzen. Hashing them alone saved 28% and 14%.
File paths and function names are mostly shorter. Those lookups,
JSON and Markdown parsing, loading Datalog and Git, and the
independent workloads showed no consistent gain. The benchmark
suite's geometric mean was unchanged on both machines.

## Unrolling XXH3 for 17 to 128 bytes (2026-12-31, M3 Max and Ryzen 5 5600X)

Mix one to four pairs of 16-byte windows, one window at each end
of the remaining input. Lengths above 32, 64 and 96 bytes each
need another pair. Pass the input and secret offsets as literals
to one helper. The compiler inlines all four calls and uses fixed
displacements. This adds 256 bytes of code on macOS ARM64 and 218
on Linux x86-64.

Tried embedding the 16 words of the secret in the code too. The Mac
needed four instructions per word. Even on Ryzen, where MOVABS takes
one, loading from the table won. Nanoseconds per direct hash in a
Shen/0 loop, medians of twelve rotating rounds, one virtual CPU on
Ryzen. Both unrolled variants inline the helper. The loop is
the version with the compiler changes below.

| Bytes | Mac loop | Embedded | Table | Ryzen loop | Embedded | Table |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 17 | 2.46 | 2.55 | 2.13 | 4.55 | 3.67 | 3.46 |
| 64 | 4.02 | 3.72 | 2.91 | 5.64 | 4.98 | 4.34 |
| 96 | 4.20 | 5.05 | 3.73 | 6.95 | 6.49 | 5.43 |
| 128 | 4.94 | 6.14 | 4.27 | 8.03 | 7.78 | 7.39 |

The savings held with a callback moved ahead of the hash. Delaying
the length multiplication avoided spilling on x86-64 above 96 bytes
and brought 128 bytes down to 6.32 ns. That version lost about 3%
on function name lookups on Ryzen and slowed 96 bytes on the Mac.
Kept the early multiply and the table.

Three million calls of `shen-jit.hash` at 17, 64 and 128 bytes saved
3 to 6% of the cycles on the Mac and 4 to 11% of the time on Ryzen.
Looking up 1,346 file paths 1,000 times saved about 3% and 1.5%.
Looking up 1,171 function names was flat on the Mac and about 1%
slower on Ryzen. No consistent gain across the independent suite
or loading and running the parsers. Outside this path, direct hashes
at 1 KiB on the Mac took 7% longer, and 129 bytes on Ryzen took
8 to 12% longer in one placement and about the same in the other.
Through `shen-jit.hash` the former cost about 1% and the latter
showed no loss.

## Medium XXH3 inputs on x86-64 (2026-12-31, Ryzen 5 5600X)

Each step over 17 to 128 bytes mixes a word pair from each end. For
each pair the compiler emitted MUL, moved its high half to another
register and did the same multiplication again with IMUL for the low
half. MUL already leaves both halves in rdx and rax. When the XOR of
the halves uses the same two locals, multiply once and XOR those
registers. A register operand can go straight to MUL. XOR can also
read a word from memory, as ADD already could. When an inlined
`vm.address` takes the address of a byte literal, leave out the length
and the trip to the stack. Together these saved 279 bytes of Linux
x86-64 runtime code.

The baseline includes the byte swap below. Nanoseconds per hash on
one virtual CPU under Hyper-V, over twelve alternating rounds summing
the hashes in Shen/0.
Shifted moves an unrelated callback ahead of the hash function.

| Bytes | Before | After | Before shifted | After shifted |
| ---: | ---: | ---: | ---: | ---: |
| 17 | 5.88 | 4.57 | 5.65 | 4.79 |
| 64 | 7.60 | 5.68 | 7.39 | 5.89 |
| 96 | 9.34 | 6.98 | 9.34 | 6.98 |
| 128 | 11.07 | 8.07 | 11.07 | 8.29 |
| 200 | 17.86 | 13.32 | 18.04 | 13.78 |

Using both product halves alone saved 7 to 15% on the medium
inputs. Tried giving some leaves three more volatile registers too.
That took the 17-byte case down to 4.14 ns but left dictionary lookups
about where they were. Left out the extra register analysis. GCC
9.4 at `-O3 -march=native` still has an advantage. It unrolls the
steps with immediate constants, uses MULX and saves one register on
the 17 to 32 byte path. Shen/0 still calls a separate loop.

Sixteen alternating rounds through Shen. Three million calls of
`shen-jit.hash` went from 39.5 to 35.6 ms at 17 bytes, 44.7 to
38.9 ms at 64 and 55.1 to 46.1 ms at 128. Looking up 1,346 file paths 1,000
times in a dictionary went from 33.2 to 30.9 ms, 7% less. Of those
paths 1,191 were 17 to 128 bytes long. Only 19 of 1,171 function names
were, and their lookups went from 34.4 to 34.2 ms. No consistent
gain in parsing JSON or Markdown, loading Datalog or Git, the kernel
suite, installing the standard library or THORN.

## A byte swap in Shen/0 (2026-12-31, Apple M3 Max and Ryzen 5 5600X)

Tried the byte swap again against the compiler at `9466def0`. The
earlier attempt saved only 1 to 3%. This time the saving held on
both machines and the operation paid for itself in code. Kept
`usize.bswap`, REV on ARM64 and BSWAP on x86-64. XXH3 uses it for
9 to 16 bytes. It replaces a function of masks, shifts and a rotation,
saving 92 bytes in the Mac runtime.

Nanoseconds per hash in a Shen/0 loop summing the results. Each cell
is the median over the eight lengths of their median times, with
14 rounds on the Mac and 12 on one virtual CPU of the Linux VM.
Shifted changes an unrelated callback before the hash function.
Split and pool are the experiments below, still left out.

| Machine | Before | Swap | Split | Split + swap | Split + pool | Split + pool + swap |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mac | 2.43 | 1.97 | 2.33 | 1.61 | 1.69 | 1.53 |
| Mac shifted | 2.43 | 1.97 | 2.34 | 1.69 | 1.69 | 1.59 |
| Ryzen | 3.79 | 3.03 | 3.46 | 2.81 | 3.47 | 3.04 |
| Ryzen shifted | 3.67 | 3.03 | 3.46 | 2.81 | 3.46 | 2.81 |

On ARM64 letting REV read and write the allocated registers directly
removed two moves but took 2.05 and 2.06 ns. Left that out too.

Three million calls of `shen-jit.hash` on a 12-byte string went from
88.0 to 78.4 million cycles on the Mac and 32.9 to 30.8 ms on Linux.
With all three changes they took 78.0 million cycles and 29.7 ms.
Looking up 1,171 function names 1,000 times in a dictionary, 305 in
the length range, went from 113.2 to 113.1 million cycles and 35.2
to 34.4 ms with the swap alone. The same test on 1,346 file names
took 97.9 million cycles either way and went from 33.6 to 33.0 ms.
Parsing JSON and Markdown moved by less than 1%. No consistent gain
in the kernel suite, the standard library install or THORN.

## Shrink-wrapping and constants together (2026-12-31, Apple M3 Max and Ryzen 5 5600X)

Combined the two experiments below against the compiler at `9466def0`.
On Linux x86-64 the entry test compares rdi before saving registers,
and the pool uses RIP-relative loads. Only ARM64 has the repeated masks.
The Ryzen ran on one virtual CPU under Hyper-V.

Nanoseconds per XXH3 call in a Shen/0 loop summing the results. Split
gives the returning arms separate frames. Pool includes the masks on
ARM64. “Both” combines split and pool. “All” also keeps repeated bindings
for register allocation. The order rotated over ten rounds on the Mac
and eight on Linux. The last two rows for each machine show what moved
when an unrelated callback changed the position of the code.

| Machine | Bytes | Before | Split | Pool | Both | All |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mac | 4 | 2.048 | 1.799 | 2.223 | 1.480 | 1.507 |
|  | 12 | 2.472 | 2.345 | 2.070 | 1.678 | 1.690 |
|  | 64 | 4.102 | 3.462 | 4.013 | 3.728 | 3.721 |
|  | 12 shifted | 2.465 | 2.334 | 2.055 | 1.697 | 1.696 |
|  | 64 shifted | 4.091 | 3.439 | 4.013 | 3.175 | 3.197 |
| Ryzen | 4 | 3.044 | 2.586 | 3.017 | 2.586 | 2.807 |
|  | 12 | 3.786 | 3.458 | 3.904 | 3.455 | 3.680 |
|  | 64 | 7.354 | 6.713 | 7.568 | 7.131 | 6.912 |
|  | 12 shifted | 3.663 | 3.453 | 3.884 | 3.464 | 3.448 |
|  | 64 shifted | 7.340 | 7.121 | 7.336 | 7.154 | 7.134 |

The two changes together saved 31 to 32% at 12 bytes on the Mac.
Through `shen-jit.hash`, three million calls took 86.8 million cycles
before, 77.9 with the pool and masks and 77.8 with both. On the Ryzen
those calls took 33.1 ms before, 31.8 with split and 32.3 with both.

All the changes together saved 3.7% of the cycles on the Mac and
4.5% of the time on the Ryzen for 1,000 passes looking up 1,346 file
names in a dictionary. Parsing JSON and Markdown and loading Datalog
and Git each moved by less than 1% with that combination. The kernel
suite, extensions, standard library install and THORN were within 1%
on both machines. The median ratio against the baseline was 1.00 over
the 68 benchmarks long enough to compare on the Mac and 70 on the
Ryzen. Left out again for the small return in programs.

## Repeated ARM64 constants in Shen/0 (2026-12-31, Apple M3 Max, macOS arm64)

Tried three ways to cut the instructions spent making constants,
against the compiler at `9466def0`. None gave enough back in programs to keep.

- **Masks.** Put a repeated run of bits into AND, ORR or EOR itself.
  The byte reversal in XXH3 went from 25 instructions to 13. This
  saved 344 bytes across the runtime.
- **Pool.** With those masks, put large constants after the code,
  once each, and load them with PC-relative LDR. This saved 1,920
  bytes including the pool. A load can take longer than the moves
  it replaces.
- **Reuse.** With the masks alone, keep a binding for a wide constant
  used more than once when its upper half is nonzero and differs from
  its lower half. That let the allocator keep the multiplier of
  `xxhash.rrmxmx` in a register. It saved another 40 bytes.

Nanoseconds per hash in a Shen/0 loop adding up the results, medians
of 12 rounds with the order rotated. Moving the code by changing an
unrelated callback kept the gains at 12 and 16 bytes. At four bytes
the baseline itself moved from 2.08 to 2.27 ns.

| Bytes | Before | Masks | Pool | Reuse |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 2.08 | 2.21 | 2.24 | 2.17 |
| 12 | 2.54 | 2.22 | 2.15 | 2.21 |
| 16 | 2.54 | 2.21 | 2.14 | 2.21 |
| 64 | 4.10 | 4.14 | 4.01 | 4.09 |
| 241 | 16.35 | 16.25 | 16.31 | 16.34 |
| 8,192 | 175.71 | 176.11 | 176.03 | 176.10 |

Three million calls of `shen-jit.hash` on a 12-byte string took
86.6, 80.5, 77.5 and 80.5 million cycles respectively. Hashing 1,346
file names 1,000 times took 63.3, 62.1, 60.9 and 61.9 million cycles.
Looking them up in a dictionary took 98.1, 98.5, 99.3 and 98.9.
Parsing JSON and Markdown moved by less than 0.5% (12 rounds).
The median ratio over the 68 benchmarks long enough to compare was
1.00 in all three trials. The kernel suite, extension tests and
standard library install were within 1%, THORN within 2%.

## Shrink-wrapping register saves in Shen/0 (2026-12-31, Apple M3 Max, macOS arm64)

Tried testing the last word argument against a small constant in x0
before making a frame. Each arm then got its own register allocation,
saves and return. This worked down a chain of such tests in functions
without self calls. The short arm of the private `xxhash.bytes-hash`
used 32 bytes of stack instead of 64. The runtime grew by 328 bytes
of instructions.

Nanoseconds per hash in a Shen/0 loop over the same bytes, adding up
the results, medians of 14 alternating rounds against `9466def0`.
Taking the address of the hash function for a C callback changes its
calling convention, so only the loop needs a C entry for the timing.

| Bytes | Before | Split |
| ---: | ---: | ---: |
| 4 | 2.41 | 1.81 |
| 8 | 2.46 | 1.86 |
| 12 | 2.60 | 2.41 |
| 17 | 2.89 | 2.68 |
| 32 | 2.68 | 2.70 |
| 64 | 4.12 | 3.75 |
| 200 | 13.27 | 13.15 |
| 241 | 16.24 | 16.34 |
| 8,192 | 177.17 | 178.10 |

`shen-jit.hash` already caches strings of one to eight bytes and uses
`xxhash.one-word` on a miss. Three million hashes of a four-byte
string took the same 66 million cycles either way. Looking up 1,346
file names in a dictionary 1,000 times took 98.5 and 95.9 million
cycles. Parsing JSON and Markdown and loading Datalog and Git each
moved by less than 1% (medians of 13 rounds).

The median ratio of the 68 benchmarks long enough to compare was
1.00. In 11 rounds of the independent workloads, the kernel suite
took 127 and 126 ms, the extensions 54 and 52, installing the standard
library 44 and 46. THORN moved by at most 2%. Too little evidence of
a gain in programs to keep the extra path through the compiler.

## Function addresses in Linux executables (2026-12-29, the Ryzen VM)

`.text` and every symbol of a Linux executable with imports or static
data had the wrong address. The pass that names functions was given the
size of the headers, 544 or 288 bytes, as the place of the code, but
there the code starts on a page of its own, after the literals: at
0x8000 in the x86-64 runtime and at 0x10000 in the ARM64 one. Compact
executables, where the code does follow the headers, and libraries were
right. In GDB a breakpoint on a function of such a program never stopped
it. The pass now takes the address from the ELF header's entry point, and
GDB stops there and names the callers.

`names.py` had looked up each function at the same wrong place. It now
compares `.text` with the entry point and with the executable segment,
and also compiles a program with static data.

The launcher is built with `--strip`. Given the same build id, its 24
runtimes and runners, over four targets, are byte for byte as before.
Without `--strip` only the section and symbol tables differ.

## Little-endian reads without their range check (2026-12-24)

`read-le32` and `read-le64` check their range at run time, also under
`--smt`. The runtime has 54 such reads, 17 of them in `xxhash`. Proving
the ranges, within a function or from what its callers guarantee, would
remove the checks. To find the most that could gain, a scratch copy of
the current sources left out the ARM64 check (four of the read's six
instructions) everywhere.

On an Apple M3 Max, macOS arm64, 21 alternated rounds of hashing one
string with `hash`, minimum times, and 32 rounds of loading a library
with its types, CPU time:

| Work | With checks | Without | Change |
| --- | --- | --- | --- |
| `hash`, 7 bytes | 16.79 ns | 16.78 ns | -0.1% |
| `hash`, 12 bytes | 22.09 ns | 21.86 ns | -1.0% |
| `hash`, 40 bytes | 50.63 ns | 45.16 ns | -10.8% |
| `hash`, 200 bytes | 96.74 ns | 92.08 ns | -4.8% |
| `hash`, 4,000 bytes | 3,209 ns | 3,121 ns | -2.8% |
| loading `datalog` | 72.40 ms | 72.01 ms | -0.5% |
| loading `regex` | 56.54 ms | 55.93 ms | -1.1% |
| loading `http` | 62.88 ms | 62.98 ms | +0.2% |

The machine was in use, with a load near 3.5, and the loads' medians
differ by no more than 0.6% either way. The hashes were the same. The
runtime's file size did not change, and the packed launcher lost 26
bytes. Keys of 17 bytes or more would gain a little, but
ordinary work would not. Rejected as a reason to prove these ranges.

## Passing errors on in Shen/0, and results that must be used (2026-12-24, Apple M3 Max)

Chaining calls that return a `result.t` took a nested `match` or a helper
per step, and `do` dropped a failed result or a false boolean without a
word. `let-ok` now binds the payload of each success and returns the first
error, and `do` rejects a boolean or a result before its last expression.
`(let _ A B)` drops one on purpose.

Composition expands `let-ok` to the existing tag test and a `let`, so the
checker and the emitters have nothing new to know. `(let _ A B)` used to
become `do`, which would have rejected it too. It now becomes a private
form that gives the same code. The error type of every step must be the
same: there is no conversion between them.

The rule found 26 places in the runtime and the x86-64 encoder, and four
in the ARM64 one. None was a bug. In most, an earlier check rules the
failure out: the encoders test for room first, and promotion reserves room
for every symbol before it rebuilds the table. The rest are on a path that
already fails, or do optional work. They now use `let _`, with a comment
where the reason is not plain. The encoder files also run in the host, as
Shen, so they cannot use `let-ok`. One mistake planted for `check-values`
dropped a boolean, and the compiler rejects it before that check runs.

A checker error in code after a jump table used to stop the compiler with
a partial function in its search for the source line, as the arms it
generates have none. Such an error is now reported.

All 20 runtime images, over four targets, are byte for byte as before.
Compiling the runtime takes 0.954 s for macOS ARM64, from 0.948 s, and
0.980 s for Linux x86-64, from 0.981 s: medians of 10 interleaved rounds,
within their noise.

## Function names in Shen/0 shared libraries (2026-12-23)

Shared libraries listed only their exports, so a macOS crash report gave
a trap in a private function to whichever export came before it in the
file, even one that never ran and could not trap. The pass below now
runs on libraries too, and the same crash names the private function and
its caller.

An ELF library already ends with a section table, for its exports. The
pass moves it after the names with two sections more, and builds the
table of an executable the same way, which adds 24 bytes there. The test
library of `shared.py` grows by 328 to 720 bytes. With `--strip` its four
images are the same as before. The embedding and closed-program libraries
are built with `--strip` and do not change.

Naming functions had also stopped Shen/Scheme from compiling executables
without `--strip`, for want of one primitive in `scheme.kl`. Recovery
builds pass `--strip` and never showed it. `host.shen` now checks it.

## Function names in Shen/0 executables (2026-12-23)

A trap printed nothing, and a macOS crash report blamed `main`, the only
symbol, whichever function trapped. Finding which expressions of the
runtime wrap on purpose took hundreds of builds for want of a name.

One pass over the finished image now appends a symbol table: `.symtab`
behind a section table for ELF, local symbols in `__LINKEDIT` for Mach-O
and COFF symbols for PE. No format loads them, so code and addresses do
not change. Crash reports on macOS name the function that trapped and
its caller. `lines` for Linux ARM64 grows from 1,377 to 2,216 bytes, and
compiling it takes 0.15 s with or without names. `--strip` leaves them
out.

The runtime is compiled with `--strip` and stays byte for byte as it was.
Its 1,600 names would add 55 to 64 KB, 15 to 18%.

## Checked arithmetic for Shen/0 (2026-12-23)

Fixed-width integer types (`i8`..`u64` and `usize`) previously omitted bare
`+`, `-` and `*`, requiring `wrap+`, `wrap-`, `wrap*` or `usize.inc` even in
ordinary code. `+`, `-` and `*` now work on every integer type, trapping on
overflow on `i8`..`u64` and `usize` while remaining wrapping on `word.t`.
Polyadic `+` and `*` group from the left so overflow checks run in source
order.

To avoid paying for checks that cannot fire, the compiler elides traps to
plain `add`/`sub`/`mul` when proved safe: view-bounded `(+ I 1)` and
`(- (length B) I)` from borrow facts, bounded operands such as
`(+ 48 (rem N 10))`, dominating unsigned `<=` guards on stable operands, and
checked UNSAT proofs under `--smt` (generalizing `proofs.shen` over the
integer type instead of duplicating its path walker).

An earlier version matched dominating guards on any structurally equal
operands, which dropped traps after a field or byte write, a second call, or a
shadowed local inside a larger expression. That is why only locals, view
lengths and literals match now.

Small functions keep their arguments in registers and can be inlined with `+`
as with `wrap+`. Those choices precede the proofs, and first counted every
checked operation as a division, so even a proved `+` cost a stack frame.
With two or more arguments, products and types narrower than 32 bits still
get one: their overflow tests use a register that can hold an argument.

`lines.shen0` now uses plain `(+ I 1)`, `(+ N 1)` and `(+ 48 (rem N 10))`
with zero traps on the index step and digit formatting. `build/shen0-runtime`
rebuilds byte for byte identically across targets.

## Shen/0 drops unused functions by default (2026-12-23)

`compile.shen` kept unused application functions unless given `--prune`.
The runtime build always passed it, and shared libraries always dropped
them. Every definition is checked before any is dropped, so keeping them
bought no safety. Dropping is now the default and `--keep-unused` replaces
`--prune`. `compile.shen` also takes `macos-arm64`, and `--report` works
there. All targets share the selection and the report.

With one build ID, the runtime and closed runner for four targets and the
static Linux ARM64 runtime came out byte for byte as before. Compiling
each test program again with `--keep-unused --report` listed those that
define functions they never reach, whose code the new default would no
longer generate. Two tests relied on it: one now calls its helper and the
other asks for `--keep-unused`.

## Native Shen/0 shared libraries (2026-12-22)

The compiler uses the C callback convention for exported functions and
retains them through reachability and register allocation. The same
consumer linked directly and loaded each library twenty times on Apple
silicon, Linux ARM64, Ryzen x86-64 and Windows x86-64. It checked
callbacks, arguments, globals, allocation and symbol visibility.
The pinned Shen/Scheme host and production host emitted identical
unsigned fixtures. Compared with the production tree before library
support, all twelve unsigned launchers and runners matched with the
same image ID. Standalone programs pay no library startup cost.

## Shen/0 service and test consolidation (2026-12-22)

The application pilots mixed checks of the compiler with checks of their
own interpreters and collectors. The focused tests now exercise the
compiler and production launcher directly. A small collector fixture
keeps the checks that require access to private heap state.

Related guest services share source files. Ordinary namespace imports
and exports replaced the temporary section syntax. Permission and worker
checks see every selected definition. The compiler then uses the call
graph to omit unused library bodies while preserving declaration order.
On macOS ARM64, cross-compiling both roles for all six
targets before and after consolidation gave 12 byte-identical unsigned
images with the same build ID. A normal build recomputes the ID from
the changed sources.

## Standalone Shen/0 tests (2026-12-22)

The bootstrap checks exercise a large program but miss small negative cases
and individual platform services. The Linux CI job runs those from the source
archive so a dependency on the optional C reference fails there. Tests that
compare against C run separately in a checkout. The static Linux probes
check exact service names, word allocation limits, timeout preservation and
signal queries. The save tests force each entry string allocation to fail
without starving the error handler.

## x86-64 and Linux (2026-11-03)

Every suite ran in Docker (arm64 with gcc 15, x86-64 through Rosetta with gcc 14, from the release tarball), then natively on
the Ryzen VM, in 214 s. macOS had hidden everything below. Timing is in the JIT and benchmark sections.

- **Found in Docker:**
  - glibc hides `clock_gettime` under `-std=c11`; x86-64 needs `-lm` for `floor`, which arm64 inlines.
  - Two test programs read a value as an argument before another argument's allocation moved it, an order gcc on x86-64
    evaluates in and clang does not. The runtime itself had no such order.
  - `jit_destroy` left the call-site table and perf map allocated, which Linux's AddressSanitizer reports.
- **Found only on the real machine:**
  - The JIT could not start. glibc also hides `MAP_ANON` under `-std=c11`, so SLJIT mapped `/dev/zero` for its code, which
    fails where `/dev` is mounted noexec, as on Ubuntu. Docker's `/dev` is not, so every container had passed. SLJIT is
    now compiled with `_DEFAULT_SOURCE`.
  - The profiler's `dladdr` needs `-ldl` before glibc 2.34.
  - The kernel checks used `tee /dev/stderr`, which on Linux reopens a redirected log and truncates it.
  - `check-generated` depended on a glob's order, which follows the locale where `/bin/sh` is bash, and reported drift
    in unchanged files. It now uses C order.

## Native Windows (2026-11-04)

- **Toolchain:** gcc in MSYS2's UCRT64, which keeps one Makefile and the GNU tools, linked statically to need nothing installed.
- **Rejected: MSVC.** The JIT's code does not depend on the C compiler, so users would see nothing, at the cost of a second
  build system, replacements for GCC builtins and a second compiler to test. Worth reconsidering only to embed Shen/JIT in
  a Visual Studio project.
- **Rejected: WSL as the answer for users.** It means enabling a Windows feature and installing a distribution.
- **No JIT change was needed:** the Win64 convention worked at the first run, and its eight saved registers give loops four
  registers against Linux's two. Threads stay on pthreads through winpthreads.
- **A failed save lost the executable** (2026-11-10). As `rename` does not replace a file there, `save-executable`
  removed the old one before writing the new one, so a write that failed, on a full disk say, left neither. The new
  file is now written whole and then moved over the old one with `MoveFileExA`. Untested: it needs Windows and a
  full disk.
- **A pipe read only at the end stops a child there** (2026-11-10, Windows 10, MSYS2 UCRT64, Ryzen 5 5600X). The
  curl fixture's back-pressure check started its client with `stdout=PIPE` and read it only after the sink was
  reached. A Windows pipe holds 4 KB, and a child printing more without a reader blocks: loading ffi, buffer, io
  and curl printed 5,531 bytes before the libraries became namespaces and structs and 8,425 after, and only the
  second stopped before its first request, so `make test-curl` failed on Windows from that push on. Linux and macOS
  pipes hold 64 KB. The fixture now gives that child files. A test that waits on a child must read its pipes as it
  goes, or not use them.
- **What it found:**
  - `select` works only on sockets, so the read of stdin waits by itself, without the lock.
  - Ctrl-C runs on a thread of its own and ends the main thread's read with `CancelSynchronousIo`, only during a read:
    cancelling a write would lose what was being written.
  - `clock()` and `gettimeofday` tick once a millisecond, too coarse for rows of a few ms. `get-time` uses
    `QueryPerformanceCounter` and `GetSystemTimePreciseAsFileTime`, 0.1 us between two reads. `get-time run` is elapsed
    time there, as `clock()` is: the processor-time counter ticks only every 15.6 ms.
  - `*os*` said "Unix" there until 2026-11-05.
- **Tests:** every suite passes on Windows 10 from the tarball, GC stress included, but MSYS2's `kill` ends a native program, so CLI
  tests that send a signal do not run. A driver through a real console (2026-11-05) saw Ctrl-C end `accept` and `recv` in 92 ms. It became `tests/ctrlc_windows.py`, 8 checks in 3.3 s on the Windows 10 machine, which CI runs too.
- **Timing:** Windows 10 Pro with gcc 16 on a Ryzen 5 5600X, against the Linux VM it hosts: all rows 0.961 open and 0.939 sealed,
  applications 1.10; the kernel test suite 309 ms against 277, startup 7 against 2.
- **Its slower rows are a fixed cost per process.** Long application rows read 0.86 to 1.00; short ones at 1.2 to 1.7 lose 6 to
  10 ms each. Allocating 39 MB per pass takes 10.2, 7.2, then 2.4 ms there and 4.3, 3.8, then 2.4 on Linux: first writes to the
  semispaces, 16,000 small page faults where Linux has huge pages. A process that does nothing takes 2.3 ms against 0.26.
- **Rejected for that cost:** a smaller starting semispace on Windows, which trades one payment for more collections; large
  pages, which need a privilege a user must be granted.

## Release builds, static linking, CI and the standard library

- **Generated files ship only in tarballs (2026-11-03).** The repository stays free of 1.6 MB that changes with every lowerer
  edit. `make dist` writes a 0.95 MB tarball that builds with a C compiler and `make`; `SHEN_SCHEME=false` shows nothing runs
  Shen/Scheme. A manifest of the 51 generated files' hashes makes any other difference drift.
- **SLJIT without its debug checks (2026-11-02):** runtime 307 to 225 KB, executable 1,030 to 948 KB, JIT compilation about 13%
  faster (9,000 lambda forms, 34 to 30 ms). A first try compiled only `sljitLir.c` without them, so `jit.c` read the code size
  at the wrong offset, as the compiler struct changes with those options. The profiler's test caught it.
- **`make release` (2026-11-03)** strips the runtime before appending the image, which `strip` would drop: 0.96 MB against 1.0
  on macOS and 2.07 on Linux, where gcc's debug information takes 1.1 MB. The code is the same.
- **Static Linux, then both kinds (2026-11-04, 2026-11-05).** Linux release jobs were static at first. Static glibc `dlopen` works
  but loads a second libc (`/proc/self/maps` shows it), and a library calling into a static executable gets `undefined symbol`.
  So a static build refuses to load libraries, and says so. Release jobs became dynamic, built on an old glibc to run on newer
  ones, with static ones beside them until they cost more than they give.
- **Curl checks on static Linux (2026-11-08).** Both static CI jobs passed the 29 pure checks, then failed the library probe:
  the shell searched for "a static build", while the runtime says "this static build". The probe now catches only the
  static-build error in Shen and prints an explicit marker; other loading errors still fail. On Linux arm64 with gcc 10
  in Docker on an M3 Max, the old harness fails and the new one skips native checks after all 29 pure checks pass, with
  adapter compilation disabled and neither Python nor pkg-config installed. The 191 dynamic curl checks and fast tier pass
  on macOS arm64; an intentionally missing native symbol still fails the probe.
- **CI (2026-11-04).** One job makes the tarball, the only one to run Shen/Scheme, and each platform builds it with a C compiler
  alone and runs every suite and GC stress. CI runners are not used for timing.
- **CI was rehearsed** with actionlint, in containers and on the Mac, before any run on GitHub. That found the
  `save-executable` bug below, and stray `\r` in five extensions' strings in the KLambda in use, unlike the 43.2 release and a
  fresh build of its tag.
- **Found later (2026-11-05):** release archives left out `lib/` and `include/`, so a binary could not have loaded `lib/ffi.shen`.
- **A flaky test, not a lost Ctrl-C (2026-11-05).** `thread-survives-interrupt` failed under GC stress on two runners of one CI run, with one `interrupted` in `spin` and another in the expression after it, which could have been the runtime delivering one signal twice. It
  was not: on Linux arm64 in a container of 1 to 3 CPUs, with up to 32 copies at once, all 287 rounds that sent more than one signal failed, and 472 of the 481 that sent one passed. The test's loop sent a second signal when the first had not shown in the output yet, and it reached the next expression. The
  failures with one signal whose output was kept had it land early, once, as the wait for the REPL ran out under that load. The next expression now waits in a FIFO until the interrupt has been seen.
- **Release notes come from the changelog, and releases start as drafts (2026-11-05).** `v0.1` went out at once, with GitHub's generated
  notes, which with one commit are only a link to the tag. A release is now a draft that someone makes public by hand, and carries its
  section of `CHANGELOG.md`, as Shen/Scheme's and the kernel's do. A tag with an empty section makes no release: those two fall back to
  a line pointing at the file.
- **A release job that checks `main`: rejected (2026-11-05).** One version failed at once if `main`'s run on the commit had not passed yet, which `v0.2` met when `main` and the tag were pushed together, and another waited for that run. Neither is needed: a tag only makes a draft, and whoever
  makes it public can see `main`'s run.
- **Tag runs leave out the heavy suites (2026-11-05).** In a run on `main`, GC stress took 176 to 312 s per job, the sanitizers 43 to
  59 s and the mutated code objects 69 s, and a tag repeated them on the same commit. A tag's run now builds and runs the fast suites,
  10 to 19 s, on what it publishes. `v0.2`'s tag took 2.2 minutes against about 8.
- **bullseye moved to Debian's archive (2026-11-05).** The first run on GitHub failed both dynamic Linux jobs at `apt-get install`:
  `deb.debian.org` still lists bullseye's security updates but answers 404 for their files, which `archive.debian.org` has. The jobs
  use the archive rather than a newer Debian, to keep the executables needing only glibc 2.17, on both architectures.
- **Two faults behind that, found by replaying the job in Docker (2026-11-05).** Without perl there is no `shasum`, so the build id
  compiled in empty and the check that an image matches its build compared nothing: it now uses `sha256sum` where there is one. And
  the test of `[]` looked up `cos`, but Debian's gcc drops an unused `libm`, and the runtime uses nothing from it on either
  architecture: it looks up `strlen` now. The pinned images of `make test-linux` hid both, having perl and keeping `libm`.
- **The guide became Markdown (2026-11-05).** A hand-written page beside a 550-line README said most things twice, each with details
  the other lacked. `docs/guide.md` now holds them, pandoc renders it, and the README only points to it. It is read as GitHub's
  Markdown, so that it reads the same in the repository and its anchors match. The tarball carries the page, so that every release
  archive has it without each platform needing pandoc.
- **Guide search anchors (2026-12-12, macOS arm64).** The index and the link checker both removed
  punctuation before combining spaces. That lost a hyphen in `semantics--engine` for “Semantics & engine”.
  They now share the heading rules and handle spaces first. Against 46 pages rendered by pandoc,
  one of 337 search targets was missing before the change and all resolved afterwards.
- **pandoc from its own release (2026-11-19).** Publishing the guide took 35 to 598 s a run, of which `make guide` took
  2: the rest was installing Ubuntu's pandoc, `apt-get update` 20 to 33 s and the 26.9 MB package 11 s at best and
  8 min 47 s at 51 kB/s at worst, from Ubuntu's mirror. The tarball job did the same on every push. Both now fetch
  pandoc's own Linux release from GitHub, pinned with its hash in `tools/ci-deps.sh`, and pass it as `PANDOC`:
  in Ubuntu 24.04 containers on an M3 Max, fetching took 2.8 s and rendering 1.5 s on arm64, 3.0 s and 6.8 s on
  x86-64 under emulation. CI renders with 3.12.1, as here, where Ubuntu's was 3.1.3.
- **The standard library is left out of the default image (2026-11-01), optional since 2026-11-03.** The names it exports become
  system functions, so a program on it cannot define its own `take`. It also defines `min` twice, so it cannot be loaded sealed.
- **`make stlib`** loads the kernel's precompiled `stlib.kl` and saves a binary: a 1.7 MB image, starting in 3.4 ms against 2.8.
- **Found in its tests:** the first "typed code" test checked nothing. `load` decides whether to type check when it starts, so
  `(tc +)` inside a file does not apply to the rest of it.

## Differential testing of the primitives (2026-11-06, Apple M3 Max)

Nobody had tried it, and an outside report had just found bugs past 1,062 eval cases. `tests/differential.shen` runs 81
primitives over 114 values, with up to 18 ways to compile a call: constants, captures, a function value, a loop, handlers, as a
branch's test, after a type test. `SHEN_JIT_SLOW_PRIMS` sends every primitive to `sj_primitive`, a few lines in the JIT,
and the results must match; under it the 1,062 eval cases, the 154 of the kernel and the 157 contract examples pass.
Then properties: `=` an equivalence that `hash` respects, the comparisons agreeing, and so on. 20.6 million checks, about a minute. `copy-bytes` has its own arguments, as five positions of every value would be too many, and copies within and between buffers are checked byte by byte against a model; a forward loop in place of `memmove` and an unchecked source range, both planted, failed.

- **Found, in the first full run:** `absvector` at the heap limit gave handlers `[]`, as the C case returned without
  raising, which `cons` also did there. A length from 2^56 lost its top bits in the header, a crash, in `absvector` and
  `filled-vector`. `pvar` and `pvar-offset` count as allowed under a handler that is never pushed, and their errors went past it.
  All three in paths the eval cases never took. Compiled code and C otherwise agreed on every check, on arm64 and
  on x86-64 under Rosetta, whose results differ only in NaN's sign, and under `SHEN_JIT_GC_STRESS=1000`.
- **Does it notice?** Planted: inline `<=` as `<`, `hd` without its jump to a quiet handler, and the 2^53 bug in `=`
  (compared as doubles). All three failed, the last as "`=` is not transitive" and a differing hash, with nobody having
  chosen those values.
- **Against Shen/Scheme 0.54** (`make differential-scheme`, a report, as either may be wrong). The comparisons, `pos`, `<-address`,
  `address->`, `cn` and the type tests match. Left: bignums against `integer overflow`, how numbers and opaque values print, `hash`.
  Also `(/ 1 r)` with a real zero, an infinity there and an error here, which the semantics wrongly gave as the same,
  now a contract deviation; `(* 0 r)` is an exact 0 there, as in Chez, even for an infinity or NaN, and a real here; and `(+ 0 -0.0)` is
  -0.0 there. Its reader makes `1e200` an exact integer, so a value meant to be NaN or an infinity must be built from a real, or the differences are in the test: `(= 0 nan)` looked true there at first for that reason.
- **Left as it is: integer division past 2^53.** Both operands round to doubles first, so `(/ 9007199254740992 9007199254740993)` gives
  1.0, where Shen/Scheme gives the nearest double, 0.9999999999999999. Comparisons are exact because `=` broke without it; a
  quotient 1 unit in the last place off breaks nothing that was found, and exact division needs 128-bit arithmetic.
- **Pointers.** From `lib/memory.shen`, two blocks filled again for each value, so a call sees what the last one saw; a static build, which cannot load libraries, leaves them out. Each width at each offset of each length is checked against a model of the whole block, stores through read-only and killed pointers raise and change nothing, and copies go within and between blocks. `pointer->string` and `pointer->bytes` are unchecked by nature and `pointer-guard` holds what it is given, so those get a few checks in range and not the sweep. No bugs. An inline bound off by one, a dropped read-only check and `pointer-kill` leaving the address, all planted, failed.
- **Not covered:** what needs a whole program around a call, as generated calls don't reach register allocation across a long function.

## Differential testing of the overrides (2026-11-07, Apple M3 Max)

The port replaces 50 kernel functions, and nothing compared them with what they replace, beyond what the kernel's suite happens to run and `tests/prolog-unify.shen` for the unifiers. `tests/overrides.shen` reads each definition from the kernel's KLambda, loads it renamed beside the override, and runs both over generated values: the 100 of the primitives' test, every byte in a name, 2,000 lists of bytes for the reader's rules, digits and exponents, files, random Prolog terms, random operations on dictionaries. 70,304 checks in 0.16 s, and 0.72 s for all of `make test-overrides`, which runs them again with `SHEN_JIT_SLOW_PRIMS`. Under `SHEN_JIT_GC_STRESS=1000` they pass in 81 s, which the target leaves out.

A renamed definition calls the port's everything else, so a difference belongs to that function. Prolog variables and dictionaries are represented differently, so those functions are loaded whole with their helpers, each side builds its own terms from one description, and results print alike. A difference on purpose is a clause of `o.known`, with its reason, narrow enough to check the value where it can: a literal past the fixnum range must be within rounding of the real it should read as.

- **Found and fixed:** `shen.record-and-evaluate`, copied into the port, lost the newline that ends the kernel's message "hd is not a legitimate function name". It is the one place the text differs, on a look at every pair of messages; the test itself does not compare them.
- **Listed, as they cannot be reached or are as meant.** `integer?` raises "integer overflow" at 2^60 or more and on an infinity or NaN in the kernel's, which doubles a fixnum up to the number. `symbol?` is true in the kernel's of anything that `str` describes, as `#<procedure>` reads as a name, and `variable?` of a Prolog variable, as `Var3` does. `shen.misc?` is true of 35.5, between two codes, and takes bytes. `read-file` skips `#!`. `hash` refuses a real bound, as Shen/Scheme does, where the kernel's gives a real; and it takes a one-element absvector tagged as a tuple, which the kernel's cannot print to hash. `shen.dict` takes sizes and reals that the kernel's cannot allocate. `shen.compute-integer` and `shen.compute-E` give a real past the fixnum range, and 0.0 for what is not a number, which the reader never passes. `shen.compute-fraction-h` gives an exact number for a zero digit. `shen.make-prolog-variable` refuses what is no offset. `shen.bindv` and `shen.unwind` refuse a tuple, whose element 1 the kernel's takes for an offset. `shen.record-kl` lists a name twice if `shen.source` was removed by hand.
- **In the kernel's own code:** a dictionary of size 1 has one bucket at index 3 and `hash` never gives 0, so the first access looks at index 4: `(shen.dict-> (shen.dict 1) a 1)` raises `<-address: 4 is not a valid index`. The port's has no such size, so the test starts at 2.
- **The same in both, not an override's doing:** `(let F zero (fn F))` for a function of no arguments raises "zero is not a function", since `(F)` applies a symbol, as on Shen/Scheme. `(fn zero)` works, as the lowerer calls it by name.
- **Does it notice?** Sixteen bugs planted in the port, one at a time, each failed: no undo in the unifier, no occurs check, a binding order swapped, `shen.deref` stopping at a pair, the gensym count, `shen.record-kl` always adding, a wrong exponent past the fixnum range in `shen.compute-integer` and in `shen.compute-E`, a zero digit's place lost in `shen.compute-fraction-h`, a missed code in `shen.misc?`, a missed `+` in `shen.<atom>`, the dictionary's count, `read-file-as-string` giving bytes, `fn`'s error as a value, what `shen.record-and-evaluate` returns, a dropped free-variable check. Three more broke the reader the test itself is read with: that fails too. A new override that the test does not name fails, as does a listed difference that no longer shows.
- **Left out:** `shen.read-evaluate-print`, `shen.toplevel-display-exception` and `shen.x.launcher.main`, which read the REPL's input, display what reaches the top and end the process, as `tests/cli.sh` checks. `hash` at a bound below 1, where the kernel's never ends. Values of `hash`, which differ by design, so only its range. Running the rules together: `shen.<atom>` runs on the port's number functions, each checked alone.

## A limit on every test's heap (2026-11-23, Apple M3 Max, 64 GB, macOS arm64)

Bugs planted in two libraries as they were written, `smt` and `refine`, were run with a timeout that killed `sh` and left `shen-jit` under it allocating,
and four at once ended in a kernel panic, twice: the compressor's segments ran out, with 62 swap files. Nothing had limited them:
without `SHEN_JIT_MAX_HEAP` a heap grows to what it reserves, 64 GiB, and its area is five times what is live, so 12.8 GiB live is enough.

- **Not a regression.** A program with 91 MB live peaks at 464 MB in 0.1 and 433 MB in 0.12. Physical memory was never considered.
- **The limit is in the Makefile,** 1 GB for `test-%`, `check-lowerer`, `fuzz-native` and `differential-scheme`, and not for benchmarks.
  A variable set for a pattern of targets reaches what they run, their prerequisites and a `make` within: a shell in place of make's
  saw it in every line of 18 test targets and in none of 6 that time something (GNU make 3.81). `native_fuzz.py` sets 256 MB, as
  what it runs is mutated, and `curl.py` kills what it stops waiting for.
- **Room to spare.** `test-core` and `test-libs` pass at 256 MB too. At 1 GB the stress suites and the fuzzer pass as well.
- **Does it stop one?** A program that keeps everything it makes ended in 0.9 s, at 2.2 GB, with "out of memory". A process peaked at
  2.2 to 2.8 times the limit, from 64 MB to 1 GB.
- **A limit does not end a loop.** One planted bug, whose tests trap errors, ran past 25 s at 256 MB. Only killing its process group ends it.
- **CI stays without one,** to run what people run. With any limit, however far off, a large object takes its words from the area's
  room (`vm_alloc_object`), so collections come at other times: not only near the limit.
- **Left for later:** a default from physical memory, which every isolate would have for itself, and an area that grows by less
  than five times for a large heap. Neither was measured.

## Organizing the guide and development log (2026-12-12, macOS arm64)

The guide had grown to 1,459 lines, with installation, examples, API tables and contributor
instructions on the same page. Its topic list now supplies the sidebar on every page. New
topics have one entry in Markdown. The site keeps the previous page names and routes old
front-page bookmarks to the sections that moved. Search and navigation still work from a
release archive without a server.

The development log had 10,916 lines. Its index keeps the topic headings and measurement
conventions. The entries now live in files grouped by subject so a reader can follow a single
line of experiments or search the entire directory.

## Examples in release archives (2026-12-12, macOS arm64)

Five example READMEs had 17 links to Markdown files absent from binary archives. The
guide sent readers to the current versions of the READMEs on GitHub. Render the examples
from the same sources as the release, include them in search and change the Markdown
links to HTML only in the packaged copies. After packaging, CI unpacks the archive in
a fresh directory, checks local links, runs both executables and builds and runs the
dependency analyser on the fixture shipped with it.

## Guide tables on narrow screens (2026-12-12, macOS arm64)

With wrapping enabled only on the command-line page, six tables in the offline guide
needed horizontal scrolling in Chromium at a window width of 1280 pixels. At 390 pixels,
73 tables on 41 pages overflowed.
Allow inline code to wrap and use the space available beside the sidebar to decide
when to stack rows. Repeat the headings beside values in stacked multi-column tables
and keep numeric comparisons side by side.

All 126 tables fit at eight window widths from 320 to 1280 pixels. The text and link
targets in every cell matched the original guide.

## CI time and GC stress (2026-12-12, GitHub-hosted runners)

In the five main runs through the 0.17 release commit, Windows finished last at
20 to 22 minutes. Its GC stress step took 698 to 743 seconds. In the release
commit's run the archive check found a missing executable after all that work.
Check each archive immediately after building it. Run the stress targets with
two make jobs and use dynamic Linux x86-64 for that check on ordinary code pushes.
Nightly, manual and tag runs retain stress coverage on every platform.

The sanitizer build compiled the runtime and SLJIT five times. The four drivers
and the executable now link the same instrumented objects. Suite times in the
job summary let us compare subsequent runs without timing the whole matrix.

## Parallel differential tests (2026-12-12, macOS arm64)

At `f95d13ab` the shell expanded the multiplication primitive into filenames. Each
unknown name ran zero checks and passed. On macOS, sed also stopped at invalid UTF-8
in binary results, so two truncated files could compare equal. With globbing disabled
and the C locale, the serial driver took 51.04 s. Four workers took 13.85 s for the
same 23,062,619 checks, including 169,062 for multiplication. All 99 primitives and
the properties agreed with the corrected baseline in both modes, comparing results
as bytes after ignoring addresses. A final run of the new driver took 47.40 s with
one worker and 14.01 s with four.

Each worker launches separate compiled and C processes for one primitive at a time.
The list ends with the highest arities, so scheduling it backwards starts the largest
argument products early. Reporting still follows the original order.

### Other suites

One local trial per configuration, in seconds, using the same checkout. The serial
runs logged case or command times. Temporary two-way splits kept all tests and waits.

| Suite | Serial | Two groups | Work run alongside the rest |
| --- | ---: | ---: | --- |
| Fault proxy | 37.55 | 18.85 | Alternate cases in separate Python processes, 29 each |
| SMT | 19.70 | 11.15 | The main SMT script alongside type rejection and optimizer tests |
| Tree-sitter | 21.63 | 14.03 | The change map fixture |
| Datalog | 12.94 | 7.24 | The source-deps example |

The longest fault proxy case took 2.37 s. The waits test timing, so cutting them
would weaken coverage. The splits remain experiments pending repeat runs, especially
for timing-sensitive network tests under load.

## Running the four splits in CI (2026-12-12, macOS arm64)

With the same suites as the preceding trial, CI now gives make two jobs for SMT,
Tree-sitter and Datalog. Their serial commands are unchanged. Each suite keeps
one timing and one exit status. Fault proxy alternates cases between two Python
processes. Each process tracks the proxies it starts so one case's cleanup cannot
stop a proxy used by the other group.

All 58 fault proxy cases passed exactly once per run. Three runs alone took
19.84, 19.49 and 19.05 seconds, compared with 37.55 seconds in the serial trial.
Three more took 18.86, 18.15 and 18.94 seconds while running alongside SMT,
Tree-sitter and Datalog respectively. Those suites passed in 11.47, 14.26 and
7.59 seconds. No timeout or assertion changed. An injected failure in one group
let the other finish and gave a nonzero exit status.

## A guide generator in Shen (2026-12-13, Apple M3 Max, macOS arm64)

Try `make guide-native` with a normal source build. It writes `build/guide-native/`.
`make test-guide-native` also runs the standalone parser tests, the existing checks
and Pandoc pipeline, compares the two sites and exercises a small temporary catalog
with both valid and broken inputs. With Chrome and playwright-core as in CI, run
`node tests/guide-layout.cjs build/guide-native` and `node tests/guide-compare.cjs`.

**What has to match.** The published sources before the experiment had 390 headings (levels
one to three), 126 pipe tables, 96 bullet lists and four decimal lists, including
nested and loose items. Other blocks were paragraphs and 287 fences (145 Shen,
99 sh, 19 text, 15 REPL, four JSON, two C, two bash and one unlabelled).
Inlines were text, soft breaks, single-backtick code, star emphasis and strong,
inline links without titles and 43 empty HTML anchors. The other sources checked
by `check-docs` add a raw picture in the repository README. It stays source-only.
Pandoc's GFM reader and HTML writer supply the syntax, escaping, duplicate ids,
sections and depth-two contents. Lua moves the first heading to the template,
colours the slash, builds the rail, redirects local links, marks code and classifies
tables. Python checks sources and the generated sidebar and search targets.

**Implementation.** `lib/markdown.shen` turns lines into blocks and inlines.
The scanner jumps to delimiters with `bytes.find`, slices strings by byte offset
and joins fragments with bounded buffer builders. Indentation, list continuation
and fence state were straightforward to express as recursive functions. A grammar
over byte views would still need that state. No separate HTML library was needed.
`tools/guide.shen` numbers the headings once for the contents, sections, fragment
checks and search. The old term extractor can take a closing backtick as the next
opening one after a short or long token. Keep a scan of the original section text
for those keywords. Use `json` to serialize, `io/file` for file contents and `fs`
for path checks and module discovery. The same template, scripts, assets and CSS
serve both sites.

**Compatibility.** All 66 pages, including six applications, matched on HTML
events, attributes, normalized text and verbatim code, style and script contents.
All 390 search entries matched including keywords. Chrome checked every table
at eight widths from 320 to 1280 pixels. Of these, 82 stack signatures above
descriptions, 30 use headers as labels, and 14 retain ordinary columns including
numeric comparisons. Main-content element rectangles matched at 390 and 1280
pixels. Five pages also matched as full-page screenshots at both widths with
software rendering. One earlier GPU run varied slightly in text rasterization.
Tested offline search and old bookmarks, and simulated a Pages project subpath.

**Boundaries.** This is for trusted project Markdown. The parser header lists
the subset. It rejects some unsupported forms, including block quotes, images,
tilde fences and unsupported table alignment. Others can remain literal. It does
not implement general HTML, Unicode case folding, full delimiter rules, nested
link labels or the whole Pandoc template language. Files and joined strings
are limited to 16 MiB. A pipe even inside a table code span needs escaping in GFM.
An unescaped pipe in the e-graph substitutions row already loses the rest of the
cell in Pandoc. The prototype warns and keeps the same output. A shell comment
in column one stays plain to match the Lua frontier pattern. The independent
Python checks still matter. They scan raw links and inspect the actual HTML,
where the Shen checks mainly inspect the parsed documents and catalog.

**Costs and rollout.** The new sources have 729 lines of Shen plus two small
descriptors. The filter and three Python files have 517 lines, plus Pandoc
itself and the shared template. This buys a reusable parser but makes us
responsible for Markdown edge cases. The executable builds with `--closed`
(567,496 bytes here) and uses the existing filesystem adapter. No new C code
or subprocesses in the generator. The original `make guide` took 4.37 s and
wrote 2,245,800 bytes before adding the parser's catalog entry. In a warm
native run the generator spent 12 ms reading and parsing published pages,
45 ms on checks including the other sources, 13 ms rendering, 8 ms indexing
and 6 ms writing. Filesystem work stood out in a short profile.

The bootstrap host cannot build this module or load its descriptor as a
script. A clean checkout needs the kernel, host, compiler and current runtime.
The parser itself has no dynamic dependency. Generating the site needs a
shared-capable build with file I/O and `make fs`. Linux and Windows were
tested below. Static Linux can consume the same
pre-rendered pages. CI currently downloads a pinned Pandoc for guide-only
and Pages jobs. Replacing it there would add a runtime build or require a
separately pinned tool. Keep `guide`, `check-docs`, Pages and `dist` unchanged.

**End-to-end measurements.** After refreshing the base for the smaller
closed runtime, measured the same sources in a fresh copy with Pandoc 3.12.1
and bootstrap dependencies already on disk. Times include checks and asset
copying. Both targets always rebuild all pages. Used `/usr/bin/time -l` on
each command. RSS is the reported maximum, not the sum of concurrent workers.

| Measurement | `make check-docs guide` | `make guide-native` |
| --- | ---: | ---: |
| Empty build directory, one trial, native build with `-j4` | 4.00 s | 2.01 s |
| Maximum RSS on that build | 122 MiB | 114 MiB |
| Rebuild after a one-page text edit, median of three pairs | 4.16 s | 0.13 s |
| Maximum RSS on the edit trials | 122 MiB | 48 MiB |
| Unchanged rerun | 4.24 s | 0.14 s |
| Output including images | 2,247,363 bytes | 2,240,302 bytes |

Building just the closed executable took 0.12 s. Across five direct invocations
the median was 82 ms with about 4 ms outside the timed stages, including startup
and exit. The cold check stage alone took 226 ms. There is little reason to
maintain an incremental dependency graph at this size. A source archive built
with `make dist` carried the reference guide and rebuilt the identical native
site from its generated files without a bootstrap host.

Use this for local previews. Before switching publication, run both pipelines
in CI on changing docs and
decide how to handle unsupported syntax and pin a generator for docs-only
builds. Keeping Pandoc just for parsing would retain most of the setup cost
and add a second document representation. A single Pandoc process over all
pages would be a useful separate comparison before attributing the gain to
the parser itself.

## Guide generation on Linux and Windows (2026-12-13, Ryzen 5 5600X)

The closed tool now uses the `guide` namespace, imports `markdown` as `md` and
exports only `main`. The symbols in the block and inline trees stay external
so the parser and generator agree on their meaning.

The first comparison against a guide built on macOS found identical pages
and search records but a different order. Make 4.2.1 on Ubuntu listed topics
in directory order and Make 4.4.1 on Windows put bytecode before byte-operations.
Search ties can depend on that order. Sort topics and applications separately
for the native target and its differential test, including the test's Pandoc
run. Standalone `make guide` keeps its original order. Use `make test-guide-native`
to run the pair together. The existing Python checker needs Python 3.9 or
later for its annotations. Used an installed 3.12 on Ubuntu instead of 3.8.

With Pandoc 3.12.1 on each host, all 66 pages and 390 entries matched and
the fixtures passed. All files of the native site were byte-identical across
macOS, Linux and Windows. Headless Chromium on Ubuntu and Edge on Windows
each passed the eight-width overflow check, 132 layout comparisons and ten
screenshots, offline search, bookmark forwarding and project subpath checks.

**Time and memory.** Built from the source distribution with the updated
guide files, on Ubuntu 20.04 x86-64 in Hyper-V and Windows 10 x86-64 with
MSYS2 UCRT64, one host at a time. The clean build includes compiling the
runtime with four jobs from generated sources. The Pandoc build needs no
runtime. Rebuilds are medians of three pairs after editing one page, with
source checks and asset copies. The last row runs the closed tool directly
on the same inputs three times, without Make, directory setup or asset copies.

| Measurement | Linux Pandoc | Linux Shen | Windows Pandoc | Windows Shen |
| --- | ---: | ---: | ---: | ---: |
| Clean build, seconds | 3.82 | 3.56 | 7.33 | 7.20 |
| Rebuild, seconds | 3.52 | 0.10 | 7.31 | 0.67 |
| Peak process memory on clean build, MiB | 133 | 163 | 50 | 319 |
| Peak process memory on rebuild, MiB | 133 | 50 | 50 | 137 |
| Generator alone, seconds | | 0.09 | | 0.21 |

Linux numbers are peak RSS from GNU time. Windows numbers are peak committed
memory of one process from a Windows job object around Make, a different
measure. On Windows the generator commits more memory than the reference
pipeline. Its own peak working set from GetProcessMemoryInfo was 50 MiB,
close to the 51 MiB peak RSS of the Linux generator. Much of the Windows
rebuild time is outside the generator.

**Heap sizing.** Alternating initial semispaces of 32, 16 and 8 MiB for
three rounds gave median Windows working sets of 50, 49 and 52 MiB.
Linux RSS was 51, 49 and 52 MiB. The smaller initial sizes offered little
and did not improve median time. Keep the runtime defaults.

## Markdown combinations beyond the guide (2026-12-13)

The first generated page differed from Pandoc 3.12.1 in 83 of 264 sections
on the M3 Max, even though the published pages matched. A closing bracket
in code could end a link label and stars in code could end emphasis. A
blank line in a fenced example made every item in a tight list a paragraph.
A link in a table lost the table's rule for keeping a type arrow together.

Look past code, escapes and link destinations when matching delimiters.
Count parentheses in destinations. Track fences while stripping list
indentation. Normalize padding in code spans and optional closing hashes
in headings. Keep the table context when rendering links.

`make test-guide-native` now compares 274 generated sections in one more
page, using the same Pandoc executable, template and Lua filter. Compare
spaces in inline code exactly. Also check refusals separately, including
unsafe URLs, incomplete tables and unsupported syntax. All 274 examples,
66 published pages and 390 search entries matched on macOS arm64 and on
Linux and Windows x86-64. The macOS browser checks passed again.

Separately, a bounded parser run on macOS with 10,000 seeded mutations of
eight snippets returned trees for 5,897 and Markdown errors for 4,103.
This checked for crashes and unexpected errors, not semantic agreement.
The star matcher handles an inner span of the other width. Arbitrary
delimiter nesting, Unicode flanking rules and full GFM remain outside
the subset.

## Simplifying the native guide generator (2026-12-13, Apple M3 Max, macOS arm64)

Register headings and anchors while reading each source. Check topic
aliases while building the sidebar. Share the text outside fences between
validation and search, and use byte spans for trimming and keyword scans.
The Markdown module and tool together went from 817 to 787 lines.

Keep raw backtick matching for compatibility. After a one-byte span the
Python pattern can pair the closing backtick with the next opening one.
Taking only parsed code spans changed keywords in 71 of 390 entries.

Compared with the version after the Markdown combination tests, median
wall time for the built tool fell from 80.4 to 76.5 ms over nine
interleaved pairs after one warm-up each. This includes checking the
sources and writing the pages. Median indexing fell from 7.1 to 2.3 ms,
including the benefit of reusing text prepared during checks. Rendering
rose from 12.1 to 14.0 ms. The native output matched the previous
version byte for byte across the full guide.

## Guide evaluation and migration plan (2026-12-13)

**Decision.** Keep Pandoc for publication and source archives. Use the
closed Shen generator for local previews and as a candidate tested against
that pipeline. The rebuild advantage is useful when editing. A fresh
Pages job would also have to build Shen/JIT and its filesystem adapter
or obtain a trusted matching binary. The bootstrap host alone cannot
build this tool. Neither release consumers nor authors need a new format.

**Compatibility.** On this revision all 66 pages, 390 search entries and
274 generated cases agreed on macOS arm64 and Linux and Windows x86-64.
For the last two, compare the native results with the Pandoc site shipped
in the test archive and the case page generated on macOS from the same
fixture catalog. Chrome on macOS checked 126 tables at eight widths,
132 layouts, ten screenshots, offline search, bookmarks and a Pages
subpath. The two sites including assets were 2,248,213 bytes from
Pandoc and 2,241,152 bytes from Shen.

The corpus does not establish equivalence for future edits. In a separate
one-paragraph trial for each construct, the following inputs were accepted
with different results. A plain paragraph matched. Block quotes, images
and strikethrough stopped generation with an error.

| Source | Pandoc | Native |
| --- | --- | --- |
| `_word_` | Emphasis | Literal underscores |
| `A &amp; B` | One ampersand | Visible entity spelling |
| `www.example.org` | Clickable link | Plain text |
| Two spaces before a newline | Hard line break | Space |
| `## Árbol` | Fragment `#árbol` | Fragment `#Árbol` |

**Cost of ownership.** The parser and generator now occupy 323 and 464
lines, against 517 lines of Lua and Python plus Pandoc. The native tool
adds no renderer dependency, but its maintainers own delimiter rules,
escaping, heading and URL handling, template interpretation and the
search indexer's unusual backtick pairing. Keep the Markdown module
independent of the guide. Its block and inline trees are useful for
bounded, trusted input. Before offering it as a wider library, narrow
its exported byte helpers and separate parse errors from presentation.
The current checks inspect the parsed documents. The independent raw
source and generated HTML checks can still catch errors shared by the
parser, renderer and indexer.

**Migration sequence.**

1. Keep `make guide-native` optional. On changes to the guide, template,
   parser or renderer, run `make test-guide-native` and both browser
   comparisons alongside the publishing build. Start in a job that
   already builds the runtime. Keep guide-only jobs lightweight.
2. Add each observed difference to the differential cases. Match it or
   report the unsupported input with its source location. Check the final
   HTML for duplicate IDs, broken links, sidebar coverage and unresolved
   search targets independently of the generator. Keep Python checks
   until equivalent coverage is demonstrated with deliberately broken
   output.
3. After a release cycle of agreement on real edits, test a clean Pages
   build and an unpacked source distribution with a pinned generator or a
   reproducible source build. Verify that static builds still consume the
   pre-rendered guide. Switch publication and archive production separately
   only after those checks pass. Retain the Pandoc build as the rollback
   path until both have shipped successfully.

If maintaining the syntax subset becomes the main cost, keep Pandoc's
GFM reader and try its JSON tree as input to the Shen renderer. That
would retain a Pandoc dependency, require a tree adapter and still need
source text for exact search compatibility. This option has not been
benchmarked. It offers little immediate benefit over the working filter.

## Two independent hosts for the same compiler (2026-12-22)

The previous checkout seed could lower stage 0 but lacked the module loader
used by the Shen/0 compiler. Shen/JIT 0.21 runs both. For recovery without
any Shen/JIT executable, Shen/Scheme 0.54 runs the sources of shen-compose
0.3.0 and the same compiler. Its adapter loads the pinned namespace extension
under the lowerer's private name and uses Chez bytevectors for output.
Chez promotes overflowing arithmetic to bignums, so the proof checker needs
explicit signed fixnum checks. The compiler normalizes polyadic source forms
itself to avoid differences between host kernels.

On macOS ARM64, Windows x86-64 and both Linux profiles on ARM64 and
x86-64, three generations from the binary seed and two from Shen/Scheme
agreed on all 81 files per target. Each generation started from source
and built its own overrides, stage 0, runtime, image and runner delta.
The Ubuntu 20.04 x86-64 machine needed a newer glibc loader and libraries
for the Scheme host. The resulting launchers ran on the system libraries.

## Keeping a C comparison build (2026-12-22)

The C reference, SLJIT, xxHash headers and C harnesses moved together
under `legacy/`. Its targets write to `build/legacy/`. Only explicit
comparison and recovery targets read its rules. Source releases include
the checked stage 0 files and use a pinned compiler host. The public
adapter root checker starts from the allocating operations in
`include/shen.h` so it also runs without the C collector.

The baseline was the pre-move checkout tagged locally as
`legacy-runtime-base`. The release launcher stayed byte-identical
on Apple silicon, Linux ARM64, Ryzen x86-64 and Windows x86-64, including
both static Linux builds. The Scheme, previous release and C reference
builds also agreed. The independent check matched 81 files in each of
five generations per target.

On macOS the three-way differential test ran 23,062,631 checks.
Invalid Prolog inputs exposed 563 differences in diagnostic text
already present in the original executables. The runtimes check counts
and vector slots in different orders. Keep the exact pairs of messages
and their counts alongside the reference so an unexpected change fails.

## Recovering the compiler from Scheme sources (2026-12-22)

The published Shen/Scheme sources include readable Scheme translations
of the kernel. Chez can compile the distribution's runtime and driver
together. Calling the installed Scheme entry point with the script's
arguments replaces the C launcher and avoids a dependency on an earlier
Shen binary. This still trusts the distributed translations and Chez's
own boot files. The separate kit keeps those inputs distinct from the
ordinary source archive's precomputed stage 0.

On macOS ARM64 with Chez 10.4.1 the offline build reproduced the pinned
release host's complete launcher byte for byte. The same test first
removed and then corrupted a cached archive. Both failed before compiling
the host. Cross builds stop at unsigned code so the host never needs to
execute a foreign binary.

## Separating recovery from regular CI (2026-12-22)

The initial kit check built Chez five times on each code push. Regular
checks use the pinned Shen/Scheme binary. Nightly, manual and release
runs exercise the kit with prebuilt Chez on all six profiles. Debian's
ARM64 package requires a newer glibc than the release baseline, so the
Linux checks unpack the actual release launchers on Debian trixie.
The packed bytes cover the runtime, image and closed runner delta.

On macOS ARM64 the regular bootstrap comparison still matched 81 files
in each of five generations. The Homebrew bottle reproduced the launcher
and its components. Debian's Chez package reproduced the Linux ARM64
launcher built with the pinned Shen/JIT release.

## A host-owned Shen/JIT session (2026-12-22)

The launcher scopes its mappings to one run. An embedding host returns
between calls, so the library owns the same storage reservations explicitly
from open to close. It restores a snapshot after the writable globals and
enters through the existing callback ABI. On macOS ARM64 the C consumer
made 100,000 calls to an increment function at about 50 ns per call.
Opening, evaluating a sum and closing took about 6 ms per iteration.
Separate concurrent sessions would require changes to global platform
state and callback ownership. Version 1 confines use to one owner.

## Closed programs as shared libraries (2026-12-22)

A terminal save with multiple retained functions feeds the ordinary
closed runner. The library writer copies only the trailing image and
emits named integer wrappers. No process startup, compiler entry or
general embedding table is exported. The macOS ARM64 four-function
example measured 262,880 unsigned bytes against 1,655,136 for the full
embedding library. The example exercised 40 independent sessions and
100,000 calls. It checks arguments and results at the host boundary.

## Stack bounds and names for embedded libraries (2026-12-23)

An embedded session estimated its stack as the launcher does: the stack
limit of the process, below the point where the host opened it. Recursion
between C and Shen then ran off the end of a 1 MiB thread, or of the main
stack when the host had used 6 of its 8 MiB, and killed the process on
macOS and Linux ARM64. Opening now asks the system for the thread's bounds
(`pthread_getattr_np`, `pthread_get_stackaddr_np` or
`GetCurrentThreadStackLimits`). Measuring on each entry was not needed,
since one thread owns a session. A host that opens on a fiber, whose stack
the thread's bounds do not cover on either side, keeps the estimate.

Closed libraries refused every C call, while the same program saved as an
executable could make it. They now allow what the program declares. Both
kinds of library look for adapters beside their own file, found from the
address of one of their functions, as the launcher looks beside itself.

Fixed entry names kept two closed libraries out of one process, as the
second reached the first one's session. The library's name now prefixes
every entry point, and the header compiles as C++.

## Trusting the bundled image at startup (2026-12-23)

Shen/0 started in 7.25 ms against 4.45 ms for C (median of 201 runs of
`eval -e '(+ 1 2)'`, M3 Max, macOS ARM64). Compiling and running took the
same time in both. The difference was in loading the image. Decoding all
its bytecode to check it took about 1.4 ms and checking each object field
about 0.5 ms. The C loader does neither. The launcher, closed programs and
embedded libraries now skip both for the image they carry, and startup
takes 5.49 ms. Images from outside are still checked.

`runtime.open` also filled 512 KiB of stack, although fresh pages already
hold fixnum zero and growing the stack relies on that. Opening no longer
fills it.

Also tried on top, each worth 0.15 ms or less: skipping the object index
and the cell checks, a checksum computed at build time, and building the
foreign-call bridge on first use. A faster loop for the bytecode check
saved 0.25 ms. Merging the small tables into one mapping and caching
`getenv` were not built, as 20 mapping cycles take 0.05 ms in C and 26
symbol lookups 0.02 ms. About 1 ms over C is left, unexplained.

## Retranslating code only under Rosetta (2026-12-23)

Rosetta can keep running its translation of code that was changed through
the writable alias. The Linux x86-64 runtime worked around that by giving
the executable alias write access and taking it away again on each change,
on every processor. The Datalog tests made 36,209 `mprotect` calls this
way, against 120 for C. In CI that benchmark took 1.058 times as long as C,
over its limit of 1.05.

The runtime now runs a two-instruction function at startup, changes it
through the alias and runs it again. Only a stale answer turns the
workaround on. On the Ryzen 5 5600X (Ubuntu 20.04 VM, C built with gcc 13,
eight rotations) Datalog went from 1.010 to 0.992 of C with 517 calls,
and startup did not change. Without the workaround the tests failed in all
of six runs under Rosetta. With the check they passed in all six.

The C build matters as much: with gcc 9 the ratio before this change was
0.985, with gcc 13 1.013.

**Rejected: filling code mappings with `MAP_POPULATE`.** Each page of code
faults once per alias, about 30,000 extra faults here. Filling them took
Datalog to 0.979 of C, but startup from 4.8 to 6.4 ms on the Ryzen, and
from 4.6 to 7.7 ms with twice the memory on Linux ARM64.

## Stage 1 against C (2026-12-23)

In CI, compiling the x86-64 runtime took Shen/0 1.107 times as long as C,
over the limit of 1.10. The same work took 1.023 times on a quiet Ryzen 5
5600X (Ubuntu 24.04 container, gcc 13) and 1.049 on an M3 Max. Collections,
code objects and huge pages match C's. On the Ryzen, sampled time in
compiled code was 865 ms against 887, and in the runtime's own functions
327 against 248.

- **Nested equality.** `data.more` made four calls to save one pair of
  tails, 1.2 million times. It now stores them directly while there is
  room, as `install.emit` does its words. This saves 1.2% of all
  instructions on Linux ARM64.
- **Code placement.** Every slab of compiled code started at the same
  offset in its page, and strides from 512 bytes were multiples of 128, so
  blocks shared few sets of the instruction cache. Slabs now start at
  different lines and those strides have an odd number of lines. In
  Cachegrind, with 32 KB and eight ways, misses fell from 44.3 to 40.5
  million, against 34.7 for C. Where the rest fall is not known. With two
  mappings for each slab, as on Linux, slabs start at 32 of the 64 lines.
  Using all 64 was no better: 41.4 million against 41.2 in a later run.

Neither shows in wall time on Linux ARM64 on the M3 Max, whose instruction
cache is larger: 1.046 after, 1.043 before. The Ryzen was too busy to time.

## Floats to text and back (2026-12-24)

`(str 3.14159)` took 63 µs and `(str 0.002618000000000009)` 113 µs, against
0.27 and 0.45 µs in 0.21, on the M3 Max. It had been so since the first
Shen/0 launcher. No gate timed it. It was about 13% of the kernel suite,
which prints a run time for each test.

The conversion is exact, over 256 words in base 10^9. It doubled or halved
all of them one bit at a time, read the text back up to three times to find
the shortest of 15, 16 and 17 digits, and mapped memory for each step.
It now moves 26 to 32 bits a pass over the words in use, and works in an
area of the VM's own. These take 0.35 and 1.1 µs. The kernel suite went
from 1.36 to 1.21 times 0.21's time and the contract examples from 1.44
to 1.16.

`tests/shen0/runtime/floats.py` compares both directions with Python's exact
conversions, over random bits, subnormals, powers of two and ten, points
halfway between floats and numerals of 1,200 digits. A longer run took
446,147 numerals. macOS and Linux on both processors gave the same text.

## Loading and startup against 0.21 (2026-12-24, Apple M3 Max)

With floats fixed, Shen/0 still took 1.19 to 1.22 times 0.21's CPU time to
load `datalog`, `http` or `smt`, 1.07 to 1.14 on THORN and 1.36 to start. A
library preloaded into each process sampled its main thread every 50 µs from
the first instruction. Times below are CPU medians as ratios to 0.21, each
change alone against the same base.

**Register saves inline.** A function with fewer than ten static callers
called a shared routine to save its registers, on every entry. The routine
was 5% of THORN's profile, under a name that hid what it was. Every function
now saves its own, and restores stay shared. Loading `datalog` went from 1.21
to 1.15 and `smt` from 1.22 to 1.16, and startup from 1.36 to 1.31, for 10 KB
more code in the runtime. Restoring inline too added another 13 KB and loaded
no faster.

**Relocating the bundled image in one loop.** Trusted images already skipped
the checks, but each word still went through the code that makes them, and
the loader still built the index of objects that only they read. They now
have a loop of their own, with the three bases in registers and no branch on
the tag. Startup went from 1.36 to 1.25 alone. This answers most of the
millisecond left unexplained in "Trusting the bundled image at startup". The
rest is thin: about 0.35 ms more in the image, 0.15 ms in compiling, and
small runtime functions. `value.pointer?` itself without branches gained
nothing measurable over this, and hid from `make check-values` that a word
which fails the test holds no value.

Skipping the unmapping of the heap at exit saved 0.1 ms of CPU at startup and
0.6 to 1.3 ms after a load, but no wall time, as the kernel then does the same work.
Skipping `runtime.close` as well would also have stopped the destructors of
loaded C libraries on Linux, where the launcher leaves through `exit_group`.

**Captures counted in one pass.** The loader read a function's instructions
again for each nested closure, to find how many captures it can rely on. It
now reads them once. THORN takes 0 to 2% less, and library loads the same.

With all three, loading takes 1.15 to 1.16 times 0.21's time, startup 1.22,
THORN 1.06 to 1.10, the kernel suite 1.16 and the contract examples 1.08 to
1.13. In samples of a `datalog` load, 14 ms over 0.21's 88:

| Part | 0.21 | Shen/0 |
| --- | ---: | ---: |
| Compiled Shen | 53.2 | 57.3 |
| Compiling to machine code | 12.2 | 15.1 |
| Equality and shared stubs | 6.9 | 6.3 |
| Primitives, symbols and values | 4.3 | 12.1 |
| Installing code | 2.0 | 3.1 |
| Dictionaries | 2.6 | 1.5 |
| Collecting | 2.8 | 2.9 |
| Kernel and C library | 4.0 | 3.3 |
| Image | 0.2 | 0.6 |

What is left has no single cause. Interning symbols takes 2.5 ms, and outside
the compiler no other runtime function reaches 0.6. The runtime makes many
small calls that a C compiler inlines, each with its frame. Allowing larger
leaves without a frame, and decoding with the opcode already read, did not
measurably help. No change
after the merge caused this: every version since 20 December was slower than
0.21 here, and later ones less so.

## Machine code against 0.21 (2026-12-24, Apple M3 Max)

Loading `datalog`, `http` and `smt` compiled the same 2,536 functions as 0.21
into 3% more ARM64 instructions, 696 thousand against 676. Disassembling all of
them in both runtimes and counting by kind showed two causes, and a third in
tuple patterns.

- Every `simple-error` held the whole search for a handler, some 60
  instructions, at 273 sites. So did each failing `value` and each `cond` with
  no true clause, in a shorter form, at 506 sites. They now go through stubs
  shared with failed bounds checks. Raising is as fast as before.
- Masks with the sign bit and the lowest ones, which check a vector's type and
  length at once, took three instructions to build. ARM64 encodes them in one.
- A tag test, as `tuple?` in a pattern, copied its operand and checked the
  type and the length apart. It now makes the check that fixed reads make.

The same load now makes 666 thousand instructions. Matching a tuple of twelve
went from 1.12 to 0.94 times 0.21's time. Medians of 12 loads, as CPU time
against 0.21:

| | Before | After |
| --- | ---: | ---: |
| Startup | 1.24 | 1.21 |
| `datalog` | 1.14 | 1.13 |
| `http` | 1.15 | 1.13 |
| `smt` | 1.14 | 1.14 |

In samples of a `datalog` load, compiled Shen now takes 61.1 ms against 62.0.
What is left is in the runtime: 1.8 ms more in compiling, 1.3 in installing
code, 0.9 in collecting, and most of the rest in primitives and symbols, where
only looking a symbol up in its table reaches 1.7 ms, with the same algorithm
as C's.

Matching strings with `@s` stays at 1.06. Its test for an empty string becomes
a boolean that is then tested, in both runtimes, since the lowerer does not
thread a jump through a constant. That was left, as only these patterns do it.

## Dividing fixnums (2026-12-24, Apple M3 Max)

The kernel suite took 173 ms against 0.21's 151, and compiled Shen in it took
the same time in both. The largest part of the rest was one test:
`(prime*? 1000003)` divides half a million times, always two fixnums. Both
runtimes left that case to the primitive, but the call took 19 ns here and 6
in 0.21. Where neither operand is negative nor the divisor zero, compiled code
now tries an integer division, whose quotient is the result if nothing
remains, and otherwise divides as floats in the code already there. A division
takes 2 to 3 ns and the suite 164 ms, 1.09 times 0.21's.

In samples, what is left of the suite's difference is 3 ms in compiling, 3 in
installing code, and the rest mostly in primitives called through the
dispatcher and in looking symbols up.

## Relocating the bundled image without branches (2026-12-24, Apple M3 Max)

Startup still took about 0.6 ms more than 0.21's, nearly all of it in decoding
the bundled image. Medians of 80 runs with the clock read between steps, in µs:

| Step | 0.21 | Before | After |
| --- | ---: | ---: | ---: |
| Symbols and their index | 41 | 82 | 82 |
| Root tables | 31 | 191 | 39 |
| Relocating objects | 148 | 405 | 286 |
| Checking constant slots | none | 126 | 21 |
| Finding free slots | 15 | 37 | 37 |
| All, with the time between steps | 234 | 844 | 466 |

- Each word was tested for a pointer and then for its area. Relocating a run
  of pairs in one loop, without a call for each, gained nothing. Adding a base
  taken from a table of four, zero for what is no pointer, did, so the cost was
  probably in mispredicted branches. The loop runs on to the next header, as
  pairs need nothing else.
- Root tables now have a loop of their own for a trusted image, with the same
  table: the top two bits of a packed word are its index.
- The check of the constant slots also marks those that later sweeps can skip.
  A trusted image now gets the marks alone.

Startup takes 1.50 ms of user time against 1.86 before and 1.42 in 0.21, and
3.06 ms of wall time against 3.41 and 2.81 (150 runs). Images from outside are
checked as before.

## Taking and interning names in the reader (2026-12-24, Apple M3 Max)

Samples of a `datalog` load put compiled code, equality and compiling level
with 0.21. What is left is in calls to the runtime, timed one by one:

| | 0.21 | Before | After | Calls in the load |
| --- | ---: | ---: | ---: | ---: |
| `intern` of a private name | 20 ns | 50 ns | 51 ns | 47,209 of any name |
| `bytes->string`, 16 bytes | 9.5 ns | 37 ns | 15 ns | 33,322 |
| Installing a small function | 0.74 µs | 1.4 µs | 1.4 µs | 983 of any size |

- The reader takes each name from its source with `bytes->string`, which went
  through some 17 small functions. A piece of up to 255 bytes of a string or a
  byte object is now copied by words in one of them. Going through the general
  checks and allocator instead took 26 ns.
- Compiled code looks for a name in a small table of symbols before it calls
  `intern`, but only isolates filled it, so elsewhere it always missed. Now
  every VM keeps the published symbols that it interns there.

Wall time against 0.21, medians of 26 alternating loads, before the changes to
the image above, with them, and with both:

| | Before | Image | Both |
| --- | ---: | ---: | ---: |
| `datalog` | 1.046 | 1.041 | 1.026 |
| `http` | 1.027 | 1.023 | 1.018 |
| `smt` | 1.019 | 1.020 | 1.005 |

Tried, and left out:

- Keeping private symbols in the table too, emptied when a collection sweeps
  them: 0.1 to 0.5 ms less in a load, but 70 ns against 50 for `intern` over
  2,000 names in turn.
- Finding the next instruction without a branch in `decode.next`, the busiest
  runtime function of the load, and larger budgets for inlining helpers with
  many callers in the Shen/0 compiler: no consistent gain.
- Not unmapping memory at exit: 0.95 ms less CPU in a load, 0.2 ms of wall
  time.

Installing a function reads its code in several passes, which the next entry
changes.

## Installing functions in fewer passes (2026-12-24, Apple M3 Max)

Installing 395 functions of the kernel under new names took 4.2 µs for each,
against 2.5 in 0.21. A `datalog` load installs 983.

- The check of labels and jumps read all the code four times. The encoder now
  links the words that hold label numbers, through their unused high halves,
  and the check follows the links. Code with handlers still needs two passes
  over all of it. The old and the new check gave the same answers on
  1,050,000 mutated functions, of which 31% passed. Breaking each of the
  check's ten rules in turn showed that no test covered labels, loops and the
  end of the code, so `invalid_code.py` in the runtime's tests now does.
- Copying an object to the program space tested each word for being a value.
  It now copies the object whole and then translates only its value fields.
  Planning the copy also no longer checks two limits that other code checks.

Medians per function, from 6 alternating runs of 10 rounds:

| | 0.21 | Before | After |
| --- | ---: | ---: | ---: |
| Building the code object | 2.07 µs | 3.16 µs | 2.08 µs |
| Publishing it | 0.45 µs | 1.04 µs | 0.71 µs |

Wall time of loads against 0.21, medians of 30 alternating runs:

| | Before | After |
| --- | ---: | ---: |
| `datalog` | 1.038 | 1.026 |
| `http` | 1.021 | 1.003 |
| `smt` | 1.006 | 0.992 |
| `regex` | 1.033 | 1.019 |

Startup did not change. Testing for a permanent object before looking up its
copy gained nothing, nor did leaving out the lookup of the source file that a
definition comes from.

## Equal-sized Linux ARM64 builders and runners (2026-12-25)

Cross-building the contracts branch on the M3 Max, the dynamic runner
had 262,996 bytes of code and the builder 318,232. Both fit before the
same 64 KiB boundary, so each file occupied 458,820 bytes. The static
pair also tied at 393,316 bytes. The release packer rejected both pairs
before trying to encode them.

Allow equal file sizes in the packers and readers. Keep the bound on
the runner, require the records to be smaller than the runner and
verify the reconstructed bytes against the checksum.

## The REPL and GC stress in an embedded runtime (2026-12-25)

`(shen.repl)` never returned at the end of input: exit raises there, and
the REPL's own handler caught it and asked again. Mark the REPL's own
exit in the global it already sets for each input, and raise from the
handler, which runs outside the trap.

`SHEN_JIT_GC_STRESS` was read by the launcher alone, so the check that
`shen.h` recommends found nothing in a host. Read only that variable when
opening. The heap settings stay the host's, as it chose the reservation.

## Joining long strings (2026-12-25, Apple M3 Max, macOS arm64)

`cn` copied eight bytes at a time in code repeated at each use. Results
of more than eight bytes now go to a shared stub that copies 16 at a
time. Joining 192 and 192 bytes takes 55 cycles, against 118 before and
42 in 0.21, and 3 KB with 3 KB 672, against 972 and 671. Short joins
take the same as before.

The first version had three mistakes that plain timings missed. GC stress
found the first, the KL cases on x86-64 the second and reading the
disassembly the third:

- `append`'s stub falls through to the helper's when the heap is full,
  so nothing can go between them.
- R5 can hold a loop's variable, a tagged one on x86-64 or a raw word.
- Vector operations number registers from 0, and `arithmetic.f0` is not
  a register's number but an operand of the float ones. Taken as one, it
  is where the first raw float lives.

`tests/typed/float-registers.shen` now joins strings with a raw word and
a raw float live, and fails with the third. `hm-join` in the KL cases
keeps a tagged loop variable across a join.

## Shorter calls to primitives (2026-12-25, Apple M3 Max, macOS arm64)

A primitive that compiled code does not handle inline took about twice
as many instructions to reach as in 0.21. String, vector and byte
primitives went through a second and third chain of tests after the jump
table: the table now names their functions. Names and message templates
compare bytes by address rather than through checked slices, integers
are written without dividing twice for a digit, and `get-time` tests
for `unix` first.

| Instructions for | 0.21 | Before | After |
| --- | --- | --- | --- |
| `(n->string 97)` | 110 | 223 | 188 |
| `(str 1234567)` | 285 | 648 | 562 |
| `(get-time unix)` | 256 | 561 | 499 |
| `(hd 3)`, caught and its text taken | 953 | 2,244 | 2,119 |

In cycles the first three went from 2.9, 2.7 and 1.9 times 0.21's to 2.6,
2.2 and 1.9. Whole programs do not show it: the kernel suite, THORN and
loading libraries stay between 0.96 and 1.08 times 0.21's cycles, as
before, with up to 1% fewer instructions.

Tried and left out:

- Joining an offset over 128 bytes with the load after it, in the Shen/0
  compiler: 0.4% fewer instructions in the runtime, and no time.
- A shorter path for small allocations in `heap.alloc`: under 2% of the
  instructions of `str`.

Looked at and not tried:

- `intern` of a name made at run time, 4.2 times 0.21's cycles, would need
  the name cache to hold private names and forget them when a collection
  frees them. That did not speed up loading before.
- Comparing nested lists, 1.7 times. The machine code already handles flat
  ones, and walking nested ones takes about 3.5% of loading Datalog.
- 35% of the runtime's instructions move one register to another. Fewer
  need another register allocator.

## Products and branches in Shen/0 (2026-12-25, Apple M3 Max, macOS arm64)

The high half of a word product took four multiplies and the carries
between them. `usize.mul-high` uses `umulh` on ARM64 and the high result
of `mul` on x86-64. On x86-64 that result overwrites rdx, so a leaf
using it cannot assume that its incoming arguments survive.

On ARM64 both multiplies now read and write their allocated registers.

For the product of a word's low half and a word's high half, ARM64 now
shifts the second word and uses UMULL, which reads the low 32 bits of
both registers. That saved 9% at 8 KiB in a scalar XXH3 loop. Fusing
the add as well with UMADDL retired fewer instructions but cost 33%,
so the add stays separate.

Expand a leaf predicate before choosing its branch. A comparison can
then jump directly, even under negation. The
ARM64 builder has 435 `cset` instructions against 545 and 17,010 register
copies in 79,174 instructions against 17,051 in 79,407. The 35% counted above
included other uses of `mov`.

Tried three more volatile ARM64 registers and, separately, binding
computed arguments at every small scalar leaf that could not take
them by substitution. Neither consistently reduced the time to load
libraries. Left both out.

Loading Datalog, Git, SMT and HTTP and loading and running the Markdown
and JSON parsers took within 2% of the previous build's cycles and
within 3% of 0.21's.

Over nine alternating rounds of the independent workloads, median
wall time was 156 ms for the kernel suite (159 before and in 0.21).
The four THORN problems still took 1.03 to 1.05 times 0.21's time,
within 2% of the previous build. No general speedup showed up.

## Hashing strings (2026-12-25)

`shen-jit.hash` of a string took up to 35 times 0.21's cycles. The
Shen/0 XXH3 built a checked slice for each lane of a stripe and kept its
eight accumulators in memory. It now works over addresses. The hashes
are the same, checked against the C implementation at all eight
alignments.

- Through 16 bytes it reads the first and last words that fit.
- For 17 to 128 bytes, mixing both ends in the loop and naming the next
  pointers separately lets Shen/0 keep the arguments in registers on
  arm64. For 129 to 240 bytes both passes use the same loop, with the end
  address computed once.
- Beyond 240 bytes it takes each pair of accumulators through the whole
  input in registers, two stripes per turn, reusing the key word they
  share. One branch per 1,024-byte block scrambles. At the end the first
  half of the loop runs once more at the last 64 bytes, which also
  handles an overlapping last stripe.
- The fold takes three instructions in the caller, `umulh`, `mul` and
  `eor`. Both words must be bound before the call so that the inliner can
  reuse them.

For a positive fixnum bound the JIT reads a symbol's stored hash or
calls `dict.word` directly for any other key. That routine cannot
allocate or raise, so it needs no primitive frame. Both paths reduce
the unsigned word by the bound and map a zero remainder to one.
Invalid bounds still go through the primitive for the error.

Cycles for one hash on the Apple M3 Max (macOS arm64), without startup,
the best of seven rounds.

| Bytes | 0.21 | Before | After |
| ---: | ---: | ---: | ---: |
| 4 | 36 | 51 | 18 |
| 12 | 24 | 81 | 28 |
| 17 | 24 | 116 | 35 |
| 64 | 28 | 178 | 37 |
| 100 | 43 | 288 | 46 |
| 200 | 56 | 358 | 69 |
| 241 | 75 | 990 | 130 |
| 768 | 87 | 2,440 | 208 |
| 3,072 | 276 | 9,182 | 599 |
| 8,192 | 703 | 24,299 | 1,528 |

On a Ryzen 5 5600X (Linux x86-64 under Hyper-V, pinned to one virtual
CPU) three million hashes, including startup, take 34 ms for 12 bytes in
both, 65 ms for 100 bytes against 43 in 0.21 and 101 ms for 200 bytes
against 53. Hashing the 1,346 paths of this repository 1,000 times takes
76 million cycles on the Mac against 100 in 0.21, and 25 ms on Linux
against 22.

Loading Datalog and Git and running the JSON and Markdown parsers
changed by at most 2% on both machines, and so did the kernel suite and
THORN.

Tried and left out:

- One stripe per turn: about 10% slower at 3 KiB on both machines, and
  20% at 8 KiB on the Mac with the ending above.
- Setting up the four lane pairs and mixing the last stripe in calls
  outside the loop: 35% slower at 241 bytes on the Mac than one stripe
  per turn had been, also with the code shifted.
- A byte swap instruction: 23 fewer instructions for 9 to 16 bytes, but
  only 1 to 2% of the time on the Mac and 3% on Linux.

### Vector code beyond 240 bytes

The scalar loop makes four passes over the input. Shen/0 now has one
operation in its unsafe VM memory service for accumulating a run of
XXH3 stripes. It visits all eight words of each stripe together and
keeps the accumulators in four vector registers. The runtime still
chooses the windows, scrambles each complete block, handles the
overlapping final stripe and reduces the result. It uses 64 bytes of
stack storage. The two machines need no feature probe.

On x86-64, SSE2 takes two lanes at a time. Two shuffles exchange
neighbors and put the high halves where PMULUDQ can multiply them. The
loop fits in the six XMM registers that both calling conventions let it
overwrite. On arm64, NEON takes four lanes at a time. Two unzip
instructions gather their low and high halves for widening
multiply-adds. Splitting the multiply from the add in this loop cost
about 7% at 8 KiB. Summing the original words separately lets us
exchange neighbors just once after the loop, which saved another 12% at
8 KiB on the Mac.

Each cell gives 0.21, the scalar loop and this. The Mac column is
cycles for one hash, as above. The Linux column is a whole process in
milliseconds, the median of twelve rounds: 600,000 hashes through 768
bytes, 200,000 through 8 KiB and 12,288 at 64 KiB.

| Bytes | Mac (cycles) | Linux (ms) |
| ---: | ---: | ---: |
| 241 | 75 / 130 / 89 | 23.5 / 33.8 / 24.6 |
| 768 | 87 / 208 / 117 | 35.2 / 58.8 / 32.3 |
| 3,072 | 276 / 599 / 308 | 36.3 / 63.8 / 30.2 |
| 8,192 | 703 / 1,528 / 748 | 80.6 / 151.9 / 63.9 |
| 65,536 | 5,485 / 11,168 / 5,464 | 42.5 / 77.2 / 33.5 |

0.21 had vector code here too. The Mac still takes 12 to 34% more cycles
than it from 241 bytes to 3 KiB and is level at 64 KiB. Linux is ahead
from 512 bytes. No whole program measured gains: loading Datalog and Git
and running the JSON and Markdown parsers stayed within 1% of the scalar
loop on both machines.

## Primitive callbacks and byte strings (2026-12-25, Apple M3 Max, macOS arm64)

The JIT calls Shen/0 through a C entry. On ARM64 the wrapper saves
the first argument beside the link register. System V x86-64 pushes
the first argument to align the stack after the return address. Both
already have a 16-byte slot for the first argument. Use it when there
are two or more arguments. Even a tail call that changes that argument
writes only the low word. The Windows wrapper has its own layout.

Dispatch in the primitive callback itself. Record the frame before
the occasional call to raise the stack high-water mark, so the frame
indices need no saves across that call. The jump table goes straight
to the I/O handlers. For a private symbol, skip computing a slot in
the cache of published names. For a published symbol use its own
name after interning, which may have collected the input string.

For a byte, compile `n->string` to the same cache lookup as `pos`.
One mask checks the tag and range together. A cold cache, other Unicode
scalars and errors still take the ordinary path.

Median millions of cycles for a whole process, including startup,
over 12 runs rotating all six orders. Before includes the work on
word products and branches above, and both builds predate most of the
hashing work. The first row cycles through all 256 bytes. The write and
copy rows send their output to `/dev/null`. The last three rows use the
kernel's standard library.

| Work | 0.21 | Before | After |
| --- | ---: | ---: | ---: |
| Five million `n->string` calls | 102 | 216 | 38 |
| Two million `write-byte` calls | 151 | 212 | 187 |
| One million `get-time unix` calls | 85 | 139 | 135 |
| One million `str` calls on integers | 71 | 122 | 120 |
| One million `intern` calls on one private name | 94 | 153 | 145 |
| Catch `(hd 3)` and take its text 200,000 times | 55 | 92 | 88 |
| `file.read&write` on the 431,476 bytes of stlib.kl | 76 | 105 | 94 |
| `string.bytes->strings` on 20,681 bytes 25 times | 40 | 52 | 34 |
| `uppercase` on "string" 500,000 times | 53 | 61 | 48 |

The copy closed 40% of the gap with 0.21. The character lookup
saved 35% in the standard library's conversion. For `intern` the
private name still took 145 million cycles with code shifted by an
extra definition, against 160 before. Building and interning 2,048
different names repeatedly saved only 2%.

The dispatcher saved about 21 instructions per call in the string
hash loop. Timings varied with length. Three million 100-byte hashes
fell from 343 to 281 million cycles, while 12-byte hashes rose from
237 to 242. Looking up the 1,346 paths 1,000 times in a
dictionary went from 240 to 223 million cycles against 133 in 0.21, with
under 1% fewer instructions. Loading Datalog and Git and loading and
running the JSON and Markdown parsers stayed within 2% of the previous
build.

Over nine rounds of the independent workloads, median wall time
for the kernel suite was 166 ms against 165 before and 168 in 0.21.
The four THORN problems took 0.99 to 1.04 times 0.21's time, all
within 2% of the previous build.

Four alternating pairs of the benchmark suite gave geometric mean
times of 0.98 to 0.99 times the previous build. One short row varied
from 0.91 to 1.20 times. Run alone, catching a million missing-key
errors from `shen.<-dict` took 158 million cycles against 151 before
and 135 in 0.21. With the extra definition it took 160 against 147
and 135. The instruction count changed by under 1%. This loss remains.

## Decimal pairs, errors and private names (2026-12-25)

Write a fixnum two decimal digits at a time. The result fits in three
payload words even with the sign. Keep the ordinary division by 100.
Multiplying by a fixed reciprocal and taking the high word instead
increased the time for 19 digits on ARM64.

Compare message templates a word at a time and copy short pieces
without calling libc. When the offending value is the first primitive
argument, its slot is already a root. Use that slot until the exception
takes the value, including across a collection.

On an empty slot in the published name cache, a standalone VM can
probe the private table if its index is current. No private pointer
survives in the cache. Deriving the VM from the table only on a miss
kept a published hit at 40 million cycles per million calls on the M3
Max. Passing the VM through the cache lookup took 48 million.

Compared with 0.21 and the build with the callback changes above.
Medians of 12 runs including startup, rotating all six orders. Each
row runs one million iterations unless otherwise marked. The error row
catches `(hd 3)` and takes its text, and the 2,048-name row builds the
names as it goes. Both builds predate most of the hashing work, and
After has slightly more of it than Before.

Linux x86-64, Ryzen 5 5600X under Hyper-V, pinned to one virtual
CPU, wall time in milliseconds.

| Work | 0.21 | Before | After |
| --- | ---: | ---: | ---: |
| Format integers from 1,000,000 down to 1 | 33.8 | 37.4 | 36.2 |
| Format 19-digit integers | 34.6 | 77.3 | 61.5 |
| Render an error, 200,000 | 17.4 | 32.0 | 27.3 |
| Catch a dictionary miss | 54.6 | 45.6 | 42.6 |
| Intern one private name | 21.6 | 45.1 | 29.5 |
| Intern 2,048 names, 500,000 | 28.2 | 51.3 | 35.1 |

This closed 70% of the gap for the 2,048 names. A new name still
costs a second lookup on the slow path. Inserting 100,000 different
names took 27.1 ms against 26.8 before. Repeating a published name
took 15.6 ms against 15.2 before and 19.7 in 0.21.

macOS ARM64, Apple M3 Max, millions of cycles.

| Work | 0.21 | Before | After |
| --- | ---: | ---: | ---: |
| Format integers from 1,000,000 down to 1 | 70 | 121 | 107 |
| Format 19-digit integers | 96 | 231 | 189 |
| Render an error, 200,000 | 56 | 90 | 82 |
| Catch a dictionary miss | 133 | 161 | 119 |
| Intern one private name | 94 | 142 | 83 |
| Intern 2,048 names, 500,000 | 94 | 165 | 105 |

This closed 85% of the gap for the 2,048 names. Inserting 100,000
new names took 78 million cycles against 76 before. With code shifted
by an extra definition, repeating one private name took 84 against 146
before and 86 in 0.21. The dictionary miss took 121 against 160 before
and 134 in 0.21, reversing the loss recorded above.

Loading Datalog and Git and loading and running the JSON and Markdown
parsers stayed within 1% of the previous build on both machines.
Over nine rotating rounds of independent workloads the kernel suite
took 147 ms on the Mac (148 before, 149 in 0.21) and 196 ms on Linux
(195 before, 204 in 0.21). The four THORN problems stayed within 2%
of the previous build. Their times were 1.01 to 1.03 times 0.21's
on the Mac and 0.95 to 1.01 times on Linux.

## Dictionaries with string keys (2026-12-25)

With strings hashed faster, reading and updating a dictionary through
equal copies of its path keys still took about 1.5 times 0.21's cycles,
and filling one 1.6 times.

**Reads.** The JIT calls a three-argument read helper. For strings beyond
the eight-byte hash cache it reads the header once, hashes the bytes
directly and carries the header through the bucket chain. After the
identity check it can reject a different type or length and compare the
padded words without a general term comparison. `data.word-equal?`
combines four differences per branch. That alone cut lookups of guide
paragraphs from 187 to 156 million cycles on the Mac and from 62 to 50 ms
on Linux, but did little for file names.

**Updates.** The inline first-entry check recognized equal short strings
on reads but required the same object on writes. Both now compare the
header and padded word after an identity miss. That comparison uses the
register that held the entry address, so recover it from the tagged entry
before checking that the pair is writable. The write helper hashes from
the header it needs for equality. It also mixes fixnums directly, which
saved about 5% on integer updates.

**Growth.** Keep doubling the table and validating every link before
changing any of them. Pass the bounds of program storage to the
validation loop once, adding the pair tag to the base so both the cell
and entry can be checked as they stand. Rehashing mixes fixnums and
hashes string payloads directly. Each key is visited once, so there is
little use in the short-string cache.

Cycles for one operation on the Apple M3 Max (macOS arm64), without
startup, the best of seven rounds. The paths are 200 strings of 28 bytes.

| Operation | 0.21 | Before | After |
| --- | ---: | ---: | ---: |
| Read, equal path | 72 | 105 | 71 |
| Update, equal path | 68 | 105 | 73 |
| Read, equal 3-byte string | 45 | 17 | 17 |
| Update, equal 3-byte string | 43 | 62 | 16 |
| Update, symbol | 28 | 11 | 11 |
| Update, integer | 28 | 32 | 32 |
| Read, three-element list | 77 | 81 | 81 |
| Fill with paths | 109 | 176 | 134 |
| Fill with short strings | 108 | 183 | 142 |
| Fill with integers | 89 | 103 | 89 |

On a Ryzen 5 5600X (Linux x86-64 under Hyper-V, pinned to one virtual
CPU), whole-process medians of twelve rounds in milliseconds, 0.21
first: reading 1,346 repository paths 1,000 times 42.1 and 38.2,
updating them 40.8 and 40.2, filling 300 dictionaries with them 23.6 and
24.9, and with integers 20.9 and 19.0.

Counting the 107,250 words of the guide's paragraphs, 6,086 of them
distinct, takes 6 to 7% longer than 0.21 on both machines. With only the
reads changed it took 18% longer on the Mac and 26% on Linux. Loading
Datalog and Git, JSON and Markdown parsing, the kernel suite and THORN
do not show the change.

Tried and left out:

- A separate chain walk for strings bought little. One callback for both
  reads and writes cost about 4 ms on Linux file name reads.
- Calling the read helper from writes and hashing again on insertion was
  simpler, but filling dictionaries with paths went from 98 to 111 million
  cycles on the Mac and from 30 to 35 ms on Linux.
- Skipping the short-string cache on ordinary writes made insertion
  faster but raised five-byte updates from 29 to 49 million cycles on the
  Mac and 10 to 19 ms on Linux.
- Skipping the chain walk for an empty bucket bought little. Leaving the
  value slot uninitialized until the JIT writes it saved less than 2% on
  paths.
- One function for choosing how to hash a key added calls to the read,
  write and growth helpers, which cost 11 to 18% on fills and 10 to 12% on
  reading and updating paths on the Mac. Sharing only the hash of a
  string's payload cost 6% on path fills, where two builds with the same
  code differed by 2%. They share only the read of the key's header, which
  compiles to the same code on all four targets.

Not done: dictionaries start with eight buckets even when given a large
size hint, and grow eight times to hold 1,346 paths. With 2,048 buckets
from the start 300 fills take 54 million cycles instead of 80 on the Mac
and 17 ms instead of 25 on Linux.

## Clearing new byte buffers (2026-12-25, Apple M3 Max)

`shen-jit.bytes` cleared a buffer with the ARM64 fill loop, which moves
its pointer twice for every 32 bytes and so stores at most 16 bytes a
cycle. 0.21 called `memset`, which clears about 31. From 2 KB
`objects.new` now calls it too, on macOS and Linux ARM64. The x86-64
builds keep `rep stosq`, not timed here, and the static ARM64 build its
loop, as it has no `memset`.

| `shen-jit.bytes`, macOS, cycles | 0.21 | Before | After |
| --- | --- | --- | --- |
| 256 bytes | 45 | 86 | 86 |
| 4 KB | 335 | 566 | 343 |
| 64 KB | 2,332 | 5,292 | 2,510 |
| 1 MB | 32,364 | 81,115 | 32,408 |

In a Linux ARM64 container on the same machine 4 KB went from 93 to 48
ns and 1 MB from 21.6 to 10.7 µs. There a call to `memset` costs about
30 ns before it clears anything, so from 1 KB buffers of that size went
from 36 to 50 ns. From 2 KB no size measured is slower on either system.
What small buffers still cost over 0.21 is the way to the primitive.

Datalog's skewed join went from 1.13 to 1.10 times 0.21's cycles. The
rest is in its compiled loop, which runs for each of 20 million rows:
148 instructions with 41 loads, against 101 with 17 in 0.21. It reads
four buffers and reloads the address and lengths of three of them from
the frame. 0.21 had all four addresses in registers and reloaded only
some lengths.

Tried and left out:

- One pointer move for every 32 bytes in the fill loop: 4 KB in 436
  cycles instead of 585, but nothing from 1 MB.
- 64 bytes for each turn: 18 to 23% fewer cycles from 64 KB, and no
  fewer at 4 KB.
- Not clearing a large block just mapped, which the system hands over as
  zeros: 1% on the join and 45 MB less memory. Its test for a new block
  relies on an old one keeping its header.

## Branches on predicates that call functions in Shen/0 (2026-12-27, Apple M3 Max and Ryzen 5 5600X)

A test that calls a leaf predicate already branched on its comparison
(Products and branches in Shen/0). One that reads a field through a
function is no leaf: the inliner expands its body under a binding for the
argument, and the branch made a boolean from that and then tested it.
`edges-to` in `lower.shen` now looks through a binding that only renames
a local, as `lower-binding` does.

| Runtime | Booleans made | Instructions |
| --- | --- | --- |
| macOS ARM64 | 436 → 372 | 79,464 → 79,147 |
| Linux x86-64 | 435 → 372 | 112,231 → 111,778 |

35 are still made and tested at once on each target. The next section
looks into them.

No time changed. Compiling the runtime and loading Datalog, SMT,
`http/server` and Git took within 0.4% of the previous build's cycles on
the M3 Max, and of its median time on the Ryzen, in a virtual machine.
What it gives is that naming such a test costs little or nothing.

The case that showed it: four places in the runtime compared the
collector's callback for files with 0 to learn whether they could call
the C library, which test drivers without libc cannot. They now ask
`io.available?`, for three more instructions in all on ARM64, seven
without the rule, and none on x86-64.

### The 35 that were left (2026-12-27)

They are the same sites on ARM64 and x86-64: 14 arguments of inlined
functions, nine conditionals that give a boolean, six bindings that
compute a value, two locals used once, two sequences that end in a
comparison and two float comparisons. Two rules and three edits leave 16:

- `site-bind` in `inline.shen` puts a boolean argument straight into a
  body that only branches on it. It is the last argument, so the order of
  evaluation stays.
- `edges-to` discards the start of a sequence and branches on its end.
- Three tests in `decimal.shen0` say `and` and `or` where they had
  `if` with `false` or another test in an arm.

| Runtime | Booleans made | Instructions |
| --- | --- | --- |
| macOS ARM64 | 372 → 347 | 79,150 → 79,068 |
| Linux x86-64 | 372 → 347 | 111,778 → 111,655 |

Compiling the runtime and loading the four libraries took the same cycles
on the M3 Max.

The first form of the sequence rule went past the case in
`lower-sequence` for a byte store in a leaf loop, and such a store in a
loop's test then saved and reloaded the buffer and the index each turn.
The runtime has no such loop, so its counts did not show it. The case is
now in `discard-result`, which both use.

Left out:

- Writing out `Same` in `install.shen0` and `Read` in `scalar.shen0`,
  which would leave 14: 13 instructions on ARM64 for two clear names.
- Writing out a binding in `io.write-byte`: one boolean fewer, but six
  more instructions on ARM64 and 22 on x86-64.
- Rules for bindings that compute a value, for the other conditionals and
  for float comparisons: more code for the compiler, and no time to gain.

### Results nobody reads and copies through RAX (2026-12-27)

Four kinds of needless instruction in the runtime, each removed by letting
a rule that existed apply in more places:

- `(> X 0)` on a `usize` compared and branched on the order. It is now the
  test for a word other than 0, which on ARM64 is `cbz` or `cbnz`.
- `(do (if P (update X) 0) ...)` made the 0 and jumped over it. An arm
  that is only a constant or a local now gives no code when the result is
  discarded, whichever arm it is.
- On x86-64 a word in a register was copied to RAX and pushed from there.
  The rule that pushes the register applied only on ARM64, though the
  x86-64 emitter could already do it for the registers a function saves.
- On x86-64 the last word argument was computed in RAX and copied to RDI.
  `operand` in `allocate.shen` now gives RDI as its destination, as for the
  arguments of a system call.

| Runtime | Before | First two | Last two | All |
| --- | --- | --- | --- | --- |
| macOS ARM64 | 79,068 | 78,105 | 79,068 | 78,105 |
| Linux x86-64 | 111,655 | 111,095 | 108,007 | 107,412 |
| Windows x86-64 | 120,822 | 120,268 | 117,099 | 116,543 |

On the Ryzen, in a virtual machine, median CPU time went from 706.3 to
703.4 ms for compiling the runtime, and for loading libraries from 72.8 to
72.3 ms (Datalog), 40.7 to 40.2 (SMT), 122.9 to 121.9 (`http/server`) and
149.5 to 148.5 (Git), over 10 and 24 alternating runs each. On the M3 Max
no time changed: two builds with the same code differed by as much.

Left out:

- Conditionals with work in both arms, whose results are discarded, and
  sequences inside them: 76 fewer instructions on ARM64 and 87 on x86-64,
  for some ten lines.
- Jumps to other jumps on x86-64, of which 941 are left. ARM64 follows
  them, but there every branch has one length, and on x86-64 a new target
  can be too far for the short form. The next section does this.

### Following jumps to jumps on x86-64 (2026-12-27)

A branch that lands on an unconditional jump now goes straight to where
the jumps end on x86-64 too, as it did on ARM64. The width was the
difficulty: a two-byte branch may reach the first jump and not the last.
`thread-branches` in `allocate.shen` now also takes the place of `shorten`.
It measures each branch in the full-width layout to its final target, and
walks the same patches again to write them, so both agree on the target.
The compiler is six lines shorter.

| Runtime | Jumps to jumps | Longest chain | Code |
| --- | --- | --- | --- |
| Linux x86-64 | 943 → 0 | 23 | +522 bytes |
| Windows x86-64 | 937 → 0 | 23 | +525 bytes |

No instruction changed, only where branches go and how wide they are, and
ARM64 code is the same. Pairing the instructions of the runtimes before and
after showed that all 17,477 branches and calls and 594 jump table entries
on Linux end at the same instruction.

On the Ryzen, in a virtual machine, median CPU time went from 701.7 to
700.0 ms for compiling the runtime, and for loading libraries from 72.5 to
72.0 ms (Datalog), 40.2 to 39.9 (SMT), 122.2 to 121.3 (`http/server`) and
148.7 to 147.4 (Git), over 14 and 40 alternating runs each.

### Padding, booleans in registers and shared rules (2026-12-27)

Three changes that make the compiler shorter and the runtime smaller:

- A call whose last argument is an aggregate passes one more word, which
  the callee never reads. The caller set it to 0. ARM64 left it alone for
  private calls, through `without-dummy` and a flag on the entry, and could
  not tell it from a last argument that was 0. `actuals` now gives padding
  no expression at all, and both are gone.
- Reads of values in registers are all resolved by `operand`, before the
  rules that join instructions. Those of any type but `usize` waited until
  they were written, so ARM64 copied a boolean to X0 to test it.
- On x86-64 only addition used a register directly as its second operand.
  `and`, `or` and `xor` do too now, by the rules of ARM64.

| Runtime | Instructions | Code in bytes |
| --- | --- | --- |
| macOS ARM64 | 78,105 → 77,768 | 312,420 → 311,072 |
| Linux x86-64 | 107,487 → 105,751 | 322,933 → 319,143 |
| Windows x86-64 | 116,590 → 114,915 | 346,774 → 343,105 |

The x86-64 counts take jump tables for code. Of the 1,725 instructions
saved on Linux without them, padding gives 1,420.

It is hardly faster. On the Ryzen, in a virtual machine, loading Datalog,
SMT, `http/server` and Git took 0.2 to 0.8% less CPU time, with most of the
runs overlapping, and compiling the runtime the same. On the M3 Max no time
changed.

Tried and left out, as three more rules gave no time on either machine:

- Pushing two zeros for a cleared stack slot: 404 instructions on x86-64
  and no bytes.
- Storing from the zero register on ARM64: 95 instructions.
- Loading a last argument that is a constant straight into EDI: 136
  instructions on x86-64.

Also left: 199 booleans that x86-64 copies to RAX to test. The direct test
there is of 64 bits, and a boolean needs one of 32.

### Unary functions without a frame, shorter ARM64 constants (2026-12-27)

Two changes that reuse rules the compiler already had:

- A function of one argument that makes no call now keeps no frame, by the
  test that private functions of two to four arguments pass. Until now it
  had to be an expression of at most five operations, without a branch, a
  binding or a loop.
- An ARM64 constant starts with MOVZ at its first nonzero halfword. It
  always started at the lowest, so 65536 took two instructions.

The test for private functions refuses a checked product, a checked narrow
sum and a division, since they use registers that may hold a second or third
argument. Applied as it was to one argument, it gave a product that `--smt`
proves safe a frame that `wrap*` does not have, and `test.py` failed. One
argument is in a register that no operation writes, so there it now takes
them all. In the four runtimes built here none of the 96 to 102 such
functions makes a call, or writes that register other than on entry and to
step its loop.

| Runtime | Instructions | Code in bytes |
| --- | --- | --- |
| macOS ARM64 | 77,768 → 77,388 | 311,072 → 309,552 |
| Linux x86-64 | 105,751 → 105,482 | 319,143 → 318,623 |
| Windows x86-64 | 114,915 → 114,653 | 343,105 → 342,596 |

On ARM64 the constants give 264 of the 380. The x86-64 counts take jump
tables for code.

No time changed. On the Ryzen, in a virtual machine, loading libraries took
up to 0.45% more CPU time in one build. With the same code shifted by 11, 22,
37 and 50 bytes it took up to 0.7% less, and 0.1 to 0.3% less over the five.
Compiling the runtime took the same, as did everything on the M3 Max. These
builds came before the change for checked operations, which is worth 2
instructions on ARM64 and 7 on x86-64.

Together with the three entries before this one, against `f1f96ffb` and over
the same five shifts, 20 runs each, mean of the median CPU times:

| Loading | Before | After | Change |
| --- | --- | --- | --- |
| Datalog | 72.81 ms | 71.67 ms | -1.6% |
| SMT | 40.42 ms | 39.70 ms | -1.8% |
| `http/server` | 122.88 ms | 121.03 ms | -1.5% |
| Git | 149.63 ms | 147.54 ms | -1.4% |

Tried and left out: counting more of a parameter's reads when choosing what
to keep in a preserved register. It gave 22 more instructions on ARM64, and
148 more on x86-64 in 807 fewer bytes.

### Discarded results in `lower`, booleans tested in place (2026-12-27)

- `lower` now takes `discard` where it takes the tail position, so that a
  result nobody reads is known through branches, bindings, sequences,
  tables and inlined leaves. `discard-result` did it for a few shapes, apart
  from `lower`, and is gone. Conditionals with work in both arms were left
  out earlier the same day, as they needed some ten more lines there. This
  way the compiler has seven fewer.
- x86-64 tests a boolean in its register, by the rule of ARM64. The
  instruction that clears a register could already name one in 32 bits, and
  the test now shares that code. Of the 199 copies to RAX before a test,
  three are left.

| Runtime | Before | Discarded | Booleans | Both | Code in bytes |
| --- | --- | --- | --- | --- | --- |
| macOS ARM64 | 77,388 | 77,114 | 77,388 | 77,114 | 309,552 → 308,456 |
| Linux x86-64 | 105,482 | 105,195 | 105,285 | 104,998 | 318,623 → 317,590 |
| Windows x86-64 | 114,653 | 114,381 | 114,457 | 114,185 | 342,596 → 341,599 |

A discarded result must not take a store or a check with it. 160 random
programs of 16 functions each, made of nested discarded conditionals,
sequences, bindings, tables, stores and checked operations, gave the answers
that Python worked out, and trapped on the 640 inputs that had to, before
and after, on ARM64 and x86-64. Two planted mistakes, one that dropped a
discarded sum with its check and one that took the wrong arm, failed in 24
and 40 of 40 programs.

No time changed. On the Ryzen, in a virtual machine, with the code shifted
by 0, 11, 22, 37 and 50 bytes, loading Datalog, SMT, `http/server` and Git
took 0 to 0.4% less CPU time over the five and compiling the runtime 0.4%
less, but from 1.0% less to 0.6% more in single builds. The M3 Max took the
same.

### `read-byte` calls `fgetc` itself (2026-12-27)

On a file, `read-byte` went through `io.one`, and that through `io.service`,
to find and call `fgetc`. It now loads the address from the same table and
makes the call. The test of the stream, standard input, the lock that `fgetc`
takes, the end of the file and errors are as before. The runtime has 8 more
instructions on arm64 and on Linux x86-64, and 15 on Windows.

Summing the 30,000,000 bytes of a file, from opening to closing it, mean over
five code offsets of the median of three runs, against the build before:

| Machine | Before | After |
| --- | --- | --- |
| M3 Max, macOS arm64 | 646.8 ms | 615.3 ms |
| Ryzen 5 5600X, Linux in a virtual machine | 434.2 ms | 376.9 ms |

A C loop over `fgetc` takes 407 ms on the M3 Max but 67 on the Ryzen, so there
most of what is left is the call of the primitive and its checks. Reading the
whole file as a string and then its bytes takes 44 and 64 ms.

Tried on the M3 Max and left out: writing the stream's type check out in place,
for another 17 ms, and `getc_unlocked`, which took 246 ms in all but needs the
caller to hold the stream's lock.

### Numbers and new buffers straight from the jump table (2026-12-27)

The table of primitives sent every operation on numbers to one function,
which chose again, for some twice. `shen-jit.bytes`, `shen-jit.bytes?` and
`shen-jit.string->bytes` went to the function that reads and writes buffers,
though none of them does. The table now names the function for each, and each
checks its own arguments. The three files have 3 fewer lines. The runtime
has 8 fewer instructions on arm64, 28 on Linux x86-64 and 30 on Windows.

In ns, the mean over five code offsets of the median of three runs, against
the build before:

| Primitive | M3 Max, macOS arm64 | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- |
| `(shen-jit.quotient 123 7)` | 10.7 → 7.9 | 12.4 → 9.9 |
| `(shen-jit.rotate32 123 3)` | 11.6 → 8.4 | 14.4 → 11.1 |
| `(shen-jit.truncate 1.25)` | 11.8 → 8.7 | 15.4 → 11.7 |
| `(shen-jit.sqrt 1.25)` | 12.5 → 10.7 | 17.4 → 15.5 |
| `(integer? foo)` | 7.2 → 5.9 | 10.3 → 8.6 |
| `(shen-jit.string->bytes "abcdefgh")` | 23.2 → 21.1 | 27.9 → 26.2 |
| `(shen-jit.bytes 8)` | 19.2 → 16.9 | 24.9 → 22.9 |
| `(buffer.new 16)` | 22.9 → 21.8 | 30.7 → 28.7 |

The other primitives took the same, and so did loading Datalog, SMT,
`http/server`, Git and regex. For 66 values and every pair of them, the 34
primitives tried gave the results and the messages they gave before, inline
or not, and those of the C runtime.

Left out:

- The checks of `shen-jit.float`, `shen-jit.sqrt` and the constructors in the
  callback itself. It took 0.3 ns more to reach `errno`, `bytes->string` and
  others on the M3 Max.
- `shen-jit.truncate` of an integer inline, 8.7 → 0.6 ns for 8 instructions on
  arm64. No call in the libraries or the port was found to pass it one. It
  takes 5.5 now.

### A buffer of its own for each input file (2026-12-27)

`fgetc` takes the stream's lock for each byte, which was most of the time of
`read-byte` on macOS. A file opened for input no longer has a C stream. It has
a descriptor and a buffer of 4 KiB outside the heap, filled with `read`, and
`close` or the collector frees both. A stream stays in one isolate, so nothing
else reaches the buffer. The static Linux build already read files this way.
A pipe still gives a byte as soon as it has one, the end of a file is still
final, and the messages are the same. The runtime has 147 more instructions
on arm64, 229 on Linux x86-64 and 252 on Windows.

In ms, the median of seven runs, against the build before. The second row
reads a made-up database of 30 MB: nested vectors, integers and byte buffers.

| Workload | M3 Max, macOS arm64 | C runtime there | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- | --- |
| Sum 30,000,000 bytes | 614 → 228 | 509 | 409 → 351 |
| Read the database | 795 → 345 | 687 | 542 → 483 |

Linux gains less, since glibc takes no lock in a process with one thread.

`getc_unlocked` and `putc_unlocked` are not safe here, though no other isolate
has the stream: `fflush(NULL)`, which a host may call from any thread, reaches
all of them. With a thread calling it, a C program writing 5,000,000 bytes
with `putc_unlocked` left a wrong file on both systems, and reading them with
`getc_unlocked` had not ended after 15 seconds on macOS. The embedding test
now reads a file beside such a thread, and fails with `getc_unlocked` there.
Holding the lock while a file is open would make the host's `fflush` or `exit`
wait for it.

`write-byte` still calls `fputc`. C writes out its own streams if a host exits
without closing the runtime, and a buffer here would be lost. It takes 675 ms
for 30,000,000 bytes on the M3 Max, and 526 in the C runtime.

### A primitive's frame published as addresses (2026-12-28)

Every primitive that compiled code does not run inline first publishes its
frame, for the collector and backtraces. That turned the frame pointer into an
index and stored it, worked out the top of the frame as another index, and then
its address, to compare with the highest one used. The cheapest primitive took
101 instructions, 30 more than in the C runtime, and most of the 30 were there.

The top is an address now, and the index of the frame, which only repeated the
frame pointer, is gone. The collector and backtraces work out the indices when
they need them. The dispatcher does this itself and no longer calls
`runtime.note`. The cheapest primitive takes 82 instructions. The runtime has
18 more on arm64 and 23 on x86-64.

In ns, the mean over five code offsets of the median of three runs, against
the build before:

| Primitive | M3 Max, macOS arm64 | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- |
| `(shen-jit.errno)` | 4.5 → 3.5 | 6.8 → 5.8 |
| `(integer? foo)` | 5.9 → 4.8 | 8.6 → 7.8 |
| `(shen-jit.quotient 123 7)` | 7.9 → 6.8 | 9.7 → 8.8 |
| `(shen-jit.bytes->string B 0 1)` | 8.8 → 7.7 | 14.4 → 12.9 |
| `(shen-jit.sqrt 1.25)` | 10.7 → 9.6 | 15.5 → 14.6 |
| `(shen-jit.arity? map 2)` | 12.2 → 10.0 | 16.5 → 15.4 |
| `(shen-jit.bytes 8)` | 16.8 → 15.9 | 22.5 → 22.1 |

`arity?`, `sealed?` and `printer` gain twice as much as the others on the M3
Max, with the same 19 instructions fewer. The cause is not known. Primitives
that run inline took the same. On the M3 Max, summing 30,000,000 bytes with
`read-byte` went from 231 to 197 ms, and reading the made-up database above
from 346 to 315. The kernel's tests, THORN and installing the standard library
took the same or up to 0.7% less.

Changing the index to an address without writing `runtime.note` out gave a
quarter of the gain: 0.26 ns on the M3 Max. Of what the cheapest primitive
still takes over C, 11 instructions, no part stands out. `quotient` takes
about 2.4 ns more than in C, partly in checks of its own.

### `write-byte` calls `fputc` itself (2026-12-28)

`write-byte` went through one more function to find `fputc`, as `read-byte`
did for `fgetc`. It loads the address in place now, for no more instructions.
In ms, writing 30,000,000 bytes to a file, the mean over five code offsets of
the median of five runs:

| M3 Max, macOS arm64 | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- |
| 650 → 633 | 463 → 436 |

The byte has to be bound before the call. When it was computed inside, the
compiler passed all seven arguments through the stack, with 14 loads and
stores.

### Benchmark rows for bytes and nested vectors (2026-12-28)

`make bench` and `make bench-legacy` had no row for `read-byte`, `write-byte`,
`shen-jit.bytes?` or a vector with a vector or a byte buffer in it, so nothing
showed that 0.23 was slower there than the C runtime. They have now. The best
of three in ms on the M3 Max:

| Row | C runtime | 0.23 | Now |
| --- | ---: | ---: | ---: |
| `read-byte` (files) | 136 | 171 | 55 |
| `write-byte` | 173 | 218 | 203 |
| `shen-jit.bytes?` | 32 | 82 | 7.6 |
| vector in a vector equality (true) | 128 | 385 | 144 |
| byte buffer in a vector equality (true) | 109 | 249 | 132 |

Shen/Scheme reads the bytes in 27 ms, writes them in 143 and compares the
vectors with vectors in them in 246. The rows for `shen-jit.bytes?` and
buffers run only under Shen/JIT.

### `=` keeps its own list of what is left to compare (2026-12-28)

The shared stub for `=` finished only flat vectors, strings, floats and list
spines. Anything nested went to the runtime's walk, which cost a call and its
saved registers. The stub now keeps the pairs of values still to compare in
the walk's own scratch area, in the walk's format, so it finishes nearly every
term, and can hand over at any point when it cannot go on. The runtime's
separate comparison of two objects went away, so the change adds ten lines.
Cycles for one `=` on the M3 Max:

| Terms | C runtime | Before | Now |
| --- | ---: | ---: | ---: |
| Lists of 4 strings | 64 | 136 | 70 |
| Lists of 4 vectors | 88 | 130 | 78 |
| Lists of 4 lists | 54 | 87 | 64 |
| Tuples with a string | 58 | 115 | 49 |
| Vectors of 2 floats | 48 | 159 | 41 |
| Vectors of 4 vectors | 106 | 149 | 79 |
| Vectors with a list | 36 | 50 | 33 |
| Vectors of 4 numbers | 24 | 18 | 18 |
| Strings | 9.6 | 14 | 14 |

On the Ryzen 5 5600X, in a Linux virtual machine, tuples with a string went
from 36 to 12 ns and vectors of 2 floats from 57 to 11. Vectors of 4 and 16
numbers took 0.1 and 0.5 ns more there. Timings of one binary moved by as much
as 0.9 ns between sessions.

Only the runtime counts steps, so the stub hands over once in 2^24 comparisons,
and a cyclic term still ends in the same error after 1.4 s. `make test-equality`
compares `=` on random terms with a plain definition of it.

A recursive comparison in Shen/0 was tried first, in three versions. Every call
saved 10 to 12 registers, so terms that the stub used to finish got slower.

Looking up a float in a dictionary takes a third less, and a string, a pair or
a vector up to a tenth less. That is still 1.3 to 1.8 times what the C runtime
takes. Hashing is as fast, and buckets have the same shape. What is left is
spread over many small functions, with no part that stands out.

### Compiled code reads a byte itself, and files are written without a lock (2026-12-28)

`read-byte` called the runtime for each byte. Compiled code now checks the
stream and takes the byte from the reader's buffer, in 21 instructions, and
calls the runtime for an empty buffer, standard input or an error.

`write-byte` calls `putc_unlocked` for a file. The lock was kept earlier in
case a host calls `fflush(NULL)` from another thread. The owner's decision is
that this is the host's responsibility, as it is for ports in Shen/Scheme, and
`docs/ffi.md` and `shen_embed.h` say so. Only a host can do it: a program that
has started isolates flushes only its own files as it ends. Standard output
and error keep the lock, as every isolate can write to them. Files are still C
streams, so a host that exits without closing the runtime loses nothing.

In ms for 30,000,000 bytes, the median of five runs:

| | M3 Max, macOS arm64 | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- |
| `read-byte` | 197 → 39 | 322 → 42 |
| `write-byte` | 610 → 256 | 425 → 443 |

`write-byte` gains nothing on Linux, since glibc already skipped the lock with
one thread, and choosing the function costs six instructions. Choosing by the
stream's kind and not by comparing with the standard streams was no faster.

In the benchmark suite on the M3 Max, counting rows of 2 ms or more and leads
of more than 4%, Shen/Scheme is ahead in none of 101 and the C runtime in 3 of
103, each by less than 2 ms: `vector create (big)`, which moves with where the
heap lies, `dict create` and `string (short) prepend long`. The kernel's tests
and THORN took the same or up to 1% less.

### Caught errors no longer go through the runtime where they need not (2026-12-28)

Of the gaps left to the C runtime, errors of primitives caught by `trap-error`
were the widest. The C compiler knew the innermost handler of the function it
compiled, and jumped straight to a quiet one, which never reads its exception.
The Shen/0 compiler called the runtime, which found the handler again.

- The compiler now keeps the innermost handler as it goes, since handlers nest
  in the order of the code, which the bytecode checker requires. A check that
  can only fail pops the record and jumps, in four instructions.
- The unwind stub finds the handler itself. It called the runtime for that.
- Two counters of raised and caught errors are gone, as nothing read them.
- The runtime tests once whether the handler is quiet, and not up to three
  times. A value named in an error is nearly always an operand, which is a root
  already, so it gets no second one.
- The cached text of an error is found by the addresses of its literals. It was
  found by lengths and then compared byte by byte.

ns for each caught error, less the same loop without one, the median of three
runs of 5,000,000:

| | M3 Max, macOS arm64 | C runtime there | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- | --- |
| `hd`, error not used | 11.5 → 0.7 | 0 | 17.9 → 0.6 |
| `hd` in a called function, not used | 11.8 → 0.6 | 0.1 | 17.7 → 0 |
| `value`, not used | 1.2 → 0.3 | 0.2 | 1.5 → 0.9 |
| `+`, not used | 15.5 → 8.3 | 4.9 | 23.6 → 13.3 |
| `tlstr`, not used | 14.2 → 7.3 | 4.5 | 22.3 → 11.9 |
| `hd`, handler returns the error | 29.9 → 17.0 | 12.2 | 36.9 → 24.2 |
| `+`, handler returns the error | 33.1 → 20.8 | 12.6 | 46.0 → 29.6 |
| `hd`, handler takes its text | 70.6 → 56.4 | 40.5 | 93.1 → 77.7 |

The runtime is 38 bytes larger. The benchmark suite and the independent
workloads did not move: the mean of 69 rows is 0.998 of the time before, and no
workload changed by more than 1%.

The table of cached texts first had 64 entries of three words. With the heap
nearly full there was then no room for it, and an isolate that ended said "out
of memory" where it had named the error, which `tests/cli.sh` caught. It has 32
entries now, 97 words where there were 65.

What is left for `+` and the like is the call of the runtime, which has to look
at both operands before it can say that they are no numbers. Testing that in
compiled code would add code to every slow path for the sake of the errors.

### `str`, `intern` and new byte buffers near the C runtime (2026-12-28)

After caught errors, `str` of an integer, `intern`, `shen-jit.string->bytes`
and `shen-jit.bytes` were the furthest behind the C runtime. Counting
instructions did not explain it. On the M3 Max a call of `string->bytes` moved
the stack pointer 51 times in 279 instructions, and each move waits for the one
before it, so the moves alone took most of the 66 cycles.

- On ARM64 the Shen/0 compiler now moves the stack pointer once as a function
  starts and once as it returns, for the link and the saved registers together.
  It pushed and popped each pair. The slots, and the number of instructions,
  are the same. `string->bytes` went from 66 to 48 cycles with this alone. The
  code for x86-64 still uses `push` and `pop`, which its processors handle
  without such a wait.
- Operands of a fill or a copy that are plain words go straight to their
  argument registers, and not through the stack.
- Taking room for a small object is one comparison. Copying bytes takes two
  addresses in registers, where it took two values and two offsets on the stack.
- `str` works out its digits. The table of pairs is gone: finding its address
  took longer than the arithmetic.
- The table of names interned lately holds symbols that a program makes while it
  runs too, and not only published ones. Finding those took a hash of the whole
  name and a search. An entry holds 16 bits of the hash, so that other names are
  passed over without a load. A freed symbol has a zero header, which is tested
  before its name is read.

ns for each call, less an empty loop, the median of three runs of 5,000,000:

| | M3 Max, macOS arm64 | C runtime there | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- | --- |
| `(shen-jit.bytes 16)` | 15.1 → 10.0 | 8.2 | 19.5 → 14.4 |
| `(shen-jit.bytes 256)` | 18.9 → 13.9 | 10.0 | 29.6 → 24.2 |
| `string->bytes`, 8 bytes | 19.7 → 10.4 | 8.8 | 27.7 → 14.9 |
| `(str 12345)` | 18.0 → 11.5 | 11.1 | 23.6 → 15.9 |
| `str` of 19 digits | 40.7 → 24.9 | 16.1 | 51.4 → 29.9 |
| `intern`, one name | 17.3 → 5.2 | 10.3 | 19.1 → 8.0 |
| `intern`, 200 names in turn | 30.0 → 20.2 | 20.6 | 30.1 → 18.5 |
| `intern`, 900 names in turn | 27.0 → 29.2 | 26.6 | 32.0 → 23.6 |
| `intern`, 3,000 names in turn | 33.2 → 35.6 | 33.6 | 33.7 → 33.1 |
| `intern` of `append` | 4.6 → 5.2 | 9.7 | 7.3 → 8.0 |

The runtime is 93 bytes larger. On the M3 Max the independent workloads took up
to 3% less time, the kernel's tests 144 → 142 ms of CPU time and installing the
standard library 46.6 → 45.5, and none took more. The mean of 69 rows of the
benchmark suite is 1.003 of the time before. The two rows of nested equality
were 7 and 8% slower there, but run the same instructions in the same cycles
when timed alone.

With names near or past the table's 1,024 entries `intern` gains nothing on the
M3 Max and loses up to 8%, as a miss looks at four entries first. Looking at two
took 5% fewer cycles for 3,000 names and 15% more for 200.
Slots chosen by the last word of a name, zero padding included, put names that
differ only in a number at their end into the same few places.

What is left for the buffers is the call: about 90 of 215 instructions save the
registers of compiled code, find the primitive and return.

## 32-bit floats inline and a tighter XXH64 (2026-12-28, Apple M3 Max and Ryzen 5 5600X)

`shen-jit.f32`, `shen-jit.f32!` and `shen-jit.xxh64` still took two to six times as
long as in the C runtime.

- **Single floats.** Both went to the runtime, which converted them with integer
  arithmetic. The JIT now compiles them as it does `f64` and `f64!`, with one more
  machine operation each, `widen` and `narrow`: `fcvt` on ARM64, `cvtss2sd` and
  `cvtsd2ss` on x86-64. The runtime keeps its own conversion for a call through
  a name, an integer to store, and errors. The inline code, the runtime's and C
  gave the same bits for 1.5 million single patterns, for the double of each,
  the halfway point after it and one bit either side, and for 1.5 million random
  doubles.
- **XXH64's blocks.** Each word was read through a slice with its bounds checked,
  and each round was a call with an argument on the stack: 181 instructions for
  32 bytes. The loop now takes addresses, names each step so that the compiler
  does it in place, and takes the two multipliers as arguments, which keeps them
  in registers on ARM64: 56 instructions. Without those arguments it is 90, and
  4 KB took 30% more cycles on the M3 Max. They make no difference on the Ryzen.
- **Rotations.** Shen/0 compiles a rotation to the left by a constant as one to the
  right. ARM64 has no other, and it was made by loading the count and negating it.
- **Around the hash.** The checks of a buffer or pointer read its header once, not
  up to three times, which the other byte primitives share. The address of each
  result is an addition and no longer a test of what kind of buffer it goes to.

ns for each call, less an empty loop, the median of three runs:

| | M3 Max, macOS arm64 | C runtime there | Ryzen 5 5600X, Linux in a virtual machine |
| --- | --- | --- | --- |
| `f32` | 20.6 → 0.5 | 5.5 | 31.6 → about 1 |
| `f32!` | 27.7 → 0.6 | 4.6 | 36.0 → under 1 |
| `xxh64`, one key of 8 bytes | 33.3 → 20.9 | 6.7 | 47.0 → 29.4 |
| `xxh64`, 100 keys of 8 bytes | 754 → 395 | 220 | 974 → 459 |
| `xxh64`, 200 bytes | 93.5 → 38.6 | 15.6 | 122 → 54 |
| `xxh64`, 4,096 bytes | 1,033 → 273 | 243 | 1,317 → 346 |

The runtime is 113 bytes smaller. The mean of 69 rows of the benchmark suite is
0.996 of the time before, and the independent workloads take the same time.

A short key is still behind. In a call with many, each takes 101 instructions
where C takes 55, partly since each multiplier is loaded in four instructions
where it is used. For a single key, most of the time is the call and the checks of
its five arguments. Ending the hash outside the function for the last bytes, so
that it would call nothing, saved no cycles: that function then took its
arguments on the stack.

## More number primitives inline (2026-12-28, Apple M3 Max and Ryzen 5 5600X)

A comparison of about 220 operations with the C runtime and Shen/Scheme left a
list of primitives that were slower here. The baseline is `4b1ef84f`.

- **Inline.** `shen-jit.sqrt` and `shen-jit.float` of an integer or a float,
  `shen-jit.rotate32`, `shen-jit.truncate` of an integer, and
  `shen-jit.quotient` and `shen-jit.remainder` of two integers that are not
  negative. One test finds a negative operand or one that is no integer, and
  the remainder of two tagged words is already tagged.
- **An integer stored as a float.** `shen-jit.f32!` and `shen-jit.f64!` convert
  it out of line and rejoin the store. They used to call the helper.
- **Calls without the dispatcher.** `integer?` of a value that is no integer and
  `shen-jit.truncate` of a float neither allocate nor fail, so compiled code
  calls them itself. Where no fixnum holds the float, `truncate` answers with
  the cleared value and the ordinary path makes the error.
- **Operations named by a symbol.** `shen-jit.word-op` compared the name with up
  to nineteen strings through a call for each. A name of up to seven bytes and
  its length fit one word, so each comparison is now one of words. `get-time`
  uses it too.
- **Smaller ones.** The dispatcher keeps the services of compiled code, such as a
  full stack, out of the path of a primitive. `bytes->string` copies more than
  48 bytes with `memmove`. A float key of a dictionary is hashed without the
  state for hashing a structure.

Cycles for each call on the M3 Max, less an empty loop, from the processor's
counters:

| | Before | After | C runtime |
| --- | --- | --- | --- |
| `f32!` of an integer | 82 | 3 | 17 |
| `f64!` of an integer | 78 | 3 | 23 |
| `rotate32` | 26 | 3 | 17 |
| `quotient` | 24 | 2 | 16 |
| `sqrt` | 34 | 7 | 21 |
| `float` of an integer | 29 | 6 | 24 |
| `truncate` | 27 | 13 | 12 |
| `integer?` of a string | 17 | 9 | 11 |
| `integer?` of a float | 21 | 13 | 13 |
| `word-op`, `w+` | 155 | 48 | 57 |
| `word-op`, `w*` | 209 | 52 | 102 |
| `get-time` | 109 | 89 | 61 |
| `bytes->string`, 200 bytes | 61 | 51 | 39 |
| `hash` or lookup of a float key | 46 | 38 | 29 |
| `str` of 19 digits | 98 | 87 | 65 |

ns for each call on the Ryzen, Linux in a virtual machine, less an empty loop,
the mean of two runs:

| | Before | After |
| --- | --- | --- |
| `f32!` of an integer | 28.6 | 0.8 |
| `f64!` of an integer | 27.1 | 0.6 |
| `rotate32` | 9.6 | 0.8 |
| `quotient` | 7.3 | 0.7 |
| `sqrt` | 11.8 | 0.8 |
| `float` of an integer | 10.7 | under 0.1 |
| `truncate` | 10.1 | 4.9 |
| `integer?` of a string | 6.1 | 3.5 |
| `word-op`, `w+` | 54.0 | 16.2 |
| `word-op`, `w*` | 69.8 | 16.0 |
| `get-time` | 37.6 | 32.7 |
| `bytes->string`, 200 bytes | 21.8 | 17.8 |
| lookup of a float key | 15.8 | 13.4 |
| `str` of 19 digits | 29.4 | 30.1 |

The executable is 88 bytes larger. The mean of 69 rows of the benchmark suite is
0.999 of the time before, and the independent workloads take the same time or
up to 2% less.

Tried and dropped:

- **An epilogue for each function on ARM64**, where functions that restore the
  same registers now share one. It saved one to three cycles a call, and 12 for
  `str` of 19 digits, for 4% more machine code: 310,692 to 323,720 bytes.
- **Walking a dictionary's buckets by address** when it grows or lists its
  entries. It saved about 4% of `dict-entries`, and made two loops harder to read.

What is still slower than in C, and why it stays:

- The call into the runtime, about 45 instructions where C's compiler needs
  about 25, since the Shen/0 compiler saves every register that a function uses
  anywhere, at its start. `get-time`, `str` of a string and `dict-remove` are
  mostly this. Saving them only on the paths that use them would need a new pass
  in the compiler.
- `shen-jit.xxh64` of a short key, mostly checks of its five arguments.
- `gensym`, about 700 cycles against 400, mostly two lookups of the new name.
- An error from `+` that is caught, 35 cycles against 22.

## String primitives out of the runtime's way (2026-12-28, Ryzen 5 5600X and Apple M3 Max)

A nightly run on a GitHub machine had string patterns 23 and 31% slower than
the C runtime on Linux x86-64. The Ryzen did not show that: patterns were
already level there, or ahead. It had another gap. Loops around `hdstr`, `pos`
and a false `=` took one cycle more than in C, about 20%. The baseline is
`c7cfb9cf`.

- **Slow paths out of line.** `pos`, `string->n`, `n->string` and
  `shen-jit.deref` were the last common primitives with the call to their
  helper in the middle of the fast code, which jumped over it. They now queue it
  as the others do.
- **A constant index.** `pos` tested at run time whether its index was a whole
  number, though most patterns give 0. An index known when compiling, below
  256, is now compared with the length and goes into the load.
- **The header of `tlstr`.** It was made from the new length in four steps, each
  waiting for the last, and the next `tlstr` waits for it. It is now the old
  header less one byte.
- **A string literal in a test** jumps straight to where a mismatch goes, and
  not to a jump.
- **Shifts on x86-64.** A variable shift saved and restored `rcx` even where the
  count was already in it. `=` now puts it there, which removes four moves.
- `=` on two strings makes one jump and one test fewer.

ns for each call on the Ryzen, Linux in a virtual machine, less an empty loop,
the best of three runs:

| | Before | After | C runtime |
| --- | --- | --- | --- |
| `hdstr`, or `pos` | 0.87 | 0.65 | 0.66 |
| `n->string` | 0.45 | 0.22 | 5.0 |
| `=`, a string and a list | 0.86 | 0.65 | 0.66 |
| a pattern of seven characters | 40.7 | 35.4 | 37.6 |
| `cn`, two short strings | 3.9 | 3.7 | 6.2 |
| `tlstr` | 3.0 | 3.0 | 3.8 |
| `=`, two strings of one length | 4.3 | 4.1 | 3.1 |

In the benchmark suite the mean of 75 rows on the Ryzen is 0.982 of the time
before. Reading a character and a false `=` take 17% less, and the string
patterns that match 12% less. "match string (multiple clauses, not matching)"
went from 5.5 to 6.6 ms, which is what C and the single clause take: its code is
the same, and moved. On the M3 Max the mean of 69 rows is 0.993, with 8 to 11%
less for the same rows. The independent workloads, and THORN on both machines,
take the same time. The executable is 48 bytes smaller.

Still slower than in C:

- `=` on two strings of one length, 10 cycles against 6 on the M3 Max. The
  shared stub tests again the tags and headers that its caller just compared. A
  second way in would avoid it, for one more call sequence at each `=`.
- `write-byte` to a file on Linux, 14 ns against 8. The entry above on files
  without a lock has what was tried.

## A second way into the shared code for `=` (2026-12-28, Ryzen 5 5600X and Apple M3 Max)

The entry above left `=` on two strings of one length at 10 cycles against 6 in
the C runtime, since the shared stub tested again what its caller had just
compared. The baseline is `a80fed67`.

- **A second entry.** Where `=` gives a value, compiled code compares the headers
  itself. Two objects with one header now go straight to the comparison of what
  they hold. Where `=` is a test, compiled code goes to the stub at once, as
  before.
- **The pair of tags** that compiled code works out is handed over in a register,
  where the stub worked it out again. Pairs are tested first.
- **The error for a cyclic term** is raised by the stub. Each call had its own
  test and its own call for it. The request for that call is now the word before
  the return address, which nothing runs.
- **Lists.** Equal heads no longer take a jump, and the step counter counts down
  to zero, where it was compared with a number too wide for one instruction.
- **Alignment on x86-64.** The loop over a vector must lie in one cache line of
  64 bytes. The first version moved it across two, and vectors took 8% more. The
  second entry now starts at a multiple of 64, which puts that loop and the one
  over strings in one line each.

Cycles for each call on the M3 Max and ns on the Ryzen, less an empty loop. "Test"
is `(if (= X Y) ...)` and "value" is `(= X Y)` passed on:

| | M3 before | M3 after | M3 C | Ryzen before | Ryzen after | Ryzen C |
| --- | --- | --- | --- | --- | --- | --- |
| strings of 16 bytes, value | 10.9 | 7.7 | 9.4 | 4.5 | 3.9 | 2.8 |
| strings of 16 bytes, test | 10.1 | 8.1 | 9.5 | 4.1 | 3.9 | 3.7 |
| strings of two lengths, test | 8.0 | 4.9 | 4.5 | 3.5 | 3.0 | 1.5 |
| lists of three | 15.4 | 12.2 | 10.9 | 5.7 | 4.4 | 2.2 |
| lists of eight | 26.3 | 18.9 | 16.6 | 9.4 | 6.6 | 4.5 |
| nested lists | 45.7 | 43.3 | 42.4 | 12.4 | 10.7 | 14.2 |
| vectors of four | 18.0 | 15.2 | 23.9 | 5.5 | 5.0 | 7.8 |
| floats | 10.0 | 8.8 | 13.5 | 4.6 | 4.1 | 5.9 |

The code compiled for the eval cases is about 1% smaller, and the executable 100
bytes. In the benchmark suite, rows that compare vectors take 7 to 19% less on
the M3 Max, whose mean of 68 rows is 0.993, and 6 to 12% less on the Ryzen. There
the mean of 75 rows is 1.000, as three rows that compare a string with a number
take one cycle more. In the one taken apart, a literal integer, the loop runs the
same instructions as before, some now across two cache lines, and most other
shapes of that function take the same time in both. The independent workloads, and
THORN on both machines, take the same time.

**Far jumps.** On the Ryzen these times depend on `SHEN_JIT_MAX_HEAP`. The shared
stubs are mapped before the heap reserves its addresses and compiled code after,
so they are 192 GB apart by default and 3 GB with a limit of 1 GB. With that limit
every call to a stub and back takes about 1.2 ns less, before and after this
change. The suite takes 1.2% less, "string (short) prepend long" 15% and
`write-byte` 8%. The M3 Max shows no difference. The table has the default, and a
comparison should use one setting throughout. The next entry changes this.

A worker thread kept copies of the addresses of four stubs, which only the
builder's compiler reads. They are gone.

## Compiled code near the program on Linux (2026-12-28, Ryzen 5 5600X)

The entry above found that by default the heap's reservation of 192 GB lay
between the shared stubs and compiled code, and that a jump across it and back
took about 1.2 ns more than a short one. The baseline is `ff1a4266`.

Two ways were tried, each a few lines:

- **Reserve the heap before the stubs.** The suite's mean of 71 rows was 0.987. But
  the heap's size depends on the image and on `SHEN_JIT_MAX_HEAP`, which are read
  after the stubs are made, so startup would need another order.
- **Ask for addresses near the program,** as a hint to `mmap` for each slab. The
  mean was 0.986 in the same run, and rows that also call the runtime gained a
  little more. This one is kept.

The hint starts 1 GiB below the program, clear of the C heap above it, and moves up
with each slab. Linux loads a static program at the top of the other mappings,
where the space below is taken, so there it starts 16 MiB above. When the
addresses are taken, as after 1 GiB of compiled code or in a shared library below
which the heap lies, Linux picks others, as before. A build that left room for
only a few slabs passed the eval cases with the rest elsewhere.

ns for each turn of a loop on the Ryzen, with an empty loop at 0.72:

| | before | after | C |
| --- | --- | --- | --- |
| `=`, strings of 16 bytes, value | 4.6 | 3.8 | 3.6 |
| `=`, strings of 16 bytes, test | 4.6 | 3.6 | 4.4 |
| `=`, lists of three, test | 5.7 | 4.0 | 3.2 |
| `=`, lists of eight, test | 7.5 | 6.3 | 5.3 |
| `=`, nested lists, test | 11.6 | 10.1 | 15.0 |
| `=`, floats, test | 4.9 | 3.6 | 6.6 |

In the benchmark suite, "string (short) prepend long" went from 6.1 to 4.9 ms, with
C at 5.5, "string (long) prepend one" and "string (long) prepend long" take 14%
less, `write-byte` 16% and "vector equality (true)" 8%. The mean of 71 rows is
0.985. "absvector create (big)" took 3% more in the suite and the same alone.
THORN, stage 1 and type checking five libraries take the same time or up to 1%
less, and starting takes the same 2 ms.

macOS and Windows still choose where compiled code goes. On the M3 Max the
distance made no difference. Windows was not measured.

## What the Shen/0 compiler's code costs (2026-12-28, Apple M3 Max and Ryzen 5 5600X)

C is still ahead in some primitives, such as `str` of a string, `shen-jit.xxh64` of
a short key and `shen-jit.dict-remove`: over the fifteen cases measured here it
takes about 0.6 of our cycles on the M3 Max. On whole programs the order is the
other way: type checking the kernel's tests takes 308 ms on the Ryzen with C at
347, and printing and reading 126 with C at 139. The question was how much of what is
left comes from the machine code that the Shen/0 compiler makes. The baseline is
`78ce253a`.

These changes to the compiler were tried, and none is kept:

- **Fewer moves between registers.** A local is read last instead of copied first,
  and on ARM64 an access scales its own index and a shift joins the operation
  after it. The runtime has 1,652 fewer of its 78,294 instructions on ARM64. The small
  cases take the same cycles on the M3 Max and the same time on the Ryzen, and so
  do both programs: these processors rename registers instead of moving values.
  It took about 40 more lines.
- **More scratch registers on ARM64,** six or ten where there are three: no clear change.
- **Larger functions in place of calls.** Doubling the limit for functions that
  read or write a word adds 1.3% to the instructions. The small cases take 1 to 3%
  fewer cycles on the M3 Max, about what two runs differ by, and gain nothing on
  the Ryzen, and the programs take the same time.
- **Every function with its own exit,** where most jump to a shared one: 16 KB more
  in a runtime of 437, for up to 3% fewer cycles in the small cases.

Stepping through one call showed where the instructions are. Hashing 8 bytes takes
440, with 218 in C, and the checks of the two buffers are 131 of them, in thirteen
calls of five functions. `str` of a string takes 301, with 203 in C, in eleven
functions where C has six. Clang makes one function of most of these and
then drops what it has already tested. Doing that here would need an optimizer
over whole functions, which is too much for what is left. A primitive that
matters can be written with fewer calls instead.

That was done for the buffers. `pointer.base` and `pointer.size` each called a
function that read the header, and then read the object again. They now read
the header once and call nothing, which every primitive over bytes shares:

| | before | after | C |
| --- | --- | --- | --- |
| `xxh64`, 8 bytes, M3 Max, cycles | 77 | 67 | 25 |
| `xxh64`, 200 bytes, M3 Max, cycles | 137 | 127 | 56 |
| `write-bytes`, 16 bytes, M3 Max, cycles | 111 | 106 | 86 |
| `xxh64`, 8 bytes, Ryzen, ns | 28.4 | 23.6 | 9.2 |
| `xxh64`, 200 bytes, Ryzen, ns | 49.2 | 45.5 | 25.8 |

The other cases and both programs take the same time, and the runtime is 13
instructions smaller. The hashing loop itself is not behind by much: with 4,096
bytes C is ahead by 1% on the M3 Max and 10% on the Ryzen.

## Two regressions found by a review (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

A review of the work since 0.23 led to two mistakes in it. The commits that made
them now have the corrections, so "before" is a state that is not in the history.

- **Files open for input reached child processes on Linux.** The reader behind
  `read-byte` calls `open`, where `fopen` had been given a mode that sets
  close-on-exec. A program started by C's `system` had the file open. `lib/process`
  closes what it does not pass on, so its children did not. The static build adds
  the flag to every `open`, and macOS never set it for `fopen` either.
- **`=` on vectors with 256 nested values or more.** The shared stub had room for 256
  pairs of values still to compare. At the next one it handed the whole term to
  the runtime, which scanned the vector again from the start. Vectors of 256 to
  1,000 strings took longer than in 0.23.

The runtime already makes the list longer when it needs to, and keeps it so, but the
stub went on testing against the first size. The end of the list is now a word in the
VM's state, set where the list moves, so the stub's test is one comparison with
memory. Working the end out in the stub from the address and the size took 0.2 ns
more for each nested value on the Ryzen, at every length.

ns for each element of two equal vectors, best of 15:

| | M3 0.23 | M3 before | M3 after | M3 C | Ryzen before | Ryzen after | Ryzen C |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 100 strings | 5.8 | 2.5 | 2.5 | 4.7 | 3.2 | 3.2 | 4.9 |
| 256 strings | 5.6 | 9.6 | 2.4 | 4.4 | 10.7 | 3.1 | 4.8 |
| 1,000 strings | 6.0 | 6.1 | 2.3 | 4.4 | 6.9 | 3.1 | 4.8 |
| 100,000 strings | 5.0 | 4.9 | 2.4 | 3.8 | 5.7 | 3.1 | 4.8 |
| 100 lists of one | 3.2 | 2.1 | 2.0 | 2.0 | 2.5 | 2.5 | 3.4 |
| 256 lists of one | 3.1 | 5.3 | 2.0 | 1.9 | 7.7 | 2.4 | 3.3 |
| 1,000 lists of one | 3.0 | 3.4 | 1.9 | 1.9 | 5.0 | 2.4 | 3.3 |

The equality test now trims the heap now and then, which makes the list short again.
Without that, a stub that kept the longer limit passed every case.

A second review found that this made `=` slower in isolates on macOS. A worker that
ends there is kept for the next isolate, and its reset cleared the new word but kept
the list, so every nested value went to the runtime until the list next moved. On the
M3 Max, `=` on vectors of 10 strings took 7.3 ns for each string in every worker after
the first, from 2.4. The reset now keeps the word, and they take 2.4 again. The
results were right all along, so `publication.py` checks the word itself.

## Larger copies and small buffers (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

A survey of 227 small cases against the C runtime left two gaps by size that
little code could close. The baseline is `37de5fd1`.

- **`bytes->string`** copied a piece of up to 255 bytes itself and left longer ones
  to the general checks and allocator. The limit is now 8 KB, the largest object
  that is not allocated as a large one.
- **`fill-words` on x86-64**, which clears new buffers, used `rep stosq` from 16
  words, and that instruction is slow to start. From 4 to 255 words it is now a loop
  that stores 32 bytes a turn.

ns a call, best of 7 in each of 5 or 6 alternating rounds:

| | M3 before | M3 after | M3 C | Ryzen before | Ryzen after | Ryzen C |
| --- | --- | --- | --- | --- | --- | --- |
| `bytes->string`, 256 bytes | 22.9 | 14.7 | 10.1 | 29.7 | 18.4 | 14.7 |
| `bytes->string`, 1,000 bytes | 29.6 | 24.4 | 24.7 | 61.5 | 49.8 | 49.9 |
| `bytes->string`, 4 KB | 101.6 | 84.5 | 85.9 | 135.1 | 121.2 | 132.7 |
| `bytes`, 64 bytes | 10.0 | 10.1 | 7.5 | 15.2 | 14.5 | 11.1 |
| `bytes`, 256 bytes | 13.4 | 13.2 | 9.9 | 24.7 | 17.4 | 14.3 |
| `bytes`, 1,000 bytes | 27.3 | 27.0 | 21.7 | 50.6 | 37.0 | 33.2 |
| `bytes`, 2,000 bytes | 42.3 | 43.4 | 38.8 | 69.5 | 61.7 | 61.2 |

Loading libraries takes the same time on both. What is left of these gaps is mostly
the 2 to 5 ns that a call into the runtime costs, at any size.

### Rejected: comparing long strings four words at a time (2026-12-29)

`=` on strings and byte buffers compares one word a turn. A second loop in the shared
stub, of four words a turn from 256 bytes on, took 1,000 equal bytes from 41 to 23 ns
on the M3 Max and from 60 to 23 on the Ryzen. It cost shorter strings nothing: the
stub masks the header to get the type, and a mask that keeps the bits of the size from
256 up makes a long string fail the test for a short one. A test of the count before
the loop had cost up to 0.2 ns on the Ryzen.

It worked, and came out before it was pushed. `=` was already level with the C runtime
on strings, long ones that are equal are rare, and it took some 30 lines in the most
intricate function of the JIT and another mask in the ARM64 encoder.

## Storing an integer with `f32!` and `f64!` calls the runtime again (2026-12-29, Apple M3 Max)

For a day compiled code converted the integer itself, out of line. That record
of a slow path stood between a pointer's and the primitive's, and the pointer's had to
know when to skip it. It helped only untyped code that stores an integer as a float,
which nothing in the repository was found to need, so it is gone. Such a store takes
20 ns, from 1, where the C runtime takes 6. Storing a float is inline as before, at 1 ns.

Both came out in a review of what the speed work since 0.23 had added: 2% more lines
in the runtime, for 3 to 6% less time on the independent workloads on the M3 Max.

## The names of the word operations as text (2026-12-29, Apple M3 Max)

`shen-jit.word-op` and `get-time` tell names apart by comparing words, which were spelled
backwards in hexadecimal. They are now written `(packed-name "wshl")`, which a macro turns
into the same constants. Built with the same build id, which follows the sources, the
runtimes for all four platforms are the same byte for byte.

**Rejected: sharing the code of `objects.fresh` and `objects.zeroed`** again, which were
one function until the day before. With a function that finds the room, a byte buffer of
16 bytes takes 11.4 ns, from 10.6, and with a flag 11.7. It would save a few lines.

## Compiler rules that no longer did anything (2026-12-29)

A reviewer suggested looking for special cases of the Shen/0 compiler that later ones
had made useless. Each of about 130 rules in `lower.shen` and `allocate.shen` was
removed alone, and the runtime compiled for Linux arm64 and x86-64 and compared.

- **Eight changed nothing, in the runtime or the examples, and are gone:** wide stores
  for a loop that writes a word byte by byte, with its proof and encoders, UMULL for the
  product of two halves, which only the scalar XXH3 loop had used before NEON, word
  fields reached through a loop's register, a bound already known from a larger constant,
  a store of a byte without its conversion, a word argument set before an independent
  counter, and a move folded into a binding. Built with the same build id, the runtimes
  for all four platforms are the same byte for byte, also the closed, static, guarded and
  diagnosing ones.
- **About a dozen save up to 60 bytes each** on either processor. Without 11 of them
  together, loading six libraries and the tests of `=`, JSON and e-graphs took within
  0.25% of the cycles on an M3 Max. They stay: most shorten the examples too, and they
  were not timed on x86-64.
- **The second loop register on ARM64 stays.** It saves 260 bytes, and loading libraries
  takes 0.7% more cycles without it.

## An object type that does not exist has no words (2026-12-29, Apple M3 Max)

A first version of the work on `str`, `intern` and new byte buffers took type 0 for a string
in the function that gives an object's size, as it tested for a type up to that of byte
buffers. No object has type 0, but the image loader refuses a type that it does not know by
its size of 0, and so loaded a damaged image with one. The function tests for the two types
alone. The runtime is 6 bytes smaller than with one test, and 227 small cases take the same
time.

`values.py`, which compares this function with the C reference, found it. It is part of
`make test-legacy-shen0`, which CI runs only nightly and for a tag, so it showed a day
later, in the run for a release tag. `images.py`, which runs on every push, now has such an image.

## Small runtime functions merged into their callers (2026-12-29, Apple M3 Max and the Ryzen VM)

A C call, `channel.wait-any`, a name that is new to an isolate, `gensym` and a
dozen other small primitives took 1.2 to 3.7 times as long as in 0.21, apart from
`write-byte` on the M3 Max. The question was how much of that came from the runtime
being many small functions. The baseline is the commit before.

Stepping through one operation at a time on the Ryzen showed where the
instructions are. A C call takes 698, 592 of them in the runtime, and enters 20
functions there, against 220 and 153 in 0.21. Of what the runtime added, about three quarters are
calls, returns, saved registers and moves between registers. It is similar for
the other cases with a large difference.

The compiler already merged small functions, under limits on size, callers,
parameters and depth. Of 2,013 functions it kept 659 only because the
search for recursion gave up after 64 calls, and 378 of those had one caller. The old
rule also weighed a body before anything was merged into it.

**Kept: one rule.** A function is decided after those it calls, with their bodies
in place. One of ten units or less, about as long as the call, moves into
every caller. A longer one moves if its copies weigh up to 120 together. The
search for recursion always finishes. The parameter, depth and caller limits are
gone, with the special cases for functions that read a word, and the compiler
is 29 lines shorter. In ns, best of five rounds of `bench-operations`:

| | M3 Max: 0.21 | before | after | Ryzen: 0.21 | before | after |
| --- | --- | --- | --- | --- | --- | --- |
| call C | 7.4 | 27.0 | 17.7 | 16.2 | 36.5 | 27.8 |
| call C with a string of 7 | 13.0 | 40.5 | 30.5 | 20.3 | 52.5 | 40.5 |
| poll an empty channel | 11.9 | 29.4 | 25.0 | 16.0 | 38.8 | 34.8 |
| poll four, the last ready | 16.6 | 51.9 | 42.3 | 24.5 | 69.5 | 59.8 |
| new names in one isolate | 80 | 205 | 177 | 135 | 300 | 271 |
| receive 1,000 numbers, µs | 13.8 | 51.7 | 42.6 | 23.3 | 66.3 | 53.9 |
| `gensym` | 79 | 145 | 125 | 129 | 219 | 213 |
| XXH64 of 8 bytes | 8.0 | 19.2 | 18.1 | 10.8 | 25.5 | 22.9 |
| `write-byte` | 17.6 | 9.5 | 7.5 | 8.3 | 12.8 | 9.6 |
| `write-bytes` of 16 | 24.1 | 29.4 | 27.5 | 15.3 | 23.5 | 21.4 |
| catch a type error | 7.2 | 11.7 | 9.3 | 10.8 | 15.2 | 12.7 |
| `str` of a string | 8.6 | 12.6 | 11.5 | 11.6 | 17.3 | 15.7 |
| `str` of 18 digits | 16.1 | 22.0 | 20.7 | 24.6 | 30.7 | 29.4 |
| `dict-put` and `dict-remove` | 18.8 | 28.5 | 24.7 | 31.5 | 42.5 | 37.3 |
| a dictionary, by float | 10.1 | 14.9 | 13.0 | 15.6 | 19.8 | 18.7 |
| a buffer of 64 | 8.5 | 10.9 | 9.4 | 11.2 | 14.8 | 12.8 |
| `bytes->string` of 256 | 13.5 | 16.4 | 15.0 | 14.8 | 20.7 | 19.6 |
| `get-time unix` | 19.3 | 26.6 | 26.4 | 30.1 | 35.5 | 35.0 |

Rows that run compiled code alone did not move. The programs of
`bench-independent`, best of 15 rounds, take 1 to 4% less time, such as the kernel's
tests (134 to 132 ms, and 184 to 179) and the standard library's
installation (48 to 46, and 63 to 61). The code and its literals grow from
335,979 to 369,583 bytes on ARM64 and from 345,862 to 383,414 on x86-64, of the
524,288 that an image may have, and the macOS launcher by 32,801 to 1,837,655.
About 4,700 bytes of that are texts of messages that are now there more than once.
Compiling the runtime takes 0.53 s of CPU instead of 0.58.

What is left is mostly not calls. The runtime's part of a C call goes from 592
instructions to 483, with half the calls, against 153 in 0.21, and 218 of the
330 between them save registers or move values from one to another. For `str` of 18
digits it is 156 moves of 215, inside one long function, and `get-time` goes from
215 instructions to 203, against 100. Removing moves alone did not save time when
it was tried on 2026-12-28.

**Bindings and sequences weigh one.** They were free at first, as they rarely
take an instruction. A body of nothing else then weighed nothing however long it
grew, and in a chain of 20 functions that each call the next one twice it doubled
at every link until the compiler ran out of memory. Every node but a local or a
constant now weighs at least one, so the weight bounds the size, and
`flow.py` has such chains. The table above is from before this. The runtime is
2,301 bytes smaller on ARM64 and 3,426 on x86-64 than with free ones, compiles in
the same time, and runs the programs of `bench-independent` in the same time. Most
operations are within 3%. A C call takes 17.3 and 27.0 ns, and polling four
channels gives back a part of its gain, at 44.8 and 62.0, as does receiving
`[1 2 3]` on the Ryzen, at 488 ns from 432, against 579 before any of this.

Two other ways to stop the growth, on the M3 Max. A second limit, on the nodes of
a body, with bindings still free, needs more code, and a C call takes 18.5 to 20.3
ns. Higher limits on top of the charge gain a little more: with 12 and 140 in place of 10 and
120, receiving 1,000 numbers takes 39.5 µs from 41.8 and `write-byte` 6.7 ns from
7.3, for 10 KB more code on ARM64 and 17 on x86-64. With 14 and 160 the first takes
37.3, for 23 and 32 KB. Neither was tried on the Ryzen or kept.

Tried and left out, as means over the affected rows, before being 1:

- **Every function with one caller, however long.** The code is 4 to 8 KB smaller and most
  rows are slower, polling four channels by 30% on the Ryzen: the rare paths of a
  merged function make a hot caller save more registers.
- **A mark on a definition.** With small hot functions marked, 0.83 on the M3 Max
  and 0.85 on the Ryzen, for 115 KB more, as a mark also merges into cold
  callers. A mark on a hot caller that takes in all it calls gave 0.85 and 0.89 for
  22 KB, but nothing in programs. Both need someone to choose and maintain
  the marks.
- **Other limits.** 60 in place of 120 gave 0.89 and 0.93, and 200 gave 0.80 to
  0.82 and 0.86 to 0.87 for 30 to 55 KB more. The rule as kept gave 0.86 and 0.89.
- **Merging jump tables and bulk copies like other operations.** 7 KB more code
  and seven more tables on ARM64, for the same times. They weigh 64, so that only a single
  caller takes one.
- **Merging the leaves that cannot be substituted, and binding the computed
  arguments of a C call** to keep them off the stack: 1% or less, and up to 5%
  on C calls alone.

## What a constant argument settles (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

Merging small functions left three kinds of work in the callers that had already
been decided. An argument is often a constant, such as the kind of an endpoint or
the number of a slot, and the merged body still computed with it. A merged function
that ends in a test left a binding around the comparison, so its result was made a
boolean and tested again. And a leaf, which emission puts in place only where its
arguments are simple, was called wherever one was computed.

**Kept, all in `inline.shen`.** A constant argument sends the merged body through
the same pass once more. That replaces the names bound to constants, computes sums,
products and masks of `usize` constants, and drops the arm a constant test does not
take. Nothing that can fail or trap is folded. A binding around a test moves outside the
branch. A leaf with a computed argument is bound and put in place like any other
merged function, so most leaves need no code of their own any more.

Instructions of the runtime, and times against the commit before, best of 5:

| | ARM64 | x86-64 |
| --- | ---: | ---: |
| before | 87,722 | 117,037 |
| constants | 86,126 | 115,260 |
| and tests | 85,816 | 114,877 |
| and leaves | 85,757 | 114,856 |

| | M3 Max | Ryzen |
| --- | --- | --- |
| call C | 17.4, 16.5 ns | 26.5, 25.3 |
| receive 1,000 numbers | 20.0, 18.7 µs | 29.1, 28.2 |
| send 100 rows of 1,000 numbers | 1.80, 1.64 ms | 2.94, 2.71 |
| poll an empty channel | 24.8, 24.0 ns | 39.1, 33.9 |
| poll four, the last ready | 44.8, 44.5 ns | 62.5, 57.1 |
| `gensym` | level | 214, 198 ns |

Tried and left out: replacing a binding that only renames a local (1,656 fewer
instructions on x86-64, slower polls, and nothing beside the later change of the weights),
and summing chains of additions of constants (15 instructions).

## Arguments of a C call stay in registers (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

`ffi.call` pushed its target and six words to the stack, 16 bytes each, and loaded
them back into the argument registers. Now the ones that are computed are bound to locals
first, in source order, and the call moves them from there. The runtime goes from
85,383 to 85,075 instructions on ARM64 and from 114,422 to 113,226 on x86-64. A
C call takes 10.3 ns instead of 10.6 on the M3 Max and 15.7 instead of 16.6 on the
Ryzen, and polling four channels 39.5 instead of 44.5 and 53.6 instead of 57. The
entry on merging small functions had left this out as worth 5% on C calls
alone. The other bulk operations use it too rarely to gain: 3 and 7 instructions.

## A call to a leaf weighs one (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

The rule for merging says that a call to a leaf weighs one, as it takes about one
instruction. `weight` also counted one for the pair of type and value that holds
each argument, so that a leaf of two arguments weighed three. As the runtime reads
and writes memory through leaves, its bodies seemed about half again as long as
they are. The pairs of a leaf are now free. Any other call keeps the weight it had, two
and two an argument. The limits did not change, and every operation still weighs at
least one, which bounds the growth.

Over the 41 rows of the operations benchmark that run the runtime, the geometric mean
is 0.956 of the time before on the M3 Max and 0.964 on the Ryzen:

| | M3 Max | Ryzen |
| --- | --- | --- |
| XXH64 of 8 bytes | 0.80 | 0.88 |
| `bytes->string` of 256 | 0.86 | 0.91 |
| `str` of a string | 0.89 | 0.95 |
| receive 1,000 numbers | 0.89 | 0.93 |
| send 20,000 records | 0.89 | 0.92 |
| new names in one isolate | 0.94 | 0.89 |
| catch a type error | 0.88 | 0.94 |
| `write-byte` | 0.92 | 0.84 |
| poll an empty channel | 0.92 | 0.94 |
| call C | 1.03 | 1.04 |

The code grows by 3.7% on ARM64 and 3.2% on x86-64, and the macOS launcher by 14 KB.

Tried and left out: free pairs for every call (91,416 and 128,005 instructions, for no
further gain), limits of 8 and 100 with the corrected weights (gives back a part of
the gain), and moving the slow path of an allocation into a function of its own, which
the rule merges straight back.

## Register arguments for every private function of words (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

A private function with two to five word parameters took them in registers only if it
was a leaf or made a call other than to itself. A loop without calls that was no leaf
took them on the stack and kept them there, with a load and a store for each at each
turn. The condition predates register homes for the parameters of a loop, and is gone.

On ARM64 that alone made receiving a message 4 to 6% slower. `fragments.fields`, which
relocates the fields of each object, has five parameters, and the allocator had
three registers that need no saving, so a call for one or two fields saved five. The
compiler never used x7 and x15, which it now hands out too. No runtime for any
target had an instruction with either. Adding x4 and x5, which calls to C and to the
kernel use, gained nothing more.

| | M3 Max | Ryzen |
| --- | --- | --- |
| instructions of the runtime | 88,149, 87,778 | 116,696, 116,202 |
| receive 1,000 numbers | 15.9, 15.9 µs | 26.2, 24.7 |
| send 100 rows of 1,000 numbers | 1.42, 1.41 ms | 2.56, 2.28 |
| send 20,000 records | 3.81, 3.74 ms | 5.86, 5.46 |
| call C | 10.6, 10.35 ns | 16.6, 16.0 |
| `gensym` | level | 207, 188 ns |

The mean over the message rows is 0.963 on the Ryzen, best of 9 rounds, and 0.996 over all
rows on the M3 Max, best of 5.

After this and the other changes of the day the programs of `bench-independent` take 0.97 to
1.00 of the time before them, and 0.85 to 0.97 of that with 0.21. The numeric programs did not move.

## What a new name costs (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

A new name took 1.4 times as long as in 0.21 with `gensym` and twice as long in an isolate.
Traced side by side, `intern` ran 837 instructions with the C runtime and 1,623 here, and in an
isolate 1,169 and 2,214. Little of this was the same work in more instructions.

**Symbols are counted once when their table grows.** C counts the symbols when it adds one. So does
this runtime, but to double the table it also went through every symbol twice, once to
count them and once to insert them. The first pass is needed only for symbols that were added
without the table, as an image's are. The test of a name's characters made up to six comparisons
for each, and makes one for a letter now, on the distance from `a`. Reading the characters
through an address and not an index gained nothing and was left out.

**The program's areas record their last page.** Symbols and value cells are added one at a time.
C grew their memory in large steps. Here an area recorded only what was asked for as its capacity,
although the system had given it whole pages, so every new name went through the path that
grows it, about 150 instructions, to find that the page was there. It records all of the page
now. Doing this for every area made a worker's tables larger and its start 5% slower, so
only those of the program do.

**A name is hashed once, and joins the recent ones when found again.** An isolate looks for a name
in its table of recent names, then in the program's under the lock, and
hashed it for each. Every new name also took a place in the table of recent names. Most are
never looked up again, as those of `gensym`, and they drove out those that are.
Only a name that existed joins now.

| ns | M3 Max: 0.21 | before | counted once | last page | hashed once | Ryzen: 0.21 | before | counted once | last page | hashed once |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `gensym` | 87 | 123 | 112 | 112 | 101 | 150 | 201 | 195 | 183 | 166 |
| `intern`, 300,000 new names | 79 | 111 | 104 | 106 | 95 | 142 | 172 | 171 | 177 | 159 |
| new names in an isolate | 64 | 146 | 140 | 121 | 108 | 112 | 222 | 213 | 192 | 168 |
| `intern`, 200 old names | 30 | 30 | 30 | 30 | 30 | 39 | 44 | 44 | 44 | 44 |

What is left in an isolate is partly the table of recent names, which C did not have and which keeps
old names from taking the lock. Without it a new name takes 2 to 9 ns less. The other part is the lock,
which is recursive, as the collector takes it again: 8 ns for a round on the M3 Max against
4.5 for a plain one, which C had for names alone.

## Results computed where they stay (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

One instruction in five of the runtime moves a register to another, and up to a quarter of those
that the primitives execute, four to nine times as many as in the C runtime. To see what they
cost, the ARM64 compiler emitted every move twice: string to bytes took 12% longer, XXH64 of 8
bytes 12, a call to C 13, messages 11 to 14 and `str` of 18 digits 22. The programs of
`bench-independent` did not change. So a move is not free, although the processor can rename it away.

Over eight traced primitives, a fifth of the moves put a result into its register right after it was computed in x0,
and others brought the left operand to x1 or put it aside for a constant.

- A local on the left is read after the right operand has been computed, straight into the
  instruction. A rule that swapped the operands of some commutative operations did this for a part of
  the cases, and is gone.
- On ARM64 a shift, mask, sum or product puts its result into the register that will hold it.
  x86-64 has two operands, so there it would take the same number of instructions.
- The first field of a record is read without adding 0 to its address.

| | before | after |
| --- | --- | --- |
| instructions of the runtime, ARM64 | 85,656 | 83,888 |
| x86-64 | 114,116 | 113,322 |
| `str` of 18 digits, ns | 19.5, 28.8 | 17.3, 27.6 |
| call C with a string of 7, ns | 14.3, 21.9 | 14.1, 21.2 |
| `gensym`, ns | 92.5, 162 | 90.1, 165 |
| receive 1,000 numbers, µs | 13.5, 22.9 | 13.2, 21.4 |
| send 100 rows of 1,000 numbers, ms | 1.20, 2.13 | 1.17, 1.91 |

Other operations are within 2 to 3%, and so are the independent programs and the time to compile the runtime.

Tried and left out: `ubfx` for a shift and a mask together, which takes 327 instructions off
and no time.

**One build was slower than its code.** An intermediate step took 7% more cycles for messages, always,
with 1% fewer instructions. Moving the code by 4 to 600 bytes in front of ten functions did not change this, nor
did other data, and the addresses of the data were the same. With the same rule in any 15 to 90 of the 118
functions that it changes, the loss was gone, and it was gone with the next change. The
cause was not found. A loss like this in one build is no evidence against a rule. Compare
a few variants of it first.

## Loops of many words, and conversions without code (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

XXH64 takes 12.6 ns for a key of 8 bytes against 7.1 in 0.21, and 96 for 1,024 bytes against 56 on the M3 Max.
Both follow the same algorithm. Over a call with one short key the dispatcher runs 47
instructions and C's 48. Checking the arguments takes 158 against 80, as the
type, size, base and permission of a buffer each read its header, and hashing 101 against 47. Over long keys it was
the loop, and three things in it that the compiler does in general.

- A loop with more than five words read them from the stack at each step. On ARM64 it now gets up to
  eight in registers. A function that only passes them on gains nothing, as it moves each into a
  saved register and out again: with this for all functions `ffi.call` went from 11
  instructions to 24, and short copies took 2 to 4% longer. So it is only for functions that jump back to themselves.
- A rotation always went through x0. It can now read and write any register, as shifts do.
- `usize.bits-word.t` and the like take no code, but stood between a load and the operation that uses
  it, so no rule about neighbours applied. They are not recorded any more, nor is widening an unsigned value.

| ns a key | M3 Max: 0.21 | before | after | Ryzen: 0.21 | before | after |
| --- | --- | --- | --- | --- | --- | --- |
| one of 8 bytes | 7.1 | 12.6 | 12.7 | 9.2 | 19.5 | 19.3 |
| 1,000 of 8 bytes | 2.1 | 3.2 | 2.9 | 3.1 | 4.1 | 3.9 |
| 1,000 of 20 bytes | 2.4 | 6.2 | 5.3 | 4.1 | 6.1 | 5.9 |
| 1,000 of 64 bytes | 5.5 | 12.5 | 8.5 | 10.4 | 14.4 | 13.9 |
| 100 of 1,024 bytes | 56 | 96 | 45 | 82 | 99 | 99 |

ARM64 code shrinks from 83,888 instructions to 83,704. Other operations and the independent
programs are level.

Tried and left out: passing the two multipliers of a round to the loop over the last bytes, as the loop over
blocks has them. It saves eight instructions a step on ARM64 and no time, and on the Ryzen every length
took 2 to 16% longer.

"receive [1 2 3]" came out 8% slower in three comparisons on the Ryzen, where no code on its path
had changed but the offsets in a jump table. Over seven builds with the same message code its median went
from 263 to 278 ns, so a difference of this size in that row says nothing.

## Startup and saving against 0.21 (2026-12-29, Ryzen 5 5600X and Apple M3 Max)

`eval -e 1` takes 0.32 ms longer on the Ryzen than in 0.21, with 348 system calls against 110. That is the one
case that compiles no code. The rest starts sooner (best of 300 and 100, ms):

| | Ryzen: 0.21 | now | M3 Max: 0.21 | now |
| --- | --- | --- | --- | --- |
| `eval -e 1` | 1.51 | 1.84 | 2.25 | 2.26 |
| `eval -e '(+ 1 0)'` | 3.31 | 3.17 | 3.62 | 3.12 |
| `eval -e` with a definition | 5.41 | 4.89 | 5.11 | 4.31 |
| a script of two lines | 6.18 | 5.38 | 5.50 | 4.61 |

Restoring the image takes 0.11 ms of the 0.32, in the same passes over the same data as the C. Of the calls, about 100 map
memory for compiled code, twice for each of 20 slabs. Cutting the slabs out of one mapping of 4 MB took 100 calls off
and 0.03 ms, so it was left out. Ending without freeing anything saves nothing.

Saving took 1.75 ms to encode the image, against 0.51 in C, which copies the areas and then changes the
pointers in them. The writer looked up which fields of an object are values again for each
word, and wrote a word at an odd position as two halves, each read, changed and written back. Now an object's
values are one loop between two for its other fields, and any position takes a whole store. The images are the same, byte
for byte, also with pointers, streams, foreign functions, exceptions and buffers in them.

| ms, best of 200 and 80 | Ryzen: 0.21 | before | after | M3 Max: 0.21 | before | after |
| --- | --- | --- | --- | --- | --- | --- |
| save an image | 2.73 | 4.32 | 3.46 | 3.03 | 4.12 | 3.50 |
| save an executable | 5.10 | 5.95 | 5.11 | 4.97 | 5.33 | 4.71 |

## The fixed cost of hashing one short key (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

`hyperloglog.add-string!` took 26 ns on the Ryzen against 16.5 in 0.21, all of it in `shen-jit.xxh64` for one short key.
A call with no keys at all separates what goes before the hash. It runs 251 instructions against 156 in C. Versions that
stop at successive points show where its time goes (ns):

| | Ryzen | M3 Max |
| --- | --- | --- |
| 0.21, whole | 6.35 | 5.17 |
| dispatch, returning at once | 5.27 | 3.55 |
| and the checks of the types | 6.80 | 4.77 |
| and the checks of the ranges | 12.5 | 8.2 |
| and the division that the number of keys needs | 13.4 | 8.5 |
| and the loop over the keys, for none | 15.0 | 9.5 |

Dispatch is as fast as in C. The division and the loop serve several keys, so one key now skips both. C has the same
division, but its loop is part of the function.

| ns | Ryzen: 0.21 | before | after | M3 Max: 0.21 | before | after |
| --- | --- | --- | --- | --- | --- | --- |
| `xxh64`, one key of 8 bytes | 10.8 | 19.9 | 17.5 | 8.0 | 13.5 | 12.2 |
| `hyperloglog.add-string!` of `(str N)` | 33.2 | 43.2 | 40.5 | 25.0 | 35.4 | 33.6 |

What remains is spread over the range checks, which read the headers again, and over saving seven registers and
three values on the stack. No single part is worth more than a nanosecond.

Tried in the compiler for it, and left out:

- **Functions aligned to 16, 32 or 64 bytes.** No operation gained on both machines. The executable grows by up to 35 KB.
- **The arm that reports an error always second**, so that checks that hold fall through. XXH64 gained
  0.9 ns on the M3 Max and `pointer->bytes` 2, while dictionaries lost 0.7 to 1.1 there and the Ryzen was level.
- **Dropping a value from the stack without loading it** on x86-64. The call without keys gained 0.8 ns, one key 0.2, other
  operations nothing.

## Windows against 0.21 (2026-12-30, Ryzen 5 5600X)

The operations benchmark ran on Windows for the first time against the 0.21 release, with `NUL` in place of
`/dev/null`. Most rows keep the ratios of Linux on the same processor. Calls to C are a little faster than in
0.21, starting an isolate takes 83 µs against 91, and 311 against 567 where many are alive. Three rows were
slower for reasons of their own.

**Starting a process** took 8.1 ms and 5.8 in 0.21, and `--version` lost as much as evaluating `1`, so the time
went before the runtime began. The executable imported `CommandLineToArgvW`, and Windows loaded `shell32.dll`
and what that needs. Of two C programs that differ in that call alone, the one with it took 4.3 ms and the other
2.7. The C runtime had its arguments from the C library, and now ours has too, through `_configure_wide_argv`,
which keeps them, so there is nothing to free. Medians of 60 starts:

| ms | 0.21 | before | now |
| --- | --- | --- | --- |
| `eval -e 1` | 5.8 | 8.1 | 6.3 |
| `--version` | 5.2 | 7.5 | 5.7 |

**Large byte buffers in messages.** Each block of 256 KB or more had a mapping of its own since 2026-12-23, when
workers that send to the builder were measured. Sending the other way was not. There the worker soon frees each
block and `malloc` gives its pages out again, while a new mapping starts with pages to clear. Medians of three
runs, each the median of seven, in µs for each message:

| | 0.21 | mapping | `malloc` |
| --- | --- | --- | --- |
| 256 KB, one worker to the builder | 98 | 58 | 97 |
| from the builder | 8 | 54 | 7 |
| 512 KB, one worker to the builder | 201 | 90 | 212 |
| from the builder | 36 | 101 | 13 |
| 1 MB, one worker to the builder | 294 | 203 | 335 |
| from the builder | 27 | 189 | 37 |
| 256 KB, four workers to the builder | 48 | 33 | 49 |
| from the builder | 8 | 55 | 9 |
| 512 KB, four workers to the builder | 76 | 74 | 98 |
| from the builder | 14 | 101 | 21 |
| 1 MB, four workers to the builder | 112 | 136 | 112 |
| from the builder | 24 | 194 | 40 |

There and back `malloc` is about level with one worker and takes half to two thirds of the time with four. It is
also what the other systems use, so Windows no longer has a case of its own. Above 1 MB Windows gives each
`malloc` a mapping, and all three are level. A choice by size could not have both gains, since they lie at the
same sizes and the sender does not know who will free the block.

**`get-time`** takes 50 ns and 34 in 0.21. Windows gives the time as one number. The runtime splits it in the
parts that `gettimeofday` has and joins them again, with three divisions and a call back into its own code, so
that `get-time` is the same on every system. Left as it is.

## What keeping values across calls would gain (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

The hot operations still run 1.2 to 1.8 times the instructions that they ran in 0.21, so the question was whether the Shen/0
compiler needs another register allocator. It does not. Six operations, traced one instruction at a time on x86-64, show
what goes through the stack. A register is saved and restored by the function that uses it, and a value is spilled when
no register is left for it:

| x86-64 | Instructions | On the stack | Registers saved | Values spilled | With exact liveness |
| --- | --- | --- | --- | --- | --- |
| `str` of an integer | 286 | 59 | 18 | 6 | 279, 50 on the stack |
| XXH64 of 8 bytes | 373 | 67 | 10 | 9 | 366, 61 |
| `pointer->bytes` of 256 | 323 | 77 | 14 | 9 | 319, 73 |
| A call to C | 352 | 74 | 24 | 10 | 349, 69 |
| `dict-put` and `dict-remove` | 582 | 155 | 32 | 20 | 574, 146 |
| Polling four channels | 760 | 85 | 27 | 7 | 754, 78 |

On ARM64, with ten such registers instead of six, 4 to 11 values are spilled in the five of these that were traced, and
values that live across calls are in registers already.

**The allocator is imprecise in two ways.** It walks the operations in order, not by path. A value read in the last arm of a
dispatch seems to cross the calls of every arm before, and so takes a saved register. And it keeps its register
in the arms that never read it. Two changes were built to see what that costs:

- **Calls by path**, about 20 lines: remember the last call that reaches each branch, and join them where paths meet. 102
  functions save fewer registers on ARM64 and 54 on x86-64.
- **Exact liveness**, about 60 lines: walk the recorded operations backwards, and let two values share a register
  unless both are live somewhere. 132 and 66 functions save fewer, none saves more, and x86-64 code has 8% fewer
  accesses to the stack and 1% fewer instructions. ARM64 has 2% and 0.2%.

**Neither is worth it.** Most of the operations timed take 0 to 4% less with either, `write-byte` and catching a type
error 3 to 7%, and a few take that much more. Starting, loading and checking libraries, and mapping over
long lists take as long as before on both machines, within 2%. So neither was kept.

**The ceiling is low too.** With one and then two more pairs of registers saved in every function that saves any,
a pair costs 0.3 to 0.35 ns on the Ryzen and about 0.1 on the M3 Max. A call to C saves 12 pairs on its way, so
with none at all it would take 4 ns less of 16, and C saves registers as well. What is left of the gaps is in
the number of functions on each path, the moves between their registers, and the tests that each repeats.

XXH64 of 8 bytes takes 17 ns or 22 to 26 on the Ryzen from one build to the next, though none of them changed what it
runs. It depends on where other code puts it, so read that row over several builds.

## Names looked up again in an isolate, and what is left of a new one (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

[After the earlier work](#what-a-new-name-costs-2026-12-29-apple-m3-max-and-ryzen-5-5600x) a new name still took 1.3 to 1.6
times as long as in 0.21. The parts apart, medians in ns, with 100,000 different names:

| | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| The text, `(cn "zq" (str N))` | 17 | 15 | 13 | 20 | 18 | 20 |
| `intern`, new | 67 | 89 | 89 | 75 | 112 | 113 |
| `intern`, an equal string again | 29 | 25 | 26 | 30 | 29 | 29 |
| `intern`, one literal | 11 | 0.7 | 0.6 | 14 | 0.7 | 0.7 |
| `gensym` | 169 | 155 | 143 | 145 | 189 | 182 |
| In an isolate: the text | 16 | 12 | 11 | 20 | 19 | 18 |
| new | 95 | 203 | 200 | 116 | 170 | 162 |
| an equal string again | 34 | 95 | 76 | 33 | 81 | 70 |
| one literal | 8.5 | 0.6 | 0.6 | 11 | 0.7 | 0.7 |
| `gensym` | 160 | 323 | 294 | 197 | 283 | 254 |

New names in an isolate vary by 15% between runs on the M3 Max, so its columns before and now are of 15 runs there and the others of 5.
The text costs no more than in C. The rest is the name. A name that exists had not been timed in an isolate with so many of them:
it took two and a half times as long as in C. Two causes, both removed:

- **The shared table's search read the name of every symbol it passed,** to compare the lengths and then the words. The search
  of a VM's own table, and C, compare the hash first, which is in the symbol. Both searches now do, with one
  comparison of names for the two.
- **A name found again takes a place among the 1,024 recent ones.** To choose it, the runtime read up to four old symbols to see
  whether one was free. It now takes an empty place, or the first. A place whose symbol was collected
  is overwritten as any other.

Four isolates that make names together, a whole program, take 120 ms and not 136 on the M3 Max, where 0.21 takes 122, and 141 and not 144 on the
Ryzen, where it takes 102.

**What is left.** The algorithm is C's: a hash, a search, a second search under the lock in an isolate, a slot, a copy of the
name, five words and an insertion. Traced, a new name is 941 instructions against 498, and in an isolate 1,176 against 798. The search
of the recent names comes before all that, and C has none. It makes a literal cost 0.6 ns and not 11. In the main
program a miss there also searches the VM's own table before calling the runtime. Then the runtime searches it again. The rest
is spread over some twenty functions of 10 to 100 instructions, and the lock, which C had for names alone.

**What it is worth.** Loading `json`, `http`, `git`, `datalog`, `markdown` and `regex` makes 5,100 new names and calls `gensym` 41,000
times, from sources of at most 99,000 symbols. At the times above that is 4% of the 218 ms of CPU time it takes on the M3 Max, and the
difference from 0.21 is nothing there and under 1% on the Ryzen. All of it loaded in an isolate would lose 5 and 3% at most. 0.21 takes 247 ms.
Decoding JSON makes no names.

**Rejected:**

- **No search of the VM's own table before the call.** A new name takes 10 to 12 ns less, and one that exists twice as long: 54
  against 24 ns on the M3 Max, 62 against 28 on the Ryzen.
- **A table of bits for the characters of a name.** Not built: the test is as long as C's, which also looks for signs in a string.

## Hashing one short key, once more (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

`lib/hyperloglog/` is the same in 0.21 and now, so all of the difference is the runtime's. Medians in ns:

| | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| `xxh64`, one key of 8 bytes | 7.9 | 12.4 | 11.6 | 9.5 | 17.1 | 16.5 |
| one of 20 | 8.5 | 15.6 | 14.3 | 10.6 | 23.6 | 18.3 |
| one of 64 | 11.3 | 18.6 | 17.5 | 14.9 | 28.4 | 26.6 |
| eight of 8 | 26.0 | 40.8 | 36.8 | 31.1 | 47.4 | 46.7 |
| `hyperloglog.add-string!`, 8 bytes | 14.0 | 17.8 | 17.2 | 17.6 | 26.4 | 25.9 |
| the same, 40 bytes | 16.1 | 23.7 | 23.4 | 22.3 | 37.5 | 33.8 |
| `hyperloglog.add!`, a view of 8 | 17.1 | 21.2 | 20.8 | 21.5 | 31.0 | 30.2 |
| `hyperloglog.add-fixed!`, eight of 8 | 122 | 126 | 124 | 182 | 187 | 189 |

The gain is the [shorter way into a primitive](ffi.md#a-c-call-in-one-function-2026-12-30-apple-m3-max-and-ryzen-5-5600x). Whole programs that add strings take
165 ms and not 167 on the M3 Max, where 0.21 takes 148, and 209 and not 221 on the Ryzen, where it takes 205. Where the rest is:

- **The library adds little.** A string takes 5.5 ns around the hash in 0.21 and 5.3 now on the M3 Max, and 8.2 and 9.8 on the Ryzen.
- **Dispatch adds nothing.** Other primitives of byte buffers, such as `bytes->string`, take less time than in 0.21.
- **Each further key** of a batch takes 3.8 ns against 2.5 on the M3 Max, and 4.3 against 3.1 on the Ryzen. That is the calculation: two calls
  between functions, and constants loaded again for each use. It has the same five multiplications.
- **The rest, 3 and 5 ns, is before and after it.** Traced, a key of 8 bytes is 291 instructions and 34 taken branches
  against 216 and 19. The checks read the headers of the two buffers seven times and C's three, as one function in C gives an
  address and a length together.

**What it is worth.** Only `lib/hyperloglog/` hashes this way, one key at a time. A program that reads 20,000 JSON records and counts the different
addresses in them takes 1,146 ns a record on the M3 Max, of which adding them is 30. 0.21 takes 1,261. The 165 ms above are for a loop that does
nothing but make a key and add it.

**Rejected,** as no change gained on both machines:

- **A buffer's own bytes before a C pointer's** in `pointer.base` and `pointer.size`. The arm in line still jumps over the other.
- **The numbers decoded where they are used,** so that x86-64 keeps six values and not nine. 0.5 ns less on the Ryzen, nothing on the M3 Max.
- **A compiler rule for a test behind a computed binding,** eight lines. 0.4 to 0.6 ns less on the M3 Max, nothing on the Ryzen. With the
  change above, keys of 64 bytes and batches take 7 to 12% longer there.

## New code run as the bytes it replaced (2026-12-30)

On x86-64 Linux the decimal part of the differential test ended now and then with SIGSEGV or SIGILL, in dynamic and
static builds. CI ran it 155,780 times on `9e018772` and kept the core dumps. Three runs crashed, all among the 93,650
on an Intel Xeon 6975P-C. An earlier round had one more on that processor and one on a Xeon 8573C. About 81,000 runs on AMD
EPYCs in CI and 19,000 on a Ryzen 5 5600X had none.

In each dump the code in memory was right, and the crash lay in the newest block of its slab. Two zero bytes are
`add %al,(%rax)`, which adds AL to the byte at RAX. In each dump that byte was wrong by a multiple of AL, and the multiple
gave where the zeros began: 124, 64 and 18 bytes before the crash, each the start of an instruction. The
processor had fetched the block before it was written, and ran those zeros until it reached bytes fetched later.

Code is written through one mapping and run through another. Intel's manual asks for a serializing instruction between a
write and a fetch at different linear addresses, and there was none. `pages.sync` now serializes after every block and patch.
`sys.publish`, which is `isb` on ARM64, is `cpuid` on x86-64, and `membarrier`'s sync-core command does the same on the other
threads of the process.

- **`membarrier` alone is not enough.** Linux before 5.10 leaves out the thread that asks, returns at once in a process
  of one thread, and reports success. Stable 5.4 still does: on 5.4.0-216 it takes 39 ns, as a plain barrier does.
- **Only for code that replaces code that has run,** as the first attempt had it, misses all three crashes. In the earlier
  round a build with it crashed too.
- **Changing the protection of every new block** where Rosetta runs made loading `smt` take 194 ms instead of 158. Rosetta
  needs that only for code that has run, and it accepts `membarrier`. Where `membarrier` is refused, as a seccomp filter did in
  a test, every block takes that way.
- **`iretq` to itself** serializes too, in 30 ns against 545 for `cpuid` in the Ryzen's virtual machine, where the
  hypervisor handles `cpuid`. Not used: it fails under shadow stacks, and half a microsecond a block is little.

On the Ryzen the decimal test took 177 → 178 ms, and `make test-datalog`, which compiles far more, 10.17 → 10.35 s.

CI then ran the changed build 139,800 times without a crash. This is not proof yet: only 39,800 of those runs were on a Xeon
6975P-C, where the old rate gives 1.3 crashes, and none at all about once in four times.

`publication.py` now runs each new block at once, but it does not catch this. Without the change it passed all 6,936 runs on
those Xeons, at 20,000 new blocks a run. No test here fails without the change, apart from the one of `cpuid`'s encoding.

**Left alone: a system that refuses both `membarrier` and write access to the executable mapping.** Nothing reports it, and
other isolates may then run old bytes. The thread that publishes has run `cpuid`, so a program with one isolate is safe,
and stopping it or failing the publication would break it for nothing. With both refused by a seccomp filter on the Ryzen,
the decimal test and the isolate tests pass.
