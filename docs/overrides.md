# Kernel overrides

Every kernel function that Shen/JIT replaces, in `src/port/`, and why. Stage 0 leaves out a kernel `defun` that the port also defines. Nothing
is overridden just because another port does it: each entry was measured, and [development-log.md](development-log.md) has the numbers. Keep this current with each change.

`make test-overrides` runs each of them beside the kernel's definition, from the KLambda, over generated values, except for `shen.read-evaluate-print`, `shen.toplevel-display-exception` and the launcher's `shen.x.launcher.main`, `shen.x.launcher.eval-command-h`, `shen.x.launcher.help-text`, `shen.x.launcher.script-command`, `shen.x.launcher.launch-shen` and `shen.x.launcher.eval-string`, which `tests/cli.sh` covers; `shen.rules->prolog`, whose module ownership behavior `tests/modules.shen` covers; `load`, `shen.check-eval-and-print`, `shen.work-through` and `shen.input-h+`, which typecheck and evaluate, as `tests/typed.shen`, `tests/smt.sh` and the kernel's tests run them; `eval`, `shen.execute-store-arity`, `shen.initialise-arity-table`, `update-lambda-table` and `shen.update-lambda-table/precompiled`, which change the program, as a check must not; `shen.track-function` and `untrack`, covered by `tests/cli.sh`; and `arity`, which reads the arities kept beside function cells, where the kernel's reads the property vector, which holds none. Where they differ on purpose, `o.known` in `tests/overrides.shen` says how and why.

The [kernel manifest](../src/port/kernel/manifest.shen) groups changes by purpose.
For example, [the REPL](../src/port/kernel/repl.shen) handles interrupts and traces,
and [Prolog](../src/port/kernel/prolog.shen) uses native variables and binding vectors.
[Loading](../src/port/kernel/loading.shen) and [definition handling](../src/port/kernel/definitions.shen)
replace one expression each in `load`, `rules->prolog` and `shendef->kldef-h`, keeping
the surrounding kernel code. Complete replacements use `override` and a Shen `define`.
[Runtime helpers](../src/port/shen-jit.kl) implement the operations specific to the port.

The [launcher changes](../src/port/launcher/changes.shen) apply to the pinned kernel's
`extensions/launcher.shen`. They add rules for module loading and building executables,
replace the script load expression, and supply new definitions for error handling, evaluation
and help. With `--only-changed`, the port emits just the changed functions and the new
helper. Stage 0 keeps all other definitions from the kernel.
See [Updating composed overrides](building.md#updating-composed-overrides).

## Also overridden by Shen/Scheme

The functions that Shen/Scheme 0.54 replaces in its `src/overrides.shen`, with what Shen/JIT does.

| Function | Shen/Scheme | Shen/JIT | Decision |
| --- | --- | --- | --- |
| `hash` | Chez `equal-hash` | runtime primitive (`shen-jit.hash`) | Done |
| `shen.dict`, `shen.dict?`, `shen.dict-count`, `shen.<-dict`, `shen.dict->`, `shen.dict-rm`, `shen.dict-fold` | Chez hashtables | runtime dictionaries, with the kernel's tag at index 0, so the kernel's `shen.dict?` still works | Done |
| `shen.dict-keys`, `shen.dict-values` | native | the kernel's, over the port's `shen.dict-fold` | Fine as is |
| `vector` | native | the port's: `absvector` already fills with `(fail)` | Done |
| `@p` | native | `shen-jit.absvector3`, inline | Done |
| `variable?`, `symbol?` | native name analysis | runtime primitive, by the kernel's rules for names | Done |
| `shen.analyse-symbol?` | native | the kernel's | Not needed: its only caller is `symbol?` |
| `shen.pvar?` | native | `shen-jit.pvar?`, inline: a mask and a compare | Done |
| `integer?` | Chez `integer?` | a primitive, inline for fixnums | Done |
| `not`, `boolean?` | native | the kernel's, small enough to inline | Not needed |
| `shen.numbyte?`, `shen.byte->digit` | native | the kernel's `shen.digit?` and `shen.byte->digit`, small enough to inline | Not needed |
| `pr` | writes the string at once | One `shen-jit.write-bytes` reads directly from the string. The kernel uses `write-byte` and `pos` under a handler for each byte | Done |
| `read-file-as-bytelist`, `read-file-as-string` | native | runtime primitive (`shen-jit.read-file`) | Done |
| `char-stream?`, `read-unit-string`, `write-string` | no character streams | the same | Done |
| `input+` | `shen.input-h+` | the port's | Done |
| `shen.push-factorised-branch`, `shen.eval-factorised-branch` | its own factorised compilation | none | Not applicable: Shen/JIT factorises with the kernel's `shen.factor` |
| `unwind-types`, `toplevel-display-exception`, `show-exceptions?`, `interactive-error?` | error display with Chez conditions | the port's `shen.toplevel-display-exception` prints backtraces | Done where it applies |

`shen.prolog-vector` is overridden below to pool and reuse vectors across queries; the collector also handles large Prolog vectors (80 KB by default, and vectors of 32K words or more) by skipping repeated pointers and keeping large vectors apart, uncopied.

## Overridden by Shen/JIT only

| Function | Why |
| --- | --- |
| `shen.rules->prolog` | Records a successfully compiled datatype as belonging to the module whose sources are loading, including redefinitions on retry; `include` does not transfer ownership. Covered by `tests/modules.shen` |
| `shen.lazyderef` | `shen-jit.deref`, inline along a chain of variables, of which nearly every one is a single step |
| `shen.input-h+` | What `input+` reads is typechecked through `shen-jit.typecheck`, as each form that `load` and the REPL read is, so that a library around the check, as `refine`, sees it too |
| `shen.lzy=`, `shen.lzy=!` | Closure-free unification keeps a trail whose tail is the first bound variable. A single binding allocates no pair. `shen.lzy=!` avoids `=` on two lists. `tests/prolog-unify.shen` checks both unifiers against the kernel's |
| `<-vector` | The kernel's body is over the inliner's limit of 15 nodes. Split into `<-vector` and `shen-jit.vector-element`, both inline, so a failing `<-address` happens in the caller, where a quiet handler catches it with a jump. Same checks, order and messages |
| `shen.misc?` | The reader asks it about every byte of a symbol that is not a lowercase letter; the kernel's is an `element?` over 19 codes. The same codes as ranges, with non-numbers false as before |
| `get` | Looks the dictionary up once, and builds no message under a handler that ignores it |
| `tuple?`, `vector?`, `shen.+vector?` | One inline test each, without the kernel's `trap-error`. `shen.+vector?` is split so that it inlines into vector patterns, a value that is not a vector failing without a call |
| `shen.+string?` | Behind string patterns: tests the type before comparing with `""`, where the kernel's compares first; the same answer for every value |
| `fn` | Makes a name's lambda form the first time it is asked, from the arity, and keeps it: compiled in the builder, and in an isolate, which cannot evaluate, a curried closure from a template whose last call reads the name's function cell (`shen-jit.function`), so a redefinition is seen. A name with no arity and a lambda form keeps that form |
| `arity`, `shen.initialise-arity-table`, `shen.execute-store-arity` | Arities are kept beside function cells, outside the heap, where an isolate finds them without the builder's property vector |
| `update-lambda-table`, `shen.update-lambda-table/precompiled` | Record the arity and take any lambda form away, for `fn` to make again; the second still runs its adapter's factory, so its errors are seen |
| `shen.track-function`, `untrack` | Redirect and restore open calls without replacing the function. See [Tracing calls](cli.md#tracing-calls). |
| `eval` | Refuses in an isolate, before it would reach the builder's globals; otherwise the kernel's |
| `read-file` | Reads the file as a string and starts the string reader after any leading `#!` line. The list grammar retries from that same offset. File errors and macro expansion stay outside the reader error handler |
| `read-from-string`, `read-from-string-unprocessed` | Scan the string by byte offset. Read decimal integers of up to 18 digits directly, with an optional sign. Use the kernel grammar for other numeric runs and escaped strings. Retry the full grammar for nested comments or incomplete input to preserve backtracking, errors and residue |
| `shen.str->bytes` | Reads the string backwards by byte index to build a byte list without copying the string |
| `shen.make-prolog-variable`, `shen.deref`, `shen.bindv`, `shen.unwind` | A variable is an immediate value holding its binding's offset, so these use `shen-jit.pvar` and `shen-jit.pvar-offset` |
| `shen.newpv` | `shen-jit.newpv` inlines the work of `shen.ticket-number`, `shen.make-prolog-variable` and `shen.nextticket` for one variable. The lowerer uses `shen-jit.reserve-pvars` for consecutive clause variables |
| `shen.prolog-vector` | Takes a vector that an earlier query gave back, if one has the size `(prolog-memory N)` gives now, with its next offset set back to 2, and makes one only otherwise. The lowerer gives a query's vector back when it ends ([bytecode.md](bytecode.md)). What an earlier query left above the offset is never read, since making a variable stores its binding |
| `shen.gc` | On a `false` result, `shen-jit.gc` decrements the current ticket inline. For a group of clause variables, the lowerer emits `shen-jit.gc-pvars` to subtract the number reserved in one step |
| `shen.<-out`, `shen.hds=?` | Small enough to inline into their callers across the kernel, 59 and 35 functions, and into user `defcc` code |
| `shen.<strcontents>` | Writes ordinary bytes into a growing buffer. The kernel's `shen.<strc>` handles possible `c#` escapes and non-byte inputs. Leaves the closing quote for the caller |
| `shen.<sym>`, `shen.<alphanums>` | Measure the run of symbol bytes and copy them into one buffer. Only the first rule requires an initial alphabetic or punctuation byte |
| `shen.<s-exprs1>`, `shen.<s-exprs2>` | Return the result of `shen.<s-exprs>` directly, avoiding two new cons cells for the same input remainder and output |
| `shen.<shortnatters>`, `shen.<whitespaces>`, `shen.<digits>` | Loops over a run of bytes, where the kernel's rules call a rule and build a parse result per byte. Same results, including where a comment ends at a tab |
| `shen.beta` | Substitute directly through the first 32 children before using `map`. Keep shadowed lambdas and the body of a shadowing let, substituting only in its value |
| `shen.source-macro-walk` | With source handlers registered, visit up to 32 children directly before using `map`. Preserve registered forms and give the macro fresh lists in the same order |
| `map`, `shen.map-h` | Apply the function left to right, two elements per call. Build the first 64 output pairs directly and use the tail loop and reverse for the rest |
| `remove` | Copy up to 64 initial nonmatching elements directly. At the first match, pass the matched value and the remaining input to the kernel helper |
| `shen.proc-nl`, `shen.insert-h` | Scan by byte offset. Allocate a newline buffer only on the first `~%`. Pass the suffix after the first `~A`, `~R` or `~S` to the kernel’s `shen.app` |
| `append` | `shen-jit.append` copies the first list in a runtime helper, in one pass straight into the free space, and keeps the copy by moving the heap pointer once the list proves proper; the empty list stays inline. Same error for a list that does not end in `[]` |
| `shen.update-lambdatable` | Reading a definition made its lambda form at once, one compilation per definition. `fn` makes it when first asked, so most are never made; the port only takes away a form made for an old arity. `shen.*gensym*` still moves by the arity, so later gensyms are as before. `shen.lambda-entry` still makes forms at once; it is rare |
| `shen-jit.eval-kl` | Returns anything but a list as itself, without lowering it: `load` evaluates what each `define` returns, `(fn F)`'s printer, which compiled a throwaway expression per definition. Refuses in an isolate |
| `shen.<atom>` | Tries the number rules only when the first byte is a digit, `-`, `+` or `.`, the only bytes any of them can start with |
| `shen.record-kl` | Puts a name without a `shen.source` property straight on `shen.*userdefs*`, instead of an `adjoin` over every definition, and records no `shen.source` for what a library in the installation's `lib/` defines |
| `shen.shendef->kldef-h`, `shen.record-and-evaluate` | Evaluate what `define` produced factorised, keeping `ps` as written: as with `(factorise +)`, a shared guard runs once and a vector's first element may be read early ([semantics.md](semantics.md), section 10). Under `(optimise +)`, the definition `shen.work-through` has just typechecked is evaluated with the kernel's type annotations |
| `shen.compute-integer`, `shen.compute-fraction-h`, `shen.compute-E` | Number reading as Shen/Scheme reads numbers: `8.0` reads as the integer 8, and literals beyond the fixnum range become the nearest float instead of overflowing ([semantics.md](semantics.md), section 3) |
| `shen.read-evaluate-print`, `shen-jit.repl-read` | Backtraces, ending the process at end of input, or returning to the host that embeds it, and each input starting at a load depth of 0, as a load that raised leaves it as it was |
| `shen.x.launcher.main` | Exit status 1 after an error or an unknown argument |
| `shen.x.launcher.eval-command-h` | `-m NAME` or `--module NAME` loads a module (docs/modules.md) |
| `shen.x.launcher.help-text` | Lists `-m`, `script` taking a descriptor, and `build` |
| `shen.x.launcher.script-command` | `script FILE.shenmod` loads that module (docs/modules.md). Plain scripts support optional definition tracking |
| `shen.x.launcher.launch-shen` | A `build` command, which makes an executable from a module's descriptor |
| `shen.x.launcher.eval-string` | Evaluates every form that its text reads as and gives the last value, where the kernel's evaluates the first alone: `defstruct` reads as several definitions, so `eval -e` installed only its printer |
| `shen.sysfunc?`, `shen.internal?` | Reading code in a namespace or package asks of each symbol whether it is one of the shen package's external symbols, some three hundred, and one of the namespace's exports, each with `element?`. `shen-jit.element?` answers from a dictionary of the last list of more than eight that each was asked about, kept with the list, so that another list, as `systemf` and `put` make, gets another dictionary, or adds to it where the old list is its tail. Anything but a symbol, a short list and one that does not end in `()` go to `element?`. `shen.internal?` tests what the kernel's does, in the order that rejects most soonest: a symbol that is not a variable, as nothing else is internal, then the external symbols, which hold most of the rest, then the exports. So it answers false where the kernel's raises, on an export list that does not end in `()`, and with no external symbols, as in an isolate, where the kernel's raises for any other symbol, it raises for an export too |
| `shen.lookupsig`, `shen.declare-with-signature`, `destroy` | Typechecking looks up the signature of each function called in the list `shen.*sigf*`, and each declaration copied that list to add at its end. A dictionary kept with the list, `shen-jit.*signatures*`, answers for that same list only: any other, as `type-errors` sets for a while, is searched, and the next declaration makes a new dictionary. A new name goes in front, so the list's order differs from the kernel's |
| `load` | Keeps the file name available during type checking and restores it after a nested load or an error. Optionally marks definitions for source backtraces |
| `shen.check-eval-and-print` | Takes back the types a checked load declared when one of its forms raises through `shen-jit.on-error`, which keeps the error's backtrace, where the kernel raises it again itself. |
| `shen.work-through` | Reports the definition, file when available and active limit if a form exhausts the inference budget. Names the definition it evaluates after typechecking it, so that under `(optimise +)` `shen.record-and-evaluate` compiles it with the kernel's type annotations, and only it. Suppresses inferred type reports when evaluating module sources. Checks through `shen-jit.typecheck`, which a library may stand around with `shen-jit.*around-typecheck*`, and evaluates the form that gives |

## Candidates found by profiling

Neither is overridden, and each would need its own measurement before any change.

| Function | Where it shows | Assessment |
| --- | --- | --- |
| `shen.undefined-f?` | Looks for a name in the shen package's external symbols with `element?`, as `shen.sysfunc?` did, but only for a call to a name with no arity | Does not show in a profile of loading `datalog`. `shen-jit.element?` would do for it too |
| `element?` | 10% of n-queens | Already a loop in registers: nothing to gain from an override |
