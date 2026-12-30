# Reading the Shen/0 compiler

[Build a program](README.md) first. The examples below follow
[choose](examples/choose.shen0) through checking and code generation.
The [specification](spec.md) defines the guest language.

## Diagnosed checks

`--diagnose-traps` keeps source locations in a temporary dictionary from
checking through lowering. Structurally equal expressions share a bucket.
List identity distinguishes occurrences at different offsets. Inlining,
substitution and constant folding copy the location when they rebuild a
checked node. Proofs and instruction selection see the ordinary expression
tree. Lowering puts the location on surviving checks on the instruction
tape. Generated checks without a reader node use the function name.
The first trap location in each file indexes line starts from the original
reader bytes. Later locations share that index.
The compiler restores the previous dictionary even if compilation fails.

The failure blocks follow the ordinary code and use the target's existing
stderr write and literal relocations. ARM64 can replace a BRK with one
branch. On x86-64 the success branch skips a five-byte jump, and IDIV
needs explicit zero and overflow tests. A Win64 failure block aligns
the stack before calling `_write` even when a leaf omitted its frame. Branch shortening discards the
first pass's failure offsets before replay. The common 512 KiB limit
still includes the extra code and literals.

## Follow one call

1. Read `build` in [compile.shen](compile.shen). The driver collects
   options and selects an encoder. Each invocation creates its own
   [code buffer](compiler/code.shen) and optional proof procedure.
2. In [compose.shen](compiler/compose.shen), `read-input` reads a file
   or follows a manifest with `--program`. This file also normalizes
   source forms while retaining source locations. Its `source-profile`
   collects [named literals](spec.md#named-integer-literals) across
   selected units and replaces uses before layouts and typechecking. In
   [linux.shen](compiler/linux.shen), `authorize` calls `prepare`.
   Choose takes the last clause, `prepare-plain`, shared with macOS.
   The Linux service clause also checks service
   permissions and records which definitions the compiler injected.
3. [typed.shen](compiler/typed.shen) uses `shen.typetable` to read signatures,
   checks arities and reserves names. For records,
   [pattern.shen](compiler/pattern.shen) checks handle fields against
   the word layouts collected first. The generated accessors retain
   the nominal type. Only the field operations in the checked tree
   use the storage kind `usize`. Word layouts carry a type alongside
   each field name and index. Checking their targets after collection
   permits forward and circular references. [check.shen](compiler/check.shen)
   checks the receiver and any stored value at the accessor call site.
   It then builds the checked `vm.load`, `vm.store` or address calculation
   directly, keeping synthetic calls out of diagnostics.
   [special.shen](compiler/special.shen)
   validates each template, including unused service declarations.
   It treats declaration variables as rigid and the callback as a formal
   function with the declared signature. A fresh registry keeps this
   walk from consuming specialization keys. Each concrete call matches
   a fresh substitution and reserves its key before checking a new body.
   Both walks use `infer` and `need` in [check.shen](compiler/check.shen).
   The same traversal checks ordinary bodies before pruning and builds the tree
   that [lower.shen](compiler/lower.shen) consumes. Start at
   `emit-program`, then follow `lower-functions` to
   [inline.expand](compiler/inline.shen). It expands the only call to
   `choose` inside `main`. For surviving calls follow
   `[call F Args]` from `lower` to `lower-call`. An ordinary call stages
   arguments and records a hole until the callee's address is known.
   [storage.shen](compiler/storage.shen) defines how both caller and
   callee count slots, including padding and two-slot tagged results.
4. [Allocation](compiler/allocate.shen) records one function at a time.
   Replay sends physical operations to [ARM64](compiler/arm64.shen) or
   [x86-64](compiler/x86-64.shen). After patching calls, the driver
   builds [ELF](compiler/elf.shen) or [Mach-O](compiler/macos.shen).
   [Names](compiler/names.shen) go after the finished image.
   [Checking](compiler/check.shen) also drops unreachable functions.
   [Reporting](compiler/report.shen) loads on request.

The declaration reader resolves signature labels to logical argument
positions before passing the plain type to Shen. It keeps clause locations
aligned with the reader tree. A checked loan carries storage, lifetime,
range and possible origins. A branch or a call with several origins takes
the shorter lifetime and unions known origins. Unknown origins stay unknown.
Only storage and ranges shared by both alternatives survive. A static
return has permanent storage but its contract alone identifies no particular
array. None of this metadata reaches the calling convention.

The checker uses two records in [borrow.shen](compiler/borrow.shen).
A `program` shares declarations and the specialization registry across
functions. A `checker` pairs that program with the definitions visible
to one body and its trace for borrow checking.

`check-bodies-with` takes a trusted proof function per compilation.
It receives a goal and the current lexical environment and returns a
boolean. The checker owns the identities, branch facts, loans and error
locations. The default `direct-proof?` handles `[at Key Range]`,
`[add Key]`, `[nonzero Key]` and `[one-of Key Values]`. Set members use
the same literal representation as checked operands, preserving both
halves of a wide integer. An equality guard can supply a singleton.
One known subset proves membership and a set excluding zero proves
a nonzero divisor. Neither fact justifies an increment or an access.
A library provider can close over its rules and delegate
machine goals to this function. Only trusted compiler code can supply
a provider. The [host tests](../../tests/shen0/runtime/host.shen)
check that a failing provider leaves the next compilation unaffected.

For unsigned sums, differences and products with a literal on one side,
`finite-values` maps the other operand's known set through the integer
evaluator in [integer.shen](compiler/integer.shen). The lowerer uses
the same evaluator to fold constants. Each step produces at most one
value per alternative. Unknown expressions add no fact. The checker
records a derived set on a binding or supplies it for one proof query
at an argument or return. The wrapping result includes every possible
normal result of the checked operation. This reasoning leaves overflow
checks in place.

The header reader resolves both kinds of predicate to a subject position,
a property and the original spelling for diagnostics. The result position
follows the one-based parameter positions. The body
checker seeds lexical facts on the normalized parameters. At a direct
call it uses the checked argument expressions before ABI padding to
look up index identities, view extents and divisors. This reuses the
same proof provider as a local access or division. Neither predicates
nor extra argument evaluations enter the emitted code. Callback
selection and foreign exports reject constrained targets because those
edges carry no proof.

Only functions with `ensures` need a walk of return positions in the
checked expression. Follow the last expression in a sequence, extend
the environment under a binding and split the assumptions at a branch.
Check each leaf against the original parameters even if a local has
since hidden a parameter. A direct tail call can use its own callee's
summary. This proves partial correctness, including recursive calls.

A program keeps just the declared guarantees in a short lookup list.
At a `let` binding, resolve the call's view arguments in the outer scope
before introducing the result name. Reuse the bound value's identity for
the facts. Unknown ranges contribute no bound. A later read of mutable
storage has its own identity. The proof provider checks the same bounds
and nonzero goals used for accesses and arithmetic.

## From choose to ARM64

[The source](examples/choose.shen0) has two definitions.

```shen
(define choose {i32 --> i32}
  Count ->
    (if (> Count 1)
        7
        42))

(define main {i32 --> i32}
  Argc ->
    (let Count Argc
      (choose Count)))
```

For Linux ARM64, `authorize` returns this tree. The final
`[0 0 []]` means there is no static data.

```text
[functions
  [[choose [Count]
     [branch [binary i32 gt [local i32 Count] [literal 1]]
             [literal 7] [literal 42]]]
   [main [Argc]
     [bind Count i32 [local i32 Argc]
       [call choose [[i32 [local i32 Count]]]]]]]
  [0 0 []]]
```

Each function has one physical parameter in the checked tree. The
startup code passes the count in `x0`. On entry `main` saves it with
the link register in one 16-byte slot. The inliner gives the formal of
`choose` a fresh name and binds it to the caller's `Count`. Both aliases
share slot 0 with `Argc`. The comparison uses the low 32 bits.

These are selected operations from `emit` and their final instructions.
Offsets are bytes from the start of code, after the ELF headers.

| Offset | Operation | ARM64 |
| ---: | --- | --- |
| 0 | `argc` | `ldr w0, [sp]` |
| 4 | `[hole call]` | `bl` to `main` at 16 |
| 16 | `enter` in `main` | `stp x0, x30, [sp, #-16]!` |
| 20 | `[slot i32 0]` | `ldr x0, [sp]` |
| 24 | `[hole [compare i32 gt literal 1]]` | `cmp w0, #1` then `b.le` to 40 |
| 32 | `[literal 7]` | `mov w0, #7` |
| 36 | `[hole jump]` | `b` to 44 |
| 40 | `[literal 42]` | `mov w0, #42` |
| 44 | `leave` | `ldp x1, x30, [sp], #16` then `ret` |

Add `--report` before `linux-arm64` to see `body 16 36 0 root main`
and `inlined choose into main`. The 16 startup bytes and 36 body bytes
account for all 52 bytes of code (followed by the symbol table unless
`--strip` is passed).

The analyzer command above prints the following for the unmodified file.

```text
body 0 reachable choose ["tools/shen0/examples/choose.shen0" 1 49 131]
body 1 root main ["tools/shen0/examples/choose.shen0" 2 133 212]
entry [1]
direct [1 0]
edge [1 0]
```

Body 1 calls body 0 directly. Neither has a reported effect.
For comparison, in [specialize](examples/specialize.shen0) body 2 has
the key `[repeat i32 dec]`. It points to the source of `repeat` and has
edges to itself and to `dec`.

To build and run on the current host, use this block from the repository
root in a shell without `set -e`. Both expected exit codes are nonzero.

```sh
dir=$(mktemp -d)
src=tools/shen0/examples/choose.shen0
case "$(uname -s)-$(uname -m)" in
  Linux-aarch64) build/shen-jit script tools/shen0/compile.shen linux-arm64 "$src" "$dir/choose" ;;
  Linux-x86_64) build/shen-jit script tools/shen0/compile.shen linux-x86-64 "$src" "$dir/choose" ;;
  Darwin-arm64) build/shen-jit script tools/shen0/compile.shen macos-arm64 "$src" "$dir/choose"
                codesign --sign - "$dir/choose" ;;
esac
chmod +x "$dir/choose"
"$dir/choose"
echo "$?"  # 42
"$dir/choose" extra
echo "$?"  # 7
rm "$dir/choose"
rmdir "$dir"
```

## What the checker hands on

Read the tree above from the outside in. The forms below are hosted
Shen data. The guest never reads them.

- A program is `[functions Bodies Layout]` or `[linux Bodies Layout]`
  with the latter selecting the two-argument service entry on Linux
  and Windows. The literal shortcut
  `[return i32 N]` has no bodies. Layout holds initialized bytes, total
  static bytes and slots. A slot records the names that read and store it,
  its type, byte offset and initial value or array count.
- A body is `[Key Formals Expr]`. Look it up by its **whole key**.
  A name, `[Template Input Callback]` and `[into F]` each identify one
  body. A partial application adds one ordinary argument after the
  template input. The target fixes its type, so different values share
  the key. Record the call edge with both logical arguments for borrow
  checks. A callback in a key alone adds no call. For reporting,
  `source-name` finds the template, producer or map callback. Declarations
  supply file, form and half-open byte range. The signal restorer is
  synthetic. For authority, `audit-body` uses only the injected definition
  or defining template. Generated loops gain no rights from attribution.
- During checking, `expr` returns `[Type Expr]`. The stored tree retains
  representation information where needed. For example, the `i32` in
  `[binary i32 gt A B]` describes the operands. The result is boolean.
  A literal need not repeat its context. A machine width alone gives
  no information about ownership, signedness or permission to write.
- `[bind X Kind Value Body]` binds X only in Body. `seq` evaluates both
  children in order. Both `do` and the private `let.discard`, which
  composition makes of `(let _ A B)`, become a `seq`. Only `do` rejects a
  boolean or a result as its first child. `branch` evaluates its test and one arm. Only the
  body, last expression or selected arm can inherit tail position.
  `[scratch X [T N] Body]` scopes a zeroed writable span and prevents a
  self transfer across it. N counts elements throughout checking and in
  the emitted descriptor. With T = `ref`, round the record up to N
  four-byte words for scratch allocation. Only the address is bound.
  The source type `[ref Name]` selects a nominal field API before
  lowering to the usize representation. Treat `[read-field [At E] Base]`
  and `[write-field [At E] Base Value]` as ordered memory operations.
  At is a byte offset including any checked constant index. E determines
  the load or store width. For a dynamic index, `[field-index Base N I E]`
  traps unless I is unsigned below N, then advances by I elements.
  This internal address cannot be named in source.
- `[arena-space Owner [ref Bytes]]` and `[arena-space Owner [span Count]]`
  occur only as checked binding initializers. Bytes is a layout constant.
  Count is a checked usize expression. The public audit sees both user
  expressions. `body-events` and `expand-sites` use the same `expand-space`
  expansion so analysis, pruning and inlining see the private room check
  and reservation. Bind Owner before evaluating Count. Reject an excessive
  count before shifting it left by three. A full-width zero address test
  selects the failure literal or the i32 body. Neither the address nor
  its sentinel is a source-level integer.
- The [words service](lib/memory.shen0) checks element ranges before
  forming addresses. Its private `[bulk Op Args]` stays under `sys` for
  the effect audit. Lowering stages destination address, source address
  or fill value, and word count in the first three syscall argument
  registers. The selector emits a local loop. Unsigned destination
  minus source below the byte count selects backward copying, including
  identical addresses for nonempty ranges. On x86-64, forward copies
  and fills use scalar loops below 16 words and REP from 16 words up.
  Backward copying stays scalar. No direction flag is changed.
- A word view carries a base address and element count. The operations
  `at-usize` and `put-usize` scale the checked index by eight only in the
  native memory instruction. The setter preserves the descriptor.
  The checker verifies borrows and separation before lowering. Never
  infer disjoint storage from two different parameter names.
- `[load-le K B I]` reads K bytes (2, 4 or 8) from a byte slice and
  produces one unsigned machine word. Evaluate the slice, save its
  descriptor and evaluate the offset before restoring the descriptor.
  Subtract the offset from the length, trap on borrow or a remainder
  below K, then issue one unaligned load. The instruction consumes the
  saved slot on both targets. Keep the operation visible to effect
  analysis and preserve its trap even if its result is ignored.
  In particular, a check for a later read cannot move ahead of an
  intervening write. The [read-order test](../../tests/shen0/scratch.py)
  exercises both possible trap positions.
- `[call Key Args]` contains ordered `[Kind Expr]` arguments. Borrow
  contracts count logical arguments from one. A scalar or pair takes
  one 16-byte slot, a tagged result takes two. A trailing aggregate
  adds `[i32 []]`, a scalar with no expression and an unspecified value,
  to keep the aggregate on the stack. Formals list
  slots from the top, with `[]` for padding and the extra tagged slot.
  See `actuals`, `physical` and `formals` in [storage](compiler/storage.shen).

A labeled constructor can introduce a binding. For example, given two
i32 fields, [pattern expansion](compiler/pattern.shen) rewrites
`(: point y <- 2 x <- 1)` to the equivalent of
`(let Tmp (type 2 i32) (point.make 1 Tmp))`. The fresh temporary keeps
evaluation order. Its annotation supplies the field type that an ordinary
let initializer would lose.

To trace recursion, start at `edges` in the checker. In the lowerer,
`lower-call` uses `transfer` to reuse the frame on self-tail calls.
A self transfer skips unchanged arguments by physical slot. Delay a
local read only if the remaining updates cannot change its source.
`loop-entry` checks that every tail call is a self transfer and that
no other call survives leaf selection. Check actual arguments too.
An inline word access can then use the loop cursor as its base.
Otherwise an immutable local base can go directly into the left
operand register after computing the value. A discarded word store
still runs its arguments and performs the write. Omit the zero result.

`edges-to` emits jumps for one truth value and falls through for the
other. For `and` and `or`, patch short-circuit exits to the destination
or just past the right operand. Negation reverses the requested truth
value. Use the original test for assumptions in both arms.

Both selectors accept right operands from 0 through 4095 for integer
addition, subtraction and comparisons. Logical operations also accept
a contiguous run of set bits in that range. ARM64 rotates a low mask.
x86-64 uses a sign-extended byte through 127 and an accumulator
instruction with a 32-bit immediate above it. Narrow results still
need the usual extension after arithmetic.

For [checked jump tables](spec.md#checked-jump-tables), follow
[table.shen](compiler/table.shen) from clause keys to disjoint groups.
The grammar includes `one-of` and inclusive `in-range`.
[compose.shen](compiler/compose.shen) binds the selector once, then
[check.shen](compiler/check.shen) checks the keys against its type.
The ordinary checker sees equivalent branches. `lower-table`
in [lower.shen](compiler/lower.shen) gives each group one body and
patches offsets from the first table entry. The native range check
also sends inputs outside the table to the default.

Checked `+`, `-` and `*` on `i8`..`u64` and `usize` lower through
`checked-op` in [lower.shen](compiler/lower.shen) to `checked-add`,
`checked-sub` and `checked-mul`, or to plain `add`, `sub` and `mul` when
borrow facts, operand interval bounds, dominating unsigned guards on
stable operands or `--smt` prove overflow impossible.

### Selecting calls

[inline.shen](compiler/inline.shen) selects a constant branch when
expanding call sites, including equality of two literal platform IDs.
Both arms have already passed checking. This keeps Windows ABI and
service choices out of the code emitted for other targets.

The inliner makes decisions at three points.
Before any rewriting, `inline.summaries` collects leaves and wrappers
from the original bodies. Both image writers save the result in
`code.leaves` through `prepare-image`.

Next, `inline.expand` rewrites generated byte maps and asks `call-info`
for roots and direct edges on the resulting definitions. It then settles
every function after the functions it calls: `settle` puts the merged
callees into the body, weighs the result and decides whether the function
itself moves into its callers. A function called from two places
in one body has two calls.

`weight` is roughly the instructions of a body: one for an operation, test,
load, store, binding or sequence, one for a call to a leaf, and two and two
an argument for any other call. Only locals and constants are free, so a body
cannot grow without weighing more: if a binding was free, a body of nothing
else could double at each link of a chain. A jump table or a bulk
operation weighs 64. A guarded word read weighs four units, for the
branch, comparison, length and load. A body of ten units or less, about
as long as its call, moves into every caller. A longer one moves if its
copies weigh up to 120 together. A longer function stays even with one
caller, as its rare paths would make the caller save more registers.

Keep entry points and address targets, including those found before
pruning. Exclude generated keys, tagged parameters and existing leaves,
including result projections. A function that can reach itself keeps its
calls, however long the way. As callees settle first, every caller of a
merged function has its body, and the function on its own can go.

Bind arguments once in source order, renaming formals before introducing
them so later arguments retain their original meaning. A constant
argument replaces its formal, and can settle more: go through the merged
body again to put constants in place of the names bound to them, compute
`usize` sums, products and masks of constants, and drop the arm that a
constant test does not take. Fold only what cannot fail or trap.

A merged function whose result is a test often leaves a binding around
the comparison. `select-arm` moves the binding outside the branch, under
another name if an arm uses that one, so that the comparison feeds the
jump.

Emission can expand a leaf only when its arguments are simple. Where one
is computed, `merged` binds the arguments and puts the leaf's body there.
All calls to a leaf whose parameters are words then run in place, so it
needs no code of its own unless it is a root.

During emission, `lower-call` handles a self transfer first. For any
other call it asks `inline.replacement` about the saved summary and
the actual arguments. An empty answer keeps the call. The leaf rule
can substitute a computed scalar directly when the sole formal
occurs once in a small expression without loads or control flow.
A read before the occurrence could observe state before the argument
runs. The analyzer always describes the original checked graph.

When a function body is a single call to an existing leaf, try that
substitution once and check the entire result against the leaf rules.
A wrapper that computes an offset and passes it to a widening
conversion can then be substituted at its own call sites.
Only the original leaves participate in this step, so a chain
of wrappers cannot grow the budget.

### From logical slots to registers

Lowering counts every binding and saved operand as if it occupied a
stack slot. The allocator records operations in order. A scalar binding
or saved left operand starts at `v-def` and ends at `v-end` or `v-left`.
Its register is free after the last read, even if the binding remains
in scope. A read names both its logical depth from the bottom and its
distance from the top. Pairs, tagged values, scratch space and
staged arguments keep their physical homes.

Private functions with two to five word parameters take all arguments
in registers, and on ARM64 those that loop take up to eight. The caller
evaluates them left to right and keeps earlier values in ordinary
intervals until the final argument is ready.
Small integer constants can go directly into their argument registers
after the last evaluation. A stack argument can use a single load. This
also handles a call within an argument. Restrict the convention to
non-escaping functions. A leaf can reuse its incoming registers if
all operations preserve them. For example, `usize.mul-high` can name its
destination on ARM64, but on x86-64 the high half goes into rdx, which
can still hold an argument. A function of one argument keeps it in the
loop register, which no operation writes, so it needs no frame unless
it makes a call. In a framed function the arguments
start as live intervals,
assigned before any locals. Only call-live intervals need preserved
registers. Self transfers extend these intervals to the end of the
body so each iteration uses the same homes.

A word parameter can live in a preserved register for the whole
function. Keep the existing call-free cursor convention. In other
self-tail loops, take word parameters in first-read order. Outside
loops, require at least four reads. Use at most half the preserved
pool (five of x19–x28 or three of r12–r15, rbx and rbp) so locals can still survive
calls. Load these registers from the incoming slots after saving the
caller’s registers and before instruction zero. A tail transfer uses
the same logical depth for a parameter read and its replacement.
The usual staging rules still apply when two arguments trade places.

Linear scan prefers volatile registers (x12–x15 and x7 on ARM64, enough
for the five arguments of a loop without calls) for short intervals and
can use a free preserved register before spilling. Intervals
crossing a clobber need preserved registers or a spill. The x86-64 loop
cache can occupy the whole volatile pool. In that case all intervals
use the preserved pool or spill. Save only the preserved registers used
by this function, in pairs where possible on both targets. Save the entire
preserved pool around guest code because callers can own registers too.

Replay removes register homes from stack distances and adds the saved
frame only for parameter accesses. Ordinary cleanup counts physical
slots. Only a self transfer drops all current logical locals. It commits
the new arguments and jumps past the saves to instruction zero, so no
local interval spans a back edge. Replay also drops adjacent moves
when a definition already has its operand in the right register, and
can load directly into the left operand register. Adjacent reads
can feed a word operation, field access or comparison directly.
A word store fused with the load of its value leaves no result, so
only a setter whose result is discarded can become one.
Where nothing reads a result, `lower` gets `discard` in place of the tail
position, and passes it on through branches, bindings, sequences, tables
and inlined leaves. A constant or a local then gives no code, and when it is
an arm of a conditional the test jumps past the other arm. Everything else
still runs, with its checks.
A call to C computes its target and arguments into locals, in order, and
moves them to their argument registers at the end, so that they do not
go through the stack.
A word that is already in a register is pushed from there on both
targets, and on x86-64 the last word argument is computed in RDI. Both
leave the accumulator with an unspecified value, so nothing may read it
after a save or once the last argument is in place.
When the test calls a leaf, try its inline expansion before selecting
the branch. A comparison can then feed the jump directly, even under
negation. Other inlined calls leave their body under a binding for each
argument, so look for the comparison behind one that only renames a
local, and at the end of a sequence. The inliner puts a boolean argument
straight into a body that only branches on it. A masked comparison with
zero can test the bits in place. Fold
constant arithmetic at the operand width before selecting immediates. Branches use instruction numbers until
replay maps them to byte offsets. A conditional jump can follow a
comparison within one operation, so record the patch address separately.

ARM64 can compare a register with zero in the branch instruction.
An unsigned word is above 0 when it is not 0, so test that instead.
Patch a body's branches once all its labels are known. When one would
land on an unconditional jump, follow the jump. On ARM64 conditional
branches reach across the entire image.

On x86-64, lay out each function once with full-width displacements.
Replay it with two-byte branches wherever the first layout proves the
signed displacement fits, measured to where the jumps end. Shortening
intervening instructions can only bring an endpoint closer. Keep the
jump table and its range check
together at their original widths. The full-width trial body must fit
in the space available at the start of the function.

### Accounting for stack space

Start at the stack pointer just before a call. The caller stages
the arguments. On ARM64 a private callee can pop up to 30 stacked
slots while restoring the link register. The frame itself uses one
more slot, bringing the post-index displacement to 496 bytes. Larger
calls, address targets and x86-64 calls leave cleanup to the caller.
Count physical operations after allocation, since registers can remove
logical slots.

| Operation | Extra stack space |
| --- | ---: |
| Framed entry | 16 bytes on either target architecture |
| Unframed entry | 0 on ARM64, 8 bytes on x86-64 |
| Preserved register save | 16 bytes per group, up to two registers per group |
| Scalar spill or stacked descriptor | 16 bytes |
| Stacked tagged value | 32 bytes |
| Scratch binding | Payload rounded up to 16 bytes plus a 16-byte descriptor or reference |

On ARM64 a framed entry saves the final argument and link register
together. After a final aggregate that argument is padding, which the
caller leaves unspecified. Functions with fewer than ten static calls can jump
to an identical restore sequence in another function. On x86-64 the call
pushes an 8-byte return address and a framed entry pushes the argument.
An unframed leaf can still spill.
A macOS write or `openat` can temporarily consume another 16 bytes
before entering libSystem.

At a call, add the callee's peak to the caller's depth **at that
site**. Take the maximum across sites and local operations. A self
transfer reuses the entry frame. Ordinary recursion needs a depth
argument. For example, a decimal printer can recurse on the quotient by ten. The call
graph contains a cycle even though an i32 needs at most ten digits.

Account separately
for imported functions, arbitrary guest code, signal delivery and each
worker stack. The image size in `--report` gives no stack bound.

<a id="private-c-calls-and-callbacks"></a>

### C calls and callbacks

Request `(linux ffi)` or `(macos ffi)` and pass `--unsafe` to the compiler
or analyzer. The [service](lib/memory.shen0) exposes raw addresses as
`usize`. The caller is responsible for signatures, memory access and
lifetimes. A mistake can corrupt the process.

- `(ffi.open Path)` loads a shared library with `RTLD_NOW`.
  `(ffi.symbol H Name)` looks up a symbol in that library. Both take
  a `(slice u8)` string with exactly one NUL at the end, such as
  `(bytes "./probe.soc#0;")`. Both return zero for malformed strings
  or failure. Check for zero before use. Keep the handle open through
  the last call and check that `(ffi.close H)` returns i32 zero.
- `(ffi.call F A B C D E G)` evaluates the target first, then six
  `usize` arguments in order. Supply zero for unused trailing registers.
  The callee must take at most six integer or pointer register arguments
  and return one word. Use a C adapter for a void return. No variadic,
  floating-point or aggregate convention.
- `(ffi.address Words)` returns the base address of a `(slice usize)`.
  The word carries no bounds or lifetime. Keep accesses within the view
  and the owner's lifetime. Respect read-only storage.
- `(ffi.callback (fn F))` takes the address of a synchronous C entry for
  a known function with one to six `usize` arguments and a `usize`
  result. Where C passes the only argument in the same register, on ARM64
  and System V x86-64, the function itself is the entry. Any other
  target gets one wrapper. It saves the caller's return
  state, stages all but the last argument in aligned private slots,
  and passes the last argument in the ordinary Shen/0 argument register.
  On ARM64 and System V x86-64 the first stack argument shares the
  wrapper's 16-byte slot with the return address. Tail calls may rewrite
  the argument word and leave the return address intact.
  Invoke on the current thread. Never unwind across the boundary.

The [example](../../tests/shen0/ffi/probe.shen0) round-trips an opaque
handle, passes a word frame to C and exercises nested callbacks.
Run `python3 -B tests/shen0/ffi/check.py` from the repository root with
a C compiler available for the shared library.

Calls use the existing argument staging and clobber rules. On x86-64
the fourth argument moves from the syscall register r10 to rcx and
the indirect target occupies r11. On ARM64 the target occupies x6.
The checker records an address event so pruning and inlining preserve
the callback. Address-taking alone adds no direct call edge.

Only Linux images with surviving imports use the hosted dynamic
[ELF writer](compiler/elf.shen). It targets glibc with eager GLOB_DAT
relocations, a read-only-after-relocation region and a separate
writable area. Load libpthread.so.0 before libdl.so.2 so older glibc
can resolve thread support at startup, even when the process runs out
of file descriptors before creating its first worker. Entry and
termination still follow Shen/0's raw process convention. There is
no C main, stdio shutdown or general C runtime startup contract.
The guest ELF writer stays freestanding. Mach-O uses libSystem and
shares the ARM64 import sequence and pointer patching.

[Windows x64](compiler/pe.shen) uses PE32+ with a 4 KiB header and
matching file and section alignment. Every initialized byte has the
same offset in the file and the mapped image. The writer groups
imports by DLL, emits parallel lookup and address tables, then patches
RIP-relative calls. The loader resolves the addresses in a separate
read-only section. Instructions and literals occupy executable,
read-only pages. Writable globals have their own section. Windows
calls reserve 32 bytes of home space and pass the first four integer
arguments in RCX, RDX, R8 and R9. See the [encoder](compiler/x86-64.shen)
and the [platform signatures](compiler/windows.shen).

### When adding an expression

[Checking](compiler/check.shen) supplies `body-events` for structural
questions. It visits both arms, tests and arguments, keeping keys opaque.
It records calls, addresses, slot installs and invocations, private
operations and selected memory and output effects. An empty list does
not certify purity or the absence of traps. Give new effects or embedded
identities an explicit case. Test a nested use and an unreachable use.

[Workers](compiler/linux.shen) follow exact direct calls and reject
forbidden effects before pruning. `select-program` in
[check.shen](compiler/check.shen) keeps all potential pointer targets,
even installations in dead bodies. It returns the call graph of the
functions it kept, which [reporting](compiler/report.shen) uses to
identify callers. The inliner counts call sites again after selection and map
rewriting, since either can remove a call.
[Analysis](compiler/analysis.shen) also links indirect calls to possible
targets by slot and propagates effects. Their common entry list includes
OS callbacks. The analyzer materializes the restorer for its graph.

Keep scope, control flow and evaluation order in the passes that need
them. Check the tail walk, borrow rules and lowering separately.
If a new operation can overwrite cached registers, update the clobber
checks in `loop-entry` even when it has no reported effect. Classify any
new recorded operation in `clobbers?`. Unknown effects stop compilation. The
[proof pass](compiler/proofs.shen) may remove a runtime guard only on
a checked proof. Lowering must preserve argument effects and failure
order even when an inline rule removes a call.

### Follow a checked store

Consider the guarded word store in the [arena tests](../../tests/shen0/records.py).
The guard tests `(< I (length W))` before `(put-usize W I X)`.
Here is where each decision belongs.

1. [Composition](compiler/compose.shen) orders the units, retains the
   reader locations and expands supported syntax. [Collection](compiler/typed.shen)
   checks the declared arity and reserves the names in `*builtins*`.
2. [Expression checking](compiler/check.shen) uses `put-type`
   to require a `(span usize)` destination and a `usize` value. The
   checked store retains the operation and its three operands.
3. [Borrow checking](compiler/borrow.shen) uses the true branch to pair
   the identity of I with the extent of W. The read-only coercion keeps
   that extent. A store preserves the destination's loan, including
   its range. A shorter prefix could share storage without sharing that
   proof. The checker rejects an unproved index even with `--smt`.
4. [Lowering](compiler/lower.shen) independently decides whether it
   can omit a runtime check. `access` (and `checked-op` for overflow
   checks) keeps the check if neither its local reasoning nor an
   optional proof suffices. `store-view` selects
   `store-usize` from the element type. Each encoder must implement
   that instruction and return the destination descriptor.

For a new store that preserves the whole destination, extend the
classification in `put-type`. Review name reservation, instruction
selection and encoding separately. An operation that
returns a different range needs its own borrow and proof rules.
