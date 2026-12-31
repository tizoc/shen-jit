# Shen/0

Shen/0 is a statically checked subset of Shen for systems programming. The compiler lives in
[`tools/shen0/`](../tools/shen0/README.md), runs on hosted Shen, checks types, borrowing and service
permissions, and writes native ARM64 or x86-64 executables and shared libraries directly, with no C
compiler, linker or external code generator in the build path.

The `/0` reflects both what it is and where it sits:

- **Zero runtime of its own.** A Shen/0 program runs without an interpreter, garbage collector or
  managed heap unless it implements them itself.
- **Layer 0.** It is the ground-floor layer that full Shen/JIT is built on. The production runtime
  in [`src/runtime/`](../src/runtime/README.md) (its collector, whole-function JIT, isolates, FFI and
  launcher) is written in Shen/0.

Shen/0 is still experimental and is currently focused on building Shen/JIT itself.

## A complete program: counting lines

Shen/0 source files use `.shen0`. This program
([`lines.shen0`](../tools/shen0/examples/lines/lines.shen0)) counts lines on standard input, like
`wc -l`:

```shen
\\ Print how many lines standard input has, as wc -l does.
(namespace lines
  (export run))

(constant newline 10)
(record total (lines : usize))

(define newlines {(slice u8) --> usize --> usize --> usize}
  Bytes I N -> N where (>= I (length Bytes))
  Bytes I N -> (newlines Bytes (+ I 1) (+ N 1)) where (= (at Bytes I) #newline)
  Bytes I N -> (newlines Bytes (+ I 1) N))

\\ io.chunks lends each chunk to add. Returning 1 asks for the next.
(define add {(ref total) --> (slice u8) --> i32}
  Total Chunk ->
    (do (total.lines-> Total (newlines Chunk 0 (total.lines Total)))
        1))

(define print {usize --> i32}
  N -> (let _ (if (> N 9) (print (quot N 10)) 0)
            Digit (stack-bytes 1 [(u8.truncate-usize (+ 48 (rem N 10)))])
         (io.write 1 (read-only Digit))))

(define run {i32 --> i32}
  Input ->
    (let Total (stack-record total)
         Status (io.chunks Input (add Total))
      (if (= Status 0)
          (do (print (total.lines Total)) (io.write 1 (bytes "c#10;")))
          Status)))
```

- `newlines` is ordinary Shen: clauses, guards and a tail call, which compiles to a loop. `+`, `-`
  and `*` on machine integers trap on overflow by default, and the compiler drops the check whenever
  it can prove overflow is impossible: here `(+ I 1)` is proved safe by the view-length guard and
  `(+ 48 (rem N 10))` by the remainder's range, so neither emits a trap, while `(+ N 1)` keeps its
  overflow check. Use `wrap+`, `wrap-` and `wrap*` when modular wrapping is intended.
- `(namespace lines (export run))` exposes `lines.run` and keeps `total`, `newlines`, `add` and
  `print` private. `#newline` is a named compile-time integer typed from its context.
- Nothing is allocated on a heap. `Total` is a zeroed record on the stack, passed by `(ref total)`,
  and `io.chunks` reuses one 64 KiB buffer.
- `io.chunks` lends each `Chunk` to `add` as a read-only `(slice u8)` that cannot outlive the call.
  The compiler specializes the read loop for `(add Total)`, so there is no closure.
- Every access to a view needs a compile-time proof that it is in bounds. Here the first guard proves
  `(at Bytes I)` (and elides the overflow check on `(+ I 1)`). With `>` in place of `>=` the
  program does not compile:

  ```text
  in lines.newlines: unproved byte access [at Bytes I], need (usize.< index (length view))
  for this same index and view
  ```

Startup and the services a program may use depend on the platform, so each has a small entry file
with `main`. For Linux it is [`lines-linux.shen0`](../tools/shen0/examples/lines/lines-linux.shen0):

```shen
(define main {i32 --> usize --> i32}
  _ _ -> (lines.run 0))
```

A manifest, [`lines-linux.program`](../tools/shen0/examples/lines/lines-linux.program), joins the two
files and declares the capabilities the program needs: reading in chunks and writing output:

```shen
(program app)
(linux chunks file-out)
(source app "lines-linux.shen0" lines)
(source lines "lines.shen0")
```

From a checkout with `build/shen-jit` built, compile it on Linux ARM64 and run it:

```sh
build/shen-jit script tools/shen0/compile.shen --program linux-arm64 \
  tools/shen0/examples/lines/lines-linux.program /tmp/lines
chmod +x /tmp/lines
/tmp/lines < README.md
```

On macOS ARM64, sign the output before running it:

```sh
build/shen-jit script tools/shen0/compile.shen --program macos-arm64 \
  tools/shen0/examples/lines/lines-macos.program /tmp/lines
chmod +x /tmp/lines
codesign --sign - /tmp/lines
/tmp/lines < README.md
```

Any host can compile for any target. The other two are `linux-x86-64`, with the same Linux manifest,
and `windows-x86-64`, with `lines-windows.program`. The Linux executables take about 2 KB, or under
1.5 KB with `--strip`, and link no C library.

When a check such as integer overflow fails, the program stops with a trap and prints nothing. The
executable names its functions, so a debugger or a crash report shows which one trapped, or its
caller if it was inlined. `--strip` leaves the names out.

Add `--report` before the target to print inlining and function sizes, or run
`tools/shen0/analyze.shen` to inspect reachability and effects. A program that needs no services can
be a single file, compiled without `--program`, such as
[`choose.shen0`](../tools/shen0/examples/choose.shen0).

## What sets Shen/0 apart from C

Shen/0 is not a thin S-expression wrapper over C. Its syntax, type rules and compiler analyses are
built around Shen idioms (pattern matching, clauses, macros and whole-program checking) while
emitting direct machine code with no garbage collector.

### Slice pattern matching without allocation

Streaming byte transformations can be written in recursive Shen list syntax over `(slice u8)` and
executed into an explicit destination `(span u8)` with `into` (this syntax defines `into` producers
rather than general list pattern matching on slices):

```shen
(define normalize {(slice u8) --> (slice u8)}
  [] -> []
  [13 10 | Xs] -> [10 | (normalize Xs)]
  [X | Xs] -> [X | (normalize Xs)])

(define status {(result.t (i32 * (span u8))) --> i32}
  (:ok Written) -> (if (= (length Written) 2) 42 7)
  (:err Code) -> Code)

(define main {i32 --> i32}
  _ ->
    (let Input (stack-bytes 3 [13 10 65])
         Output (stack-bytes 3)
      (status (into Output (normalize Input)))))
```

There are no intermediate lists, recursive stack frames or hidden copies: `into` compiles `normalize`
into a single byte loop writing directly into `Output` and returns an explicit
`(result.t (i32 * (span u8)))` (Shen/0 has no exceptions or unwinding), where `Written` is a scoped
span over just the initialized prefix.

A function with several such steps can pass the first error on with `let-ok`, which binds what each
success holds and returns the error of the first failure without running the rest:

```shen
(define total {(slice u8) --> (result.t (i32 * i32))}
  Input ->
    (let Lines (stack-bytes 8)
         Shifted (stack-bytes 8)
      (let-ok Clean (into Lines (normalize Input))
              Moved (into Shifted (map (fn shift) Clean))
        (if (< 1 (length Moved)) (ok (i32.from-u8 (at Moved 1))) (err 7)))))
```

`do` refuses to drop a result or a boolean, so a failure is not ignored by accident. Write
`(let _ (try-it X) Body)` to ignore one on purpose.

[`crc.shen0`](../tools/shen0/examples/crc/crc.shen0) puts both to use to print the CRC-32 of a file.

The alias checker also reasons about overlap. Because `normalize` consumes at least as many bytes as
it writes, **in-place** transformation `(into Input (normalize Input))` compiles cleanly. By
contrast, mapping a byte function in place with `(into Buf (map (fn upper) Buf))` is rejected at
compile time instead of silently aliasing or allocating a copy:

```text
in main: cannot prove separate input and output storage or safe overlap for into
```

### Lifetimes, bounds and SMT proofs

Without a garbage collector, Shen/0 relies on lexical scopes and compile-time proofs to rule out
dangling views, leaked descriptors and silent out-of-bounds reads:

- **Scoped borrows and cleanup.** Views (`(slice T)`, `(span T)`) and references
  (`(ref T)`) stay confined to the scope of the stack buffer, record or arena that owns them.
  Resources follow the same lexical pattern: `io.with-input`, `io.with-output`, `arena.with` and
  `region.with` lend handles to a callback and release them on every exit path (see
  [`copy.shen0`](../tools/shen0/examples/copy/copy.shen0)). Trying to return a view of stack memory
  fails compilation:

  ```shen
  (let View (let Buf (stack-bytes 4 [1 2 3 4]) (read-only Buf))
    (if (> (length View) 0) 0 1))
  ```

  ```text
  in main: a stack view cannot leave its lexical scope
  ```

  A function can return a view of one of its inputs. Name the possible
  sources in its signature and list them in `{borrows ...}`. The result
  stays within the shorter lifetime. Check its length before indexing it.

  ```shen
  (define pick
    {Left : (slice u8) --> Right : (slice u8) --> boolean --> (slice u8)}
    {borrows Left Right}
    A B Flag -> (if Flag A B))
  ```

- **Checked arithmetic and proved indexing.** `+`, `-` and `*` trap on integer overflow instead of
  wrapping silently, with traps elided automatically when flow facts or bounds prove them safe
  (such as `(+ I 1)` under `I < (length Bytes)` or `(- (length Bytes) I)` under
  `I <= (length Bytes)`). A trap ends the process with a signal and no message, so input that can
  legitimately be too large needs its own check ([an example](#shared-libraries)). `(at View I)`
  requires a compile-time bounds proof. Unsigned `quot` and `rem` accept
  a divisor guarded against zero, as in `(if (= D 0) 0 (quot N D))`. Signed division needs
  a nonzero literal divisor and proof that the quotient fits.
  For two `usize` values, `(usize.mul-high X Y)` gives the upper 64 bits of their unsigned
  128-bit product and `(wrap* X Y)` gives the lower 64 bits.
  `(usize.bswap X)` reverses the eight bytes of a `usize`, for example
  to change the byte order of a 64-bit field.
- **Preconditions on direct calls.** A helper can use a bound that its caller
  has already checked. Label the inputs in the signature, then name those
  labels in `{requires ...}`. The clause can choose different names.

  ```shen
  (define byte-at {B : (slice u8) --> I : usize --> u8}
    {requires (< I (length B))}
    Bytes K -> (at Bytes K))
  ```

  A caller can write `(if (< I (length B)) (byte-at B I) 0)`. For an unsigned
  divisor, use `{requires (> D 0)}`. Every call must prove every predicate
  at compile time. Keep external entries and callbacks unconditionally
  callable and check their inputs before calling these helpers.
- **Guarantees on return.** Label the result to let the caller rely on a
  fact proved by the helper. Each return path must establish it.

  ```shen
  (define positive {usize --> R : usize}
    {ensures (> R 0)}
    N -> (if (= N 0) 1 N))

  (define divide {usize --> usize --> usize}
    X Y -> (let D (positive Y) (quot X D)))
  ```

  The bound result `D` is safe to use as a divisor. An index helper can
  likewise promise `{ensures (< R (length B))}` for a named input view.
- **Finite sets.** A helper can promise `{ensures (one-of R 2 4)}`.
  Bind its result to pass it to a function with
  `{requires (one-of N 1 2 4 8)}`. Both possible results are allowed.
  The receiving function can divide by `N` without an extra guard
  because its set excludes zero. Addition, subtraction and multiplication
  by a literal also carry this information. If a width is 4 or 8,
  `(wrap+ Width 16)` is 20 or 24 and can serve as a divisor.
  [`wav.shen0`](../tools/shen0/examples/wav/wav.shen0) describes a WAV file with such helpers. Without
  its test for a sample rate of zero, it does not compile.
- **Proof-checked SMT elimination.** Passing `--smt` asks Shen/JIT's own SMT solver
  ([Integer formulas](smt.md)) to prove additional bounds and overflow checks during lowering. For
  example, under `--smt` both overflow checks in `offset` below are proved unreachable and dropped:

  ```shen
  (define offset {usize --> usize}
    N -> (if (< N 1000) (+ (* N 8) 1) 0))
  ```

  The compiler independently verifies the solver's UNSAT proof before dropping any check.

### Zero-cost specialization and checked jump tables

Higher-order helpers specialize at compile time, whether passing `(add Total)` to `io.chunks` or a
function `(fn dec)` to a loop ([`specialize.shen0`](../tools/shen0/examples/specialize.shen0)), so
abstraction carries no heap closure or indirect call.

For dense integer dispatch, `jump-table` accepts `one-of` and `in-range` guards, checks at compile
time that keys are disjoint and dense enough, and emits one range-checked native jump table:

```shen
(enum op move const call call-value add sub mul)

(define charge {usize --> usize --> usize}
  Op Base ->
    (jump-table Op
      #op.move -> Base
      X -> (+ Base 8) where (one-of X #op.call #op.call-value)
      X -> (+ Base 2) where (in-range X #op.add #op.mul)
      _ -> 0))
```

### Nominal layouts and namespaces

Systems code often passes raw addresses around as integers. With the `layout` and `vm-memory`
services (under `--unsafe`, described below), `(layout ... words ...)` defines a distinct nominal
`(handle ...)` type, typed field accessors and `#type.field` word offsets that compile to direct
loads and stores while stopping a caller from mixing up two record kinds:

```shen
(linux layout vm-memory)

(namespace header
  (export block)
  (layout block words size next))

(namespace app
  (import (header block))
  (define total {(handle block) --> usize}
    B -> (+ (block.size B) #block.words)))
```

Namespaces control source visibility across files, with selective imports such as
`(import (header block))`. Exporting a name never forces it into the binary: after checking every
definition in the program, the compiler drops every function that entry points and callbacks cannot
reach.

### Compile-time metaprogramming in Shen

Because the compiler runs in Shen, a `.shen0` file can opt into pure hosted Shen macros instead of a
text preprocessor:

```shen
(host-macros "helpers.shen" (unless on-false))

(define main {i32 --> i32}
  N -> (unless (= N 0) 42))
```

where `helpers.shen` is an ordinary hosted Shen namespace:

```shen
(shen.x.namespace demo
  (export on-false)
  (define on-false [_ Test Body] -> [if Test 0 Body]))
```

Host macros operate on real S-expressions, can splice multiple top-level declarations with
`[forms ...]`, and ignore ambient REPL macros. Their expanded output still goes through namespace
resolution, typechecking and borrow checking.

## How it differs from ordinary Shen

Shen/0 keeps Shen's syntax, pattern matching and type annotations, while restricting every form to
something with a direct native representation. Arbitrary Shen runs only in the compiler, never in
the generated binary.

A [template](../tools/shen0/spec.md) is checked against its declaration
before the compiler specializes it. In `{A --> (A --> B) --> B}`,
the callback can consume a value of type `A`. Adding two such values
requires a more specific signature, even when every caller uses `i32`.
Use `{i32 --> (i32 --> B) --> B}` for that operation.

| Area | Ordinary Shen | Shen/0 |
| --- | --- | --- |
| Values | Tagged heap values, lists, bignums/floats | Fixed-width integers (`i8`..`u64`, `usize`), `word.t`, `boolean`, `float`, `(result.t (E * A))` |
| Memory | Managed heap with garbage collection | Stack buffers, records (`record`), word/byte `layout`s, arenas and scoped views (`slice`, `span`) |
| Errors | `trap-error` and catchable exceptions | Explicit `(result.t (E * A))` values; checked overflow and dynamic bounds failures trap |
| Safety | Runtime tag and bounds checks | Compile-time type, scope, alias and borrow checks, plus proved bounds (and optional `--smt`) |
| OS access | Primitives and loadable FFI libraries | Explicit platform service headers; code can only call services it requests |
| Compilation | Whole-function baseline JIT at runtime | Ahead-of-time whole-program checking, specialization, pruning and ELF/Mach-O/PE emission |
| Dynamic features | `eval`, runtime closures, REPL macros | None at runtime; explicit deterministic `(host-macros ...)` at compile time |

Current compiler limits are modest by design: at most 512 KiB of code and literals per image,
256 KiB of static storage, 256 bytes per stack buffer or `stack-record`, no runtime closures, and
slice list patterns restricted to `into` producers.

## Capabilities, analysis and `--unsafe`

A Shen/0 program cannot touch the operating system implicitly. Every OS capability (files, arenas,
regions, workers) must be named in its platform header, and `tools/shen0/analyze.shen` computes
the whole-program call graph, reachability and effects via Datalog, enforcing rules such as keeping
forbidden effects out of worker threads.

The compiler proves what it can see: types, the lifetime of views and arenas, and the bounds of every
access through a view. Some services do what it cannot check, such as reading and writing any address
(`vm-memory`), calling C (`ffi`), or making direct system calls and running generated code on Linux
(`raw-linux`, `jit`). A program must name each of these in its header, and the compiler refuses them
without `--unsafe`:

```shen
(linux layout vm-memory)
```

The flag turns no check off. Under it, an unproved index into a view or a handle to the wrong kind of
record is still a compile-time error. What it leaves to the programmer is that an address given to
such a service is valid, in range and still live.

Shen/JIT's own runtime is built with `--unsafe`, since a collector and a JIT need raw memory. Its
types and views are checked, but the compiler does not prove it memory-safe: that rests on its tests,
which include collecting at every allocation.

## Shared libraries

Shen/0 emits native shared libraries (`.so`, `.dylib`, `.dll`) directly using `c-export` in place
of `main`:

```shen
(c-export "answer" add)
(define add {usize --> usize --> usize}
  A B -> (+ A B))
```

```sh
build/shen-jit script tools/shen0/shared.shen linux-x86-64 answer.shen0 libanswer.so
```

The same driver targets `linux-arm64`, `linux-x86-64`, `macos-arm64` (sign with `codesign -s -`
locally) and `windows-x86-64`. Exported functions take one to six `usize` (`uintptr_t`) arguments
and return `usize`.

A trap ends the whole host process, so here a sum that overflows would stop the C program. To handle
overflow instead, add with `wrap+` and look at the result: an unsigned sum smaller than one of its
operands has wrapped. This `add` never traps, and returns the largest `usize` when the sum does not
fit:

```shen
(define add {usize --> usize --> usize}
  A B ->
    (let Sum (wrap+ A B)
      (if (< Sum A) (wrap- 0 1) Sum)))
```

This is what powers both [embedding Shen/JIT in a C or C++ host](ffi.md#embedding-shenjit-in-a-native-application)
and [delivering a closed Shen program as a native library](ffi.md#delivering-a-closed-shen-library).

## How Shen/JIT uses it

Shen/JIT's runtime in [`src/runtime/`](../src/runtime/README.md) is a Shen/0 program compiled with
`tools/shen0/runtime.shen` (and composed from a manifest selecting platform services for macOS,
dynamic or static Linux, or Windows). Because the compiler and runtime are both written in Shen,
Shen/JIT builds itself from source without a C compiler or linker, either from a previous Shen/JIT
release or independently from source via Shen/Scheme or the offline Chez Scheme kit
([Building and testing](building.md#bootstrap-the-shen0-runtime)).

Shen/JIT now owns more of its own implementation, but counting what it depends on, the stack from
source to a running binary is much smaller: the build needs neither the SLJIT library it used to
vendor nor a C toolchain. A single host can also
[cross-compile the runtime](building.md#cross-compiling-the-runtime) for all supported targets. See
[How Shen/JIT works](design.md) for how the runtime starts from its appended image and compiles
ordinary Shen.

## Further reading

The full reference documents live in the repository alongside the compiler and runtime:

- [Shen/0 overview and drivers](../tools/shen0/README.md) — compiler scripts, namespaces and host macros
- [Language specification](../tools/shen0/spec.md) — complete grammar, types, borrowing rules, services and shared-library ABI
- [Compiler internals](../tools/shen0/internals.md) — walkthrough from source through lowering, register allocation and machine code
- [Shen/0 runtime layout](../src/runtime/README.md) — directory map, build targets and verification suites
