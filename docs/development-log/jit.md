# JIT compilation, calls, registers and code layout

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Lowering rules, the collector and the kernel port have their own sections.

## Engine decisions

- **Make the Shen/0 builder the default launcher** (2026-12-22).
  Keep a separately named C seed for bootstrapping and differential
  tests. Building both roles once and installing the same bytes under
  the public names avoids a second release build and keeps closed saves
  identical across development and release. The default executable
  matched the staged builder byte for byte. Against C, the suite,
  stage 1, Datalog and collection took 0.938, 1.048, 1.010 and 0.913
  times as long on Apple ARM64. Linux ARM64 in Docker Desktop measured
  0.913, 1.051, 1.026 and 0.909 dynamically and 0.912, 1.093, 1.031
  and 0.916 statically. The bootstrap check regenerates stage 0 from
  the pinned kernel even in unpacked source distributions.

- **Build static Linux launchers in Shen/0** (2026-12-21, ARM64 in
  Docker Desktop and native x86-64 on Ryzen, against static C).
  Select the services before checking the program. Pruning leaves
  no ELF interpreter or shared library imports. The first attempt
  still pulled in the dynamic loader through native float calls.
  Disabling resolution there as well as in ordinary foreign calls
  removed the last import. Both targets reproduced their closed
  runner using the packaged host with an empty search path.

  Mapping every fragment separately took 134 ms against 20 ms for
  four ARM64 workers transferring buffers. Keeping 8 MiB per size
  class still cost 95 ms. Recycling up to 64 blocks per class through
  1 MiB kept a batch available across sends and receives. The median
  of eleven runs fell to 9.8 ms against 21.6 ms for C. The same test
  took 0.79 times C on x86-64. The cache can retain just under 128 MiB
  of payload across all sizes. Heap trimming frees it.

  Compare static to static for the suite, Stage 1, Datalog and collection.
  The ARM64 ratios were 0.917, 1.067, 1.047 and 0.909. On x86-64 they
  were 0.893, 1.023, 1.032 and 0.829. ARM64 Datalog varied near the
  1.05 limit. The first twelve pairs gave 1.056 and a fresh twelve gave
  1.041. The combined figure uses all 24 pairs. The seven-pair subsets
  reached 1.067 and 1.060. Moving the static services to the end of the
  manifest made no useful difference in six alternating comparisons
  with the same external image (1.039 against 1.038). Keep the platform
  services together.

- **Give freestanding Linux workers a thread pointer** (2026-12-21,
  Linux ARM64 and x86-64). The existing scalar worker hands the kernel
  a completion word. Use the same address for the new thread pointer
  and for completion, so the two architectures can exchange the order
  of those clone arguments without a second trampoline. The runtime
  requests the raw services explicitly and supplies the stack. Ordinary
  workers still have their isolation checks. A worker probe completed
  100 create, wake and join rounds on each architecture.

- **Make Rosetta translate rewritten Shen/0 code again** (2026-12-21,
  Linux x86-64 under Rosetta on macOS ARM64). Shen/0 writes code through
  one mapping of a memfd and runs it through another. Coherent caches need
  no flush on a processor (but it must
  [serialize](platforms.md#new-code-run-as-the-bytes-it-replaced-2026-12-30)), and Rosetta kept its translation of a reused
  block or patched guard, so loading Datalog failed with "expected 2
  arguments, got 2". Never reusing a block fixed the loads but left
  patched guards stale. Dropping execute access and restoring it crashed
  programs whose other isolates were running in the same pages. Adding
  write access to the executable mapping and removing it again works, and
  only code that replaces earlier code needs it. Loading `smt` took 180.7 ms
  against 181.3 without it, the median of 16 alternating runs. Under
  Rosetta `test-process`, `test-tree-sitter-api`, `test-change-map` and the
  address-space case in `tests/cli.sh` fail with the C launcher too.

- **Carry a closed runner in Shen/0 releases** (2026-12-21, macOS ARM64,
  against the full Shen/0 executable prefix). Selecting the role before
  reachability analysis lets the compiler drop the builder's call graph
  without maintaining a second source list. The Mach-O writer had ignored
  `--prune`. With pruning, the signed runner takes 299,328 bytes against
  365,408 for the builder. A 50,410-byte delta in each release launcher
  saves 66,080 bytes per closed program. The hosted Shen packer matched
  the C encoder on repeated data, varint boundaries and binary inputs.
  Comparing builds in two directories exposed absolute module search
  paths in the standard library image. Clearing those roots before saving
  made both executables byte-identical across the two builds. Startup
  supplies the installed paths again.

- **Separate bootstrap identity from the host** (2026-12-21, macOS ARM64,
  Linux ARM64 and x86-64, Windows x86-64, against the 0.21 C launcher).
  Reading the seed's image trailer made a new runtime claim compatibility
  with whatever ran the compiler. The independent build now takes a
  source-derived ID and computes the checksum of its own primitive names.
  Only differential builds request the C ID. With the C sources and vendor
  tree absent, all four builds derived the same ID. Each target reproduced
  its complete launcher byte for byte through generations B, C and D with
  an empty search path. The C recovery path also built in a separate tree
  without the Shen/0 compiler or runtime.

- **Build a second runtime in Shen/0** (2026-12-21, macOS ARM64,
  Linux ARM64 and x86-64, Windows x86-64, against the 0.21 C launcher).
  The hosted compiler checks the runtime and emits native executables.
  Each launcher compiles whole guest functions on demand with its own
  machine encoder. We grouped 75 namespace sections into 44 guest files.
  Building the sections separately in the same order produced identical
  images for each target. The suite took 0.921, 0.900, 0.893 and 0.889
  times the C elapsed time in that order. The default build still
  uses C. See the [runtime guide](../../src/runtime/README.md).

- **Keep implicit predicate branches** (2026-12-17, Apple M3 Max,
  macOS arm64, after the shared call decoder). Tried giving a Boolean
  primitive a false label instead of a destination in test position.
  Of 17,474 boxed branches in 1,559 bootstrap and 3,089 typed and loop
  definitions, 15,669 followed a primitive producing their operand.
  The JIT proved 15,355 eligible. Another 305 used other primitives
  and nine results were read on a successor. Handwritten code also depends
  on fusion. Of 16 boxed branches in 116 checked native installations,
  15 qualified. The 6,054 Datalog kernel installations in its tests
  used word branches and no boxed branches.

  The new instruction took bootstrap frames from 17,324 slots to
  17,160 in total and packed instructions from 329,195 to 311,348
  bytes, counting top-level bodies. Across two sets of 12 rotating
  rounds, keeping fusion too cut median bootstrap JIT CPU by 5% and
  requested allocation from 26.91 to 26.60 MB. It added 22 core lines,
  a second encoding, and work for the independent checker. Converting
  old pairs when loading added 19 lines over the baseline. It still
  needed both successors walked, skipped bodies with inline spans,
  and requested 3.88 MB of temporary storage across the new bootstrap.
  Neither gave a consistent improvement on applications.

  Dropping fusion saved 12 lines. It left the liveness walk for other
  uses, including eliminating stores. On the original bootstrap the
  SLJIT trace grew 42%. In two sets of 12 rounds the existing native
  list sum over 100,000 elements 120 times took 11.6–11.7 ms against
  6.2–6.3 ms. Writing the new branch by hand recovered 6.3–6.4 ms.
  Loading Datalog on the same packed bootstrap image took 81–82 ms
  against 67 ms with either alternative that dropped JIT fusion.
  Construction cannot fix code already packed. This comparison used
  a common build identifier, without changing the image policy.
  Both bootstrap hosts agreed on the experimental files. The eval
  cases needed one expected pair of inline lengths shortened by two.

- **Read the six call forms in one place** (2026-12-17, Apple M3 Max,
  macOS arm64, after inline selection moved to the lowerer builder).
  Compared a temporary call record with separate inline queries for the
  window, target, kind and count. In 16 rotating rounds the record moved
  bootstrap and typed compilation CPU by +0.01% and +0.47%, the queries
  by +1.14% and −0.38%. Kept the record to share the operand positions,
  including the indirect call with no arguments that still reads the
  procedure. Knowing the target kind also made a separate classification
  of open and sealed self calls unnecessary.
  - Reading the first operand role to locate the window moved the C
    primitive dispatcher by 64 bytes in this build. Two string prepend
    rows and two exception rows slowed by 4–8% in isolation. Swapping
    only the closed builder object between builds moved the slowdown
    with it, even though these rows never run the builder. Reading the
    existing flow field to skip the destination on returning calls kept
    all four within 0.4% across 16 pairs. No padding or alignment change.
  - With that version, over 36 pairs compilation CPU moved by −0.72%
    on 1,559 bootstrap definitions and −0.45% on 3,089 typed and loop
    definitions. All 49,256 allocation requests and 91,477,103 requested
    bytes agreed. Packed bytecode and normalized SLJIT emission matched
    throughout, including emission with primitives forced through C.
    Across 20 pairs, two million calls of each of the six forms took
    within 1.1% of the previous time. No consistent application change.

- **One incoming state per bytecode edge** (2026-12-17, Apple M3 Max,
  macOS arm64, against the build after global slot recycling was removed).
  Two installed bodies read field zero
  of a two-field struct from a one-element vector without raising.
  One jumped back to an ordinary label after replacing the vector.
  The other branched around the longer allocation with a dynamic
  `shen-jit.arity?`. Only C took that edge. In both cases the JIT
  had already emitted the label using only the other path's length.
  Seed backward targets and handlers with an empty state and record
  a fused branch once, even if all its jumps come later. Emitting
  slow paths used to merge an empty register cache into a label after
  reloading it, changing the reloads for subsequent paths. Now the
  label stays fixed. Comparisons that branch before calling C already
  have the right registers.
  - Tried shared operations over the pair bitmap and vector lengths,
    then one 16-bit fact per slot. The latter saves eight bytes per
    label and a move copies a single fact. One check serves constant
    vector reads, stores and struct reads. Capping lengths at 63 for
    one byte per slot saved another 1.4 MB over 4,650 definitions but
    lost checks the JIT could omit on longer vectors, with no clear
    application gain.
  - In 20 rotating rounds, compilation CPU for 1,561 bootstrap and
    3,089 typed and loop definitions went from 15.43 to 15.43 ms and
    36.76 to 36.28 ms. Same 49,274 allocation requests, 174,856 fewer
    bytes. In 48 alternating pairs median native sizes changed by
    less than 0.01%. Normalized emission changed only cache reloads
    in 70 bodies. Forced through C, all matched.
  - Twelve alternating pairs on repeated field reads, list walks
    and string branches were within 1% by paired median. Independent
    workloads apart from 4 ms startup were within 2%. No general
    speed claim.

- **Fixed-width float accesses with tagged indices** (2026-12-17,
  Apple M3 Max, macOS arm64, against the build after sharing frozen
  variable analysis). The loader expanded `float-load` and `float-store`
  into six and seven words so that an error could dispatch the primitive.
  A store even repeated the memory operand to fill the value slot. Both
  now take four words, like their word-indexed counterparts. Only
  `closure` and `prim` have counted operands. All 116 opcode rows now
  give the fixed count through the length of their role string. Using
  that count directly in the JIT and keeping a second byte table were
  within 0.1 percentage point of each other on the main compilation
  corpus. Removed the second table.

  Tried rebuilding the primitive instruction while emitting the slow
  path, passing the tagged index through the word error helper with a
  special mode, and calling a separate helper taking the memory and
  tagged index. The last needs no mode and preserves the primitive's
  error order even for an out-of-range store to read-only memory.
  It also produced the smallest error paths. For 2,000 copies of a
  function with two loads and two stores the respective median native
  sizes were 1,603,584, 1,507,328 and 1,475,264 bytes against 1,603,584
  before. The packed function shrank from 42 to 28 bytes. In 16 pairs
  JIT CPU time fell 4.2% and allocation requests fell from 35,238,000
  to 34,946,000 bytes.

  The 4,724 definitions in the regular corpus had no such accesses.
  Their packed instructions matched exactly, as did the SLJIT operations
  after normalising addresses, both normally and with primitives forced
  to C. Median paired compilation time changed by −0.8% and allocation
  stayed at 57,832 requests for 127,681,880 bytes. The encoding change
  requires image format 8. The loader rejects a different version
  even when both builds carry the same identifier.

- **Whole-function baseline JIT on SLJIT, no interpreter** (2026-11-01, design). Every function compiles at first
  entry and `eval-kl` takes the same path. No mixed execution, since mixed calls are what limited the baseline
  tier of an earlier bytecode VM.
- **Left out of the design** (2026-11-01): tracing, LLVM or Cranelift, a C compiler at run time, on-stack
  replacement, speculative inlining, general deoptimisation, cross-block SSA, global register allocation. Lazy
  basic block versioning only if a workload shows repeated checks dominating. Copy-and-patch and an operation
  generator stay open only if a complete implementation proves simpler than SLJIT with handwritten emitters.
- **Canonical frame slots** (2026-11-01, design). They let the collector scan the stack with no root maps, so
  registers below only cache slots or are written back before anything that may collect.
- **Rejected: a register allocator** (2026-11-01, estimate). Matching the earlier prototype on every row was
  estimated to need one, outside the size goal. That prototype's registers rest on thousands of lines of CFG,
  liveness and root maps; its own trials rejected registers across calls (code grew 18.9%) and promoting every
  local (one loop 0.016 to 0.014 s, another 0.025 to 0.033 s). On 2026-11-04 the campaign read 0.70 of its time
  open (M3 Max).

## Calls

- **Convention gates** (2026-11-01, M3 Max, generated `fib`). Sealed call site 12 instructions, open 15, entry 6,
  return 3, within the design's limit of about 15 for a caller. Before any optimisation, against Shen/Scheme 0.52:
  `fib` 30 6 against 4.4 ms, `nrev` 166 against 72 ms.
- **Where the time was** (2026-11-01, M3 Max). A call cost 1.1-1.4 ns against 0.8-1.0 in Chez, while four chained
  additions cost 1.3 ns each against 0.44, each value going to its slot and back.
- **Tail-call arguments computed in place** (2026-11-01, M3 Max, campaign). An unchanged one costs nothing. Open
  0.93 to 0.85 times Shen/Scheme, sealed 0.89 to 0.77.
- **First argument in CACHE as well as its slot** (2026-11-02, M3 Max, A/B). The callee read back what the caller
  had just stored. List rebuild 11.3 to 5.9 ms (Shen/Scheme 5.3), `append` 11.1 to 6.2 ms (4.3), realistic
  pipelines and VMs 11-13% faster, canonical 0.984.
- **Dynamic calls with all their arguments at once** (2026-11-02, M3 Max). A lambda returning lambdas, lowered at
  run time, got a second entry taking all parameters: `lambda with many arguments` 14.9 to 2.5 ms (Shen/Scheme 6.5,
  earlier prototype 7.8). Image +6.8 KB; entries in stage 0 code would have cost 35 KB more.
- **Calls through `fn`** (M3 Max). Sealed F is a direct call (2026-11-01, campaign: 3.1 ms against 23.8 open). A
  cache per call site for open F was deferred, as `put` would have to invalidate it. An inline arity test replaced
  it (2026-11-03): `cross-unit-global-unary-ordinary` 18.1 to 2.7 ms (earlier prototype 1.7).
- **Leaf code skips the stack check** (2026-11-03, M3 Max, A/B). A frame of at most 64 words runs inside what its
  caller reserved; code calling only in tail position skips it too, unless compiled once the REPL catches Ctrl-C.
  With results only the next instruction reads left unstored: returning calls 0.80-0.92 of their time, canonical
  0.998 open, 0.962 sealed.
- **Rejected: calls and returns through `blr`/`ret`** (2026-11-03, M3 Max). A callee reached from one of two random
  sites cost the same as from one: 69 and 70 ns at 16 random branches, 188 and 188 at 64, as C with `bl` and `ret`
  (67 and 69, 168 and 168). Other CPUs may differ.
- **Rejected: entering past the arity check; open calls patched to jump straight to the callee** (2026-11-03, M3
  Max). A build with no arity check timed `fib` and call-heavy loops the same, and a call too large to inline costs
  1.5 ns open against 1.6 sealed. What sealing gains is inlining.
- **Rejected: a second argument in a register** (2026-11-03, M3 Max). An accumulator passed second took 1.89-2.03
  ns per call open against 1.80 as the first argument, and sealed 1.70 against 1.88. Entry loads of later arguments
  hold 2 of 3,262 samples of the realistic VM.

## Sealing and inlining

- **Sealing** (2026-11-01, decision). Kernel functions are always sealed for user code; user code only with
  `--seal`. Redefining a sealed name raises. A sealed call to an undefined name binds on first call, so no file
  grouping is needed. Programs that redefine their own functions cannot run sealed.
- **Inlining small sealed callees** (2026-11-01, M3 Max, campaign, with sealing). At most 15 nodes, depth 2. Open
  1.00 to 0.93 times Shen/Scheme, sealed 0.89; `realistic-call-heavy` 0.119 s open against 0.073 s sealed
  (Shen/Scheme 0.068). Preparation up to 1.7 times slower sealed.
- **Rejected: an inline limit of 40 nodes** (2026-11-01, M3 Max). Image 1.24 to 1.72 MB, kernel suite 0.40 to 0.47
  s. `<-vector`, at 18 nodes, was split to fit instead (2026-11-02: 6.7 to 2.1 ns under a quiet handler).
- **Slot sharing for `let` of a variable** (2026-11-01, M3 Max). Each inlined level added two dependent moves per
  argument: sealed `realistic-call-heavy` 0.29 s against 0.12 open, then 0.073 s with sharing.
- **Open self tail calls, three steps.**
  - 2026-11-02, M3 Max, A/B: compare the cell with the running closure before testing its tag. Control loops 0.80
    to 0.67 ns, canonical 0.966. **Rejected:** taking the compare's own branch back, which saved 0.1 ns in
    allocating loops (canonical 0.948) but made a loop whose `=` called C take 5.4-6.6 ns instead of 3.9 at most of
    24 code addresses.
  - 2026-11-03, M3 Max: no check on arm64. The loop jumps straight back, and a redefinition rewrites that branch to
    the call through the name. Control loop 0.63 to 0.52 ns. **Rejected:** SLJIT's rewritable jump, four moves and
    an indirect branch, slower than the check.
  - 2026-11-03, Ryzen VM, A/B: the same on x86-64, with open inlining's guards. Open 0.931, sealed 0.999,
    `realistic-call-heavy` 0.45.
- **Open code inlines small callees** (2026-11-03, M3 Max, A/B). Behind a nop that a redefinition patches into a
  branch to the call. A small call 1.4 to 0.76 ns, a mutual tail call 1.05 to 0.54 ns, as sealed;
  `realistic-call-heavy` 0.48, other drivers 0.845. Bodies that make closures inline too: `closure allocation` 3.1
  to 2.1 ns (Shen/Scheme 2.39, earlier prototype 2.49).

## Registers and caching

- **Last result in a register** (2026-11-01, M3 Max, campaign). Results are still stored. Open 0.79 to 0.77 times
  Shen/Scheme; the realistic VM 1.63 to 1.27 open and 1.25 to 1.03 sealed; four chained additions 2.8 times faster.
- **Heap pointer in a register** (2026-11-01, M3 Max). Each `cons` waited on the one before through memory.
  `reverse` 7.0 to 4.6 ms (2.70 to 1.79 times Shen/Scheme).
- **Known pairs** (2026-11-01, M3 Max). A bit per slot, set where `cons?` falls through, so `hd` and `tl` skip the
  tag check. List patterns 7-20% faster. Kept across labels from 2026-11-02.
- **Known pairs through register code** (2026-11-17, Apple M3 Max at load 2 to 4, against the commit before). They
  were dropped after every instruction that was not one of those that keep CACHE, so in typed register code a `tl`
  after a `fix-` and a `word-box` tested the pair again. Now only a call, tail call, return, handler push, jump or
  loop head ends them, and a `float-box` or `word-box` into a slot drops that slot's; nothing else in register code
  writes a slot. Typed `take` over 5,000 fixnums 26.1 -> 24.9 ms, merge sort of 20,000 61.6 -> 59.4, twelve
  alternating rounds, minimums 2% lower; the rest within noise. `tests/native.shen` boxes a word over a slot known
  to hold a pair and reads it with `hd`, which crashes if the slot's bit stays.
- **Known struct lengths** (2026-11-17, Apple M3 Max at load 3 to 4.7, against the commit before). A struct's reader
  is `shen-jit.struct-ref`, element K of a struct of N elements: `<-address`, but testing that the value is a vector
  at least N long, so the JIT keeps, per slot, the least length found, as it keeps known pairs, and the struct's
  other reads of the slot are one load. Not the tag, which a prototype tested and which cost open code, where each
  call of a reader runs its body, 6 to 20% ("Struct reads checked once per value", under "Modules and typed
  programs"). A vector shorter than its struct now raises at any field, `struct: X is shorter than its struct`. Ten
  alternating rounds: untyped and sealed, four fields of each of 1,000 structs 10,000 times 36.7 -> 29.1 ms, building
  a buffer 48.8 -> 45.4, views 118.7 -> 114.6, a view's length 12.7 -> 11.2, copies 76.4 -> 73.9; open code, JSON,
  HTTP and typed code within 2%. Typed code keeps `shen-jit.field`. **Found on the way:** `src/lowerer/tokl.shen`
  gave the host no arity for `shen-jit.tagged?`, so the typed predicate, a struct's helper, was compiled to a call
  through `fn`, one argument at a time, in every typed test of a struct's kind and pattern of a union; with the
  arity, a typed match over 1,000 shapes of a union of two structs, 2,000 times, 58 -> 5.7 ms.
- **Loop registers, modelled first** (2026-11-02, M3 Max). Hand-written arm64, slots against registers: control
  loop 0.554 to 0.50 ns, `absvector-read` 1.07 to 1.05 ns, `reverse` 1.17 to 0.79 ns only with no frame stores in
  the loop. Counting loops gain 2-10%, not worth the 200-300 lines first estimated.
- **Loop registers, narrow version** (2026-11-02, M3 Max, A/B). Code looping through a self tail call, with no
  handlers and no calls but tail calls, keeps slots from 2 up in registers (frames up to 8 slots on arm64, 4 on
  x86-64), written back before C may collect or raise. About 70 lines. Canonical 0.981 open and 0.978 sealed, other
  drivers 0.991 and 0.973. Slower: `shen.sysfunc?` 11-15%.
- **What the model missed** (2026-11-02, M3 Max). `reverse` of 1,000 elements got slower run directly (1.6 to 1.8
  ns), though the same machine code ran at 0.82 ns in the model. A list surviving a copy was scattered: a scattered
  model list took 1.64 ns in registers and 1.63 in slots. The fix went in the collector.
- **Store-to-load layout** (2026-11-02, M3 Max). With values in slots, the control loop takes 0.55, 0.67 or 1.48 ns
  depending only on where a parameter's load sits after its store. Loops in registers do not vary.
- **Rejected: fewer instructions in `reverse`** (2026-11-02, M3 Max). Operands straight from CACHE (4 fewer) and
  `cons` moving the heap pointer first (2 fewer) read 1.001 and 1.013 overall. Keeping the next call's value in
  CACHE instead of the last result made `reverse` 12% slower.
- **Rejected: `(tl X)` computed after `(cons (hd X) Acc)`** (2026-11-08, M3 Max). In a self tail call
  `(rev (tl X) (cons (hd X) Acc))`, `tl X` goes to a temporary and is moved into X's slot after the `cons`, which
  still reads X. Computed last, it could go straight there, legal where X is known to be a pair. Modelled first
  with `lib/native.shen`, the lowerer's own code for a 1,000-element reverse against the same code with `tl` last and
  no move, 200,000 runs, three alternating rounds: 4.13-4.14 to 3.93-3.94 G instructions, but 0.97-0.99 to
  1.04-1.07 G cycles, 0.23 to 0.25 s. Taken early, the load of the next cell overlaps the `cons`; taken last, it
  delays the next round's tests. The JIT's order is the better one, so the lowerer was not changed. Other CPUs may
  differ, and a loop whose arguments make a call between them was not measured.
- **Dead stores in pattern tests** (2026-11-02, M3 Max). A general "dead after one read" was deferred on
  2026-11-01: slow paths would have to store first, and the collector would not see the value. The narrow form
  skips a store only before a fused test with no slow path after which the slot dies. A/B: list pattern rows 38-46%
  faster, canonical 0.99 open and 0.984 sealed.
- **List walking** (2026-11-03, M3 Max, A/B). In register loops, moves, constants, `hd` and `tl` write straight to
  the slot's register, and `cons` tags into its destination. `reverse` of 32 items 33.0 to 25.2 ns (Shen/Scheme
  25.9, earlier prototype 29.3); canonical 0.97 open, 0.973 sealed.
- **Rejected: registers for all tail-calling code** (2026-11-03, M3 Max). Five eval cases failed, and the 12-clause
  list pattern took 1.25 times as long, as such code keeps nothing in CACHE.
- **Rejected: spare registers as copies of slots read** (2026-11-03, M3 Max, A/B). About 70 lines of state. A
  nested pattern's late mismatch 0.92-0.99, 12-clause pattern 1.00, canonical 1.007 open and 0.996 sealed.
- **Rejected: new closures and `symbol-kind` results in CACHE** (2026-11-03, M3 Max). Closure creation 3.0 against
  3.0 ns, `variable?` 1.04 against 1.05 ns.
- **Loop registers past fused tests' slots** (2026-11-03, Ryzen VM, A/B). A top slot holding only a fused test's
  unstored result no longer counts. x86-64 has two loop registers and the control loops were one over: 0.67 of
  their time (0.065 to 0.043 s), canonical 0.984.
- **Type tests leave the value in CACHE** (2026-11-03, A/B). Five lines. Ryzen VM 0.98, `nested list pattern
  (matching)` 0.56 (12.6 to 7.1 ms, Shen/Scheme 0.52 there 8.0); M3 Max 0.993, the same row 0.93.
- **Rejected: `hd` and `tl` loading straight into CACHE** (2026-11-04). No gain on the Ryzen VM, and on the M3 Max
  patterns of 16 and 24 elements took 1.2 and 1.5 times as long.
- **List walks are not bound by dependent loads** (2026-11-04). Corrects an earlier conclusion: walking a pattern
  takes 0.20 ns per element on the Ryzen VM and 0.14 on the M3 Max up to 12 elements, about one cycle.
- **Four loop registers on x86-64 outside Windows** (2026-11-05, Ryzen VM, in alternation with the build before, best of 3 to 5). `r11` and `r10`, which only
  code written by hand used, hold slots too, as Windows already had four, and wait in the frame around a call to C that keeps them live. About 15 lines net. Kernel rows 0.940, from 0.402 to 0.377
  of Shen/Scheme 0.53, others 0.930. `reverse (32 items)` 0.77, level with Shen/Scheme, `list traversal` 0.74, `list membership` 0.67 to 0.71, many literal and type tests 0.75, `compile pipeline` 0.978,
  `bytecode VM` 1.00, as `exec` makes real calls. Workloads never used for tuning 0.94 to 1.00. The slower rows checked were placement. Alone, with the code shifted by 0 to 8 definitions: `match list (single
  clause, not matching)` 1.00 (1.33 in the suite), `allocating recursive call` 0.93 to 0.96 (1.06), `recursive list rebuild` 0.92 to 1.13 (1.10), and `reverse` 0.74 to 0.76. `literal float equality (false)`, 1.24, was not timed alone.
- **Rejected: registers for only some of a loop's slots** (2026-11-05, Ryzen VM, one binary switching policy, in alternation, against all or nothing, best of 3 to 5). Of the kernel suite's 30 loops that call nothing, 18 miss the four registers,
  13 of them by one slot; of the benchmarks' 55, 18 miss. Any slot could take a register, about 50 lines. Slots used most, by count of instructions: kernel rows 1.000, others 1.002, `match list (single clause, matching)` 1.55, as such code keeps nothing in CACHE. The first
  slots: 1.011 and 1.010, `match list (multiple clauses, matching)` 2.02. Those used most, only in frames of up to 6 slots, to leave big patterns alone: 0.995 and 0.996, `bytecode VM` 0.95, its `env-lookup`, but `compile pipeline` 1.04. Up to 5 slots: 0.999 and 0.999, `bytecode VM` 1.00, `compile pipeline` 1.04. Workloads
  never used for tuning 0.97 to 1.00. No net gain for the code.
- **Slots are not slow on Zen 3** (2026-11-05, Ryzen VM, hand-written chains). A store and a reload of the same slot add nothing to
  a chain of additions at any base register, 0.216 ns a link with or without them, and about one cycle when the frame pointer
  moves between them, as across a call, 0.432 ns. So `rbx` as the frame pointer costs nothing against `rbp`.

- **Two more registers for results read again soon** (2026-11-06, Apple M3 Max and Ryzen 5 5600X VM, A/B against the build before, alternating). S4 and S5 hold slots read within 8 instructions, or what CACHE held when it changes, in code with no homes and no raw values; every slot is still written. Found chasing `--seal` on `bytecode VM`, where `exec` stores a part of a pattern and reloads it a few instructions on.
  - **Alone, 10^6 runs at depth 9, best of 7.** M3 open 0.551 to 0.535 s, sealed 0.587 to 0.535, so sealing no longer costs anything there; Ryzen open 0.863 to 0.777, sealed 0.838 to 0.755. A 10% gain on the Ryzen was not expected, as a slot's store and reload alone cost it nothing at any base register, and what gives it there is not known without counters.
  - **Suite.** M3, 3 rounds at 10 times the run counts: open 0.99 over 85 rows, VM 0.96, pipeline 1.00, no group slower; sealed 1.00, VM 0.91. Ryzen, 2 rounds: 1.00 over 87 rows, VM 0.90, pipeline 0.98, control flow 1.02, patterns 1.03. Results match on every row.
  - **Independent.** M3 0.95 to 1.01, the kernel suite 1.00 and THORN 0.98 to 1.00; Ryzen 0.97 to 1.00. No compile-time cost shows.
  - **Slower rows, on the Ryzen.** `match list (single clause, not matching)` 1.33 is placement: its hot path is the same instructions, and with the code moved by nops that run only on entry it reads 64.8 or 86.4 ms by offset, 64.8 before. `shen.<-dict` with a missing key 12.5 to about 13.4 ms, 12.7 to 13.9 by offset, may be a small real cost on a path that raises.
  - **Two bugs on the way, which the eval cases caught at once.** A result loaded through a kept register that CACHE was about to move into, and a call's result moving CACHE, which by then is the callee's. Passed after: fast tier, `make test-differential` also under `SHEN_JIT_GC_STRESS=1000`, the stress suites, `make test-x86`.

- **Kept registers across labels** (2026-11-06, Apple M3 Max and Ryzen 5 5600X VM, A/B against the commit before, alternating). A label keeps what all the ways into it agree on, as CACHE does, instead of dropping them.
  - **Alone.** `bytecode VM` depth 9: M3 open 0.536 to 0.516 s, sealed 0.532 to 0.494, so sealed now leads open as it should; Ryzen open 0.777 to 0.739, sealed 0.766 to 0.722. `compile pipeline` depth 7, M3: open 0.1307 to 0.1293, sealed 0.1288 to 0.1256.
  - **Suite.** M3, 3 rounds: 1.00 open and sealed, VM 0.98 and 0.95, pipeline 1.00, results the same. Ryzen, 2 rounds: 0.99, VM 0.96, pipeline 0.96. Independent: M3 0.93 to 1.02, the kernel suite 1.00; Ryzen 0.96 to 1.02, the kernel suite 1.00, THORN 1.01 to 1.02.
  - **Rejected: reading past labels and jumps too, when deciding what to keep.** More to choose from, but no better alone (VM sealed 0.500 against 0.494, pipeline sealed 0.1273 against 0.1256), and in the suite on the M3 `compile pipeline` read 1.04 open and 1.06 sealed, which alone it did not.
  - **Against Shen/Scheme 0.54, normal mode, after this.** Ryzen: `bytecode VM` 0.91, from 1.05 before these two changes, and `compile pipeline` 1.05. M3, before this one: `bytecode VM` 0.88 and `compile pipeline` 1.06.
- **Rejected: memory caches without the limits they do not use, and small code generation changes** (2026-11-22, Apple
  M3 Max, load 2.5 to 4.3, against the commit before). From an outside agent's branch, reviewed and measured that day.
  Each cached memory recorded whether code reads or stores through it, to skip computing, saving and reloading the
  limit it does not use and the read-only test of one only read; calls that refill the caches stopped saving them; a
  constant byte index, constant shift counts and `fixnum?` got shorter code; only self loops aligned their body.
  Correct on review, 86 lines more, and nothing moved: the numeric programs boxed and with registers within 1% (matmul
  0.321 to 0.320 s, heat 0.518 to 0.515 s), JSON from a reader 2.5 ms before and after, framed 2.9 to 2.8 ms, the
  bench suite 1.00.

## Branch shapes and code placement

- **One emitter for predicate values, branches and loop exits** (2026-12-16, M3 Max, macOS arm64,
  against the build with shared indexed memory access descriptions). Checking whether a slot needs
  a store often proved the next test's Boolean dead on both branches. Remembering that instruction
  saved 6,759 of 30,438 liveness walks over 3,089 typed and 1,564 stage 0 bodies. No extra heap
  allocation. Kept bounded register lookahead separate from this proof. Scanning all kept slots
  together cost 2.3% on stage 0. Sharing only comparison selection cost 1.8% on typed code.
  Reusing the last identical loop return saved only 24 returns. A 1.2% stage 0 gain disappeared
  in a second comparison. Left those returns separate.
  Across 32 interleaved rounds the complete change took 2.6% less JIT CPU on stage 0 and
  0.5% less on typed code, the latter within noise. No clear change in lowering, patterns or THORN.
  SLJIT traces in ordinary and forced-C mode differed only by 924 unreachable returns and six
  jumps after raises. A separate exhausted `cond` also lost its unreachable C continuation.
  The JIT shrank by 52 lines excluding comments and blanks.

- **Comparisons fused with branches** (2026-11-01, M3 Max). With other changes, `fib` 30 6.0 to 5.2 ms. Fused only
  where the slot is written before read on both paths, as 2 of the kernel's 2,643 pairs reuse the result.
- **Aligned loop heads** (2026-11-02, M3 Max). One instruction added on a cold path made `match list (single
  clause, not matching)` 24% slower. 16 bytes fixed that row, but a 32-item list walk still took 12 or 17 ms by
  what compiled before it, and canonical rows moved up to 40% between builds. Now loop heads take 32 bytes, and a
  body only when it loops, so calls run no padding, with one local patch to SLJIT. A/B: canonical 0.988.
- **Rejected: aligning the fill's paired stores** (2026-11-02, M3 Max). `vector create (big)` takes 22 or 30 ms by
  the heap pointer's parity, flipped by a file name five characters longer. The fix made other sizes up to 17%
  slower.
- **Rows that move with layout** (2026-11-02, M3 Max; 2026-11-03, Ryzen VM). `list traversal (32 items)`, `match
  vector` and `symbol? (true)` moved 15-40% between canonical runs of builds that do not touch them, and not at all
  alone. On the Ryzen VM, `literal integer equality (false)` and its identical float twin take 0.098 or 0.151 s.
- **Rejected: testing a shared clause test once before the chain** (2026-11-03, M3 Max). The 12-element pattern
  went from 22 compares to 12, and `match list (multiple clauses, matching)` stayed at 5.1 ns: the compares are
  predicted.
- **Exit tests out of line in loops** (2026-11-03, A/B). `=` with a constant whose true branch is only a return
  jumps to it from a stub, so a turn takes one jump instead of two. Ryzen VM 0.982 open and 0.975 sealed; M3 Max
  0.954 and 0.972. Slower: realistic pipelines 2-5%, whose short-list loops exit on their first test. **Rejected:**
  the same in all code, which also turned pattern clauses into jumps (pipelines 1.03-1.07).
- **Exit tests out of line in all code** (2026-12-29, Apple M3 Max, alternated runs). The Shen/0 JIT does this
  whether or not the code loops. Doing it in loops alone, as the C runtime did, changes nothing: the geometric
  mean of the 90 rows of `make bench` is 1.00, and that of the pipelines too. The rule without the condition stays.
- **A loop's way out jumped to, by the lowerer** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core, against
  the commit before, alternated runs). An `if` puts its then branch inline and its else after a label, so a typed
  loop written exit first, `(if (fx>= I N) Acc (Loop ...))`, jumped twice a round: over the exit, and back. In a
  loop, a test of two fixnums or words in registers whose else goes round and whose then leaves is now turned
  round, so a round falls through and only the way out jumps. The kernel's, the port's and the benchmark programs'
  code is byte-identical, as only typed code has such tests. Nanoseconds a byte over 1 MiB, M3 then Ryzen: a sum
  over a view 0.75 → 0.50 and 1.08 → 0.87, over its storage 0.50 → 0.37 and 0.65 → 0.51; a fill over a view
  0.75 → 0.52 and 1.16 → 1.16, over its storage 0.50 → 0.40 and 0.65 → 0.44; a 16-bit sum 0.51 → 0.51 and
  0.98 → 0.87. The typed numeric programs, M3 then Ryzen: matmul with rows of 25 to 100 9-17% and 9-12% faster,
  with rows of 400 and 1000 1-2% slower and 4.5% faster; spectral 1-4% slower at every size from 50 to 1600, and
  within 1%; heat from 3% faster to 2% slower by width, and within 1%; mandelbrot, nbody and the path tracer
  0-3% faster. Spectral's inner loop is the same instructions at the same alignment, only turned round, and
  matmul's turned by hand in the old build lost the same 2% on the M3, as it did with the code shifted by up to
  six unrelated definitions: the M3 runs a long float round with its test falling through a little slower, for
  no reason found. The independent workloads were within noise: kernel suite 1.00 on both, THORN 0.99-1.02.
- **Rejected: a loop's raising branches after the code** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core,
  against the commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each, alternated). An
  `if` puts its else after its then, so in a loop a round that passes an access's index test, whose else only
  raises, jumps over the raising code, or, where it goes round, jumps back from past it. Kept apart while the
  function was lowered, with the float and word registers it found and the backtrace's marks of the inlined calls
  around it, and emitted after the function's last instruction, the raising code left the round to fall through to
  its `again`: 46 lines more of the lowerer, 15 functions lowered otherwise, and the kernel's and the port's code the
  same. On the M3 no byte loop moved. On the Ryzen, a fill of a view 0.48 → 0.47 ns a byte, but a 16-bit sum over
  one 0.87 → 0.97 at every shift, and the sums over storage, alone and inlined, traded 0.51 and 0.65 at five shifts of
  six. The JIT weighs a slot's uses between a loop's head and its last `again` eight times those after it, so the
  raising code no longer counted for the loop: in the 16-bit sum the view's length went to a slot, read twice a
  round, and the sum to a register, where before the sum was stored and read each round, and the round took longer
  though it jumped once where it had jumped twice.
- **What an error's message costs a loop** (2026-12-02, Apple M3 Max, one build, three runs, and the Ryzen VM). A loop over storage
  whose round tests its index with `buffer.index` and raises with a message made by calls, `(error "... ~A ..." ...)`,
  took 0.65 ns a byte, against 0.52 for one that tests `(fx< I Length)` alone and raises with a fixed message. With
  the messages swapped, the first's tests with fixed messages took 0.65 and the second's with a message made by calls
  0.52. The message costs nothing, as the calls that make it run only where the loop raises, after the round's path;
  the 0.13 ns is the first's second test, `buffer.index`'s that the index is not negative, and its branch. One
  unsigned comparison, as `buffer.below?` makes, tests both ends. On the Ryzen VM pinned to a core, at every shift of
  0 to 6 unrelated definitions: 0.866 and 0.649, and swapped 0.866 and 0.651.
- **`-falign-functions=32`** (2026-11-04, A/B, six rounds). An unrelated C edit moved `sj_equal` off a 32-byte
  boundary, and 32-item vector equality read 1.32 on the Ryzen VM. Ryzen VM 0.993 open and 0.990 sealed; M3 Max
  1.000 and 1.007. Not a general gain; kept for stability.
- **Rejected: a fact that a slot holds no object** (2026-11-04), to spare chains of fixnum compares the tag test.
  An unsound timing build: 0.40 to 0.24 ns per compare at 16 on the Ryzen VM, 0.25 to 0.22 on the M3 Max, and
  `match list` did not move. A correct version needs a lane for objects, and only 30 of 2,207 `=` tests have this
  shape.
- **Rejected: long NOPs in loop padding** (2026-11-05, Ryzen VM, best of 5, against the build before). A loop head's padding runs on
  entry, up to 31 one-byte NOPs. Filled with few long ones: kernel rows 0.998, others 0.998, `list membership (first item)` 0.74,
  `string get tail (short)` 0.87, the realistic programs within noise. A second patch to SLJIT for no gain on real programs.
- **Rejected: cells and constants below 2 GB on x86-64** (2026-11-05, Ryzen VM, best of 5, against the build before). With
  `MAP_32BIT`, SLJIT writes `cmp rax,[abs32]` where a 10-byte move and a load were, with no change in the JIT. Kernel rows 0.997,
  others 0.994, the realistic programs 1.00, workloads never used for tuning 0.94 to 1.03. `literal symbol equality` 0.88, but `literal
  float equality (false)` 1.50 and `match list (multiple clauses, not matching)` 1.33: such rows move by whole cycles either way.

## Constants and arithmetic

- **Constant operands** (2026-11-01, M3 Max, campaign). A literal is no longer copied to a slot and read back.
  Timed rows 12% faster on average, control loops 30-50%; 1.14 to 1.00 times Shen/Scheme.
- **Fixnum immediates** (2026-11-02, M3 Max, A/B). In `+`, `-`, `*`, comparisons, and constant indices below 4096
  in `<-address` and `address->`. About 50 lines. Canonical 0.977.
- **Mixed arithmetic before the dispatcher** (2026-11-02, M3 Max). Native code allocates the real and calls a
  helper that only computes. 4.9-5.3 to 2.8-3.1 ns (earlier prototype 1.96). **Not done:** inline floats, which
  would need floating-point registers in every prologue.

## Equality

- **Vectors in structural `=`** (2026-12-27, Apple M3 Max, macOS arm64, and a Ryzen 5 5600X, Linux in a
  virtual machine, against the build before). A vector with a field that was equal but not identical went to the
  general walk, which scanned it again, saved every pair of fields that differed and read the first one
  back. Now the walk goes on with the first pair and saves only the later ones. Before that, compiled
  code's own helper goes on without the walk where a single field differs, and compares buffers as it did
  strings. The walk's helper for two objects returns a boolean instead of a stack index or a code, which
  paid for most of it: the runtime has 1 more instruction on arm64 and 63 on x86-64.

  Times in ms from `tests/bench/equality-structure.shen` and loops like its own, the mean over five code
  offsets of the median of two runs:

  | Compared | M3 Max | Ryzen |
  | --- | --- | --- |
  | Three fields, one a buffer | 188.5 → 95.0 | 252.7 → 108.7 |
  | The same inside another | 280.9 → 131.1 | 378.5 → 151.5 |
  | List of tuples of integers | 65.7 → 51.9 | 72.0 → 61.9 |
  | List of tuples with a list and a string | 89.1 → 67.4 | 124.1 → 92.1 |
  | List of records, two fields differing | 74.1 → 62.4 | 95.0 → 78.6 |
  | `mixed`, vectors and pairs in turn | 80.2 → 42.2 | 89.8 → 68.1 |
  | `bytes-33` | 26.0 → 19.0 | 28.8 → 18.8 |
  | `vector-of-bytes`, eight buffers | 34.2 → 33.7 | 46.6 → 46.1 |
  | `binary`, pairs alone | 28.8 → 30.8 | 35.4 → 34.9 |
  | `nested`, pairs alone | 53.2 → 53.9 | 62.5 → 61.8 |

  `bytes-last-mismatch` gains as `bytes-33` does and `bytes-1024` takes a tenth less. The other rows of the
  benchmark, flat vectors and loading Datalog, SMT, `http/server` and Git take the same.

  The order of comparisons, the budget and the errors are as before. 12,000 random pairs of terms, with
  shared copies, floats against integers and vectors of other lengths among them, gave the same answer or
  error as the old code at each of 20 budgets, compiled and through the primitive, and the answer of a
  comparison written in Shen. Six planted mistakes were caught. A vector holding only itself now takes
  8.7 s to reach the limit, against 33.5.

  **Tried and left out:**
  - The same without changing the walk. It took 47 more instructions on arm64 and gained on the first two
    rows, but 7% on `mixed` and nothing on the lists.
  - Testing for a pair before testing for the same word. `binary` took 27.4 ms on the M3 Max, but
    `vector-of-bytes` 37.4 and the list of tuples 57.1. The Ryzen took the same.
  - Going from the helper into the walk at the first pair, without scanning the start of the vector again.
    It took 38 more instructions on arm64 for 5% on `vector-of-bytes`.
  - Looking for a single differing field however long the vector. With 1,000 fields that differ at both
    ends it took a third longer on the Ryzen and 40% on the M3 Max. The helper looks at 32.

- **Which specializations pay for themselves** (2026-12-16, Apple M3 Max, macOS arm64, against
  the preceding build, rotating order). After identity and tag tests, calling the primitive
  dispatcher for structural equality added 35% to parsing this project's design document as
  Markdown. Calling the equality helper directly still added 2.5% there and 1.9% to JSON
  decoding (seven pairs). Dropping just the string loop cost 2.1% on Markdown. Dropping the
  pair loop cost 28% on list equality. Keep both. Keep the early false result against a
  fixnum constant too. Sharing its exit with general equality cost 33% on a nonnumeric object.
  General equality can use the two operands left by the tag test, saving two loads or moves
  at each of 429 sites in 4,659 compiled bodies.
  Outside equality, dispatching byte copies added 19% to JSON encoding, dispatching boxed
  bit operations doubled TCP window time and dispatching Prolog reservation and release
  added 3.8% to the kernel suite. Removing the floating-point paths from boxed arithmetic
  and comparisons took 2.4 to 4.9 times as long on five numeric programs.
- **Inline `=` by tag pair** (2026-11-01, M3 Max). `=` calling C was 54% of samples in the realistic benchmarks. A
  64-bit mask indexed by the two tags leaves only two pairs, two objects, or a fixnum and an object for C.
- **Structural `=`** (2026-11-01, M3 Max, campaign). Identical heads and same-header strings settle inline by
  words. `list equality (true)` 1.10 to 0.39 s, literal string equality 0.87 to 0.32 s, both 0.35 times
  Shen/Scheme.
- **`=` with a fixnum constant** (2026-11-02, 2026-11-03, M3 Max). Tests only the other value's tag, 4 instructions
  instead of 11. Objects other than reals are unequal before C, and a value result comes from the flags: failing
  1.61 to 1.34 to 1.08 ns (earlier prototype 1.08). **Rejected:** testing the header inline, which took the fixnum
  cases 0.75 to 1.00 and 0.88 to 1.25 ns.
- **`=` with a short constant string** (2026-11-03, M3 Max, A/B). Up to 32 bytes, against immediates. True 3.2 to
  1.05 ns (earlier prototype 1.64), canonical 0.971. **Rejected:** the same for constant reals, which helps only
  non-integral literals, as integral reals from 2^53 on equal more than one fixnum.
- **`=` on two variables** (2026-11-03, M3 Max). A fused test settles two values with tag bit 0 clear (fixnums,
  specials, symbols) with one test. **Rejected:** that test in every `=`, where differing took an extra jump
  (membership 1.06-1.10 times as slow).
- **Integers against reals, exactly** (2026-11-05, Apple M5, load about 25, against the build before). `=` and the
  comparisons turned the fixnum into a double, so from 2^53 up `=` was not transitive: `(= 2^53+1 r)` held for the real
  2^53, unification of `[X X X]` with `[2^53 r 2^53+1]` depended on the order, and keys that were `=` hashed apart. Now
  the real is truncated and the integers compared, in C, and the inline comparison of a real with a fixnum leaves for
  that when the fixnum is past 2^53. `(< fixnum real)` in a loop 0.18 s to about 0.20 s per 10^8 in the runs it moved, in
  noise; only a real with a fixnum takes the new test. THORN's steamroller, thm13 and rcc10: 3.69, 27.9 and 20.4 G
  instructions before and after, and the same inferences.
- **A fixnum constant loaded as a double** (2026-11-06, Apple M3 Max, load 3 to 5, best of 7, 2x10^8 iterations, against
  the build before the entry above and the one after it). That test was not noise with a fixnum in a variable: 0.337 to
  0.386 s, 1.16 times the cycles. With a constant it cost 1.12 times the instructions and no cycles. Reals meet constants
  often, as `4.0` reads as 4, so a constant a double holds exactly is now loaded as one, with no tests: `(> X 4.0)` 0.369 to 0.312 s,
  a boxed Mandelbrot of 1000 by 200 0.506 to 0.498 s and 14.57 to 13.85 G instructions, and `bench-numeric`'s boxed programs 4.34 to
  4.28 G cycles, where they took 4.23 before the entry above. The variable case keeps its cost. Independent workloads:
  the same. **Rejected:** only leaving out the range test for such a constant, which saved the instructions and no cycles.
  On x86-64 (a Ryzen 5 5600X VM, gcc 9.4, idle, best of 11, wall time): `(> X 4.0)` 0.475 to 0.346 s, the Mandelbrot 0.642 to
  0.617 s, the variable case 0.362 to 0.421 s from that test, and `bench-numeric`'s boxed programs and independent workloads
  the same. The variable case also read 0.421 to 0.448 s with this change, which leaves its code alone: with up to 5 more constant
  additions ahead of it in the function, which move its slow path, this change's ratio ran from 0.87 to 1.06, so that is where the code lies.
- **`=` on deep terms** (2026-11-05, Apple M5, load about 20, against the build before). `=` recursed on heads and
  elements, so a 300000-deep term overflowed the C stack past `trap-error`. It cannot raise, so past 256 levels of
  recursion it continues in `equal_deep`, with a list of its own on the heap. **Rejected:** deferring through one such list
  from the first level, 0.19 to 0.30 s on 20-element lists of 3-element lists, and a depth passed as an argument, 0.24 s.
  The depth in a static, as threads take turns: 3.87 to 4.55 G instructions on those lists, about 6 per recursion;
  kernel suite 3.17 G within 0.3%, THORN's thm13, rcc10 and yql within 0.5%, the same inferences. A cycle overflowed the C stack
  before, and still ends the process, now by a message once the list would pass 2 GiB, which its doubling reaches at about 1.1 GB, or past 2^31 steps (a self-containing absvector of 2 elements about 1 s and 1.1 GB, of 1 about
  12 s). Shen/Scheme runs on and grows. Testing values before queuing them, as `sj_equal` does (2026-11-06, Apple M3 Max): a term nested
  5M levels through its heads left a tail waiting at each level, 238 to 302 MB of maximum resident memory, and now takes 157 MB, about the terms alone.
- **`=` against the stack limit** (2026-11-06, 10^7 compares of 20-element lists of 3-element lists, best of 9 to 11: Apple M3 Max,
  clang, load 3 to 5; a Ryzen 5 5600X VM, idle, gcc 9.4 and clang). **Rejected:** comparing the frame address with `c_stack_limit` in
  place of the depth, through a static pointer as `=` has no vm. It is no simpler, and its time against the depth's has no direction: 1.01 on the M3, and on the Ryzen 0.99 with gcc,
  0.83 with gcc aligning functions to 64 and 1.11 with clang. A first reading promised 0.83 with gcc too, on a build of the same comparison code that read 1.009 s where this
  one reads 1.201 s, so on x86-64 this row says little below 20%. What the depth itself costs is as unclear, from before `equal_deep` to after it: 1.19 to 0.86 s
  on the M3, with 1.12 times the instructions, and on the Ryzen 1.05 to 1.22 s with gcc, 1.13 to 1.20 s at 64 and 0.91 to 0.95 s with clang. Independent workloads did not move on either.

- **`=` with its depth as an argument, and pairs in a loop of their own** (2026-11-10, Apple M3 Max, load about 13,
  median of 3 interleaved runs of `tests/bench/equality-structure.shen`, against the build before). The pair walk
  became a function apart, entered directly for a head that is a pair; strings and buffers take their size from
  their layout instead of the general size switch; a fixnum against a real tests equality instead of an ordering.
  The depth became an argument, which a worker runtime per OS thread needs, and here costs nothing: small trees
  53.7 to 41.8 ms, a fixnum against a real 37.1 to 20.5, mixed pairs and vectors 37.4 to 30.6, buffers 0.88 to
  0.92, lists and strings the same. It came from the worker experiment ("Structured workers"), where adding a case to the size
  switch had made trees 1.25 to 1.35 times as slow. **Rejected** there: moving byte comparison out of the
  comparator (33-byte buffers 1.5 to 2 times as slow), outlining every case but pairs (numbers 1.13), and
  calling the comparator from the JIT without its Boolean wrapper (1.72 at another placement).

## Allocation, lists, vectors and strings

- **Primitive boundaries** (2026-12-16, Apple M3 Max, macOS arm64,
  against the build after numbering nested code).
  - Keep the speculative copy and bulk allocation fallback in
    `shen-jit.append`. The C implementation takes 35 lines. Over ten
    rounds with 4, 32 and 512 elements, four lines of recursive Shen
    took 1.24, 1.68 and 2.02 times as long and used stack proportional
    to the length. Five lines using two reversals took 1.49, 1.39 and
    1.76 times as long and built another list. Neither replaces the
    existing primitive number in saved code. Always counting before
    copying in C cost 16–64%. Restarting one copy loop on allocation
    saved code but cost 7–16% on four elements.
  - Share the spelling of atoms between `str` and diagnostics. Keep
    integer formatting for Prolog variable offsets. Using `snprintf`
    for both paths made an error showing a variable 75% slower.
    With `format_int`, printing a variable with `str` took 70% less
    time over 18 pairs. Quoting a short string took 16% less time.
    A small integer took 9.38 ns against 8.98 ns, with a smaller
    slowdown in two other link orders. A separate digit buffer and
    a branch hint did not consistently recover the difference.
    Printing a symbol took 11–15% less time over 12 pairs. Symbols
    accounted for 121,158 of 158,733 calls loading HTTP.
  - Use one closure code lookup for save validation, inline bodies and
    guards. Force it inline because an ordinary inline declaration
    still left a call that cost 17% on short guard probes. Vector
    reads share the bounds check before checking struct length.
    Mixed comparisons use NaN directly for unordered values.
    Over 20 pairs, twelve lowering batches took 0.06% longer and ten
    runtime loops 0.23% less time, with matching allocation estimates
    for lowering. The full benchmark suite gave the same answers and
    geometric mean time ratios of 1.02 and 1.00 in opposite orders.

- **Inline fast paths** (2026-11-01, M3 Max, against Shen/Scheme 0.52). Type tests, `<-address`, `*`, `absvector`,
  closures and handlers, with the `=` work and label lowering: overall 2.38 to 1.35 times Shen/Scheme.
- **Allocation primitives** (M3 Max). `@p` as one allocation (2026-11-01): `tuple create` 51 to 20 ms. `absvector`
  filling two words at a time (2026-11-02): 10^7 objects of 100 elements 0.32 to 0.19 s. A run of `cons` checking
  the heap once (2026-11-03): `[a b c d e f | X]` 5.6 to 5.1 ns, with the leaf change.
- **Constant-length `absvector`** (2026-11-02, M3 Max, A/B). Up to 15 elements, no loop, no length tests.
  `absvector create (small)` 2.25 to 1.5 ns open (earlier prototype 0.91), canonical 0.981. **Rejected:** dropping
  its fill value's test (2026-11-03), 1.41 against 1.43 ns.
- **Strings** (M3 Max). `tlstr` inline (2026-11-01): `string get tail` 0.75 to 0.23 s. `cn` inline (2026-11-02):
  prepending a character 10.2 to 4.3 ns; its copy in whole words (2026-11-03): 4.8 to 2.9 ns (earlier prototype
  4.1). **Rejected:** unaligned stores for the second string, 1.43 times as slow when the first's length is not a
  multiple of 8.
- **Rejected: `reverse` in C** (2026-11-03, M3 Max). 32 against 37 ns for 32 elements, but 3.3 against 2.4 for one
  and 320 against 233 for 256. `append` in C did pay (2026-11-02): 32 elements 61 to 32 ns.
- **Not done: touching the heap at startup** (2026-11-03, M3 Max). `absvector create (small)` takes 1.35 ns in the
  campaign and 0.92 alone, as the first row to fault in the semispaces, about 4 ms. Every process would pay that
  and 32 MB resident.
- **x86-64 allocation is bound by memory** (2026-11-03, Ryzen VM). `tuple create` 2.2 ns for 32 bytes and a `cons`
  1.1 for 16, about 14 GB/s against about 28 on the M3 Max. The cause, and what lifted it, are under "One allocation area".
- **Rejected: prefetching ahead of the heap pointer** (2026-11-05, Ryzen VM, a model in C of bump allocation over 32 MB twice). `prefetcht0`
  or `prefetchw` at +2048 bytes: 32 bytes 1.79 to 1.50 ns, 16 bytes 1.04 to 0.93, at nearer distances less, for one more instruction at each
  allocation. One area does better with none.
- **Rejected: clearing chunks ahead of the heap pointer** (2026-11-05, the same model). `memset` or `rep stosq` over 4 KB to 1 MB: 32 bytes
  1.79 to 2.24 ns at best, as the lines are still read. `clzero`, which would not read them, is hidden in the VM.
- **Inline `tlstr` made large strings in the semispace** (2026-11-10). Inline `cn` sends a result of 32K words or more to
  C, which makes it a large object; inline `tlstr` did not, so such a string was copied by every collection, and at
  `SHEN_JIT_MAX_HEAP`, in the reserve a caught "out of memory" opens, it could take what C refuses. One comparison.
  The test of it in `tests/cli.sh` failed only about one run in 15 before, as whether the reserve is open when `tlstr`
  runs varied from run to run.
- **One allocator for inline `cn` and `tlstr`** (2026-12-16, Apple M3 Max, macOS arm64,
  against the preceding build). Both have the result header before copying. Use it for the
  same rounding, two-word minimum, large-object cutoff and space check. This keeps the
  two paths together where they diverged in the bug above. Direct C helpers cost 34% on
  short concatenation and 193% on taking a tail. Dispatching `tlstr` cost 2.7% on the kernel
  suite. With shared allocation and the equality change, 14 alternating pairs were within
  1% on Markdown, Datalog, JSON, TCP windows, typed tests, HTTP loading, the kernel suite
  and THORN. All eight occupied the same heap to the KiB without collection. Compilation
  time stayed within 1% for both typed and bootstrap code.
- **One test for a vector and its length** (2026-11-14, Apple M3 Max, against the build before, three alternating
  rounds, best of 5). At a constant index i, `<-address` and `address->` tested the header's type and then its length.
  The header less that of a vector of length i + 1 has its low bits clear only for a vector and its top bit clear only
  for a length above i, as lengths are below 2^56, so `sub`, `tst` and one branch replace `and`, `cmp`, `lsr`, `cmp` and
  two branches: a struct's reader is 9 instructions on arm64, not 12, and every check stays. `shen-jit.tagged?`,
  `shen-jit.vector?` and Prolog's `gc` test a length of at least 1 or 2 the same way. 10,000 passes over 1,000 structs:
  reading two fields 19.6 → 17.8 ms, reading one and writing it 16.7 → 15.0, a struct predicate as a test 24.2 → 23.7
  (24.1 → 19.9 with the code shifted by four unrelated definitions); `buffer.u8` over 64 KB 100 times, 96.1 → 92.6.
  The independent workloads were 0.98 to 1.00, and the benchmark suite, four rounds alternating which ran first,
  0.98: vector, absvector and tuple reads and writes 0.84 to 0.89, tuple patterns 0.75 to 0.79; the rows at 1.03 to
  1.04 include `symbol?`, `variable?` and `shen.sysfunc?`, which move with placement.
- **Closures that capture nothing, made once** (2026-11-19, Apple M3 Max, against 0.9). The kernel turns
  `(fn inc)` into `(lambda Z (inc Z))`, and every lambda or `freeze` that captured nothing still allocated a closure of
  three words each time it ran. Code holds only what the reader makes, so the closure cannot be a constant of lowered
  code; instead the loader, as it builds a code object, makes the closure of each nested code that a `closure` with no
  slots names and puts it in the slot that held the code, and the instruction loads it as a constant is loaded.
  Promotion takes it into the program space with the definition, as it does the definition's own closure, so isolates,
  images and the collector need nothing new; the loader runs only in the builder, which alone adds to that space, where
  the JIT, which any isolate runs, could not make it. A nested code that code written by hand also closes over captures
  keeps its slot, and both are made each time. Under `SHEN_JIT_GC_STRESS`, a call of `(define w N -> (fn inc))`,
  `(/. X X)`, `(/. A B (+ A B))` or `(freeze (inc 41))` allocated once and now does not; 10^7 such calls through a
  loop, median of five alternating rounds, 25.6 → 11.5 ms for the first two alike. 517 of the 1,527 `closure`
  instructions of stage 0 capture nothing: the program space grows by 12 KB (786 → 798 KB) and the heap at startup
  holds 359 fewer closures (live 279 → 270 KB). Beyond the target nothing moved: the independent workloads, run twice
  with seven rounds each while the machine's load was 5 to 10, were 0.97 to 1.03 and then 0.98 to 1.01, the first
  run's 1.02 and 1.03 not repeating, and startup, 40 alternating runs, 5.11 → 5.03 ms. Each evaluation of such a lambda now gives the same closure, as in
  Shen/Scheme, where before each gave a new one; a small definition inlined into its callers still gives each its own,
  which semantics records as a deviation. Such a closure also crosses to an isolate by pointer, where it was refused.
- **`str` of a fixnum without `snprintf`** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, best of 3 interleaved, against
  main). From an outside agent's branch, reviewed and measured that day. `to_string` formats a fixnum with
  `format_int`, which `put_int` already used: 2,000,000 `(intern (cn "sym" (str N)))` 0.297 to 0.223 s. The same
  commit shares `is_type`, `made` and `grow_array` among the files that had copies, and `sj_dict_put` checks for fixed
  entries in the walk it already makes: the bench suite's `dict create` read 0.90, its other rows 1.00.
- **Stores into a fresh vector without checks** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, best of 3, against the
  commit before). From an outside agent's branch, reviewed and measured that day. After `absvector` of a constant
  length, `absvector3`, a filled vector, or a checked access at a constant index, the JIT knows the vector's least
  length and, for one it allocated, that it is not shared, so a later access at a constant index below that length
  skips the tag, length and shared tests. The facts merge at labels and end at calls, jumps and loop heads, and hold
  across collections, as an object's length and sharing never change. 100,000,000 constructions of a three-field
  struct, each dropped: 0.356 to 0.269 s. Kept alive in a chain, copying dominates and the gain hides in the noise.
  The bench suite read 1.00. Not measured on their own: the length fact after a fused `tagged?` and the pair fact
  after `cons`.

## Errors and handlers

- **Lazy messages, quiet handlers** (2026-11-01, M3 Max). C errors build their message on request: from `value` 67
  to 11 ms. A handler ignoring its error gets no exception: `<-address` 10.4 to 5.5 ms.
- **`value` and `set` inline; errors as jumps** (2026-11-02, M3 Max, A/B). Under a quiet handler in the same code,
  failing `hd`, `tl`, `<-address`, `address->`, `value` and `set` jump to it. `value` under `trap-error` 6.1 to 1.8
  ns, failing `<-address` 5.5 to 1.85 ns, canonical 0.95 open and 0.946 sealed.
- **No handler stack at all** (2026-11-02, M3 Max, A/B). When only those jumps can reach the handler. `<-address`
  1.87 to 1.37 ns (earlier prototype 1.21), canonical 0.993. Undone on 2026-11-14, below.
- **A record for every handler again** (2026-11-14, Apple M3 Max and Linux x86-64 on a Ryzen 5, against the build
  with virtual handlers, two interleaved rounds each). Every `trap-error` pushes its record once more: the walk that
  found handlers only jumps could reach, their flag and their own push, pop and catch are gone, 54 lines of `jit.c`.
  Quiet handlers, the jumps to them and lazy C errors stay. Open and sealed suites, kernel, stlib and THORN gave
  1.016, 1.005, 1.013, 0.976 and 0.997 on arm64, and 0.996, 1.002, 1.001, 0.982 and 0.997 on x86-64. A million
  `(trap-error (hd X) (/. E false))` cost more, about 1.3 to 1.5 times on x86-64 whether `hd` succeeds or fails,
  and unsteadily on arm64, but in samples of 1 to 3 ms: a loop that does little but catch pays for the record.
- **Handler growth out of line** (2026-11-22, Apple M3 Max, load 2.5 to 4.3). From an outside agent's branch, reviewed
  and measured that day. Growing the handler array moved from `OP_PUSH_HANDLER`'s inline code to a slow path that
  publishes the stack top and saves raw registers around the call, so a failed `realloc` raises with a consistent
  stack; boolean results, raises and two slow paths share their emitters. Smaller code, no change in time: the bench
  suite read 1.00.

- **No fall-through after `simple-error`** (2026-12-16, Apple M3 Max, macOS arm64, against the build
  after the lowerer stopped emitting jumps from raising arms). Of 6,587 raises in 3,088 typed definitions,
  5,872 immediately preceded a label with a branch into it. Merging the state after the raise lost a cached
  slot at 1,055 labels and weakened 1,233 length facts. Ignoring that edge saved one load in `buffer.u16-be`
  and three in `buffer-loop.marked`. Sharing the rule with liveness changed no fusion counts. Kept it so the
  two walks agree. Most of the saving came from going straight to unwind after calling C, skipping the
  result check, store and return to the body. Local jumps to quiet handlers stay as they were.
  Across 30 interleaved rounds the label change alone saved 0.05% of native bytes. Removing the return
  with or without the liveness change saved 4.19% and cut JIT time 2.6%. Checking the primitive first
  in the shared rule brought the cost on 1,564 stage 0 definitions down to 0.44% (about 0.08 ms), with
  typed compilation still 2.2% faster in that comparison. Across 48 rounds with 12 code placements,
  compiling fresh copies of `buffer.offset` took 3.7% less time and `buffer-loop.marked` ran 0.85% faster.
  Handled bounds errors were level. No general speedup.

## Compile time and code memory

**Slow paths belong to the compiler** (2026-12-17, Apple M3 Max, macOS
arm64, against the build with sealed calls cached in the symbol header).
The directory of 64-record blocks kept addresses stable for paths that
refer to earlier ones. Of 4,724 definitions, 2,861 needed at most eight
paths. Linking the blocks saved the directory but still reserved most
of that first block unused for small bodies. SLJIT already provides
stable storage with exactly the lifetime needed. Append paths in emission
order and link only their actual incoming jumps. This removes the need
for each emitter to number the jumps and agree on a maximum of five.
Keep the three cached slots together so restarts and continuations take
one snapshot apiece.

The corpus had 81,993 paths and 112,475 incoming jumps. Cumulative
allocation requests from the JIT and compiler buffers, excluding
executable mappings, fell from 127.7 MB to 125.2 MB with linked blocks,
95.0 MB with compiler storage and five jump slots, and 94.4 MB with
linked jumps. Numbering or counting the five slots showed no consistent
timing advantage. Over 30 alternating pairs the chosen version took
55.74 ms against 56.39 ms to compile the corpus (median paired change
−1.75%). The normalized SLJIT traces agreed both normally and with
primitives forced through C. Injecting failures at 48 path and jump
allocations left no compiled body published. Retrying succeeded.

The geometric mean over 65 timed benchmark rows was unchanged. Repeated
definitions took about 3% less time. A loop evaluating 30,000 tiny
additions through `eval-kl` took about 1% more (0.4 ms over the loop,
48 pairs). Fixed jump slots also showed that cost. An initial 2.7%
increase on the Datalog call graph disappeared over 48 further pairs.

**Inline spans and temporary emission records** (2026-12-16, Apple M3 Max,
macOS arm64, against the preceding build). A marker counts original instructions,
including other markers. Both the JIT and closed builds walked each body
again to find its end. Count instructions as they go by instead. Only the
JIT needs to translate those ends to word offsets after removing the
markers. The loader, closed builds and JIT share the scan that sizes the
label table. In the lowerer, trying a mutable box per marker to avoid
appending the body changed twelve lowering batches by +0.44% over ten
pairs and saved allocation on only some. Kept the list builder.

Keep each label's position and target with its incoming facts. The old
six jumps per instruction was a bound that depended on every emitter.
A growing array and a list per label performed about alike. One list
of actual jumps avoids scanning sparse labels to resolve them. Use
SLJIT's compiler storage for these and for the two other kinds of
pending records, return sites and patches. A failed allocation leaves
the compiler in error. Injecting each of the three failures published
no body and recompiling succeeded.

Over 32 alternating pairs the median time in the JIT for 3,017 typed
definitions went from 40.77 to 37.50 ms and for 1,565 stage 0 definitions
from 17.71 to 16.95 ms. Counting allocation requests separately, including
SLJIT compiler buffers and excluding executable mappings, the totals fell
from 105.5 to 83.4 MB and 52.5 to 40.5 MB. The same 4,654 bodies gave the
same SLJIT instructions after normalizing addresses in both normal and
forced-C builds. Over ten pairs, 30,000 evaluations took 19% less time
and 30,000 changing definitions 9% less. The 65 timed benchmark rows had
a geometric mean of 1.00. Twelve lowering batches and ten runtime loops
were 0.55% and 0.15% slower over 44 pairs. Compiling unrelated functions
first gave +0.03% and +0.08% over 24 more pairs. No general runtime gain.

**One description per opcode** (2026-12-16, macOS arm64, against `af39109d`).
The loader and JIT each listed operand kinds, and closed builds had to list the
absolute references again for relocation. That last list once missed float
calls. Put operand roles and local successors in `SJ_OPCODES`. Use them also
for slot liveness and for forgetting pair and length facts after a write.
Kept the compact length table derived from the same rows, the counted
float memory encodings and the explicit call-window calculations.

- 79 fewer lines of C excluding comments and blanks. The stripped runtime and
  runner each grew by 16 bytes. The 1,401,844-byte image differed only in its
  build ID. SLJIT traces for the contracts, typed tests and raw numeric
  benchmark matched after mapping process addresses one to one.
- Median wall times over 32 alternating pairs after warmup, in ms, were
  37.66 to 37.33 for stage 1, 63.46 to 62.96 for the typed test file and
  30.56 to 30.24 for building numeric-typed closed.
- Six alternating pairs of the benchmark suite, best of three samples per
  run, median time per row. All 98 results matched. The 65 rows taking
  at least 2 ms on both builds gave a geometric mean ratio of 1.0002.
  Nine rotating rounds of the independent suite gave 167 to 161 ms for
  the kernel suite and ratios of 1.00 rounded to two decimals for all
  four THORN problems.

**Identical definitions and native code reuse** (2026-12-14).
Tried three changes in disposable builds on an M3 Max running macOS
and a Ryzen 5 5600X running Linux in Hyper-V, against the runtime with
constant-slot skipping and the fixed-address guest stack. Five shuffled
runs per case, comparing median process CPU and peak RSS.

- Reusing the previous code object under a fresh closure cut installed
  constants from 132,394 to 12,402 after 30,000 identical installations
  of a caller with an inline guard. But retaining the previous inline
  body changes the result of comparing it by identity with the new
  one. Excluding inline bodies removed the gain for that caller.
- Reusing just the native entry after promotion kept the new inline
  body and the old slot count. Compared name, arity, frame, packed
  instructions and each constant by identity, excluding nested code.
  The same workload compiled 259 bodies instead of 30,258. CPU went
  from 196 to 82 ms on arm64 and 278 to 119 on the Ryzen. Peak RSS
  went from 70 to 44 MiB and 73 to 44 MiB. Changing the constant
  each time left the number of bodies unchanged.
- Reinstalling an identical tail-recursive definition three times and
  calling it each time exposed the cost of the old self-call patch.
  Redefinition sends that jump through the function cell. Reusing
  the patched body took 40 instead of 25 ms on arm64 and 66 instead
  of 21 on the Ryzen for 30 million steps. Excluding all code with
  call or tail-call instructions brought the loop back to 25 and 21 ms.
  Reloading a file of 100 simple additions and calling them all 100
  times took 63 → 46 and 74.6 → 57.8 ms with this restriction.

Leave reuse experimental. Even the restricted trial retained the same
3,199 KiB of program objects and 22,370 constant slots in the file test.
It warrants checking on real reloads, including callers with inline
guards, source locations and saved images, before adding a second
definition comparison to the loader. None of these trials reclaims a
changed definition still reachable from an old closure or a running frame.

**Sharing constants and bytecode on identical reloads** (2026-12-14).
Compared the fixed-address stack runtime with three disposable builds on
an M3 Max running macOS and a Ryzen 5 5600X running Linux in Hyper-V.
The loader compared the incoming definition with the current binding
after checking and packing the instructions. It required the same name,
arity, frame, packed bytes and constant values by identity. It excluded
nested code, guest calls, inline marks and inline guard tests. No cache
or search through older definitions.

The first build reused only the native entry. The second also gave back
the temporary constant range and used the previous definition's permanent
slots and packed bytecode. Each install still made a fresh closure and
went through normal redefinition. A distinct inline body got its own code
header. With the same inline value, including two absent bodies, the new
closure could point to the previous code object. The third build allowed
matching callers to share data while compiling fresh native code for them.

Median process CPU in milliseconds over seven shuffled runs. The triples
give baseline, native entry alone and entry with shared data.

| Workload | M3 Max | Ryzen |
| --- | ---: | ---: |
| 100 reloads of 100 additions, calling all after each load | 61.8 / 46.1 / 43.8 | 74.9 / 57.8 / 55.8 |
| Same, alternating a change to 10 additions | 61.0 / 48.1 / 46.7 | 76.2 / 61.2 / 59.5 |
| 30,000 installs and calls of `(+ (* (+ (* X 9) 4) 6) 2)` via eval-kl | 185 / 67 / 65 | 244 / 90 / 86 |
| 30,000 direct installs of addition without an inline body | 64.8 / 16.5 / 13.6 | 75.1 / 19.8 / 16.2 |
| 30,000 additions changing the constant every time | 89.6 / 90.5 / 90.9 | 114 / 115 / 115 |
| 30 million tail steps after three identical installs | 24.3 / 24.2 / 24.2 | 20.8 / 20.4 / 20.5 |

Retained counts after explicit trim agreed across machines. Native reuse
alone left the baseline counts. Sharing data gave the following totals,
including startup.

| Workload | Constant slots | Program objects (KiB) |
| --- | ---: | ---: |
| Identical file | 22,370 → 12,505 | 3,199 → 3,044 |
| Ten changes per load | 22,372 → 13,462 | 3,199 → 3,060 |
| Arithmetic via eval-kl | 132,356 → 12,404 | 6,084 → 4,912 |
| Direct installs | 42,270 → 12,403 | 4,444 → 1,631 |

For the identical file, compiled bodies fell from 10,258 to 358 and
the saved image from 3,972,216 to 3,774,332 bytes. For the arithmetic
case peak RSS fell from 72.7 to 41.7 MiB on arm64 and 74.5 to 41.6 MiB
on the Ryzen. Old closures and distinct inline lists still accumulate.

Reloading the first 22 definitions of `tests/bench/numeric.shen` through
`spectral` 100 times and calling `mat.at` and `mand.iter` saved only
5 KiB of program objects and 198 slots. Sharing data for callers too
saved 88 KiB and 3,038 slots against baseline, with little change in CPU
or peak RSS. Changing every constant saved nothing. The macOS kernel,
typed, Datalog load and closed depends build medians were within 2% of
baseline after warmup. Small differences under load are inconclusive.

Both data-sharing trials passed all 1,402 KLambda cases under GC stress
on both machines. Checked distinct closures, inline bodies and strings,
old closures across a changed definition, nested functions, a caller
after its callee changed, error backtraces, image reload and a closed
executable built from a saved image. The narrower version looks useful
for repeated installation of unchanged definitions. It leaves general
reclamation of obsolete definitions open.

**Adopt restricted reuse on reinstall** (2026-12-14). Took the second
variant above, with an explicit exclusion for `shen-jit.apply`, which
also calls guest code. The loader keeps the previous definition as a
candidate only while loading a single top-level definition. A match
shares its permanent constant range and bytecode. When the inline body
differs, promotion copies that body and the new code header before the
loader attaches the existing native entry. Ordinary installation still
creates a closure and invalidates callers.

Compared with the same baseline on the M3 Max and Ryzen 5 5600X above,
using the same seven shuffled runs per workload. Median CPU milliseconds:

| Workload | M3 Max | Ryzen |
| --- | ---: | ---: |
| Identical file | 61.3 → 44.6 | 74.7 → 55.9 |
| Ten changes per load | 61.4 → 46.0 | 75.0 → 57.7 |
| Arithmetic via eval-kl | 183.5 → 64.7 | 246.3 → 86.0 |
| Direct installs | 63.5 → 13.7 | 75.5 → 16.0 |
| Changing every constant | 88.7 → 88.9 | 115.1 → 115.3 |
| Tail recursion | 24.1 → 24.1 | 22.0 → 21.4 |

The retained slot counts and program object sizes matched the trial.
The arithmetic case used 41.7 MiB peak RSS on each machine, down from
72.7 and 74.4 MiB. The numeric source reload stayed close to baseline
at 53.9 → 54.7 and 70.0 → 69.7 ms. Both machines passed the new JIT
checks under GC stress and all 1,402 KLambda cases with a collection
before every allocation.

**Backtrace data and patches owned by each body** (2026-12-14).
Compared with the global call-site table and patch array on an M3 Max running macOS and a Ryzen 5 5600X
running Linux in Hyper-V. Temporary expressions and installed definitions
have different lifetimes. An `eval-kl` of `(+ (inc N) 1)` with an open
`inc` makes a temporary caller with an inline guard. After 30,000 such
expressions and an exit collection, the old arm64 runtime had freed
30,001 native bodies but still held 32,348 return addresses and 60,000
words of inlining chains. Dropping patches searched 113 million entries.
Repeatedly replacing an installed function calling the same `inc` instead
kept every version in program space. Redefining the caller 20,000 times
searched 200 million patch entries, almost all for the callee.

Keep the sites, patches and chain cells in one allocation per native body.
A site links into a bucket by return address and a patch by function cell.
Links point back to the pointer that refers to them, so freeing a body
unlinks only its own records. Redefinition unlinks a patch once it fires.
The collector walks only movable code. The compiler reuses a scratch array
for the current body's chains. Counters in separate builds on both machines
found 740 sites, one patch and room for 256 scratch words after either
50 or 30,000 temporary expressions.

Median CPU milliseconds from seven shuffled runs after warmup. Each
workload checked its result. The closed build also ran the reach query
with both executables and compared the reports.

| Workload | arm64 | Ryzen |
| --- | ---: | ---: |
| 30,000 temporary expressions with an inline guard | 206 → 174 | 318 → 252 |
| 30,000 with an ordinary call | 99 → 97 | 143 → 140 |
| 20,000 replacements of a caller with an inline guard | 203 → 128 | 298 → 189 |
| 20,000 replacements of a self-recursive function | 90 → 90 | 129 → 130 |
| Kernel suite | 162 → 162 | 221 → 221 |
| Load Datalog | 65 → 65 | 82 → 81 |
| Typed suite | 65 → 64 | 85 → 85 |
| Build closed `depends` | 126 → 125 | 160 → 161 |

In two runs per binary in opposite orders, 300,000 temporary expressions
with an inline guard took 2.10 → 1.65 s CPU on arm64 and 3.17 → 2.40 s
on the Ryzen. Peak RSS averaged 52.0 → 49.5 MiB and 51.6 → 45.5 MiB.
There is a cost to keeping the links with the body. In the self-recursive
case each replacement fires the old patch but keeps the installed body
and its record. Peak RSS rose 1.6 MiB and 1.3 MiB. The typed suite also
rose 1.8 MiB on the Ryzen. The advantage is in repeated evaluation and
in avoiding scans of unrelated patches.

**Sharing conditional primitive calls and allocation retries** (2026-12-14).
A closed build of `depends` emitted 12,374 primitive slow paths outside inlined
bodies and 2,174 allocation retries. Many repeated the same call into C, heap
pointer reload and error check. Two stubs now do this work. The cache register
holds the continuation across C. The caller already restores the register from
the frame when it is live, since a collection may have moved the value.

Against 93128e26, using the same image on an M3 Max running macOS. The x86-64
build ran under Rosetta, so its timings include translation. Medians of nine
shuffled runs after warmup. Timers around the phases of `compile_code` measure
elapsed time in the JIT. Code size sums all functions generated during the run,
including any later freed. Address placement affects arm64 instruction sizes.

| Workload | arm64 JIT (ms) | arm64 code (KiB) | x86-64 JIT (ms) | x86-64 code (KiB) |
| --- | ---: | ---: | ---: | ---: |
| Load Datalog | 11.15 → 10.83 | 1578 → 1429 | 38.87 → 38.13 | 1750 → 1623 |
| Typed suite | 21.95 → 21.23 | 3664 → 3168 | 86.61 → 85.18 | 3770 → 3504 |
| Build closed `depends` | 23.03 → 22.59 | 3294 → 2921 | 82.65 → 80.57 | 3440 → 3246 |

Without timers the closed build took 130 → 129 ms CPU on arm64 and 492 → 482 ms
under Rosetta. Across three rounds of independent arm64 workloads the kernel
suite took 166 → 170 ms, the standard library install stayed at 52 ms and
the four THORN problems ranged from 3% faster to 1% slower.

Sharing unconditional calls as well made loading Datalog with
`SHEN_JIT_SLOW_PRIMS=1` take 376 → 494 ms CPU on arm64 and 839 → 1152 ms under
Rosetta. Keeping those calls local brought it back to 384 and 816 ms.
Inlined bodies keep their call sites for backtraces. Other trials deferred
restart labels until needed, bypassed the cache for immediate returns or sent
general structural equality to C. None consistently improved both builds
enough to justify more compiler state or losing the string and pair loops.


**Native x86-64 and the kernel suite** (2026-12-14). Compared the shared stubs
with 93128e26 on Linux on a Ryzen 5 5600X in a Hyper-V VM. Each runtime
loaded the same image. Medians after warmup, ten runs per binary for each
column, twenty for the kernel JIT and code columns and 48 for kernel wall
time. The wall clock runs used binaries without JIT timers.

| Workload | JIT (ms) | Generated code (KiB) | Wall time (ms) |
| --- | ---: | ---: | ---: |
| Load Datalog | 15.16 → 14.60 | 1951 → 1747 | 82.12 → 82.15 |
| Typed suite | 31.17 → 30.00 | 4214 → 3789 | 85.92 → 85.32 |
| Build closed `depends` | 30.08 → 29.29 | 3798 → 3488 | 161.60 → 161.04 |
| Kernel suite | 41.24 → 40.42 | 5414 → 5079 | 222.97 → 221.90 |

The earlier 2% kernel slowdown on the M3 Max did not repeat. With two
binaries, reversing every other rotation in `tests/bench/independent.py`
always put the baseline first. The driver now rotates once per round.
Ten rounds took 168 → 166 ms on macOS. A separate test ran 24 blocks
of four fresh processes per machine, randomly choosing ABBA or BAAB
for each block. Every kernel run passed all 154 checks. Median wall
time on the M3 Max was 172.15 → 172.34 ms. Comparing total times within
each block, the median change was −0.08% on arm64 and −0.46% on the
Ryzen. Approximate 95% bootstrap intervals from 5,000 resamples of
whole blocks were −0.79% to +1.03% and −0.77% to −0.23% respectively.
Of the 2,024 ways to pick three baseline-first arm64 pairs, 23% gave
a slowdown of at least 2% when comparing the two medians.

With `SHEN_JIT_SLOW_PRIMS=1` the Ryzen took 2.8% longer to load Datalog
in two trials. In the second, 18 pairs at the default 32-byte C function
alignment took 549 → 564 ms. With 64-byte alignment the same test took
550 → 551 ms, with a median block change of +0.64% (−0.33% to +2.02%).
This suggests sensitivity to layout. The normal load showed no such
slowdown. Keep the default alignment.

- **Where compilation time goes** (2026-12-13, M3 Max on macOS and Ryzen 5 5600X on Linux).
  In one instrumented closed build of `depends`, analysis and instruction emission took
  13.5 and 21.6 ms. SLJIT generated code in 3.5 and 4.5 ms, including 0.84 and 1.01 ms
  for 2,613 executable allocations. The default 64 KiB allocator needed only 53 and 55 chunks.
  Separate uninstrumented trials held the image fixed across runtime variants based on
  ee56fb41. Median process CPU over nine shuffled runs went from 125.8 to 126.8 ms
  and 158.7 to 155.7 ms with 1 MiB chunks. Neither 256 KiB chunks nor skipping zeroing
  of five scratch arrays gave a consistent improvement. Combining the arrays in one
  allocation helped 20,000 redefinitions through `eval-kl` (57.3 to 53.8 ms and
  80.2 to 77.5 ms), but saved barely 1 ms on each build. Combining register and call
  scans and counting labels alongside instructions saved under 1 ms on each build
  and on loading Datalog (eleven runs). Keep the simpler separate passes and allocations.

- **SLJIT without debug checks** (2026-11-02, M3 Max). Runtime 307 to 225 KB, JIT compilation about 13% faster
  (9,000 lambda forms 34 to 30 ms).
- **Freeing dead native code** (2026-11-02, M3 Max). A weak list frees the code of uncopied objects after a
  collection: 20,000 definitions through `eval` free 40,003 of 40,206 code objects, peak 122 to 114 MB, time
  unchanged. The profiler's 23% for SLJIT's allocator was its bias toward returns from the kernel: all compilation
  took 23 ms of 645. **Rejected:** bigger allocator chunks (1 MB), no change.
- **Compile-time cost of open inlining** (2026-11-03, M3 Max). Re-evaluating eight realistic definitions: 253 to
  310 µs a round, 269 without open inlining, 308 at depth 1, so most of it is the inlined code. Workloads outside
  the benchmarks lost 3 to 5%: open inlining 1%, the rest most likely backtrace bookkeeping.
- **A long literal list's constants** (2026-11-06, Apple M5, load 5 to 10, instructions retired, one run each, against the build before). A list past the 64 nodes that make one constant takes a slot per element, and adding each took a search that called `str` on both numbers of every pair, a `length` and an `append`. The search now tests `=` before `str`, and the pool is kept reversed with a count. `(length [0 1 2 ...])` by script, numbers: 1000 elements 0.93 to 0.14 G, 2000 3.75 to 0.39 G, 4000 15.35 to 1.34 G, 8000 62.72 to 5.11 G. Symbols, which never called `str`: 8000 7.97 to 6.72 G. Lowering the standard library, 3 runs each: 1.15-1.17 to 1.12-1.15 G. Only the lowerer's own generated files changed, so its output for the rest of the kernel, the bench programs and the ops tests is the same. Two NaN objects no longer share a slot, as `=` is false for them. **Rejected: `=` before everything,** in the search: 8000 numbers 5.11 to 4.03 G and symbols 6.72 to 4.02 G, but it would compare a closure or an absvector passed to `eval-kl` by structure, where nothing compares them now. **Still quadratic, not fixed here:** with `consumed_next` not calling `dead_after`, which allocates and clears a byte per bytecode word and scans for each cons of a run, 8000 numbers read 2.35 G and 16000 8.97 G, against 5.11 and 19.98. An index over the pool is not tried.
- **A cons chain with constant heads in one slot** (2026-11-06, Apple M5, load about 27, instructions retired, against the build before). Each cons of a run took a new slot, and `consumed_next` then walked the rest of the code for each, to prove the slot before it dead. The walk is the cost, not the byte per bytecode word it clears: reusing that array made no difference. A cons whose head is a constant, computed into a slot that is not a parameter's, now computes its tail in the same slot, which the next cons overwrites, so nothing needs proving. Long literals by script, one run each: 4000 numbers 1.34 to 0.67 G, 8000 5.07 to 2.38 G, 16000 19.96 to 9.09 G, 8000 symbols 6.64 to 3.98 G. What is left grows about 3.8 times per doubling, not profiled. A run with variable heads still walks: 4000 elements 0.83 G before and after. Kernel frames: 21,545 to 20,996 slots in all, and `shen.initialise-environment` 355 to 19; the largest is now 57. 3 rounds each: a 1000-element literal rebuilt 200,000 times 1.60 to 1.56 G, kernel suite 3.113-3.117 to 3.096-3.115 G, standard library lowering 1.12-1.15 to 1.11-1.14 G. proof-bench, same inference counts, steam 3.52-3.56 to 3.54-3.56 G, yql 4.48-4.49 to 4.45-4.46, thm13 25.70-25.91 to 25.75-25.94, rcc10 19.10-19.16 to 18.98-19.15. `make bench`'s suite read 1.03 overall and the independent workloads 0.74 to 1.22, but the suite's own control loops moved 1.01 to 1.23 under that load, so these say little. **Rejected: guarding on the top slot,** `D = Top - 1`, from a first version. It passed the kernel's check, but a chain in the last parameter wrote that slot and read it again, against what `docs/bytecode.md` guarantees, and the kernel has no such case. Leaving parameters out makes the top-slot test unnecessary. **Rejected: not walking in code past 4096 words,** sound and about as fast on these literals, as it cost every cons run in large functions a store, about one instruction a cons, including a kernel function of 4737 words.
- **An index over a code object's constants** (2026-11-06, Apple M5, load about 40, instructions retired, one run each, against the build before). Adding a constant still searched every constant before it, and the loader took each from the list by `nth`. Each builder now keeps a dictionary from a key to the constant's slot: a symbol, string or Boolean is its own key, a number `[n S]` with S what it prints, so 8 and 8.0 and 0.0 and -0.0 differ, and a list `[l ...]` of its elements' keys. A NaN and a value with no literal syntax get no key, so are never shared, as before. The loader walks the list once. It is `shen.dict`, portable to Shen/Scheme as a host; native `shen-jit.dict-find` is not. Against main with `dead_after`'s scan gone (#11), `(length [0 1 2 ...])` by script, numbers: 8000 elements 2.39 to 0.25 G, 16000 8.98 to 0.47 G, 32000 35.17 to 1.02 G; 8000 symbols 3.92 to 0.23 G; 8000 mixed 2.55 to 1.62 G; lowering the standard library, 3 runs each, 1.14 to 1.04 G. Against the build before #11, where that scan still dominated, 32000 numbers went 79.09 to 44.46 G. Only the lowerer's own generated files changed. The standard library's executable came out 64 KB bigger, but the same with the same semispace size: the symbols' cell array keeps the holes of symbols freed below the last one in use, and which those are depends on when collections fall.

- **Liveness buffers per compilation** (2026-11-07, Apple M3 Max, against the build before,
  five interleaved rounds). Reported by @pyrex41 in #17. Each `dead_after` walk allocated a visited-byte
  array and a work stack for the whole code object. They now belong to the compilation, with the visited
  bytes cleared before each walk, and are freed together at the end. Allocation failure keeps the store.
  Instructions retired: startup 31.94 to 30.93 M, kernel suite 3.121 to 3.094 G, stlib build 1.005 to 1.000 G.
  Two interleaved rounds of the benchmark suite gave the same 98 results and a time ratio of 0.977 over
  its 66 timed rows. The independent kernel, extension, contract and THORN workloads read 0.94 to 1.01
  of the earlier times; startup, about 4 ms, read 0.82.
  **Rejected: last-read pruning and generation marks.** On the same real workloads, the full #17 analysis
  added no benefit over buffer reuse, and generation marks matched clearing the bytes. A separate trial
  with a 4096-step work limit and no visited array made the kernel suite about 7.5% worse.
- **Long definitions in linear time** (2026-11-07, Apple M5, load 25 to 45, instructions retired, the table against the build before the constants' index; for the lowerer alone, main's lowerer and this one loaded into the same host). Five costs grew with the square of a definition's size. Fixing them: `mark` took the `length` of all instructions before and after each inlined call, and the builder now counts them. `add-code` appended each closure's code to the list, and now pushes it and keeps a count. In a named tail call, the test of whether a later argument reads a parameter's slot built a `union` of the variables of all later arguments at every argument. It now walks them once and stops at the first, and only when some variable of the code is in that slot, which in a frozen continuation none is. That nesting is what a Prolog clause body makes. `prim-arity` and `fixed?` scanned the 132 fixed names on every named call, and now look in a `shen.dict`, made on first use. The loader's `build_code` took each nested code with `nth` from the start. Each script below evaluates each definition, reading and installing included, and the figure after "read" is reading alone:

  | Definition | Main | This build | Read |
  | --- | --- | --- | --- |
  | A list of 6,400 inlined calls | 11.01 G | 5.01 G | 0.43 G |
  | 4,000 nested inlined calls | 2.28 | 0.36 | 0.27 |
  | A 400-clause `defprolog` | 2.37 | 1.62 | 1.40 |
  | A Prolog clause with 400 goals | 1.15 | 0.25 | 0.25 |
  | 3,200 lambdas | 0.76 | 0.49 | 0.44 |
  | 6,400 lambdas | 1.95 | 0.80 | 0.65 |
  | 12,800 lambdas | 5.95 | 1.39 | 1.16 |

  What the 6,400 calls still cost there was the search of the constant pool, which the index above now removes. The loader alone, this build with main's `loader.c`: 12,800 lambdas 1.73 to 1.39 G, 6,400 0.87 to 0.80. With the index and the reused liveness buffers, and the fixed names in a `shen.dict`, three alternating runs each: kernel suite 3.106-3.174 to 2.951-2.961 G, building the standard library's executable 0.823-0.839 to 0.760-0.765 G. Before those two, three runs each: lowering the standard library 1.147-1.150 to 1.046-1.051 G, kernel suite 3.153-3.174 to 2.975-2.988 G. proof-bench, 3 runs, same inference counts: steam 3.57-3.59 to 3.47-3.62 G, yql 4.49-4.61 to 4.44-4.61, thm13 25.83-26.33 to 26.14-26.35, rcc10 19.18-19.27 to 18.87-19.12, which is noise either way. The lowered output is the same: the generated files changed only for the lowerer itself, and with `Sealed` empty, where inlined code is marked, 15 shapes and the standard library's 326 definitions lower the same under both lowerers. **Rejected: walking the later arguments without the slot test first.** The Prolog clause stayed at 0.69 G, as each level walks all the goals after it. **Rejected: arities in the property list,** as `get` raises on a miss and formats a message. A table of 64 buckets by `hash`, from a first version, was about 0.3% faster on the kernel suite than the `shen.dict`, but the dictionary is code the kernel already has. **Not fixed:** `capture-index` appends each captured variable and takes a `length`, quadratic in a closure's captures, which are few.

  **Taken back, the same day, as they move no real work** (Apple M3 Max, instructions retired, median of 7, load about 3, against the merge). `add-code`'s count, the loader's cursor, and the test of whether `Env` has a variable in the slot before walking. The kernel suite reads 1.002, the stlib build 1.001, THORN set 1.003 and L 1.001, a list of 2,000 goals in one Prolog clause and 4,000 inlined calls 1.000. 4,000 lambdas in one definition read 1.91, and stay quadratic: that case works, and a pathological one gets no code.
- **Instructions and primitives found by hash, and sealed slots shared** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, 5
  interleaved rounds, against main). From an outside agent's branch, reviewed and measured that day. The loader found
  an opcode or a primitive by scanning their names for every instruction; it looks them up by the symbol's hash in
  tables of 512 slots. Independent workloads, as fractions of main before and after this: standard library install
  0.99 to 0.95, extension tests 1.00 to 0.97, contract examples 0.99 to 0.96, kernel suite 0.98 both. A load also took
  a constant slot for each sealed function it called, owned by no code object, so each `eval` that called one kept a
  slot for good: 20,000 `eval`s of `(append [1] (reverse [2]))` ended with 44,546 slots on main and 24,333 now, where
  the program keeps one slot per target, shared once bound. The first version shared unbound slots too, so a later
  load bound an earlier forward call to a definition that was then unsealed and replaced, as after a failed module
  load, where its first call would have found the new one. A slot still unbound when its load ends now stays that
  load's; `tests/cli.sh` has the case.
- **Slow paths not counted ahead** (2026-12-04). From an outside agent's review. A compilation took room for two slow
  paths an instruction, and `copy-bytes` makes four, one for each operand's type and one for each that may be a
  pointer with a length, so a definition of a dozen copies wrote past the array: it aborted, or failed later with an
  error that had nothing to do with it. Slow paths go in blocks of 64 now, which never move, as slow paths point at
  each other, and an instruction makes as many as it needs; the return addresses of raises in inlined bodies, which
  nothing points at, are an array that grows. `tests/kl/eval-cases.kl` defines one of twelve copies. The jumps to
  labels, 6 an instruction, still fit: a string equality branch makes the most, 6.
- **One walk for calls and loops** (2026-12-11, macOS arm64, against c25f5948). The entry check,
  loop alignment, register homes and cached memory now use the same scan of the instructions.
  An explicit `loop` and a self tail call still differ. In particular, copying the arguments of a
  self tail call can replace a buffer even when no store names its slot.
  Over eight alternating loads, time inside `compile_code` fell from 22.9 to 21.9 ms for `http/server`,
  11.7 to 10.9 for `datalog`, 23.7 to 22.4 for `git` and 30.1 to 28.5 for `http/server`, `datalog`,
  `regex`, `fs` and `json` together. Without instrumentation all 98 benchmark results agreed.
  The 66 timed rows gave geometric mean ratios of 1.00 and 0.99 in two rounds. The independent
  kernel suite took 174 ms either way and THORN ratios were 0.99 to 1.02. Kept for the simpler
  compiler, 39 lines shorter.

## Prolog and byte-buffer primitives

- **`shen-jit.arity` inline** (2026-12-27, Apple M3 Max, macOS arm64, and a Ryzen 5 5600X, Linux in a virtual
  machine, against the build before). A name's arity is the word after its function, which
  `shen-jit.function` already read in place, so both share that code. A name with no arity and a value that is
  no name give -1 there too. The cell is read each time, so an arity recorded later is seen. The mean over
  five code offsets of the median of three runs, in ns:

  | | M3 Max | Ryzen |
  | --- | --- | --- |
  | `(arity F)` | 11.8 → 0.8 | 15.6 → 1.1 |
  | `(fn F)` | 18.3 → 7.7 | 23.5 → 9.8 |

  Loading libraries does not show it. The runtime has 27 more instructions on arm64 and 37 on x86-64.

- **`shen-jit.s32!` inline** (2026-12-27, Apple M3 Max, macOS arm64, and a Ryzen 5 5600X, Linux in a virtual
  machine, against the build before). Every other store of an integer was inline, and typed code's own signed
  store too. It takes the path of the unsigned stores: adding 2^31 to a copy of the value moves the signed
  range onto the unsigned one, so the same test of the high bits checks it, and the value itself is stored. A
  loop that caches a buffer's address and length now does so for this store too. The mean over five code
  offsets of the median of three runs, in ns:

  | | M3 Max | Ryzen |
  | --- | --- | --- |
  | `shen-jit.s32!` | 25.8 → 1.3 | 35.1 → 1.5 |
  | `buffer.s32-le->` | 35.3 → 11.2 | 48.6 → 14.5 |

  The C runtime takes 13.9 for the second on the M3 Max. The runtime has 23 more instructions on arm64 and
  20 on x86-64. The cases catch six planted mistakes, in the bias, its register, the width and the value
  stored.

- **`shen-jit.bytes?` inline** (2026-12-27, Apple M3 Max, macOS arm64, and a Ryzen 5 5600X, Linux in a
  virtual machine, against the build before). It called the runtime, while `string?`, `absvector?` and
  `shen-jit.pointer?` tested the header in place. The type's number was all that was missing there, for a
  value and for a branch. A loop that asks it of a buffer and a string in turn took 9.1 ns a test on the
  M3 Max and now takes 1.1, and 11.5 and 1.0 on the Ryzen, the same at five code offsets. The runtime has
  11 more instructions on arm64 and 10 on x86-64.

- **One description per indexed access** (2026-12-16, Apple M3 Max, macOS arm64, against the build
  after the JIT stopped falling through `simple-error`). The JIT used to classify the same operation
  separately for cache selection, width, direction and emission. An opcode table for register code
  and a small decoder for primitives now give all four answers. The slow path reads the instruction
  again. Widths are in bytes and the index shift has its own field. A switch for register code took
  2.7% longer to compile the typed batch than the first table in 30 interleaved rounds. With the
  final table the 3,088 typed definitions compiled 1.2% faster than before and stage 0 was level.
  For 4,653 definitions including a new mixed-index loop, the SLJIT operations agreed after address
  relocation, both ordinarily and with primitives forced through C.
  The C fallback shares validation across widths. Passing the width from the dispatcher cost 4.5%
  on repeated signed 32-bit stores. Choosing it in the callee instead saved 5.8% over the original
  in 36 paired rounds. Forced C reads of unsigned 16-bit values cost 1.7% more. Ordinary reads were
  level, and signed 64-bit reads and writes, which always take this route, took 12% and 11% less
  time in separate runs. Ten buffer loops, lowering time, allocation and loading and running the JSON
  streaming example were level. The two files lost 44 lines of code together.

- **Inline `shen.lazyderef`** (2026-11-04, M3 Max). Variables are 1.00-1.04 steps from their value, so the cost was
  the call. `hamilton` 0.63, Einstein 0.76, kernel suite 0.96, executable 14 KB smaller. **Rejected:** fewer checks
  in it, through facts for slots known to hold absvectors (best of 15): `hamilton` 0.97, kernel suite 1.01, stlib
  install 1.02, for about 30 lines.
- **Byte buffers stay checked and in C** (2026-11-03, M3 Max). Checks cost 0.52 ns of a read: 1.36 ns against 0.84
  with none. No unchecked mode, or check per loop, until a real program shows the need. Written in Shen, only
  `bit-not`, `rotate32` and `bswap32` could move, freeing about 21 of 230 lines of C.
- **A bound missing in the inline `newpv`** (2026-11-10). It read element 1 of the bindings before checking that there
  were two elements, so on an absvector of one it read and wrote the word after it, there the head of the next pair. The
  C path and the inline `gc` checked. One comparison.
- **`bswap32`, `clz` and `ctz` inline** (2026-11-19, Apple M3 Max, load near 3, executables alternated against the
  commit before). Every big-endian 32-bit read and store on a buffer swaps its bytes with `bswap32`, which called C,
  as `clz` and `ctz` did at the end of each run of a presence map in the TCP stack on the `net-dsl` branch: with
  `popcount`, 16% of its lossy run's samples went to `sj_primitive`. Each is now an SLJIT instruction behind a test
  of the tag, and of the range for `bswap32`, with C taking what fails, so the results and messages are C's, zero
  and the extremes included; the differential test agrees on arm64 and on x86-64 under Rosetta. A typed loop of
  3.3 million `buffer.u32-be` reads, 25.4 against 18.4 ms; the TCP lossy run 187.0–187.7 against 172.6–173.2 ms,
  its UDP echo 24.8 against 23.0. `make bench` and `make bench-independent` were not run, as nothing they time
  uses these primitives. `popcount` stays in C, as SLJIT has no instruction for it.
- **`copy-bytes` finds both bases itself** (2026-12-04, Apple M3 Max at load 7, against the commit before). From an
  outside agent's review. A loop that reads a buffer keeps its base and lengths in registers, the lengths 0 for
  anything but bytes, which sends every index to the slow path, as none is below 0. `copy-bytes` took that base too,
  but its test is that the start and the count reach no further than the length, which a count of 0 at 0 passes, so
  a copy of nothing into 42 or a string gave the destination back where C raises "bytes: 42 is not a byte buffer".
  A kept length may also be cut to the loop's widest access, which only sent more to C. It now finds each base as
  outside such a loop. JSON's 6,000 objects, five rounds alternated: encoding level, 4.24 to 4.41 ms against 4.26 to
  4.38.

## Not tried yet

- **A bump-allocated code region, and a flag per cell for `redefine`'s scan** (2026-11-03, M3 Max). SLJIT's
  first-fit allocator held 28-36% of samples when re-evaluating definitions and the scan 8%, in a loop that
  redefines the same names. Either adds code without simplifying anything.
- **Rotating loops, with the exit test repeated at the back edge** (2026-11-03). Its backward jump must meet the
  body label's state, and in open loops it would pass by the patched jump. No estimate.
  For typed loops, the exit put after the body was tried and rejected: "A loop's exit after its body, rejected"
  (2026-11-17), under "Modules and typed programs".
- **Stores of pattern parts used further on** (2026-11-03, M3 Max). What remains of the pattern rows (a nested late
  mismatch 5.5 ns, Shen/Scheme 4.0) was judged to need a register allocator.
- **First-argument clause indexing** (2026-11-04, M3 Max). Sound. `hamilton` 0.66 with `edge` split by hand;
  estimated 6% on `subset`, 4% on `queens-8`, under 1% on the kernel suite. A lookup in 1,000 clauses takes 2.784
  µs against 0.043 for SWI-Prolog with -O.

**Reuse identical self loops** (2026-12-14). The earlier trial reused a
jump that redefinition had redirected through the function cell.
When both closures have the same code object, keep its jumps direct
and its patches linked until the code actually changes. Exclude loops
that read the running procedure, change inline body or call any other
guest code. The tests call old closures after a real change and check a
handwritten loop that returns the procedure in slot 1.

The first version cost 88.3 → 91.9 ms on the Ryzen for 300,000 direct
installs of an unchanged leaf, median of 31 shuffled pairs. Checking
slot use only after matching a loop and checking code identity only
when patching did not recover that time. Dropped both trials. Instead
retain the lengths already checked in the loader, skip both closure
scans without nested code and pack after the words in the instruction
buffer, saving a separate allocation. The final control took
88.2 → 85.8 ms on the Ryzen and 74.9 → 61.3 ms on the Mac.

Compared with leaf reuse alone. Median process CPU in milliseconds,
eleven shuffled pairs on each machine, including startup and exit.

| Workload | M3 Max, macOS | Ryzen 5 5600X, Linux VM |
| --- | ---: | ---: |
| Install and call an identical countdown 30,000 times | 143.4 → 57.7 | 186.7 → 74.1 |
| Three installs then 30 million tail calls | 25.1 → 25.1 | 20.6 → 20.2 |
| Change the constant every time | 91.9 → 91.5 | 115.5 → 114.1 |
| Reload numeric source 100 times | 58.1 → 56.2 | 69.7 → 66.2 |

The countdown compiled 249 bodies including startup, down from 30,248.
It kept 12,410 constant slots instead of 72,316. Peak RSS fell from
58.9 to 38.2 MiB on arm64 and 59.4 to 38.8 MiB on x86-64. Numeric
reloads compiled 301 bodies instead of 400. An apparent slowdown on
the short deep-stack control disappeared over 51 further pairs on the
Mac (8.73 → 8.71 ms).

## Returning from C with a live frame (2026-12-17, Apple M3 Max, arm64)

Against the build after the typed kernel experiments, make a returning runtime call responsible for the
exception check and successful resumption. Publish before setting up the
arguments because publication takes R3. Shared stubs check their own result.
Entry growth has only a window, a terminal raise never resumes, and a
guest call can destroy raw registers. Keep those paths distinct. A single
transfer walks the same physical placements in both directions. This avoids
two definitions of what survives without another live-register list.

With a common build ID the image matched. Across 1,559 stage 0 and 3,017
typed definitions normalized SLJIT output matched. JIT and SLJIT allocation
probes counted the same 14,222 and 34,022 requests and the same requested
bytes. Median compilation CPU over 16 alternating pairs was 15.38 to 15.44
and 34.30 to 34.61 ms. Over ten pairs, typed loading, sealed HTTP loading,
JSON decoding and encoding and Datalog reachability moved between −1.1%
and +0.4%, with every paired interval including zero.

## Native code ownership (2026-12-17, Apple M3 Max)

Registration now owns the packed site and patch layout, label resolution and tracking before
publication. Interrupt recompilation keeps old frames indexed. Collection removes dead bodies
from both indexes even if profiling must reserve their addresses. Both cases can use the same
permanent list because shutdown only needs the allocation base.

Against the same operations inside compilation and sweeping, 30,000 evaluations under periodic
collection freed 30,002 bodies in both builds and zero with perf maps. Normalized SLJIT traces
and requested allocation matched on startup and captured typed code. Median compile CPU over
16 pairs went from 15.04 to 15.10 and 34.00 to 34.36 ms respectively. Ten paired runs of
evaluation, redefinition, typed tests and HTTP loading showed no clear change.

## Keep trace eligibility through a cleanup boundary (2026-12-17, Apple M3 Max)

Finally and apply are about to push a handler when they ask whether an error
can keep its original trace. Tracking already pushed its handler. Each now
passes the number outside the boundary to trace_through, which returns the
previous depth. A second version returned the new depth and left each caller
to install it. The shared operation makes the save and change a single step.
The sentinel for a callback into C still lets the callback inspect the error.

Against the repeated tests, twelve rotations of successful and caught apply
calls took 0.3% and 0.4% less time. Cleanup on success and on an error took
1.4% and 0.1% more. Returning the new depth gave −0.6%, −1.2%, +3.8% and
+1.0% respectively. Both preserved the trace when a saved program caught
one error, then another crossed apply and a failing cleanup. The selected
version matched normalized JIT emission and compiler allocation.

## Reuse branch scratch while translating inline spans (2026-12-17, Apple M3 Max)

The lowerer counts instructions including inline markers. Native emission needs
positions in the compacted stream, while closed analysis still needs the original
names and paths. Before branch analysis starts its worklist can hold one offset
per instruction. A span at or beyond the end maps directly to the compacted length.
This removes the separate offset allocation and the instruction count in CodeShape.

Against a separate map, 3,017 typed definitions needed 31,341 instead of 34,022
JIT and compiler allocation requests, 618,608 fewer bytes. Median compilation
CPU over sixteen rotations went from 36.29 to 35.99 ms, startup from 15.81 to
16.08 ms. Moving runs of instructions or filling offsets in the shape scan
took 35.89 and 36.25 ms on typed input with the same allocation, so kept the
simpler translation. All three matched normalized emission. Eight rotations
of typed tests, HTTP and kernel moved by at most 0.4% for the selected version.

## When to enable loop interrupt checks (2026-12-17, Apple M3 Max)

Kept the transition at the first REPL prompt. The alternative of always
polling removes invalidation, but charges ordinary programs. Against the
on-demand checks, median time over sixteen alternating runs for 40 million
sealed self tail calls went from 21.9 to 27.4 ms. Typed heat went from 46.7
to 52.2 ms and spectral from 11.9 to 12.5 ms.
All five typed numeric checks agreed. HTTP load generated 2,256 KB of
native code without checks, 2,305 KB with them. Compiling 3,017 typed
bodies took 35.24 vs 35.47 ms CPU over fifteen rotations, requesting
61,663,623 vs 62,037,455 bytes from the JIT and SLJIT.

Enabling checks at launch for apparent REPL invocations, still installing
the signal handler at the first prompt, took HTTP preload followed by a
definition and a call from 68.0 to 64.2 ms and 2,319 to 2,114 compilations.
Plain REPL startup with one addition saved six compilations and 0.1 ms.
The launcher owns option parsing. A final -r could also be an argument,
and the REPL accepts arguments after -r. Even exact prediction for these
commands would still need invalidation for a dynamically entered REPL.

A scratch mark on code with loops or tail calls let the walk invalidate
only those bodies and their closures. HTTP preload to the same interaction
took 67.9 ms and 2,220 compilations. That still needs the collection, both
walks, locking and retention for active frames, plus maintaining the mark
when definitions reuse native code. Dropping just the entry check for
tail calls still let the named countdown stop on Ctrl-C but left a closure
tail-calling its argument running when passed itself. Added that case.

## Float arithmetic against the C runtime (2026-12-24, Apple M3 Max)

Boxed float loops took 2 to 3 times 0.21's time and the numeric programs
1.2 to 2.3 times. No gate timed them. The bundled suite did not show it.
Compared the machine code of the hot loops of both. Four causes, each
with its own change. Times are the best of 3 to 5 alternating runs, in ms:
0.21, before, after.

**Floats went through integer registers.** A load from memory to a float
register took an integer load and a move between register files, and a
store the reverse. In a chain of operations each adds cycles to every
step. Added a store beside the direct load that calls to C used.

| | 0.21 | before | after |
| --- | ---: | ---: | ---: |
| 10M steps of `(+ (* X 0.999) 0.25)` | 33 | 101 | 33-38 |
| 10M steps of `(+ X 1)`, X a float | 13 | 46 | 18 |
| boxed mandelbrot | 80 | 108 | 85 |
| boxed spectral | 125 | 161 | 128 |

**Bounds waited on the stack.** A register loop on ARM64 kept a buffer's
base and lengths only in the registers that its words left free. Red-black
relaxation uses eleven words, so each access loaded both again, while
saved registers held managed slots that the loop did not read. Bounds now
take saved registers too, up to three from the managed slots. Checked
arithmetic, conversions and moves use their operands in place, and the
division test compares with zero in one instruction.

| | 0.21 | before | after |
| --- | ---: | ---: | ---: |
| heat, float registers | 45 | 85 | 54 |
| heat, typed | 45 | 86 | 55 |
| spectral, typed | 11.6 | 15.5 | 12.8 |

What is left of heat is one instruction per access: C addresses memory by
base and index, and this code adds them first.

**Boxed loops checked the buffer at every access.** The C runtime works out
the base and lengths of a buffer once for a loop, also for the primitives
with tagged indices. Here only raw operations did so, and `u8` or `f64` in
an ordinary loop tested the type, read the header and looked for a pointer
each time. Such a loop now shares the bounds of the raw one, with the same
refresh after any call that may collect or end a pointer.

| | 0.21 | before | after |
| --- | ---: | ---: | ---: |
| boxed matmul | 320 | 381 | 314 |
| boxed heat | 526 | 649 | 527 |

New cases loop over buffers at both ends, at mixed widths, after a
collection, after a pointer dies and with exchanged arguments. Leaving out
the refresh, the wider check, the write limit or the test for a changed
argument each fails them.

**A call to C saved every register.** The bridge used the entry sequence of
compiled code: 18 registers and a native frame of 1,088 bytes, for a body
that needs four registers. On ARM64 it now saves those four. A call to
`sqrt` takes 37 ns instead of 51, and 10 in 0.21, and boxed n-body 45 ms
instead of 53, and 35 in 0.21. The rest is checking and copying arguments.
Leaving out the zero fill of the argument area saved 4 ns, and reading
`errno` 1 ns. Kept both.

The bundled suite stayed at 0.94 of 0.21 over 64 rows.

**An addition and a move at every access.** Larger Datalog queries took
1.15 to 1.27 times 0.21's time, all of it in two compiled joins. Each word
loaded went through a scratch register, and each access to a kept buffer
first added the index to the base, which is also what was left of heat. A
load now goes straight into its register. A loop keeps the address of the
buffer's first byte, and ARM64 adds the index, scaled where the operation
scales it, in the load or store itself.

| | 0.21 | before | after |
| --- | ---: | ---: | ---: |
| nonlinear, dense | 133.4 | 169 | 136 |
| skewed join | 92.1 | 108 | 101 |
| closure, sparse | 80.1 | 92 | 85 |
| heat, typed | 45.7 | 55.0 | 47.3 |
| spectral, typed | 11.6 | 12.8 | 12.2 |

A float store from the frame first read its value into the register that
held the index. No suite reached that, as it takes more floats and words
than there are registers, in code without a loop. A new native case does.

Leaving up to five saved registers for bounds instead of three changed
nothing. x86-64 keeps bounds in the frame and still adds the index.

## One liveness pass for the collector and the emitter (2026-12-24, Apple M3 Max)

To leave out a store or fuse a test with its branch, the emitter walked the
code ahead of each to see whether anything still read the slot, following
both sides of every branch up to 64 edges. In samples of the kernel suite
these walks and the decoding under them took some 6 of 38 ms of compiling.
The pass that finds which slots a call leaves dead for the collector already
has the slots live before each instruction, so it now keeps them, and the
emitter tests a bit.

Both ways side by side, over the kernel suite and loads of `datalog`, `smt`,
`http`, `regex` and the numeric modules: of some 136,000 questions, 9 that
the walk could prove the sets could not, probably as they keep what any
handler of the function reads. The sets proved 2,262 more, as the walk gave up
at handlers and after 64 edges.
Functions without calls now need the pass too. Against 0.21, medians of
10 alternating loads, as CPU time, and of 7 runs of the suite, as wall time:

| | Before | After |
| --- | ---: | ---: |
| Startup | 1.20 | 1.10 |
| `datalog` | 1.14 | 1.11 |
| `http` | 1.13 | 1.06 |
| `smt` | 1.16 | 1.07 |
| Kernel suite | 1.07 | 1.04 |

## Fewer jumps in tests and in the float path (2026-12-28, Apple M3 Max and Ryzen 5 5600X)

A survey of 227 small cases against the C runtime left three differences in the code
the JIT makes. The baseline is `c6c93c7e`.

- **`tuple?` and `vector?` as values tested the type and the length apart,** and each
  test had its own true and false, so that the answer took up to three jumps in a row.
  They now make the one test that the same primitives make before a branch, and
  the answer is false until the last test passes. Every other type test takes this
  shape too.
- **Floats went to a block that jumped over a jump.** The block for operands that are
  not both fixnums began by skipping the way out to the exact helper, as all its
  misses had to jump to one place. The helper now comes first and the misses jump
  back to it. An overflow goes to the helper at once, so floats no longer ask
  whether both operands are fixnums.
- **A comparison before a branch jumped over a jump** when it held. It is now inverted
  and falls through.

Among the conditional jumps of 211 functions compiled on x86-64, those that land on
another jump went from 1,131 to 148 of about 10,600, 1.4%, where the C runtime has
3%. The code is 0.4% smaller.

ns, less the empty loop:

| | M3 Max before | after | C | Ryzen before | after |
| --- | --- | --- | --- | --- | --- |
| `tuple?` | 0.79 | 0.39 | 0.36 | 1.08 | 0.44 |
| `vector?` | 1.06 | 0.51 | 0.46 | 1.29 | 0.65 |
| `>`, floats | 1.30 | 1.05 | 0.99 | 1.94 | 1.51 |
| `+`, floats | 1.25 | 1.12 | 0.96 | 1.81 | 1.61 |
| `*`, floats | 1.28 | 1.13 | 0.94 | 1.99 | 1.57 |
| `/`, two integers, inexact | 1.67 | 1.11 | 5.32 | | |

THORN's four sets take 0 to 2% less on the M3 Max. The benchmark suite's mean is 0.998
of 68 rows there and 0.996 of 70 on the Ryzen, and the kernel's tests take the same
time. A Prolog call took 12% more on the Ryzen, but the same as before once any
function was compiled before it.

Not done:

- **Short jumps on x86-64.** A jump of two bytes in place of five or six would save
  1.6% of the code. Of that 0.2% is in jumps back, whose distance is known. The rest
  needs a second pass that moves labels, loop alignment, return addresses and the
  words before them.
- **Sending a branch through a label straight to where its jump goes.** About 220 jumps
  that land on a jump are left in those functions. The ones read came from the length
  test of the string primitives, from `or`, and from an `if` whose value is another
  `if`. C keeps more of them.
- **The same shape for `cons?`, `symbol?` and `integer?` as values** was tried and made
  no difference.

Nine eval cases now compare a float with an integer past 2^53 while other values stay in
registers. Leaving out the reload after the helper passed every case before.

## Small paths that the C runtime had (2026-12-29)

Comparisons of release 0.21 with today's runtime, an operation at a time
(`make bench-operations`), showed paths that the Shen/0 runtime had not taken over. Each was
put back on its own. Times are ns, before and after, best of 5 or 7, with the C runtime's
last.

**A global set after the code that uses it compiled.** The code read the global's number from
its symbol each time, and now gives a published name its number while it compiles. The slot
holds no value until the first `set`. A private name, which can die, is still read each time.

| | M3 Max | Ryzen VM |
| --- | --- | --- |
| Read it | 1.39, 0.86 (0.91) | 1.53, 0.66 (0.65) |
| Set before compiling, for comparison | 0.86, 0.86 | 0.66, 0.66 |

**A float divided by 2, 4 or 8.** Division by a constant power of two shifts a multiple of it,
and sent all else to the runtime. Now the rest divides in line, as by any other constant.

| | M3 Max | Ryzen VM |
| --- | --- | --- |
| `(/ X 2)` | 16.3, 4.2 (4.1) | 18.8, 8.2 (8.2) |
| `(/ X 8)` | 15.8, 3.6 | 18.2, 7.5 |

**`(= X 5)` in a test, where X is an object.** Only a float can equal an integer, and any other
object now goes on to the other branch at once. It went through the stub that compares
structures. As a value, not a test, this was done already.

| | M3 Max | Ryzen VM |
| --- | --- | --- |
| X is a string | 2.02, 1.12 (1.25) | 2.81, 1.08 (1.51) |
| X is 5.5 | 2.39, 2.36 | 3.27, 3.05 |

The code generated for `tests/typed.shen` grows by less than 0.1%.

**Vectors of 9 to 15 elements.** `(absvector N)` with a constant N writes the elements in line up to
15, as in C. The limit of 32 was compared with the tagged number, so it was 8. A first
version compared the untagged number as signed, and looped on `(absvector -1)`.

| | M3 Max | Ryzen VM |
| --- | --- | --- |
| 9 | 2.84, 1.83 (1.48) | 3.75, 2.66 (2.91) |
| 15 | 3.84, 2.82 | 4.84, 3.89 |

**Counting and rotating bits.** The three masks that `popcount` needs are immediates on ARM64, where
each took four instructions to load. On x86-64 `ctz` uses TZCNT, whose older form BSF is slow
on AMD: a processor without TZCNT runs the same bytes as BSF, which differs only for zero, so
that is tested for and no check of the processor is needed. A rotation by a constant holds it.

| | M3 Max | Ryzen VM |
| --- | --- | --- |
| `popcount` | 1.54, 1.07 (1.06) | 1.87, 1.87 (1.72) |
| `ctz` | 0.68, 0.68 (0.59) | 1.51, 1.08 (0.86) |
| Rotate a word | 0.53, 0.52 (0.54) | 0.76, 0.65 (0.54) |

**Not done:**

- **`clz` with LZCNT** (1.73 ns on the Ryzen VM, 0.76 in C). A processor without it runs BSR, whose
  result is another number, so this needs a check of the processor, which the runtime has none of.
- **A constant mask of a word held in the instruction** made no difference on either machine.
- **Saving an executable** takes 1 to 2 ms longer than the C runtime's 5.7, as objects are written
  a word at a time. It happens once a build.
- **Lists compared with `=`** take up to 0.8 ns more for lists of 3, in the way to the stub, and are level
  for long ones.
- **The builder's collections and the program lock.** The builder holds it throughout while isolates
  run, where the C runtime held it only while it freed native code. An isolate that interns a new name
  meanwhile waits. Narrowing it means showing that all else a collection reads can change under
  it, for a gain only in that case.

## Counting leading zeros with LZCNT: taken out (2026-12-30, Ryzen 5 5600X)

`shen-jit.clz` takes 1.73 ns on the Ryzen VM against 0.76 in 0.21. It runs BSR, slow on AMD, with a test for zero, where SLJIT used
LZCNT if the processor had it. For a day the shared stubs had one more routine that counted the zeros in front of 1 with
LZCNT's bytes, which gives 63, or 0 on a processor that runs them as BSR. The result said which form to emit.

`clz` then took 0.87 ns. That was all: `hyperloglog.add-string!`, for which it was made, takes 25.1 ns without it and
26.8 with it, best of 5 runs that alternate, where an earlier measurement had it 4% faster. It needed a
machine operation on both targets, a field, the routine and a test that ran both forms, for one instruction of one
primitive on one target. Leaving out only the test for zero, which the fixnum form never needs, gave 1.51 ns.

## The libraries' own work against 0.21 (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

Single operations hid a gap in HyperLogLog. So 0.21's libraries, the same Shen code, ran on 0.21's runtime and on this one,
with a workload for each and a few for plain code. Best of 50 to 75 runs, over 0.21's time:

| | M3 Max | Ryzen |
| --- | --- | --- |
| parse JSON, encode it | 1.04, 0.99 | 1.02, 1.00 |
| compile a regular expression, capture, search | 1.02, 0.97, 0.97 | 1.05, 0.97, 1.01 |
| prove with `smt` | 0.83 | 0.81 |
| parse Markdown, run a grammar | 0.94, 0.92 | 0.96, 1.02 |
| factorials with GMP | 1.03 | 1.06 |
| add strings to a HyperLogLog | 1.30 | 1.21 |
| estimate its count | 1.20 | 1.00 |
| sort a list, `assoc` | 0.94, 1.00 | 0.95, 0.82 |
| `put` and `get`, split a string into words | 0.83, 0.96 | 0.81, 0.95 |
| `str`, `read-from-string`, `make-string` | 0.88, 0.95, 0.76 | 0.97, 0.85, 0.66 |

**One test for a string or a byte buffer.** The estimate is a typed loop that reads a byte and adds a float. Before each
read it tested the buffer's type three times, a foreign pointer first and a byte buffer second. The C runtime
masks out the bits in which strings and byte buffers differ and compares once, with foreign pointers out of the way. A
read now does the same here, in less code than before. A register takes 1.32 ns instead of 1.59 on the M3 Max, as in 0.21, and
1.95 instead of 2.16 on the Ryzen. Adding a string gains 4% on the M3 Max, and filling a view 5% on the Ryzen.
The other operations are level.

Adding strings stays behind, by the hash of a short key above all: see
[its fixed cost](platforms.md#the-fixed-cost-of-hashing-one-short-key-2026-12-29-apple-m3-max-and-ryzen-5-5600x).

Tried and left out:

- **`fmov` of a constant on ARM64**, as SLJIT wrote 0.5 and 1, where the JIT builds the bits in an integer register and
  moves them. Loops that multiply by and add constants, or compare with them, were level. They wait for the
  arithmetic, not for the constants.
- **An entry of its own for `=` on two pairs**, without the list of pending comparisons. Equal short lists take 0.65 ns more
  than in 0.21, and this gained 0.2 ns on the M3 Max and nothing on the Ryzen, where nested lists lost a tenth. As it is, lists
  that differ take 0.9 to 3.4 ns less than in 0.21 and nested ones 2.3 to 5.
