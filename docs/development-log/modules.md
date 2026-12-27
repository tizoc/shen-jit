# Modules, executables and typed rules

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Built from 2026-11-14 to 2026-11-19. Times are from an Apple M3 Max under macOS unless an entry names another machine;
"the Ryzen VM" is the one described under "Terms used throughout", at the top. `make bench-numeric` runs a matrix
product (matmul), the Mandelbrot set, the spectral norm, n-body and a grid relaxation (heat) in C, as boxed Shen, with
registers written by hand and as a typed program, and a path tracer (the tracer) in C, with registers written by hand
and as a typed program.

## Modules (2026-11-14 to 19, Apple M3 Max)

The loader accepts the batteries' descriptor shape and reads it without evaluation. It loads dependencies depth
first, refuses cycles and marks a module loaded after its last source. Repository libraries and examples moved to
descriptors so dependencies load before code that uses their namespaces or macros. Static builds can load the Shen
parts and advertise the absence of FFI. Module sources suppress evaluation reports while preserving warnings and
explicit output. Loading `io` went from 86 report lines to zero.

- **Paths.** Explicit descriptors put their directory first for dependency lookup. The executable sets its default
  roots each run since a saved image may have moved. A source's `cd` once redirected the next file open. The loader
  now reads with an empty Shen home directory, restores the source's setting for evaluation and restores the
  caller's at the end. Tests cover later sources and sibling dependencies after `cd` (2026-11-19).
  The requested name is an option so a real module name cannot collide with the path-load case.
- **Rules scoped by the module graph.** A module checks against the image, its declared dependencies' public rules
  and its own rules. Filtering preserves the kernel's registry order. Loading the kernel's 12 typed programs as
  separate modules took 610,924 inferences and 87.0 ms against 1,830,950 and 122.6 as files in one process. The JSON
  client took 10,488 and 9.0 ms in a module requiring JSON, against 84,916 and 11.6 at the top level with all
  libraries loaded (best of four alternating runs).
- **The rule index, on code built as modules.** After scoping, indexing reduced 612,101 to 474,054 inferences for
  the 12 programs run separately, and 150 to 136 ms, close to the dispatcher's warm-up cost. The two programs
  with many datatypes, `c-minus` and `interpreter`, improved by 2 to 3% (2026-11-16, best of three, load near 5).
  Module scoping captured most of the benefit without the index.

## Executables from a descriptor (2026-11-14 to 17)

`build` uses the descriptor's `main` and defaults to sealing the dependency graph. Sealing is the closed-program
default even where the measured gain was small. A build refuses modules already loaded in the starting image
because they would skip compilation in the requested mode. Dependencies loaded during the same build can be shared.
The loader restores the module path, hush and sealing before saving, so the program starts with its runtime paths
and output. Stage 0 declares the arities of the port functions it calls to keep both bootstrap hosts in agreement.

## Libraries looked for beside the executable (2026-11-16, Apple M3 Max)

For relative adapter names that fail as written, the runtime tries again beside the executable. This replaces the
proposed `build` option for setting globals before loading. A `source-deps` executable built from its descriptor
finds its filesystem adapter when run from another directory. The preceding runtime raised `cannot find shen_fs_abi`.

## Grammars in sealed programs (2026-11-16 and 17, Apple M3 Max)

Grammar stubs must stay open until they install their loops. Sealing a stub caused both the first match and
`grammar.finish` to fail on redefinition in a sealed build. The stub now installs with sealing temporarily off
and the loop takes the sealing mode at compilation. A stale-stub fallback was unnecessary because the open stub
is called by name. `sqlite-http` finishes grammars before starting its database isolate, which otherwise blocks
program changes. Grammar tests and the sealed example builds exercise both paths.

## Typed rules compiled once in sealed programs (2026-11-19, Apple M3 Max, against main)

Not every caller called the open stub by name. A typed rule's `<rule>.parse`, `.match?` and `.read` were defined
before the rule's stub, and while sealing is on, a call to a function not defined yet is sealed and binds at its
first call to what is there: the stub. They kept calling it after it had installed the rule, so a typed rule in a
program that `shen-jit build` made compiled again at every parse, unless `(grammar.finish)` had made it before the
program was saved. Nothing failed. The stub is defined before them now.

- **Numbers:** a built program parsing `"123"` with `(<number> 0)`, from grammar.md's Types section, compiled 1,206
  code objects for 1,000 parses, 999 of them the rule again, and 20,000 parses took 1.74 to 1.94 s, about 90 µs
  each, three runs. Now it compiles 207, the stub, the rule and the compiler's own functions, once, and 2,000,000
  parses take 0.05 to 0.06 s, about 30 ns each, as with `(grammar.finish)` as it loads, which leaves 9 to compile.
  A program parsing TCP options with a typed grammar compiled one rule 4,156 times, and took 265 s against 0.36 s.
- **Read variants:** `(grammar.finish)` called while sealing is on, as a sealed source loads, defined each read
  variant's stub sealed, so the variant could not replace it, and the first `grammar.read` failed with "`<rule>/stream`
  is sealed and cannot be redefined". That stub is defined with sealing off, as a loop's is. `grammar.finish` is
  declared `(--> boolean)`, so a typed source can call it.
- **Not added:** a stub that compiles only while its rule is pending, and otherwise calls what replaced it, which
  would cap the cost of any caller still bound to a stub at a call through `fn`. The one left is untyped code, loaded
  sealed before a rule's source, that calls the rule by name, and a `(grammar.finish)` before its first call binds it
  to the rule. The fallback would turn the next such bug from a count that a test checks into a slower call.
- **Checked:** `tests/grammar_typed.sh` builds a sealed typed program and requires as many code objects compiled for 10
  parses as for 1,000, 250 for both, against 259 and 1,249 before, and one that calls `(grammar.finish)` from its
  typed source and reads.

## Typed rules compiled with their types (2026-11-19, Apple M3 Max at load 1.3 to 3.5, against main)

A typed grammar in a typed program kept its positions, ends and bytes boxed, and its rules called each other as
generic code. The port marks a definition as typechecked, so that `shen.record-and-evaluate` annotates it under
`(optimise +)`, only while `shen.work-through` evaluates a form it has just checked. A typed rule's checked form is
`<rule>.types`; the rule itself, and each repetition's loop, is a stub that `eval` defines as the file is read, and
`eval` compiles at its first call or in `grammar.finish`, outside the loader and with no signature, as its values
pass through the state and so cannot be typechecked.

- **Compiled as checked.** A typed rule whose `<rule>.types` passed under `(optimise +)`, and was made since the rule
  was, is evaluated with `shen-jit.*checked*` naming it, and so are its loops, each with its type declared for the
  kernel's annotator while it compiles and taken away after: `buffer.storage --> fixnum --> fixnum --> grammar.state
  --> T1 ... --> fixnum`, the parameters' types from the signature, and a variable's type for what else a loop takes.
  A failed check, or a definition under `(tc -)`, leaves `<rule>.types` as it was, which a property recorded as the
  rule is read tells apart. Untyped grammars, such as JSON's and HTTP's, compile as before.
- **Only code that typechecked.** Each expression an alternative writes, guards, values, messages, counts and
  arguments, is marked `[by R X]` with the rule R it is written in, which the macro takes off; an argument given to
  an untyped rule is marked with that rule, and a class's guard with the class, which is untyped, so a guard left a
  test rather than a table keeps the rule boxed. A variable or a constant needs no mark, so an untyped rule compiled
  in place without expressions, as `(* 32)` or `_ Len (skip Len)` are, does not stop it. A value taken from another
  rule is trusted by that rule's signature, as typed code calling `<rule>.parse` already trusts it.
- **Definition order.** `grammar.finish` compiled the newest first, callers before the rules they call. It compiles
  in the order rules were defined now, so a typed loop finds the typed rule it matches made, and takes it in.
- **Loops over stubs.** The lowerer counted a definition made while sealing is on as sealed for its own tail calls
  only where its name was new, so a loop replacing its unsealed stub made a tail call by name at each step, and had
  no loop's inline form. It counts as sealed now, as it is once installed (`sealing?` in
  `src/lowerer/registers.shen`); stage 0's output changes only in the lowerer's own files.
- **Numbers**, a sealed typed program parsing an IPv6-style options header, next header, length, then `(* <option>)`
  of Pad1, PadN, Router Alert as `5 2 (u16-be V)` and a catch-all `_ Len (skip Len)`, all typed, through
  `<header>.parse`, against a typed loop written by hand over the view; the second of two rounds in each run, five
  runs of each build in turn:

  | Case | Before | Grammar | Grammar and lowerer | By hand |
  | --- | --- | --- | --- | --- |
  | Two options, rules compiled at their first call | 29.0 to 30.6 ns | 25.5 to 26.1 | 25.5 to 26.1 | 6.9 |
  | Two options, `(grammar.finish)` as the source loads | 28.9 to 29.3 ns | 21.3 to 21.7 | 20.3 to 21.3 | 6.9 |
  | 200 PadN options, at their first call | 1,413 to 1,492 ns | | 1,086 to 1,155 | 313 to 369 |
  | 200 PadN options, with `(grammar.finish)` | 1,438 to 1,488 ns | 883 to 1,022 | 565 to 579, one 713 | 309 to 324 |
  | Router Alert values summed by a recursive rule, with `(grammar.finish)` | 34.5 to 36.3 ns | 29.0 to 29.2 | 29.0 to 29.2 | |

  Each option took about 7.3 ns before and 2.9 after, against 1.55 by hand. A rule compiled at its first call in a
  running program is not sealed, so its loops call themselves by name. `grammar.finish` of the five typed rules and
  their loops took 2.3 ms against 0.9: declaring a type and taking it away cost 0.026 ms, and the rest is the
  annotator and the lowering for registers, as for any typed definition.
- **Left, measured:** the rule does not take its loop in, as the 16 word registers run out: each of the option's four
  alternatives is `(let R Alt (if (= R -1) Next R))`, which holds R and each `if`'s result across the alternatives
  after it. With two alternatives it fits, and the parse took 16.7 to 17.4 ns, for less work. Alternatives in tail
  position as labels, a frozen next alternative that each failure thaws, as pattern matching's chains are, would hold
  fewer; `rule`, `done` and `seq` would pass the failure as code rather than -1. `<rule>.parse` is defined against the
  rule's stub as the rule is read, so it calls the rule; made after the rule and typed, it still called it, at 17.0
  ns against 17.0, and was not looked into further.
- **Checked:** `tests/grammar_typed.sh` runs `tests/grammar_typed.shen` under `(optimise +)`, and checks which of
  nine rules and loops compile typed: a rule whose untyped rule's guard is in place, one giving an untyped rule an
  expression, one whose class's guard stays a test, one whose check failed and one defined again under `(tc -)` do
  not. `tests/typed.shen` checks that a typed loop defined sealed over an unsealed definition is inlined as a loop.
  Without the marks, the first three of those compiled typed.
- **Alternatives in one register** (later the same day, load near 3, against the commit before). What ran out
  of registers was the header taking in its loop, which had taken in the option, not the loop: the lowerer said so
  once it was asked, as `shen-jit.code`, lowering a rule's KLambda again without its types, shows boxed code that
  never runs. In register code an `if` whose value goes to a register took one of its own for its result, each
  branch's moved there, and each alternative's variable held its register through the alternatives after it: two
  registers a level. Now an `if` computed into a register gives each branch's value to it, with none of its own,
  giving back what its test and each branch took, and in `(let X V (if C Then Else))` where Else does not read X,
  Else takes X's register back when X has the last one taken, forgetting what tests found of it (`into-if` in
  `src/lowerer/registers.shen`). The header now takes in the loop and the option, and has a typed inline form. Three
  rounds of 3,000,000 parses in turn: the parse with `(grammar.finish)`, 21.0 to 21.3 against 19.6 ns, by hand 6.6
  to 6.9; the summed rule, 28.8 to 29.0 against 29.3 to 29.7. The typed numeric programs of `make bench-numeric`,
  best of three: the same within 1%, with the same checks. Each branch computed straight into the register, rather
  than moved there, made four instructions fewer and no difference, 19.6 to 19.8, and the summed rule 29.6 to 30.2.
  **Rejected: a branch's registers given back in the emitter's `if`, and a let's register freed for an else there,**
  which compiles ifs in tail position: neither made the header fit, as the alternatives are a value computed into a
  register. **Rejected: the first byte of the alternatives read once,** where two or more begin with a byte, each
  testing it: the option read its kind once, but the parse stayed at 18.5 to 18.8 ns, the summed rule went 29.9 to
  30.4 against 27.7 to 27.8, and JSON, whose grammar is untyped, decoded 1 MB of objects in 4.0 to 4.2 ms either way:
  45 lines for one case. The same written by hand, a kind read then a rule taking it, took 16.8 against 18.7.
  **Measured, left:** a typed entry written after `(grammar.finish)`, calling the rule, which it now takes in, 17.5
  against 18.9 for `<rule>.parse-at`. What remains of the gap is the protocol: an alternative tried after another
  checks its bytes again, each value goes through the state, and the entry checks the view, makes a state and calls.

## Typed rules in continuation-passing form (2026-11-20, Apple M3 Max at load 1.8 to 3.9, against main)

- **By hand first.** The options header above, written as the grammar would emit it in continuation-passing form:
  each alternative applies a let-bound continuation K to its position and value, and fails by thawing the next
  alternative, a let-bound freeze; the repetition is a function whose K goes on with it when the option took bytes,
  and `.parse` takes the header in, with K its own end. Under the lowerer as it was, K was copied into its four uses
  and each freeze was a label, so no closure was made, but the loop ran out of word registers and was boxed, called
  out of line: 18.1 to 18.5 ns, against 18.4 to 19.2 for `<rule>.parse` and 7.1 for the hand loop called as `.parse`
  is, with a Fail function from a boxed driver (6.8 to 7.0 inlined into a typed one). In tail position an `if`'s
  branches, and the body of a frozen thunk's label, kept every register they took, so each alternative held those of
  all before it.
- **Registers given back in tail position.** The emitter's `if` now gives back what its test and then branch took
  before the else, and what the else took after it, and a frozen thunk's label gives back what the body before it
  took: neither falls through to what follows, and the else and the label's code see only the variables bound before.
  This is the change rejected above, when the alternatives were a value computed into a register and it made nothing
  fit. The CPS header then compiles to one register function with the loop and the option in it, 12.7 to 13.2 ns, and
  1,000 and 2,000 parses both make 86 collections under `SHEN_JIT_GC_STRESS=1`, so a parse allocates nothing. Boxed
  code is unchanged: stage 0's output differs only in the lowerer's own files, as it is boxed, and the kernel,
  `make bench` and `make bench-independent` run boxed code. The typed programs of `make bench-numeric`, three rounds
  in turn, give the same checks, best of three old against new: matmul 39.6 against 39.7 ms, mandelbrot 16.8 and
  16.9, spectral 10.6 and 10.7, nbody 1.6 and 1.6, heat 42.1 and 42.7, the path tracer 382 and 387, within the runs'
  spread. The grammar as it emits now, a value per alternative, compiles as before: 19.2 to 21.5 ns against 18.4 to 19.8,
  while the hand loop, whose code is the same, went 7.2 to 7.6 against 6.8 to 7.0.
  What is left against the hand loop is the alternatives testing their bytes again: about twice its work per option.
- **The grammar in that form** (later the same day, load 1.2 to 6.7, against main with the change above). A rule's
  function still returns its end, -1 or -2, with its value in the state, but inside it the alternatives are a chain of
  frozen alternatives, each but the last failing to the next with `(thaw F)`, and the last as the rule fails; a guard
  that fails fails the same way, where it gave -1 before. A rule compiled in place gives its end and value to K, the
  rest of the caller's sequence made once, `(let K (lambda P (lambda V Rest)) Alternatives)`, which the lowerer copies
  into each alternative that matches, so no value goes through the state and no -1 is tested there; its item
  variables are renamed, as its parameters were, so that a copy captures none. A repetition's round goes on to the
  next from inside K, and the last alternative's failure ends the loop. Where copying K would pass about 500 nodes of
  the grammar's, measured with the copies of the continuations inside it (the lowerer makes a closure past 1500 of
  its own), the rule in place gives its end as a value and its value in the state, as before, with its alternatives
  still a chain. A rule called keeps the protocol, and so do `.parse` and the other entry points. 104 lines of code
  for 43.
- **Frozen alternatives in a value.** The lowerer compiled `(let G (freeze E) Body)` as a label only in a tail
  position or at an inlined loop's exit, and a closure elsewhere. A typed rule with such a chain, inlined by the
  lowerer where its value goes on, as the header's loop takes in the option, was then boxed: 23 ns. Now in a value
  going to a slot or a register, Body and E give it there as at an exit, `alone` as a loop is, and go on past both,
  and `kind` and `exact?` see through the thaws to E. Stage 0's output differs only in the lowerer's own files: the
  kernel has no such value. 25 lines.
- **Rules compiled in place up to 16 items, from 12.** The option, four alternatives of 13, was called and taken in
  by the lowerer, its value joined through the state: 17.6 to 18.0 ns. Compiled in place, K goes into it: 14.9.
  JSON and HTTP time the same at either limit. `tests/grammar_stream.shen`'s callee, which must not be compiled in
  place, has 17 items.
- **Numbers**, three rounds in turn, the second of two in each run:

  | Case | Before | After | By hand |
  | --- | --- | --- | --- |
  | Options header, `.parse` | 19.6 to 21.0 ns | 14.9 to 15.0 | 6.9 to 7.2 |
  | `.parse-at` | 19.7 to 20.3 ns | 15.2 | |
  | Router Alert values summed by a recursive rule | 29.0 to 29.6 ns | 26.3 to 26.4 | |
  | JSON, 1 MB of 11,000 objects, `json.decode` | 6.11 to 6.35 ms | 5.34 to 5.46 | |
  | HTTP, a four-field request head, `http.parse-request` | 1.60 to 1.61 µs | 1.56 to 1.59 | |

  1,000 and 2,000 `.parse-at` calls both make 2,088 collections under `SHEN_JIT_GC_STRESS=1`. The results of 27
  parses over rules made to take each way, in place with K, in place as a value past the limit, nested three deep,
  options, spans, requires around a rule in place and parameters, are those of main. What is left of `.parse` against
  the hand loop, about 2 ns over the CPS header written by hand, is its entry, untyped: it checks the view out of
  line, makes a state and calls the rule.
- **Checked:** `tests/typed.shen` has a fixnum loop adding a frozen chain's value, which is a loop with no closure
  now (main made a closure and no loop), and `tests/kl/eval-cases.kl` such values going to slots, with a variable
  bound between the freeze and its thaws.
- **Rejected: typed entry points** (later the same day, load 1.2 to 5, against the grammar above). Under `(tc +)`,
  `<rule>.parse`, `.match?`, `.parse-at` and `.end-at` were stubs like a rule's loops, compiled after the rule in
  `grammar.finish`, as checked against their declared types, so that each took in the rule, its loop and
  `buffer.check`. They were register code, and slower: `.parse` 16.4 to 16.5 ns against 14.5 to 15.1, `.parse-at`
  15.3 to 16.2 against 14.7 to 15.0. The JIT works out a loop's memory, its base and lengths, once on the way in,
  only for a parameter of a function that makes no calls (`choose_cached_memory` in `src/runtime/jit.c`). In the
  rule's own function the storage is a parameter, and each byte is one compare and one load; taken into the entry,
  the storage is a let's, and the inlined `buffer.check` calls to make its errors' messages, so each byte read
  loads the slot, then the header, then its length. The alternatives read their bytes again, so this costs more than
  the call saves. The same entry given the storage as a parameter, which the JIT then caches, took 10.9 to 11.1 ns
  against 15.9 to 16.0. The hand loop's driver, which takes `buffer.check` and its loop in, reads uncached the same
  way. Caching memory a function reads from a view, at an inlined loop's head, would serve only these: a report of
  every compiled loop over memory in the library suites, this benchmark and the typed numeric programs found 151
  already cached, 23 that make calls whose results they use, 29 streaming variants calling `refill`, 20,055 plans
  Datalog generated, none with calls that only raise, and only the hand loop, its driver and `buffer-loop.sum`
  (whose loop reads the view's storage at each step, which would need hoisting) with calls that only raise. Not worth
  JIT work for one entry.
- **Rejected: the memory cache rebuilt after every call,** so that functions that call, without handlers, cache
  memory too: two lines, choosing memory despite calls and working it out again after each one returns. test-core and
  test-libs passed. Only 14 functions gained a cache in these workloads: JSON's value and member loops and their
  streaming variants, `http.trim-start`, `http.trim-end`, `http.lower-bytes` and a loop of the request line; no
  Datalog plan, as theirs write their parameters or loop with copied arguments. Load 4.3 to 5.6, three rounds in turn
  against the JIT as it is: JSON decoding 1 MB 5.50 to 5.59 ms against 5.41 to 5.49, an HTTP head 1.61 to 1.62 µs
  against 1.61 to 1.66, JSON read from a reader 5.7 to 5.8 ms against 5.6 to 5.8 in 1 MB chunks and 5.7 to 5.9
  against 5.9 in 4 KiB chunks, and each of Datalog's workloads level. Those loops spend their time in their calls,
  not in bounds checks.
- **Rejected: labels with parameters** (load 3.6 to 6.6, three rounds in turn, against the grammar above). The
  lowerer compiled `(let K (lambda P1 ... (lambda Pn Inner)) E)`, where E applies K only to n arguments in tail
  position and K is in none of them, as a label after E: Inner reads its parameters from places of their own, in
  typed code a register of the kind every application gives, float, word or bits, and a slot otherwise, which E
  leaves alone; each application puts its arguments there in order and jumps, and Inner sees only the variables bound
  before the let, so a lambda whose free variable E binds again needs no copy either. In a value going to a slot or a
  register it went through an exit, as frozen alternatives do. `thaws` counted a label's body as tail position,
  `kind` and `exits` saw through labels to Inner, and a fixnum parameter carried the fact that it may be past the
  greatest fixnum, as a let bound to an unchecked sum does. A continuation small enough to copy was still copied. The
  grammar then made every rule in place a continuation, without its estimate of the copies' size and the value join
  past it. 134 lines of code in the lowerer, 70 in `emit.shen` and 64 in `registers.shen`, for 28 fewer in the
  grammar. A typed record whose kind, one of six alternatives compiled in place, is followed by a rest too long to
  copy parsed in 18.6 to 18.7 ns against 19.5 to 20.2; the options header, whose continuations are copied, in 15.0
  to 15.4 against 15.0 to 15.1; JSON decoded 1 MB in 5.39 to 5.48 ms against 5.40 to 5.65, and an HTTP head in
  1.57 to 1.60 µs against 1.59 to 1.60. No label was made in the kernel, the programs of `make bench` or the kernel's
  tests, Prolog included, where a let-bound lambda is copied or used otherwise; only grammars made them. About 5% on
  a grammar shaped for it, where the value join already worked, is not worth the code. A thaw is an application of
  no arguments: one mechanism for both kinds of label might cost less, and was not tried.
- **The first byte read once, kept** (load 2.9 to 3.7, three rounds in turn, against the grammar above). Where two
  or more of a rule's alternatives begin with a byte, a number or a string, the rule reads the byte at its position
  once, or -1 at the end of the input, and each of those alternatives compares that with its byte and goes on from
  the byte after; the others are tried as before, each in its turn. The chain of alternatives stays as it was, so
  their order holds and no code is copied, and a streaming read waits for the byte once, as the first alternative's
  test did. Rejected above under the old protocol, where each alternative was a value tested for -1 by the next, it
  now saves what each alternative skipped would test: the options header 14.6 to 15.0 ns against 15.0 to 15.1, the
  Router Alert values summed by a recursive rule 24.0 to 24.5 against 26.3 to 27.0, the typed record of six kinds
  18.3 against 19.3 to 19.6, JSON decoding 1 MB 5.20 to 5.33 ms against 5.37 to 5.69, and an HTTP head level, 1.57
  to 1.61 µs against 1.58 to 1.61. 32 lines of code for 10. The header's own function is now about 8.5 of its 14.7
  ns; its untyped entry, `buffer.check` out of line and the driver's call take the rest.
- **Tail-recursive rules as loops, kept** (load 1.5 to 2.4, three rounds in turn, against the commit before). A
  rule's alternative whose last item matches the rule itself, giving that match's value as its own or none, with no
  guard, where every alternative after it is `<end>`, `<e>` or nothing, guard-free, ends in a tail call: the call's
  result is the rule's, its value in the state already, and the lowerer makes the rule a loop. Backtracking past such
  a call could give nothing else: only the end matches `<end>`, so where the items before the call matched short of
  it those after fail there too, and where they matched at it the call's own reaches one of them, which matches; an
  alternative of `<e>` or nothing means the call cannot fail. The Router Alert values summed by `(<alerts> Acc)
  <alert> (<alerts> (fx+ Acc <alert>)) := <alerts>; <end> := Acc;` took 15.1 to 15.4 ns against 23.9 to 24.1, its
  accumulator in a register; the other rows, JSON and HTTP level. 14 lines of code for 1. `tests/grammar.shen`
  checks the shapes that become tail calls, and that one backtracking to another alternative, or with a guard after
  the call or on the end, does not, each with main's results, and `tests/grammar_stream.shen` such a rule read a byte
  at a time.
- **Rejected: a cheaper entry, two ways** (load 4.5 to 11, against the commit before). The header's untyped
  `.parse` took about 6 of its 15 ns: itself about 3, `buffer.check` called out of line about 2, the driver's call
  about 1. First, the JIT cached memory in a slot as well as a parameter, where an inlined loop reads through the
  slot and does not write it, working it out again after each write of the slot and after each call; typed entry
  points, compiled after their rule as above, took the rule in. The loop's reads were then one compare and one load,
  but the hand loop's driver, which takes `buffer.check` and its loop in, holds the same storage in three slots, so
  each parse worked out three caches, and their registers pushed words to the native frame: `.parse` took 16.5 to
  17.2 ns against 14.7 to 15.1, and the hand loop 8.7 to 9.0 against 6.9 to 7.3. 42 lines of C for 11. Second, in the
  grammar alone: an untyped `.parse` that checks the view and makes the state, then calls in tail position a typed
  function that takes the rule in, with the storage a parameter, which the JIT caches as it is. The same driver
  timed it 15.7 to 17.2 ns against 14.9 to 15.7: the untyped part, calling `buffer.check`, reading the view's fields
  and passing boxed arguments, costs what the typed part saves. What would remain is the JIT's: one cache for a
  storage held in several slots, worked out on entering the loop rather than at each write, without taking registers
  from the loop's words; by the report of compiled loops above, nothing else would use it.

## Checked ranges, option loops and lookahead (2026-11-20, Apple M3 Max)

- **Typed entry over a checked range.** Giving the rule storage, absolute bounds and reusable state
  kept the whole-range check and failure callback. With two options, five interleaved rounds at load
  2.2 gave 10.9 to 11.4 ns over storage and 14.9 to 15.4 through `.parse-at`. In five rounds near load
  3, checking an IPv6 packet once and using the typed entry took 63.4 against 63.0 ns for one extension
  header and 295.3 against 322.5 for eight. Checking once and still using `.parse-at` took 67.7 and
  325.4 ns. The gain depended on sharing the bounds check across parses.
- **Repetition and recursion.** With `main`'s compiler, the original annotated networking option
  rules ran boxed because recursive alternatives could retry after a later no-match. Matching one
  option per iteration produced register loops with cached storage. In seven interleaved rounds
  at load 2.6 to 2.7, the IPv6 Router Alert case took 50.8 against 66.0 ns (42.7 by hand), 19 options
  took 111.5 against 211.4 (91.4 by hand), and TCP SYN took 54.2 against 80.1 (54.7 by hand). Sharing
  the kind and length also helped TCP. Forcing tail calls in the original rules gave TCP a register
  loop and about the same SYN time. The forced-tail IPv6 rule ran boxed and took 57 ns for Router
  Alert and 179 ns for 19 options.
- **Smaller trials.** Sending `(* _)` directly to the end of a complete view cut TCP's 39-byte padding
  case from 52 to 42 ns and did little with three bytes. Proving progress took a 200-PadN scan from
  362 to 338 ns and made little difference on ordinary packets. A simpler skip comparison took
  329 ns and changed the failure for an untyped fractional count. A native load and byte swap per
  binary field slowed a loop over 60 pairs of fields from 171 to 205 ns. JSON and HTTP controls
  varied by a few percent. A TCP shortcut for an empty options range saved 9 ns in `read-segment`
  and 0.5 to 0.9% of wall time in simulated 128 KiB transfers.
- **Shared first-byte regressions.** An earlier empty alternative could complete a streaming match.
  Peeking for later literal alternatives first made that match fail on a read error or window limit.
  Deferring the peek until the first literal alternative was tried fixed that case. A guard that
  changed the byte and then failed still left the old byte for the next alternative. Disabling
  sharing passed both reproducers and the grammar and streaming suites. In three interleaved pairs
  at load 2.4, extending the deferred peek to fallback variables and wildcards gave no clear IPv6
  speedup. One extension header took about 60 to 63 ns and eight took 310 to 318 ns in the two
  steadier pairs.
- **Removed the shared read** (later the same day, load 2.76 to 2.91). Each alternative has its own
  input tests again and keeps its failure label. The mutation and streaming cases fail on the old
  compiler and pass with separate reads. `make test-libs` passes.
  A narrower trial shared a byte across adjacent one-byte literals whose only remaining test, if
  any, was a `require` over literals. The streaming version used separate reads. The trial found
  one such group in these libraries, JSON's `null`, `true` and `false` alternatives.
  Times are medians from seven interleaved rounds in sealed programs, in microseconds per decode or parse.

  | Workload | Old sharing | Separate reads | Narrow sharing |
  | --- | ---: | ---: | ---: |
  | JSON with 64 objects | 19.63 | 20.24 | 20.05 |
  | JSON with 192 literals | 3.62 | 4.09 | 3.91 |
  | HTTP request head | 1.59 | 1.57 | 1.61 |

  The narrow version recovered about 1% on the objects and 4.5% on the literal array. That gain
  was too small for the extra compiler code and separate complete and streaming paths.

## Rejected: a module's arities recorded before its sources load (2026-11-16, Apple M3 Max)

Scanning every source first would cost a second read and could miss macro-expanded definitions or names that
depend on a namespace introduced by an earlier source. There were no calls through `fn` into later sources in the
`source-deps` and `source-facts` examples. Ordering buffer's sources already reduced three million `copy!` calls
from 0.236 to 0.088 s (2026-11-17), so the loader keeps its single read.

## Typed modules (2026-11-17 and 19, Apple M3 Max)

Sealing only the module gave optimized field reads, while sealing `numbers` gave register arithmetic.
`(typed)` loads dependencies sealed and compiles the module under `(optimise +)`. Already-loaded dependencies
keep their mode and the caller's settings come back. A failed typed load unseals its own definitions to permit
retry. Tracking in the higher-level wrappers missed direct `shen-jit.install` calls. The shared runtime
installation path records names before publishing, and the retry tests cover all six definition forms while
keeping successfully loaded dependencies sealed.

**The libraries sealed wherever they load** (2026-12-03, Apple M3 Max at load 3 to 3.5, against main b3a4803d). A
typed module's calls into a module already loaded unsealed are not inlined, and `buffer` and `numbers` loaded
unsealed wherever an untyped library, `io` or `json`, loaded them first: `net/ipv4`'s checksum of a 1,500-byte
packet took 220 to 236 ns under `-m net/ipv4` and 801 to 821 where `-m buffer`, `-m io` or `-m json` came before
it, and a typed Myers search, under "Local Git repositories", 50% more. The loader now seals a library that comes
with Shen/JIT (`library?`) wherever it loads: 221 to 228 ns under each. Loading costs
the same, medians of nine alternated: `-m buffer` 25.2 → 25.2 ms, `-m io` 48.6 → 47.7, `-m json` 97.2 → 95.9,
`-m http/server` 130.7 → 127.8, `-m net/udp` 93.2 → 94.2, `-m git` 153.9 → 148.8. Untyped code over the libraries
gains from direct calls: 430 KB of JSON decoded and encoded 300 times, 2.69 to 2.88 → 2.45 to 2.67 s, five runs
alternated. A library's functions can no longer be redefined, as the kernel's cannot, which three tests did:
`tests/http_listener.shen` replaced `socket.readable?` with one that fails, and now spoils the server's count of
connections accepted before a waiting client is admitted, so the listener still closes its own socket; `tests/smt.sh`
and `tests/refine_contracts_refused.shen` replaced `buffer.length` to check that `refine` forgets what it knew of
it, which `tests/smt.sh` now checks is refused, and `tests/cli.sh` that `option` loads sealed.

## Module budgets and published rules (2026-11-17 to 19, Apple M3 Max)

- Each source starts its own inference count. Adding independent sources together had put `http/listener` and
  `process/io` above two million inferences with early struct outcomes. A descriptor can set the source limit,
  and caller counters and limits come back on success or failure.
- The innermost loading module owns each datatype registered through `shen.rules->prolog`. The existing load stack
  suffices after a nested load returns. A module publishes only its own rules that are still active at the end.
  `include` changes a source's scope and failed loads publish no rules. The tests cover private rules,
  nested loads and retries.
- Move the 27 handwritten HTTP clauses and eight communication and pipeline clauses to their owning modules.
  The rule-scope tests cover the resulting dependency boundaries.

## Shared library defaults and declarations (2026-11-19, Apple M3 Max)

Reuse `io.finish` for process and file cleanup, preserving the progress count on close failure after a successful
transfer. Share HTTP limit builders while keeping validation at each entry point. Group equal numeric signatures
in declaration order. Typed HTTP request, request metadata, streaming response and grammar clients each kept
their earlier counts at 7,146, 3,400, 3,640 and 12,663 inferences on one executable.

## Inference limits in typed sources (2026-12-12, macOS arm64)

After matching a result, three valid comparisons followed by a bad one gave the rule and
definition. With six valid comparisons the only diagnostic was `maximum inferences exceeded`.
Keep the search and the budget unchanged. The port's `load` and the module loader keep the
file name for the duration of a checked load. Only a failure from checking a form, before
evaluating it, gets the definition and current budget. A nested load restores the previous
file even on failure. `tests/declarations.sh` covers both loaders, a return to the REPL,
an ordinary type error and an evaluated expression raising the same text.

## Who records installed definitions (2026-12-17, Apple M3 Max, macOS arm64)

The module loader restores the enclosing definition log on exit and unseals
the current module's names on failure. Tried recording names after installation
in Shen's eval-kl alone. The typed retry test left its ordinary and KLambda
definitions unsealed, but the native definition, direct install and two foreign
definitions stayed sealed. Retry failed on the native name. A post-install log
can also fail to allocate after the definition is visible. Keep the common
recording point in program_install before publication.

Tried passing two stable global slots through the VM, reserved at startup for
the module's log and source marker. This introduced eager reservation and
another initialization path. Keep the existing scoped globals. Use one lookup
for optional slots across startup, installation and tracing. It neither interns
an absent name nor numbers an existing one. A reserved slot remains available
even while unbound.

Against separate lookups, twelve rotations gave paired median changes for the
reserved slots and the shared lookup of −0.30% and +0.04% on the module tests,
−0.01% and +0.34% loading HTTP response. With source paths enabled, the same
comparisons were +0.29% and −0.16%, +0.99% and −0.05%. All three had identical
peak occupied heap in each workload without collection. All 92 module checks
passed with both C alternatives.

Kept the same lookup for host initialization and shen_global. Callers that
need a slot even for a new name use reserve_global_slot, which may collect.
The C API still reports the same absent value for an unnumbered name and
an unbound slot. Tests cover both and a bound name after collection.

## Closed builds of large functions (2026-12-25, Apple M3 Max, macOS arm64)

The Shen/0 closed build keeps facts about 256 captures of a closure, and
ended without a message when one had more, where the C one built it. Treat
the rest as unknown. The property table is still looked for in every
capture, and a name that comes from an unknown one is refused with the
usual message. A function whose labels times slots pass 2^24 is still
refused, now with a reason.

## Libraries read without stlib's system names (2026-12-26, Apple M3 Max, macOS arm64)

17 of the 71 modules in `lib/` failed to load in `shen-jit-stlib`: `find` in
nine, `count` in seven and `trim` in `git`. stlib makes its exports system
functions, and a namespace leaves a system name as it is, so a library's own
definition was of stlib's function. A `shadow` line fixes one name in one
file, which is how earlier clashes went, but nothing tells an author that a
new name needs one, and stlib can add names.

`tools/stlib.shen` now records the 197 names that installing stlib adds, and
the loader takes them off the system names while a library that comes with
Shen/JIT loads. They come back for a program's own module that a library
requires, and when the load ends or fails. Only those names change, since
`numbers` makes system functions itself and they must stay. The list changes
where the innermost module's kind does, so a library's own requirements cost
nothing more, and the default executable has no names to hide: loading
`regex` and `http/server` runs as many instructions as before.

`tests/stlib-modules.sh` loads each module in a process of its own, four
seconds in all, and checks stlib's three functions afterwards. Leaving the
names hidden after a failure, hiding them from every module and putting the
old list back each fail it. 23 of the libraries' test commands also gave the
same results in both executables.

### Rejected: a `shadow` for each name instead (2026-12-27)

With the hiding turned off, a `shadow` in each of the 13 files that define one
of stlib's names was enough for all 71 modules to load, yet `git.init` failed
with `invalid ref name "refs/heads/main"`. `git/bytes.shen` defines `prefix?`,
and `git/repository.shen`, which only calls it, silently got stlib's, which
compares lists and is false for strings. Nine more of the library's files call
names that `bytes.shen` defines. Shadowing them there too, 22 files in all,
makes its tests pass.

So loading every module does not show that a `shadow` is missing, and most
suites run only in the default executable. Hiding the names gives a library
the same system names in both, so what those suites check holds beside stlib
too. In exchange the loader has two short functions; it saved and restored
which kind of module is loading before that.
