# How Shen/JIT works

The Shen lowerer translates KLambda to register bytecode. The [Shen/0](shen0.md) runtime
in `src/runtime/` starts from a heap image, compiles whole functions on demand
and manages memory with a copying collector. Its native emitters live in
`src/runtime/jit/arm64.shen0` and `src/runtime/jit/x86-64.shen0`.

The recovery implementation in `legacy/runtime/` uses SLJIT and implements the
same bytecode.

Small and simple come first, and it must still perform well. A mechanism that makes it noticeably
larger or harder to follow needs clear evidence that it is worth the cost.

| Area | Decision |
| --- | --- |
| Execution format | Register bytecode, with resolved lexical slots and explicit control flow |
| Execution engine | A baseline JIT that compiles whole bodies on demand. There is no interpreter |
| Frontend | A lowerer written in Shen, run by another Shen at stage 0 and as guest code afterwards |
| Boot artifact | A heap image written at build time, holding no native code |
| Collector | A Cheney copying collector with inline bump allocation into one reused area, and no write barriers |
| Native emitters | Shen/0 encoders for ARM64 and x86-64, with shared stubs for runtime calls |
| Runtime organisation | One contiguous guest stack per isolate, and a handler stack |

[bytecode.md](bytecode.md) defines the instructions and the lowering rules, and [semantics.md](semantics.md)
the behaviour the system implements.

## Build stages and startup

Loading Shen source does more than install definitions: it sets globals, registers packages, installs macros
and types, and records arities and lambda forms. Shen/JIT avoids recording those effects by running them in
itself and saving the result.

The [default build](building.md#bootstrap-the-shen0-runtime) runs the hosted
Shen/0 compiler on a pinned previous release. For independent recovery,
Shen/Scheme runs the composer sources, lowerer and the same compiler.
On either host, the [Shen/0 checker](../tools/shen0/internals.md) reads
signatures with Shen and checks bodies directly. It validates templates
with rigid parameters and repeats the traversal for concrete instances.
It checks the declared origins of returned views and tracks their shared
lifetime and range facts at calls. For direct calls it proves declared
index bounds, nonzero divisors and finite sets of permitted unsigned
values on the arguments before allowing the callee to assume them.
It checks declared guarantees at each normal return and records them
for the local bound to a direct call. The checker and lowerer share
the evaluator for integer literals. It lets the checker propagate a
finite set through arithmetic with a literal at the declared width.
The checker leaves the host's inference state alone.
Mutable records and word layouts can store handles. Their accessors
check the layout identity before lowering the handle to one machine word.
With `--diagnose-traps`, the compiler records source ranges during checking
in a separate table. Inlining and folding preserve the range of each
check without changing the expressions seen by the prover. Failed checks
branch to code that writes the reason, function, path, line and byte
column to standard error and traps.
The [offline kit](building.md#offline-recovery-from-source) builds this host
from Scheme sources with Chez and regenerates stage 0. The ordinary
source archive carries stage 0 and uses a supplied host. Both runtimes
use the order and sealing boundary in `src/lowerer/stage0.h`. Each runs
stage 1 itself and appends the resulting image to its own runtime.

**Stage 0,** under a host, lowers the kernel's KLambda, leaving out what the port overrides, then the port
(`build/port/shen-jit.kl`), the lowerer itself and seven kernel extensions. `tokl.shen` compiles the lowerer, its files
joined into one, and the port's Shen sources to KLambda first. The build appends the compiled
`struct.shen`, `module.shen` and the [composed overrides](building.md#updating-composed-overrides)
to `src/port/shen-jit.kl` to form the port. The output is
files of definitions as text, in `build/stage0`, so no state of the host reaches the target. The ordinary source archive carries this
output. The host only needs to compile the runtime. `generated.sha256` holds the hashes of the stage 0 files.

`tools/ci-deps.sh` pins a kernel release and checks its archive's hash. Stage 0 uses the release's
precompiled KLambda directly. The same archive supplies sources and tests for every CI platform.

The host is the earlier release of Shen/JIT that `tools/ci-deps.sh` names, or Shen/Scheme, which makes the same files byte for byte. A host that is
Shen/JIT has its own lowerer sealed in its image, so the tools load the one being built under other names: `build/tools/lower.shen`, which the Makefile makes
from those joined files with the namespace `shen-jit.lower` changed to `stage0.lower`. `tokl.shen` starts the compiler's variable numbering from zero in each definition, so that it does not depend on the host.

The lowerer checker reads `lib/native.shen` through a copy of the pinned namespace extension under
`stage0.namespaces`, so an older host's namespace implementation does not constrain that library's source.
`tokl.shen` and stage 0 load the same copy before reading, as the lowerer and parts of the port use namespaces.

**Stage 1,** under the runtime alone:

1. Install every definition from stage 0. No guest code runs in this step.
2. Set the host's globals: `*os*`, `*language*`, `*release*` and so on.
3. Call `shen.initialise`, which sets the kernel's globals, then the selected extensions' initialisers, then the port's `shen-jit.initialise`.
4. Write the image, in which file streams are recorded as closed.

Stage 1 uses `stage.set` (`src/runtime/program/stage.shen0`) to install host values. Interning a name
can collect, so the value stays rooted until its slot is ready. The slot gets its value before
another allocation can drop the new symbol. At startup, the runtime builds the module search
path and argument list in rooted slots, reading the current list after allocating each string.

The build appends the image to the runtime to make `build/shen-jit`, a single file. The standard library
stays out: `make stlib` loads the kernel's precompiled `stlib.kl` into a running image and writes a binary with
`shen-jit.save-executable`.

The default build and `make release` compile both roles from
the same manifest. An explicit macro selects the builder or runner arm
before checking. Pruning then drops the unreachable functions, including
the stage reader, installer, tracking machinery and image writer in the
runner. Both roles share the same image ID and primitive table. The runner
accepts only an embedded program and leaves its arguments to that program.
The development launcher runs `tools/pack-runtime.shen` to write literal bytes and
copy ranges that reproduce the closed runner, including its macOS signature.
Page alignment can make the runner as large as the builder on disk even
when it has less code. The encoded records must still be smaller than the runner.
The delta sits between the builder and its image. Its footer holds the two
native sizes, delta length, runner checksum and `SJRT-END`.

The static Linux builder and runner select Shen/0 implementations of
the system services at compile time. The same POSIX driver calls those
functions through the runtime's service table. Streams buffer file I/O,
the sampler sorts in place and the allocator recycles mapped blocks
across isolates. Trimming the heap drops the cached blocks.

Each static worker starts with a guarded stack and a thread pointer to
its control block. This holds its error number, entry point and argument.
The kernel clears a word there on exit. Join waits on that word before
unmapping the worker. A separate futex sequence per actor lets a sender
wake just the waiting receiver. The JIT still uses the Linux code
publication path on both architectures.


Only saving a closed program reconstructs the smaller runtime. The writer skips all appended
images, checks the footer and copy ranges, then verifies the checksum before writing the result.
A saved builder such as `shen-jit-stlib` keeps the delta. A regular application copies only the
full native runtime. Without a footer the writer uses the full runtime for all three cases.

**Startup** reads the image from the end of the executable's file: the program space's symbols and objects, then the heap
(see "Collection"). Saving and loading use the same walk over pairs and the value fields of headered objects.
Saving works on copies so that clearing process addresses leaves live objects intact. Loading relocates heap objects
before program objects. When a promoted copy shares constant slots with its original, the program gets permanent
ownership of those slots. Loading also applies these rules:

- **Procedures:** a closure's native entry is a cache, set on load to the compile-on-first-call stub. A foreign
  function keeps its arity in its header. Loading sets its entry to the foreign stub and clears its C address,
  so the runtime looks it up again at its first call.
- **Code objects** load with no native code: no emitted code is saved.
- **Root cells and global slots** are referred to from the heap by index or number, so nothing in the heap needs
  rebinding. Only emitted code holds their addresses or offsets.
- **Streams:** the standard stream objects are kept and rebound to the process's handles, so every reference stays
  good. File streams load closed.
- **Pointers from C** keep their kind and load dead, with no owner and zero address and length.

The loader checks the image format version, word size, build identifier and the
count and name checksum of the ordinary primitives. The Makefile hashes the
version, generated file manifest, stage order and Shen/0 build sources in
`SHEN0_SOURCES` to derive the first 16 hexadecimal digits of the build
identifier (the optional C reference in `legacy/` hashes its C sources and
headers instead). Neither build copies an identifier from the executable that
hosts the compiler. Shen/0 computes the primitive checksum from the ordered
names in its own inventory. These checks detect incompatible inputs. They do
not authenticate an image.

An image named by `--image` or `SHEN_JIT_IMAGE`, read from a pipe or supplied by an
embedding host also has every object field and bytecode instruction checked as it
loads. The image inside the running executable or library is as trusted as the code
beside it, so its objects and slots are only relocated. Damage there can crash the process.

A root array is stored as the ranges of its slots that are in use, and the loader clears the others. An image
of a program, one with an entry point, is marked in its trailer, so that the executable that ends with it starts
from it and no other.

**A closed program's image** (`src/runtime/program/closed.shen0`, `closed-flow.shen0`, [Closed builds](modules.md#closed-builds)) holds what its entry point can
reach, found after the collection that any image starts with:

- **Nodes** are function cells, arities, constant slots, global slots and objects. Marking goes from the entry point
  and `--keep`'s functions through what each holds, and, for a code object, what its bytecode names: the cells it
  calls, and what its primitives look up.
- **Reading a code object** tracks what each slot can hold, including a literal name, a parameter,
  the head of a list, a procedure or the property table. At a label the incoming paths must agree for a
  fact to survive. If any path can bring the property table, the restrictions on that table still apply.
  The builder decodes each kept body once and shares the temporary tables between bodies.
  With only forward jumps, every incoming path is known by the time the builder reaches a label,
  so it can follow dependencies and check for forbidden uses in the same pass. If any jump goes
  back, it first repeats the analysis until the facts at labels settle. Once marking finishes,
  the builder relocates calls in the decoded words and packs them into the image.
- **Primitive results and dependencies** answer different questions. For example, `intern` of a known
  string can give the next instruction a known symbol. The final pass keeps that symbol and checks
  every argument, including those that cannot affect which symbol the primitive returns.
- **Parameters** are followed through calls. What a function does with each, as a name it calls or reads, or as a list
  whose head is one, is recorded, and done at each call to what the caller passes, which may be the caller's own
  parameter. That holds for
  a function that is only called by its name: one that is ever a value, or called from C, may be given anything. As
  callers and callees are read in any order, all code is read again until nothing more is found, each time knowing
  no less of what is kept and no more of what a slot holds.
- **A computed name** refuses the program, unless `--dispatch` declares what it can be, for the function the code is
  in, one it is nested in or one inlined there, which the bytecode marks. A name that came in a message is computed:
  `shen-jit.call-target` calls it, and is taken to be given only what `shen-jit.target` was, where it was sent.
- **The property table** can go only to `get`, `put` and `unput`, and the image's has the properties that those name.
- **Source compilation.** A saved entry bypasses the launcher. An ordinary saved application can still
  evaluate source. In a closed application the main VM still owns the program, but the image sets
  `shen-jit.*isolate*` to true, so `(shen-jit.builder?)` is false, as in workers. The analysis uses the same
  value and skips builder-only paths. This holds with either native runtime. Both JIT-compile bytecode.
- **Replacements:** the kernel's printing of vectors and its error for a partial function need an evaluator, and have
  others in their place (`shen-jit.*closed*`), by identity, so that a program's own definitions of those names are
  left alone.

The image packs symbols, objects, function cells and constants. The writer numbers cells in the order
it lays out the surviving symbols, including unbound ones. Each code object's constants stay together,
so only their base moves. The writer renumbers call targets and inline marks using the bytecode operand roles for function cells and sealed slots.
Calls in unreachable branches still need valid slots when the JIT compiles them. They can share cleared slots. Global numbers stay unchanged. Inline bodies are
left out because only the lowerer and guards of open calls read them, and a guard can fall back to a call.

## The lowerer and code objects

The lowerer does normalisation, tail positions, closure conversion, slot and call-window assignment, and
emission, and works on plain Shen lists. The port implements `eval-kl` in KLambda.
It returns a non-pair unchanged. For a pair, the builder runs the lowerer and passes
the result to `shen-jit.install`. A `defun` publishes a procedure and returns its name.
For an expression the installer returns a zero-argument closure, which the port calls.

Each emission attempt has its own builder. Exhausting a register bank marks that builder
before raising. Only the attempt with the mark may fall back. A retry without hoisted
arithmetic shares the normalized body and starts with an empty builder. Falling back to
boxed code repeats normalization if register-specific inlining was enabled. Each nested
function also starts with its own builder. Instructions, constants, captures and nested code are numbered
as they arrive and accumulated in reverse order. The first shareable constant creates the index
for that function. The lowerer chooses the inline form from the successful builder while the
instructions are still in reverse order. That is the order in which it checks what can follow a
call. Register code allows a return or tail call as an exit. A contained body allows calls only
on the way to a raise and cannot have a tail call. Finishing the function reverses each list
once and includes the inline form for a definition.

The emitter passes a destination through bindings, sequences and conditionals. It can return in tail
position, write a frame slot, discard the result in register code, or leave an inlined loop or frozen
expression. An exit names both where the value goes and the label to jump to. For example, a loop
run for effect still needs the jump, though its last store need never copy the bytes it returns.
For an ordinary conditional, `branch-end` decides whether the first branch emitted can fall through.
Only then does the emitter need a jump over the second branch and a label for that jump.

For a named tail call the emitter walks the arguments in order, starting at slot 2.
For a loop it keeps each expression paired with its destination and emits one pair at
a time. Both use the same test for reads of a slot or register, following aliases
through the environment. The loop scheduler also tells the emitter when a result
needs a temporary. A named call checks for later reads only if the slot will change.

`into-if` restores both register counts after each branch. Within that scope, `branch-into` calls
`expr` directly for effect if the branch raises. Returning branches use `into-h` to write the same
result register directly when possible.
The second branch can reuse a dead binding’s register only if the binding took it and it is
still the last register of its kind. An alias leaves the older register live. Before reusing
a word register the emitter drops the bounds it knew about its previous value.

When the caller specifies a result register, `into` saves the two register counts and restores
them after emitting the expression. The operands are read before the destination is written.
This lets `down` choose the first free register for a binding, use that register for temporaries
while computing the value and reserve it only once the value is there. Fixnums and 64-bit words
share the same register bank.

A code object describes a frame and refers to bytecode, constants and compiled code. Closures and active
frames hold their code independently of named bindings, so replacing a binding leaves old closures and
running frames intact.

The loader walks nested definitions in order, keeping its place in the list
rooted across allocations. While checking labels it records how each nested
code object is used. If every use closes over zero values, the loader makes
one closure for the slot. Hand-written code can use the same slot both with
and without captures. In that case the slot keeps the code object.

When reinstalling a definition, the loader compares it with the current binding after checking and
packing the instructions. It packs into the unused tail of the instruction buffer. Reuse requires
the same name, arity, frame size, packed bytes and constants by identity. It excludes nested code,
captures, inline marks, inline guards and `shen-jit.apply`. The only guest call allowed is an open named tail call to the
same function at its own arity. Such a loop also requires the same inline body and no explicit use
of slot 1, since an old closure could otherwise observe the change of procedure on the next iteration.

On a match the loader needs no temporary constant slots. It shares the installed
range, bytecode and any compiled entry. A leaf with a different inline body gets a new code object
so identity tests still see the new body. The loader always makes a fresh closure. When both closures
point to the same code object, self jumps and inline guards stay valid. The next change of code still
patches those sites, including the jumps in old closures.

### Prolog clauses

The unifier keeps the first variable it binds as the tail of its trail, so a single binding needs
no pair. The lowerer reserves consecutive clause variables together and releases them together if
the body returns `false`. Shape tests and equality with a literal atom read only the outer value of
a dereferenced term, and leave what is below it as it is.

## Managed struct source extension

`src/port/struct.shen` registers `defstruct` with the kernel's source reader before ordinary macro
expansion and arity discovery. `(:T f <- V ...)`, or `struct.make`, is a macro that rewrites itself,
in an expression or a pattern alike, to a positional call of the internal constructor `T.%make`; a
handler of the kernel's pattern-matching extension compiles that call, as a pattern, to `T?` and a reader
per named field, and a generated datatype rule types it for typed structs. With field types, under `(tc +)` it emits typed definitions over five
private helpers, each one primitive with a type only generated code relies on, which the lowerer inlines
as the primitive; under `(tc -)` it emits the plain definitions and `declare`s their types. It emits ordinary definitions over one tagged `absvector`: a positional
`.make`, a predicate, field readers and `->` setters for mutable fields. The constructor allocates only
the record; accessors contain direct constant-index address operations and the predicate calls the
existing `shen-jit.tagged?` primitive. No C or JIT change is involved.

A typed struct records the signature entry for `T.%make` after its declaration. Construction uses
that signature, with a membership rule for each union. If built-in type theory is disabled or the
entry is missing or replaced, the datatype can prove the constructor type from the field premises.
The rule for matching fields against a struct or union remains available in either case.

Declarations use the kernel's prior-type query, including any active user-defined rules
that can type the function reference. The kernel warns when the prior type changes.

An anonymous field's schema label is its one-based slot number. The expander emits a
private reader for that position and records its type and slot for the lowerer. For
an anonymous layout it checks arity and passes the arguments directly to the internal constructor.

Schemas live in the property vector; syntax registrations are global state. Both persist in images.
Each schema gets a fresh tag, reused on an identical declaration. The kernel's writer calls a function
bound to a vector's first slot to print it, so the tag is defined as the record's printer, the default
one or the declaration's `(printer F)`; a public constructor is never called as a printer. Incompatible declarations
are rejected before replacing generated functions. The shared `struct.make` macro expands labelled
construction into ordered local bindings and a positional call; no field-name lookup occurs at runtime.

The kernel's namespace extension dispatches form annotators by resolved head, before qualifying
arguments. The struct annotator adds `protect` to field descriptors and constructor labels, leaving
the type and initializer expressions to normal resolution. A separate name enumerator lets namespaces
check generated definitions against imports. Neither callback receives namespace context or installs
schemas. The source expander registers schemas in source order and consumes protection only in literal
field positions.
The extension is in the startup image, and the libraries' fixed records use it. See [structs.md](structs.md).

## Modules

`src/port/module.shen`, in the startup image, loads modules described by `.shenmod` files
([modules.md](modules.md)). It reads a descriptor with `read-from-string-unprocessed`, so nothing in it is
evaluated, checks its fields, loads what it requires depth first, keeping the chain to refuse a cycle, then
loads each source: a `tc-` one form by form, as `load` does but without printing each result, and a `tc+` one
with `load`, typechecked, silenced when the module was only required. It records the module as loaded only
after its last source. The list of modules loaded is a global, so an image keeps it. While a module's sources load, the kernel's
`shen.*datatypes*` is set, at each source, to the entries of `shen.*alldatatypes*` the module may see: those the
image started with, recorded by `launch.shen0` at each start, but for any a module defined, the public rules of its transitive
dependencies, and its own active rules from earlier sources.
The port's `shen.rules->prolog` records each successfully compiled datatype under the module currently loading,
including redefinitions on retry or after a plain `load`; `include` changes scope without transferring ownership.
A filter over `shen.*alldatatypes*` keeps the kernel's order of rules. The caller's list comes back afterwards,
with public rules from the successfully loaded modules added. The executable sets
the default path at each start (`launch.shen0`), as it may have moved since the image was saved: `SHEN_JIT_PATH`'s
directories, then `lib/` beside it and `../lib`. The image's features include `shen-jit/ffi` when its runtime
loads C libraries (`stage.features` in `src/runtime/program/stage.shen0`), which a static build does not. `eval`'s `-m` is a clause the port
adds to the kernel launcher's `eval-command-h`, and `build` one it adds to `launch-shen`: it loads the module with
sealing on and `*hush*` set, puts both back, and calls `shen-jit.save-executable` with the descriptor's `main`.
The build refuses a module in its dependency graph that was already loaded in the starting image, since a
cached load cannot change its compilation mode. Dependencies first loaded during the build can still be shared.
In `build`, a descriptor's `(typed)` loads the program under `(optimise +)` too, and refuses `--open`. Wherever a
typed module loads, what it requires loads sealed, then its sources sealed and under `(optimise +)`, and the
caller's modes come back after (`load-module`, `load-sources`). A library that comes with Shen/JIT (`library?`)
loads its sources sealed wherever it loads, so that typed code over it inlines its calls whichever module loaded
it first. While sealing is on, `install.publish` in `src/runtime/program/install.shen0` records each name in
the innermost module's `shen-jit.module.*defined*` list before publication.
If the load fails, `unsealed-unless-loaded` unseals those names so a retry
can redefine them. A dependency that loaded successfully keeps its own bindings.

### Typed definitions

The port's `shen.work-through` is the kernel's step that typechecks each form `load` and the REPL read under `(tc +)`
and then evaluates it, and its `shen.input-h+` does the same of what `input+` reads. A library may stand around each
check, by the list of a function in `shen-jit.*around-typecheck*`, which is given the form, all that is read with it
and what checks a form, and gives the type, the form to evaluate and what to do once it was. So `refine` has a form
checked as it was written, and then walks
it as it would run, to prove what its calls need; it gives it to be evaluated as it is, or, in a module that asks for no
tests, with the calls that were proved made those of functions that do not test it. The step names in
`shen-jit.*checked*` the definition it evaluates, for as long as it does. Under `(optimise +)`,
`shen.record-and-evaluate` gives that definition, and only that one, to the kernel's
`shen.x.type-annotations.annotate-kl`, after factorising it, marks its body `(shen-jit.annotated Body)` for the
lowerer, which trusts the type forms of such a body only, and marks the name with the property
`shen-jit.annotated`, which `shen-jit.code` follows to make the same code again. Before it is marked, each
`(type X T)` whose T a program declared represented by fixnums, with `shen-jit.represent`, becomes
`(type X fixnum)`, which is all the lowerer then sees. A `(type X T)` written in untyped
code is only taken out. This property, struct readers'
field positions and foreign functions' raw-call signatures pair their claims with the installed procedure;
the lowerer checks its identity before using them. Publication follows successful installation, so a failed
redefinition cannot change the old definition's claims. A definition evaluated
unchecked, as a datatype's Prolog or a macro's output under `(tc +)`, is not marked, since its types are not known
to hold, but for a typed grammar rule's definitions, which `lib/grammar.shen` evaluates so once the function that
checks the rule's alternatives has passed, and only if all the code they hold did ([grammar.md](grammar.md#types)).
The lowerer takes the annotations out before anything else ([bytecode.md](bytecode.md)), after reading
from them which parameters are `float`, `fixnum` or `word.t`. A definition with such a parameter, with one of those
anywhere among its annotations, that reads a typed struct's `fixnum` or `float` field, or with a float it makes
itself, is lowered first with its floats, fixnums and 64-bit
words in the float and word registers that hand-written native code uses, and its own sealed tail calls as a `loop` and `again`
(`src/lowerer/registers.shen`); if that code reads a register after a call, across which nothing keeps those
registers, rather than leaving by a return, a tail call or a raise as an error's message does, has a handler,
computes nothing in them or runs out of them, it is lowered again as usual. A call of a C function of
doubles is no call there. Such a definition's inline form, for callers that keep registers too, may be larger
than usual, and inlines at any depth where it is sealed and calls only, in tail position, sealed functions made
before it; one that calls more is inlined two levels deep, and so is one that is a loop, as a loop of the
caller's. When emitting a loop, the lowerer collects recursive calls and names bound in its body.
It uses both lists twice, first to find parameters passed unchanged and then to find those
that may step past a fixnum. It reads signed comparisons as `<` or `<=` in the direction
implied by the branch taken.
The same rule serves upper and lower bounds and loop narrowing. A failed equality can supply
a sufficient guard for narrowing but gives no lower bound inside the branch.

The lowerer uses `arithmetic-kind` both to infer a result and to emit it into a new or
specified register. The instruction mappings say which operations each kind supports.
Both operands must have the same kind, so a mixed sum keeps the integer operand's overflow
check and a mixed comparison keeps its exact ordering. A fixnum and a raw 64-bit word use
the same register bank but have distinct kinds. Only after selecting fixnum arithmetic
does the emitter use loop bounds to decide whether it can omit an overflow check.

For a branch that returns, writes a slot or runs for effect, `enter-branch` resolves the
test's local bindings and checks for overflow if only the opposite branch bounds a
possibly oversized step. It then records the bounds for this branch. Finding a register
below a fixnum can turn a checked addition in the analysis of a local binding into an
unchecked one. In that case the lowerer resolves the bindings again before deriving the
lower bound. This repeats no computation in the emitted code.

When a guard can move before a loop, the lowerer plans what to compute there and
builds the complete loop body while it still knows which branch repeats. It uses
the builder's word register count after placing the parameters. Each word register
used by a parameter or a hoisted field reduces the budget of 12 for invariant
arithmetic by one. Narrowing can still use the known invariant names
when the budget is exhausted. If emission runs out of registers, the lowerer tries
again without invariant arithmetic or narrowing, keeping eligible guards and fields.

The lowerer uses the same walk to remove a guard, replace field reads and
substitute invariant arithmetic. If an operation has no replacement, its
operands can still have one. A call can invalidate what the guard established,
so the walk leaves later expressions alone. It checks an argument for calls
only when another argument follows. The enclosing expression still checks the
whole argument list if it has a continuation. Calls that construct the message
of `simple-error` cannot reach that continuation.

The entry plan reserves one slot for each hoisted field that has no word register.
For narrowing, the head supplies the index to prove, either I or I minus a fixed C.
The lowerer collects distinct invariant bounds on that exact index from checks whose
failure raises. It uses the same match to remove proven tests from the fast path.
For instance, a bound on I minus two leaves a check of I minus one in place.
Only the limit's name, the head bound and the collected bounds go to the entry code.

The emitter uses the original head test to decide which parameters may take
unchecked steps. For a narrowed loop the plan gives the fast path a private test,
`[shen-jit.lower.within I C Lim]`. The loop has already computed a nonnegative limit
in a word register. The test compares I minus C with that limit as unsigned words.
Success gives I a floor of C. Only when C is zero does it also put I strictly below
the limit. An ordinary unsigned comparison has no such guarantee about its limit.
The emitter uses `word-unless-u<` directly, preceded by `word-` for a nonzero offset.

The builder records the next free float
and word registers and the loops' heads with each parameter's place, and the environment binds a variable to
`[float R]`, `[word W]` or `[bits W]`, a fixnum or a 64-bit word, as well as to a slot or a label. A word leaves
the registers as 8 new bytes, which is what `lib/word.shen` makes of one. Every read of a float from a slot is checked, so what the types say decides only what is kept in
registers, never what memory is read. Struct fields are where they decide that too: `defstruct` records each
reader's field's place, and while the lowerer normalises an annotated definition, or the inlined body of another,
`shen-jit.lower.*typed*` is set, and a call of a sealed reader becomes the lowered-only primitive
`shen-jit.field`, a load with no check. `defstruct` records too whether a field is a `fixnum` or a `float`; the read
of such a field is then `shen-jit.field-word` or `shen-jit.field-float` while the lowerer works, which register code
takes into a register, checked as any read from a slot is, and which emits as `shen-jit.field`. An `if` one of
whose branches raises gives what the other gives, and an error's message, which calls make, is made as boxed
code from slots the registers it reads were boxed into, so that no register is read after one of those calls.

### Type error locations

As `shen.work-through` checks a form that `load` or the REPL read, `shen-jit.module.watched` sets the kernel's
`shen.*type-failure-hook*` to `record-failure` around the kernel's `shen.typecheck` alone, unless something else
set it, and puts it back after. A library around the check (`shen-jit.*around-typecheck*`, as `refine`'s), the
form's evaluation and `input+` check without it, so what they check is not checked twice. `load-forms` keeps
the file's name, and the REPL's `shen.read-evaluate-print` the text of each input, which the kernel's reader
leaves in `shen.*it*`; `evaluating` hides both while the form evaluates. The kernel calls the hook only as it
checks a failed definition or expression a second time: with each goal it tries, then the failure. The port keeps
the last failure, with `shen.*sigf*`, `shen.*datatypes*` and the file, else `[input Text]`, as they were then. The REPL's
`shen.toplevel-display-exception`, and `launch.shen0` after it reports an uncaught error from the launcher, give the
error's message to `report-failure`. If it is the kept failure's message, that loads `lib/type-errors.shen`, which
checks each goal again on its own under what the checker had, places those that fail in the source, read again
with the kernel's source-positions extension that the image bundles, and prints the smallest place: a line and a
column in a file, the culprit's text in what the REPL read ([type-errors.md](type-errors.md)). The message is the
kernel's either way.

## Guest frames and calling convention

### Frames and call windows

A frame's physical header is one raw word, its return address, at `[FP]`. Slot 1 holds the callee's procedure,
which is also its closure environment, and the arguments follow in slots 2 to n+1. Everything else is static or
derivable: the slot span is fixed per function, the caller's frame is recovered by subtracting the window
offset known at the return label, and no frame stores a pointer into the stack.

The loader, JIT and closed-program builder share the opcode roles and layouts
defined in `src/runtime/inventory.shen` and decoded by `src/runtime/jit/decode.shen0`.
Only a returning call has a destination before the window
offset `A`. The next operand names a function cell or a sealed constant slot
for a named call. An indirect call omits the target operand and reads its
procedure from slot `A+1`, even with no arguments. The count always comes last.
The decoded fields are temporary and take no space in a code object.

Calls use overlapping windows, as in Lua. For each returning call, the lowerer chooses a window offset `A` above every
slot live across the call, and evaluates the arguments directly into the window, so an ordinary call copies no
arguments. A function's frame covers its largest outgoing window, so a caller only ever writes inside its own
frame. Two invariants follow:

- At a returning call, every caller slot at or above `A` is dead, except the window itself, which becomes the callee's.
- Every slot live across a call lies below `A`.

A tail call puts the new procedure and arguments in slots 1 to n+1, the arguments of a named one computed there in
place where they can be, keeps the frame pointer and return address, and transfers with no host frames accumulating. The protected expression of `trap-error` is compiled
out of tail position, so a tail call never replaces a frame whose handler is active.

Language arity is apart from the physical entry. A named call with the wrong argument count raises an error, and
dynamic application normally takes one argument at a time. When the arguments after the first are all
variables or constants, `jump-unless-entry` tests whether the procedure can take the entire group.
It checks the ordinary arity of a closure or foreign function and, for a closure, the
alternate count in `(entry N L)` if present. There is no
partial-application object.

### Native calling convention

All guest functions share one native adapter frame. A return jumps
through the saved return address. Only calls out to helpers use the host
calling convention, so guest recursion and unwinding use the guest stack.

S0 holds the frame pointer, S1 the VM, S2 CACHE and S3 the heap pointer, which is written back around any call to C
that may allocate. S4 and up hold what the refinements below keep, and the argument count travels in R2.

The callee checks the argument count, passed in a register. So uncompiled functions and foreign functions are just
other entry addresses, and call sites need no checks of that kind.
Here is an open call with a single entry. Stack sizes are in words. The
64-word margin covers small callees that omit their own stack check.

```text
call f (arguments already in slots A+2..A+n+1):
  load P from f's function cell
  check that P is a procedure, else jump to the not-a-procedure path
  store P at [FP+A+1] and the return label at [FP+A]
  FP += A; COUNT = n
  jump to P's entry
return label:  FP -= A; store the result in its destination slot
entry:         if COUNT != n, jump to the arity stub
               if checked and FP + frame size + 64 > check_limit, take the slow path
return:        result to the return register; jump through [FP]
tail call:     load and check P; move P and the arguments into
               slots 1..n+1; COUNT = n; jump to P's entry
```

A sealed call loads P from a constant slot. The target symbol caches the
slot index plus one in its header, with zero for no slot. Calls to the
same definition share the slot across loads. Redefinition clears the
cache entry once bound, leaving a pending slot for the loader to bind.
Unsealing always clears the entry. Bound callers keep their slot and
its procedure. Images store the slots and omit the cache.

The loader records each new slot once. It initially holds the target
symbol. At the end of a successful load the loader replaces that symbol
with its procedure. On failure or for an unresolved target it clears
the cache entry so a later load cannot bind this load's forward call.
The JIT tries to bind a forward slot when compiling the call. If the
name is still undefined, the generated call checks the slot and takes a
slow path to resolve it at runtime.

Stage 0 lowers calls to all definitions in its input as sealed and requires
every sealed target to resolve by the end of the batch. Stage 1 seals the
kernel, port and lowerer bindings. The seven extension files listed in
`stage0.h` stay open for redefinition. Calls already bound to the originals
keep them. At runtime `--seal` seals newly installed user definitions.

The loader, closed-program analysis and JIT count labels in the same pass
over the unpacked instructions. An inline marker counts the instructions
that follow it, including nested markers. Closed builds use that count
directly. The JIT removes the markers and maps each span to word offsets
in the remaining instructions before looking for instructions to fuse.

For each of the first 64 slots the JIT can remember a fixnum, a pair or
a vector of a known minimum length, with a bit that says a store into the
vector is known to be allowed. These facts hold for a run of instructions
with no way in: a label, a loop head and a call forget them all.

Which slots the three cache registers hold does survive a label. Each label
holds its bytecode position, its native target, how many jumps lead to it
and the slots that every way in agrees on. The JIT records a jump there
before it emits it, so what follows a successful test does not count. It
finds the number of jumps while it locates the labels. If it has recorded
fewer when it reaches the label, as with a handler or a jump back, the
label starts with nothing in registers, and so does an explicit loop head.
This lets it emit the body once. Closed builds need to discover
dependencies on every path and iterate instead.

The compiler owns the pending jumps, return sites,
patches and slow paths. Each slow path collects its incoming jumps.
The JIT emits the paths in creation order so a pointer access can fall
back to an earlier primitive path and an exit test can reach its return.
After code generation the JIT keeps the resolved sites and patches with
the native body and releases the temporary records with the compiler.

The JIT records which slots the three cache registers hold at each label
and which to reload when returning from a slow path. An allocation that
restarts the instruction needs the slots from before it. A primitive
or handler push that continues past it needs the slots from after it.

The JIT scans the instructions once for calls, handlers, alternate entries and the first explicit
`loop`. The stack check, loop alignment and choice of slots and memory addresses to keep in
registers share that information. A self tail call also makes the body a loop head. If it copies
arguments from a call window, a parameter can change even when no instruction writes its slot,
so the loop cannot cache memory addresses.

For each indexed memory operation the JIT uses the same description to choose a cache,
check the index, emit the load or store and report a failure. It gives the width in bytes,
whether the operation writes, whether the index is tagged and how far to shift an element
index to get a byte offset. A store has a separate limit so a read-only buffer can still
serve reads. For word indices in bytes the cache holds the exclusive limit for the narrowest
access. Wider accesses also check the remaining bytes. A loop using only element indices
can compare directly with the element count. Where it uses byte offsets too, an element
counts as eight bytes at its offset. Tagged indices use the same limits. On failure a raw float access passes the memory and tagged
index directly to the error helper. It shares the byte-index check with
the primitives. A bad index takes precedence over write permission for
tagged indices. For word indices a store checks write permission first.

- **The first argument also travels in a register,** CACHE, which holds the last result. A callee that reads slot 2 before
  its first branch starts with it cached. The slot, not the register, is the root, so whatever may collect
  reloads CACHE from the slot.
- **A result read only from CACHE is not stored,** when nothing between it and its one reader could collect.
  Before emitting anything the JIT finds the slots live before each instruction, in the pass that also finds
  those a call leaves dead ([Collection](#collection)). Looking a few instructions ahead helps choose a
  register. Only those sets, at both successors of a branch, can prove the test result dead. The JIT sometimes proves this
  while deciding whether to store the next test's input. It remembers the test instruction
  and reuses the proof when it emits the test.
- **Neither `simple-error` nor `raise-cond` returns.** The latter raises when a `cond`
  runs out of clauses. The JIT skips a jump or return immediately after either raise.
  At a label just after a raise, only branches into the label
  contribute facts about cached slots, pairs and vector lengths. Both raise through a shared stub, which [Exceptions](#exceptions) describes.
- **Tests branch directly.** The same predicate emitter can store a Boolean or branch on
  false when the jump is its last use. Equality with an identity or fixnum constant whose true
  branch only returns can instead branch on true to an out-of-line return, leaving the rest straight ahead.
  After a `cons?` that falls through, `hd` and `tl` of that slot need no test while the pair is known.
  A struct read checks the whole struct so later fields need no check. A call, a handler push,
  a loop head or a write to the slot can invalidate these facts. Register operations on other
  slots leave them alone. A run of conses, as a chain
  with constant heads lowers to, checks room once and passes each pair on in CACHE.
- **Leaves skip the stack check:** code that makes no call, with a frame of at most 64 words. Every check
  reserves 64 words beyond its own frame, and `runtime.call` reserves as much, so a leaf's frame is always in checked space.
  Tail calls do not count against a leaf, except in code compiled once something needs interrupts seen, since
  functions that call each other in tail position loop, and only their entry checks see an interrupt.
- **Loops and small tail-calling functions keep their slots in registers.** In
  `src/runtime/jit/scalar.shen0` (`homes`), the JIT considers a self tail loop
  with no returning calls, a function with an explicit `loop`, whose calls all lead out of it, or a small
  non-calling leaf function whose only calls are tail calls to other functions.
  Handlers, alternate entries and dynamic tail calls rule this out. Slots from 2
  up (or just the parameters when a function has only external tail calls and no
  loop) get six registers on arm64 or four on x86-64, and the rest stay in the frame.
  The JIT uses saved registers except for two
  of the four on x86-64 outside Windows, which are scratch registers, unless code written by hand uses them, and wait in the frame around any runtime helper call. Code written by hand
  with more raw values than scratch registers gives them the saved ones instead ([bytecode.md](bytecode.md), "Float and word registers"). It stores them back before any runtime
  helper that may collect or raise, or call of a function, and loads them again after a collection or the call, so the frame's words
  are always valid and the collector never sees a stale pointer.
- **Two more registers hold results read again soon.** Code with no slots in registers and no raw values keeps up to two
  slots besides CACHE's when an instruction a little further on reads them: a result that CACHE need not hold, or what CACHE held when it is about to change. Each is still
  written to its slot, so the collector and the slow paths see nothing new. A label keeps what all the ways into it agree on,
  a call drops them, and a slow path that may have collected loads them again before going back.
- **Exits are out of line.** A test that ends a loop, or any other `=` with a constant symbol, number or special whose true branch only returns, jumps
  to a return placed with the slow paths, so a turn of the loop takes one jump, back, instead of two.
- **Small functions are inlined,** by the lowerer, sealed or open, two levels deep, or at any depth when the body
  is primitives alone over parameters and constants, up to 48 nodes, as a struct's reader or constructor is, a
  sealed small body whose own code calls nothing but on its way to a raise, which is no level either,
  or a sealed typed body inlined into code that keeps registers, each not inside itself. An error's message
  inlines only bodies of primitives. An open one sits behind a test that the name's
  definition still has that body, which is a nop that a redefinition patches into a branch to the ordinary
  call. Bodies inlined after stage 0 are marked in the bytecode, so a backtrace names them as if
  they were not inlined. A lambda passed to a sealed one that only applies it makes no closure: it runs where it is applied.
- **Open self tail calls are patched too:** they jump straight back to the body, and a `defun` of the name rewrites
  that branch, so the next turn reaches the new definition.

### Tracking open functions

A tracked procedure points at the shared compile stub even if its
body has already compiled. Under the program lock, `jit.compile` (`src/runtime/jit/jit.shen0`) checks
the procedure's identity. The builder enters a temporary wrapper that
prints the call and invokes the original code through a private closure.
That closure shares the code but bypasses tracking. Workers enter the
original body and leave the installed procedure pointing at the stub.
Two ordinary constant slots keep the wrapper and private closure alive.

Tracking exchanges the live bytes of inline guards and self jumps with
their fallback branches. The JIT does the same for new sites before
publishing a compiled body. Untracking reverses the exchanges and
restores the procedure's native entry if available. The closed runner
omits the tracking checks.

Before publishing a definition, `install.publish` calls `patch.redefine`.
Replacing a tracked procedure ends tracking even
when the new procedure shares the old code. In that case the JIT keeps
the patches linked. A later change of code can still redirect existing
callers to their fallback branches.

Both operations use `slab.redirect` (`src/runtime/jit/emit.shen0`) to update native code,
manage write protection on Apple Silicon, synchronize the instruction cache and
retrigger translation on x86-64 Linux when needed.
Tracking requests a reversible update, swapping between the live jump and the nop.

The wrapper restores the previous nesting depth on failure. On entry
it checks whether the surrounding handlers would allow backtrace capture.
If so, it extends the prefix of transparent handlers to include its own cleanup until it returns or
propagates the error. A user trap inside the call still suppresses
capture. The frame walker skips the wrapper using a marker on its
return sites. Ordinary calls and exception handlers never test whether
a function is tracked.

### Stubs

Shared stubs and one slow path run before a callee's frame exists: compile-on-first-call, arity mismatch, stack growth for functions that check the stack and
foreign functions' entry. Any of them may collect. At each one, the frame pointer is already the callee's, and the
published scanned extent ends after the window, so the procedure and arguments are rooted in the window, and nothing
managed is held only in a register.

Two more stubs run with a published frame. One asks for space and the other calls the primitive dispatcher
when an inline check fails. Each calls C, reloads the heap pointer and jumps to the unwinder on error.
The caller puts its return address in the callee-saved cache register. On success the stub jumps back
through that register, and the caller reloads any live cached value from the frame. A primitive that always
goes to C keeps its own call to avoid the extra jumps. Calls inside inlined bodies also keep their own
sites so a backtrace can identify the body.

The dispatcher roots only the current primitive's operands in the VM argument array.
It drops them on return, including an error. The one primitive that calls Shen,
`shen-jit.apply`, gives up those slots before re-entry. Its arguments pass into
the new guest window before any collection on the successful path.

On Linux the stubs and each slab of compiled code ask for addresses near the program (`pages` in
`src/runtime/platform/linux.shen0`). Otherwise the heap's reservation, 192 GiB by default, lies between the
stubs and compiled code, and some x86-64 processors take longer over a jump that far. If the addresses are taken, Linux
picks others, which costs only time.

Linux writes code through one mapping and runs it through another. On x86-64 a processor may already have fetched what
the second one held, a new block's zeros included, and run that. So `pages.sync` serializes after each block or patch
and before anything can reach it: this thread with `cpuid`, the process's other threads with `membarrier`. Where
`membarrier` cannot do that, it changes the protection of the pages. Rosetta needs this too when code that has run
changes, which a test at startup finds out. If the system refuses both, as an old kernel under a strict security policy
can, nothing reports it: the thread that publishes is still safe, but other isolates may run the old bytes.

### Exceptions

There is a handler stack with direct resumption. A handler record holds a frame offset and a catch address, and no
managed values: the handler is code at a label of the same function, and H is evaluated only once something has raised.
The runtime makes the exception, and one shared stub pops the record, sets the frame pointer and jumps to the catch
address. Helpers that may raise return `V_CLEARED`, checked only at their call sites. Guest calls are never followed
by a status check, and `setjmp` and `longjmp` are not used.

The kernel raises in ordinary control flow, so this stays cheap. A handler that never reads its exception is quiet, and
an error raised while it is innermost builds no exception at all. Handlers nest in the order of the code, so the compiler
knows which one of the function it compiles is innermost. When that one is quiet, a check that can only fail, as that of
`hd` or `simple-error`, pops the record and jumps to the handler without a call. A slow path that may still succeed, as
that of `+`, calls the runtime first.

The text of an error that names a value starts from a template, such as `hd: ~S is not a pair`. Each VM keeps those it has
used in a table, found by the addresses of the literals they are made of. An image leaves the table out.

A primitive known to fail goes to a shared stub that tries the innermost handler before calling the runtime. The stub
resumes at a quiet handler at once. For `simple-error` and an index out of bounds it also builds the exception for any
other handler, if there is room for it and nobody wants a trace. A `value` with nothing in it and a `cond` with no true
clause need the runtime's message, so there only a quiet handler is resumed directly.

An uncaught error keeps a backtrace when no handler that might catch it is active. The launcher also needs the walk to
reach `eval-kl`, so that an error of the reader or the checker prints none; a saved program's entry, which `main` calls
directly, and an isolate need no such frame. The handler that `shen-jit.apply`'s nested call pushes always passes the
error on, so it does not count as one that might catch it. Nor does `shen-jit.finally`'s or `shen-jit.on-error`'s,
which `shen-jit.trace-through` marks as it is pushed: once it has cleaned up it raises the error again, which keeps the
trace from where it was raised, as only the first one an evaluation records is kept. The port's
`shen.check-eval-and-print` cleans up after a checked load through `shen-jit.on-error` for this. A type error that the
port recorded ([type-errors.md](type-errors.md)) is shown without its trace: it is the checker's, not running code's.
The walk stops at C.

With `SHEN_JIT_TRACE_SOURCES=1`, the loader marks the name and file around
evaluation of each top-level `define`. Installation copies the path into a
shared program table keyed by the permanent closure address. Two definitions
can share code and still have distinct closures. The frame walk looks up
paths into a per-VM buffer before compressing repeated names. In tracking mode, inline chains
also record the installed procedure for each cell at native compilation.
An older frame therefore keeps its original path after a redefinition.
Earlier compilation stages can precede that snapshot. Neither the table
nor captured paths enter saved images. The printer skips paths with ASCII
control characters, paths over 512 bytes and paths that would overflow its
output buffer.

### Re-entry and stack growth

Of the helpers, only `shen-jit.apply` calls guest code, for `fn`'s templates past four arguments and for
`shen-jit.call-target` with arguments: `eval-kl` is guest code, and dictionary folds iterate in guest code over snapshots
that the runtime produces. C written for Shen does call in, through `runtime.call` (`src/runtime/core/runtime.shen0`), which pushes a handler with no catch address, so an
error stops at the boundary and comes back to C by value.

By default each VM reserves up to 1 GiB of address space for its guest stack.
The stack grows in place, so a nested call leaves the caller's frame address valid.
The limit frames check is the mark of how far the stack has been dirtied (see Collection).
Passing it raises the mark with a margin, so a call into the runtime finds the slots it uses under the mark.
When a frame needs more space, the runtime
doubles the writable capacity until it fits or reaches the 1 GiB limit.

## Values

Values are 64-bit words, with the low bits as tags ([semantics.md](semantics.md), section 2): 62-bit fixnums with a zero
tag, header-free pairs, and tags for symbols, procedures and other objects.

Pairs stay at two words, so the collector's linear scan and the image's relocation need another way to tell a pair
from an object: every other object starts with a header word whose low bits no value has. A word at the start of an object is then
either a header, which gives its size and which fields hold values, or the head of a pair.

Symbols live in the program space (see "Collection"), in slots that never move, so a symbol is its address. Each symbol
stores its name hash and its one-based slot number. That number also identifies its function cell, so
a call target gives the symbol's address directly. Cell zero is reserved.

For strings longer than 240 bytes, Shen/0 computes XXH3 with eight
accumulators on the stack. Its `vm.mix-stripes` operation keeps them
in vector registers across a run of 64-byte stripes, using NEON on
ARM64 and SSE2 on x86-64. The runtime scrambles the accumulators
after each full block of sixteen ordinary stripes. It processes the
last 64 bytes separately with their own key, even when they overlap
the preceding stripe.

A global has a separate number and a slot at that number in each VM. The slots follow the VM in its
block of address space. For a constant name that already has a number, emitted code accesses the slot
at a fixed offset from the VM's register. The JIT can also number a published name when it compiles
the access, since the name already lasts for the life of the program.

A temporary expression can read an unbound private name or contain a `set` that never runs. For
such a name the JIT loads the number from the symbol, which the code's constants keep alive.
Zero means unnumbered. A read then raises and a first assignment goes to a runtime helper to allocate the number.
The same compiled code sees the number on its next access. Only a failed read can go straight to a
handler that ignores the exception, since a first assignment can succeed.

Function cells and constants live outside the heap in two contiguous arrays shared by the program's
isolates. Each has a fixed base, so emitted code can embed a slot address or index from the base
to read a symbol's current binding. A collection can change what a constant slot holds.

The builder requests 1 GiB of address space for function cells and arities and 32 GiB for
constants with 32-bit indices. The program reserves another 8 GiB for symbols and objects.
If startup reservations fail, the builder tries smaller tables. Each VM keeps a stable
1 GiB stack, 128 MiB of global slots and 128 MiB for temporary roots, whose addresses
can survive nested callbacks. A worker borrows the program and packs its fixed private
ranges beside its VM header. Its three heap regions each reserve up to 8 GiB, compared
with 64 GiB for the builder. A lower heap limit reduces both reservations.

Ownership tags, handler stacks and scratch tables grow on demand. The VM tracks each
table's base, live length and writable capacity separately. Growth allocates a replacement
in 64 KiB units and copies the old contents before releasing the original mapping.
Callers take addresses after growth succeeds. A failed allocation leaves the old table
intact. Records with retained addresses, including foreign root boxes and native code
sites, live in nonmoving blocks that the VM releases at teardown.

Each constant slot has an ownership tag. A range starts as roots, even while
the loader is still filling it. The finished code takes ownership. Promotion
gives the same slots to the program for good. If the tags cannot grow, the
untracked slots stay roots.

The builder's collector marks the slots of heap code it reaches. It then
walks the tags in slot order, clearing slots of dead code and indexing
each run of free slots for reuse. A run at the end drops out of the scan
and the saved image. A cleared value alone cannot identify a free slot
during construction. Only when restoring an image, after all code has
claimed its slots, can the loader treat unclaimed cleared slots as free.

Each native body owns a block of backtrace sites, patches and inlining chains.
Return addresses index the sites and function cells index the patches. Redefining
a name rewrites and unlinks its patches. During a builder collection,
the collector (`src/runtime/core/heap.shen0`) invokes the registered native
sweep (`runtime.retire`) under the program lock while forwarding pointers are
still available. It updates the weak references to surviving code objects.
Worker collections leave this list alone. When a weak code object dies, the JIT
unlinks the remaining records in its block and frees both the block and the
executable memory. Installed bodies stay in the program. The profiler
and perf map can also keep code addresses alive. Enabling interrupt checks
keeps the old bodies because active frames can still be running them.

`=` of two objects or two pairs calls a shared stub, which compares nearly every term without the runtime. It walks a
list's tails in a loop, and keeps the pairs of values still to compare in a list of its own, outside the heap. Atoms
that differ end it before anything nested is looked at. `data.more` in the runtime keeps the same list, so the stub
can hand over at any point: when the list has no room left, for a fixnum beyond 2^53 beside a float, for a rare type,
and now and then in a long comparison, as only the runtime counts steps and so ends on a cyclic term. The list starts
with room for 256 pairs of values. The runtime makes it longer, up to a limit, and it stays so for later comparisons,
until `shen-jit.trim-heap`. Strings and buffers compare whole words, as padding is always 0.

Where the result is a value, compiled code compares two objects' headers itself, and enters the stub past that test when
they are the same. The stub raises the error for a cyclic term, so a call to it needs no test of its own: the request for
that error is the word before the return address.

## Collection

Allocation bumps a cursor that emitted code checks against a limit, and the slow path collects, after which the
instruction runs again. There are no write barriers or remembered sets.

New objects always go in one area, from its start after every collection, and what a collection keeps goes back and forth
between two spaces. So the memory written to is the same each time and stays in the cache, where two semispaces taking turns
would be twice as much. Each collection copies all live objects in these regions. The area's room is what the
kept data leaves of a semispace's size, so collections come as often as with two semispaces, and at worst as much memory is
touched. The three lie in one reserved block of address space, with the area between the spaces, so that one range holds what a
collection may move and not where it copies to. The three regions grow in place.

The launcher waits for the environment settings and the image header before reserving the
heap. Each region can grow to the effective heap limit, up to 64 GiB. Two gaps of 33 MiB
plus 64 KiB separate the regions. A worker uses the smaller of the builder's limit and
8 GiB per region. These reservations consume virtual address space. Physical memory depends
on the pages touched. A smaller heap leaves the capacities of unrelated tables unchanged.
If an explicit initial semispace is too large to reserve or make writable,
image restore retries at the larger of 32 MiB and five times the moving
image data. The first allocation window fits the writable prefix. The
heap can still grow up to the limit or the reservation, whichever is smaller.

The heap, the VM block and program space use the same virtual-memory operations
in `src/runtime/core/storage.shen0` and `heap.shen0` to reserve address space,
commit a range and release a whole mapping. All three operations take sizes in bytes. Each caller chooses
how much to reserve and when to grow. Trimming part of a mapping and rolling back a failed heap expansion
depend on the platform and the layout of the regions.

After a collection, the target size of each region is normally five times the live data plus
any pending allocation, counting both at the same rate. Large strings and byte buffers
in separate blocks need only a mark. Large vectors also need scanning. Their block
descriptors stay in place during tracing, so the collector links pending vectors through
those descriptors without allocating a separate worklist. For large strings and byte buffers,
the portion above twice the rest counts twice,
and the portion above eight times the rest counts at 1.25 times instead. For example,
with 48 MiB of such buffers, 4 MiB of other data and no pending allocation, the first
12 MiB count five times, the next 24 MiB twice and the last 16 MiB at 1.25 times,
giving a target of 128 MiB. The logical capacity never shrinks.
The [heap limit](cli.md#environment-variables) still counts every live word in full.

- **Lists stay contiguous.** Cheney's breadth-first order scatters a list's pairs among everything else live, so when a pair is
  copied, the pairs of its tail are copied right after it.
- **Large objects** of 32K words or more live in separate blocks and are copied only into an image.
  Collections mark them and scan vectors in place. Strings and byte buffers contain no pointers.
  The sweep counts live blocks by kind as it sets dead blocks aside for reuse. An object takes a dead block of its size or
  up to twice as large, all of which then counts towards the limit. If the object survives a collection, that gives back
  the pages it leaves unused, if they are more than a quarter of its size. Only a block that the runtime mapped can do so.
  One from the C library's allocator, as a large string or byte buffer in a message is, keeps its full size and counts
  in full until it is freed. The next collection frees the dead
  blocks left unused. The system zeroes a new block, so only one that is used again is cleared.
- **Weak symbols.** A collection drops unpublished symbols that nothing needs. Free symbol slots
  link to each other by cell number. Reusing a slot also reuses its cleared function and arity.
  A free suffix leaves both ranges together, so images omit it. A global number keeps its symbol
  even while its value is unbound, so the host can reserve a slot across a collection.
  The sweep decides which symbols survive before sizing the replacement table. If that allocation
  fails it keeps the old table and forwards all its private names.
- **Other weak things.** Streams nothing reaches are closed. A file opened for input has a buffer outside the heap,
  freed with it, that only its isolate reaches, so `read-byte` takes no lock, and compiled code takes a byte from the
  buffer itself. A file opened for output is a C stream, so that C writes out what is left if a host exits.
  `write-byte` locks it only for standard output and error, which other threads share. The constant slots of dead code are reused,
  with a free tail excluded from scans and images. A guarded pointer nothing reaches has its value put on a list for Shen.
  That value is a root until then, so nothing has to come back
  from the dead, and what one value uses outlasts it. The list's pair takes less to-space than the pointer, which is not copied, leaves free.
- **Repeated pointers** are skipped while scanning, which matters for the Prolog engine's big vectors.

On Windows the collection threshold can grow without backing the full heap.
As allocations need space, the runtime extends a common writable prefix in
all three regions. Either copying space can then hold all the survivors and
new objects even if Windows refuses the next extension.

For debugging, `make GUARD_PAGES=1` reserves an extra 64 KiB after each
movable table and each large block allocated by the runtime. Only the
prefix rounded up to 64 KiB becomes writable. Padding goes before the
first word so even a one-word overrun hits the guard. The capacity or
block size gives the original mapping address on release. A hardware
fault here bypasses the compiler's trap diagnostics.

Under GC stress the guarded collector also poisons the evacuated survivor
space as usual, then asks macOS or Linux to deny access to it. It waits
until heap growth finishes, even when the allocation that triggered the
collection fails. On success it records zero writable words for that
space, leaving the heap budget unchanged. The next collection restores
write access before moving any roots. Image restore also needs write
access to the first survivor space. Windows and failed protection requests
leave the poison readable.

`shen-jit.trim-heap` collects, frees spare large blocks and releases unused pages.
Linux uses `MADV_DONTNEED`. Windows lowers the allocation limit before decommitting
the tails so it can grow again even if only some requests succeed. On macOS the
collector prepares a fresh reservation, releases the inactive copying space when
page alignment allows, then copies survivors and releases the rest of the old heap.
If it cannot prepare the new regions, it collects in the existing heap and returns
`false`. Stress runs keep all three heap regions intact to preserve poison from
earlier collections.

**The program space** is a range of reserved address space, committed as it fills, that collections neither copy nor scan:
a pointer into it is recognised by one range test and left as it is. Every symbol has a slot at its start. A definition,
once installed, is copied there with all it reaches: its code objects, bytecode, constants and inline body: pairs,
strings, floats, symbols, code and closures that capture nothing: the definition's, and that of each lambda or freeze in it
that captures nothing, which the loader makes as it builds the code and puts in the constant slot that held it, so that
evaluating one allocates nothing and gives the same closure each time. Code holds only what the reader
makes, symbols, numbers, strings, booleans and lists of them, so every definition goes there: one whose code holds
anything else, such as a vector put into a form given to `eval`, is refused when it is installed, and a check before
copying makes sure it leaves nothing behind. A foreign function goes there too, with its description: a vector, but
one only the FFI library makes and only the runtime reads. Grammar loops keep their byte tables as strings for the same
reason. So nothing in the space points into the heap, function cells point only into it, and neither they nor the
constant slots of its code are scanned or freed. What it holds stays, a redefined function's old version included. A
symbol that it refers to is published: its name moves there too, and it is never dropped. A collection marks the other
symbols it reaches, which are the only things in the space it writes to, and frees the slots of those nothing needs,
until isolates exist (below).

To install a definition, the builder records each object's address and its
offset in the block it will take. The entries in this map double as the work
list. Each new object goes at the end, and the hash table holds positions
in that order. Growing the table preserves the order. Shared tails and
cycles get one copy and even a deeply nested list needs no recursion.
Constant slots are part of the walk, except when a reinstalled leaf reuses permanent bytecode and
its slots. The loader passes the accepted old code to promotion. A fresh inline body can
require a new header even when the executable part stays the same. Promotion skips the
borrowed slots and attaches the old native entry only after the copy succeeds.
Once the graph passes, the builder publishes any new symbols first, since their names also take space.
It then takes one block for the definition. From here nothing can fail or collect. It copies the objects, translates
their references using the offsets and transfers the constant slots to the program. A failure to reserve the block
leaves the original slots and their ownership intact. Symbols already published stay published.

Floats are boxed, each a 16-byte object, and native code does their arithmetic and comparisons on its slow path, after the
test for fixnums fails, loading each operand into a float register and allocating the result in line. Code written by hand can keep them unboxed
in float registers, and 64-bit integers in word registers, which the collector never sees ([bytecode.md](bytecode.md), "Float and word registers").

The roots are the scanned extent of the guest stack, the global slots, heap constants, what C holds, and a few VM
fields. C holds values in explicitly registered locals, and in the roots that outlive a call (`shen_root_new`), which any OS
thread may delete, so a collection first drains its VM's list of those deleted.

The stack is scanned linearly, from its base to the published top, which three rules make sound:

- **Clear above the top.** Each collection clears the slots above the published top, up to a mark of how far the stack has been
  dirtied. Those slots are dead by the call-window invariants, and would hold stale pointers when a larger caller resumes. Slots at or above
  the mark hold fixnum zero or `V_CLEARED`, so functions need not initialise their slots.
- **Fresh stack pages scan as fixnum zero.** Only `shen-jit.trim-heap` shrinks the stack.
  It keeps the mark covering suspended frames plus room for leaf calls that skip the limit check.
- **Return addresses scan as fixnums.** Return labels are aligned to 4 bytes, so their low bits match the zero tag.

A suspended caller's slots below the call window can hold values it never reads again. Scanned as roots, they would let
a recursion keep every value its frames once held, such as each suffix of a string it walks. So a collection first
clears them. It walks the suspended frames from the innermost, using a word just before each return address: the window
in its low 16 bits and, above them, a bit for each of slots 2 to 49 that is dead after the call. The code before that
word has jumped, so nothing runs it, and the walk needs neither the program lock nor the table of sites. The adapter's
return address follows a zero word, which ends the walk, so frames below a call from C stay as they are.

The JIT finds the dead slots (`src/runtime/jit/liveness.shen0`) in one pass over the instructions, from last to first,
with the live slots in one word. All jumps but a loop's go forward, so a label's set is ready before any jump to it. A
jump that goes back takes every slot as live. Float, word and vector instructions name the slots they read and write. An error in a call can reach a
handler of the same function, whose label comes after the code it protects. So the pass also collects what the handlers
it has gone past read, and every earlier call keeps those slots, protected or not. If a handler's label comes first,
the function clears nothing. The emitter reads the same sets, to leave out stores that nothing reads. Nor does code with float, word or vector registers, nor a call that `shen-jit.apply` makes.

The frame that is running when a collection starts keeps its dead slots. A loop that makes one large object each turn
therefore still holds the last one while it allocates the next, and needs room for both under `SHEN_JIT_MAX_HEAP`. A
collection inside a function that the loop calls clears the slot, as the loop's frame is then suspended.

Under `SHEN_JIT_GC_STRESS` the collector also overwrites where objects were, and new objects go past those words for as long as they
fit, so that a stale pointer fails at once. `SHEN_JIT_SLOW_PRIMS` sends primitive operations to C for
`make test-differential`. The JIT still fuses `shen-jit.inlined?` guards with
their branches so redefinition and tracking can patch them.

## The builder and isolates

A program runs as isolates over one program: each runs the program's definitions on an OS thread
of its own, with its own heap, globals and property list, inherits nothing, and talks to others
only through channels. Only the builder, the isolate a program starts as, defines: it alone
installs code and records arities, and in any other VM `eval`, `eval-kl`, installing, foreign
definitions and recording an arity raise an error. Any isolate may give a global its number, as
below.

The runtime is split the same way. What every isolate will share is a `Program`: the program space,
the published symbols, function cells with arities, constant slots, global numbering, and the JIT
with its native code. A `VM` is one context, pointing at its program: heap, stack, handlers, global
slots, its own symbols and C roots. Emitted code reads only the context through the
VM register, and reaches cells and constants at addresses that never move. Only the builder's collections scan and
sweep temporary constants, which can point into its heap. Only the builder reads their ownership
metadata. Installing anonymous code can raise the maximum frame size while workers collect.
The builder alone updates this bound. Workers read it atomically when clearing the stack.
The previous bound already covers all code they can run, since named definitions cannot
change while a worker runs.

What a running program needs without the builder's state is program, outside the heap: code and
symbols in the program space, arities beside function cells, and global numbers. `fn` makes a
name's lambda form when first asked, from the arity, and keeps it in the property vector: the
builder compiles it, as before, and an isolate, which cannot evaluate, makes it from a template
whose last call reads the name's function cell inline. A primitive's cell holds a definition
made from a code object at startup, so a template can call primitives too.

An isolate starts as a program does: its globals are unbound, the program's constants are
put back, the standard streams made, and the port's `shen-jit.start-isolate` sets the run
state with the kernel's starting values: a new property vector, Prolog's memory and
counters, the printer's settings, and `gensym` counting from a base of its own, so that
names made in two isolates never meet.

**The interface.** The port defines the `isolate` and `channel` namespaces over one primitive,
`shen-jit.isolate`, which takes an operation's number. Their functions are system functions, as
the kernel's are, so a namespace leaves them unqualified, and the namespaces publish their
exports for clients that use a prefix. Their types, declarations and datatypes are Shen source
that `shen-jit.initialise` evaluates as the image is built, since the tool that compiles the
port's Shen source takes definitions only; what the datatypes define is left off
`shen.*userdefs*`.

**Spawning** (`src/runtime/concurrency/isolates.shen0`). `isolate.spawn` takes the name of a function of one argument
whose procedure is in the program space, and a value, which it copies into a fragment
outside every heap. The fragment has room for at least 32 words of data. Under the isolates' lock it takes a
record, hands over the channels it gives and counts the isolate as running. It creates the thread after
releasing the lock, and takes everything back if there is no thread. The new thread makes a context
(`worker.open` in `src/runtime/concurrency/worker.shen0`), with a heap that
reserves up to 8 GiB for each region, a small stack that grows, and a slot for each global
number. Reserving and releasing 64 GiB per region took most of a spawn. It
starts as above and copies the fragment into its heap.

A worker has two mappings, its heap and one block for everything else that is private. The
block begins with the header, the areas of fixed small size and first places for the tables
that every worker fills, all committed by one call. The ranges for the stack, the globals
and the roots follow. What every worker touches lies together on a few pages. A table that
outgrows its place moves to a mapping of its own. This matters because mapping, committing and
unmapping memory, and the first touch of each page, all take one lock of the process, for which
isolates that start or end at the same time wait. With `GUARD_PAGES=1` each table has its own
mapping from the start.

On Windows, `threads.create` (`src/runtime/platform/windows.shen0`) passes an
8 MiB stack size with `STACK_SIZE_PARAM_IS_A_RESERVATION` to `_beginthreadex`,
so Windows reserves 8 MiB and commits pages on demand as the stack grows.

Workers copy the builder's immutable I/O and loader entry points. Each thread
calls the shared errno accessor to obtain its own slot. Input cursors, scratch
buffers and stack limits are private.

On macOS the builder can retain one worker's mappings. A worker qualifies
only if it never collected, still has the initial 128 KiB allocation area,
owns no pinned blocks and has at most 1 MiB of tracked private capacity.
The isolate lock gives the mappings to at most one new thread. Before use it
clears the header, private tables, stack, globals and allocation area. It
retains the mapped bases and capacities. Neither survivor space has been
used. Trimming the builder's heap or destroying it releases the spare.

**Copying.** A channel queues a fixnum directly. Other messages and spawn arguments go
through one copier. The sender plans the graph in a table that maps each object to its
offset in the copy. Entering an object before following its fields preserves sharing and
cycles. The table doubles as a queue. No part of the copy occupies the sender's heap.
Symbols, constants, the program's functions and the closures its code makes once cross by
pointer.

The sender follows a list's spine before visiting its heads. It writes each pair directly
into the fragment. If the next entry names the tail, the sender takes its offset from
that entry, saving a table lookup. A tail already seen can be anywhere in the table.
The sender looks it up like any other reference into the graph.

Before taking any blocks, the receiver asks the heap to reserve room for the whole
message. This can collect. The receiver then takes the blocks, copies the contiguous
part into its heap and adjusts pointers into that part by the distance it moved. It
frees the fragment afterward.
A byte buffer or string whose object size reaches 256 KiB has its own block in the fragment. It
is not copied in: the block becomes one of the receiver's large objects as it is, so a big
message costs one copy, in the sender, and the receiver's collections never copy it.
The sender takes the block from `malloc`, and failed delivery or the collection that finds it dead gives it back to `free`.
Closures in a heap, streams, pointers, code and the end of a stream are refused. A receive endpoint moves only in a
spawn's argument, marked by `channel.give`, which hands its channel to the child.

**Channels.** A table outside every heap, under the isolates' lock, holds each channel's
queue of fragments, copied into the receiver's heap as it receives, its receiver, and the
senders waiting while it is full. An endpoint is an absvector `[Tag Index Generation]`, whose
tag is a port function that prints it; freeing a channel raises its slot's generation, so a
stale endpoint raises "channel closed". Generations start from a seed taken from the clock as
the first isolate starts, so an endpoint or isolate saved in an image matches nothing in the
next run. At the end of a stream the primitive gives a marker,
`shen-jit.end-of-stream`, which nothing can send; the port's `channel.receive` turns it into
"channel closed" and `channel.next` into `[closed]`, and `channel.wait-any`'s `[]` becomes
`[timeout]`.

Each isolate waits on a condition of its own. Under the lock, `channel.receive`,
`channel.receive-any` and `channel.wait-any` check for cancellation, then look for the first
ready endpoint in order. If they must sleep, they mark just those channels so a send or close
can wake them. They repeat the checks on waking, even when the deadline expires. A zero-time
poll checks once without reading the clock. A receive takes the message under the lock and
copies it into the heap after unlocking. A timed wait only reports the endpoint, so a supervisor
can look at a socket or a clock between waits without consuming messages.

A monitor is a channel of capacity 1 that gets `[down I Reason]` when I
ends, and is closed then, so that what reads it again does not wait for ever; one made while I is
ending waits for it to have ended, as the isolate counts as running until then. `kill` marks the isolate, which raises "killed", once, at its next channel operation or
`isolate.check-kill`, even if the kill came before it started, so that its handlers clean up
what its argument holds, and wakes it if it waits on a channel: an isolate needs no safe points,
and code compiled for one is what any program runs. What waits on
something else, as the I/O library's socket waits do in slices of 100 ms, calls
`isolate.check-kill` between them; in the builder, or before isolates exist, it does nothing. An
isolate that cannot start, for want of memory for its context, tells its monitors too. A down
message is laid out by hand outside every heap, from the record, so that it is made under the lock
that tells the monitors; if it cannot be made, the monitor is closed all the same, so that nothing
waits on it for ever. An isolate that ends first runs, once, what it registered with
`shen-jit.at-end`; then what it registered with `shen-jit.at-guards-dead`, as the handle library's
sweep, in rounds: a collection finds dead the guarded pointers nothing reaches, and a release may
use another handle, which outlives it until that release has run and so dies in a later round. Only
what dies is released, so always in that order and with the globals a release may read still there;
what the argument slots of calls to C and the error last caught hold is dead by then, and cleared
before each round, and rounds go on while a collection finds a guard dead. A collection inside a
release may find more dead; they stay queued for the next round. What its globals still hold is left
to the system, as a program's is when it ends. Then it closes its files, keeps why it ended in its
record, and in one hold of the lock tells its monitors, frees the channels it receives on and counts
as ended; then its context goes. The record keeps why it ended, as a symbol or an error's text, so
that a monitor that comes after, as one made just after a spawn can, is told at once with the same
reason, until the record is used again with a new generation. Then, or for one that could not start,
the reason is `ended`.

**Scopes** are the port's, over spawning, monitors and kills, with nothing of their own in the runtime: a scope
is an absvector of its owner, the isolate that made it, and `[I | Monitor]` for each isolate spawned
in it and not yet seen to end. `isolate.spawn-in` adds one through `spawn-each`, which stops it if
adding fails. Its spawn makes the monitor too and gives `[I | Monitor]`, as the record could be used again before a
separate `isolate.monitor`. It makes the monitor's channel itself, since a receiver that a program holds may watch another
isolate or belong to one. Once the scope's function returns, it reads the monitors with `channel.receive-any`,
killing the rest at the first failure; if the function or that wait raises, it kills them all and
reads each monitor in turn. A kill that comes then is caught and the read tried again, and
"killed" raised once all have ended, so that a scope inside a killed isolate still waits for its
own; any other error, a Ctrl-C's in the builder, ends the wait, as the REPL then kills what the input
spawned. The owner is checked at each spawn, as a scope sent to another isolate arrives as a copy,
or is refused once it holds monitors, which are receive endpoints. When the entries reach a limit,
16 at first and then twice what is left, a spawn first reads the monitors that `channel.wait-any`
finds ready, so that a scope a server keeps open does not grow with each isolate it ever had.
Kills still land at channel operations only: one at any call would let it fall between a library's
acquiring a socket or file and its handler for it.

**The program is fixed while isolates run.** Defining, foreign definitions and arities are
refused while an isolate other than the builder has not ended, so nothing patches the code
isolates run, and the builder never has to stop them. Once they have all ended, the builder
defines again. One program lock guards what isolates still add to the program: code compiled at
a first call, the JIT's tables, which backtraces read, the list of native code, published names,
the numbers of globals, and the address of a C function when it is first called. Later calls of
that function read its address without the lock. The lock is recursive, as the builder collects
while it holds it. It is mostly held for a fraction of a microsecond, less than it takes to sleep and
be woken, so a thread tries it up to 20 times before it waits. More tries cost more than they save once
many threads want it. A collection of the builder takes it only to sweep the native code of functions that died.
Isolates add to the program during the rest: nothing in the builder's heap refers to what they add,
and the builder moves nothing that they use.

**Symbols.** Compiled code first looks for a name in its VM's table of 1,024 symbols that it
found lately, and calls the runtime if it is not there. A name joins when it is looked up
again, and not when it is made. The top 16 bits of an entry hold part
of the name's hash, which rules out nearly every other name without a load. The table keeps no
symbol alive. A collection can free one that it still holds, whose header is then zero until the
slot is used again, so a lookup tests the header and then compares the whole name.

Interning reserves room in the destination table before taking a symbol slot.
The builder can keep a private name on its heap. Publishing the symbol first makes its
name permanent and sets the published bit, then inserts it into the program's table.
At the first spawn the builder prepares the isolate tags and constants and reserves
room for the remaining private symbols together. It discards its weak table only once
all have been published. If startup fails, a retry keeps the identities of the symbols
already published.

After that, an isolate interning a new name checks again under the program lock and
constructs the symbol with a permanent name. Every isolate sees one symbol for that name,
so symbols cross by pointer. The table of published symbols is read without the lock. A lookup
takes one pointer to an array with its own capacity. Growth copies every entry before
replacing that pointer and keeps the old array for readers until shutdown. A lookup can
miss a concurrent insertion, so only writers need to check again under the lock. No
symbol is freed once isolates exist, so names that come from outside belong in strings. Any
isolate may number a global under the same lock. Each VM has slots for the published
count rounded up to a batch of 256. A worker joins the table with room for that count. Starting
a new batch takes the table lock too, commits slots in all live VMs and publishes the count
before unlocking. If any commitment fails, the count stays at the boundary for retry. Within a
batch only the count advances. The symbol gets its number last. Its function cell, kind
and flags share that word, so even readers of those fields load it atomically. C code using
the number acquires the publication. Native code uses the loaded number directly in the
slot address.

The first thread to end the process runs the profiler and statistics reports once.
An explicit exit passes its VM directly. At normal exit only the registering thread
has a reference to the builder for reporting. Only the builder counts its live heap
and roots. An exit while isolates run takes the program lock before the reports and
keeps it until the process ends, so nothing adds to the counts or the native code meanwhile.

**Grammars** compile their loops once the functions their guards call exist, which is after
the form defining the rule has run: the kernel expands a whole file before it evaluates any of
it, so a loop compiles at its first call. Worker isolates can JIT-compile installed code but cannot install new definitions. A program that parses
in isolates calls `grammar.finish` in the builder before it spawns them, as `http.listen` does,
which compiles the loops still pending and prepares the streaming variants of the rules that
reads name; an image saved after it carries them made. In an isolate, a loop or variant never
made is refused, saying to call it. The stub that stands for a loop until then is defined with
sealing off, as the loop replaces it, so code compiled against it reaches the loop by name; the
loop is sealed if sealing is on when it is made. A typed rule and a read variant have stubs of the
same kind. A typed rule's is defined before `<rule>.parse` and the other functions typed code
calls it through: compiled first, while sealing is on, a forward sealed call could bind to the stub during JIT
compilation or execution and keep calling it after replacement.

A function goes to an isolate by its name, a published symbol, and the isolate gets it with
`fn`; what `fn` makes is a closure in a heap, which does not cross. A foreign function found at
its first call in one isolate is found for all: they store the same address.

**The HTTP listener** (`lib/http/listener.shen`) is a supervisor in the program that calls
`http.run`, and an isolate for each connection, given the accepted descriptor, the handler's name
and its arguments, the request options, a sender to the supervisor's channel, and the receive
endpoint of a channel of its own, which the supervisor closes to ask it to stop. While there is
room it polls the listener in slices of 50 ms; otherwise it waits on its channel and the
connections' monitors. A connection tells it once that it failed, before it ends, and a handler
once that it asked to stop. Once the grace has passed it kills the connections left, which a
kill reaches in their next socket wait.

**Shared storage.** `isolate.share` checks the graph by the same rules as a send.
It records each object's offset in the program block it will need, skipping objects already
in program space. It plans a list's spine together up to a tail already seen or in program
space, so walking the list later stays local even in a graph of many lists.
Once the graph has passed, the message copier fills one block in program space directly
from the originals, marking each new vector and byte buffer shared by bit 7 of its header.
It holds the program lock from reservation through
the last write. Walking program space at the REPL takes that lock too.
For an ordinary image the builder holds it while copying and rebasing the snapshot.
Workers may still publish native entries, foreign addresses and sealed bindings, so the
snapshot reads those words atomically and discards process-local addresses. Once all
six parts are independent, the builder releases the lock before opening the file.
The shared copy holds no heap pointers. Collections leave it alone, any isolate reads it by
pointer, and an image saves it with the program. Nothing changes
it: code that stores into a vector or buffer tests the header's whole low byte, which a shared
one fails, and C refuses it, `shen_vector_set` too, as it refuses changing a dictionary whose
buckets or entries are shared, even through an unshared copy of its wrapper, while code that reads
masks the bit out, so neither pays for it. That replaced testing on every store whether the
address lies in the program space, which would have added the space's bounds, a subtraction and
a comparison to every store. It is never freed. C given a shared buffer must not write into it.

**Signals.** A Ctrl-C is the builder's: isolates start with SIGINT blocked. Whether loops test for
an interrupt is the program's, as its code is shared: only code compiled once the REPL catches
Ctrl-C does, by any isolate, and everything is compiled again then, under the program lock, under
which isolates also add to the program space that the walk reads. The builder waits on a
channel in slices of 50 ms, as a signal handler cannot wake it, and raises "interrupted" between
them. Isolates read standard input one at a time, through one buffer: the one whose turn it is waits
for input in slices of 100 ms, between which a kill reaches it, and one waiting for its turn tries
every 10 ms, so that a Ctrl-C or a kill reaches it too, which waiting on a mutex would not let it.
On Windows the read itself waits, which a kill cannot end: one reaches an isolate waiting for input
once input comes. Each REPL input notes how many isolates had been spawned, the count that numbers
their gensyms, and a Ctrl-C that stops it kills those numbered after. `SIGPIPE` has a handler that
does nothing, set at startup, so that a write to a closed pipe fails and raises; being a handler and
not `SIG_IGN`, exec resets it, and a child finds the default.

**Not yet.** A channel whose receive endpoint is dropped stays until its receiver ends.

## Calling C

Foreign functions are procedures entered through one shared stub, so a call needs no new instruction and no code per signature. See
[ffi.md](ffi.md).

Memory outside the heap is a pointer with a length, and the byte primitives take one as they take a buffer. Their compiled code tests for a buffer, as it always has, so a buffer's path
is unchanged. A loop that reads through a parameter it never changes, or through a slot written once before it, works these out once on the way in ([bytecode.md](bytecode.md), "Byte buffers and bit operations"). Otherwise, what is not a buffer leaves through an out-of-line block that tests for a pointer, loads its length and address into the registers the buffer's length and base would be in, and comes back for the
same bounds check and access. A pointer that is dead or has no length has length 0, so nothing else needs to test for that.

## Datalog

`lib/datalog.shen` is Shen, loaded on request, and the JIT knows nothing of it. A program is checked into relations and rules, and planned: relations
by strongly connected components in dependency order, and each rule as an order of joins, the atom with the most columns known going next. In a
recursive component a rule has one variant for each of its atoms in that component, which reads that relation's new tuples and goes first, as a new
derivation must use a new tuple somewhere. So that a derivation from several new tuples is made once, by the variant of the first atom to read one,
the component's atoms before that one read only the old tuples, from before the round's new ones, and those after it read all: a scan stops where
the new tuples begin, a walk along an index's chain, which runs from the newest, skips those, and a probe of the table ignores them. Join order is chosen as a run goes, from the sizes of the relations, and again when one has doubled: the next atom is the one expected to give the fewest tuples for what is known, from
an index's tuples per key if it has one, and otherwise as if the columns were alike and independent. Each order becomes code, described below, kept with the program, as a rule has only so many orders.

An isolate cannot compile, so `datalog.share` prepares a program in the builder: a run on no facts with no sizes to go by
compiles every rule's and variant's plan in that order, every rule's whole plan in it too, and the closures that facts,
queries and keyed relations call, each a function installed once and taken with `fn`; the program goes out as a shared
value with every plan made so far, which `datalog.use` puts in an isolate's property list. There a run takes the plan
the sizes choose if it was made, then the same plan with no sizes, and otherwise the whole rule's, which reads all
tuples where a variant reads the new ones: all give the same tuples. Queries on columns with no prepared index scan, and
a query by demand whose program the builder never made runs the whole program. A run in parts gives the keys of a program
whose rules keep their first column's key to isolates in turn, each running a copy whose rules hold only for its
keys, and keeps the databases they send back, with their hash tables, which are bytes, and without their indexes,
which hold closures and are made again by the first query that wants one.

A recursive program that does not run in parts runs its joins in isolates instead: each holds the whole database and
runs every component, and in each round of a recursive one takes only the new tuples whose next lookup's key columns
hash to it, by a test on the outer loop of each variant's plan, which the builder makes again for that (`owned`
sources). Each then sends every other the tuples it derived, as bytes on a channel for each pair, and adds theirs with a
native loop, so all start the next round with the same tuples, choose the same plans and stop together; the first
sends its database back. Interned values agree only if no rule makes a string, so such programs run whole. Every
isolate adds every new tuple, so `run-parallel` uses as many isolates as the program's last run says pay: none
unless its recursive rounds derived four times the tuples they kept, and only as many as get 50,000 derivations a
round.

A negated atom counts as a dependency too, so its relation's component comes first, and the checker refuses a program where a relation depends
on the negation of one in its own component. A negated atom is then a condition, like a comparison, placed as soon as its variables are bound:
it probes the relation's own table for a whole tuple, an index for some columns, and asks only whether the relation is empty for none.
The reference evaluator does not use the components: it numbers strata from the rules and runs each to a fixed point in turn.

`(= V E)` whose `V` nothing has bound yet, once everything in `E` is, becomes a step that binds `V`, which may make other conditions ready and lets the
atoms after it look `V` up. In a kernel, each operation of an expression goes to a word register and is checked to be 32 bits, the second operand
of each in the register after the first's, so that a few registers serve any depth; a bound variable keeps its register. A result outside 32 bits
returns a code above any place to start again from, and the KL around the kernel raises. Kernels have no division and cannot intern, so a plan that divides, takes a mean, works on strings or shifts by other than a constant from 0 to 31 is KL from the start. There a function with no value, division by zero or `to-number` of what is not a number, gives `[]`, which no value is, and a binding or comparison that meets it does not hold; the reference does the same.

The checker turns an aggregate into a condition that records its keys: the variables of its atom that appear elsewhere in the body. Its relation
is a dependency that must be complete, as a negated one is. Once its keys are bound it is a fold step, which binds its variable, or compares when
that is bound already. A kernel keeps its value in a register: a loop over the relation for no keys, a probe of its table for a whole tuple, and a
probe of an index and a walk along its chain for some columns. `min` and `max` start just outside 32 bits, where they stay over no tuples, and
a sum is checked once at the end, so that the order of the tuples cannot change whether it raises. KL folds in a loop function that returns the
value.

An equivalence keeps its classes, not their pairs. Rules add pairs to its own storage as to any relation's, an inbox that each merge empties into a union-find: each value's entry is its class's cell, holding the root, the size, the members and whether it changed, so that a join looks each value up once and re-points only the smaller class's values. The classes that changed are then laid out again at the end of a buffer of five words a position: a value, its class's range of positions, and the range of the part of it that was one class when last laid out, a value new since being a part of its own, whose range is empty. A class's pairs are its range, the old ones a value's part and the new ones the rest, and the new pairs are those of the positions from where the changed classes start, so semi-naive evaluation reads old and new pairs that are never stored. A class's earlier positions become holes, with empty ranges, and a table by value, an index of the buffer's first column, finds a value's latest position, and so the class it was in when last laid out; when the holes would outnumber the values, or the buffer or the table is full, every class is laid out again into new ones. Kernels scan an equivalence by position and class, look one value up by the table and walk its class, and check a pair by two probes and a comparison of the classes' starts, or for an old pair whether the second position is in the first's part; a negation leaves its block when a value has a position or two have one class, and an aggregate walks a class, or every position and its class. A lookup is estimated at the size of a pair's class, averaged over the pairs, which a skewed equivalence's largest class dominates, as a join's keys do. The reference adds the three rules of an equivalence instead, and runs them to a fixed point after each round, as a merge closes the classes. Demand computes an equivalence in full, as it does what is negated.

A relation of one tuple a key has a second table, by the columns before its last, whose entry for each key points at the best tuple so far. An insert that is not better is refused there. One that is better replaces in place a tuple that came in the same round, past the position the last merge left in the relation's meta, which no round has read; otherwise it is added, and the key's entry moves to it, leaving the other where it is, dead: storage still never deletes, and kernels read such a relation as any other. As the key table decides whether a tuple is new, the relation's own table, by whole tuples, takes them at the merge, by a kernel over the new range. Within its own recursion a dead tuple is still read, so a round reads each tuple that was the best of its key when a round ended, as the reference does until the component ends, and what holds does not depend on the order in which a round derives; it does depend on where rounds end, which is per component. When its component is done, the relation is made again from the tuples its keys point to, so later components read only those; an add evaluates again what reads one that changed, as a better tuple may have replaced one it read, and a recursion through one that grew or was given a fact, even one its key refused, as which tuples were the best when rounds ended depends on all the facts. The one exception is a bounded shortest path: a `min` relation alone in its recursion, seeded at zero by one rule and extended by another that adds an edge's weight, with no facts of its own and weights small enough that no sum tried can leave 32 bits. A shorter distance only improves what extends it, so such a recursion grows from its best distances. A lattice is such a relation whose better tuple holds the least upper bound of the old value and the new: for `bor` and `band` a kernel joins them in a register and adds the tuple only if that changed the value, and for a Shen function KL calls it inline, so those rules are KL. A rule that reads one of these from outside its recursion is in a later component, which reads only the best.

`datalog.add` notes each relation's size, its mark, adds the facts, and goes through the components in order. One that reads only relations that
grew, positively, goes on semi-naively: each relation that grew reads what is past its mark as new, every rule runs once with one variant for each
atom of such a relation, and the component's own rounds follow. One that negates or aggregates a relation that changed, or reads one that was
evaluated again, could lose tuples, so its relations are emptied, given their facts again, kept with the database for this, and the component runs
as in `datalog.run`. Plans and kernels are the same ones, kept with the program.

`datalog.remove` never deletes a tuple from storage, whose buffers, tables and index chains only grow. It takes the facts out of those the
database keeps, and goes through the components in order: one that holds a relation that lost a fact, or reads one evaluated again, is emptied to
its facts and evaluated again, and the rest stay. Deleting and rederiving would be faster for a small removal from a large recursive relation, but
would need storage that can delete, and so a check of each tuple in every kernel, or compacting after each removal.

Symbols and strings are interned, the program's own constants first, so that generated code can hold their numbers, and an integer is its own 32 bits, so that arithmetic and comparisons need no table. A record is interned too, in a table of its type's, after the relations in a run's state: a tuple of u32 columns, its constructor's number and its fields, as many as the type's widest constructor has, so that a column of that type holds the record's position there, and equal records are equal words. A body atom takes a record apart by reading its fields at that position, its tag checked first, as a field of another constructor may not be a record at all; a head, `=` or a lookup's key makes one as a head adds a tuple, found or added, and a kernel with no room in that table starts again as it does for the head. A relation's tuples are u32 columns one after another in a byte buffer, which the collector does not scan, with the
new tuples and those for the next round as ranges of it. A round reads only what was there when it began, so a loop can keep the buffer it started with while growing replaces the relation's. A table of 64-bit entries, open addressed, deduplicates: each holds the top half of its hash, which
also says where it goes when the table grows, and the tuple's position plus one. An index is such a table by key, for the first tuple with that key, and a chain of u32s for the rest, made for each set of columns this run's plans look up, when first needed. Keys that are a whole tuple use
the relation's own table. Inserting, finding, indexing and growing are kernels of word registers from `lib/native.shen`'s assembler, one for each shape of tuple or key.

Each join order is a kernel too, written with that library's structured control: a `for` over a scanned range, a probe and a `while` along an index's chain for a lookup, and the head's insert inline, so that it calls nothing. A variable costs no register,
as it is read from its tuple's column where it is used. When the relation it adds to has no room, the kernel returns where its outermost scan stood, plus one, and a KL function around it grows the relation and calls it again from there, which is sound as deriving a
tuple twice does no harm; below a first step that is not a scan, it starts again from the beginning. A plan that needs more registers than the assembler has, or that it refuses for any other reason, is compiled as KL through `eval-kl` instead, with a function for each atom's loop.
`datalog.query` rewrites a program by magic sets for the query's adornment, its columns bound by a constant or free, and keeps the result with the program, one for each adornment. Each relation the query reaches through positive atoms gets a copy for each adornment it is reached with, whose rules begin with a magic relation of the values asked for in its bound columns, and a rule that takes the relation's own facts. A magic relation's rules pass bindings from a rule's head through the atoms that bind more, in the order the planner would choose with no sizes, with the conditions that are ready, to the next atom of a copy. A relation read under a negation or an aggregate must be complete, so it keeps its own rules, with all it depends on, and no copy reads it, which also keeps the rewritten program stratified. The query's constants are the one fact of its magic relation. A database by demand keeps its facts and, for each adornment asked, a database of the rewritten program: a later query adds its constants as one more fact of the magic relation, so that only what it reaches anew is derived, and reads its answers by an index on the bound columns of the answering copy, as the copy holds the answers to every query before it. Adds and removals go to each of these databases. Asking any database reads so: a pattern's constants pick an index on their columns, started by the first such question, and its table and chain give the tuples to match.
Each merge has a number, larger than any before it, and a relation keeps the numbers of the merges its tuples came in. A round derives only from tuples merged before it: scans and chains read merged tuples, and so does a probe of a relation's table, which could otherwise see a tuple added earlier in the same round. So `datalog.explain` needs nothing recorded per tuple: for a tuple that is not a fact, it finds a rule instance whose atoms' tuples were all merged before it, which the derivation that made it is, and explains those in turn, which ends, as the numbers fall.
`datalog.run-naive` works from the definition, over lists, and shares only the checker and the components, which it evaluates in the same order, each a round of the rules that read nothing of it and then rounds of all its rules, as the rounds decide what a relation of one tuple a key reads.

## Left out on purpose

- **An interpreter.** A target without a native emitter could add one: the slot layout and instructions do not depend on the JIT. It would be
  selected for the whole VM, never mixed with native code.
- **A generational collector.** The C API is written so that one stays possible: see [ffi.md](ffi.md).
- **Bignums.** An integer result outside the 62-bit range raises an error.
