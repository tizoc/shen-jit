# Lowering, bytecode and inlining

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Terms used below. Before → after numbers and bare ratios compare a change with the build just before it, unless the
entry says otherwise, and a ratio is new time over old, so 0.76 is faster. The campaign is an earlier prototype's
benchmark set of 156 timed rows: canonical micro-benchmarks, and "other drivers" for calls, applications and Prolog.
"× Shen/Scheme" is a multiple of the campaign's recorded Shen/Scheme time. Open code can be redefined; sealed code
cannot. The kernel suite is the kernel's `tests/runme.shen`; the stlib install loads the standard library.

## Bytecode and lowering rules

- **Rebuild stage 0 under the new host** (2026-12-21, macOS ARM64,
  against the checked-in generated file hashes). Writing an arity property
  worked on the pinned host and Shen/Scheme. On a current launcher the
  separate arity table still held the old value, changing calls in the
  generated lowerer. Read the effective arity back and use the dedicated
  setter only when it still differs. Clean builds under the pinned
  release, Shen/Scheme, the 0.21 launcher and Shen/0 all matched the
  same manifest.

- **Choose the inline form before closing the builder** (2026-12-17, Apple M3 Max,
  macOS arm64, baseline after the JIT slot fact changes). A successful register
  builder already passed the computation test. Read that decision from the
  builder and check calls on its reversed instructions. This avoids extracting
  the instructions again, reversing them for containment and copying the code
  list to append the inline form. The backward walk now rejects a tail call
  directly when checking containment. Keep the one-argument code constructor
  used by native assembly.
  - Combining computation detection with the backward walk added an accumulator
    to both uses with no consistent application gain. Recording loop emission
    in the builder cost a field on every attempt to save an infrequent scan.
    Kept these two questions separate from call safety.
  - Twenty paired rounds, five passes per batch over 340 definitions each,
    sealed with numbers loaded. Paired median lowering time fell 3.5% on the
    recursive sample, 5.4% on the nonrecursive sample and 4.0% on the mixed
    sample. Occupied heap growth without collection fell by about 38, 50 and
    49 kB per pass. Across fourteen pairs the typed suite, HTTP, Datalog,
    kernel tests, THORN, reachability, eval and definition loading all moved
    within 1.1%. The tracking workload took 3.1% less time.
  - Both hosts produced identical bootstrap files. Across 4,635 shared
    definitions symbolic bytecode and normalized SLJIT traces agreed, including
    forced C emission. The image shrank by 900 bytes. Compiling the bootstrap
    definitions requested 18 fewer allocations and 26,396 fewer bytes.

- **One use check for frozen variables** (2026-12-17, Apple M3 Max,
  macOS arm64, against the build after reserving stable root arrays).
  The old check counted thaws in the first three arguments of `shen.bind!`
  but substitution skipped those arguments. Dropping the binding could then
  leave a reference to the missing closure. Substitute in all three before
  expanding the continuation. Tests observe both the value before binding
  and the order of effects.

  Revisited two [earlier trials](kernel.md). The use count and a flag for
  a binding now serve both ordinary thaws and Prolog continuations. An empty
  result stops the walk on escape or shadowing. This also removes a second
  substitution walker's rules. Kept tail position separate because it decides
  when a thaw can jump. Encoding the flag in the sign of the count or mixing
  numbers and lists saved some pairs but made the rules harder to follow.
  Reusing variable and constant nodes more than paid for the pair in the
  mixed binding case (6,088 → 5,992 bytes). A single ordinary thaw still
  cost 32 extra bytes.

  Median paired times over 22 rounds, reading the forms once, fell 2.4%
  for normalisation and 1.6% for full lowering of 59 definitions containing
  freezes. Full lowering allocated 7,696,725 → 7,698,603 bytes per pass.
  Looking up each symbol in the pattern bindings cut sharing time by 12.7%
  over 74 definitions. Checking all three types in one walk per parameter
  cut classification time by 58.9% over 240 annotated definitions and
  allocation from 49,818 to 32,102 bytes. A table for all parameters
  cut that time by 83% in a separate trial but took 39,322 bytes and
  had no consistent advantage loading HTTP, typed code or Datalog or
  building the closed `depends` program. Kept the simpler per-parameter walk.

  In 14 pairs the eight application timings ranged from −2.3% to +1.1%.
  Peak occupied heap rose by at most 49 KiB. The same 4,710 definitions
  produced identical bytecode and SLJIT operations after addresses were
  normalised, also with primitives forced to C. The lowerer itself lost
  five definitions and the executable shrank by 2,188 bytes.

- **Builder state and temporary lifetimes** (2026-12-16, Apple M3 Max,
  macOS arm64, against the build after ordered promotion). Number each
  instruction, constant, capture and nested function on insertion. Keep
  each list reversed until the code is finished. Adding each nested
  function used to copy and count all its siblings. The two extra counts
  cost 16 bytes per builder. Create the constant dictionary only when
  there is a shareable constant.
  - In a stress case lowering 128 sibling freezes, removing callbacks
    from closure construction took estimated allocation from 235,213 to
    230,093 bytes. Numbering the lists brought it to 104,141 and making
    the dictionary optional to 90,726. The final version took 11.8% less
    time over 10 pairs. A curried lambda went from 3,693 to 3,338 bytes
    and took 4% less time. With no GC, peak heap dropped 449 KiB
    loading HTTP and 233 KiB running the typed tests, and grew 474 KiB
    in the definition and tracking workload.
  - The two register counts before a let and the actual result of
    unboxing tell whether its register is new and still on top. This
    saves building a pair and looking up the binding twice. Loops and
    frozen expressions now share the scope for a local exit. Keep a
    fresh builder for a register retry so there is no state to undo.
  - Sharing the numbered insertion helper with `emit` put a call on
    every instruction. Keep the two writes in `emit` so it can inline.
    Across 24 interleaved rounds, lowering 12 batches took 0.84% longer
    than the baseline with the call and 0.71% longer without it. The
    direct version saved 1,352 executable bytes over the shared one.
  - In 20 more pairs the retained version took 0.68% longer to lower
    the batches and 0.31% less time running ten loops. Both intervals
    included zero. Allow for a small lowering cost. Estimated allocation
    across the twelve definitions grew 225 bytes out of 1.76 MB. Over
    16 pairs HTTP, the typed tests and Datalog were within 1% and the
    tracking workload took 3.2% less time. The two lowerers produced
    identical stage 0 code given the same final sources. Normalised
    native traces matched for 4,282 bodies in both primitive modes.

- **Primitive descriptions and lookup** (2026-12-16, Apple M3 Max, macOS
  arm64, against the build after constant slot ownership). The two final
  primitive numbers, `raise-cond` and `shen-jit.field`, now have ordinary
  name and arity entries. Dropping an unused pointer from every entry
  shrank the table from 3,528 to 2,384 bytes. Format 7 still checksums
  the same prefix. A comparison against the old loader matched all 149
  packed primitive instructions and rejected 287 wrong argument counts.
  The lowerer needs its own names on a bootstrap host. The self-hosting
  test compares both inventories, accounting for the two emitted only by
  the lowerer and for `eval-kl`, which lowers to a call.
  - Share one probe loop for the separate opcode and primitive tables.
    Storing name pointers in the hash slots took 14 KiB more static
    storage. It saved 0.9% on typed code and 1.4% on kernel code in 30
    rounds installing already parsed forms against the compact version.
    Keep the compact indices. The first shared lookup took 2% longer on
    the kernel forms, and forcing it inline did not reliably help.
  - Walking back from the head of each instruction to fetch each fixed
    operand and then to find the variable tail was unnecessary. Carry
    the list of remaining operands through both loops. In 24 rounds that
    took 2.1% less time for typed code and 0.9% less for kernel code
    than before the change. Forcing the lookup inline gave no clear
    benefit. Both guest allocation and the sizes and number of C
    allocation requests in the loader and program builder matched.
  - In 32 final pairs, installation took 1.9% less time on typed forms
    and 1.2% less on kernel forms. Lowering and execution were within
    0.2% over 20 pairs. All seven application and build timings included
    zero change in their 95% intervals. Two runs of 160 startup pairs
    did too. The typed tests retained one extra error string (56 bytes)
    because the addresses of the literals changed which messages shared
    a cache slot. Normalized native emission matched for 4,653 bodies,
    also with primitives forced through C.

- **One emitter for discarded expressions and values** (2026-12-16, Apple M3 Max,
  macOS arm64, against the build after the loader experiments). In register code,
  pass `effect` through the ordinary expression and branch rules. A branch that
  raises still needs no jump, and an inlined store need not copy its result.
  Slot, register and discarded results now share the join for a non-tail loop.
  Sharing store recognition separately saved another three lines. Releasing the
  store's temporaries twice cost about 160 bytes per lowering of the buffer fill
  loop, so the effect case uses the enclosing release. The two steps removed 19
  and 3 lines, and 234 and 288 instructions from the lowerer's own bytecode.
  All 4,666 functions with unchanged KLambda gave the same code. Over 24 rounds
  rotating the three builds, paired median changes from the original were +0.2%
  for lowering twelve functions repeatedly and +0.2% for seven byte loops, both
  within noise. Lowering each function once used about 3.2 KiB less in total.

- **Rejected keeping a field plan for register exhaustion** (2026-12-16,
  Apple M3 Max, macOS arm64, against the build that skips terminal call
  scans). When hoisted arithmetic or
  a narrowed bound leaves too few registers, the lowerer starts again with
  both disabled. In the span-many pressure test, repeating the analysis and
  field plan took 115 of the retry's 186 µs and allocated 48 of its 114 KiB.
  Tried keeping the field-only body and parameter environment and emitting
  them with a fresh builder and the same parameter layout. Over 32 alternating
  pairs, lowering span-many took 26% less time and allocated 259 KiB instead
  of 307 KiB. Bytecode agreed for 72 buffer and control cases and 72 generated
  loops, including 16 that recovered a register loop and 28 that went on to
  box. None of 1,512 typed library or 41 numeric and tracer definitions retried.
  Keeping two bodies added about 80 bytes per successful lowering with optional
  computations and six source lines. It also required the new layout to agree
  with the saved environment. Keep rebuilding on the rare failure.

- **Rejected combining guard removal and field substitution** (2026-12-16,
  Apple M3 Max, macOS arm64, against the build that skips the last operand's
  call scan). Tried both rewrites in one walk. A returning call in a removed
  guard can change where the next walk stops. A substituted field can expose a
  new alias of the parameter through nested lets. In either case, or on any
  surviving type test, the lowerer restored the fresh name counter and ran
  the original passes. Rejecting every compound alias ruled out 43 of 44 plans
  in a sealed load of 72 targeted definitions. Checking for substituted fields
  in those aliases admitted 42. The two remaining type tests were in
  `buffer-loop.typed-again` and `buffer-loop.marked`.
  - Measured the heap cursor around each pass without collections. Guard
    removal allocated 463,984 bytes, type analysis 92,768 and field collection
    448,784. The combined walk including fallback allocated 541,280 in all.
    Over 32 alternating pairs without instrumentation, lowering the ascending
    sum took 4.1% less time, the register retry 12.4% less and the two fallbacks
    13.9% and 10.3% more. All 72 definitions kept their bytecode.
  - The buffer register suite took 0.8% less time over 30 pairs. Typed loading,
    closed numeric builds and loading HTTP and IPv4 showed no clear benefit.
    Re-lowering 1,512 typed library definitions and 41 numeric and tracer
    definitions never reached guard removal. The narrow gain did not justify
    16 more core lines, 271 more stage 0 instructions and a second set of
    rules for when substitution is safe.
- **Stop scanning the last operand for calls** (2026-12-16, Apple M3 Max,
  macOS arm64, against the build that collects bounds on the exact index).
  The pre-call walk matches replacements directly. An unmatched operation
  still visits its arguments, but the last has no sibling to protect. A call
  there still stops the enclosing walk where something follows. Constants
  and closures pass through unchanged. The lowerer lost 24 stage 0 instructions.
  - In an instrumented load of 72 targeted definitions and their dependencies,
    the old dispatch found 223 replacements in 11,116 attempts. The three
    walks visited 14,474 expressions in both builds. Skipping terminal scans
    cut visits inside `calls?`, including list tails, from 315,948 to 207,120.
    Of 48 loop plans only the register pressure case `span-many` retried.
    Lowering 1,512 typed library and 41 numeric and tracer definitions again
    reached planning 82 times without a retry.
  - Over 32 rounds in rotating order the ten targeted cases with a guard took
    2.5–10.6% less time to lower and about 0.2–0.6% less heap per lowering
    (peak heap after 301 versus one without collection). The seven buffer
    execution timings moved by −0.35% to +0.44%. All 72 definitions kept their
    bytecode. Across six alternating pairs, the 65 benchmark rows of at least
    2 ms took 0.999 times as long.
  - **Tried separately:** returning a call flag with each rewrite cut another
    9% off lowering the ascending sum and 25% off the retry. The buffer
    register suite took 2.9% less time over 30 pairs. Typed loading, closed
    numeric builds and loading HTTP and IPv4 showed no consistent gain.
    Kept the simpler walk. The flag cost 106 extra stage 0 instructions
    and up to 17.5 KiB more per lowering, including one extra cons per result.
- **Collect bounds for the loop head's index** (2026-12-16, Apple M3 Max, macOS
  arm64, against the build that finishes the loop body during planning). The
  lowerer used to collect offset and bound pairs, filter by offset, then discard
  the offset at emission. Both walks now match the same index directly. The entry
  keeps only the limit's name and bounds, and the planner counts boxed fields
  from the total and the word fields. The lowerer's stage 0 code shrank from
  38,360 to 38,199 instructions including nested functions. All four builds
  emitted identical code for 72 typed definitions, including reads at two
  offsets and reads of two widths at one index.
  - Tried two ways to share lookup of fields and invariant operations. Building
    a list key saved 74 more instructions than passing the operands separately
    but allocated up to 1.14 KiB more per lowering on the register retry. Kept
    separate arguments, passing `none` for the absent second operand of a field.
    Allocation matched the two original lookups on all 11 cases, measured from
    the difference in peak heap after 301 and one lowering without collection.
  - Over 32 rounds in rotating order, against the previous build, lowering the
    11 cases took −0.87% to +0.29% and seven buffer loops −0.36% to +0.42%
    (paired medians, all 95% bootstrap intervals included zero). Heap per
    lowering changed by −0.15 to +0.08 KiB. Stage 1 took −0.11%, loading the
    typed suite +0.10% and building the closed numeric program +0.11%.
- **Finish the loop body during planning** (2026-12-16, Apple M3 Max, macOS arm64,
  against the build with direct unsigned guards). The planner uses the builder's word
  register count and keeps the invariant names from the prefix walk. It builds both
  paths before restoring the surrounding inlining markers. Emission still consults
  the original head test for unchecked steps. In an instrumented build the old count
  agreed on all 43 loop planning attempts, including a retry without invariants.
  All 4,727 unchanged definitions in the change map kept their bytecode. The lowerer's
  own stage 0 code shrank by 304 instructions.
  - In 30 alternating pairs after warmup, lowering a guarded invariant difference
    300 times took 17.87 → 17.62 ms median. Lowering a buffer sum 180 times took
    33.15 → 32.82 ms and 120 lowerings of the register-pressure retry took
    57.17 → 56.77 ms. Estimated heap allocation per lowering was unchanged to
    0.35% lower across eight shapes, from the difference in peak occupancy between
    one and 301 lowerings with no collection.
  - The seven buffer execution timings showed no reliable change. Six alternating
    benchmark pairs gave a geometric mean time ratio of 0.999 over 65 rows.
    Typed loading and a closed numeric build took 0.50% and 0.41% longer in 32
    pairs. In 64 more pairs the changes were −0.28% and +0.50% respectively,
    both intervals including zero.

- **Unsigned tests in narrowed loops** (2026-12-16, Apple M3 Max, macOS arm64, against
  the build with shared branch entry). The final rewrite passes the index, offset and
  limit directly to the emitter and bound queries. This removes the `natural` register
  fact and the nested patterns that recovered those operands from word primitives.
  In the bootstrapped lowerer, `lowest` and `below` together fell from 2,608 instructions
  to 124. The executable with its image shrank by 12,488 bytes. All 4,728 functions
  with unchanged KLambda in the change map kept their bytecode.
  - Compared direct emission with passing the offset expression to `unboxed-test`.
    Both saved seven source lines. In 30 runs per build after warmup, balancing all six
    orders, lowering the ascending sum 300 times took 57.87 ms before, 56.83 ms reusing
    the emitter and 56.67 ms directly. For the countdown it took 51.98, 50.97 and
    50.83 ms. No reliable time difference between the alternatives across eleven
    workloads. Kept direct emission to remove `offset-word` and the temporary expressions.
  - Both versions matched the original bytecode for 45 buffer and comparison definitions
    and 12 more loops under increasing register pressure, including the fallback to slots.
    An ordinary unsigned comparison took 0.8% longer in the first run with direct emission.
    In isolation at 65 million iterations the paired median difference was +0.21%
    (95% bootstrap interval −0.39% to +0.64%).

- **Branch entry** (2026-12-16, Apple M3 Max, macOS arm64, against the build with shared
  loop facts and signed comparisons). One operation emits the overflow check and extends
  the environment for ordinary and effect-only branches. The bound queries share the
  test's resolved bindings, including at loop heads and when hoisting. After adding a
  strict upper bound the lowerer resolves them again for the floor. For example, in
  `(let T (fx+ I 1) (fx< I T))` the bound on I changes whether the analysis treats the
  addition as checked. Both versions agreed on the environments and emitted checks for
  13,086 inputs. Of 4,683 unchanged definitions only the lowerer's own `effect-h` changed
  bytecode, inlining the shorter `effect-branch` twice.
  - In 30 runs per build after warmup, rotating through all six orders of three builds,
    lowering a loop with three aliases 5,001 times took 49.22 → 47.50 ms median including
    startup. Peak occupied heap without a collection fell from 34,504 to 31,730 KB.
    Nested tests took 54.16 → 53.45 ms and a simple loop 36.97 → 36.60 ms.
  - **Rejected** passing one prepared test through all four arrangements of an `if` and
    both branches. This took 47.58 ms and 31,261 KB for the aliases. None of the six
    workloads, including typed loads and a closed numeric build, showed a reliable time
    saving over preparing once per branch. The extra parameter and dispatch were hard
    to justify for that small further reduction in allocation.
  - Six alternating benchmark pairs gave a geometric mean time ratio of 1.003 over 65
    rows of at least 2 ms. The multi-clause vector mismatch took 16.7% longer in the
    suite. Its bytecode matched. In 32 isolated pairs of 100 million iterations it took
    0.04% longer, 2.48% longer with three unrelated definitions compiled first and
    0.01% longer with nine. The cost depended on code layout. Independent workloads
    took 0.99–1.00 times as long apart from startup at 0.90.

- **Loop facts and signed comparisons** (2026-12-16, Apple M3 Max, macOS arm64).
  Against the build with direct native sweeping, ordinary and inlined loops now share the
  scans for unchanged and stepped parameters within each emission. An inlined loop no longer
  carries a list of unchanged parameters from normalisation. One table orients signed tests
  for both bounds and narrowing. One walk through aliases finds either kind of narrowing guard.
  All 4,674 functions with unchanged KLambda in the change map kept their bytecode.
  In 32 alternating pairs after warmup, lowering a small recursive fixnum loop 5,001 times
  took 37.01 → 34.93 ms median including startup. Loading the typed suite took
  62.97 → 62.02 ms and building the closed typed numeric program 30.22 → 29.20 ms.
  Across six alternating pairs of the benchmark suite the geometric mean time ratio was
  0.999 for the 65 rows of at least 2 ms. All 98 results agreed.

- **Wide closure captures** (2026-11-19, macOS arm64). The loader accepts up to 4096 captures using the existing
  bytecode representation and encodes the operands of `closure` and `prim` in one pass. With the raised cap
  in both builds, the median of five alternating runs of 40 installs of a 4096-capture code object went from
  93.02 to 0.57 ms. **Rejected:** switching the lowerer's capture list to a dictionary after 24 entries. The
  median of three alternating runs of capture bookkeeping for 400 builders with 257 entries went from
  89.31 to 6.32 ms. Loading, calling and collecting a generated Shen closure with 4096 distinct captures took
  about 2.20 s in both builds, so the lowerer keeps the ordered list.

- **Register bytecode, lowerer in Shen** (design, 2026-11-01). An earlier bytecode VM's profiles had constant, stack and global traffic
  dominating retired instructions, so the JIT's only input is register bytecode with resolved slots and literal
  operands, with no interpreter. The lowerer emits symbolic Shen lists that C encodes by name, so no encoder is
  generated. Semantic decisions stay in Shen: that VM had removed a C pass that found match plans in bytecode.
- **Constant operands** (2026-11-01, Apple M3 Max, campaign). A literal used to be copied to a slot and read back.
  Overall 1.14 → 1.00 × Shen/Scheme.
- **Tail-call arguments in place** (2026-11-01, Apple M3 Max, campaign). A named tail call uses window 0, so each
  argument goes straight to its parameter slot. 0.93 → 0.85 × Shen/Scheme open, 0.89 → 0.77 sealed.
- **Closures removed by rule** (2026-11-01, Apple M3 Max, campaign). `((lambda X Body) A)` is a `let`: a call to
  another package's function 23 → 2.2 ns. A freeze thawed once becomes its body: `lexical-known thunk` 8.5 → 2.7 ms
  (Shen/Scheme 1.1). The factoriser's `GoTo` freezes become labels when every thaw is in tail position.
- **Calls with all arguments at once.** Rejected on 2026-11-01: closures linking to parents, or multi-argument calls,
  looked like a large change for one row at 2.6 × Shen/Scheme. Done on 2026-11-02 in a smaller way (Apple M3 Max): a
  lambda returning lambdas, lowered at runtime, gets a second copy of its innermost body, at most 400 nodes. `lambda
  with many arguments` 14.9 → 2.5 ms (Shen/Scheme 6.5, earlier prototype 7.8), image +6.8 KB. Stage 0 code gets none:
  the kernel does not apply its own chains that way, and it would have added 35 KB.
- **List literals as constants** (2026-11-02, Apple M3 Max). `list equality (true)` 0.326 → 0.107 s (earlier prototype
  0.108). Lists of 64 nodes or more stay code, or the kernel's start-up tables would be kept alive by their code.
- **Packed bytecode** (2026-11-02, Apple M3 Max). Variable-length integers, where 16-bit operands had been the earlier
  idea. Kernel bytecode 3.9 times smaller, image 1.22 → 0.70 MB, startup and benchmarks unchanged.
- **Calls through `fn`.** Sealed F became a direct call (2026-11-01, Apple M3 Max, campaign: 3.1 ms sealed against
  23.8 open). For open F a cache per call site was rejected, as it needs a hook in `put`. An inline arity test did it
  instead (2026-11-03, Apple M3 Max): `cross-unit-global-unary-ordinary` 18.1 → 2.7 ms (earlier prototype 1.7).
- **Checking normalization's output** (2026-11-07, Apple M3 Max). `check-lowerer` checked only the code objects, so a
  bug in normalization showed only if it made bad bytecode. It now also checks, for every definition it lowers and every
  unit case, that `norm` gives the emitter's language: only its nodes, of their shapes, `apply` with at most one argument,
  each variable bound where used, a bound name never a constant, primitive arities. 35 lines in `check.shen`, on 954
  definitions; the run's 0.9 s of user time did not move. Planted bugs, with the stage 0 output made again by the same
  mutant so that only the checks judge: a binder left out of `bound-now`'s scope, which turns its uses into symbol
  constants, passed every old check and failed 6 definitions here; a two-argument `apply` and a `trap` handler outside
  its variable's scope passed the structural and dataflow checks and failed only a unit's expected output, and here; an
  unbound variable and a wrong primitive arity were already failing as a stray `capture` and a bad `prim`. A misshapen
  node makes the emitter loop, so the check cannot report it before stage 0 hangs.
- **Seven rewrites that lost scope or order, found by a review** (2026-11-10). Each turned valid KLambda into code
  that ran and gave another value, in shapes the kernel never makes, so neither the structure checks nor the suites
  could see them: the combined entry of `(lambda X (lambda X X))` bound the outer X last; sharing the factoriser's
  selectors moved a then branch inside a condition's `let` of a name it used; `deref=` dereferenced the first term
  after evaluating the second; a query's Lock, Key and Cont moved inside its B, L and K; a frozen argument went in
  through a parameter the body bound again; thaw substitution went inside literal lists; and integer arguments were
  substituted as if a parameter named `lambda` were the binder. Each now falls back to the plain lowering, with an
  eval-kl case that failed before. The kernel's lowered code is byte-identical: only `lower.shen`'s own output moved.
  - **Walkers that took a node's tail for a node** (2026-11-10, a review of emission). Twelve functions over
    normalised code recursed into a list's tail as if it were a node, and a tail can look like one: that of
    `[lambda apply Body]` is an `apply`, that of `[lambda var X]` a variable, and that of `[call var Args]` too.
    So with a parameter or a function named like a node tag, a thaw was substituted into a lambda's parameter, a
    capture was missed and a closure read a slot already overwritten. They visit a node's parts one by one now, and
    `vars-of` and `reads?` stop at constants. The kernel's lowered code is byte-identical.
  - **Then two more** (2026-11-10). A query's vector went back to the pool while a `freeze` in it could outlive the
    query and read it. Refusing every `freeze` would have ended pooling for nearly every query, so one is allowed only
    where the Prolog compiler puts a continuation: the last argument of a call after the query's own B, L and K. Every
    kernel query still pools (its lowered code is byte-identical), and so does a `defprolog` query compiled at run time.
  - **Documented, not changed:** `((fn F) A1 ... An)` for an open F that takes fewer than n arguments evaluates every
    argument before applying F to A1. Shen/Scheme applies it first: 1 against 0 for a `defun` whose call reads, as
    its second argument, what applying F to the first set. Code compiled from Shen gave 1 on both, a call to a
    function defined later included. Applying in order would mean lowering each argument twice, once for the named
    call and once for the curried one, on every open `fn` call; `docs/semantics.md` lists it as a deviation instead.
    And a variable named like the lowerer's own, `shen-jit.lower.arg1`, can be captured: those names are the lowerer's.
- **An `if` in a test** (2026-11-14, Apple M3 Max, against the build before, three alternating rounds, best of 5). An
  inlined call's guard is an `if`, which `test` did not take, so a predicate inlined as a test made a Boolean that was
  tested again: 9 of the 26 instructions of `(if (view? V) ...)`. Its branches are now tests themselves, as those of
  `and` and `or` are. 10,000 passes over 1,000 values: a predicate of two tests, `(and (integer? X) (< X 10))`,
  33.5 → 23.4 ms, and 29.3 → 23.4 with the code shifted by four unrelated definitions; a struct predicate
  19.1 → 18.7 (19.4 → 18.5 shifted); a struct pattern 21.3 → 21.0. The independent workloads were within 1%, THORN
  schubert 0.96, and the benchmark suite 1.00 to 1.01 over four rounds; its equality rows that moved by 3 to 5% compile
  to the same bytecode as before, so they moved with placement.
  - **Constant branches stay values.** At first a constant branch was a test too, a jump for `false` and nothing for
    `true`, which made `not` two jumps. `(not (number? X))` then went 14.2 → 15.4 ms: the JIT already follows the
    Boolean `not` makes to the one jump it takes, where a test, with no jump-if-true, needs a jump over a jump.
- **Linear call and thaw checks, and registers given back** (2026-11-22, Apple M3 Max, load 2.5 to 4.3). From an
  outside agent's branch, reviewed and measured that day. Whether code keeps nothing across a call was a forward
  search from each call with a limit of 4,000 instructions, past which code was made boxed; one backward pass gives
  the same answers within the limit, on 85,000 generated sequences, and the exact one past it. `thaws` no longer
  counts the thaws of a frozen binding's own variable when its code does not mention the one asked about, which was
  exponential on `share`'s chains of `[let G [freeze Else] ...]`. The helpers that compute a register give back what
  their operands took in the other bank, and an `if` to a register goes through `into-if`: four functions in `net/tcp`
  use fewer word registers, and the kernel's lowered code is the same.
- **An `if` for its effect** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core, against the commit before,
  with the code shifted by 0 to 6 unrelated definitions, three rounds each). In typed code an `if` run only for its
  effect, as the first of a `do`, was computed into a slot that nothing read. `buffer.u8->`, inlined, gives back its
  view, so a loop filling a view moved it each round: a load and a store into the frame, which cost the Ryzen more
  than a cycle a byte and the M3 little. Each branch now runs for its effect, one that raises jumps nowhere after,
  and a variable or a constant for its effect is nothing. Filling a view, ns a byte: Ryzen 1.16 → 0.66 at every
  shift, M3 0.55 → 0.50. The other byte loops did not move, but at one shift of six, where the Ryzen's sum over the
  storage, whose bytecode is the same, took 0.65 and not 0.51. The typed libraries have 412 functions lowered
  otherwise, with 535 fewer jumps, mostly after a raise, 74 fewer moves and 18 fewer constants; the kernel's, the
  port's and the typed programs' code is the same, and the independent workloads were within noise. The same shifts
  confirmed the commit before, which turned typed loops' exit tests round, at every shift on both machines.
  **Rejected first:** going through the exit target that an inlined loop's effect uses, which ends every branch
  with a jump to the end: 568 jumps more over 400 functions, and a guard's `skip` arm jumping to the next
  instruction on its common path. **Measuring:** while another user's build ran on the Ryzen's four cores, the same
  build's byte loops took 0.53 to 1.11 ns a byte from run to run; quiet, within 2%. Look at its load before timing.
- **Memory kept for an inlined loop** (2026-12-02, Apple M3 Max, against the commit before, with the code shifted by 0
  to 6 unrelated definitions, three rounds each). Checking a view once, then looping over its storage, ran slower
  than `buffer.u8` each round: 0.73 ns a byte against 0.50. The loop was inlined, and its storage stayed in the slot
  its argument was computed into, which the inlined check had used for temporaries; the JIT keeps a slot's memory
  in registers only where one move or primitive writes it before the loop, so each round loaded the storage and
  tested its type. A parameter that an inlined loop going round passes on as it is and reads or writes bytes in now
  moves to a slot nothing has written: 0.73 → 0.38, as fast as the loop over the storage, at every shift; the other
  byte loops did not move. The typed libraries have 29 functions lowered otherwise, a move and a slot more each, as
  `hyperloglog.promote` and `fs.join`: building a HyperLogLog sketch through its promotion 34.8 → 34.1 ns an item,
  merging a sparse one into a dense one 7.35 → 7.45 ns a cell, within noise. The kernel's code is the same and the
  independent workloads were within noise. Not for a loop that does not go round: `buffer.equal?` inlines
  `equal-range?`, whose call of itself under `and` is tested, not gone round with, so it runs one round and calls.
  - **Found on the way:** `buffer.equal?` takes 5.7 ns a byte, as `equal-range?` is no loop: `(and (= ...)
    (equal-range? ...))` checks that its second argument gives a Boolean, so the call is not a tail call, and
    comparing 1 MiB nests a million calls.
- **A view loop's index tested once a round** (2026-12-02, Apple M3 Max and the Ryzen VM pinned to a core, against
  the commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each). With the view's
  check and fields out of the loop, a round still tested its index against the view's length, after the head's test
  of its end, and jumped over the code that raises where it fails. Where the head finds I below N and the round tests I below some L, as unsigned words,
  raising where it is not, with N and each L the same each round, the lowerer now computes before the loop the least
  of N and each L, as unsigned words, 0 where N is not above 0, and tests I below that at the head: where it is, the
  round runs without those tests, and else the body as it was. Summing a view 0.50 → 0.39 ns a byte and filling one
  0.50 → 0.41, against 0.37 and 0.40 over the storage, at every shift; the other loops did not move. 84 lines of the
  lowerer. Only six typed test loops are lowered otherwise: no library loop has this shape, as the libraries check
  a view once and loop over its storage, as `grammar` does, or run native code, so it serves loops users write with
  `buffer.u8`. The round's ordinary path is in the code twice, without the tests and with them. On the Ryzen, a sum
  over a view 0.87 → 0.65 and a fill 0.65 → 0.48, against 0.51 and 0.43 over the storage, at every shift.
  - **Not taken:** leaving the loop where the narrowed test fails and raising the index's error there, without the
    body again. An index below 0 passes an unsigned test against an L below 0, so that error is right only where
    each L is known not to be negative, which the lowerer does not know of a value computed before the loop. A test
    of a constant index, as `buffer-loop.pairs` reads byte 0 each round, stays; and a loop whose step may raise
    before the read, as `(fx- I 1)` may, keeps the view's check in the loop, so it is not narrowed either.
- **`buffer.equal?` as a loop** (2026-12-02, Apple M3 Max, against the commit before, two equal views of 1 MiB, 100
  comparisons, three runs). Its `equal-range?` called itself under `and`, which tests that its second argument gives
  a Boolean, so the call was no tail call: a call for each byte. It is an `if` now, and counts up to the end
  rather than down to 0, so the head's test bounds the index and the round falls through: 6.0 → 0.62 ns a byte
  sealed under `(optimise +)`, as a typed program has it, now a loop in registers; 4.0 → 1.49 sealed without it and
  4.4 → 2.4 open, as tail calls. The `if` alone, still counting down, gave 0.91, 1.75 and 2.7: the test of 0 jumps
  each round and the steps are checked. On the Ryzen VM pinned to a core, against the build before the narrowing
  above, sealed: 11.4 → 0.87 under `(optimise +)` and 8.7 → 1.62 without it. Its callers in `lib/` compare 20- or 32-byte digests in `git`.
  `make test-buffer` runs `tests/buffer_registers.shen` with `SHEN_JIT_PATH=lib`, so that it can read the
  library's code, which an installed library does not keep.
- **A floor for steps down** (2026-12-02, Apple M3 Max at load about 3 and the Ryzen VM pinned to a core, against
  the commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each). A loop that counts down over a view, `(if (fx< I 0)
  Acc (Loop V (fx- I 1) (fx+ Acc (buffer.u8 V I))))`, checked the view, its storage and its length each round:
  3.48 ns a byte, against 0.41 counting up. Its step comes before the read, and the walk that moves a check before
  the loop passed only steps up of a parameter that the head's test bounds above. A test now also gives a floor,
  as `(fx< I 0)` false finds I at or above 0, so that I less a constant that leaves it a fixnum is `word-`,
  unchecked, and the walk passes it: 3.48 → 0.52; reading at I - 1 down to 0, 3.71 → 0.58, and down to a
  variable, 3.69 → 0.56; a fill counting down, whose store already came before its step, 0.66 → 0.50, its step
  unchecked. Loops counting up and the 16- and 32-bit sums did not move. 56 lines more of the lowerer, which
  shares `shen-jit.lower.below`'s walk of a test through the lets of inlining. The kernel's and the port's code
  is the same, and 15 functions of the typed libraries are lowered otherwise, a checked `fix-` now `word-`, as
  `net-ipv4.sum-storage`, the checksum of IPv4, UDP and TCP, whose `(fx- Count 4)` follows `(fx>= Count 4)`:
  checksumming 1 MiB 0.166 → 0.133 ns a byte, at every shift. A test that finds I at or above a variable gives
  no floor, as the variable may be the least fixnum, which one less leaves: such a step stays checked, and raises
  before the read, as it did. On the Ryzen, at every shift: 4.97 → 0.87, 5.19 → 1.08 and 5.19 → 1.08, the fill
  0.87 → 0.65 and the checksum 0.216 → 0.162; counting up did not move, and a 32-bit sum, whose code is the same
  byte for byte, 0.569 → 0.596, as where it lies moved.
- **Steps that may raise run before the loop, and `=` of 0 turned round** (2026-12-02, Apple M3 Max, against the
  commit before, with the code shifted by 0 to 6 unrelated definitions, three rounds each). A loop counting down to 0
  by `=`, as `_ 0 Acc -> Acc` does, still checked its view each round: `(= I 0)` false gives no floor, so its step
  `(fx- I 1)`, which comes before the read, may leave the fixnums, and the walk stopped there. 3.64 ns a byte, against
  0.58 counting down with `(fx<= I 0)`. Such a step of a parameter by a constant now runs once before the loop, after
  the head's test and before the check, in the order the branch meets them, so that it raises there as the first
  round's would; the walk goes past it in the loop, where it stays checked, as the check holds from the first round
  on. That alone gave 1.03, as `(= I 0)` jumped each round and the view's length was read in it. `=` of a fixnum and 0
  is now turned round too, as an unsigned test of it at or above 1, so that a round falls through: 3.64 → 0.87 with a
  pattern of 0, 3.63 → 0.86 with `(if (= I 0) ...)`, and 0.75 → 0.58 over the storage, where there is no view to
  check. Counting down with `(fx<= I 0)` stayed 0.58 and counting up 0.41. 16 lines more of the lowerer. The kernel's
  and the port's code is the same; 42 functions of the typed libraries and 25 of the typed test programs have an `=`
  of 0 turned round, and the numeric typed programs took 0.97 to 1.00 of their time. What is left in such a loop is
  its step and its index, both checked each round. On the Ryzen VM pinned to a core, at every shift: 5.19 → 1.30 by
  `=` and by a pattern of 0; the 32-bit sum, its code the same, 0.569 → 0.596 again, as where it lies moved.
- **A loop counting down tests its index once a round** (2026-12-02, Apple M3 Max at load about 3, against the commit
  before, with the code shifted by 0 to 6 unrelated definitions, five rounds each). The narrowing above took only a
  loop whose head finds I below some N. One counting down has none, but its head goes round wherever I is at or above
  some constant C that is not negative: 0 for `(fx< I 0)`, 1 for `(fx<= I 0)` and `(= I 0)`. Where its round tests I
  less C below some L, as a read at `(fx- I 1)` does where C is 1, the lowerer now computes before the loop the least
  of the greatest fixnum and each L, as unsigned words, and tests I less C, a word, below that: where it is, I is at
  or above C, so the head goes round, and steps down by up to C are unchecked. Summing a view counting down to
  `(fx< I 0)` 0.513 → 0.439 ns a byte, to `(fx<= I 0)` 0.582 → 0.526, to 0 by `=` 0.857 → 0.521 and by a pattern of
  0 0.855 → 0.529; a fill counting down 0.501 → 0.407. Counting up, down to a variable, the 16- and 32-bit sums and
  the loops over storage did not move. 55 lines more of the lowerer. No function of the kernel, the port or the typed
  libraries is lowered otherwise, as none counts down over a view: it serves loops users write. A round at I less 1
  computes I − 1 three times, for the test, the step and the index, as the lowerer shares no computation between
  them: that is most of what separates those loops from one that reads at I. On the Ryzen VM pinned to a core, at
  every shift: 0.866 → 0.650 to `(fx< I 0)`, 1.082 → 0.866 to `(fx<= I 0)`, 1.30 → 0.866 by `=` and by a pattern of
  0, and the fill 0.652 → 0.485.
- **A 16- or 32-bit field's index tested once a round** (2026-12-02, Apple M3 Max at load about 4, against the commit
  before, with the code shifted by 0 to 6 unrelated definitions, five rounds each). The narrowing above did not take
  a loop over `buffer.u16-be` or `buffer.u32-be`, whose `field-offset` tests `(and (fx<= Width Length) (below? I
  (fx- Length (fx- Width 1))))`: its L is the view's length less a constant, computed in the round, under an `and`.
  An L may now be a value the narrowing takes less a constant K above 0, under an `and` whose first test finds the
  value at least K + 1 or less: before the loop that difference is computed unchecked, and the limit is 0 where it
  is negative, so that where I is below the limit the `and` holds. Summing a view's 16-bit fields 0.534 → 0.282 ns a
  byte and its 32-bit fields 0.627 → 0.570; the other loops did not move. 28 lines more of the lowerer. No function
  of the kernel, the port or the typed libraries is lowered otherwise. What is left of the 32-bit sum is
  `shen-jit.bswap32`, which has no word form: its value is boxed and the sum is a boxed `+`. On the Ryzen VM pinned
  to a core, at every shift: 0.869 → 0.550 and 0.596 → 0.408.
- **A word form for `shen-jit.bswap32`** (2026-12-03, Apple M3 Max at load about 3, against the commit before, with the
  code shifted by 0 to 6 unrelated definitions, five rounds each). `shen-jit.clz`, `ctz` and `popcount` of a fixnum in a
  word register had instructions of their own, `bswap32` none, so typed code boxed its argument, called the primitive
  and unboxed what it gave, or kept it boxed and added it with a boxed `+`, as a loop over `buffer.u32-be` did. It is
  `fix-bswap32` now, SLJIT's `REV_U32` after an unsigned test that raises the primitive's error out of line. Summing a
  view's 32-bit fields 0.547 → 0.134 ns a byte; the other loops did not move. 20 lines more: the instruction, its case
  in the JIT and the lowerer's lists. 147 functions of the typed libraries are lowered otherwise, 32,478 → 31,592
  instructions and 4,130 → 3,998 frame slots in them: `buffer.u32-be` and `u32-be->`, now with `fix-store32`, the
  big-endian 16- and 32-bit fields of `layout`'s structs, which `frame`, `git`'s index and `net`'s headers read and
  write, and `net`'s IPv6 addresses. Untyped code calling `buffer.u32-be` stays at 9.4 ns a call, the call's own
  cost. On the Ryzen VM pinned to a core, at every shift of 0 to 6 unrelated definitions, three rounds: the 32-bit
  sum 0.408 → 0.204, the other loops the same, but for the raw sum's 0.649 and 0.508, which went to the other build
  as the shift moved, its code the same; the typed tests pass there.
  - **Rejected:** `buffer.u16-be`'s byte swap as `bswap32` and a shift right by 16, for its five word operations: a
    16-bit sum 0.276 → 0.291, as the test of 32 bits and a move cost more than they save.

- **Negated tests** (2026-12-03, Apple M3 Max at load 2.5 to 4.5, against the commit before, three alternating
  rounds). `(if (not P) X Y)`, with the kernel's `not` inlined, made a Boolean of P's test, two constant stores and
  two jumps, and tested it again. The normaliser now swaps the branches, `(if P Y X)`, in a `cond`'s clauses too,
  and the JIT joins P's comparison or type test to the branch. Where P may give something other than a Boolean, a
  call or a variable, the test of its value stays in `not`'s inlined body, so that "X is not a boolean" still names
  `not` in the backtrace. A loop of 50,000,000 rounds that leaves when `(not (< I N))` holds 51.5–52.4 → 38.1–40.5 ms,
  and one that goes on while `(not (= I N))` holds 51.5–51.7 → 38.5–39.1, as fast as the same loops written without
  `not`, which did not move. 16 lines more of the lowerer. 24 functions of the kernel, the port and the lowerer are
  lowered otherwise, 4,268 → 4,148 instructions: grammar rules of the reader, `define`, `defcc` and `datatype`,
  `defstruct`'s, and the lowerer's own `norm`, `call` and `effect`. The independent workloads were 0.98 to 1.01 over
  7 and 9 rounds, but for startup, 4 ms, at 0.88 and 0.90, and THORN set at 1.02 and 1.03: 224.7 → 227.5 ms median
  alone over 25 runs, and 0.99 to 1.00 with the code shifted by 1, 3 or 6 unrelated definitions, as THORN runs none
  of the functions lowered otherwise. The benchmark suite was 1.00 over five rounds each, but for `match tuple
  (single clause, matching)` at 1.07, 15.4 ms on both alone and 1.00 to 1.01 in the suite shifted, and `vector create
  (big)` at 1.09 once, which moves with the heap pointer's parity. Counting an `and` or an `or` as a Boolean, as each
  tests its last operand itself, took 4 instructions more out of the same functions; rechecked at load 17, the loops
  were 51.5–55.7 → 40.8–42.2 ms, the plain ones 40 to 42 on both.
  - **Left as it was:** `(and A (not B))` in a test, which tests A, then follows `not`'s Boolean to the one jump the
    JIT takes. Making `not` a test there is a jump over a jump, which "An `if` in a test" above found slower. The
    next entry places the else so that it needs neither.
- **A negated test at the end of an `and`** (2026-12-03, Apple M3 Max at load 2.3 to 4, against the commit before,
  three alternating rounds). `(if (and A (not P)) X Y)`, the shape of a `where` guard after a pattern, still made
  `not`'s Boolean, as the swap above takes only an `if` whose whole test is `not`. Turning P's test round inside the
  `and` would copy Y or jump over a jump. Emit now places Y right after P's test instead: the tests before it jump to
  Y, and P's jumps to X where P is false and falls through to Y where it is true. A loop of 50,000,000 rounds guarded
  by `(and (> N 0) (not (< I N)))` 57.5–60.4 → 50.6–51.5 ms, level with the same guard written with `(>= I N)`, 50.5
  to 52.9 on both. 24 lines more of the lowerer, with the recognition of `not`'s body moved out of `norm-if` to be
  shared. 46 functions of the kernel, the port and the lowerer lose 4 instructions each, among them
  `shen.x.namespaces.qualify`, `shen.internal?` and `shen.free-variable?`, which reading code in a namespace runs:
  loading `datalog`, `json`, `git`, `grammar`, `http` or `smt` ran up to 0.4% fewer instructions, their times 0.97
  to 1.01. The independent workloads were 0.95 to 1.01 over 9 rounds, but for startup, 4 ms, at 0.86; the benchmark
  suite 1.00 over three rounds each, its one row above 1.04 `number equality (true)` at 1.07, whose loop is
  `symbol equality`'s, at 0.94 and 0.95.
  - **Left as it was:** an `and` whose else is a jump to a label, as the factoriser's shared failures are, which
    the first clause of `if` tests with jumps to that label: `not` there would need the jump over a jump. And a
    `not` before the last test, as jumps go only forward.
  - **A trap on the way:** each file of the lowerer lists its own externals, and `none` was one of `emit.shen`'s
    but not `normalise.shen`'s, so the `none` that `negated-test` gave was not the one `negated-last` compared it
    with. Every `and` then took the new clause, and stage 0 looped with `value-h` and `expr` handing
    `shen-jit.lower.none` to each other. `normalise.shen` lists `none` now.
- **Bounds at the edges of the fixnums, as the lowerer compiles** (2026-12-04). From an outside agent's review. The
  floors that let typed code step a register unchecked, the narrowing's floor from a loop's head test, and its guard
  of a field test, worked out E + 1, K + 1 and Low − K with the lowerer's own arithmetic, which raises past the
  fixnums. A typed definition loaded sealed that tested `(fx> I 2305843009213693951)`, stepped 2305843009213693950
  below a floor of −100, went round above the greatest fixnum, or tested a field as `field-offset` does with a
  constant of the greatest fixnum failed with "integer overflow", where 0.13 loaded the first three. Each now tests
  before it adds: above the greatest fixnum there is no floor, a guard compares W less 1 with K where W is above K,
  and Low is compared with the least fixnum plus K. Only the lowerer's own functions are lowered otherwise.
  `tests/typed/loops.shen` and `tests/buffer_loop.shen` have the four.
  - **A trap on the way:** the least fixnum written as a literal, `-2305843009213693952`, is a float to a host that
    is not Shen/Scheme, as its digits are past the fixnums before the sign applies (`docs/semantics.md`): the
    lowerer compiled by the earlier release compared Low with `-2.3058430092136934e18`, 512 above it, and Shen/Scheme
    with the integer, so the two hosts made different files, which CI's `shen-scheme-host` job checks. A second
    review found it. It is `(- -2305843009213693951 1)` now.

## Sealing and inlining

- **What is sealed** (2026-11-01). First decided as in Shen/Scheme: a later `defun` of a kernel name changes open
  calls only. Revised the same day: redefining a kernel, port or lowerer name raises, also through `eval-kl`, so that
  user code can inline them. Extensions stay open, as their tests reload them. Sealing user code is an option, off by
  default; a sealed call to an undefined name binds at its first call, so no file grouping is needed. With inlining
  and slot sharing (Apple M3 Max, campaign): open 1.00 → 0.93 × Shen/Scheme, sealed 0.89.
- **Limit of 15 nodes, two levels deep** (2026-11-01, Apple M3 Max, against 15). A limit of 40 grew the image 1.24 →
  1.72 MB and slowed the kernel suite 0.40 → 0.47 s. Bodies with real literals are refused, since stage 0's host and
  Shen/JIT may read their last bits differently.
- **Slot sharing** (2026-11-01, Apple M3 Max, campaign). A `let` of one variable to another shares its slot. Without
  it, sealed `realistic-call-heavy` took 0.29 s against 0.12 s open; with it, 0.073 s.
- **Open callees inlined too** (2026-11-03, Apple M3 Max). Measured first: a build with no arity check timed the same,
  and a call too large to inline costs the same open or sealed (1.5 against 1.6 ns), so entering past the arity check
  and patching open call entries were rejected. Open calls inline behind a guard that a redefinition patches: a small
  callee 1.4 → 0.76 ns, `realistic-call-heavy` 0.48, other drivers 0.845.
- **Compile time, accepted** (2026-11-03, Apple M3 Max, re-evaluating eight definitions, against a build from earlier
  that day). 253 → 310 µs a round, 269 without open inlining and 308 with one level of it, so taking it back means
  inlining less. Compile-heavy workloads lost 3-5%; switching open inlining off takes 1% back.

- **One-primitive bodies inlined at any depth** (2026-11-09, Apple M3 Max, load 3–5 with other work running,
  old and new executables alternated). The lowerer inlines small bodies two levels deep; a body that is one
  primitive over parameters and constants, such as a struct's reader, setter or predicate, now inlines at any
  depth, as it calls nothing. A buffer view's `check`, inlined into `buffer.u8`, had left its readers as calls.
  Library rows, medians of 9: `buffer.u8` 396 against 386 ms, `buffer.slice` 351 against 338, framing 402
  against 386, the others 0.4–1.3% faster. `make bench`, three rounds: geomean 1.00, no result differences;
  two pattern-matching rows at 1.15–1.18 timed 1.00 alone, a matter of placement. `make bench-independent`,
  7 rounds: every row within 1% but startup (5 against 4 ms). Stage 0 output changes in `t-star` and `types`.

- **Bodies of primitives alone inlined up to twice the size** (2026-11-09, Apple M3 Max, load 3–5 with other
  work running, executables alternated against the commit before). A struct's constructor is now one nested
  expression, `(address-> (address-> (address-> (absvector 3) 0 Tag) 1 A) 2 B)`, with no `let`, and a body made only of
  primitives over parameters and constants inlines up to 32 atoms instead of 15, and at any depth: a
  constructor of up to nine fields. 5M constructions: two fields 22.6 against 19.3 ms, four fields 94.3
  against 91.9 (the loop keeps every record, so copying dominates). An equivalence run with Datalog's
  union-find cell as a struct, 16 rounds: 30.62 ms with the constructor called, 30.35 inlined, against
  29.89–29.91 with the plain vector, which stays: the word the tag adds remains. `make bench`, three rounds:
  geomean 1.00; two equality rows at 1.06–1.07 timed 0.98–0.99 alone. `make bench-independent`, 7 rounds:
  0.93–1.01. Stage 0 output changes in `yacc`, which now inlines a few more of its small functions.
- **Up to 48 nodes** (2026-11-14, Apple M3 Max, load near 3, against the commit before). The spectral norm's
  element function, typed with `fl` and `fx` operators, is 33 nodes, so its row loop called it and stayed boxed,
  allocating a float per element. At 48 it inlines and the row loop keeps its floats in registers: 94.0 against
  40.0 ms. `make bench`, three rounds: geomean 1.00, no result differences. `make bench-independent`, 7 rounds:
  every row within 2% but startup, 5 against 4 ms in whole milliseconds. The executable is 2 KB larger, from the
  kernel's own bodies of 33 to 48 nodes now inlined at stage 0.
- **A lambda argument applied where an inlined body applies it** (2026-11-16, Apple M3 Max, load near 4, against the
  commit before). A call to a small sealed function was inlined, but a lambda passed to it stayed a closure, made
  before the body and called dynamically there: an inlined call binds its arguments after normalising the body, so
  `let-lambda`, which drops such a closure for a `let` written in the source, never saw them, and only `(freeze E)`
  arguments had a case of their own. `inline-frozen` now substitutes a lambda whose parameter the body only applies,
  under `let-lambda`'s conditions. Found while trying a `let-ok` that expands to `(bind R (/. X Rest))`, as
  `result.let-ok` does, with `bind` 11 nodes over two leaf helpers: 5,000,000 chains of three steps, four alternated
  rounds, sealed, 87.8–90.9 ms, and 62.8–64.6 with a non-ok result, now 52.9–54.3 and 42.6–43.3, as the macro's own
  code takes. Open, it is no faster: `open-call` binds each argument before the test that the definition is
  unchanged, as the call after a redefinition needs the closure, and putting the lambda in both branches instead
  would double the code at each level of a chain. Stage 0 output changes in the lowerer and in `tests/kl/ops.kl`, not
  in the kernel or the benchmark programs. `make bench`, three alternated rounds, load near 3: geomean 1.01, no
  result differences, rows from 0.95 to 1.08, the slower ones the `match` rows that do not match, `dict` and the
  realistic pipeline. All 57 of the suite's definitions lower to the same code in both builds, and timed alone the
  slowest row, `match tuple (single clause, not matching)`, took 66.2–69.5 ms against 66.0–68.1, and the pipeline at
  depth 7 130.8–135.6 against 130.2–132.0, with one run at 142: where code lies, not what it runs.
  `make bench-independent`, 7 rounds: every row within 1%, but those of a few milliseconds, startup 4 against 4 and
  the contract examples 15 against 14.
- **Contained bodies inlined at any depth, and errors' messages left cold** (2026-11-19, Apple M3 Max, load 3 to 4
  with other work running, executables alternated against the commit before). The TCP stack being written on the
  `net-dsl` branch spent 37% of its lossy run's samples in `buffer.u8`, called from typed loops that walk a byte map
  bit by bit, such as `measure-sack-pipe`, through `sacked?` and `marked?`: at the third level the read stayed a call,
  and so the loop stayed boxed. Every buffer accessor calls `shen.app` to make its error's message, which made its form
  `calling`, two levels deep. Now a small sealed body whose code calls nothing, not even in tail position, but where an
  error's message is made is marked `contained`, and inlines at any depth and is no level, as its own code inlined all
  it calls. An error's message, the argument of `simple-error`, inlines only bodies of primitives, which keeps code no
  correct run reaches small and keeps that argument true: with tail calls allowed, or with messages inlining contained
  bodies, two small functions that call each other that way made the lowerer recurse without end, and the CLI test
  has both. Stage 0 knows bodies only from their source, so lowering for it, and the self-hosting check, take a
  contained body as any small one, and the kernel's own code is unchanged but for its messages. The TCP lossy run
  (`tests/net_tcp.shen` there, mode 1) 262.4–264.0 against 248.9–250.0 ms, UDP's 25.8–25.9 against 25.7, the
  first runs (mode `wire`) 12.0–12.7 against 12.5–13.1, the 301 networking functions 13,327 against 18,314
  instructions, the executable 3.8 KB larger. The typed numeric programs of `make bench-numeric`, best of three:
  matmul 40.1 against 40.2 ms, trace 411.8 against 408.7, the others within 2% but nbody, 1.69 against 1.60. `make
  bench`, two alternated rounds: geomean 1.005, no result differences; `trap-error with get and handler that uses error
  (error raised)` 4.7–4.9 against 5.1–5.4 ms, and alone, a million raises, 48.6–50.2 against 50.6–52.3, as `get`'s
  message now calls `shen.app`. `make bench-independent`, 7 rounds: 0.97–1.01, startup 5 against 4. Stage 0 output
  changes in most kernel files, for their messages.
  **Rejected: three levels for every body** (against the commit before, load near 4). TCP 265.1 against 257.2 and
  278.4 against 266.2 ms, UDP 26.3 against 25.8: most reads stayed calls, as a boxed caller inlines a `calling` body at
  no depth. **Rejected: contained bodies of any size,** every accessor among them. TCP the same 6%, UDP 26.3 against
  25.1, but the networking code 13,327 against 23,907 instructions, `tcp.hash-round` 1,010 for seven reads and
  writes, its build 0.33 against 0.40 s and its first runs, startup aside, 4.6 against 7.0 ms. **Rejected: messages that inline as
  before but for contained bodies,** enough for the argument above: `get`'s raise as before, but the networking code
  18,773 instructions and the executable 1.5 KB larger, for a rule harder to state.
  **Fixed on the way:** `registers.shen` did not declare `return`, the tail calls, `jump-if-false`,
  `jump-unless-entry`, `closure` and `capture` external, so `exits-first?` compared instructions with names the
  namespace had prefixed: code that kept values in registers and called before a return, a tail call or a branch was
  made boxed, against what design.md says. Alone: the networking code 13,327 against 13,371 instructions, its timings
  and the numeric programs the same.
- **Functions that call each other, inlined a bounded number of times** (2026-11-24, Apple M3 Max, load 3 to 5 with
  other work running, against the commit before). A typed module of `up`, whose tail call was of `up2`, and `up2`, whose
  tail call was of `up`, with a caller of `(up 0 1)`, ran out of 512 MB in 5.8 s as it loaded, with nothing but
  `numbers`. `up` was made first, so `up2` was not there to inline: its code kept the tail call and was `typed`, inlined
  at any depth. `up2` inlined `up`, so that its own tail call was a loop's jump, its code called nothing and it was
  `contained`, at any depth too. Nothing then stopped the caller. Both claims rested on "its own code inlined all it
  calls", which a call of what is made later breaks. Written in place, with no `let`, `up` was 14 nodes rather than 18, so
  small and no `typed` body, and two levels deep. Found with it, all older: two `typed` bodies, with the same end; two
  untyped sealed functions, each `contained` as each calls the other outside a message but only on its way to a raise
  (out of memory in 2.4 s); and two sealed bodies of primitives and each other, over which `leaf?` recursed (stack
  overflow in 0.6 s). Now no contained or typed body or loop is inlined inside itself, which loops alone were
  kept from; `leaf?` takes no body twice on one path; and a body whose tail call is of a function not made yet is
  `calling`, two levels deep. The four load in 0.02 s and give what the same code gives open. Of 600 generated sets of
  two to six functions that call each other, in tail position, under arithmetic, before a raise and in messages, each
  loaded typed, sealed and open, all agree and load in 0.02 s, where 21 of them ran the build before out of memory.
  Nothing else changes: of the 358,856 definitions that 31 suites, the typed numeric programs and every library loaded
  sealed lower, none has other code, and one another mark, `tcp.connected`, whose tail call is of what is made after it.
  Stage 0 output changes in the lowerer alone. Loading the networking and `git` libraries sealed and building
  the numeric programs, instructions retired, median of 7: 0.999 to 1.002. The executable is 792 bytes larger.
  **Rejected: the first two alone.** Functions that call each other were then inlined along every path that takes none
  twice. Typed states over an index that each go on to four others, with a caller: eight of them loaded and ran in 0.15
  s, ten in 2.8, twelve not in 60, and ten that go on to five in 36. With the third, twelve that go on to six take 0.05.
  **Rejected: `calling` for any tail call,** a line shorter. 27 functions of `hyperloglog` and the networking change mark,
  all but one with tail calls of what was made before them, which cannot come back. One has other code:
  `hyperloglog.add!` takes `buffer.check` in and keeps registers, 127 instructions against 11, which was not timed.
  **Rejected: "made already" for contained bodies too,** in place of "not inside itself". It would do for calls of sealed
  functions, but an open function may be replaced by a sealed one that calls back, as a grammar rule's stub is, and
  counting open calls changes `sqlite.fail`.
- **Calls into a later file, and the kernel's calls one argument at a time** (2026-12-03, Apple M3 Max, load 3 to 11
  while the runs went on, against main 233f8d2d). A library's file that calls into a file its module loads later, as
  `fs.shen` calls `sized` and `io/io.shen` calls `finish`, gets `(((fn F) A) B)` from the kernel, which did not know
  F's arity then. Two things kept that from a named call. Sealing takes in a name before its definition, so a sealed F
  with no arity yet fitted neither `fn` rule and was `(fn F)` applied. And the open rule tested whether F takes one
  argument, that of the innermost application, so a function of two never passed. Each such call went through `fn`,
  a property lookup and the lambda form's closures, and the first in a process made the lambda form by `eval-kl`, which
  in a saved executable JIT-compiled the lowerer: about 300 KB of native code and 2 ms. `shen-git` paid it in every
  command, in `io.with-endpoint`'s call of `finish`. The nested form is now taken as `((fn F) A B)`, and a sealed F with
  no arity yet is tested as an open one is; about 118 calls in `lib/` reach a later file of their module, by a count of
  the sources. A sealed call into a later file, two million rounds: 20 → 1.7 ns, one argument or two. `shen-git`, 20
  rounds alternated, medians: no command 5.9 → 3.8 ms, `status` 21.8 → 19.1, `log --oneline -n 50` 12.4 → 10.0,
  `diff --name-status` over 30 commits 16.1 → 13.8, `show` 9.1 → 6.8. Stage 0 output changes in the lowerer alone.
  Where F takes fewer arguments than the call gives, every argument is now evaluated before F is applied to the first,
  as `((fn F) A1 ... An)` already was (`docs/semantics.md`), with a CLI case.

## Factorisation

- **No factoriser in the lowerer** (design, 2026-11-01). That VM's bytecode compiler took about 3.4k lines with
  factorisation and pattern work. The lowerer uses the kernel's `shen.factor`, as Shen/Scheme does.
- **`define`'s output factorised** (2026-11-02, Apple M3 Max, without `(factorise +)`). Only that output, since
  `shen.factor` raises on a `cond` with no final `true` clause; `ps` still shows it as written. A 12-element list
  pattern 17.4 → 3.6 ns, twelve clauses 263 → 5.9 ns.
- **Bodies reuse what tests bound** (2026-11-03, Apple M3 Max). The factoriser binds parts of the argument inside the
  `and` chain, out of the body's reach, so the lowerer makes the chain nested ifs failing to a label: `nested list
  pattern (matching)` 9.2 → 6.4 ns. This first made the kernel's failure continuation a closure on every call:
  `realistic-pipeline` 1.15-1.22 times as slow, caught by a campaign rerun and fixed that day.
- **That rule made clause chains cubic** (2026-11-04, Apple M3 Max). One `defprolog` of 400 facts loaded in 23.3 s,
  now 0.23 s (Shen/Scheme 0.30). 5000 facts take 43 s against 24; the rest is the kernel's compiler, left alone.
- **Documented, not fixed: what the factoriser changes** (2026-11-10, found by a review of the port). Factorising
  every definition is `(factorise +)` always on, and Shen/Scheme 0.53 with it gives the same answers as here in
  three cases where the kernel as written, and Shen/Scheme by default, do not. A guard that consecutive clauses
  share runs once, as `define` puts a guard's tests in the same `and` chain as the patterns'; a guard that changes
  the vector matched leaves later clauses a read made before it; and `factor-selectors` reads `(hdv V)` before a
  clause that ignores the first element, so a vector whose first element was never set raises. The first two are
  effects in guards, which should have none. The third is a bug in the kernel's factoriser, the same in
  S43/Sources/core.shen. Rejected: marking each guard so that none is shared, and here, a port override
  of `factor-selectors` that moves `tlv` but not `hdv`, costing a read of the first element for each clause tried
  that uses it. Upstream, `factor-selectors` would give `factor-selectors-h` `[[tlv X]]` for `@v`. `semantics.md`
  had said this factorises as Shen/Scheme's compiler does, which these cases disprove.
- **Rejected: testing shared clause tests once before the chain** (2026-11-03, Apple M3 Max, trial build). A
  12-element pattern went from 22 compares to 12, and `match list (multiple clauses, matching)` stayed at 5.1 ns
  (earlier prototype 4), as the compares are predicted.

## Returning guest calls and whole-loop inlining (2026-12-17, Apple M3 Max)

Against the build with shared helper resumption, checked both backward proofs on 108 branch shapes.
The lowerer permits a boxed continuation after a guest call in register
code. Handwritten code has a stricter rule. The callee can overwrite the
raw registers and their native spill slots in either case.

The dense merge experiment suggested suppressing whole-loop inlining.
Tried disabling it, limiting it to one level, and requiring an invariant
boolean argument. Median typed numeric build times over five rotating
rounds were 27.47 ms with the current policy, then 25.24, 26.65 and
25.37 ms. Peak occupied heap fell from 10,386 KiB to 8,744, 9,574 and
8,745 KiB. But spectral went from 11.45 ms to 14.29, 12.60 and 14.26 ms.
All five numeric answers agreed. Keep the current policy. The earlier
problem in an experimental kernel gives little reason to add a second
source of cache information to the bytecode.

## Register exhaustion belongs to one attempt (2026-12-17, Apple M3 Max)

Against the build with the guest-call checks, passed the shared source directly instead of freezing
normalization. Also tried giving each builder its own exhaustion marker.
Kept both. An error with the same text reaching another attempt propagates.
A retry with fewer invariants happens outside the first attempt's handler.

In ten rotating rounds, both versions saved about 40 bytes per ordinary
definition in batches without collection. With both changes the loop,
named and mixed lowering batches moved −2.6%, −0.6% and −0.4%. Typed,
sealed HTTP and Datalog load medians moved within 1.1%. The captured
typed bytecode matched and both hosts regenerated the same files.

## Proofs before opcode selection (2026-12-17, Apple M3 Max)

Against the build with per-attempt exhaustion, separated permission to emit an unchecked addition from
the fact that a sum fits. Scheduling and exactness no longer inspect the
opcode chosen by the emitter. Also shared the check on forming a strict
lower bound. Added solver checks for a unit step, a larger step that can
overflow, and subtraction with a known floor.

Compared the sum change alone and both changes. Both kept estimated
allocation unchanged across ten lowering batches. The sum alone had
a 2.8% slower typed load in ten pairs. With both changes an initial
4.5% difference in named calls fell to 0.5% over 24 fresh pairs and
all ten batches were within 0.9%. Typed load moved +0.5% over 12 fresh
pairs (interval −0.1 to +1.0%). Captured typed bytecode matched.

## Classify dynamic applications once (2026-12-17, Apple M3 Max)

Recognize two nested applications before gathering their chain. Only variables and constants
can be evaluated ahead of the first call. The unary fallback now emits calls directly, without
asking again if each is a chain. Forcing unary calls failed on a binary function value.
Removing just the extra lambda entry made eight million curried additions 93% slower and
raised peak occupied heap from 348 KB to 32 MB. Kept both the guard and the entry.

Compared with gathering eligible chains twice, nine paired runs lowering a two-argument
application took 12% less time and about 160 fewer bytes per definition. Mixed batches moved
by up to 2.2%. Typed, HTTP and JSON medians stayed within 1.2%. Only the lowerer itself
changed in the generated files. Captured typed libraries and programs gave identical bytecode.

## Where inline context belongs (2026-12-17, Apple M3 Max, macOS arm64)

Compared the named globals with storing inline depth, typing and enclosing names as
`[Depth Typed | Within]`, saving and restoring one binding around `norm`.
Also tried a fresh vector per top-level lowering with that context, coldness,
stage, fresh counter and register policy. Both still need dynamic restoration
and give named state positional fields. Neither makes nested lowering independent.
After an error normalizing a nested defun, the next top-level lowering produced
its original code on all three builds. This checks the top-level reset only.

Passing context explicitly would reach the emitters. They use `frozen-in`,
which can substitute a Prolog binding through `bound-now`, which normalizes
calls to bind and unwind. A source count following direct calls back from
normalization and the three context reads, stopping before `defun-of` and
`expression`, found 88 definitions and 363 call sites for a mechanical
extra argument. Even supplying the context separately at the three emitters
that call `frozen-in` left 24 definitions and 111 calls. Did not prototype
that rewrite. Keep the named variables and reset them in `start-lowering`.

Over twelve balanced rotations the list and vector moved paired median time
for twelve lowering batches by +0.14% and +0.71%, typed tests by −0.03% and
+1.14%, and HTTP response loading by −0.42% and +0.01%. Across eight cases
including register retry and boxed fallback, extra occupied heap per lowering
was about 129–737 and 177–785 bytes respectively (301 versus one lowering
without collection). Both bootstrap hosts passed the lowerer checks and
agreed on the stage 0 files for each variant. Only the lowerer changed in
stage 0. All twelve definitions gave identical symbolic bytecode.

## Single thaws and recursive inline state (2026-12-17, Apple M3 Max, macOS arm64)

The earlier count of 88 definitions followed a call that the emitters
cannot make. They reach frozen-in only after single-thaw? found one thaw
and no use as a binding continuation. The binding flag never turns back
to false. Only let-frozen can take the arm calling bound-now and norm.
A thaw inside another argument of shen.bind! still needs substitution.

Compared the shared walk and named globals with a separate walk for single
thaws, then also passed [Depth Typed | Within] explicitly. The latter
removed three dynamic bindings, including the save and restore around
nested normalization. It added an argument to 23 definitions with 103
direct calls in the lowerer. The fresh counter, coldness and register
policy still needed their own state. Keep the shared traversal and the
named bindings. Splitting duplicated the recursive descent, and explicit
state still threaded through most normalization rules.

Over twelve balanced rotations, paired median changes for the split and
explicit versions were −0.08% and +0.85% across twelve lowering batches,
−1.05% and −0.52% on typed tests and −0.83% and −2.08% loading HTTP.
Without collection the split used within 4 bytes of the original per
definition across eight cases. Explicit state added 177 to 785 bytes.
Both bootstrap hosts agreed for each variant. Only the lowerer changed
in stage 0. The 3,017 captured typed definitions and their bytecode
matched, including inlined loops. Of 104,976 generated combinations of
bindings, shadowing, frozen bodies, loops and branches, single-thaw?
accepted 15,724. The restricted and general walks agreed on every one.

## Reusing a normalised body for boxed fallback (2026-12-17, Apple M3 Max, macOS arm64)

A second register attempt already uses the first normalisation. What
about a boxed fallback? Of 3,017 typed library and program definitions,
2,143 allowed register-specific inlining and 777 of these fell back.
In 469 the permission had made no difference. In the remaining 308,
inline-here? had admitted a calling, typed or loop body.

Always reusing the body changed all 308, growing the symbolic bytecode
of the whole set from 3.98 to 6.48 MB. The existing loop-calls check
caught a loop in the boxed caller where the call should have remained.
A second trial set a flag when any register-only choice succeeded,
including inside a nested expansion, and reused the body only when
that flag stayed clear. All 3,017 definitions then matched exactly.
Both trials agreed between bootstrap hosts and passed 1,445 eval-kl
cases. The conditional trial passed all 323 typed checks.

Median milliseconds to lower the loaded definitions again, over twelve
warm samples in two opposite orders, were 272.35 with today's second
normalisation, 267.64 with the flag and 280.09 always reusing. The flag
avoided 23 of 56 second normalisations loading http/response and 182 of
289 loading net/tcp. Without collection, peak occupied heap fell by
162 of 101,114 KiB and 728 of 322,660 KiB respectively. Over twelve
balanced rotations, median paired elapsed time with the flag moved
+1.84% and −1.80% for those loads, +0.39% for twelve lowering batches
and +0.05% for the typed suite. JSON decoding and encoding moved less
than 1%. In a separate 16-pair comparison with the original, net/tcp
moved −0.35%, smt +0.79% and git +0.31%. Keep the current fallback.
The small saving in repeated lowering does not justify another piece
of state linking inline choices to the emitter.

## Names introduced by the compiler (2026-12-17, Apple M3 Max, macOS arm64)

A handwritten parameter called `shen-jit.lower.arg1` could turn a call that
returns its second argument into one that returns its first. Handler names,
curried applications and the two markers encoded as lets had similar collisions.
Checking names at individual sites cost 3.5–4% in a twelve-case compile batch
and still left sites to cover. Gathering variables allocated 16% more on retry.

Use integers for temporaries in normalised code and strings for the two
markers. Normalise the arguments of an open `fn` call before binding them.
Only the rewrite that shares an else arm still needs a fresh KLambda symbol.
Check the test and then arm there, since the else arm is outside the binding.

Against the symbol-based compiler, eight alternating pairs moved the batch
by −0.3%, typed tests by −1.1% and HTTP response loading by −0.6%. Allocation
fell in all eight probes, from 19,432 to 19,237 bytes for a plain compile.
The 3,017 typed definitions captured from libraries and programs gave the
same bytecode. Both bootstrap hosts agreed.

## Literal `intern` as a constant (2026-12-24, Apple M3 Max)

The kernel's parsers write separators as `(intern ";")`, `(intern ":")` and so
on, and evaluate them for each token or form they look at. Of 833,000 calls
into the runtime that the kernel suite made, 206,000 were these. Of 194,000 in
a load of `datalog`, they were 117,000. The name always gives the same symbol,
so the lowerer now makes it a constant, unless a variable has that name, which
`check.shen` refuses as a constant.

Stage 0 has to print such symbols, and Shen's `symbol?` rejects `:=`, so it
asks `shen-jit.symbol?`. Shen/Scheme's own `symbol?` rejects the comma, which
only `make check-bootstrap-independent` found. Its stand-in for
`shen-jit.symbol?` now asks what else a value could be.

Against 0.21, before and after: kernel suite 1.04 and 1.00, `datalog` 1.11 and
1.08, `http` 1.06 and 1.03, `smt` 1.07 and 1.04. Startup does not change.

Another 501,000 of the suite's calls were `integer?` of a float, from the one
test that `(prime*? 1000003)` makes. Left alone, as only that test does it.

## Check Shen/0 directly (2026-12-24, Apple M3 Max, macOS arm64)

The compiler used to install signatures and datatype rules in the
host, check every definition, then check it again to build the native
tree. Use the native traversal for both rigid template declarations
and concrete instances. Keep Shen's signature reader. Check the other
bodies once before pruning. Across the compiler this removes 97
nonblank, non-comment lines of Shen.

In the original comparison on this machine, ten alternating pairs of
macOS builder compilations took a median 643 ms of warm CPU time with
the host pass and 331 ms with direct checking. Host setup and checking
accounted for about 308 ms. Abstract checks and specialization together
took under 1 ms, so retaining a second annotated tree looked unnecessary.
Removing width lookahead rejected valid nested expressions and rotations.

A trial of compiled Prolog judgments on 24 bodies and separate library
predicates retained the same alias and scope decisions as direct checking.
Keep the proof function replaceable per compilation. Library queries
can be revisited if they need search. The compiler uses direct proofs.

Five of 75 probes relied on arithmetic or equality on an unconstrained
type with only integer callers. Reject these at declaration time.
A generic value discarded by do could also be a failure flag in another
instance. Require an explicit discard. A forwarding test caught an
ambiguity between the symbolic callback and a partially applied function
called shen0.formal. Give those records distinct shapes.

A let alias of a generic slice lost its range during declaration
checking. A subsequent length guard sent the checker to Shen's
interactive prompt. Track slice and span loans by shape, even before
the element type is known. Keep the concrete element check for native
signatures. Treating every two-word value as a view would also include
unrelated records.

## Check private service signatures before unary lowering (2026-12-24)

On the M3 Max, tested 34 private operations requiring multiple arguments
with one usize argument. After removing host checking, seven such calls
including sys.save were accepted as unary machine operations. Require a
unary signature from usize to a scalar. All 34 now fail. This also stops
sys.code from accepting a usize variable in place of its literal selector.
The 20 runtime images still matched the host-checked reference with
common inputs.

A proof provider that rejected access in a generated byte loop reported
only the generated expression. Attribute such errors to the producer
declaration. The bootstrap host tests cover both fixes.

## A setter's result lost to a fused store (2026-12-25, Apple M3 Max, macOS arm64)

Fuzzing Shen/0 against an evaluator found a 64-bit field setter that
stored the right value and returned a stale register. The allocator
fuses the load of a value with the store after it, which skips the
accumulator, and it cannot see whether the result is used. Lower a
setter to the form that fuses only where its result is discarded.
Dropping the fusing rules instead was three lines shorter but gave up
all 291 fused stores of the macOS runtime and 466 of the x86-64 one.
The runtime's size is unchanged, and none of its code used such a result.

## Code nested more than 255 deep (2026-12-25, Apple M3 Max, macOS arm64)

The Shen/0 loader stopped at 256 nested code objects, so a Prolog clause
of 258 goals was refused with "cannot build code object". The C loader
has no such limit. Compare the native stack with the bound that nested
calls already use, and raise "stack overflow" there: 10,000 nested
freezes load on an 8 MB stack.

Older, and in the C runtime too, 256 curried applications or lambdas were
refused, since the lowerer joined them in one call or entry with more
arguments than the instruction holds. Join only what fits. Loading
`http/server` and `datalog` took 0.998 and 1.008 of the time before.

## Three Shen/0 programs refused for the wrong reason (2026-12-25)

- An if that returns a record or result local, inside a let that yields a
  view, met a missing clause in `join-loans` and stopped at Shen's
  interactive prompt. Give such locals no evidence, which can only make a
  later check refuse.
- A jump table of literals compared with a typed value was called
  ambiguous. Look at its final body, as for if and let.
- An ARM64 function whose stack slots pass 32 KiB was refused as
  "displacement out of range". Name the limit. Address arithmetic for
  larger frames is not worth its code.

## Keep handles in mutable Shen/0 records (2026-12-25, Apple M3 Max, macOS arm64)

Eight records kept the VM as a `usize`. Declaring the field as
`(handle storage.state)` removed 65 calls to `state.make` and eight to
`state.base`. One call to `storage.release` now needs `state.base`.
The value checker reads the field type instead of guessing from the
name `vm`. A handle carries no lifetime or ownership information.

Compared with the same runtime using raw VM fields, all twelve stripped
builder and runner images were byte-identical with the same host,
image ID and `--smt`. This includes both static Linux targets.

## Keep handles in Shen/0 word layouts (2026-12-25, Apple M3 Max, macOS arm64)

`closed.state.vm` and `decode.build.vm` now hold the VM handle.
`decode.build.compiler` holds the machine cursor. This removed 58 VM
and eight cursor reconstructions and five address extractions. Closing
the compiler now constructs a zero cursor explicitly and a dynamic stub
lookup takes the VM base.

Typing `storage.state.emit` too would make the isolated heap probe
depend on the JIT cursor layout. Keep that boundary as a word. The
actor VM slot also holds a sentinel, so it remains a raw word.

With the same host, image ID and `--smt`, all twelve stripped builder
and runner images matched those with only mutable record handles.
The macOS arm64 builder stayed at 360,848 bytes. Compiling it took
637 ms with raw fields, 637 ms with typed mutable records and 640 ms
with both changes. These are medians of nine builds per version in
rotating order after one warm-up each. The difference falls within
the variation between builds.

## Diagnose Shen/0 traps (2026-12-25, Apple M3 Max, macOS arm64)

A debugger could identify the function containing a trap but two
checks in one function looked alike. Keep byte ranges through lowering
on request. Print the failed check before trapping, including for an
inlined expression. Checked division needs explicit tests on x86-64
because IDIV normally raises the fault itself.

Against the preceding main build, the same host and image ID produced
identical ordinary images for all twelve builder and runner combinations
with `--smt`. `DIAGNOSE_TRAPS=1` took the stripped macOS builder from
360,848 to 377,232 bytes, Linux x86-64 from 364,612 to 376,900, and
Windows from 372,736 to 385,024. Linux arm64 stayed at 458,820 bytes
after alignment. The macOS builder had 76 diagnostic messages.

## Guard the ends of runtime allocations (2026-12-25, Apple M3 Max, macOS arm64)

Reused the runtime's reserve and commit services to catch overruns in
unchecked word accesses. A guard after a rounded mapping would miss
small overruns. Moving the padding to the front caught the first illegal
store in a table resized from one to three words and in a large block
with 32,769 payload words. The preceding store passed in each case.

With a fixed image ID the ordinary builders and runners matched main
byte for byte in all twelve configurations. Turning on `GUARD_PAGES=1`
alone left all twelve file sizes unchanged after alignment. The stripped
macOS builder was 360,848 bytes, or 377,232 with diagnostics too.
Keep guards optional. Each mapping reserves an extra 64 KiB of address
space and rounding large blocks to 64 KiB can also increase committed
memory. The core suite passed locally with both options enabled.

## Resolve handle fields before checking runtime values (2026-12-25)

The value checker missed a heap pointer stored in a numeric field when
the loader used the imported name `state` for `storage.state`. An indexed
handle in the VM layout also shifted how it read later fields. Read the
expanded, namespace-resolved declarations while they still carry the
runtime's value annotations. Use the compiler's word indices for fields
with gaps. Both planted stores are now reported, with no reports on the
20 unmodified runtime configurations.

## Keep the source location of Shen/0 word accessors (2026-12-25, Apple M3 Max, macOS arm64)

A wrong handle in a setter pointed to the whole definition because
the checker looked for a generated address conversion in the source.
Check the original operands before building the load, store or address
calculation. Six error cases check the byte range, including a bad
getter inside a setter. With the same host, image ID and `--smt`, all
twelve stripped builder and runner images matched the versions before
both handle-field follow-ups.

## Keep trap locations outside expressions (2026-12-25, Apple M3 Max, macOS arm64)

Wrapping checked expressions hid nested sums from SMT and byte maps
from the inliner. Keep sites by node identity instead. Copy them across
inlining and folding. The first trial missed folding and lost two
messages in the guarded builder. Comparing the ranges also caught a
nested product reported at the enclosing subtraction.

Against main before the Win64 fix, with host and image ID fixed, all twelve ordinary
images matched byte for byte. With both debug options the four builders
kept every message and range, 86 on Windows and 84 elsewhere. Aligning
the Win64 stack before the diagnostic write took the PE from 385,024
to 389,120 bytes. The other three sizes held. Two proved sums and a
specialized byte map now give identical stripped images with diagnostics
on and off.

## Bound guarded reservations (2026-12-25, Apple M3 Max, macOS arm64)

Check the payload plus header for wrap before rounding. At most
2^61 minus 16,384 words leave room for a whole 64 KiB guard and a
representable byte count. A larger request returns zero. Free uses
the original count of a successful reservation. Word alignment still
puts the first illegal word in the guard even for odd capacities.

Compared with the preceding side-table build, this removed eight
overflow diagnostics on every target with both debug options. The
Windows builder returned to 385,024 bytes. The other sizes held.
The native heap probe rejected three oversized requests and still
faulted at the first out-of-bounds word in both allocation paths.

## Read trap locations directly (2026-12-25, Apple M3 Max, macOS arm64)

The byte offsets in the original diagnostic required opening the file
to locate a failed check. Index line starts lazily from the bytes the
reader saw. Host macros discard child positions, so keep the file for
the invocation range too. Before the guarded reservation fix, three of 84
checks in the macOS builder needed this fallback. All 84 then had
one-based lines and byte columns. The regression distinguishes two
identical expressions in one inlined function with CRLF line endings.

Exercise both debug options during CI's GC stress step, after packaging
and the differential tests. Keep the static Linux x86-64 stress run
on the ordinary profile for comparison.

## Declare view origins in Shen/0 signatures (2026-12-25)

The detached positional declaration could lose its function name inside
a namespace and could describe only one origin. Resolve labels inside
each definition. Keep exact whole views and initialized prefixes distinct.
At a branch, retain all possible origins for the return check, even when
no single storage identity survives. Apply the same join to actual
arguments at calls. A guard on one candidate failed to justify access
through a choice of two different views, as required. Passing the same
view twice preserved its bounds. Static loans survive a scratch scope
without claiming that two different static arrays are disjoint.

## Guard unsigned divisors in Shen/0 (2026-12-25)

An immutable binding can supply a divisor after a guard excludes zero.
Use the direct proof function with a distinct nonzero goal. Reusing the
length fact would also allow an unchecked increment at the largest
unsigned value. Exercise all five unsigned types with high-bit operands,
aliases and rebinding. Leave signed division restricted because a
nonzero divisor alone does not exclude minimum divided by minus one.
For a failed access, consult the facts on the error path to distinguish
a missing guard from a guard on another range.

The first clients are the bound on byte keys and the dictionary hash.
The former already checks for zero, and the latter can take one unsigned
remainder instead of splitting the hash across two signed remainders.
On 2026-12-25 on an Apple M3 Max, compared stripped builder reports
with the direct checker before named headers, using a shared source ID.
Code shrank by 124 bytes on macOS and Linux ARM64, and by 39 bytes on
Linux and Windows x86-64.
File sizes stayed fixed by padding. All 20 runtime images were identical
before changing these clients. The two primitives and shared properties
passed 2,648,455 differential checks including the C reference.

On the same machine, ten alternating pairs of fresh macOS builder
compilations with the same host and SMT took a median 625 ms of CPU
time before these changes and 628 ms after, including the two changed
clients. The median paired change was +0.8%. This is a rough check
under some background load, too close to establish a speed difference.

## Prove Shen/0 preconditions at direct calls (2026-12-25)

A helper can use a caller's index guard or unsigned nonzero test.
Resolve labels to argument positions once, seed the corresponding facts
in the body and check every call with the existing proof provider.
Reject uses that would lose the obligation, including callback captures
and C exports. No predicate evaluator or SMT query is needed.

On an Apple M3 Max running macOS, compared with the direct checker
with named loans and guarded division, all 20 runtime images matched
byte for byte with a shared source ID and payload. Tried extracting
the byte read and widening conversion in four places in the object
routines. The helper inlined at all four sites. Stripped builder code
grew from 317572 to 317604 bytes on macOS ARM64 and from 335001 to
335037 on Linux x86-64. Kept the four short expressions inline.

## Check Shen/0 guarantees on normal returns (2026-12-25)

A helper choosing between a preferred index and a checked fallback
can promise that either result indexes the same view. Follow return
positions in the checked expression only for annotated functions.
The original parameter determines the promised range even under
shadowing. A direct caller can use the fact after binding the result.
Nonzero unsigned results use the same mechanism. Recursive calls can
rely on the declared guarantee, with every base case checked separately.

The runtime trial gave byte reads and writes a nonzero width requirement.
It exposed two independent producers of widths, one for primitives and
one for scalar operations. Both can prove the guarantee from their
literal alternatives. With one source ID and payload, all 20 runtime
images matched the build with direct preconditions alone on an Apple
M3 Max running macOS. This comparison includes the width annotations.

## Share the Shen/0 contract reader and scalar proofs (2026-12-25)

Input and result predicates used separate grammars. Resolve each subject
to a position in the signature, keep the property and its source form
together, and look up contract blocks by name. Both directions now use
the same scalar proof and fact representation. View bounds still need
different ranges at entry and return. Compared with the direct return
checker on an Apple M3 Max running macOS, the unsigned macOS ARM64
builder matched all 360848 bytes with the same source ID.

## Check finite sets of Shen/0 field widths (2026-12-25)

A positive width could still send a three-byte write to the eight-byte
fallback. The decimal reader needs three-byte reads. Writes accept only
1, 2, 4 and 8. Express those sets with `one-of` and prove a call from a
literal or a known subset. The JIT also handles 16-byte vector operations.
Keep that case in the general width helper and give the scalar path a
separate field width. The checker rejected both a planted three-byte
write and passing the general width to the scalar write.

On an Apple M3 Max running macOS, compared with direct nonzero width
contracts, all 20 runtime images matched with the runtime sources,
source ID and payload held fixed. With the width split, stripped builder
code grew by 24 bytes on macOS and Linux ARM64 and 17 bytes on Linux and
Windows x86-64. Padding absorbed the difference on all four targets.

## Apply finite sets to alignment, encodings and image widths (2026-12-25)

Constrain the alignment request at both the JIT emitter and the two
encoders. Their mask tests assume a power of two. The x86-64 helpers
also declare the REX flag combinations and SSE prefixes they accept.
The saved-image width selector promises four or eight bytes. Its
callers still validate the input file. On an Apple M3 Max with macOS,
all 20 runtime images matched the build with field-width contracts
alone, using the same source ID and payload.

## Derive finite sets through literal arithmetic (2026-12-25)

The image reader computed the stride of a symbol record from its
offset width but chose between two literal divisions for the length
check. Use the stride for both. The checker can now derive 20 or 24
from the width of 4 or 8 plus 16. Map a single finite set through a
literal addition, subtraction or multiplication. Reuse the lowerer's
integer evaluator so narrow wraparound and wide products agree.
A checked operation still traps on overflow. The proof may include
extra values for those paths.

On an Apple M3 Max with macOS, compared with the runtime after applying
the alignment, encoding and image-width contracts, the checker alone
preserved all 20 images with a shared source ID and payload. Using the
computed stride reduced stripped builder code by 24 bytes on macOS and
Linux ARM64 and 26 bytes on Linux and Windows x86-64. These differences
were entirely in the image section reader. File sizes stayed fixed.

## Rejected rewriting Shen/0 contracts as SMT facts (2026-12-25)

Tried passing checked `requires` and `ensures` to optional `--smt`
lowering after source admission. Seed the path with the original
formal names and types, ignoring ABI padding. For a direct call that
survives inlining, resolve view arguments before the result binding
shadows them. Give the result its fresh local identity. Translate
index bounds and unsigned positivity to inequalities and finite sets
to a disjunction of equalities. Skip the entire set if `atom` cannot
represent a member. Dropping just that alternative would strengthen
the premise. An unsigned wide literal with a nonzero high half was
enough to exercise this case.

Kept the 24-entry path limit, budget of 256 and `smt.check-proof`
on the counterexample query. Compiled 29 small cases for Linux ARM64
and x86-64, including shadowing across types, overflow, wrong views
and the path limit. Proving a returned index in range saved 16 and
9 bytes respectively. Checked addition, subtraction and multiplication
also lost checks. Forcing proof rejection restored the bytes emitted
without SMT in the accepted examples.

On an Apple M3 Max running macOS, compared with the contracts compiler
after allowing equal-sized runners, all 12 stripped builders and runners
matched byte for byte with the same source ID. These covered Linux
ARM64 and x86-64, dynamic and static, macOS ARM64 and Windows x86-64.
Median wall time for 20 alternating pairs of fresh compiler processes
after two warmup pairs was 674 vs 673 ms for the Linux ARM64 builder
and 688 vs 687 ms for Linux x86-64. The differences were within run
variation.

Tried three changes separately. Figures are extra stripped builder
code bytes over the existing wrapping arithmetic, ARM64 then x86-64.

| Linux runtime change | Existing SMT pass | With contracts |
| --- | ---: | ---: |
| Checked alignment mask subtraction | 16 / 14 | 0 / 0 |
| Checked image stride addition | 16 / 11 | 16 / 11 |
| Bind widths before three checked JIT limit additions | 72 / 54 | 32 / 26 |

The alignment masks reproduced the existing bytes. Inlining had
already removed the call to `image.width`, so the stride check stayed.
The prototype added 89 lines and removed 16 across six compiler files.
It avoided new path entries for unrelated functions but still walked
their call graph rows to find affected callers. Keep the existing
pass. Revisit if real callers repeatedly check a returned index or
perform checked arithmetic on bounded inputs.

## One kind of struct in Shen/0 (2026-12-25, Apple M3 Max, macOS arm64)

A struct took two forms, `defstruct` then `(mutable T)` or `(value T)`.
The second word chose between a zeroed record used as `(ref T)` and a
value of one or two scalars, with labelled construction and patterns.
Outside the tests there were ten mutable and three value declarations.
Nothing outside the tests used the labels or patterns.

`vm.range` and `sys.reader` were values because a function could take
only one argument before its callback. It now takes one or two, so both
are gone, and `scaling` became a record. `(record T Fields...)` always
lives in memory and has the type `(ref T)`. Fields can be `u32`, which
the values allowed. The compiler lost 41 lines and the runtime, services
and examples 21.

- Value structs were no faster. A pair passed as an argument goes through
  the stack: rebuilding one at each step of a loop took 4.5 ns, updating a
  record in place 1.0 ns and passing two plain arguments 0.7 ns. A struct
  of one `usize` was padded to a pair too, 4.6 ns against 0.3 ns.
- Two words for the two kinds, or one word with a mode, kept a second kind
  that nothing needed. If programs want distinct number types, a named
  type over one word could cost nothing, as `(handle T)` does.
- Keeping `vm.range` as a type built into the compiler saved as many
  lines, but left a special case.

All 12 stripped builders and runners kept their sizes, for macOS ARM64,
Linux ARM64 and x86-64, dynamic and static, and Windows x86-64. Median
decimal parsing over five alternating runs changed by -0.1% to 2.4% on
four inputs, within the spread of the runs.

A template with two inputs first gave its parameters to the storage
checks in reverse order, which compared the wrong arguments at the call.
`contexts.py` now has a view and a word in both orders.

## Records follow namespaces (2026-12-25, Apple M3 Max, macOS arm64)

Record names were global, unlike functions, constants, enums and layouts.
Two namespaces could not both declare `total`, `launch.file` and
`stage.reader` carried their prefix by hand, and four of the runtime's
records were used from other namespaces with nothing to say so. Resolve a
record and its accessors as a word layout and its own, with the same
export and import rules. The four now have an export and an import.

Only a type inside `ref`, `stack-record` or `arena-record` is resolved as
a record. A bare name in a signature is resolved too, though it is always
a mistake, so that the error can say to write `(ref T)`.

All 12 stripped builders and runners, for macOS ARM64, Linux ARM64 and
x86-64, dynamic and static, and Windows x86-64, matched the previous
compiler and runtime byte for byte with the same source ID.

`check-values` still keyed records by the last part of their name, so a
second record with the same short name in another namespace replaced the
fields of the first and hid a value stored in one of its numbers. It now
uses the whole name, and a planted mistake covers this.

## Static usize fields (2026-12-25, Apple M3 Max, macOS arm64)

Static records held only i32 and callbacks, so seven records split an
address into `lo` and `hi` and put it together again at every use. A field
can now be `usize`. It needs one new instruction for each target, an eight
byte load, since callback slots already had the store. The stored value is
the result of `pre.put`, as for i32. Two of the pairs are read by signal
handlers, which now load the address whole.

An array of usize was left out, as nothing wants one.

The image writer skipped any slot it did not recognize, so a missing
symbol in its namespace first left the new fields at zero. It now names
the kinds that start at zero and raises an error for any other.

A static field can now hold a heap value, which the collector would not
see. `check-values` reports such a store as it does one in other memory
that the collector does not look at.

The layout of the converted records is the same. The macOS ARM64 launcher
has 188 bytes less code, 317,784 to 317,596, and all 12 stripped builders
and runners keep their sizes, which are rounded to pages.

## Unused Shen/0 forms and services removed (2026-12-25, macOS arm64)

A survey looked for parts of Shen/0 that neither the runtime nor general
programs need. Only tests used these:

- `(closed result.t ok err)`, a header without effect, kept for
  compatibility though Shen/0 had not been released.
- `define-table`, a unary function around a table. `define` with
  `jump-table` does the same, and takes labels and contracts.
- The `hashes`, `intern`, `intern-output`, `pool`, `blocks`, `arena-seal`
  and `image-buffer` services, with `arena.put-le32x5`, which wrote the
  records that `intern.copy-record` read. The runtime has its own XXH3 and
  XXH64, and its own symbol table.

`into`, `let-ok`, contracts beyond `one-of` and `arena-record` stay, though
the runtime does not use all of them: together they are about 280 lines of
the compiler, and they are what general programs would come for. So do the
`process`, `input`, `workers` and `callbacks` services.

All 12 images, builders and runners for macOS arm64, Linux arm64 and
x86-64, dynamic and static, and Windows x86-64, are the same as before,
byte for byte with the same source ID.

## A region is one word (2026-12-25, Apple M3 Max, macOS arm64)

`region.with` lent a `(pool u8)`, the pair of an address and a capacity that
ticket pools used, with a capacity of zero to tell the two apart. With the
pools gone every capacity was zero, and `region.grow`, `region.use` and
`vm.base` still tested it. The handle is now an address of its own type,
`region`. A function can take one, but not return it, store it or compute
with it, so the service stays safe. A plain `usize` would not do, as any
number would pass for a region.

The macOS arm64 launcher has 128 bytes less code, 317,596 to 317,468.

## Examples for what the runtime does not use (2026-12-25)

`into`, `let-ok`, most contracts and `arena-record` stayed in Shen/0 for
general programs, but only tests used them. Two examples now do: `crc`,
the CRC-32 of a file, and `wav`, which describes a WAV file. The WAV
index holds 64 chunks in 776 bytes, more than a stack record can, which is
what `arena-record` is for. `tests/shen0/examples.py` compiles every example
for each of its targets, which nothing did before, and compares the native
ones with Python's `zlib` and `wave`.

Writing them met two limits. A guard cannot read a record field, so such a
test goes in the body, and a shift count must be a literal.

## No `pre.` in Shen/0 (2026-12-25, Apple M3 Max, macOS arm64)

The prefix was from Pre-Shen, the name of the first prototype. It said
nothing about what a form does, and newer forms never had it. Static
storage now reads as records do, and its names are checked as those of any
other definition:

| Before | Now |
| --- | --- |
| `(pre.record state (count i32 0))` | `(static state (count : i32 0))` |
| `(pre.get state count)` | `(state.count)` |
| `(pre.put state count X)` | `(state.count-> X)` |
| `(pre.array table i32 16)` | `(static-array table i32 16)` |
| `(pre.get table I)`, `(pre.put table I X)` | `(table I)`, `(table-> I X)` |
| `(pre.bind hook run f)` | `(hook.run-> (fn f))` |
| `(pre.invoke hook run X)` | `(invoke hook.run X)` |
| `(pre.program app)` | `(program app)` |

`static-get` and `static-put` would have been a plain renaming, but left
two ways to reach a field. A static record stays program-wide, unlike a
record type, as the embedded runtime's `session` is read by files that
other builds compile without it. The names that only the compiler writes
are `result.ok?`, `result.value`, `result.error`, `let.discard`,
`into.sequence` and `into.destination`, which a program cannot use.

All 12 images and the four embedding libraries are the same as before,
byte for byte with the same source ID and output name.

## A computed first argument in a call with all arguments (2026-12-26, Apple M3 Max, macOS arm64)

`(F A B)` with F a variable took both arguments at once only when both were
variables or constants, so `(F (+ X 1) Y)` made a closure for `(F (+ X 1))`
and called that. Reported by a user whose compiler writes such calls.

The first argument is evaluated right after F and before anything is
applied, so computing it into a slot before the test for an entry keeps the
order of effects and errors. A second computed argument cannot move: it runs
after the first application. Doing it in the emitter keeps F first where F
is an expression too, which a `let` around the call in the source does not.

A fold calling `(F (+ X 1) Z)` ten million times took 33 ms and nine
collections, now 23 ms and none. Nothing measured beyond that moved: the
kernel suite, THORN and loading `datalog` and `http/server` were within 1%,
startup and the extension tests within 3%, or 2 ms.
Of the libraries, `grammar`, `datalog`, `git`, `fs` and `prop` have such
calls. Only the lowerer's own code changes in the generated files. 18,300
random programs over shadowed names, effects and errors gave the same
results in the same order as the build before.

## A let-bound lambda whose parameters name other variables (2026-12-26, Apple M3 Max, macOS arm64)

`(let Next (lambda X (+ X K)) (if (= X 0) K (Next X)))` made a closure
before the test, while the same code with the parameter called A made none.
`lambda-in?` refused a body that used any variable named as a parameter, so
that `(let P1 A1 (let P2 A2 Inner))` could not capture a P1 in A2. Only an
argument after the first can be captured, so bind the arguments to fresh
names there and drop the refusal. Reported by the same user, whose compiler
gives KLambda to `eval-kl`. The kernel names each variable of a Shen
definition apart, so Shen source never has the case: none in ten of the
libraries, the kernel suite or THORN's `schubert`.

The example took 3.0 ns a call and now takes 1.9, as with another name.

THORN gains from the refusal going, not from the renaming. The test gathered
every variable of the body for each let-bound lambda, and `schubert` runs 4%
fewer instructions without it, 2.83 to 2.71 billion. A build that made the
test and ignored the answer ran as many as before. THORN's four problems
took 0.93 to 0.99 of the time, the kernel suite 1.01, and loading `datalog`
and `http/server` were level. With the change above, the executable is under
1 KB larger. Only the lowerer's own code changes in the generated files.
18,000 random programs gave the results of the build before these two
changes, and leaving out the fresh names fails them and five eval cases.
