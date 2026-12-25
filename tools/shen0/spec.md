# Shen/0 language and execution profile

Shen/0 source files use `.shen0`. Hosted Shen drivers use `.shen`, and
source composition manifests retain `.program`.

Shen/0 is a statically checked profile of Shen for native programs.
Shen/JIT reads source as data, normalizes it, checks the whole selected
program and emits an executable for one target. A source form must have a
supported native interpretation. Running arbitrary Shen during compilation
is a capability of the host compiler, never a fallback for guest code.

**How to read this specification.** Contracts describe the meaning to
preserve. **Current limits** describe what this implementation accepts
and may be relaxed with evidence. **Direction** describes intended
extensions and is not a promise that the examples generalize. See
[compiler internals](internals.md) for the code path. The safety
objective is stronger than the evidence available for this experimental
compiler.

## Programs and entry points

A file contains an optional platform header followed by declarations.
For compatibility, `(closed result.t ok err)` may appear once at the
start of a plain file or immediately after the platform header. It has
no effect. If present, it must precede every declaration, including `layout`.

A [namespace](README.md#guest-function-namespaces) owns its functions,
tables, constants, enums and layouts. For example, in `(namespace math
(export inc tag minimum) ...)`, the local function `inc` becomes
`math.inc`, `#tag.zero` becomes `#math.tag.zero`, and `#minimum` becomes
`#math.minimum`. The namespace also prefixes dotted names, so a local
`int.inc` becomes `math.int.inc`. Only the entry function `main` keeps
its unqualified name. Static storage declarations remain program-wide.

Within a namespace use local names. To use exported names from another
namespace, declare `(import math)` and use qualified names. Flat clients
can reference exports directly. Export an enum or layout by its declared
name. This grants access to its members, including a word layout's
handle type, accessors and offset constants. For example, a client of
`(namespace graph (export edge) (layout edge words next))` can use
`(handle graph.edge)`, `(graph.edge.next E)` and `#graph.edge.next`.
References through `fn`, static callback slots and `pre.bind` follow
the same visibility rules.

A selective import such as `(import (math inc tag minimum) (graph edge) io)`
also brings the listed exports into the block unqualified. Write
`(inc N)`, `#tag.zero`, `#minimum`, `(handle edge)`, `(edge.next E)` and
`#edge.next`. Use qualified names for other exports, including those of
`io`. Select declarations by their exported spelling, without `#`.
Selecting a name shared by a function and a constant imports both.
The compiler rejects unknown or private selections, repeated imports of
a short name and conflicts with local definitions, including generated
accessors. Selective imports cannot be re-exported.

A namespace header without a body applies to the following declarations
in the same file until the next namespace header. Blocks with the same
name share private definitions. Each block lists its own imports. The
compiler indexes definitions before resolving calls, so imports can be
mutual. Imports grant visibility among selected sources. They do not
search for files. Exports do not create external entry points.

### Shared libraries

Run `tools/shen0/shared.shen [--smt] [--program] [--unsafe] [--strip] TARGET SOURCE OUTPUT`
through the host's script command. The output basename supplies the
ELF SONAME, Mach-O install name under `@rpath`, or PE DLL name.
The driver emits the library directly. A platform compiler or linker
is needed only for consumers that use one.

Declare `(c-export "external_name" function)` in place of a program
entry point. The external name is a unique ASCII C identifier. Ordinary
namespace resolution applies to the function. Its signature must take
one to six `usize` arguments and return `usize`. These correspond to
`uintptr_t` in the platform C ABI. No closure, borrowed view or managed
value crosses the boundary. An export alone grants no unsafe permissions.

All exports are roots. The library driver drops unreachable functions
after checking the whole program.
The loader initializes data. There is no process startup, `main`, argument
service or initializer for static function slots. Callers synchronize
mutable state and must stop all calls and retire callbacks before unload.
The 512 KiB code and literal limit and 256 KiB static storage limit apply.

### Explicit host macros

After the optional platform header, a source file can opt the build
into a named set of hosted Shen expanders.

```shen
(host-macros "helpers.shen" (unless on-false))
```

Here is the complete hosted file.

```shen
(shen.x.namespace demo
  (export on-false)
  (define on-false [_ Test Body] -> [if Test 0 Body]))
```

Paths are relative to the compiler's working directory. The file contains
one `shen.x.namespace` of ordinary hosted definitions. Use local names
for helpers. Include literal guest symbols in `externals` so the host
namespace leaves them unchanged. A binding selects an exported unary
function from this file by name or as `(guest-name exported-name)`.
The short spelling is unique across the selected build. A call receives
the complete unprocessed reader form, including its head.
Expansion proceeds outside in. Return one form, or `[forms F G ...]`
to splice declarations at a top-level invocation. Recursive expansion
is limited to 64 nested calls. Generated syntax belongs to the caller's
namespace and diagnostics name the invoking source form.

The compiler selects the sources, loads explicit macro files using the
kernel expander alone, expands calls, then resolves namespaces and
constants. It selects the requested services and resolves layouts after
that, so an error in a macro file precedes one in the header. Normal
type, borrow, effect and unsafe-service checks apply to the result.
Ambient REPL macros are ignored. Hosted definitions live in the compiler process. Treat macro
files as trusted build code. Purity is an author obligation. Use only
the input syntax and fixed build data, avoid mutable state, clocks,
randomness and fresh names that depend on earlier builds. Bind each
effectful argument once and avoid capturing caller variables.

### Program composition

The application and its selected services form one program. Definitions
have explicit signatures. The usual entry point receives the argument
count including the executable name and returns an i32 exit status.

```shen
(define main {i32 --> i32}
  Count ->
    (if (> Count 1)
        7
        42))
```

| Source | Entry | Output |
| --- | --- | --- |
| Plain program | `main {i32 --> i32}` | Any target |
| `(linux args file-in file-out chunks)` | `main {i32 --> usize --> i32}` receives count and page size | ELF for ARM64 or x86-64 |
| `(macos args file-in file-out chunks)` | `main {i32 --> i32}` | Mach-O for ARM64 |
| `(windows args file-in file-out chunks)` | `main {i32 --> usize --> i32}` receives count and page size | PE32+ for x86-64 |

The service lists are examples. A plain file consisting solely of
`(define main {--> i32} -> 42)` also has a literal-return path.
Do not generalize this to arbitrary nullary calls.

With `--program`, the source is a manifest. For example, the
[Linux copy application](examples/copy/copy-linux.program) declares

```shen
(pre.program app)
(linux args file-in file-out chunks)
(source app "copy-linux.shen0" copy)
(source copy "copy.shen0")
```

The first form names one or more roots. The optional platform header
and optional `closed` header belong in the manifest, in that order
after the roots and before any source rows. A source row gives the unit
name, path relative to the manifest and ordered dependencies. Walk roots
and dependencies in order, emit dependencies before dependents and
include each unit once.
Reject duplicate units or paths, invalid paths, missing reachable units,
cycles and duplicate declarations. Paths cannot contain empty, dot or
parent components. This lexical rule is no filesystem sandbox. Fragments
cannot add platform or program headers. Units share a declaration space.

The service table selects library namespaces in dependency order.
Repeated requests coalesce. Normal namespace rules check imports and
exports. The compiler binds service exports to their existing names,
such as `arena.with`, and keeps private helpers under `sys.*`.
Only compiler-selected library definitions
have access to private operations. User code cannot acquire those rights
by spelling a reserved name, supplying a namespace wrapper or specializing
a callback. Unsafe services need explicit requests and `--unsafe` on every platform.
Internal dependencies cannot be requested directly. Check permissions
before pruning. See the [Linux and Windows](compiler/linux.shen) and
[macOS](compiler/mac-front.shen) tables for available services and the
[copy example](examples/copy/copy.shen0) for scoped I/O.

The unsafe [ffi service](internals.md#c-calls-and-callbacks) provides
`ffi.open`, `ffi.symbol`, `ffi.close`, `ffi.call`, `ffi.address` and
`ffi.callback`. Foreign addresses, including the base of a word slice,
are ordinary `usize` values outside borrow tracking. Callers must
preserve validity, access rights and ABI compatibility. Callback
targets must be statically known, take one to six `usize` arguments
and return `usize`. Private `sys.*` operations remain inaccessible.
Linux images without surviving imports retain raw syscall startup
and no dynamic dependencies.

The independent runtime requests [`vm-memory`](lib/memory.shen0)
explicitly with `--unsafe`. Only a live `region.with` handle gives a
usable `vm.base`. Pass that exact base and a word count to `vm.grow`
during the same scope. Its result and commitment rules match
`region.grow`. Both `(vm.load Base Index)` and `(vm.store Base Index Word)`
use raw addresses and word indices. The compiler may inline them,
evaluating each argument once in source order. `(vm.load-byte Address)`
zero-extends one byte to `usize`. `(vm.store-byte Address X)` writes the
low eight bits of a `usize` and returns zero. `vm.load16`, `vm.load32`
and `vm.load64` read an unsigned little-endian integer at an address and
`vm.store16`, `vm.store32` and `vm.store64` write the low bits of a
`usize`. None of these needs alignment.
For live eight-byte aligned words, `(vm.publish Address X)` stores a
`usize` with release ordering. `(vm.increment Address)` atomically adds
one modulo 2^64 with acquire-release ordering and returns the old word.
The unsafe Linux `jit` service provides `(linux.sync-code RW RX N)` for
two live aliases of the same N bytes. On ARM64 it cleans every touched
data cache line through RW and invalidates instruction lines through RX.
The caller must still synchronize publication with other threads.

`(vm.copy To From Words)`
copies between disjoint ranges starting at the two raw addresses.
The caller must prove alignment, nonwrapping address arithmetic,
commitment, lifetime and permission for the access. A callback must
finish using the address before the scope closes.
`(vm.fill Base Value Count)` stores Value in Count aligned words.
`(vm.sqrt X)` gives the square root of a float. The memory operations
perform no bounds or ownership checks. Requesting `ffi` alone leaves
them unavailable.

The same unsafe service exposes raw mappings for movable heaps and
message blocks that can outlive an individual callback. Both
`(vm.reserve-pages Bytes)` and `(vm.map-pages Bytes)` return an address
or zero. The latter supplies writable pages immediately. For a
reservation, call `(vm.commit-pages Address Bytes)` before touching
each page. The owner must keep the original byte length, keep commit
ranges page aligned and inside the mapping, and call
`(vm.free-pages Address Bytes)` once all readers and writers have
finished. These operations cannot validate ownership.

`(vm.stack-position 0)` returns a numeric estimate of the native stack
position for recursion guards on downward-growing stacks. The temporary
slot has expired on return. Never dereference the result.

For aligned, live 32-bit foreign state, `vm.acquire`, `vm.release` and
`vm.exchange` expose the atomic operations on an address. The caller
keeps the storage alive across all concurrent uses.

The same unsafe service lends bytes to a known callback with
`(vm.with-bytes (vm.range.make Address N) Use)`. The caller owns all
N writable bytes and keeps them live and committed throughout Use.
With an eight-byte aligned address, `(vm.with-words (vm.range.make Address N) Use)`
lends the same range as a writable `(span usize)` to a known callback
returning `i32`. N still counts bytes. Only complete words are accessible.
For read-only access, `(vm.with-input (vm.range.make Address N) Use)`
lends a byte slice to a known callback returning `usize`. The range
must remain committed and readable throughout the call. No collection
can move a range while any callback holds its view.
`(vm.input-range B Start End)` borrows the half-open byte interval
from a read-only slice for this purpose. An invalid interval gives
an empty range. This unsafe range must never be written through or
retained past the lifetime of B.

The portable `file-exact` service depends on `buffer-in`. Both
`(io.read-exact Fd Span)` and `(buffer.read-exact Arena H Fd N)`
consume exactly the requested bytes on success without probing for EOF.
Short reads retry. A read error or premature EOF returns 111 and may
leave the span partially filled. The buffer variant accepts an empty
writable buffer. Failure leaves it empty, with any reservation charged,
and success seals it. Invalid handles and reservation failure return 114.

The portable `branches` service supplies [little-endian writes and
branch encodings](lib/branch.shen0). Request it for `branch-le` alone
or use `encoder` for the full target instruction set supported by
the library. The latter already includes `branches`.

Linux `workers` always checks `worker {i32 --> i32}`, even when
`--unsafe` authorizes another service. The worker receives a copied
scalar. Its transitive calls cannot use shared slots or static array
views, install or invoke indirect callbacks, use private services or
start workers. This rules out the former shared-ticket callback pilot.
Literal `write-bytes` to stdout or stderr remains allowed. Worker
isolation restricts memory sharing and does not serialize output.

### Raw Linux services

The freestanding Linux runtime explicitly requests `raw-linux`, `signals`
and `raw-workers` with `--unsafe`. These services expose the Linux syscall
ABI, the initial argument and environment vectors, the thread pointer and
a clone trampoline. Only use them in a process that owns the thread
pointer and all worker stacks. A dynamic loader or libc needs its own
thread state. The caller must keep the control block and stack mapped
until the kernel clears the completion word. The checked `workers`
service remains separate.

[`raw-linux`](lib/linux.shen0) includes `args` and `signals`.
Addresses are `usize` values. The operations with an ignored argument
take a `usize`, such as 0.

| Operation | Result |
| --- | --- |
| `(linux.syscall N A B C D E F)` | The kernel's `usize` result for call N of the target. A failure is a negated errno. |
| `(linux.argv 0)`, `(linux.envp 0)` | Address of the argument or environment vector |
| `(linux.thread 0)`, `(linux.set-thread P)` | The thread pointer, or the result of setting it to P |
| `(linux.restorer 0)` | Address of the code that returns from a signal handler |

[`raw-workers`](lib/linux-workers.shen0) adds `(linux.spawn SP C)`.
It starts a thread that shares the process's memory, files and signal
handlers, and returns an `i64` thread ID or a negated errno. C is the
address of a control block, which also becomes the thread pointer. Its
first three words are the completion flag, the address of the entry
function and the `usize` argument passed to it. SP is the 16-byte aligned
top of the new stack and points to a word holding C. Fill in the block,
then store 1 in the flag with `vm.release`, before the call. When the
thread has exited, the kernel clears the low 32 bits of the flag and
wakes one futex waiter on it.

## Expressions and control flow

- Clauses are tried in source order. Match arguments before evaluating
  a guard. Select the first successful clause. Supply an exhaustive
  match the checker recognizes. Guards are restricted to supported
  effect-free tests, such as comparisons and proven view reads in
  `Body where Test`. There is no general backtracking.
- Variables bind lexically. `_` discards a pattern component. Repeating a
  variable tests equality where the type supports it. Integer and boolean
  literals, value records and tagged results have pattern support.
- `(let X A Y B Body)` evaluates A once, then B with X in scope, then
  Body with both bindings. Shadowing takes effect after the initializer.
  `(let _ A X B Body)` keeps A's effects without introducing a name.
  `(do A B C)` evaluates in order and returns the last value. The
  others must not be a `boolean` or a `result.t`, which often report a
  failure. An unconstrained template variable could stand for either,
  so it has the same restriction. Check the value or explicitly discard
  it with `(let _ A B)`.
- `(let-ok X A Y B Body)` evaluates A, which must be a `result.t`. If it
  is `(ok V)`, X is bound to V and evaluation continues with B, as in
  `let`. If it is `(err E)`, the whole expression is `(err E)` and neither
  B nor Body runs. All initializers and Body must have results with the
  same error type. Their success types can differ. `_` ignores the
  payload of a success. See [passing errors on](#passing-errors-on).
- `if` evaluates only the selected branch. `and` and `or` short-circuit
  left to right. `(not P)` negates a Boolean, equivalent to `(= P false)`.
  An explicit definition named `not` takes precedence.
  `(cases P A true B)` and `(cond (P A) (true B))`
  both require a final fallback. Branches must agree in type.
- Ordinary calls evaluate arguments in order. A supported self-tail
  call transfers to the same function with new arguments and bounded
  stack use. Mutually recursive tail cycles and self transfers across
  live stack scratch scopes are rejected. Other calls can consume stack.
  Scratch limits apply per binding. The compiler does not enforce a
  total stack limit. On ARM64 every stack slot that a function reads
  or writes must start within 32,752 bytes of its stack pointer. See
  [stack accounting](internals.md#accounting-for-stack-space).
- A template can take a value and a statically known unary function.
  Type variables in its declaration are rigid. The body must work for
  every permitted substitution. For example, given
  `{A --> (A --> B) --> B}`, the body `X F -> (F X)` is valid.
  `(F (+ X X))` requires an integer type for X. Even `(= X X)` requires
  a boolean or integer type. An integer caller cannot supply either
  guarantee to the declaration. Each user template must also have a
  concrete instance.
  `(fn dec)` selects a named definition. The compiler specializes the body
  for the concrete input and callback, including recursive uses. See
  [specialize](examples/specialize.shen0). The current limit is 32
  distinct keys per registry. Template instances and generated map
  loops share that budget. Repeated uses and recursion reuse a key.
  Sequence loops for byte producers such as `normalize` below are
  constructed directly and consume no keys. Specialization creates
  no runtime closures.
- In a template callback position, supply the first argument of a
  concrete binary function to obtain a unary callback. For example,
  in `(io.chunks Source (send Destination))` the caller evaluates Source
  then Destination once. Each invocation calls send directly with
  Destination and the chunk. The template may alias or forward the
  callback, including through recursion. The context can be a scalar,
  value record or borrowed view subject to ordinary lifetime and
  separation checks. This form cannot return a loan, install a function
  pointer or serve as a map transform.

Only selected compatible Shen expansions run on guest forms. Preserve the
original file, form number and byte range through expansion and
specialization where available. Two identical expressions at different
locations must remain distinguishable for error reporting.

## Values and operations

| Type | Meaning |
| --- | --- |
| `i8 u8 i16 u16 i32 u32 i64 u64` | Fixed-width signed and unsigned integers |
| `usize` | Unsigned size or index, 64 bits on these targets |
| `word.t` | Distinct 64-bit bit pattern with explicit word operations |
| `boolean`, `float` | Truth value and double-precision floating point |
| `(slice T)`, `(span T)` | Read-only and writable views, currently for u8, i32 and usize |
| `(result.t (E * A))` | Tagged error of type E or success of type A |

### Named integer literals

```shen
(constant vm.cleared 26)
(enum op move const capture)
(enum tag (object 1) (pair 3) (proc 5))

(define clear {usize --> usize}
  #tag.pair -> #vm.cleared
  X -> X)
```

After the optional headers, declare a name once with `constant` or a
nonempty group with `enum`. The first implicit value is zero. Each
following implicit value adds one to its predecessor, including after
an explicit assignment. Thus `#op.const` is 1. An enum name cannot be
reopened. Reject repeated values within one enum and collisions between
any expanded names. Use nonvariable symbol names without a leading
`#`. Enum members may also be `true` or `false`.

A declaration accepts an exact Shen fixnum or `(hex "2A")`. The ordinary
reader determines exactness, so `1.0` reads as 1. A float or an
overflowing successor is an error. Use named halves with `of-halves`
for values outside the reader's exact range. All selected source units
share names, independent of order. Before checking, a symbol starting
with `#` must resolve to a declared integer. Each use has the width
of its context, including in patterns and guards. Strings and ordinary
names such as `clear` are unaffected.

Within definitions, `(hex "FEEDFACF")` denotes the same integer as
4277009103. Write one to eight ASCII hexadecimal digits, either case,
without a prefix. `(let-constant K (hex "2A") Body)` substitutes an
integer literal at each use of K in Body. An inner binding shadows K
after its initializer. Each use gets its own type from context, even
in literal-only positions such as a stack buffer size.

Integer literals must fit their context exactly. Give an ambiguous
literal a type with `(type 1 u32)` or `(u32.of 1)`. Wide literals can use
`(u64.of-halves Hi Lo)` with two exact u32 literals, high half first.
Types remain distinct even when they occupy identical registers.

For `<`, `<=`, `>` and `>=`, either operand can supply the integer
type. A boolean result supplies no width. If both sides have only
integer literals, write e.g. `(> (i32.of 2) 1)` or `(i32.> 2 1)`.
This removes the former implicit i32 default for `>` alone.
Arithmetic can also take its width from the result context.
A shift or rotation count is i32 and gives no evidence about the
value width. Unqualified rotations default to `word.t` in the absence
of a stronger type.

- Types determine width and signedness in `(+ X 1)`, `(wrap+ X 1)`,
  `(< I (length B))` and `(bit-xor (at B I) 32)`. On `i8`..`u64` and
  `usize`, `+`, `-` and `*` trap on overflow (the compiler elides the
  trap when flow facts, operand bounds or `--smt` prove the result fits
  in the type). A trap terminates the process silently by default.
  Check untrusted inputs explicitly when overflow should return an error. Wrapping addition, subtraction and multiplication
  (`wrap+`, `wrap-`, `wrap*`, and `+`/`-`/`*` on `word.t`) reduce modulo
  the width. The polyadic forms include `+` and `*` (which group from the
  left, so each step checks overflow in source order), and `wrap+`,
  `wrap*`, `bit-and`, `bit-or` and `bit-xor`.
- Reinterpretation (`u32.bits-i32`), widening (`u64.from-u32`) and
  truncation (`u8.truncate-u32`) are distinct explicit conversions.
  No automatic mixed-width promotion.
- Ordinary shifts require literal, in-range counts. For unsigned `quot`
  and `rem`, use a nonzero constant or a local proved nonzero, as in
  `(if (= D 0) 0 (quot N D))`. A guard such as `(> D 0)` also works.
  An alias keeps the proof. Rebinding D to an unrelated value loses it.
  Signed divisors must be nonzero literals. Division by minus one also
  needs evidence the quotient fits. Narrow rotations
  are unavailable. Consult the [operation table](compiler/integer.shen)
  for word-specific signed and unsigned comparisons and shift forms.
- `i64.checked-quot` and `i64.checked-rem` accept a computed i64
  divisor. The quotient truncates toward zero and the remainder has
  the dividend's sign or is zero. Both operations trap on zero or
  the minimum i64 divided by −1, even when the result is discarded.
- `float.bits-usize` and `usize.bits-float` reinterpret all 64 bits,
  preserving signed zeros and NaN payloads. `float.from-i64` converts
  the signed integer numerically, rounding to nearest with ties to
  even under the default floating-point environment. The binary64
  operations are `fl+`, `fl-`, `fl*`, `fl/`, `fl<` and `fl>`. Floating
  division uses native IEEE semantics. Callers requiring an error on
  division by zero must check for either signed zero first. Write a
  whole number as `(float 2)`, since the reader gives `2.0` as the
  integer 2. A literal with a fraction, such as `1.5`, needs no wrapper.
- `(defstruct point (x : i32) (y : i32))` immediately followed by
  `(value point)` declares an immutable nominal value with `point.make`,
  `point.x` and `point.y`. Current limit of one or two scalar fields.
  Both value and mutable record names exclude scalar type names,
  `number`, `string`, `symbol` and `main`.
  Labelled constructors such as `(: point y <- 2 x <- 1)` check each
  initializer against its field type and evaluate it once in written
  order. Record patterns can explicitly omit fields with a final `...`.
- Construct a result with `(ok X)` or `(err E)` in a known result
  context. Match `(:ok X)` or `(:err E)` before reading the payload.
  Ordinary payloads are scalars or value records. The writable prefix
  result below has an additional lifetime contract.

### Passing errors on

`let-ok` runs steps that can fail, each with the payloads of those before
it. This program normalizes and shifts bytes with two calls to `into`,
using `normalize` from [byte construction](#byte-construction), and returns 42.

```shen
(define shift {u8 --> u8} X -> (wrap+ X 1))

(define total {(slice u8) --> (result.t (i32 * i32))}
  Input ->
    (let Lines (stack-bytes 8)
         Shifted (stack-bytes 8)
      (let-ok Clean (into Lines (normalize Input))
              Moved (into Shifted (map (fn shift) Clean))
        (if (< 1 (length Moved)) (ok (i32.from-u8 (at Moved 1))) (err 7)))))

(define main {i32 --> i32}
  _ -> (let Input (stack-bytes 3 [13 10 41])
         (value-of (total Input))))

(define value-of {(result.t (i32 * i32)) --> i32}
  (:ok N) -> N
  (:err Code) -> Code)
```

A span in a payload keeps its borrow, so Clean and Moved cannot outlive
`total`. `let-ok` needs a known result type, as `ok` and `err` do. A
function's body has one, and `(type E (result.t (i32 * usize)))` gives one
to an initializer. The body is in tail position. The compiler expands
`let-ok` to a tag test and an ordinary `let`.

### Checked jump tables

`define-table` declares a unary function with an integer argument.
It accepts only an unlabelled signature without contract blocks.
For labels or contracts, use `define` with a `jump-table` body.
Use `(jump-table Selector Clauses...)` inside an expression to access
other arguments and local bindings. The selector is evaluated once.
Its type must be clear from the expression, as in a `let` initializer.
Both forms require at least one keyed clause and a final unguarded
`_ -> Body`. Each body follows the ordinary rules for `define`.

```shen
(enum op move const call call-value add sub mul)
(define-table cost {usize --> usize}
  #op.move -> 1
  X -> 8 where (or (= X #op.call) (= X #op.call-value))
  X -> 2 where (and (>= X #op.add) (<= X #op.mul))
  _ -> 0)

(define charge {usize --> usize --> usize}
  Op Base ->
    (jump-table Op
      #op.move -> Base
      X -> (+ Base 8) where (one-of X #op.call #op.call-value)
      X -> (+ Base 2) where (in-range X #op.add #op.mul)
      _ -> 0))
```

A keyed clause has form `K -> Body` or `X -> Body where Guard`.
Each key or endpoint is an exact integer literal or named integer
that fits the selector type. A guarded variable binds the selector
in its guard and body only. The guard grammar is closed.

- `(= X K)` selects a single key.
- `(one-of X K ...)` selects one or more distinct keys.
- `(in-range X Lo Hi)` selects every key from Lo through Hi inclusive
  on every integer type, including `word.t`. Lo must be at most Hi.
- `(and (>= X Lo) (<= X Hi))` selects an inclusive, nonempty
  range. For `word.t` use `u>=` and `u<=`.
- `(or Guard Guard ...)` selects the union of two or more guards.

Every test uses the clause variable. Keys must be disjoint, even
within a disjunction. The interval from minimum to maximum may hold
at most 256 slots and at least half must have keys. In the example,
the uncovered key `#op.const` selects the default.

For each emitted table the compiler subtracts the minimum, checks
the index with one unsigned comparison, then jumps through signed
32-bit offsets relative to the table base. Out-of-range inputs go
directly to the default. Several slots may share a single body.
Ordinary `define` and `cases` carry no such dispatch guarantee.

For a hosted comparison on standard Shen, substitute the named
literals and use ordinary Shen types. Expand `one-of` into equalities
joined by `or` and `in-range` into the two comparisons joined by `and`.
This macro preserves the resulting unary declaration's semantics.
Run `python3 -B tests/shen0/table.py` to compare hosted
results, inspect the offsets and exercise rejected declarations.

```shen
(defmacro table
  [define-table | Rest] -> [define | Rest])
```

## Storage, borrowing and checks

Pass scalars and small records by value. Passing a view copies its base
and element count. It aliases the same storage, with no ownership transfer
or payload copy. Keep three questions separate.

| Question | Example of invalid reasoning |
| --- | --- |
| Which storage is this? | Different parameter names prove disjoint allocations. |
| How long is it alive? | A returned descriptor keeps a stack buffer alive. |
| Which range is this? | An index valid for the destination is valid for a shorter prefix. |

A writable array can supply a span. An array or span can supply a slice
when required. `(read-only B)` makes the borrow explicit. Neither form
permits recovering write access from a slice. A read-only borrow does
not freeze other aliases.

- `(bytes "abc")` supplies a read-only byte literal. `(stack-bytes N)`
  in a let binding supplies zeroed writable storage scoped to the body.
  N is a literal from 0 through 256. An optional bracket initializer
  must have exactly N elements. Evaluate them in order and store directly.
  For a zeroed writable span of i32, bind `(stack-i32 N)` with a literal
  count from 0 through 64. Both forms allow 256 bytes per binding.
  Lengths and bounds count elements. No view may escape its scope.
- For mutable local state, follow a nonempty `defstruct` immediately
  with `(mutable T)`. Fields hold `u8`, `i32`, `i64`, `usize`, `word.t`
  or `(array E N)` of one of those types with positive literal N.
  A single field can also hold a handle to a declared word layout,
  as in `(owner : (handle cursor))`. It occupies eight bytes aligned
  to eight. Both accessors preserve the layout type. Use `cursor.make`
  and `cursor.base` for explicit conversions. A fresh field holds the
  handle with base zero. Initialize it with a live address before
  dereferencing it. Storing the handle does not extend its lifetime.
  In declaration order, align each field to its element width (1, 4
  or 8 bytes). Array elements are contiguous. Round the total up to
  the largest alignment. The padded size may be at most 4096 bytes.
  For example,

  ```shen
  (defstruct table (count : i32) (items : (array i32 8)))
  (mutable table)

  (define main {i32 --> i32}
    _ -> (let T (stack-record table)
           (do (table.items-> T 0 42)
               (table.count-> T 1)
               (table.items T 0))))
  ```

  Bind `stack-record` directly in a let for up to 256 bytes per binding.
  Each binding starts zeroed.
  Passing `(ref table)` copies one address. Aliases see each other's
  writes. References are nominal, with no address conversion, stored
  reference fields or function results. A stack record scope cannot yield
  even an outer record reference or transfer control to a self tail call.
  An unrelated view retains its original lifetime.
  Read a scalar with `(table.count T)`. Array access requires a
  zero-based usize index even for one element. A known out-of-range
  literal fails compilation. A dynamic index traps outside its field.
  Evaluate the receiver and index once, check bounds, then evaluate
  the value for a write. Setters return the stored value in its declared type.
- With the arena service, `(let R (arena-record A T Failure) Body)`
  evaluates the arena expression A once. If the padded record fits, it
  consumes its size rounded up to eight bytes from the fresh zeroed
  payload and runs Body with R of type `(ref T)`. No handle or descriptor
  is created. The reservation remains charged to `arena.used` until the
  arena closes, including across a self tail transfer. A handle cannot
  name this storage. If space runs out, the cursor stays put and the
  expression returns Failure without running Body. Failure must be an
  i32 literal and Body must return i32. The same field and reference
  rules apply as on the stack.
- `(let W (arena-words A N Failure) Body)` reserves N zeroed usize
  elements from the same arena service. Evaluate A and then the usize
  expression N once each, before binding W. Check that N fits in
  64 bits after multiplication by eight and that the arena has room.
  If either check fails, return the i32 literal Failure without
  reserving storage or evaluating Body. Otherwise charge exactly
  eight bytes per element and evaluate the i32 body with W bound to
  a writable `(span usize)`. Zero elements always fit. As with records,
  storage stays reserved until arena cleanup. A view cannot escape
  through the result. No operation reinterprets a byte view as words.
- With the `layout` service, `(layout point (x 4) (y 4))` describes
  packed bytes. A layout has at least one field. Each field names
  a positive byte count or an earlier layout. Layout names must be
  distinct, as must the fields within each layout. The total size
  cannot exceed 1 MiB. Fields follow declaration order without
  implicit padding. No storage is allocated.
  `(size-of point)` gives 8 and `(offset-of point y)` gives 4.
  Both queries accept nested field paths. Offsets are relative to
  the outermost layout. Queries expand to integer constants before
  type checking. They establish neither byte order nor that a
  particular buffer contains the requested bytes.
- With `layout`, `vm-memory` and `--unsafe`, declare a layout of aligned
  machine words with distinct field names in storage order.

  ```shen
  (layout cursor words address count)
  (define advance {(handle cursor) --> i32}
    C -> (cursor.count-> C (+ (cursor.count C) 1)))
  ```

  `cursor.make` wraps a `usize` address as a nominal `(handle cursor)`
  and `cursor.base` extracts the address. Both conversions erase after
  checking. Reserve the names `make`, `base` and `words`. A plain field reads a
  `usize` through `vm.load`. The setter takes the handle followed by a
  `usize` and returns the `i32` status of `vm.store`. The compiler rejects
  handles of another layout even with identical fields. The byte queries
  still apply, so `(offset-of cursor count)` is 8 and `(size-of cursor)`
  is 16. Only word layouts accept `(words-of cursor)`, which gives 2.
  The compiler also defines `#cursor.address`, `#cursor.count` and
  `#cursor.words` as 0, 1 and 2. The first two are word indices.
  `(cursor.count-address C)` takes a `(handle cursor)` and gives the
  `usize` byte address of the field, here `(wrap+ (cursor.base C) 8)`.

  Use an explicit word index to skip reserved space. In
  `(layout packet words (count 1) tail (flags 5) words)`, the fields
  occupy words 1, 2 and 5. A bare field takes the next index, starting
  at zero. Explicit indices must be exact nonnegative integers, strictly
  increasing in field order. The 1 MiB limit includes gaps. The optional
  final `words` marks the end without reserving storage. Here
  `#packet.words` is 6 and `(size-of packet)` is 48.

  A word can itself hold a handle. For example,

  ```shen
  (layout node words (next : (handle node)) (data 3 : (handle cursor)))
  ```

  `node.next` returns a `(handle node)` and `node.data` returns a
  `(handle cursor)`. Their setters require the matching handle and
  still return `i32`. A handle occupies one word, so `#node.next` is 0,
  `#node.data` is 3 and `#node.words` is 4. Field addresses remain
  `usize`. A field may name its own word layout or one declared later.
  Normal imports and visibility apply.

  Handles may be parameters or results. The caller retains ownership.
  No allocation, lifetime check or alignment check is implicit.
  The caller must keep the range live and committed and have permission
  for the operation.
- `(pre.array table i32 16)` declares zero-filled static storage.
  Arrays currently hold i32 or u8. `(pre.record state (count i32 0))`
  declares named static fields. The static layout is limited to 256 KiB.
  `pre.get` and `pre.put` access i32 locations. Dynamic i32 array
  indexing retains a trapping bounds check unless proven safe.
- A static field can also hold a callback. In
  `(pre.record hook (run fn-i32 first))`, `first` names a function of type
  `{i32 --> i32}`. `(pre.invoke hook run X)` calls the current function
  with X and returns its i32 result. `(pre.bind hook run second)` installs
  another function of that type by name and returns 0. macOS rejects
  these fields.
- `length` counts elements. `at` reads a readable view. `put-byte`,
  `put-i32` and `put-usize` write a span and return the span. Indices are zero-based
  usize values. For view access establish the bound for the same index
  and range, for example in the true branch of `(< I (length B))`.
  Unproved view accesses are rejected. `usize.inc` also needs evidence
  of room to advance (which also elides the overflow check on `(+ I 1)`).
  Shadowing must not reuse facts about an old value.
- `(read-le16 B I)`, `(read-le32 B I)` and `(read-le64 B I)` read
  unsigned little-endian integers from a byte slice and return usize.
  I is a zero-based usize byte offset. No alignment is required.
  Evaluate B then I once each before reading. For a width of K bytes
  the operation traps if I exceeds the byte length or fewer than K
  bytes remain. This check runs even under `--smt`. To return an error
  for malformed input, test the range before calling. For example,
  `(and (<= I (length B)) (<= 4 (wrap- (length B) I)))` permits a
  four-byte read. Both comparisons matter because subtraction wraps.
  The operation creates no new view. Ordinary `at` still requires a
  proof for its index.
- A function returning a view or an initialized prefix declares its
  origins in a `{borrows ...}` block between the type and the clauses.
  Write `Name :` before a parameter type to name it. Labels are distinct
  variables local to the signature and its contracts. They do not bind
  clause variables. The result can also have a label, but cannot lend
  storage to itself. Unlabelled signatures still work.

```shen
(define pick
  {Left : (slice u8) --> Right : (slice u8) --> boolean --> (slice u8)}
  {borrows Left Right}
  A B Flag -> (if Flag A B))

(define empty {i32 --> (slice u8)} {borrows static}
  _ -> (bytes ""))
```

Each named input must be able to supply the result. A span may lend
a slice of the same element type. A slice cannot lend a span. Name each
origin once. Use `static` alone for byte literals and static arrays.
The checker verifies every return path, including those of unused functions.
A whole view preserves its input range. An initialized prefix can be
shorter and needs its own length check.

The result of `pick` must stay within both input lifetimes. Bind it to
a local and guard its own length before indexing it. A guard on just
one input is insufficient unless both inputs have the same proved range.

A direct helper can require its caller to prove a bound, a nonzero
divisor or membership in a finite set. Write one or more predicates
in a single `{requires ...}` block after the signature. It can come
before or after `{borrows ...}`.

```shen
(define byte-at {B : (slice u8) --> I : usize --> u8}
  {requires (< I (length B))}
  Bytes K -> (at Bytes K))

(define read-or-zero {(slice u8) --> usize --> u8}
  B I -> (if (< I (length B)) (byte-at B I) 0))

(define divide {usize --> D : usize --> usize}
  {requires (not (= D 0))}
  X Y -> (quot X Y))
```

Each predicate names input labels. Use `(< I (length B))` for a `usize`
index and a slice or span. For `u8`, `u16`, `u32`, `u64` or `usize`, use
`(not (= D 0))`, `(> D 0)` or `(one-of D K ...)` as described below.
Every call, including a recursive one, must prove all predicates for its
actual arguments. A guard on a different view or a previous read of a
mutable field is insufficient. Bind the read once and guard that local.

The body can use the facts immediately. No check runs at entry and
`--smt` does not extend this proof language. Program and system entries,
C exports, callbacks and callback templates cannot require such proofs.
Use an ordinary wrapper that tests its inputs before calling the helper.

Label a scalar result and use `{ensures ...}` to prove facts about it on
every normal return. In this example the caller supplies a valid fallback
and gets a valid index even if the preferred index is out of range.

```shen
(define choose-index
  {B : (slice u8) --> I : usize --> usize --> R : usize}
  {requires (< I (length B))}
  {ensures (< R (length B))}
  Bytes Fallback Candidate ->
    (if (< Candidate (length Bytes)) Candidate Fallback))

(define read-choice {(slice u8) --> usize --> u8}
  B J -> (if (< 0 (length B))
             (let K (choose-index B 0 J) (at B K))
             0))
```

Write one nonempty block, in either order with `requires`. Each predicate
must refer to the result label. Use `(< R (length B))` for a `usize` result
and an input slice or span, or `(> R 0)` or `(not (= R 0))` for the same
unsigned types as in `requires`. The checker follows both arms of a return
conditional, including the base cases of recursive functions. These
guarantees say nothing about termination.

Bind a direct call with `let` to use its guarantees. A bound follows the
actual view's range. Pass a local, byte literal or static array. Bind a
computed view before passing it if you need its range later. A direct
tail call can also discharge a matching guarantee. Facts do not transfer
to another call or a fresh read of a field. Concrete callbacks and C
exports can guarantee results without imposing any precondition. Callback
templates cannot declare guarantees. No runtime assertion is emitted.

Both blocks accept `(one-of X K ...)` on an unsigned integer label.
Supply one or more distinct, exact integer literals.
Each literal must fit the type of X. The order of the alternatives
does not matter. For example, a function returning either 2 or 4 can
supply a helper that also accepts 1 and 8.

```shen
(define width {boolean --> N : usize}
  {ensures (one-of N 2 4)}
  Small -> (if Small 2 4))

(define count {usize --> N : usize --> usize}
  {requires (one-of N 1 2 4 8)}
  Size N -> (quot Size N))

(define fields {usize --> boolean --> usize}
  Size Small -> (let N (width Small) (count Size N)))
```

A literal, a local tested equal to a literal, or a known subset proves
membership. A set excluding zero also proves that the value is safe
as an unsigned divisor. The contract emits no membership test.

An unsigned expression can carry a finite set through `+`, `-`, `*`,
`wrap+`, `wrap-` or `wrap*` with a literal on either side. For example,
the image format stores a four- or eight-byte name reference followed by 16
bytes of metadata per symbol.

```shen
(define symbol-count {usize --> Width : usize --> usize}
  {requires (one-of Width 4 8)}
  Bytes W -> (let Stride (wrap+ W 16) (quot Bytes Stride)))
```

The possible strides are 20 and 24. The same facts can discharge
`requires` or `ensures` predicates. Bind a call result before doing
arithmetic on its guarantee. Each arithmetic step needs a literal
operand. The checker neither combines two variable sets nor intersects
multiple facts. It computes at the operand width, so `(wrap+ X 1)`
on a `u8` in `{1, 255}` can yield zero. Checked arithmetic still traps
on overflow. Its proof conservatively includes the wrapped outcomes
even for inputs that would trap.

An arena loan may also delegate to an earlier checked definition.
For example, given a value record document with a usize source field,

```shen
(define contents {A : (arena u8) --> document --> (slice u8)}
  {borrows A}
  A Doc -> (buffer.sealed A (document.source Doc)))
```

The body must directly return a call passing the unchanged arena first.
Each link takes two arguments, returns a byte slice and declares
the first argument as its only origin. Requiring an earlier definition rules out
circular proofs. The chain must end at the checked sealed buffer lookup.
Only the arena lifetime carries through. The handle proves neither
storage identity nor range.

Each `arena.with` owns one mapping until its callback returns. Nested
calls clean up from the innermost scope outwards. An inner allocation
failure does not rewind the outer arena. A callback can still change
any writable storage it receives. Automatic cleanup does not undo
those writes.

The [region service](lib/memory.shen0) borrows a stable, growing
sequence of words. `(region.with Max Use)` reserves 1 to 2³³ words
with an initially empty accessible prefix. It passes a scoped
`(pool u8)` with zero ticket capacity to Use. Ordinary ticket pools
have positive capacity. Neither service can access the other's storage.
The callback returns i32. On return the whole mapping is released.
Invalid sizes return 115, reservation failure 110, initial protection
failure 111 and release failure 113.

`(region.grow R N)` returns true when the accessible prefix is now N
words. The operation permits equality. Shrink, overflow, exceeding Max,
a ticket pool or a failed protection change returns false without
publishing a new length. New words start at zero. The implementation
reserves inaccessible anonymous pages and changes protection in 64 KiB
units. Page accessibility does not guarantee physical residency.

`(region.use R Use)` lends a writable `(span usize)` of exactly the
current length and returns the callback's i32 result, or 115 for a
ticket pool. Nested growth preserves the original address and length
of every outstanding span. A later loan sees the extended prefix.
Overlapping loans alias. There is no shrink, discard or reset operation.

`(region.arena N Use)` lends a fresh `(arena u8)` for the callback
and releases the entire reservation on return. As with `arena.with`,
N is a byte limit from 40 through 1 GiB, divisible by eight. The
service makes the full limit accessible before calling Use, rounded up
to a 64 KiB boundary followed by a protected 64 KiB guard. The arena
enforces N exactly. No region handle or word loan exposes its metadata.
The service uses the status codes of `region.with`. Include the
`arena` service to allocate from the arena.

The optional [arena-seal service](lib/arena.shen0) converts a
fixed allocation into a sealed buffer. `(arena.seal A H N)` requires
a live `arena.alloc` handle in A and N no greater than its byte length.
It returns 0 and publishes the first N bytes, including any zero-filled
bytes, through `(buffer.sealed A H)`. An empty prefix is valid. Every
alias sees the new length and loses write access permanently. No storage
is copied or reclaimed. An invalid handle, wrong kind, repeated seal or
oversized prefix returns -1 without changing the allocation. Existing
growable buffers still use `buffer.seal`.

The handle now denotes a buffer. Operations requiring a fixed allocation,
including `arena.get-le32` and `intern.copy-record`, fail even for in-range
offsets. Use `read-le32` on the slice returned by `buffer.sealed` for
checked word reads.

Some services take scoped capabilities such as `(arena u8)` and
`(pool u8)`. Treat a handle as meaningful only within its owning
storage. A copied handle grants no longer lifetime. For example, the
[buffer library](lib/arena.shen0) seals a buffer before lending a
readable view. Resource protocols also depend on audited library code.
The [file scope](lib/files.shen0) preserves an earlier error on
close and does not retry closing a potentially reused descriptor.

The optional [words service](lib/memory.shen0) operates on arena word
views. Request `words` alongside `arena` on any target.

- `(copy-words From Src To Dst Count)` copies Count elements from a
  `(slice usize)` to a `(span usize)`. The effect is as if the source
  range were read before any writes, even when the views overlap.
- `(fill-words To Dst Count Value)` sets Count elements of a
  `(span usize)` to the same full-width usize value.

Offsets and counts are zero-based usize word units. Arguments are
evaluated once in source order. Each range must start at or before
the length, with Count at most the length minus the start. A zero
count allows a start exactly at the end. Both calls return i32 zero
on success or one for an invalid range. On failure the operation
writes nothing. Effects of evaluating arguments still occur. Neither
operation allocates or needs a proof at the call site.

The [file-table service](lib/files.shen0) supports a single
`io.with-files` callback scope with up to 32 concurrent files.
`io.open-file` takes a NUL-terminated path and an output flag.
Input must exist and output must be new. It returns a positive i32
ticket or zero on failure. Use `io.truncate-file` to create or truncate
an output file under the same scope. `io.clock` takes a boolean and
returns process CPU seconds for true, Unix time for false, or −1.0 on
failure. Tickets never repeat in the process.
`io.read-file` fills a byte span and returns a count or a negative
error. `io.write-file` drains a byte slice and returns zero on success.
`io.close-file` retires the ticket even on close failure. Nested scopes
and invalid closes return 115. Returning from the callback closes all
remaining files and preserves a nonzero callback status. An earlier
write or creation is never rolled back.

The [decimal service](lib/decimal.shen0) is available on every
target. All of them keep the `linux.decimal` and `linux.format`
names and use the same integer conversion code. Each maps 12 KB for the
call. `linux.decimal-in` and `linux.format-in` take the address of that
much writable memory first, whatever it holds, and map nothing.

The optional [buffer-in service](lib/arena.shen0) includes
`buffer`. Call `(buffer.read A H Fd Limit)` on an empty writable buffer.
It reserves the full byte limit before reading, using normal buffer
growth (minimum 16 bytes for a new nonzero reservation, rounded up
to a power of two). It borrows the descriptor without closing it,
retries interrupted reads and continues after short reads. EOF seals
the initialized prefix and returns 0, including for empty input.
At the limit it reads one more byte to distinguish EOF from overflow.

An invalid, nonempty or sealed buffer or insufficient capacity returns
114 before consuming input. Excess input consumes the extra byte and
returns 101. A read error returns 111. Both leave the empty buffer
writable with its reservation charged. No alias can read the partial
prefix. Use `io.chunks` for streaming without reserving the whole bound.

The optional SMT pass can discharge supported bounds and overflow checks.
A failed query, unsupported expression or exhausted budget preserves the
check. For wrapping `usize` arithmetic the current translation only
equates a computed value with its mathematical result between 0 and
4294967295 inclusive; outside that range it supplies no equality. Checked
subexpressions stay exact. To drop a 64-bit overflow check, the pass must
prove the result within ±(2⁶¹ − 1) if signed, or 0 through 2⁶¹ − 1 if
unsigned. Unsigned subtraction only needs a result of at least 0. The
pass cannot rescue source rejected earlier for a missing borrow or bound.
See [borrow checking](compiler/borrow.shen) and [proofs](compiler/proofs.shen).

## Byte construction

This complete program returns 42. The output capacity is three bytes.
The initialized prefix contains LF and A, so its length is two.

```shen
(define normalize {(slice u8) --> (slice u8)}
  [] -> []
  [13 10 | Xs] -> [10 | (normalize Xs)]
  [X | Xs] -> [X | (normalize Xs)])

(define status {(result.t (i32 * (span u8))) --> i32}
  (:ok Written) ->
    (if (= (length Written) 2)
        42
        7)
  (:err Code) -> Code)

(define main {i32 --> i32}
  _ ->
    (let Input (stack-bytes 3 [13 10 65])
         Output (stack-bytes 3)
      (status (into Output (normalize Input)))))
```

The declared slice-to-slice syntax describes a producer. Use it inside
`into` with an explicit destination. Start with `[] -> []` and end with
`[X | T] -> [X | (f T)]` for producer f. Between them, match one or
two literal bytes followed by T. Replace the prefix with one literal
byte using `[C | (f T)]`, or delete it with `(f T)`. The first matching
clause wins. A missing second byte makes a two-byte match fail and
allows later clauses to run. The loop checks length before each load
and consumes the matched input before writing. In normalize above,
a lone CR or LF passes through unchanged. There are no intermediate
lists, recursive stack growth or hidden copies.

Evaluate the destination and input once, in that order. Require capacity
for the full input length even if the result could shrink. Insufficient
capacity returns `(err 1)` before any destination store by the producer.
Success returns `(ok Written)` where Written is a writable span over
exactly the initialized prefix, borrowed from the destination. The type
stays `(result.t (i32 * (span u8)))` even with statically known capacity.

For this producer, `(into Input (normalize Input))` uses the exact
same range for input and output. A common owner alone is insufficient.
At every step the write cursor is at or behind the read cursor.
Each step reads all required bytes before writing and emits no
more bytes than it consumed. The one-to-one form
`(into Output (map (fn transform) Input))` takes a known u8-to-u8
function and requires separate storage. The checker follows storage
requirements across calls. Reject unknown overlap without a copy fallback.

**Direction.** Extend structural patterns to ordinary read-only slices
only with a sound account of tail ranges and lifetimes. The producer
above grants no general list allocation or slice pattern facility.

## Build, inspect and validate

From the repository root, run each driver with `build/shen-jit script`
as in the [quick start](README.md). The driver interfaces are

```text
tools/shen0/compile.shen [--smt] [--program] [--unsafe] [--report] [--keep-unused] [--strip] TARGET SOURCE OUTPUT
tools/shen0/macos.shen [--smt] [--program] [--unsafe] [--report] [--keep-unused] [--strip] SOURCE OUTPUT
tools/shen0/analyze.shen [--program] [--unsafe] TARGET SOURCE
```

The executable writers accept at most 512 KiB of code and literals
combined. Static writable storage has its own 256 KiB limit. These
limits do not bound the size of runtime mappings. An over-budget
compile leaves the output untouched. Guest writers take a caller-supplied
buffer large enough for the complete file, including headers, alignment
and any initialized data. The `image.with` scratch service lends at
most 512 KiB for the entire buffer. Check `elf.size` or `macho.size` first.

The Windows x64 target is `windows-x86-64`. Ordinary programs receive
the argument count, including the executable. A `(windows args)`
header selects `main {i32 --> usize --> i32}` with argument count
and page size. [Startup](lib/windows.shen0) parses the Windows
command line with `CommandLineToArgvW` and converts the arguments to
NUL-terminated UTF-8 for `io.with-arg`. They remain live throughout
`main`. The PE entry stack reserves 8 MiB and initially commits 64 KiB. The Windows
target uses the system DLLs and Universal CRT. Requesting a Linux
service header on Windows is an error.

The other targets are `linux-arm64`, `linux-x86-64` and `macos-arm64`.
`macos.shen` is `compile.shen` with the last of them. Analysis accepts
the same four. Put each flag at most once before positional arguments.
The compiler checks every definition, then drops the functions that
entry points and potential indirect targets do not reach.
`--keep-unused` retains unused application definitions and their
dependencies too. `--report` describes the emitted image without
changing which bodies the compiler selects. When inlining removes a
standalone body, each original call site contributes one `inlined F into G`
row naming its immediate caller. Two calls from G give two rows. The
surviving body owns the emitted bytes. The separate analyzer
uses Datalog to report roots, calls and propagated effects before inlining. This report
alone is no proof of safety or freedom from allocation.

`--diagnose-traps` asks the executable compiler to write a short message
to standard error before a failed overflow, checked division, index or
little-endian read check terminates the process. For example,

```text
Shen/0 trap: integer overflow in main at sum.shen:1:33
```

Line numbers and byte columns start at one. A tab counts as one byte.
Rewritten expressions can report the enclosing definition. Hosts without
reader positions report the path and form number instead. A generated
check without a source site shows `<generated>`.
The diagnostic remains with `--strip` and can reveal source paths.
The write is best effort. An invalid address in unsafe code, a fault in
foreign code or a JIT fault has no such check. The flag changes neither
source admission nor the obligation to keep storage live.

An executable or shared library ends with the names of its functions, in
the symbol table of its format, so that debuggers, crash reports and profilers can say
where a trap happened. A function that was inlined appears as its
caller. Names are not loaded, and `--strip` leaves them out without
changing the code or its addresses. Windows reads COFF names in GDB and
LLDB, and not in WinDbg or its own crash reports. Names do not add
exports to a library.

Run `make test-shen0` from the repository root. It checks
isolation, builds Linux ARM64, Linux x86-64 and macOS ARM64 images and
runs the cases native to the current Linux or macOS host. It also checks
PE32+ structure and imports.
Exercise the [native Windows fixture](README.md) on Windows x64.
For new behavior add independent expected results and negative cases.
