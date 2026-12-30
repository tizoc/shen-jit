# Garbage collection, heap limits and saved images

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Cheney semispace copying with inline bump allocation and no write barrier; a guest stack scanned linearly with no root
maps; an image is the live heap after a collection, with relative pointers. Ratios are new time over old. "Kernel suite"
is the Shen kernel's own test suite, which mostly loads and typechecks code, and "`tak`" is Prolog `tak`.

## A constant search from past the table's end (2026-12-25)

A search for free constant slots starts at a cursor kept for its size.
Filling the last hole leaves the cursor at the table's end, and releasing
that run then ends the table before it. The search stopped only at the
end exactly, so the next one ran on to memory it could not read. Two
refused definitions with a collection during the first were enough, and
the crash came in the good definition after them. Stop at or past the
end. Resetting the cursors on that release also worked, but clears 64
words each time.

## Checking values held across a collection (2026-12-24)

`make check-values` reports Shen values in `src/runtime` that are used
after a call that may collect, or that are where the collector does not
look. About 940 parameters, results and fields are named for what they
hold, and the build turns the names into `usize`.

The first version followed each function alone, with names for values,
fixed values and root slots. It needed a list of 61 reports with reasons,
because what makes most of them right is known only at the call: a word is
no pointer there, the call collects only to raise an error, or work memory
is empty. A list hides the next mistake in the same function, so it was
dropped.

A type that the compiler enforces was tried next, in a copy: an abstract
word with loads, casts and roots of its own. It moved the collector's
rules into Shen/0, or needed a conversion wherever a test shows that a
value cannot move.

The check now walks the whole program from its entry points. It walks a
call once for each set of words and state that it is given and remembers
what came out, about 9,500 times for the 2,037 functions of the Linux
ARM64 runtime. So it knows inside a call what the caller knew: the tags of
a word, whether it has moved, how many roots there are, whether a failure
waits and which work memory holds values. Three more names, for tables of
fixed values, work memory and raw bits, say where values may not go. There
are no reports and no list. What the check knows by name, such as the areas
of memory and the few functions that collect or publish roots, is in its
own source.

At first it covered nine runtimes and left out the runner, the embedded
runtime and the Linux x86-64 closed library. It now covers all 20 that the
build makes. The embedded one gave a report, for an error left set when
`embed.initialize` returned its status. That did no harm, as the runtime
was then destroyed.

The runtime was changed first, so that its source says what it relied on, as
described below.

In 20 places the source still says what the check cannot find out, and is
believed: `storage.promoted` (8), for what the loader has moved out of the
collected space, `storage.word` (9), for numbers in slots that also hold
values, `closed.unscanned` (2) and `heap.mapped` (1). Each only returns
its argument under another name.

Of 97 planted mistakes, such as reading an argument before an allocation,
closing a root's window early or ignoring a failed allocation, 6 turned
out to do no harm. The check reports 84 and misses 7: two values made from
numbers, two wrong tag tests before a load, a number stored in an object,
the address of a string's text given out as if it were outside the heap,
and a value that nothing keeps alive. `tests/check_values.py` keeps 27, at
least one for each kind of report. It checks the 20 runtimes and the copies
with mistakes side by side, 12 at a time, in 13 s on the M3 Max while a
backup ran. Nine runtimes and 24 copies, 8 at a time, then took 14 s, and
7 s on a quiet machine.

A value stored in the second word of a permanent object was let through at
first, wherever it was, for the names of new symbols. A symbol's cell is now
`slots`, as the collector updates its name, and the link that a free one
keeps there is a `storage.word`. A store through an address that still has
its tag is reported too, where the tag is known: in 3 of the 28 places that
could forget `value.ptr`.

A name for each function that only returns its argument was considered for
the check, so that only those would be believed. It would be a list to keep,
and there are only the four functions above.

## Reading values from their roots (2026-12-24)

Found while checking which words in `src/runtime` hold values across a call
that may collect. None of these is known to have failed, but each relied on
something that its source did not say:

- Helpers for errors, shifts, calls and inline guards took a value from a
  register and used it after code that may collect. They now read their
  arguments from the roots.
- An error stayed set after an isolate had printed it, after a function run
  at its end had raised one, and after the embedded runtime had returned it
  as a status. It is now cleared at each.
- `isolates` checks each name as it is made. It checked them all at the
  end, after nine calls that could each fail. `stage` checks `shen.fail!`
  before keeping it.
- An address in C is read by `pointer.address`, apart from `pointer.base`,
  which may also give an address inside an object.

The macOS runtime keeps its size. With primitive helpers forced, 5 million
vector reads and additions take 0.76 s instead of 0.83 s (Apple M3 Max).
Compiled list and string loops are unchanged.

## Finding words held across a collection (2026-12-23)

A probe over the Shen/0 compiler's checked code flagged each local word
read after a call with a path to `heap.collect`, `runtime.call` or
`foreign.foreign`. In the Linux ARM64 runtime 292 of 2,005 functions have
such a path and 116 hold a word across one. About 30 were read. Nearly
all held sizes, indexes, root slots, C addresses or permanent objects.

One was a bug. `isolates.invoke` kept its operation across the start of
isolates, which always collects, then showed it in an error. As the first
use of isolates, `(shen-jit.isolate [alpha beta gamma] 1 2)` reported
`[#<value> alpha beta gamma]` and crashed when every allocation collects.
The C reference was right. Other values are now refused before the start.

That probe could not tell Shen values from sizes, as both are `usize`.
The check described above replaced it.

## Reusing worker mappings on macOS (2026-12-23)

Sampling short-lived workers on the M3 Max showed repeated dynamic
loader lookups, page protection changes and unmapping. Workers now
reuse the builder's resolved functions and obtain their own errno
slot. On macOS the builder retains one small worker's mappings and
clears private state before reuse.

With a 256 MiB heap limit, nine batches of 1,200 spawn, monitor and
receive cycles measured 23.23 µs per cycle, down from 70.13 µs with
the heap-only cache. The C reference took 24.75 µs. The idle spare
retains about 1.25 GiB more virtual space. After 40 spawns at default
limits the launcher's RSS was 6,672 KiB versus 6,384 KiB before.
Trimming returned it to 5,792 KiB.

## Transferring large messages on Windows (2026-12-23)

On Windows x86-64 the sender allocates standalone fragments through
the heap's VirtualAlloc path. It copies the payload once. The receiver
adopts the block, and both failed delivery and collection release it
through VirtualFree.

Across seven runs of 1,024 half-MiB messages, replacing malloc reduced
the median from 194 to 117 ms with one worker and from 93 to 74 ms with
four. The C reference took 170 and 89 ms respectively.

## Sizing VM reservations and growing tables (2026-12-23)

The launcher and embedded libraries size the collector's three regions
after reading the heap limit. If the full program tables do not fit,
the builder retries with smaller tables and checks that there is room
for the heap and deferred allocations before accepting a reservation.

Generated code can retain constant slot addresses while the ownership
table grows independently. Foreign root boxes live in nonmoving blocks
behind a growable directory. Each VM reserves 128 MiB for temporary roots
so nested callbacks can retain pointers. Workers borrow the program ranges
and allocate private scratch tables on demand.

On Linux ARM64 in Docker on the M3 Max, the launcher waiting for input
used 234.46 GiB of virtual space (8.8 MiB resident), down from 516.33 GiB
at 29e594c7. The C launcher used 234.19 GiB (6.2 MiB resident). One
blocked worker added 25.39 GiB, down from 153.26 GiB, against 25.26 GiB
for C. With a 256 MiB heap limit the launcher used 43.21 GiB and a worker
added 2.14 GiB. The embedded host returned to 64 mappings after 51 open
and close cycles. On macOS the launcher's virtual size fell from 907.4
to 625.5 GiB including system mappings.

Linux showed 56 writable mappings for the launcher versus 22–23 for C.
Of these, 28 were shared 256 KiB writable aliases for JIT slabs. The
emitter's 128 MiB workspace holds instructions and relocations growing
from opposite ends. A 16 MiB test build saved 112 MiB of writable address
space but left the workspace's resident size unchanged at about 4 MiB.
Keep the full capacity and separate writable and executable aliases.

## Design choices (2026-11-01)

- **Semispace copying.** The earlier prototype's generational collector had a `heap.c` of about 2,900 lines, with
  non-moving old spaces, remembered sets and root maps. The first collector and image code here took 439 lines.
- **Rejected: precise root maps and values in registers across calls.** They need root analysis in the compiler, the
  largest source of complexity in the earlier prototype, whose own trials rejected those registers (18.9% more code).
- **Rejected: a non-moving mark-sweep old space** (page types, free lists, an estimated 400–600 lines). Reconsider only
  if long-running programs with large live heaps become a real workload, or C needs stable addresses.
- **Pairs stay two words with no header.** Rejected: a header on every pair (half as much memory again per pair) and
  separate pair storage with its own scan cursor.

## What collections copy (2026-11-01, Apple M3 Max)

Gate: stop if collection stays under about 10%. Share of time and longest pause: kernel suite 13.4%, 2.2 ms; the suite
four times in one process 23.3%, 10.3 ms; `tak` 46.5%, 12.8 ms; realistic applications 2%, 0.4 ms. The image, assumed to
be the main cost, is 141K words (1.2 MB), while a suite run copies 77K–700K words per collection besides it. Over four
runs global cells grow from 4.4K to 145K, with about 72K interned symbols, mostly `gensym` names, and constant slots from
7.9K to 45K.

**`tak` is not evidence** (decided 2026-11-04). It needlessly allocates big vectors, which a kernel hook could improve,
and its time moves with where collections land: allocating 4% less took it from 0.130 to 0.165 s (2026-11-01, M3 Max).
Nothing in the runtime changes for it alone.

## Non-moving image region: built twice, dropped twice

- **2026-11-01, with a write barrier** (M3 Max, against the plain collector), about 100 lines. Every suite passed, under
  stress too. Kernel suite: 25% less copied, collection 46 to 44–45 ms, longest pause slightly up. Applications:
  collection about three times less, on 2% of their run. `tak`: no better. The tightest vector-write loop got 5–12%
  slower. Reverted.
- **2026-11-04, without a barrier,** scanning the whole image at each collection, about 80 changed lines, to see whether
  it made smaller semispaces pay. Ryzen 5 5600X virtual machine, against the code before at 32 MB, at 16 MB with and
  without it: kernel suite 1.06, 1.07; short lists 0.96, 1.01; deep recursion 0.95, 0.99; `tuple create` 0.74, 0.80. A
  collection on short lists at 4 MB took about 217 µs instead of 330, where a fifth was hoped for: reading 700 KB through
  cold caches is bound by memory as well. Reverted.

## The program space (2026-11-12, Apple M3 Max, against 0.7)

Step 1 of the parallelism redesign, on the `new-parallelism` branch, to evaluate it. Every symbol has a slot of a
reserved range per VM that never moves, in one of two tables, published or not, and an installed definition is copied
there with all it reaches. A pointer into the range is one test in the copier and is not followed, and the constant
slots of code there are neither scanned nor freed. `program.c` is 450 lines with its comments, and about 490 lines
changed elsewhere, images included.

- **How it differs from the image region tried twice** (above): no barrier and no scan. Only what cannot change is
  copied, so nothing there points into the heap; a definition that reaches anything else, such as a grammar loop's
  byte table, stays in the heap, and a check before copying makes sure it leaves nothing behind.
- **Live heap at startup** 824 to 149 KB; 595 KB of objects and 1,713 published symbols in the space.
- **Collection time,** median of 7, alternating: kernel suite 17.0 to 13.0 ms (wall 181.4 to 180.7 ms); loading
  `lib/datalog.shen` 6.0 to 3.0 ms (79.1 to 77.6); startup 4.4 to 4.0 ms.
- **Workloads never used for tuning,** 7 rounds: startup 0.87, kernel suite 0.98, extension tests 0.95, stlib install
  1.01, contract examples 0.97, THORN set 1.03, L 0.90, schubert 0.94, ec 0.92. A symbol reached is marked in place
  instead of copied, which the provers' terms are full of.
- **Benchmark suite,** best of 12 samples each: 0.98 overall, median 0.99; `vector create (big)` 0.81 and `absvector
  create (big)` 0.80, the rows whose collections copied the program most often; nothing above 1.02 but the equality
  group's control loop, 1.08, which runs nothing.
- **Given up, as decided:** code replaced there is never freed. `tests/cli.sh`'s check that native code goes back to the
  JIT now evaluates expressions instead of redefining a function. A small definition's inline body names its
  parameters, so those symbols are published with it, bounded by the code kept.
- **A bug on the way.** A promotion that failed halfway left copies of nested code in the space, naming the slots of the
  heap code they came from. An image then marked those slots as the program's, so collections stopped scanning a live
  heap definition's constants, and a grammar loop's byte table moved under it. `make test-lib-stress` caught it, in the
  JSON image test. The check before copying keeps it from happening, and a copy that still fails, out of memory, names
  no slots and puts back those it changed.
- **Found in passing:** `tests/cli.sh`'s constant-reuse check fails to run on `main` too: its script stops on a free
  variable, `X`, so the check passes without testing anything.

## Global slots in the VM (2026-11-12, Apple M3 Max, against the program space above)

Step 2 of the parallelism redesign, on the same branch. A global's value leaves the root array for a slot inline after
the VM, in its own block of address space, committed as numbers grow. A symbol gets a number when code names it as a
global or it is set, and a dropped symbol's number is reused, with those above the last one kept trimmed as cells are.
Function cells stay in the root array, one per symbol instead of two entries. So a constant global is one load at a
fixed offset from the VM's register, and each VM has its own values, which isolates will need.

- **Roots:** 60 global slots at startup, where every one of 1,719 symbols had a value cell.
- **Reading and writing a global,** 50M iterations, 5 runs alternating: a constant global read 47 ms either way, a set
  26.9 against 27.7 ms, under 0.02 ns an iteration. A read through a symbol known only at run time was 54 to 60 ms with a
  test for a symbol with no number; slot 0 is always unbound, so a read needs no such test and goes to C as an unbound
  one does, and without it 54 either way. Only a store tests.
- **Workloads never used for tuning,** 7 rounds: 0.97 to 1.02 (THORN 1.01 to 1.02, kernel suite 1.00). Benchmark suite,
  best of 12 samples: 1.00. Neutral, as the design expected.
- **Left for the step that adds isolates,** as they do nothing without them: a dictionary for an isolate's own symbols,
  which have no number, the port's isolate start, empty property lists with the arity table moved into the program
  space, and the proposed `fn` templates, guards on installing and `gensym` ranges. The owner asked for them at once,
  below.

## What an isolate needs without the builder (2026-11-12, Apple M3 Max, against the global slots above)

The rest of step 2, built before isolates exist, so `test_kl --isolate` starts one in a VM
that was the builder: its globals cleared, the program's constants put back, `sj_start_isolate` and the port's
`shen-jit.start-isolate` setting the run state. Twenty checks run a program there: printing, Prolog, `gensym` counting
from the isolate's base, `fn` at one, two and five arguments and on a primitive, arities, a property list and globals
of its own (one through the dictionary), and `eval`, `eval-kl` and installing refused. They pass, under a collection
at every allocation too.

- **The builder flag and guards:** a VM is the builder until an isolate starts in it. Installing, foreign definitions and
  recording an arity refuse elsewhere, in C; `eval` and `eval-kl` refuse first, in the port, on `shen-jit.*isolate*`,
  which only an isolate sets, so the builder needs nothing set before its startup evaluates.
- **The dictionary:** where only the builder numbers globals, an isolate keeps the value of a global with no number by
  symbol, in an open-addressing table that collections walk, needing no rehash as a symbol's hash comes from its name.
- **Arities beside function cells:** two entries per symbol again, function and arity, with `shen-jit.arity` and
  `shen-jit.set-arity`; six kernel functions read or wrote the property.
- **`fn`.** Templates over the arity, whose last call reads the name's function cell inline (`shen-jit.function`),
  were tried first, in place of lambda forms. 20M calls through a one-argument closure took 46 ms against 27, as a
  compiled form inlines a small callee, and through a two-argument one 117 against 49, as stage 0 code has no
  `entry`. Lowering the templates of two to four at startup brought that to 84. A template made per `fn` call also
  allocated, and the kernel suite read 1.04 alone, with a collection more. So `fn` makes the form when first asked
  and keeps it, as the port did before: compiled in the builder, from a template in an isolate. The builder is back to
  27 and 49; making 2M closures through `fn` takes 36 ms against 31, a lookup more.
- **Two things a template needed.** Calling a symbol's value does not call its function, so `shen-jit.function` reads
  the cell; a primitive's cell was empty, as compiled code calls it in line, so each gets a definition made from a code
  object at startup. And a value call with several arguments went one at a time unless the closure had an `entry`, which
  a definition's never has, so it failed: `jump-unless-entry` now also lets through a closure whose code takes exactly
  that many, and a foreign function of that arity. Past four arguments a template uses `shen-jit.apply`, a nested call.
- **Workloads never used for tuning,** 7 rounds against the global slots above: 0.96 to 1.01. Benchmark suite, best
  of 12 samples: 1.00, median 1.00; `symbol equality (true)`, `shen.sysfunc? (false)` and a control loop at 1.05
  to 1.06, rows that move with placement. The machine had a load of 4 to 5 from other work; the runs alternated.

## The program apart from the VM (2026-11-12, Apple M3 Max, against the build above)

The first piece of step 3: what isolates will share moves out of `VM` into `Program`, which a VM points at: the
program space, published symbols, function cells and arities, constant slots, global numbering, the native-code list
and the JIT. A VM is now a context: heap, stack, handlers, global slots, the dictionary, its own symbols and the
rest. Emitted code reads only the context through the VM register, except `shen-jit.function`, which loads the
program pointer first. The program's roots may point into one heap, its owner's, the builder's, and only that
context's collections scan and sweep them. About 300 references changed, mechanically.

- **Cost,** alternating against the build above: workloads never used for tuning 0.97 to 1.02; benchmark suite,
  best of 12 samples, 1.00, median 1.00, no row above 1.04. Nothing.

- **What would not be shared,** listed with a program that walks every function cell: at startup, none of 1,225
  definitions stays in the heap. With the I/O, socket, JSON and Datalog libraries loaded, 34 of 2,611 do, all foreign
  functions, whose descriptor is a vector, which promotion refuses as mutable. A JSON parse then compiles grammar
  loops, and four stay, each for its byte table. Both need a way to be shared before isolates can call them.

## Foreign functions and byte tables in the program space (2026-11-12, Apple M3 Max, against the split above)

So that isolates can call them, the two kinds of definition that stayed in the heap go into the program space.

- **Foreign functions:** `shen-jit.foreign` copies the procedure and its description there. The description is a
  vector, which promotion refuses in general, but the FFI library makes it fresh, fills it once and keeps nothing
  (`ffi.define`), and only the runtime reads it. The address found at the first call is a raw field.
- **Byte tables:** the byte primitives read strings, and refuse to store into one, and the grammar library makes each
  table a string. A string is laid out as a byte buffer, so the inline read tests the type through a mask that lets
  both through, with no more instructions; stores keep the exact test. Considered: an immutable vector type, which
  would duplicate shared storage, step 5's way to make any value immutable; and read-only byte buffers, which would add
  a test to every store.
- **Result:** with the I/O, socket, JSON and Datalog libraries loaded and a JSON parse run, none of 2,611 definitions
  stays in the heap.
- **A bug on the way:** the read compared the masked header with the unmasked constant, so every inline read went to
  C. Strings and buffers still read right, slowly; `tests/native.shen` caught it, where a slow path assumed a failure.
- **Parsing:** 30 parses of 270 KB of JSON, five runs alternating, 3.93 to 3.96 s with tables as strings against 3.95
  to 4.14 s with byte buffers, a first run of 5.5 s left out.
- **Elsewhere,** alternating against the split: workloads never used for tuning 0.97 to 1.02 over 11 rounds, where a
  first run of 7, with the machine at a load of 3, read 1.04 to 1.06 on three rows; the kernel suite alone 0.99;
  benchmark suite 1.00.

## Copying (2026-11-02, M3 Max, against the build before)

- **No `memcpy` per object,** about 10 lines. `memmove` was 61% of a run that spent 63.5% collecting. Kernel suite
  collection 0.052 to 0.039 s, longest pause 2.65 to 2.1 ms; `tak` 0.136 to 0.107 s.
- **List spines copied at once,** about 15 lines. Breadth-first copying scattered a surviving list's pairs among the live
  heap. `reverse` of such a list 1.67 to 0.90–1.11 ns per element at 1,000 elements, 1.85 to 1.15 at 10,000; the benchmark
  campaign 1.006 open and 0.997 sealed; `shen.sysfunc?` 14–22% faster.
- **Repeated pointers in a scan,** about 5 lines. `absvector` fills every slot with `shen.fail!`, and a Prolog query's
  vector holds a million. `tak`'s 26 collections 0.193 to 0.147 s.
- **Large objects apart,** about 170 lines. Vectors and strings of 32K words (256 KB) or more get their own block, marked
  and scanned in place. A dead block is kept until the next collection for an object of the same size, so a query does not
  touch 8 MB of new pages each time. `tak` collection 0.120 to 0.046 s and the run 0.247 to 0.179 s; short-lived pairs
  beside a live 2M-element vector 0.075 to 0.040 s. First try: leaving them out of the semispace sizing kept 32 MB, doubled
  the collections and lost the gain.

## Symbols and dead code (2026-11-02, M3 Max)

- **Weak intern table,** about 60 lines, after a 14-line lowerer fix that stopped a `gensym` per inlined argument. After four
  kernel-suite runs in one process, before, with the fix and with the table: symbols 86.4K, 61.1K, 16.5K; live heap 12.1, 9.3,
  6.7 MB; time collecting 22.8%, 19.2%, 15.7%; longest pause 10.2, 4.5, 3.2 ms. It keeps symbols with a value or function, or
  called by name from compiled code, which holds only a cell index.
- **Free cells leave the array that collections walk** (2026-11-05, M3 Max, load 2 to 3, against the build before). After 10M `gensym`s, 1,544 symbols were alive and the array had 511,952 cells, walked by every
  collection for the rest of the process: 150 to 1,400 us each, about 2.4 ns a cell, up to what one 32 MB cycle can make. Every cell in use has a symbol in the table, so those above the last one kept now leave it. 12 lines. Back to 150 us, and `gensym` itself no slower.
  A name made during a burst, before its collection, keeps the array that long while it lives: at 101,550 cells 430 to 510 us, against 1,400 to 1,500. Real workloads do not reach this: cells are 1.1 to 1.3 times live symbols on the kernel suite, extension tests, stlib install and
  realistic programs, and workloads never used for tuning read 0.92 to 1.01. So it removes a trap and gains nothing on them.
  - **A bug on the way:** `intern_name` took a cell and then allocated, and a collection there trimmed the array below a cell whose symbol was not yet in the table, so the next new symbol got the same one. `save-exe-stress` caught it. The cell is now taken after the allocation.
  - **Rejected: the lowest free cell first,** a bitmap in place of the list, about 30 lines. The same on every row tried, as a trim leaves few holes, and a name made during a burst keeps the array either way.
- **A bug this allows** (2026-11-04). `save-executable` interned a symbol and kept only its cell across more allocation. A
  collection freed both, and the saved binary ran as the launcher. It showed at stress 1 and 10, and at 1000 on a release
  build.
- **Two more values held across an intern** (2026-11-10). `sj_init_host` kept each standard stream, and the empty home
  directory, in a C local across an `intern_cstr` that may collect. It runs only while building the image, where no
  collection had fallen there. Both are rooted now.
- **And one more in the features list** (2026-11-30, Apple M3 Max). `stage1` held the pair `[shen-jit/ffi]` in a C local
  across `intern_cstr` of `shen/shen-jit`, a name no stage 0 code holds, so interning it makes a string and may collect.
  Like `sj_init_host`, it runs only while building the image, outside GC stress, and no collection had fallen there. The
  pair is now rooted while it interns, and each new symbol goes straight to `make_pair`, which roots what it is given.
  `set_string` held its string across the intern the same way, safe only as all six names occur in stage 0; it roots the
  string now, as `sj_init_host` does. Found by a check of each runtime function's syntax for a value from the heap read
  after a call that may collect, without a root: 44 places flagged, this one real. Most of the rest were the two arms of
  one `?:`, or values that cannot go: fixnums, procedures in the program space, and symbols that something keeps.
  `run` looked up `shen.x.launcher.main` while the list of arguments was held only in a local, safe as the name exists;
  it looks it up first now.
  - **Rejected: interning both names first and holding the symbols in locals.** A symbol never moves, but one with no
    value that nothing reaches is freed by a collection, and the next new symbol takes its slot: the list could have
    come out `[shen/shen-jit shen/shen-jit]`. A review of the first version of this fix found it.
- **A check for values held across a collection** (2026-11-30, Apple M3 Max). `make check-roots` (`tools/check-roots.shen`,
  over Tree-sitter syntax) flags, in each function of `src/runtime`, a `V` or a pointer
  into the heap read after a call that may collect without a root, or read in one operand of a call or an assignment
  while another may collect. It found the features list above. It checks 758 functions and flags 9, each safe for a
  reason syntax cannot see and listed with it in `tools/check-roots-known.txt`; the 6 that raw parsing cannot read were
  read by hand. What cut its false flags from 44: the two arms of `?:` and of `#if` as branches (23 of them), and
  constants, fixnums and procedures from function cells as values that never move or go. Taking a loop's body twice,
  for its edge back, added none. It cannot see indirect calls, macros that hide an allocating call, or the code the JIT
  generates, which the GC stress suites guard.
  - **Rejected: symbols as values that cannot go.** They never move, but a collection frees one that nothing keeps;
    the rule hid both hazards of the first features fix.
  - **Rejected: comparing call graphs between revisions.** On the commits that brought the logged bugs of this kind in
    `intern_name`, `save-executable`, `sj_init_host` and `table_grow`, it flagged none of those functions: two were new
    and came with their bug, and the others became unsafe when the collector changed under them.
- **The same check over the C API's clients** (2026-12-01, Apple M3 Max). `include/shen.h` states the runtime's rule
  for `shen_value`, so `make check-roots` now also reads `include/shen.h` and each other C file that names `shen_vm`:
  `lib/`'s five adapters, `tests/ffi_lib.c` and `tests/net_tun_probe.c`. A call through `(*vm)->F` resolves to what
  `ffi.c`'s table gives `F` in its designated initializer, so the runtime's own call graph says which API functions
  collect; the runtime's files link together, and each other file alone with `shen.h`. A macro defined as an attribute
  alone, as `EXPORT` and `CASTS` are, is read as spaces: without that, 44 functions of the adapters did not parse.
  It found no hazard there. 993 functions checked, 11 flags: the runtime's 9, `ffi_lib.c`'s `allocated_past`, stale on
  purpose for the tests of the runtime's own check, and `curl.c`'s `stream_event`, an array whose two elements are
  rooted. 13 functions do not parse, 8 of them in the adapters, for a conditional inside an initializer or an `else if`
  chain, or a Windows calling convention: read by hand, none holds a value unrooted. Removing each of the 14 roots the
  adapters take, one at a time, gave a flag for 8; of the others, 3 are in functions it skips and 3 roots guard a value
  no call that may collect separates from its last read. On the archive trees and today's runtime the flags are the same
  as before; `call_procedure` and two other functions of `ffi.c` now parse. Not covered: a label reached by `goto` is
  checked only from the statement before it; the 6 such labels, read by hand, read no value held across a collection.
  - **Rejected: a list of the API's functions that collect, written by hand.** The table names each implementation,
    and the call graph already knows which of those collect, so the list cannot drift from `ffi.c`.
  - **Rejected: a root of one element rooting a whole array.** It would remove `stream_event`'s flag, and hide an array
    rooted in part; one listed flag is cheaper.
- **Labels, #if arms and calling conventions** (2026-12-04, Apple M3 Max). The check stopped a function's walk at its
  first `return` or `goto`, so the 4 labels that follow a `return` (`image.c`'s and `isolate.c`'s `fail:`, `curl.c`'s
  `failed:`, `process.c`'s `memory:`) were never read, and the others only from the statement before them. A label now
  starts from that statement and from each `goto` to it, and the walk goes on past a `return` or `goto` to the next
  label. A `goto` back, or one to a label the walk does not reach, skips its function, as no other pass follows it;
  none does today. `WINAPI`, `CALLBACK` and the other calling conventions are read as spaces, as attribute macros
  are. A function that still does not parse and holds a conditional is read once for each choice of its conditions,
  true or false, with the directives and the arms not taken read as spaces: from its first line, or from the `#if`
  whose arm it starts in, to the next line that starts with `}` with every conditional closed. Its functions there
  are checked under each choice, at most six conditions, each set of lines once. Of the 13 skipped functions, 9 now
  parse, among them `fs.c`'s `if`, which error recovery had made of `shen_fs_rename`'s arms; the other 4 stay listed,
  read by hand. No new flag over the tree; 997 functions checked, each counted once. With a root taken out of `fs.c`'s
  `reply` and of `process.c`'s `error_result`, and a collecting call put after `curl.c`'s `failed:`, it flags all
  three, which the old check missed, and the old check fails the 6 new fixture cases. `test-tree-sitter` now runs the
  check over the tree as well as its fixture, so a new flag fails CI. `make check-roots` takes 0.30 s, from 0.24 s:
  the variants, 13 parses of copies of three files, take 0.04 s, and loading the larger module the rest.
  - **Rejected: choosing a whole file's conditions at once.** It needs no lines for each function, but `fs.c` tests
    four conditions, so up to 16 parses of it, each checking all its functions again, against 7 here.
- **The adapter and grammar built once** (2026-12-01, Apple M3 Max). `tools/check-roots.sh` compiled the Tree-sitter
  adapter and the C grammar into a temporary directory on each run, which took most of its time. `tools/tree-sitter-c.sh`
  now builds them once into `build/tree-sitter-c`, and again only where the sources, the compiler or its flags change,
  as a checksum of them kept beside says. `make check-roots` takes 0.28 s, from 2.7 to 3.5 s, with the same flags.
- **Startup under GC stress** (2026-12-01, Apple M3 Max). `SHEN_JIT_GC_STRESS` was read only in `run`, after
  `image_load`, `set_module_roots` and the startup datatypes, and stage 1 never read it, so the features hazard above sat
  where no stress run could reach. Both now set it as soon as the VM exists. `make test-stage1-stress`, which
  `test-kernel-stress` runs, writes stage 1's image with a collection before every allocation, in 112 s against 0.04 s
  without; the executable made from it must print what stage 1 sets as the build's does, and pass the kernel's tests.
  Stage 1 as it was at `79204115`, before that fix, aborts there ("collector found a pointer outside the heap"). The
  images differ in layout from the build's (1,400,520 bytes against 1,417,088), so they are compared by those values and
  not byte for byte; without the variable the build's image is the same as before. `test-core` and `test-kernel` with
  `GC_STRESS=1000`, now stressed from startup, pass.
  - **Rejected: a collection every 100 or 1000 words for stage 1** (3 s and 0.3 s). Neither found the features hazard.
- **And a global's slot while the runtime starts** (2026-12-03, Apple M3 Max). With stress from startup, `test-closed`
  under `TEST_GC_STRESS=1` failed on every platform in CI from that day: in a closed executable, `(value c.*none*)` gave
  `[]` where it raises that `c.*none*` has no value. `run` numbered `shen-jit.*startup-datatypes*`, a name a closed
  program does not hold, and interned `shen.*datatypes*` before it set the slot. That intern collected; the new symbol
  had no value and nothing reached it, so it went with its number, and the `[]` written through the slot became the
  value of the next global numbered, `c.*none*`, as its code compiled. Only a collection at every allocation showed it,
  not one every 10 words. The slot now gets `[]` at once, as `set_module_roots` gives its own. The other slots the
  runtime takes are safe: `save-executable` sets each before anything can collect, and `*hush*` and `*argv*` have
  values in every image, as a closed build keeps them. `check-roots` cannot see this kind: the slot is in the VM, not
  the heap, and the symbol is what goes, as under "Rejected: symbols as values that cannot go" above.
- **And `*argv*`'s** (2026-12-04). From an outside agent's review. The entry above was wrong about `*argv*`: no image
  gives it a value before a script runs, so a closed program that never reads it keeps the symbol without one, and a
  collection while `run` makes the list of arguments could drop it with its number, the list then written into a
  free slot. Nothing showed it, as a closed build numbers every global its program reads or sets, so none takes a
  number at run time; still, `run` now gives a program's `*argv*` `[]` first, which the list replaces.
- **Two crashes in the table's growth,** found by reading the collector (2026-11-10). `table_grow` read the table's size,
  allocated the new one, and copied that many slots. A collection in the allocation shrinks the table when fewer than a
  quarter of its slots hold live symbols, so after most of its symbols died the copy read past it. Stress hid this: when every
  allocation collects, the count stays near the live one, and the table never grows while it could shrink. Symbols dropped by
  stores, which allocate nothing, show it at once. And a table of 32768 slots was a large object, while every collection builds
  the next one in to-space, in room counted on the old one being there: with the heap full of live data, the first collection
  after that growth wrote 16K words past to-space. The size is now read after the allocation, and the table always goes in the
  semispace. A test of each in `tests/cli.sh` crashed every run before. `intern_name` also grew the table before looking the
  name up, so a name that existed doubled it at the threshold; it looks first now.
- **Constants of dead code,** about 110 lines. After four runs, 26.9K of 45.3K constant slots (59%) were dead code's, and kept
  5,027 code objects alive. A code object now owns its slots, and one pass after collection frees the unreached. Live heap
  6.67 to 5.62 MB, code objects 13.5K to 8.4K. Rejected: a weak list of code objects for that pass, as reading each header
  added 20–30 µs per collection.
- **Native code of dead code,** about 60 lines, through a weak list, at 7 µs per collection in the kernel suite. Defining
  20,000 functions through `eval` frees 40,003 of 40,206 code objects, peak memory 122 to 114 MB, time unchanged. The 23% a
  profiler gave the allocator was its bias toward returns from the kernel, and 1 MB chunks for SLJIT's allocator changed
  nothing.
- **What else grows, left as it is.** After four runs, `*property-vector*` reaches 4,043 KB from 70 KB, 75% of the live heap,
  almost all `shen.source`. Each `(datatype ...)` defines new `gensym`-named helpers, about 0.5 MB of source per run here. It
  is the kernel's behaviour in every port.
- **Rejected: a cheaper symbol sweep and probes without atomics** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, against
  the commit before). From an outside agent's branch, reviewed and measured that day. `scan_values` skipped writing
  back a value that had not moved; `sweep_symbols` swept the builder's own table in place when no symbol died or was
  published, rather than rebuilding it at each collection; `table_find` and `symbol_table_put` had a second probe loop
  without acquire loads for unshared tables; `intern` passed bytes straight to `intern_shared` and skipped its second
  lookup. Correct on review, 71 lines more, and nothing moved: 300,000 lists of 1,000 made and dropped, 0.553 s before
  and after; 2,000,000 `(intern (cn "sym" (str N)))` 0.223 to 0.227 s; the independent workloads 0.97 to 1.01 of the
  commit before. Most symbols are the program's, so the builder's table that the sweep rebuilt is small.

## Semispace size and growth

- **2026-11-01.** 32 MB each at the start, doubling when live data passes 40%, never shrinking. At `SHEN_JIT_MAX_HEAP`
  (2026-11-02) the last tenth is a reserve, so that raising a catchable "out of memory" has room.
- **The limit counts what the heap holds (2026-11-07, Apple M3 Max).** A large object was refused when twice the semispace, plus
  large objects, passed the limit. Semispaces never shrink, so once one had grown past half the limit every `(absvector 65539)`
  raised "out of memory", with the heap nearly empty. The override test met it at 256M, and a dropped list of 3 million
  does it. Large objects now compare what a collection kept, what was allocated since and the large objects with the limit less its
  reserve, and small allocations at the limit count live large objects too, which they did not, so together they
  stop at one limit. At 64M a program can now hold 113 vectors of 512 KB, where it held none after a large list. The cost is that memory is no
  longer capped by the old sum: that run peaked at 212 MB against 103 MB. Shrinking the semispaces was not tried, as a limit is a safety valve,
  and programs that do not set one take neither path.
- **A smaller default: rejected** (2026-11-04). Ryzen virtual machine, best of 3 to 7, at 32, 16, 8 and 4 MB: `tuple create`
  2.05, 1.63, 2.11, 3.64 ns; short lists 1.00, 1.01, 1.20, 1.72; kernel suite 1.00, 1.07, 1.14, 1.15. Each collection copies
  the kernel's data, about 330 µs. `SHEN_JIT_SEMISPACE` makes it a choice: on the M3 Max, `hamilton` at the same sizes takes
  62.8, 63.7, 66.3, 73.6 µs and peaks at 72, 37, 21, 12 MB, against SWI-Prolog's 8 MB.
- **Starting at 64 MB: rejected** (2026-11-04). Ryzen, then M3 Max: stlib install 0.83, 0.84; kernel suite 0.99, 0.97; short
  lists 1.02, 1.12; a long list kept 1.43, 1.52. Not measured since growth got cheaper.
- **Growing in place** (2026-11-04). Growing copied live data a second time into a new block. Both semispaces now lie in one
  reserved block, and growing commits more. Best of 15, against the code before, Ryzen then M3 Max: stlib install 0.86, 0.91,
  longest pause 25.7 to 12.3 and 18.4 to 10.2 ms; a long list kept 0.75, 0.78; non-tail recursion over it 0.80, 0.92; short
  lists 1.00, 1.00; kernel suite 1.03, 1.00. The 1.03 is unexplained, as that run never grows. Ruled out: code placement, the
  reservation's size, the heap's start alignment, the field's place in the VM struct, `PROT_NONE` against a writable mapping.
  Rejected on paper: swapping in a larger block at the next collection, no help when the space is full after the first copy.
- **Reservation size** (2026-11-04, macOS, M3 Max). Startup 2.74 ms before; 4.51 at 1 TiB each, 3.18 at 256 GiB, 2.85 at 64
  GiB, 2.78 at 16 GiB. Linux shows none. Kept 64 GiB.
- **Staggered spaces** (2026-11-04, Ryzen). A reservation apart, low address bits match and collections take longer: 0.033 s
  against 0.028 on short lists, 0.126 against 0.085 on recursion. Probably the L1 way predictor, not measured. 33 MiB and 64
  KiB more cures it. A shift of 4 KiB works there and is less than a whole page on the Mac.
- **Huge pages on Linux** (2026-11-04, Ryzen, against in-place growth), one `madvise`: a long list kept 0.76, stlib install
  0.93, kernel suite 0.98, short lists 0.99. A bare start takes 5 MB instead of 4.
- **First writes: not done.** The first row to touch the semispaces pays about 4 ms of page faults (2026-11-03, M3 Max), and
  Windows 10 about 13 ms against Linux's 3 on the same Ryzen (2026-11-04). Touching the heap at startup would put 32 MB
  resident in every process. A smaller start means more collections. Large pages on Windows need a privilege.
- **One allocation area** (2026-11-05, Ryzen VM at load about 0, in alternation with the build before, best of 2 to 4 rounds; M3 Max at load
  about 3, best of 3). Two semispaces taking turns write to 64 MB, past that machine's 32 MB L3. Modelled in C, 32 bytes took 1.79 ns at 32 MB
  each and 0.95 at 16 MB each, and 16 bytes 1.04 and 0.89, and each smaller semispace also means more collections. So new objects now always
  go in one area, and what a collection keeps goes back and forth between two spaces: the same collections, and half the memory written to. No
  barrier and no generations, and the copier does not change, as the area lies between the spaces and one range still holds what may move.
  About 35 lines net.
  - **Ryzen VM:** `vector create (big)` 0.62, `tuple create` 0.69, `dict create` 0.82, `absvector create (small)` 0.89, `reverse (32 items)` 0.94,
    `closure allocation` 0.97. All kernel rows 0.980, their data rows 0.942. `compile pipeline` 0.999, `bytecode VM` 1.004. Workloads never used
    for tuning: startup 0.99, kernel suite 1.00, extensions 0.98, stlib install 1.00, contract 0.96.
  - **Peak memory, Ryzen VM:** kernel suite 74 to 49 MB, 1.6 GB of short lists 69 to 37 MB. A bare start 3.7 to 5.4 MB, as the area takes a huge page.
  - **M3 Max:** kernel rows 1.000, others 0.999, `vector create (big)` 0.94.
  - **`list equality (late mismatch)` read 1.32 and later 0.84, which is placement.** Timed alone at shifted heap positions, both builds take 31 or
    43 ns by where the two lists land.
- **The heap's size follows what is live** (2026-11-05, Ryzen VM at load about 0, against the build before and Shen/Scheme 0.53, mean of 30 rounds of 640 MB; M3 Max at load 2 to 2.5). Doubling when live data
  passed 40% of a semispace made its cost a sawtooth, in ns per `cons` with pairs alive: 5.25 at 1.5M, 3.18 at 1.8M, 5.12 at 3M, 2.98 at 3.4M, 5.52 at 6.4M, 2.98 at 6.8M. With its own area the heap needs no steps, so a
  semispace is now five times what is live, and a collection copies at most a word per four allocated. About 10 lines net.
  - **Ryzen VM:** about 2.9 ns at every size from 1M to 20M. Peak memory is that of a tooth's top, and 1.4 to 1.7 times at its bad points: 3.4M 314 to 321 MB, 3M 196 to 284, 6.4M 360 to 597, 20M 1335 to 1841.
  - **M3 Max:** 1M 2.21 to 1.84 ns, 83 to 99 MB; 3M 3.26 to 1.84, 193 to 282 MB; 6.4M 3.52 to 1.93, 357 to 593 MB.
  - **Below the threshold nothing changes.** Workloads never used for tuning 0.95 to 1.01 on the VM and 0.90 to 1.00 on the M3, and peak memory on the kernel suite and stlib install within 3%.
  - **Rejected: doubling at 20%,** the one-constant change. 2.0 to 2.83 ns, as the teeth stay, at 1.7 to 1.8 times the memory at every size: 14M 1246 to 2268 MB.
  - **Rejected: following live data at 30%.** About today's memory for 3.1 to 4.7 ns (best of 12 rounds, with less room than a round where it matters).
  - **Not taken: more room.** Seven times what is live, 2.4 ns at about 1.3 times this memory, and ten times, 2.0 ns at about 1.8. It is the one number.
  - **A bigger heap has a floor.** At 3M alive, `SHEN_JIT_SEMISPACE` of 256M, 512M, 1G, 2G and 4G: 2.73, 1.90, 1.56, 1.45 and 1.46 ns, as past the L3 every write misses however rarely collections come.
  - **Chez stays ahead on live data.** Sealed 0.86 to 1.17 ns at 62 to 667 MB up to 20M, against 2.0 at best here at five times its memory. No growth policy closes that.
  - **A best of a few rounds misled here.** Once the room passes what a round allocates, it picks a round with no collection: rows read 1.34 to 1.5 ns, and a first reading had Shen/JIT passing Chez from 14M, where the mean is 3.09 against 1.12. Hence the means.

## The guest stack

- **2026-11-01, dirty mark.** Slots above the top are kept cleared for the linear scan, and clearing to the end of the stack
  meant 64 MB per collection after a 10⁶-deep recursion. Entry checks now compare against a mark above which all is clear, and
  collections clear only to it.
- **Rejected 2026-11-02: scanning only frames pushed since the last collection.** Every collection moves every object, so
  every slot needs updating. It needs a nursery whose older objects stay put.
- **2026-11-04, a missing reservation.** A nested call from C near the end of the stack wrote past its block, as leaves skip
  the stack check: one bus error in about 6,000 runs. Guard Malloc named the writer, and the CLI tests now sweep those
  alignments under it on macOS.
- **2026-12-02, a frame pointer kept across `shen-jit.apply` (M3 Max, against main at 360d19c2).** An `http/listener`
  handler given as `[F State]` that recursed 800 deep ended the process with a segmentation fault or a bus error, and 600
  deep answered. `shen-jit.call-target` calls such a target through `shen-jit.apply`, the one primitive that runs guest
  code, from C through `jit_call_nested`. A connection's isolate starts with a stack of 4,096 words, and growing it frees
  the old block, while compiled code went on with its frame pointer in S0, as it reloads it only after the growth stub, the
  unwind stub and the stub for C functions. In lldb, the last call was `h_prim` for `apply`, and the code after it had
  jumped to address 0, a return address read from the freed block. Asked first for 800, the server died 5 runs of 5; asked for 600 first, it served 800, 100,000 and
  1,000,000, as what the stale frame read was still there. The slow path of `shen-jit.apply` now loads the frame pointer
  again from `vm->fp`, where `jit_call` rebased it: 800 to 1,000,000 answer in 3 runs of 3. New cases ask a `[F State]`
  handler for 100,000 frames (`tests/http_listener.shen`) and an isolate's target with arguments for 100,000 and 200,000
  (`tests/isolates.shen`). Both passed 3 runs of 3 without the fix, as the stale frame lay in the first block, which
  nothing reused, so growth now overwrites the frames it leaves with `0xDEADDEADDEADDEAD`, as stress does to old space,
  at the cost of the copy it already makes, once per doubling. Without the fix, both cases then end with a bus error in 3
  runs of 3, and with it they pass.

## GC stress and poisoning

- **2026-11-01.** Stress collects after every N words. At N=1 the kernel suite would take hours, so suites use 1,000. Loops
  under N=1 must stay short: two cases of 3,000,000 iterations took about 15 minutes, and 20,000 test the same path in 12 s
  (2026-11-03).
- **2026-11-03.** gcc on x86-64 evaluates arguments in another order than clang, which exposed two test programs reading a
  value before another argument's allocation moved it.
- **2026-11-04, old space poisoned under stress.** Before, a stale pointer read what was still there. The suites found no
  stale read beyond the one its first test was written to show: C roots shared by threads, which crashed 3 runs of 3 and pass
  3 of 3 per thread. Its limit: the semispaces take turns, so after an even number of collections a stale pointer is back
  inside the heap.
- **2026-11-05, one allocation area hid stale pointers, and passed.** Its first build passed all of GC stress, while the next allocation landed on the
  words just overwritten, so a stale pointer found a new object instead of failing. Noticed reading what this section promises, and a unit test now
  shows it. Under stress, new objects go past those words for as long as they fit, and those words no longer count as the heap. So a stale pointer to a
  young object now stays caught at any number of collections, until the area wraps. One to what a collection had kept still comes back every second one.
- **2026-11-05, scratch registers scrambled under stress.** With a loop's slots in scratch registers, a missing reload after C passed the suites, as `h_equal` need not touch `r10` or `r11`. So under stress they
  are overwritten after such a call. With the reload removed, an `=` case now fails under stress every time, and a `cn` case fails in a plain run here. The first cases proved nothing: large frames did not get those registers, and two equal literal lists are one
  constant, so `=` never reached C.

## Images and executables

- **2026-11-01.** An image loads only into the build that wrote it, and holds no native code: code compiles at first entry.
  First kernel image, Apple silicon: 1.26 MB, startup 3.4 ms against Shen/Scheme 0.52's 188 ms, resident memory 3.6 MB
  against 57.
- **Byte-identical round trip.** An image written from a loaded image must match it. This found 28 words from transient roots
  (2026-11-01), and made the weak table rebuild the same way from any layout of the same symbols (2026-11-02). Large objects
  are copied into the heap first, so the format stayed.
  - **Not for the FFI's roots** (2026-11-10, found by a review). What only guards, the values of dead pointers, pointers'
    owners or roots held by C reach is written, but nothing in the image reaches it, so a second image leaves it out: 34
    words for a 257-byte buffer kept by a guard. **Rejected:** clearing the guards, the dead values and every owner before
    writing, about 8 lines, safe only because every save ends the process, and C's roots would stay, as exit handlers may
    still use them. The claim was narrowed instead; the kernel image holds none of these.
- **Size.** Dictionaries ignore the requested size, so the property vector has 256 buckets instead of 20,000: image 1.27 to
  1.12 MB (2026-11-01). Bytecode as variable-length integers: 699 to 181 KB, image 1.22 to 0.70 MB, live heap at startup 1.1
  to 0.6 MB, with startup and collections unchanged (2026-11-02, M3 Max). 16-bit operands, considered first, would have
  roughly halved it.
- **Executables.** A trailer gives an image's length, so one appended to the runtime is found from the end of the file
  (2026-11-02). `save-executable` (2026-11-03) is about 90 lines of C and gives 1.0 MB on macOS. It ends the process, as an
  image holds no frames, and writes beside the path and renames, so a binary can replace itself.
- **A save refused at the heap limit** (2026-11-10). To copy large objects into the heap, `write_image` asked `vm_collect`
  for their size as room in the area, where it had already counted them live. So at `SHEN_JIT_MAX_HEAP` a heap that fitted
  was refused: a 500,000-word vector and the kernel in a semispace of a million words. The room is needed in to-space, which
  the check after the collection measures, so the collection's answer is ignored there now.
- **Images read and written in chunks** (2026-11-22, Apple M3 Max, load 2.5 to 4.3, 5 interleaved rounds, against
  main). From an outside agent's branch, reviewed and measured that day. Heap words and relocation bitmaps moved a
  word at a time; they move in chunks, root arrays are read straight into their chunks, and code objects take their
  constant slots as they are restored rather than in a second walk. Startup, about 4 ms, read 0.94 of main before this
  and 0.82 with it. The first version restored the program's objects before the heap's, so a heap original would have
  marked the constant slots it shares with its promoted copy as its own, and a collection that dropped it would have
  cleared the copy's; no image holds both today, as a save collects first, but the order is the old one again.

- **Closed programs** (2026-11-23, Apple M3 Max, against the sealed executables). `build --closed` writes an
  executable of what the entry point can reach: 432 KB for the typed test program, not 2,013, 543 for
  `tests/bench/tcp-window`, not 5,296, 678 for an HTTP server, not 3,671, and 817 for `shen-git`, not 3,847, 424 of each
  being the runtime. A program that prints a line has an image of 1.4 KB, and starts in 1.7 ms, not 2.1. They print what
  the sealed ones do, also with a collection at every allocation and under the sanitizers, and `shen-git` closed passes
  its own suite, with Git as the oracle. Closing adds about 10 ms to a build, or 0.1 s with a list of a million elements.
  - **Marking in C, not in Shen.** The first version had a worklist in Shen, in a VM of its own, that took facts from
    C, and C then checked every edge of its answer again, so that C could have marked. In C alone there are about 450
    lines fewer in `src/` and `tools/`, though they do more, and images were of the same size where nothing else
    changed. A Datalog report over the edges that the worklist followed agreed with it, and could not have
    disagreed: the worklist wrote an edge for each node as it kept it, and only once C had accepted the answer.
  - **Reading straight through code, forgetting every slot at a label, a capture or a handler,** was not enough: a
    literal worker's name was lost in a lambda that captured anything, or where an argument had an `if`. Now it is a
    forward analysis with joins. Folding `shen-jit.arity?` of a known name, to drop the branch that calls `fn`, found
    nothing more, as sealed code has no such test: there a call of a function that a later source defines goes
    through `fn`. Folding `shen-jit.builder?` (below) is what folds.
  - **Names given to functions that call them** were refused in the library's function, as `isolate.spawn-in`'s was in
    `shen-jit.spawn-each-h`, whose name a program then gave `--dispatch`. Parameters are followed through calls, with a
    bit for each that a function uses as a name, and another for a list whose head it uses so, as handlers and
    `parallel.map`'s functions may be named with arguments. `fn` needs nothing more: before, it was refused for any
    name, as it also read the whole property table.
  - **Names in messages** were the rest of it: `parallel.map` and `http.listen` send their isolates the name to call,
    which where it arrives could be any, and each of their own three or four places needed a `--dispatch`. They sent the
    function instead, as a definition's crosses by pointer, which the build could check, but messages are to hold data and
    names alone, so that no closure has a way across, and a server had to keep the name outside closed programs, as its
    handler may be defined again before it next runs. So the name is followed where it is sent, through
    `shen-jit.target`, and `shen-jit.call-target` is trusted to be given only those. Not built: names only at spawn, as
    `[F | Names]`, which could be checked, but changes spawning, its types and what is read here; a library declaring
    which parameters are names, which trusts every name it computes; and a worker made for each name by a macro.
  - **What only the builder does.** `json`, `grammar` and `http` were refused, as a rule's loops are stubs that compile
    when first called, and `http.listen` finishes grammars as it starts. They ask `shen-jit.builder?` first, since an
    isolate cannot compile, and a closed program cannot either: it is false there, when read and when run, so what only
    the builder does is not followed. That replaced a substitute for `fn`'s making of forms, which asks too. And a build
    compiles what a library leaves for later before it saves (`shen-jit.before-save`): a sealed program that decodes one
    JSON text runs in 3.5 ms, not 6.9, for 229 KB more, and closed, at 463 KB and not 3,239, in 2.6. What is
    still a stub then is refused, with `shen-jit.unprepared`, not left to raise as it runs.
  - **Properties by name.** Keeping the subjects that `get` names, and the whole table for any other use, refused
    every `put` and every `get` of a computed subject, since the table always reaches the macros, and `eval`. The
    properties named are kept instead, whatever the subject, or of it alone if it is named too: without that a
    program that read one property of its own kept what the port records of every definition under that name.
  - **Printers.** There were the registered structs' printers, the kernel's own in a list, and others by `--keep`. A
    vector whose first element named any other function was printed otherwise, though the function might be there.
    The names that code or data put first in a vector are kept instead, which covers all of those.
  - **`--dispatch`** was for the code object that a name is computed in: never a lambda, and, where its function had
    been inlined, its callers' names. It is for the functions inlined at that point and those the code is in as well.
  - **C functions** were refused. Plain ones cannot reach Shen, and C written for Shen is asked for with `--keep`. With
    that and names, all 55 functions that `io` exports can be in a closed program, where 38 could, all 28 of `socket`
    where 7 could, and all 17 of `io/file` where 7 could.
  - **Inline bodies** were 9 to 38% of an image. Besides the lowerer only guards of open calls read them, which then
    call.
  - **Left out:** `datalog`, which finds the functions it makes by names it computes, in isolates too, so a program
    shared as it loads (`datalog.share`) gets past compiling and no further.
- **One format for root arrays** (2026-11-23, Apple M3 Max, load 4, 60 runs each, three rounds). Every image stores the
  ranges of slots in use, where closed ones had a format of their own: the default image is 19 KB smaller than main's,
  and starts in the 3.0 ms that did. A gap no longer than a range's own two words is stored, so there are fewer ranges
  to read.

## What a future collector should know

- **Costs** (2026-11-04, M3 Max). A root pass is about 0.7 ns per word, 7 µs with the kernel loaded and 25 µs during the
  kernel suite. A copied word is 2–4 ns. Live kernel data is about 660 KB. x86-64 allocation is bound by memory: about 14 GB/s
  on the Ryzen virtual machine against about 28 on the M3 (2026-11-03).
- **The C API leaves room for a collector like OCaml's** (2026-11-05). C stores values only through `shen_vector_set` and
  `shen_root_set`, where `caml_modify` would go, and holds nothing across an allocation outside roots. The header names no
  layout beyond the fixnum encoding and a few constants. One assumption is left: the heap does not move while a thread holds
  the lock and makes no API call, which `bytes_data` and `string_bytes` need.
- **Each step lands alone,** with stress tests, the image round trip, the benchmark comparison and a line count, and deletes
  what it replaces. The set of barrier sites stays closed and documented.

## Not tried yet

**A generational nursery:** sized and deliberately left out for now (2026-11-04), with a collector revision wanted someday.
Real programs would gain 6–15% and allocation loops on x86-64 15–27%, against about twice the time where data lives and a
barrier every C store must honour for good. About 200 lines by estimate: today's semispaces as the old space, survivors
promoted at once, remembered slots in a fixed buffer, no barrier on cells and constants. Nothing below ran with a real one.
One allocation area (2026-11-05) has since given part of this, staying in the cache, with no barrier, so these figures overstate what is left.

- **Survivors at 4 and 16 MB** (M3 Max, throwaway build): kernel suite 2.9%, 1.5%; stlib install 23%, 24%; short lists 1.0%,
  0.3%; a long list kept 100%; an old vector filled with new pairs 38%, 10%.
- **1 MB does not work** (M3 Max). Short lists fill it every 77 µs, root passes take 9% of their time, and projected collection
  is three times today's (0.05 s against 0.017).
- **The gate,** set before measuring: x86-64 time outside collection down 15% or more on the kernel suite and short lists. Ryzen
  virtual machine, best of 9, collecting every 16, 4 and 1 MB: kernel suite 0.99, 0.98, 0.98; short lists 0.92, 0.85, 0.84;
  tuples 0.86, 0.77, 0.76. Short lists reach it and the kernel suite does not.
- **Projected whole time at 4 and 16 MB.** Ryzen: kernel suite 0.94, 0.94; stlib install 0.85, 0.89; short lists 0.84, 0.85;
  tuples 0.73, 0.78. M3 Max, where data lives: a long list kept 1.9, 1.9; non-tail recursion over it 2.3, 2.0; an old vector
  filled with new pairs 1.9–2.3, 1.5–1.9. Every survivor is copied once more.
- **Risks.** C may store into an object it allocated before a later allocation, as `grow` in `dict.c` does, and with promotion
  that object can be old by then. Stress finds a missed barrier only if a minor collection falls in that window. A failed
  `address->` check under a quiet handler jumps straight to the handler, so a barrier leaving by that path loses stores under
  `trap-error`, as a forced store did in the throwaway build. So keep the barrier inline.

**Smaller ideas:**

- A port override of `shen.record-kl` that skips the source of the kernel's `shen.consume*` helpers: about 5 lines, about 0.5 MB
  per run in the workload above.
- A kernel hook for Prolog's big vector. Lazy Prolog state was measured and left out (2026-11-04, M3 Max): queries use a mean of
  53 of 10,000 slots in the kernel suite, yet lowering `prolog-memory` to 1000 reads 1.00, as a dead vector is never copied.
- Shrinking the semispaces or the guest stack, and walking frames instead of scanning the stack linearly.

## Heap growth with large byte buffers (2026-12-12, Apple M3 Max)

Experiment only. The baseline was the collector at `a05bb5db`, with the same checked-load
diagnostics and generated files as the variants. Six alternating runs per build in new
processes, comparing outputs, CPU time and peak resident memory. Unless stated otherwise
the heap limit was 1 GiB.

- Growing by three or two words per live word above 16 MiB, keeping five below, cut the
  JIT change map from 213 MiB to 180 or 162 MiB, the mixed map from 252 to 210 or 193.
  But holding a 48 MiB list while allocating 42 million pairs took 129 ms of CPU at five,
  150 at three and 177 at two. Both maps used the saved inputs from the change map
  experiments. Their JSON matched byte for byte.
- Large strings and byte buffers stay in separate blocks. The collector marks each but
  has no values to visit inside it. Counting these words once instead of five times
  caused false out-of-memory errors with a 48 MiB buffer under 64, 80 and 96 MiB limits.
  The final tenth reserved for handling errors left no room. Counting them twice worked
  there but cost about 10% more CPU with a 16 MiB buffer and a 32 MiB list.
- The most promising trial kept five for everything except the portion of large strings
  and byte buffers exceeding twice the other live words and pending request combined.
  That excess counted twice. All bytes still counted in full against the heap limit.
  For the 48 MiB buffer, the trial and baseline both refused 48 and 52 MiB limits and
  passed at 54, 56, 64, 80, 96, 128 and 256 MiB and 1 GiB.

Medians for that trial with **no heap limit**, in MiB and milliseconds of CPU. Each
buffer test allocated 42 million short-lived pairs per worker. The JSON reader counted
eight copies of a C source facts export in one input buffer.

| Workload | Peak before | Peak trial | CPU before | CPU trial |
| --- | ---: | ---: | ---: | ---: |
| Hold a 48 MiB byte buffer | 296 | 153 | 65 | 55 |
| Hold a 24 MiB buffer in each of three isolates | 440 | 224 | 164 | 138 |
| Read 63,256 NDJSON records | 210 | 141 | 233 | 226 |
| Hold a 32 MiB list and 16 MiB buffer, allocate 100 million pairs | 296 | 296 | 193 | 192 |

With the 1 GiB limit, the two change maps and list alone took the same number of
collections as before, with peak memory within 1 MiB. The 66 timed benchmark rows
had a geometric mean ratio of 1.00 and the same results. Across seven rounds of the
independent workloads the largest median slowdown was 2%. The trial collects more often
with large buffers (eight times instead of four with one 48 MiB buffer). Check the
tradeoff on other systems and on sustained allocations before changing the default.

## Adopting slower growth for large strings and buffers (2026-12-12, Apple M3 Max)

Adopted the last trial above. Count the live words and the subset in large strings
and byte buffers during the sweep that already visits each block. This removes
the second walk over large blocks. Only the growth target changes. Live bytes still
count in full against the limit, vectors still need scanning and a spare block
contributes nothing to growth.

Against `3440310e`, medians from six alternating runs in fresh processes with no
heap limit. Peak resident memory in MiB and CPU time in milliseconds. The sustained
pair workloads allocate 536,870,912 temporary pairs (8 GiB) while holding a 48 MiB
buffer. One also holds 660,000 pairs (about 10 MiB). The block workload allocates
4,096 temporary 1 MiB buffers while retaining the same 48 MiB buffer.

| Workload | Peak before | Peak after | CPU before | CPU after |
| --- | ---: | ---: | ---: | ---: |
| Sustained pairs | 296 | 154 | 477 | 470 |
| Sustained pairs with the live list | 357 | 275 | 579 | 598 |
| Temporary blocks | 306 | 159 | 53 | 43 |
| Three isolates with 24 MiB each | 440 | 224 | 161 | 137 |
| Read 63,256 NDJSON records | 211 | 142 | 237 | 227 |

The extra collections cost most with the live list, which had to be copied 42
times instead of 30. That cost 3% more CPU for 23% less peak memory. The two
change maps matched their reference JSON byte for byte and kept the same
collection counts. All 66 timed benchmarks together gave a geometric mean time
ratio of 1.00 with matching results. Across seven independent rounds the largest
median slowdown was 1%.

The 48 MiB buffer test passed and failed at the same limits as in the trial.
The runtime tests cover aliases, spares, a pending allocation, a vector keeping
a movable pair alive, and allocation after a large block is refused at the limit.

## Packing closed programs' root arrays (2026-12-13, macOS arm64)

Sparse ranges already saved space on disk, but loading still allocated every chunk up to the
builder's last slot. A closed build now numbers the surviving symbols' cells and the retained
constants in their original order, repacking call targets and inline marks. Constant ranges
remain contiguous. A branch only the builder takes can still be compiled by the JIT, so its
discarded targets get cleared slots. The image format and loader stay the same.

| Program | Cell and constant chunks before → after | Executable bytes before → after |
| --- | ---: | ---: |
| depends | 12 → 3 | 868,944 → 861,768 |
| source-deps | 15 → 3 | 916,320 → 907,704 |
| shen-git | 13 → 3 | 856,584 → 846,144 |

Each chunk holds 4,096 eight-byte words. These savings cover the two arrays at load time.
The owning collector also visits fewer constant slots, for example 5,140 instead of 26,389
in depends. The closed executable test compares root counts with the full retention report.

## Sharing the image walk and page operations (2026-12-16, M3 Max, macOS arm64)

Compared with the version just after simplifying closed program reachability. The writer and loader
must agree on which words are values. Treating pairs as ordinary ranges of two values in one walk
cost 14% on load and 22% on save for an 11 MB image with a vector of 400,000 shared list tails.
Even with an explicit pair case, choosing the direction inside the loop cost 6% and 9%.
Inlining into all four call sites grew the code and slowed loading.

Keep a single source loop with a pair case and force it inline into two small functions, one for each
direction. With the original VM layout, clang produced identical machine instructions for the whole
image file. Saving clears raw fields on copies. Loading alone restores process state and code ownership.
The heap, VM and program now share page reservation, commitment and whole mapping release.
Growth and partial release still follow each region's rules. Removing the unused scan pointer
also saved one word per VM and moved the offsets of later fields in generated code.

Over 24 rotating rounds, median paired CPU time on the large image changed by +0.1% loading,
−0.5% saving and −3.0% trimming. On the default image the changes were +2.7%, +1.3% and +1.7%,
all within noise. Over 120 rounds startup took 3.55 ms before and 3.54 ms after.
Both images saved identically with a common build identifier. The changes save 36 core lines.

## Reading closed programs (2026-12-16, M3 Max, macOS arm64)

Compared with the build after sharing JIT predicate emission. Closed builds of depends,
shen-git, source-deps and the guide generator spent 34.74 ms in marking in total before
and 26.91 ms after (15 interleaved rounds, paired median −22%). Full builds moved less.
In 18 uninstrumented pairs the total was 627 and 624 ms, within noise.

A single switch for result facts and dependencies scattered checks for the final pass.
Keeping them separate was just as fast. Looking up the primitive's own name only for
diagnostics, skipping calls while settling facts and merging captures directly all helped.
The largest saving in temporary storage came from counting handler pushes and inline marks
while counting labels. Previously each bytecode word got space for both stacks.
Direct allocation requests from closed.c fell from 114,584 to 55,878 and the sum of the
requested sizes from 52.2 to 22.9 MB over the four builds. This counts repeated requests,
including reallocations.

A trial that routed isolate targets through ordinary name handling missed the dependency
on worker startup. Comparing the full retention reports for source-deps caught it.
Kept that dependency explicit. With the same builder image and build identifier,
26 closed images and their retention reports matched byte for byte, as did 22 refusal
diagnostics. The JIT object code was unchanged.

## Preparing closed programs once (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the preceding build on depends, shen-git, source-deps and the guide generator.
Each took five rounds to find all dependencies. Only 134 of the 3,165 bodies read across
the four builds had a backward edge. With forward jumps, a label has all its incoming
facts when it is read. Following dependencies on that pass saved 24% of marking time
by itself. Sharing scratch tables and the decode buffer saved 11% on their own. Keeping
decoded bodies and their sizes instead saved 13% on its own (six rotating rounds).

Keep one decoded body per visited code object through call relocation, with shared
scratch tables for reading it. This also covers nested code that needs relocation but
whose closure is never made. The number of decodes fell from 18,577 to 3,177 and analysis
passes from 35,414 to 16,612. Marking took 25.26 → 12.31 ms across the four builds
(15 pairs), copying 3.42 → 2.89 ms. Allocation requests in closed.c including inline
array growth fell from 55,948 to 6,999 and their cumulative sizes from 26.67 to 10.89 MB.
The builder retains more decoded words at once. Median peak RSS moved by at most 1 MiB
in either direction. Full builds took 613 → 603 ms (20 uninstrumented pairs, median
paired change −2.5%). Running depends over the kernel was unchanged over 24 pairs.

The loader accepts ordinary jumps back as well as `again`. Skipping convergence on one
such conditional jump missed a computed global name on the second trip. The regression
case requires the builder to refuse it. With the same builder image and build identifier,
26 images and retention reports and 23 refusal diagnostics matched byte for byte.

## Embedded image compression trial (2026-12-13, macOS arm64)

The best candidate for keeping startup time was to pack just the symbol and root tables.
These are prototype results. The trial left the image format unchanged.

- **Symbols.** A live symbol's header is constant. Store a 32-bit name reference, the hash
  and the cell word in 20 bytes, down from 32. Expand backwards in the symbol space and
  count published symbols in the same pass. A zero name marks a free slot, whose link
  takes the place of the hash.
- **Roots.** Read the ranges in one block. Each start and count takes 32 bits. For the
  values, two bits select zero, the heap, the program objects or the symbols. Add that
  base to the low 30 bits as the loader fills each slot. An escape in the immediate
  range introduces a full word for large values. The runtime still uses 64-bit words.
  Packing roots alone saved 20 to 33 KB in the three apps and accounted for most of
  the load time improvement.
- **Scope.** The trial used a separate format version. Adoption would need a fallback for
  symbol offsets and ranges too large to pack, bounded reads on malformed images, and
  updated byte accounting for the closed report. It would also need testing on Windows
  and Linux. No external codec, platform API or instruction set is required.

The size comparison uses identical input images with separately linked runtimes including
the writer and loader. The loader column is the median of 12 batches of 40 timed loads,
excluding VM destruction. The last column is the median elapsed time for 480 fresh processes
per variant in shuffled order after 15 warmups, with files cached. The apps printed usage
or help and the builder evaluated `(+ 2 3)`.

| Program | Executable bytes, raw → packed | Load, µs | Process, ms |
| --- | ---: | ---: | ---: |
| depends | 808,232 → 769,564 | 176 → 166 | 2.177 → 2.151 |
| source-deps | 850,768 → 810,204 | 186 → 175 | 2.056 → 2.041 |
| shen-git | 846,176 → 798,516 | 192 → 179 | 2.396 → 2.373 |
| Builder | 1,915,704 → 1,803,024 | 386 → 357 | 4.639 → 4.580 |

Treat the small end-to-end differences as roughly neutral. A shorter trial with several
codecs varied by up to 2% either way for table packing. The C writer rebuilt all three
closed apps and matched a separate encoder byte for byte. On arm64 and on an x86-64
build under Rosetta, depends gave the same 329 functions reachable from `shen.shen->kl`.

**Whole-image alternatives.** LZ4 HC in separate blocks for the three spaces and the
roots took 140 to 160 KB for app images of 384 to 426 KB. The stock static decoder
link added about 70 KB to the runtime. The loader took another 44 to 58 µs per app
and 204 µs for the builder. A small Datalog executable grew by 5 KB. Another trial
combined 32-bit references with literal runs and lists of objects needing runtime
initialization. It saved about 90 to 95 KB per app but slowed the builder load from
386 to 416 µs and required a second description of object layout. Neither trial included
a general compressor in the executable.

## Packed symbols and roots in image format 7 (2026-12-13)

The writer now packs both tables. It uses full-width name references for large
images and escapes individual roots that need a full word. The loader expands
symbols in place. The closed build report counts the encoded bytes, including
escapes and range headers. The runtime and collector keep their existing layouts.

On macOS arm64, the old and new builders each built the three closed apps.
These are complete executable sizes and median times using the trial's timing
method above. We ran depends and source-deps without arguments, shen-git with
`--help` and the builder with `eval -e '(+ 2 3)'`.

| Program | Executable bytes, v6 → v7 | Load, µs | Process, ms |
| --- | ---: | ---: | ---: |
| depends | 807,856 → 769,552 | 189 → 184 | 2.039 → 2.032 |
| source-deps | 850,504 → 810,248 | 197 → 194 | 2.057 → 2.049 |
| shen-git | 845,280 → 798,244 | 203 → 193 | 2.315 → 2.297 |
| Builder | 1,915,672 → 1,803,184 | 418 → 400 | 4.518 → 4.479 |

The executables shrank by 4.7–5.9%. Warm-cache process times changed by less
than 1%. Both builds of depends reported the same 329 functions reachable from
`shen.shen->kl` in the kernel. On x86-64 Linux and Windows, the image round trips
and all 71 closed executable checks passed, including runs under GC stress.

## Reader caches and a smaller runtime trial (2026-12-13, macOS arm64)

Closed builds now reset the reader's dictionaries for system symbols and the last
list of exports before saving. The lists themselves are needed to qualify names
in user input. In depends the reset saved 17,104 bytes. The first Shen input pays
for rebuilding the dictionaries.

Median elapsed times in ms for 30 fresh processes per variant, in shuffled order
after four warmups, with files cached. Each query returned identical output across
builds. The first ran on the kernel KL files and the second on `lib/datalog.shen`.

| depends query | Original | With Datalog schemas and captured proof | Also reset caches |
| --- | ---: | ---: | ---: |
| Functions reachable from `shen.shen->kl` (329) | 62.74 | 62.60 | 62.69 |
| Functions reachable from `datalog.run` (439) | 26.59 | 25.16 | 26.82 |

**Native runtime trial.** The release build already strips debug information
and symbols. Its runtime took 357,816 bytes. Linker dead stripping alone brought
it to 356,696. A separate runtime omitting stage 1, image saving and the closed
builder took 306,232 bytes with dead stripping. The trial kept the primitive table
and replaced the two unreachable save operations with errors.

Appending the same closed images to the release and experimental runtimes gave
678,552 and 626,968 bytes for depends, 719,180 and 667,596 for source-deps, and
731,876 and 680,292 for shen-git. The experimental runtime passed all
72 closed checks and both dependency applications' tests. The kernel query above
took 62.58 and 62.57 ms.

The builder normally copies its own native code. Shipping a second runtime would
require finding a matching file after installation or embedding another 306 KB
in the builder. The trial remains experimental pending a portable way to supply
that runtime while keeping single-file installation.

## Carrying the closed runtime in one file (2026-12-13)

A prototype linked and stripped both runtimes on each target. Most of the smaller
one is already in the builder. A C tool indexed eight-byte sequences in the builder
and encoded the smaller runtime as alternating literal bytes and copies from that
index. Each record used variable-length integers for the two lengths and the change
in source offset relative to the output. A 24-byte footer held the three sizes,
a checksum of the smaller runtime and a marker.

The file contained the native builder, the delta and footer, then the usual Shen
image. Startup still read the image from the end. When saving a closed executable,
the writer walked back over any appended images, reconstructed the smaller runtime
in memory and verified its checksum before writing the program. No installed compiler,
extra runtime file or executable format parser was needed. A saved builder kept the
delta. An ordinary application got the full runtime without the delta. With no
footer the prototype used the existing full runtime copy.

These are bytes for the prototype, with shared objects linked first. The last
column compares the two native prefixes for the same image. The delta column
includes the footer and excludes any change in the builder's own code size.

| Target | Full runtime | Closed runtime | Delta in builder | Saved per closed app |
| --- | ---: | ---: | ---: | ---: |
| macOS arm64 | 357,800 | 306,232 | 46,363 | 51,568 |
| Linux x86-64 | 395,480 | 354,512 | 45,545 | 40,968 |
| Linux x86-64 static | 1,308,952 | 1,247,000 | 121,611 | 61,952 |
| Windows x86-64 UCRT64 | 444,928 | 410,112 | 43,473 | 34,816 |

Keeping the usual link order gave deltas of 46,625, 48,296, 123,471 and 48,571
bytes respectively. The small extra saving from reordering hardly justifies moving
hot code. A release build could generate the delta after stripping, keeping the
usual link order and the full runtime fallback for development builds.

On each target we copied the builder into a directory of its own, supplied the
Shen library path, and compared the emitted native prefixes byte for byte with
the linked runtime. The checks covered depends, source-deps, shen-git where FFI
was available, an extra appended image, a saved builder and an ordinary program.
All 72 closed checks passed on each shared-capable target and all 66 applicable
checks on static Linux.

On macOS we compared the same prototype builder with and without the delta.
After six warmups, in shuffled pairs, median fresh-process time for evaluating
`(+ 1 2)` went from 5.185 to 5.192 ms (250 pairs) and building depends with
`--closed` from 139.75 to 139.65 ms (32 pairs). The Shen image bytes matched.
Four corruptions of the delta or footer failed without replacing an existing app.

This was a packaging experiment. Before adoption, test malformed records and
size limits systematically, check the reconstructed bytes during packaging and
verify each release toolchain. The existing macOS caveat about strict code
signature verification of appended data still applies.

## Closed runtime in release builds (2026-12-13)

`make release` now packs the delta after stripping and checks the decoded bytes
against the linked runner. The two links keep the same order for the objects they
share. The runner uses the existing primitive table and image format. Its image
object has separate sections so the linker can discard the writer. The default
development build keeps the full runtime.

Measured in bytes from the same source archive, using clang on macOS and GCC on
the other targets. The saving compares the two native prefixes for the same
closed image. The delta, including its footer, is additional space in each builder.

| Target | Full runtime | Closed runtime | Delta in builder | Saved per closed app |
| --- | ---: | ---: | ---: | ---: |
| macOS arm64 | 357,824 | 306,240 | 46,299 | 51,584 |
| Linux x86-64 | 399,576 | 354,512 | 48,234 | 45,064 |
| Linux arm64 | 396,168 | 330,536 | 41,739 | 65,632 |
| Linux x86-64 static | 1,308,952 | 1,247,000 | 124,806 | 61,952 |
| Linux arm64 static | 993,616 | 927,840 | 104,468 | 65,776 |
| Windows x86-64 UCRT64 | 445,440 | 410,112 | 48,136 | 35,328 |

All six builds passed the archive checks and the closed tests under GC stress
(72 on each shared-capable target and 66 on each static target). The archive
checks cover the standard library builder, a builder copied on its own, another
saved from it and one carrying two images. Damaging a record, the checksum or
a length leaves the previous executable intact. Building depends with the
standard library exposed two local definitions that needed explicit shadows,
`some?` and `take`.

## Windows commit charge on heap growth (2026-12-13, Ryzen 5 5600X, Windows 10 UCRT64)

The closed guide generator peaked at 137.6 MiB committed with a 49.9 MiB
peak working set. Two runtime decisions explain the difference. Measured
the executables directly with GetProcessMemoryInfo (PeakPagefileUsage
and PeakWorkingSetSize), with SHEN_JIT_STATS for the size of each region.

First, vm_heap reserves address space and commits the initial size of
all three regions, the allocation area and both copying spaces. At the
default 32 MiB that charges 96 MiB before touching most of those pages.
A closed main returning 1 took 100.2 MiB committed and 4.9 MiB resident.
At 16 and 64 MiB it took 52.1 and 196.4 MiB respectively, with the same
working set. Ordinary eval of an addition took 102.1 and 7.8 MiB at the
default. The large address reservation itself does not explain the charge.

Second, on growth vm_collect passes the whole new size to win_commit for
each region. On this system VirtualAlloc with MEM_COMMIT briefly charges
the overlapping pages again. In a separate process, reserving 64 MiB left
commit at 7.1 MiB. Committing 32 MiB raised it to 39.1. Committing the first
33 MiB raised current commit to 40.1 but the peak to 72.1. Committing only
the next MiB raised current commit to 41.1 and left the peak at 72.1.

In a disposable Windows build, changed only those three calls to start at
the old end and commit the difference. Across three pairs the guide's median
peak fell from 137.6 to 105.7 MiB. Both builds collected five times, ended
with 32.95 MiB per region and peaked at 49.9 MiB resident. The sites matched
byte for byte. At 48 MiB initially, neither grew and both peaked at 151 MiB
committed. A separate closed program building a 400,000-element list grew
once from 4 to 20 MiB per region. Its peak fell from 68.2 to 64.2 MiB.

The guide retains enough data to trigger growth even with a smaller start.
An 8 MiB start led to eight collections and 37.39 MiB regions. Extending
only the new range addresses the transient peak, not the initial commitment.
Keep the experiment separate from the guide. A runtime change should check
page rounding, failed growth and retries, and leave the POSIX mprotect path
alone since it requires a page-aligned start.

## Heap occupancy, growth and reclamation (2026-12-13)

Added occupancy samples at collection entry and counted generated bytes when
compilation succeeds. Neither requires work on each allocation. On the JIT-only
change map, the high sample was 164 MiB of small objects on both machines, with
no large blocks. Only 13 MiB survived the exit collection. Compilation produced
2.0 MiB on arm64 and 2.3 MiB on x86-64 in total. Reducing the allowance for
large buffers has little scope to help this workload.

### Growing around buffers

Tried reducing the growth multiplier from five to three across the heap.
Building a live list took 40% more CPU on macOS arm64 and 53% more on Linux
x86-64. Giving all large byte buffers and strings a multiplier of 1.25 also
cost 18–20% more CPU when a buffer shared the heap with 660,000 live pairs.

A narrower trial kept the current growth calculation up to eight bytes of
live large byte buffers and strings per byte of other live data and pending
allocation. Only the portion above that threshold received 1.25 times its size
instead of twice its size. This changes future growth only. With a 48 MiB
buffer and 42 million temporary pairs, both policies failed at heap limits
of 48 and 52 MiB and passed at every tested limit from 54 MiB through 1 GiB.

The table compares the original runtime with accounting plus the narrower
rule. Each entry shows the median before and after, from seven fresh processes
per build in shuffled order (five for the maps). Statistics ran separately.
The machines were an M3 Max running macOS and a Ryzen Linux VM.

| Workload | arm64 peak RSS (MiB) | arm64 CPU (ms) | x86-64 peak RSS (MiB) | x86-64 CPU (ms) |
| --- | ---: | ---: | ---: | ---: |
| 48 MiB buffer, 8 GiB of temporary pairs | 153 → 119 | 460 → 461 | 153 → 119 | 645 → 621 |
| Same with 660,000 live pairs | 274 → 274 | 575 → 586 | 276 → 279 | 866 → 877 |
| 48 MiB buffer, 4,096 temporary 1 MiB blocks | 159 → 123 | 40 → 40 | 158 → 122 | 279 → 275 |
| Three isolates, 24 MiB each | 224 → 170 | 134 → 128 | 223 → 171 | 411 → 364 |
| 63,256 NDJSON records | 140 → 133 | 222 → 223 | 135 → 129 | 362 → 364 |
| JIT-only change map | 213 → 212 | 579 → 572 | 213 → 213 | 744 → 745 |
| Full change map | 248 → 247 | 704 → 703 | 236 → 236 | 918 → 923 |

The first row took 127 collections instead of 84. The mixed case took 42
with either policy. With the same buffer, 4 GiB of temporary pairs and
1, 2 or 4 MiB of live pairs, peak savings tapered from 16–17% to 12–13%
to 5%. Median CPU stayed within 1.4% of the original on both machines.
The rule looks promising for buffer-heavy programs. The measurements do
not establish a speedup for general workloads. The runtime still uses the
original growth policy.

### Returning pages after a burst

A separate trial waited for eight consecutive collections with a target at
most a quarter of current capacity, starting at 64 MiB capacity or more.
It reduced capacity to the target subject to the initial floor and discarded
the unused tails of all three regions by remapping on macOS and using
`MADV_DONTNEED` on Linux.

Held 3,145,728 pairs through 42 million temporary pairs, dropped them,
collected twice, allocated another 200 million temporary pairs and collected
again. A resident sample while waiting for input fell from 344 to 102 MiB
on each machine. Peak RSS stayed near 344 MiB. Median CPU over four runs
went from 313 to 315 ms on arm64 and 438 to 421 ms on x86-64.

Repeating three bursts with 2,097,152 live pairs each raised arm64 CPU
from 831 to 868 ms. Linux elapsed time rose from 1,158 to 1,257 ms even
though CPU fell from 1,157 to 1,147 ms. Keep automatic reclamation off.
An explicit request when an application knows it will be idle could avoid
repeatedly discarding pages just before it needs them again.

## Adopting the narrower buffer growth rule (2026-12-13)

Adopted the eight-to-one threshold above. A repeated comparison
against the accounting build used the same two machines and five shuffled
runs per build. The 48 MiB buffer with 8 GiB of temporary pairs took peak RSS
from 154 to 119 MiB on arm64 and 153 to 119 MiB on x86-64. The three isolates
went from 224 to 170 MiB and 225 to 170 MiB respectively. CPU time for the
buffer went from 471 to 472 ms and 656 to 630 ms. The mixed list and buffer
case stayed within 1% of its original peak on both. The same heap limits
passed and failed as before. Tests cover the existing capacity floor and
the contribution of a pending request below, at and above the threshold.

## Small allocations in change maps (2026-12-13)

In a temporary build, walked the newly allocated region just before each
collection, including the exit census. Summing those sizes counts new small
objects once, excluding copies to survivor space. Separate counters at native
cons, cn and tlstr sites attributed bytes to the enclosing compiled function.
The JIT-only map allocated 1,211 MiB on each machine, including 634 MiB of
pairs and 513 MiB of strings. Two patterns accounted for much of that work.

- Reading a quoted string builds every suffix. The concatenations in
  `shen.<strcontents>` allocated 198 MiB. Parse results in that rule,
  `shen.<strc>` and `shen.<notdbq>` used another 126 MiB of pairs.
- `change-map.join` copied each suffix twice as it put a separator and the
  next piece in front. The two concatenations allocated 93 MiB.

Tried reading runs of ordinary bytes into a buffer, leaving control sequences
to the existing character rule. Independently tried sizing joins of three
or more pieces first and filling one buffer. The reader alone brought small
allocations to 892 MiB, the join alone to 1,127 MiB. Together they took the
JIT-only map to 807 MiB and the full map from 1,418 to 983 MiB. Collections
before the exit census fell from 17 to 11 and 19 to 13 respectively.

Timed without instrumentation in fresh processes, five shuffled runs per
variant on each machine. All JSON reports matched byte for byte. With
ordinary growth, the two prototypes together cut median CPU by 12–13% on
the JIT-only map and 8–9% on the full map. Peak RSS hardly moved and rose
5 MiB for the full map on Linux. The survivor sets still grew large enough
to trigger similar heap growth.

A second comparison used the existing `SHEN_JIT_MAX_HEAP=128M` to see how
much allocation savings could offset extra collections. Each cell gives
median CPU in ms and peak RSS in MiB.

| Workload | Default | Limit alone | Limit and both prototypes |
| --- | ---: | ---: | ---: |
| arm64 JIT-only | 575 / 212 | 600 / 169 | 523 / 165 |
| x86-64 JIT-only | 740 / 214 | 771 / 171 | 670 / 167 |
| arm64 full | 704 / 248 | 759 / 195 | 664 / 187 |
| x86-64 full | 907 / 237 | 977 / 179 | 863 / 178 |

The limit trades CPU for memory on its own and can reject larger inputs.
Keep it workload-specific. Neither prototype shipped. A reader change needs
compatibility checks for escapes, malformed input, long runs and direct
calls to grammar rules in addition to the map comparisons.

## Buffering quoted strings and change-map joins (2026-12-13)

The reader now doubles one buffer as needed, including for adjacent escapes.
It writes ordinary bytes directly and calls the kernel's character rule for
possible escapes and non-byte values. The change map sizes joins of three or
more strings before copying the pieces and separators into a buffer.

Compared with the previous reader and tool on the same M3 Max and Ryzen VM,
small allocations fell from 1,211 to 809 MiB for the JIT-only map and from
1,418 to 986 MiB for the full map. Collections fell from 17 to 11 and from
19 to 13. The reports matched byte for byte. The two machines also reproduced
a 300,000-byte literal and a sequence of 32,000 escapes under a 64 MiB heap
limit. The override suite compares the reader with the kernel on malformed
escapes, Unicode, non-byte inputs, long runs and the remainder after a quote.

### Adaptive growth trials

Tested whether the collector could grow more slowly when the net increase
in live small objects was less than one eighth of the bytes allocated in the
small-object region since the previous collection. In those collections only,
tried counting each live small word four or three times towards the target.
Pending requests and separate blocks kept their usual allowances.

Each entry gives median CPU in ms and peak RSS in MiB over five fresh
processes per build in shuffled order. Allocation probes ran separately.
The last two rows retain another 65,536 pairs after each of 48 rounds of
2.1 million temporary pairs, ending with 48 MiB of live pairs.

| Workload | Previous reader and join | New reader and join | Trial at 4× | Trial at 3× |
| --- | ---: | ---: | ---: | ---: |
| arm64 JIT-only | 579 / 214 | 507 / 209 | 527 / 174 | 543 / 143 |
| x86-64 JIT-only | 741 / 213 | 654 / 209 | 681 / 177 | 701 / 147 |
| arm64 full | 707 / 249 | 642 / 247 | 660 / 210 | 694 / 181 |
| x86-64 full | 913 / 236 | 837 / 242 | 850 / 206 | 884 / 174 |
| arm64 growing list | — | 230 / 264 | 251 / 211 | 310 / 179 |
| x86-64 growing list | — | 326 / 268 | 353 / 215 | 444 / 182 |

Low net growth can mean a large stable list must be copied repeatedly.
The growing list took 25 collections at the usual 5×, 29 at 4× and 38 at
3× on arm64. A second comparison at 4.5× saved 6–7% of peak RSS for the
JIT-only map but added about 3% CPU on both machines. Limiting each growth
step to 25% when at least 3× still fit and no separate blocks were live
gave no consistent peak reduction. Keep the 5× policy for small objects.

## Fewer temporary lists in the reader and change maps (2026-12-13)

The symbol rules now count a run and copy it into a buffer. This removes a
parse result and a suffix string per character. The two aliases for the
S-expression rule pass its result through directly. In change maps, the
stage 0 reader now keeps a byte offset into the input line. It takes token
text from the line and compares names by byte index. The names and code
shapes of all 1,529 definitions in 24 stage 0 files matched on both machines.

Small allocations in the JIT-only change map fell from 809 to 713 MiB and
collections from 11 to 10. On the full map they fell from 986 to 841 MiB
and from 13 to 10. Of the full map saving, 117 MiB came from the grammar
changes and another 27 MiB from the tool. Both JSON reports were identical.

Medians before and after, in fresh processes on the M3 Max and Ryzen VM.
The maps ran five times each and the reader cases seven times each, in
shuffled order. Reader cases read a file as a string and counted the forms
from `read-from-string-unprocessed`. Allocation probes ran separately.

| Input | arm64 CPU (ms) | arm64 peak RSS (MiB) | x86-64 CPU (ms) | x86-64 peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| 40,000 copies of `(f x y)` | 38.7 → 29.9 | 79 → 68 | 57.3 → 39.5 | 65 → 55 |
| 20,000 copies of `(define normal-length X -> (test.case X))` | 45.4 → 40.8 | 80 → 69 | 60.1 → 57.7 | 75 → 67 |
| One 8,192-byte symbol | 8.8 → 5.1 | 38 → 6 | 10.0 → 5.5 | 38 → 8 |
| JIT-only change map | 496 → 491 | 206 → 209 | 653 → 643 | 209 → 213 |
| Full change map | 656 → 620 | 251 → 250 | 839 → 788 | 243 → 243 |

The general Shen reader still takes a list of bytes. A separate trial
scanned generated C facts by offset, delegating escaped strings and unusual
syntax to the reader. It saved 35 MiB of allocations on the JIT-only map,
but CPU went from 516 to 526 ms on arm64 and 654 to 649 ms on x86-64.
Peak RSS changed by less than 2 MiB. Keep the existing grammar for facts.

## Format strings and list copying (2026-12-13)

The kernel's `make-string` helpers copied successively shorter strings
while looking for directives. Scanning by offset leaves the input intact.
`shen.proc-nl` returns it unchanged if there is no `~%` and otherwise
copies literal runs into one buffer. `shen.insert-h` splits at the first
argument directive and leaves rendering to `shen.app`. For a bare `~A`,
skipping the empty suffix slice and prefix concatenation mattered. A
million calls took 27.6 → 20.4 ms on arm64 and 43.0 → 31.4 ms on x86-64.

The collector already copied a list spine contiguously. It now links
each preceding pair to the new copy immediately. The scan can skip that
tail without fetching a forwarding address from the old space. Shared
tails, cycles and dotted ends still take the ordinary path. With the
formatter held constant, growing a live list amid temporary allocations
took 239 → 191 ms on arm64 and 362 → 327 ms on x86-64. Peak RSS changed
by less than 1 MiB in that test.

Change-map medians over five shuffled runs in fresh processes on macOS
arm64 and Linux x86-64. CPU columns show the baseline, the formatter
alone and both changes. Peak RSS compares the baseline with both changes.
Each JSON report matched its reference byte for byte.

| Map | CPU (ms) | Peak RSS (MiB) |
| --- | ---: | ---: |
| arm64 JIT-only | 538 → 496 → 484 | 217 → 200 |
| arm64 full | 632 → 601 → 587 | 248 → 246 |
| x86-64 JIT-only | 660 → 597 → 598 | 212 → 196 |
| x86-64 full | 869 → 810 → 783 | 232 → 224 |

Separate allocation counters showed 670 → 558 MiB allocated for the
JIT-only map and 794 → 679 MiB for the full map on both machines.
The savings came from temporary strings. The collector change saved
work per live pair and had little effect on peak memory. The arm64
bootstrap image grew by 340 bytes.

## Reading directly from strings (2026-12-13)

The two string readers used to build a pair for every byte before
parsing. They now scan the original string and slice out symbols and
ordinary quoted text. A word starting with a digit, sign or decimal
point can contain several atoms. Give the kernel that whole run once,
so adjacent numbers do not cause repeated copies of the suffix. Strings
containing `c#` still use the kernel's character rules.

The first version returned the next offset with every token and list.
It reduced allocations but increased peak RSS on the arm64 JIT-only
change map from 195 to 202 MiB. Only nested forms need to return an
offset to their caller. One slot per read suffices, and the kernel's
`shen.cons-form` and `shen.add-sexpr` still build the result on return.

For a backslash inside a block comment, or if the scan cannot finish,
retry the original list grammar. It handles nested comments, backtracking
and the exact syntax error and residue. The two readers matched on 674
tracked source and module files. File and stream readers are unchanged.

Medians of five shuffled runs in fresh processes, including startup,
on arm64 macOS and x86-64 Linux. The library input joined 1,696,642
bytes of Shen source and measured reading the unprocessed forms and
taking their count. Both change maps matched the original JSON byte
for byte on every run.

| Input | arm64 CPU (ms) | arm64 peak RSS (MiB) | x86-64 CPU (ms) | x86-64 peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| 40,000 copies of `(f x y)` | 28.2 → 10.6 | 68 → 17 | 39.0 → 14.3 | 55 → 15 |
| Library source | 58.7 → 26.2 | 82 → 24 | 75.0 → 33.1 | 83 → 24 |
| JIT-only change map | 455 → 366 | 195 → 175 | 571 → 462 | 195 → 176 |
| Full change map | 563 → 469 | 233 → 218 | 722 → 607 | 225 → 207 |

Separate allocation probes measured 558 → 394 MiB for the JIT-only
map and 679 → 482 MiB for the full map on both machines. The arm64
bootstrap image grew by 3,400 bytes.

## Commit only new heap pages on Windows (2026-12-13, Ryzen 5 5600X, Windows 10 UCRT64)

After the buffer growth and reader changes, measured the same runtime
with and without the change to Windows heap growth. Use GetSystemInfo to
round each region's previous end up to a page boundary. Skip a range
that already fits. If a later range fails, decommit just the new pages
in earlier ones. The logical size still changes only after all three
succeed. POSIX continues to call mprotect from each region's base.

The Windows test gives the last region a short reservation to force a
failure. VirtualQuery checks the rollback. The test reads the old data
in the partial page and retries first within that page, then across it.

Medians of fresh processes, measured with GetProcessMemoryInfo. The
guide runs used 20 pairs in alternating order after one warm-up pair.
Other runs used five pairs. Each row compares the same inputs and
initial size on both builds. Sizes are MiB.

| Workload | Peak commit before → after | Peak working set before → after |
| --- | ---: | ---: |
| Guide, default 32 MiB | 162.8 → 125.3 | 54.3 → 54.3 |
| Guide, 48 MiB, no growth | 151.0 → 150.9 | 68.7 → 68.7 |
| 400,000 pairs, 4 MiB | 68.1 → 64.2 | 13.0 → 13.0 |
| 400,000 pairs, 4097 KiB | 68.2 → 64.2 | 13.0 → 13.0 |
| Evaluate an addition, default | 102.1 → 102.1 | 7.8 → 7.8 |

Both default guide builds collected four times, ended at 41,067 KiB
per region and produced identical files. Wall time varied between
batches. Medians in the longer run were 265 and 262 ms. The earlier
137.6 MiB measurement used a different runtime and guide revision.

The three initial commitments remain. Starting at 16 or 8 MiB reduced
the addition's peak commit to 54 or 30 MiB. For the guide it increased
the number of collections to six or eight and peak commit after the
change to 127 or 139 MiB. Keep the default. Deferring commitment of
copy space would need a failure path before moving any objects, including
image saving and enabling JIT interrupt checks. Both rely on a
completed collection to walk the heap.

## Defer Windows heap commitment at startup (2026-12-13, Ryzen 5 5600X, Windows 10 UCRT64)

The previous change removed duplicate charges on growth. A small command
still committed three 32 MiB regions. Keep the logical heap size, start
each region with at most 1 MiB committed and extend all three together.
The allocation limit leaves enough writable space to evacuate every
survivor and every new object, even when Windows refuses more pages.
The slow path doubles the committed prefix within the logical size or
covers a larger request in one step. A trial that committed the full
balance at the first crossing still cost 100 MiB for the list below.

A large allocation under a heap cap consumes deferred room first.
Loading an image and moving separate blocks into an image check backing
before copying. An explicit collection still collects. Isolate heaps
already start at 128 KiB per region, below the new threshold. The POSIX
allocation paths retain their previous limits.

Medians of 20 alternating pairs of fresh processes after a warm-up pair.
Compared the growth fix alone with the same build plus deferred startup.
Measured peak commit and peak working set with GetProcessMemoryInfo.
Times include process startup and exit with SHEN_JIT_STATS enabled.

| Workload | Peak commit, MiB | Peak working set, MiB | Wall time, ms | Collections in both |
| --- | ---: | ---: | ---: | ---: |
| Evaluate an addition | 102.1 → 8.9 | 7.8 → 7.8 | 10.3 → 9.8 | 0 |
| Closed program building 400,000 pairs | 100.2 → 28.1 | 11.1 → 11.1 | 7.9 → 7.5 | 0 |
| Same program starting at 4097 KiB | 64.2 → 64.2 | 13.0 → 13.0 | 9.8 → 9.7 | 1 |
| Guide | 125.3 → 125.4 | 54.3 → 54.3 | 272 → 251 | 4 |

The guide reached the same 41,067 KiB per region. Its timing varied
between batches, so draw no speed conclusion. The improvement is in
commit charge for programs that touch only part of their initial heap.
Deferred commitment can move an allocation failure from startup to a
later request. This trades an up-front guarantee for lower initial cost.

The runtime tests check growth without collection, large-object accounting
under a cap and an image larger than the initial prefix. A separate
Windows link-time wrapper refused extensions while filling the area with
dead or rooted pairs. The former recovered by collecting. The latter
returned allocation failure, preserved the list across another collection
and resumed allocating when commitment was allowed again.

## Sharing the string reader with files (2026-12-13)

`read-file` now reads the file into a string. A leading `#!` advances
the starting offset through the first LF or to the end of the file.
The same offset bounds the backwards walk that builds the byte list
if the string reader needs the kernel grammar. Even that retry skips
the header. File I/O and macro expansion remain outside the handler
that translates parse failures into file reader errors.

Medians of nine shuffled runs in fresh processes after one warmup on
arm64 macOS and x86-64 Linux. The first two rows count the forms
returned by `read-file`, including macro expansion. The third runs
`eval -m datalog -e 42`. The last runs the typed suite as a script.

| Input | arm64 CPU (ms) | arm64 peak RSS (MiB) | x86-64 CPU (ms) | x86-64 peak RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Script header and 40,000 copies of `(f x y)` | 58.8 → 40.3 | 76 → 41 | 74.5 → 45.3 | 62 → 39 |
| `lib/datalog.shen` | 24.8 → 21.0 | 30 → 20 | 30.9 → 25.9 | 32 → 22 |
| Load the Datalog module | 73.1 → 66.6 | 47 → 42 | 89.8 → 80.8 | 48 → 43 |
| `tests/typed.shen` | 66.5 → 65.4 | 42.4 → 42.5 | 88.2 → 86.5 | 45.6 → 43.6 |

Reading the Datalog source saved about 10 MiB of peak RSS on each
machine. The change was smaller when loading the module and had
little effect on the typed suite, where most work comes after reading.

## Reading decimal integers by offset (2026-12-13)

The reader already knows where a word ends. Accumulate up to 18 decimal
digits after an optional sign directly from the input. Every such value
fits a signed 62-bit fixnum. For longer words or any other character,
give the kernel the whole run as a byte list built from the original
slice. This saves a substring even when one word contains several atoms.

Median process CPU and peak RSS over seven shuffled runs after warmup,
against ee56fb41 on an M3 Max running macOS and a Ryzen 5 5600X running
Linux. Each process reads a file containing 7,500 copies of the row,
separated by spaces, and counts the forms before macro expansion.

| Input | arm64 CPU (ms) | arm64 RSS (MiB) | x86-64 CPU (ms) | x86-64 RSS (MiB) |
| --- | ---: | ---: | ---: | ---: |
| `0 1 42 1234 987654321` | 17.2 → 7.7 | 47.7 → 13.4 | 21.5 → 9.2 | 46.0 → 10.8 |
| `-17 +7 -32345 +987654321` | 16.7 → 7.5 | 47.8 → 13.3 | 21.1 → 9.2 | 45.6 → 10.9 |
| `2.75 -5.0 1e3 123x 1-2 ++7` | 20.3 → 17.6 | 56.4 → 53.9 | 29.1 → 24.4 | 50.2 → 47.9 |

Loading Datalog and running the typed suite changed by less than 1 ms.
In change maps, allocating less delayed collections until more records
were live. Peak RSS for the JIT-only report rose from 162 to 185 MiB
on arm64 and 163 to 188 MiB on x86-64. Of the collection points tried,
collecting after building the head records let the temporary lists go
before constructing the base records and indexes. Peaks settled at 165
and 168 MiB. The full report fell from 195 to 193 MiB on both machines.
Both saved JSON reports matched byte for byte.

## Explicit page reclamation after a collection (2026-12-14)

Tried returning pages only on request in a disposable build, keeping
the normal growth policy, logical capacity and address reservations.
After an explicit collection the allocation area and old copying space
are empty. The other space holds the survivors. Discarded pages beyond
each live prefix, rounded up to 64 KiB, by replacing the mappings on
macOS and using `MADV_DONTNEED` on Linux. Also tried keeping the first
32 MiB of each region. The control performed the same collections.

On an M3 Max running macOS and a Ryzen 5 5600X running Linux under
Hyper-V, held 3,145,728 pairs through 42 million temporary pairs, then
dropped the list and collected. Sampled RSS while waiting for input
twice per configuration. For the live case held 2,097,152 pairs across
the request, allocated a million more pairs and checked the original
list's length. For the repeated case built and dropped 2,097,152 pairs
three times, collecting after each burst. CPU medians over five fresh
processes in shuffled order exclude the sampling runs.

| Measurement | Collect only | Keep 32 MiB per region | Discard all unused pages |
| --- | ---: | ---: | ---: |
| arm64 idle RSS (MiB) | 295.5 | 102.0 | 5.9 |
| Ryzen idle RSS (MiB) | 300.5 | 102.2 | 6.5 |
| arm64 live case RSS (MiB) | 199.4 | 101.9 | 53.1 |
| Ryzen live case RSS (MiB) | 201.8 | 102.4 | 54.4 |
| arm64 three bursts CPU (ms) | 226 | 242 | 270 |
| Ryzen three bursts CPU (ms) | 309 | 329 | 346 |

Peak RSS barely changed. A separate run returning from 400,000 nested
calls still held about 37 MiB on arm64 and 22 MiB on the Ryzen after
discarding unused heap pages. The guest stack has its own allocation.
Moving it inside the current collection primitive would invalidate the
frame pointer held by the JIT. Keep stack resizing separate.

An explicit trim looks useful before an idle period. Repeatedly faulting
the pages back in cost 19% and 12% CPU in the three-burst case. Leave
ordinary collections alone. A portable implementation still needs to
coordinate Windows decommit with the committed prefixes of all three
regions and cover stress collections and partial failures.

## Adopt shen-jit.trim-heap (2026-12-14)

Added a separate zero-argument primitive so callers can choose when
to pay for touching the pages again. It collects the calling isolate,
frees spare large blocks and asks the OS to discard the unused pages.
Ordinary collections keep their reuse policy. Stress runs preserve
the words poisoned by the collection.

Windows needs a writable prefix in all three regions large enough for
the next evacuation. Keep at least the initial commitment, lower the
allocation limit before decommitting, then use the existing growth
path to extend the prefixes again. This also handles partial failure.
The result reports whether all requests succeeded.

Repeated the preceding workloads on the M3 Max with the two primitives
in the same macOS build. With collect and trim respectively, idle RSS
was 295.4 and 6.0 MiB, live RSS was 199.3 and 53.0 MiB, and CPU time
for three bursts was 224 and 256 ms. Peak RSS was unchanged.

Ran the kernel, library and KLambda stress suites and sanitizers on
macOS. Also checked the runtime, a closed program that trims twice
and allocates again, and all 1,402 KLambda cases under stress on
Windows x86-64 UCRT64 and dynamic and static Linux builds for arm64
and x86-64 in Docker. The Windows test decommits one region and
extends all three to exercise recovery from a partial trim.

## Skip permanent constants and drop the free tail (2026-12-14)

The owner scanned the full high-water mark of constant slots for roots,
then again to sweep code, even after the last temporary expression died.
After merging free ranges, remove a free suffix from the count used by
both walks and by the image writer. Keep the chunks for the next allocation
so addresses stay valid. In both walks skip eight ownership bytes at once
when all eight belong to permanent program code. A mixed group still
gets the individual checks, including slots being loaded.

Compared with the initial heap trim implementation on a macOS M3 Max
and a Ryzen 5 5600X
running Linux in Hyper-V. After 30,000 evaluations or replacements of
a caller with an inline guard, trim once and request 1,000 collections.
Median cumulative GC milliseconds for the process, including setup,
from three shuffled runs per build. The candidate here changed only
constant slots. Results matched and live heap stayed at 297 KiB on macOS.

| Work before the collections | M3 Max | Ryzen |
| --- | ---: | ---: |
| No expressions | 74 → 72 | 109 → 111 |
| Temporary expressions | 145 → 77 | 195 → 115 |
| Installed replacements | 180 → 79 | 243 → 126 |

Temporary expressions left 12,402 slots instead of 43,998. Replacements
still left 132,390 slots. This reduces the work of repeated collections.
It does not free installed definitions or reduce the peak of the burst.

## Grow the guest stack in place and trim on request (2026-12-14)

On the same machines, tried shrinking the allocation with realloc and
copying live frames into a smaller calloc block. Both got the reported
capacity down after returning from 400,000 nested calls. On macOS the
allocator still held about 36 MiB resident. On Linux the copying variant
held 37 MiB after ten bursts and took 85 ms CPU against 35 ms before.

Reserve the 1 GiB stack maximum once after the VM's globals. This costs
1 GiB of virtual address space per VM. Commit pages as
the stack grows. Fresh pages read as fixnum zero. The stack never moves,
so growth needs no copying, overwriting of old frames or reloading of
frame pointers after calls. Explicit trim discards whole pages above
the post-collection mark with room for unchecked leaves. Ordinary
collection leaves capacity alone.

Compared with the constant-slot change alone. Run the recursion, trim
and check values kept across the call, once or ten times per process.
Sample RSS while waiting for input. Medians over seven shuffled runs.

| Measurement | M3 Max | Ryzen |
| --- | ---: | ---: |
| Stack capacity after trim (MiB) | 16 → 0.5 | 16 → 0.5 |
| Idle RSS after one burst (MiB) | 36.9 → 5.8 | 21.9 → 6.5 |
| Peak RSS for one burst (MiB) | 37.3 → 20.8 | 31.6 → 21.4 |
| CPU for ten bursts with ten trims (ms) | 24.5 → 33.3 | 35.5 → 44.7 |

Against the initial heap trim implementation, one deep call without
trim took 11.6 → 9.4 ms and
16.5 → 10.7 ms CPU respectively (nine runs after warmup). A loop
allocating 42 million pairs took 49.8 → 50.3 and 52.9 → 52.8 ms.
Seven shuffled macOS runs after warmup put the kernel suite, typed
suite, Datalog load and closed depends build within 1% of baseline.
The final Mac runs were under load, so small differences are inconclusive.
As with heap pages, save trimming for an idle period.

## Defer Windows commitment through growth and protect trimming (2026-12-14)

The initial Windows prefix used to last only until the first collection
that grew the heap. That collection backed the entire new capacity in
all three regions. Now it raises the logical limit and the existing
allocation path extends the prefixes on demand. Image loading and saving
still check backing before copying.

Compared the previous runtime with this change on Windows x86-64 UCRT64.
Medians from ten alternating pairs of fresh processes after a warm-up
pair, with `SHEN_JIT_STATS` enabled and peaks from `GetProcessMemoryInfo`.
The list and buffer workloads ran as scripts.

| Workload | Peak commit, MiB | Peak working set, MiB | Collections in both |
| --- | ---: | ---: | ---: |
| Evaluate an addition | 8.9 → 8.9 | 7.3 → 7.3 | 0 |
| 400,000 pairs starting at 4097 KiB | 65.1 → 29.3 | 14.8 → 14.8 | 1 |
| Collect with a live 32 MiB buffer | 171.8 → 40.2 | 39.1 → 39.1 | 2 |
| 2.5 million pairs | 486.1 → 197.8 | 70.8 → 70.8 | 1 |

The final semispace sizes matched in every pair. The saving depends on
how much newly available space the program actually uses.

On macOS a failed fixed mapping could leave a hole in the heap.
Keeping a safe prefix in every region left 103 MiB resident in the
live-list test above. Instead, prepare a fresh reservation before
copying and release the old one afterward. A failed reservation or
protection change falls back to an ordinary collection and reports
failure. A failed stack replacement caps growth at the intact prefix.

Repeated the trim workloads on the M3 Max, alternating the previous and
new implementations. Two samples per build after trimming gave idle RSS
of 5.8 MiB in both and live RSS of 53.6 → 53.2 MiB. Copying the live list
into fresh pages raised peak RSS from 199.4 to 231.9 MiB and CPU time
from 111 to 117 ms. Three bursts took 275 → 281 ms CPU. These are
medians of five runs per build under load.

A local fault injection test refused the reservation and each of the
three protection changes separately. It also refused release of the old
heap and simulated a failed stack replacement that unmapped a page.
All six cases returned false and preserved the rooted list through
300,000 more pairs and another trim.
Runtime tests also cover Windows growth across a collection, poison
across two flips under stress, and a stack starting at 96 words growing
to its 256-word limit.

## Release the inactive copying space before copying on macOS (2026-12-14)

Once all three replacement regions are writable, the old inactive
copying space has no readers. It lies at one end of the old reservation,
so when page aligned it can be released separately before copying.
Release the rest afterward. If the first release fails, still switch
to the new heap and report failure. Stress runs keep the old behavior.

Compared with the preceding fresh-reservation implementation on the
M3 Max. Nine paired runs in shuffled order after two sampling pairs
lowered median peak RSS for the live list from 231.7 to 199.3 MiB.
Median CPU time went from 117.4 to 116.4 ms for that list and 277.1
to 279.2 ms for three bursts. Idle peak RSS stayed within 1 MiB.
The benefit is the lower peak while copying live data.

Repeated fault injection with each copying space active, including
partial failures of each of the two releases. All fourteen cases
reported failure and preserved the list through further allocation,
collection and trimming.

## Planning permanent definitions (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the two walks for validation and copying after the loop plan changes.
The first walk now keeps offsets and a list of the objects it finds. Publishing
symbols can allocate their names, so it precedes reserving one block for the
definition. Copying and translating references in that block cannot fail. This
removes the slot undo log and the list of code objects to disown on failure.
The same walk handles the FFI's private description. The runtime lost 73 lines
excluding blanks and comments.

- Stage 1 installed 1,722 procedures in the same 118,642 permanent words.
  The promotion routines requested 870 KB of temporary storage in 899 calls,
  down from 2,394 KB in 4,069 calls. Peak temporary space fell from 216 to
  208 KiB. On a sealed HTTP response load it rose from about 7 to 13 KiB,
  though total requests fell from 1,799 to 700 KB. The Shen heap used the
  same space in both builds on that load, typed tests and redefinitions.
- The first attempt slowed installing 6,000 new additions by 15%. Recording
  the unpublished name took a common leaf to nine entries, growing the small
  address map on every installation. Letting its 16 slots hold 12 entries
  before growing removed that regression. Larger tables still grow at half full.
- Tried keeping just the map and traversing list tails in a loop, with recursion
  for heads. That saved another 27 lines and 151 KB of stage 1 requests. Scanning
  the hash table slowed reinstalling an identical identity function by 15.5%.
  Keep the ordered list for sequential writes and bounded C stack use.
- Copying a pair with memcpy before replacing both fields did redundant work.
  Writing the two relocated fields directly cost three lines. Over 30 interleaved
  rounds against the original runtime, installing an identical leaf was within
  1%, nested code took 9% less time and a 2,048-element list constant 12% less.
  Over 32 pairs, reloading additions with an unrelated definition tracked went
  from 2.4% slower to within 1% of the original runtime.
- In disposable builds, matched the promoted graphs and packed instructions
  passed to the JIT during stage 1, typed tests, HTTP loading and redefinitions.
  Failed each of 23 allocation or publication steps in turn with a shared cyclic
  graph and nested code. Each time, the previous binding and heap slots survived,
  including collection, image reload and a retry. Added a smaller reservation
  failure and image regression test to the runtime suite.

## Rejected direct closure construction and temporary code templates (2026-12-16)

Apple M3 Max, macOS arm64, against the ordered promotion plan. Tried each
change separately over 30 interleaved rounds. Both left permanent space and
the stage 1 image unchanged.

- When the loader returns exactly the previous code, the closure alone
  needs permanent space. Allocating it there saved 24 heap bytes and 24.5%
  of the time to reinstall an identity function in a C loop. A Shen script
  installing the same bytecode 30,000 times took 6.2% less time. None of
  29,708 installs in the redefinition benchmark qualified. Of those, 20,700
  shared bytecode but needed a new inline body. Reloading numeric source
  qualified 396 times in 2,202 installs and took the same time. Keep the
  common path and save the 12 extra lines.
- Tried keeping the outer closure and code header on the C stack and
  packing bytes after an aligned header in the loader's buffer. Nested
  code and expressions still used the heap. Promotion copied the templates
  before a collection or buffer reuse could invalidate them. This saved
  514,200 of 8,508,320 heap bytes while loading stage 0. Installing fresh
  inline bodies in the C loop took 10% less time. The full stage 1 build
  was 0.6% faster with an interval spanning zero. Loading HTTP used 0.3%
  less heap and one more 4 KiB buffer allocation. Numeric source reloads
  showed no gain. The lifetime constraints and 28 extra lines cost too much.
- The installed graphs and packed JIT inputs matched with a large semispace.
  On the default heap, collection timing changed some function cell and
  sealed slot numbers. Decoding found no other instruction differences.
  Both trials passed 35 injected failures each, including collection,
  image reload and retry, and the runtime and JIT tests with the changed
  files under address and undefined behaviour sanitizers.

## Constant slot ownership (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the runtime after sharing isolate waits, the change saves
five core lines. It removes a second account of which slots are free.
A cleared slot can still be a root while the loader fills a range. Giving
free slots their own tag lets the collector rebuild the lookup index in
slot order, without sorting or merging. Image restoration uses the same
walk once heap and program code have claimed their slots. If the index
cannot grow, the next collection can recover the missing runs.

- In 30,000 evaluations, 30,001 of 30,002 requests took at most four
  slots. Stage 1 promoted 10,664 of 11,266 slots. Loading HTTP took
  three collections, with at most 243 free runs and about 4 microseconds
  spent sorting in total. Separate allocations per code object looked
  expensive for the small requests and would complicate promotion.
- Keeping the index sorted on release took 12 ms against 0.04 ms for
  8,000 single slots released in descending order. Searching tags alone
  took 126 ms against 4.5 ms for 2,000 two-slot requests among those
  holes. Remembering the largest available run fixed repeated misses,
  but retiring tracking wrappers still took 3.8% longer over 32 rounds.
  With the index the difference was +0.2%.
- Rebuilding costs more when holes persist. With every other slot free
  among 16,000, 100 collections took 7.2 ms against 2.2 ms (five-run
  medians). On the startup image 1,000 collections took 0.8% longer in
  24 pairs and the same time in 32 more. The cost on the artificial
  layout did not warrant a second path for unchanged runs.
- Over 24 pairs, stage 1, evaluations, HTTP, typed tests, Datalog and
  tracking were all within 0.4%. Replacements took 0.9% less time.
  The standard library install was 4% slower in eight independent rounds
  and even in 48 more. Across 20 pairs the lowering batches took 0.7%
  longer and execution 0.05% longer, both intervals spanning zero.
  Packed inputs and normalized native emission traces matched, including
  with primitives sent through C.

## Using the address map as the promotion list (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the runtime after sharing opcode and primitive lookup.
The promotion plan kept the same keys twice, once in a hash table and
once in a growing list to walk in discovery order. Now the map appends
entries in that order and indexes them by position. A single allocation
grows both the index and the entries. Validation still precedes publication
and reserving the permanent block still precedes changing constant slots.

- Tried keeping the list and pairing keys with values in the hash table.
  This saved one allocation on growth but still required a separate list.
  The ordered map makes that list unnecessary. Its inline storage costs
  64 more bytes per map on arm64, and the promotion plan loses a separate
  128-byte buffer and its bookkeeping.
- Isolates also use the map, for copying messages. Setting up the small
  index on first insertion slowed sending four-element lists by 3–9% in
  several trials. Linear search for the first 12 or 16 entries slowed
  installing a fresh inline body by 6–8%. Initializing each map in place
  with its index ready avoided both costs in the comparison runs.
- The loader now walks the nested code list with a rooted cursor. While
  checking labels it records which nested slots need captures, saving
  two instruction walks and avoiding a throwaway closure for mixed uses.
  It records a new sealed slot once and reserves room for that record
  before publishing the slot. Previously failure to grow the pending
  list could leave an unrecorded slot in the cache.
- Building stage 1, the loader and program builder together requested
  1,669,192 bytes in 634 calls, down from 1,919,408 in 1,197 calls,
  counting the requested sizes of reallocations. On HTTP the program
  builder went from 1,179 requests to 428. Installing pre-parsed forms
  over 32 pairs took 5.7% less time on the kernel and 0.8% less on typed
  code. Both used exactly the same guest heap as before.
- The installed graphs, bytecode and normalized native emission matched.
  Exercised 19 failures in loading and promotion with retry and image
  reload, and three failures in constant slot storage. Runtime and JIT
  tests passed with the changed runtime units under address and undefined
  behavior sanitizers. The core lost 54 lines.
- Stage 1 took 2.9% less time over 24 pairs. In 18 pairs, installing
  a definition with 1,024 nested siblings took 83% less time, a
  deliberately wide case to check the list traversal. Sending small
  lists through a channel was within noise and sending a message with
  shared tails took 7.8% less time over 32 pairs. Lowering, execution
  and building a closed numeric program were within noise. Isolated JIT
  compilation of 3,089 typed bodies took 0.4–0.6% longer in two runs.
  With the compiler linked first and last the differences were +0.3%
  and zero. The typed application showed no measurable slowdown.

## One number for a symbol and its function cell (2026-12-16, Apple M3 Max, macOS arm64)

Compared with the separate cell allocator after the closed builder began
decoding each body once. Every symbol already had a cell, even when unbound.
Giving both the same number removes a second allocator and free list, the search
for a name from its cell and the closed builder's table for that search.
Closed images assign cells in symbol placement order. Four application images
changed by −336 to +212 bytes as packed call operands changed width. The
installed instructions agreed after resolving cell numbers to names.

- Kept stable chunks for function and arity. Embedding both in the symbol
  took 17.7% off 15 million dynamic function lookups over nine rounds, but
  widened symbol records from four words to six without a consistent benefit
  on applications. A separate contiguous range needed more reservation and
  commitment code and gave no clear advantage.
- A burst of 150,000 temporary names above one live name left a 3,000,208-byte
  image. Trimming both ranges brought it down to 208 bytes. Walking the
  whole free list to prune it raised the first collection from 3.75 to
  5.02 ms. Rebuilding it would visit even long-lived published symbols.
  Instead, discard the list at once when no holes remain and prune only
  when the range shrinks around holes. The default image lost 7,880 bytes.
- Over 12 pairs the first collection took 3.52 vs 3.36 ms, old then new.
  With the last name also kept, the image stayed the same size but the
  next 100 collections took 4.65 vs 0.09 ms in total. They used to filter
  the free cell list every time. Allocation requests in the heap, object
  and program code through the burst and first collection fell from 14.96
  to 10.77 MB.
- The benchmark suite's geometric mean was 1.00 and independent workloads
  ranged from 0.98 to 1.00. An initial 2.7% cost on 30,000 redefinitions
  disappeared with the run order reversed and with the JIT linked first.
  Isolated JIT compilation was within 0.6% over 20 pairs, with unchanged
  median allocation requests and native code size.

## Stable root addresses without directories (2026-12-17, Apple M3 Max, macOS arm64)

Compared with the 4,096-slot chunks after symbols and function cells
began sharing a number. Generated code keeps slot addresses. The old
directories could move, so a program kept every previous directory
until its last isolate exited. Reserving both arrays once lets ordinary
growth and image restoration share one operation. The dynamic function
lookup embeds the base and still reads the current value on every use.

- Compared contiguous cells alone, both arrays contiguous, fixed chunk
  directories and the existing directories with shared bulk growth.
  With only cells contiguous the runtime had to handle two representations.
  Fixed directories kept the extra lookup and needed space for the
  largest supported arrays of chunk pointers. Bulk growth with the old
  directories sped up allocation but kept directory retirement and
  ranges split across chunks in the image reader.
- In nine rotating rounds, extending by eight slots 131,072 times took
  2.59 ms originally, 2.69 with only cells contiguous, 1.15 with both
  contiguous, 1.34 with fixed directories and 1.43 with shared chunk
  growth. Committing 1 MiB at a time cut 1.15 to 1.06 ms. Kept 64 KiB
  increments to limit unused committed memory, particularly on Windows.
- Reserve the heap first. The additional root reservations are 1 GiB
  for cells and 32 GiB for constants per program, shared across isolates.
  A reservation failure halves that request. The resulting capacity
  bounds later growth. The smallest range covering every cell (512 MiB
  plus one page increment) repeatedly changed code placement for the
  worse. In 40 pairs median native size for 3,089 typed bodies rose from
  9.19 to 9.85 MB and compilation from 38.21 to 38.96 ms. With 1 GiB,
  a further 25 pairs gave 9.19 and 9.15 MB, 36.50 and 36.43 ms.
- On default image reload, allocation requests in the heap, program
  and image sources fell from 14 to 6. The 196,768 fewer requested
  bytes include storage now supplied by 196,608 bytes of newly committed
  pages. With 2,097,153 constant slots the same counts fell from 525
  to 11. A Windows 10 x86-64 VirtualAlloc probe reserved both full
  ranges together and committed three successive 64 KiB increments in
  each, preserving earlier values.
- With the final layout, 16 pairs gave 2.59 → 1.20 ms for small
  appends and 2.65 → 0.72 ms for a million slots at once. Default
  image load and teardown took 0.582 → 0.610 ms. Saving a sparse
  two-million-slot image took 10.96 → 10.12 ms and loading it took
  3.93 → 4.08 ms. Both suite runs gave a geometric mean of 1.01.
  Independent startup was 1.03 at about 4 ms, other rows 0.99–1.01.
  Alternating two function targets for four million calls took 7%
  less time, also with the JIT linked first.
- Across 4,659 bodies only the 26 dynamic lookup sequences changed,
  each four SLJIT operations shorter. Compilation times were within
  0.3% over 24 pairs. Machine code size still varies with placement.
  Median typed size grew 5.4% in 20 allocation-instrumented pairs,
  but fell 0.35% in 60 separate pairs (mean up 0.8%). In 24 runs each
  of the typed tests, HTTP and Datalog the median changed by under
  0.3%. Peak occupied heap matched to the KiB on eight workloads.

## Reserving room before publishing symbols (2026-12-17, Apple M3 Max, macOS arm64)

Compared with the runtime after fixed-width tagged float accesses. Private
and shared interning now use one constructor. Reserving before copying a
name means the program allocator no longer needs to undo the last copy.
The collector, image reader and first spawn use the same sizing rule.
A failed weak table rebuild used to skip forwarding names. Keeping the
table requires forwarding every private name and cancelling the global
numbers just returned for reuse.

- Tried sending every new shared symbol through the code that promotes
  a private one. That saved another five lines but slowed concurrent
  interning by 5.6%, 10.6% and 6.1% with two, four and six writers in
  36 pairs. Kept direct construction with the final name and a second
  lookup under the writer lock. With that version the two and six
  writer comparisons were inconclusive in 24 pairs each.
- With 120,000 names in 20 alternating rounds, private creation took
  11.91 → 11.07 ms, five collections 19.13 → 16.86 ms and first isolate
  setup 7.70 → 5.92 ms. Reserving once at startup cut calloc and realloc
  requests in the object, program, heap and isolate code from 14 to 6
  and requested bytes from 6,292,592 to 4,203,632. This exercises a
  large private table. Ordinary startup took about 4 ms either way.
- Across 4,724 definitions the bytecode and normalised SLJIT traces
  matched, including a second run forcing primitives through C.
  Compilation took 56.21 → 56.02 ms in 18 pairs with the same 57,832
  allocation requests for 127,681,880 bytes. The suite geometric mean
  was 1.00 over 66 timed rows. In 16 pairs the application and compiler
  workloads moved by at most 1% in either direction. Peak occupied
  heap matched to within 1 KiB on nine workloads.

## Sealed-call slots on symbols (2026-12-17, Apple M3 Max, macOS arm64)

Compared with the cell-indexed cache after the symbol publication changes.
Each symbol has a fixed size and the image writer already omits its header.
Using the header's size field for the cached slot removes the array that
grew to reach the highest cell used for a sealed call. A pending entry
now identifies the slot directly. The slot itself holds the name until
binding. Redefinition keeps pending slots, while a failed load drops
its pending cache entries so a retry cannot bind an earlier caller.

- Tried a fifth word on every symbol. It took symbol storage from 116 to
  145 KiB after 20,000 evaluations calling append and reverse, and
  changed symbol offsets in images. The header kept the original 116 KiB
  and produced an identical default image with the same build identifier.
  All three ended with 12,418 constant slots and the same answer.
- Counting cumulative realloc requests in the loader, stage 1 went from
  297 requests for 951,808 bytes to 292 for 888,320, typed tests from
  1,312 for 1,712,640 to 1,308 for 1,589,760, and loading HTTP response
  with sealing from 3,002 for 5,357,824 to 2,997 for 5,116,160. Both
  alternatives saved the same requests. In 12 rotating rounds the median
  paired changes on nine application and compiler workloads were within
  1.3% of baseline.
- On 16,000 targets the inline setter cut 4.8 million isolated cache
  hits from 9.16 ms to 6.53, against 5.27 for the fifth word. In the
  same probe a cold load took 3.25% longer with the inline setter,
  or under 1% longer linking the loader separately in either order.
  Prepending 26 bytes to a short string also took 7–8% longer even
  after shifting guest code. Relinking with the JIT first or with
  the same address for sj_cn_bytes removed that difference.
- Kept the setter beside symbol_seal and symbol_unseal in objects.c.
  It runs on cache changes only. In 16 pairs creation of 16,000 targets
  and their callers took 21.58 → 21.53 ms, repeated hits 9.08 → 6.46
  and reloading 19.29 → 19.49. In 12 pairs ten million prepends took
  0.9% longer with the interval spanning zero. The improvement over
  the inline setter depends on the C code layout.
- The default image, packed bytecode and normalised native instruction
  traces matched across 4,724 definitions, including forced C primitives.
  The JIT made the same 57,832 allocation requests for 127,681,880 bytes.
  Compilation with the timing driver linked first slowed 2.02% in 48
  pairs. Moving SLJIT first gave +0.35%. Ordering the timing build to
  match each executable's compile_code and sljit_generate_code addresses
  gave 56.65 → 56.53 ms, a paired median of −0.03% in 48 pairs.
  Stage 1 took 35.66 → 35.61 ms. The geometric mean over 65 timed
  rows was 1.00, independent workloads 0.99–1.01.

## Building whole definitions outside the heap (2026-12-17, Apple M3 Max, macOS arm64)

Baseline after the loop argument scheduling change. The loader builds
code, packed bytes and empty closures
on the heap. Promotion finds them again alongside the literals and inline
bodies, checks the graph, copies it and transfers the constant slots.
Stage 1 installed 1,717 definitions including 222 with nested code. The
three temporary object kinds accounted for 755,936 of the 872,224 bytes
copied for definitions, excluding symbol names.

Tried two alternatives for the whole tree, leaving expression closures on
the heap. Both avoided temporary heap allocation during installation.
Neither changed the space occupied by the installed definitions.

- Stage objects in a small local buffer with overflow blocks. The existing
  promotion pass still validates the graph and materialises the copy.
  This needs a second allocator and explicit release of completed child
  ranges on failure. The collector used to take care of those.
- Build the objects at the end of program space. Walk that region to find
  references to validate and relocate, skipping the graph map for the new
  objects themselves. Rewind on failure. Before publishing any symbol,
  reserve room for all names and copies and grow the symbol table. Once a
  name is visible, rewinding past it would leave a dangling reference.
  A new header reusing old bytecode must leave the old slots alone.

Median CPU milliseconds for one installation of each pre-parsed definition,
48 interleaved rounds. The last column gives the temporary heap bytes saved
by either variant.

| Input | Current | Buffer | Direct | Bytes saved |
| --- | ---: | ---: | ---: | ---: |
| 1,561 stage 0 definitions | 5.257 | 5.133 | 4.845 | 706,864 |
| 3,089 typed and loop definitions | 9.636 | 9.386 | 9.033 | 1,005,432 |

Direct construction saved about 7% of installation time. Across 12
interleaved rounds the paired median changes for typed tests, HTTP and
Datalog loads, the kernel suite and THORN were all within 1% for both
variants. HTTP saved 375 KiB out of 101,900 KiB with collections disabled.
Loading a file of 100 functions 100 times reused bytecode with new inline
bodies 9,900 times. Direct construction took 0.35% longer over 18 pairs.

The decoded graphs agreed, including nested bytecode, constants and sharing.
Collection timing changed some slot numbers in HTTP. With room to avoid
collection even the packed graphs matched. Normalised SLJIT traces and JIT
allocation counts agreed over 4,650 definitions. Exercised failed builds
with allocation failures and limited program space, then collected, saved
and reloaded the previous definition and retried under collection stress.

Kept the existing path. The prototypes added 81 and 110 lines respectively,
including duplicated constructor code. Sharing initialisation would still
leave two allocation lifetimes and a new rollback protocol. The generic
graph walk remains necessary for literals, shared data and foreign objects.

## Numbering private globals on assignment (2026-12-17, Apple M3 Max, macOS arm64)

Compared with the runtime after the permanent definition experiments.
Compiling a temporary expression used to give a global number even to a
name read while unbound or set only in a branch never taken. The weak
symbol sweep recovered these numbers and had to undo that work if the
replacement table failed to allocate. All 715 constant global accesses
during bootstrap used published names. Of 23 private accesses in the
typed suite only five needed a new number, all stores.

Kept fixed offsets for published and numbered names. Other constant
names use the number in the stable symbol slot. This saves the dynamic
symbol check and lets the same code see a later assignment. A number now
keeps its name alive, including a slot reserved explicitly by the host.
Removed recycling, its rollback and the separate limit for published
globals. This also exposed an existing bug. A handler ignoring its error
could intercept a computed first assignment before it ran. Only failed
reads can take that shortcut.

Deferring reads alone still numbered every skipped assignment. For a
temporary closure compiled before binding and called 1.5 million times
afterwards, using the general dynamic path cost 11.4% on reads and 5.9%
on stores. Always calling C cost 41% and 55%. Loading the number directly
cost 2.5% and 0.6% in the first comparison. With the handler fix one run
gave 18% and 7%, then four repetitions gave 2.1–3.1% and −0.6 to +1.8%.

For 3,000 fresh failed reads or skipped assignments the highest number
fell from 3,085 to 85. Each saved three C allocation requests and 57,376
bytes in the instrumented runtime, excluding SLJIT. The extra instructions
raised median native code from 846 to 924 KiB and 907 to 1,181 KiB
respectively. These workloads took 2.3% and 7.0% longer. Neither pattern
occurred at scale in the application runs.

Across twelve paired rounds the typed suite, sealed HTTP, Datalog load
and reachability, kernel tests, THORN, eval, definitions and tracking
moved by −0.6 to +0.6%. Each median's bootstrap interval included zero.
Peak occupied heap agreed in all eleven workloads with 512 MiB
semispaces. Over 24 pairs, compilation CPU moved by +0.02% on bootstrap
and +0.03% on typed and loop code. Packed instructions, normalized SLJIT
output and JIT allocation counts and bytes agreed for 4,650 definitions.
Checked collection across first binding, failed table rebuild and retry,
concurrent numbering, isolate growth and image reload.

## Borrowed code on reinstallation (2026-12-17, Apple M3 Max)

Against the build with separate sum permission, the loader now passes the code it approved for reuse to
promotion. The plan identifies the new header borrowing the old range
instead of inferring ownership from the address of its bytes. Promotion
also attaches the native entry. Forced reservation failure with a new
inline body left the old binding and slots intact through collection and
retry. The common-ID image matched. Over ten pairs, changed definitions,
repeated definitions, typed and sealed HTTP loads moved +0.5%, −0.8%,
−0.2% and −0.9%, with all intervals including zero. The first workload
used the same 6,777 KiB of permanent objects.

## One pass of the closed builder (2026-12-17, Apple M3 Max)

Against the build with explicit code reuse, tried a control-flow context per code body and one per
pass. Kept the latter. Each scan starts live with no handlers and returns
whether a label gained facts. Graph discovery has its own progress flag.
The one-shot builder still owns the scratch arrays. No new allocation
or dependency worklist is needed.

Six rotating rounds building depends, shen-git, source-deps and the guide
gave median times in ms of 121/153/186/115 before, 123/150/183/115 per
pass and 123/151/185/117 per body. All four embedded images matched byte
for byte across the three builds with a common build ID. Running depends
on the kernel gave the same output.

## Checking object coverage (2026-12-17, Apple M3 Max)

Against the build with per-pass flow, added compile-time guards on the type field and census
and a direct example of every family in the collection and image fixture.
A spare test tag without a census name failed compilation. The normal
common-ID image matched. The fixture checks that an inline body and an
exception value still share their pair after movement and reload. It also
reads the containing vector address after each allocating constructor.

Keep policy specific to the operation. Packed bytes can enter a definition
through its code but cannot be an ordinary mutable constant. The collector
traces a pointer owner that saving an image must drop. Monitor messages
must survive reuse of the terminated isolate's record. A shared fragment
would complicate transfer of large blocks, and materializing on receive
would move allocation failure to the receiver. Kept the current ownership.

## Which vector printers survive closing (2026-12-17, Apple M3 Max)

Compared the build with object coverage checks, a shared function in
prims.c and an inline definition in ops.h. Keep the function in prims.c.
The closed builder depends on the same declared unary arity and binding
as shen-jit.printer. Keeping a binary function by mistake can pull eval
into a closed program. Test the lookup directly because the full kernel
writer tries any bound function on an ordinary symbol tag.

Four application images matched with a common build ID. Over six rotating
rounds the shared function moved median build times for depends, shen-git,
source-deps and the guide by less than 2 ms each. Both versions took about
15% less time in a twelve-round lookup loop, with no corresponding claim
for application speed. A scratch unary identity primitive needed an enum
entry, a name and arity, a C case and lowerer recognition. Both ordinary
and forced C dispatch worked without another JIT rule. Keeping the lookup
in C lets the builder use it without running guest code while closing.

## Root primitive operands for the duration of the call (2026-12-17, Apple M3 Max)

A dictionary insertion followed by a two-argument hash left the inserted value
in the third argument slot. After unwinding the guest frames and collecting,
a discarded 8 MiB buffer was still live and a guarded pointer in its place
missed the release round. Limiting the scan to the active arity released both.
The large allocation became reusable spare storage. Apply hands its inputs to
the guest window and never resumes reading them.

Against scanning all five slots, clearing all five on return cost 5.8% on the
kernel suite and 11% on JSON decoding over ten rotations. Recording the active
arity instead cost 0.8% and 1.8% respectively, with HTTP +0.7% and typed tests
−1.4%. Looking up arity at collection from a saved primitive index gave similar
times and coupled the collector to the primitive table. Kept the arity.
Forcing every primitive through C made synthetic hash and addition loops
19% slower with the active count. Under normal compilation both were within
1% in the ten rotations. Normalized emission and JIT allocation matched.

## Ordinary image output releases the publication lock (2026-12-17, Apple M3 Max)

The ordinary writer already copied the entire image. Take that snapshot while
holding the shared lock, then serialize from its own allocation. Read words that
can be published concurrently with relaxed atomic loads and let both JIT binding
paths resolve a sealed slot from one atomic read. A worker may only bind the same
stable target. Validate the launch slots before changing home on terminal save.

With the earlier writer blocked after one byte of output to a pipe, a worker
could reach a share but had to wait for the reader to drain the pipe. With
the shorter lock it completed the share before draining. Both images reloaded.
The snapshot alone and the version with atomic reads produced byte-identical
payloads to the longer lock for six saves at the same executable path.

Over nine rotations, saving 8 MiB of shared data took 10.84, 10.69 and 10.71 ms
for the old, short and short with atomic reads respectively, all at 30,640 KiB
peak RSS. The same order for 16 MiB of private bytes was 15.12, 15.43 and
14.52 ms, all at 55,200 KiB. Kept the atomic version. The closed builder keeps
its own storage and reporting since saving it ends the process.

## Should an ordinary saved image drop superseded definitions? (2026-12-17, Apple M3 Max)

Kept stable program space and the ordinary snapshot. An offline census loaded
each image, followed all symbol names, function and arity cells, independent
constant slots, globals and references from every heap object. For each code
object it also walked its constant and nested code range, counting shared
positions once. That preserves dynamic lookup and old closures reachable
only as values. The census excludes native code and origin paths, neither
of which the image stores. It counts object words separately from packed slots.

Fresh saves of the kernel, HTTP response, JSON, Datalog and Markdown had no
unreachable permanent object words. Five failed typed module loads before
a successful retry left 540 words. Loading the JSON streaming benchmark
source ten times over JSON left 88,072 object bytes in a 4,007,820 byte image,
and the Datalog benchmark ten times left 65,920 in 3,786,432 bytes. These were
explicit source reloads. Ordinary module use loads a module once. Saving the
previous procedure in a global before redefining a one-argument function kept
all 27 old words live and both versions callable on reload.

Over twelve alternating pairs, running just the marking pass before an
ordinary re-save took median combined CPU from 0.85 to 1.50 ms for the kernel,
3.38 to 5.29 ms for HTTP and 3.03 to 4.75 ms for the ten JSON loads. The
address table and slot marks together held about 1 MiB, excluding temporary
growth. The output matched without omission. Actual compaction would also
have to remap references and handle shared constant ranges.

Changing and calling one definition 30,000 times did leave 5,999,800 object
bytes unreachable in 7,490,940 bytes. Rewriting an image would do nothing
for the live process, which also generated 8,125 KiB of native code. Revisit
if sustained reload becomes an application workload. The ordinary saves
gave too little to recover to justify a second relocation path.

A separate count with source tracking on found 162 superseded paths after
the ten JSON source loads and 171 after the ten Datalog loads. The extra
path strings took 5,184 and 4,275 bytes respectively. Neither case increased
the permanent native body count over one load. The loop changing and calling
one definition did, from 262 permanent bodies for one call to 30,261 for
30,000 calls. The two kinds of growth do not call for the same remedy.

## Identify primitive rows by their bytecode numbers (2026-12-17, Apple M3 Max)

The loader checks arity and sj_primitive uses it to tell the collector which
arguments are live. A length check allowed two rows of different arities to
trade places. Index each initializer by its enum label. Swapping the + and
number? rows now produces the same startup image. Check for gaps and oversized
argument lists in the runtime tests. The change map reads the labels directly
and still understands positional tables from earlier revisions.

A single macro list also worked, but would hide the enum and initializers from
the tools that read C syntax. Both alternatives and the original positional
table gave identical executable text and startup image with a common build
ID. In ten rotating rounds, designated and macro rows moved typed load time
by +1.1% and +0.8% and HTTP by −2.2% and −0.2%, all within noise.

Changing the primitive count now requires reviewing what a closed program
can reach. Adding a trial primitive tripped the assertion. This reminder
cannot check a change of semantics. An exhaustive switch would also need
124 labels for primitives with no special action in follow_primitive.

## How much do interactive definitions retain? (2026-12-17, Apple M3 Max, macOS arm64)

With the indexed primitive table and on-demand polling, counted native bodies by name after
trimming the heap. Kept bodies originally registered for temporary code
separate, since the REPL transition can retain them for active frames.
Generated bytes exclude allocator overhead. Counted site and patch storage
using the production header size.

- In the REPL, defining nf as adding a changing literal and calling it
  directly 100 times left no native body for nf. Calls inlined it and the
  collector freed 101 temporary bodies. Calling through shen-jit.function
  retained one body for 100 identical definitions and 100 bodies for 100
  changes (22,756 generated bytes and 3,200 bytes of metadata). Starting
  and joining a worker that called nf after each edit gave the same count
  and size as calling through the procedure.
- Requesting the JSON or Datalog module ten times instead of once added
  no permanent bodies or paths. Explicitly reloading the JSON streaming
  benchmark and running stream.text each time took stream.* from 3 to 21
  bodies, adding about 15 KB of native instructions. The Datalog benchmark
  with db.random went from 1 to 10 bodies, adding about 9 KB. With source
  tracking, the extra paths took 5,184 and 4,275 bytes respectively. The
  Datalog origin table also grew by 32 KiB.
- In the image census described above, 1,000 identical leaf installations
  left 135,864 unreachable object bytes but no lost constant slots. Reuse
  shares the executable part. Each new definition still has its own closure
  and inline identity. Changing the literal each time left 199,800 bytes
  and 999 slots. Storing every tenth closure in a global kept exactly 100
  more closures, code objects and slots live. After reload the current
  procedure and the first saved one returned 2 and 11 for input 1.

Compared the loader with reuse disabled and with the bytecode match
extended to ordinary named calls to other functions. Kept the identity
checks on constants and the exclusions for captures and inline guards.
Twelve rotating runs, median elapsed milliseconds including startup.
Each source load below also called the benchmark function.

| Workload | Current | Disabled | Extended |
|---|---:|---:|---:|
| 1,000 identical leaf definitions and calls | 8.22 | 9.42 | 8.16 |
| 1,000 changed literals and calls | 9.48 | 9.51 | 9.48 |
| 100 JSON streaming loads | 147.35 | 150.80 | 151.27 |
| 100 Datalog loads | 178.47 | 178.49 | 178.52 |

Disabling reuse added 999 compilations for identical leaves. Extending
reuse saved 99 compilations in JSON and none in Datalog. In separate
100-load runs without the calls, extension saved 11,880 and 97,416
unreachable object bytes and 99 and 1,980 slots respectively. Neither
change addressed growth under editing. Keep the narrow reuse rule.

Changed procedures still accumulate in a long session. Reclaiming one
would need to account for escaped values, sealed targets, workers, active
frames and native return sites. Ordinary module use showed no growth on
repeated requests, so did not introduce a second publication lifetime.

## One published count of globals (2026-12-17, Apple M3 Max, macOS arm64)

A worker joining between the table unlock and publication of the count
needed a second count in the isolate table. Moved publication inside the
lock when growing a batch. Admission rounds up to the same 256 slots, so
assignments within that batch need only the writer lock. A failed growth
leaves the old count even when some VMs already have room.

A test shim stopped a new worker between context creation and admission,
forced a failure after the main VM grew, then admitted the worker during
retry after the table unlock and before the symbol received its number.
Removing only the second count left that worker short of storage. Both
versions publishing under the lock passed, including admission within a
batch. Six contexts then numbered the same 8,192 names while collecting
and retained their own values. A saved image with 30,000 new bindings
reloaded with the last batch intact.

Over twelve rotating runs, assigning 30,000 pre-interned names with eight
waiting workers took 1.24 ms with two counts, 1.03 ms publishing under
the table lock every time, and 0.55 ms taking it only at batch boundaries.
Without workers the medians were 0.24, 0.24 and 0.23 ms. Reading the
values took about 0.05 ms on all three. Isolate and parallel suite medians
moved by less than 1%. Kept the batch rule. It removes the second count
and avoids visiting workers when their slots are already available.

## Linking a runner without the loader (2026-12-17)

Compared a stripped full runtime alone with the existing release runner
and a runner without the symbolic loader. Closed analysis already refuses
reachable installation. Put the install case beside tracking in the
builder dispatch and keep the instruction table with the decoder in the
JIT. Leaving the entire loader object out of the link makes a new direct
dependency on installation a link error.

First tried suppressing both installation and foreign definition and
giving the linker separate sections for loader, program and FFI functions.
On macOS that saved 16,976 bytes. On Windows it kept the installer and
added 2,048 bytes. With the loader omitted explicitly, separating foreign
definition from the other FFI operations saved only another 192 bytes on
macOS and nothing on the other two targets. Kept the FFI dispatch intact.

Stripped native sizes in bytes. The last two columns are the additional
bytes in a builder that can write the corresponding runner. The Windows
deltas vary slightly across links.

| Toolchain | Full before / after | Runner before / after | Old delta | New delta |
| --- | ---: | ---: | ---: | ---: |
| Apple M3 Max, macOS arm64, clang | 374640 / 374640 | 306464 / 289680 | 54432 | 53416 |
| Linux arm64, GCC 14 | 396264 / 396264 | 330336 / 330296 | 51426 | 53002 |
| Windows x86-64, MinGW GCC 12 under Wine | 443904 / 444416 | 405504 / 392704 | 59691 | 57998 |

On Linux the file shrank by only 40 bytes, though GNU size reported
16,043 fewer text bytes. All three lost the installer and could still call
a saved foreign function. Keep the delta. A full runtime alone simplifies
packaging but adds 51 to 85 KB to every closed application on these builds.

On the Mac the closed depends application occupied 701,684 bytes with
the stripped full runtime, 633,508 before and 616,724 after. On 24 kernel
files median time over 24 runs was 47.69, 47.73 and 47.42 ms respectively.
All compiled 329 procedures with the same peak heap. A small application
started in 2.68, 2.60 and 2.54 ms over 120 runs each. The distributions
overlapped. Both image payloads agreed after the header.

Six rotating clean builds with four jobs took median child CPU times of
3.90 s for a development build plus stripping its runtime, 5.35 s for
the previous release recipe and 5.40 s without the loader in the runner.

## Collecting while the builder evaluates code (2026-12-17, Apple M3 Max, macOS arm64)

Named definitions are refused while workers run. Anonymous code can
still grow the constant table and frame bound. A worker computed the
tracked slot count before skipping the builder's roots. Both collectors
could also read a shared symbol's flags while assigning its global number.

With the original shared frame bound, ThreadSanitizer reported four
races in a probe alternating 768 anonymous installations and global
assignments with 1,536 worker collections. Two concerned the constant
count and ownership capacity, one the bound and one the symbol word.
Skip the bookkeeping in workers and skip weak marking after first
spawn publishes every symbol. Compared a relaxed atomic frame bound
with passing the spawning VM's bound to each child. Both ran clean.
Kept one bound updated when tracking code, including on image reload.
Only the builder can increase it, and a worker can use the older value
because the new anonymous code can never run in that worker.

Over twelve rotations, the original, atomic and inherited versions took
27.69, 27.49 and 27.86 ms for 30 collections with 30,000 private names
and 5.19, 5.11 and 5.06 ms after publication with four waiting workers.
The parallel and isolate suites differed by less than 1%.

## Scanning large blocks without a second allocation (2026-12-17, Apple M3 Max, macOS arm64)

The collector pushed the index of each newly reached large block onto
a growing array, even for strings and byte buffers with no edges. Running
out of memory for that array during tracing was fatal. Tried queuing only
vectors, then linking those vectors through their block descriptors. The
descriptor array stays put through both drains, including the one after
the symbol sweep. Only then can the large block sweep compact it. Popping
a vector clears its link but leaves it marked so a cycle cannot queue it
again. Image collection still copies large objects when requested.

Median microseconds per collection over twelve rotating runs with 128
rooted blocks of 256 KiB each. The rest of each row's blocks held bytes.
Vectors referred to one another in a ring and each kept a small pair alive.

| Vectors | Original | Queue vectors only | Link descriptors |
| --- | ---: | ---: | ---: |
| 0 | 2.27 | 1.91 | 1.88 |
| 32 | 447 | 445 | 446 |
| 128 | 1806 | 1813 | 1804 |

With 32 vectors the scan made four allocation requests totalling 1,920
bytes, then two totalling 384 bytes, then none. With 128 vectors only
the linked version removed all four. Kept the links to eliminate that
failure path. A descriptor grows from 24 to 32 bytes, 1 KiB more for
these blocks. Median peak RSS stayed between 33 and 34 MiB throughout.

## Reserving a received message (2026-12-17, Apple M3 Max, macOS arm64)

The receiver used to disable collection stress and advance the allocation
cursor itself. The heap now checks the entire message against the limit,
reserves the table entries for incoming large blocks and allocates the
copied portion normally. A collection during that allocation can shrink
the table's used prefix but cannot consume the reserved entries. No
collection is allowed once the first block changes hands.

Compared the original with heap reservation alone and with recording the
adopted block count and size while sending. Median milliseconds over 18
rotations, using a channel in one context for the first three rows.

| Work | Original | Heap | Count at send |
| --- | ---: | ---: | ---: |
| 120,000 small lists | 11.84 | 11.38 | 11.52 |
| 750 lists with one 300,000-byte buffer twice | 13.94 | 13.93 | 13.92 |
| 180 lists with two buffers and a repeated vector | 12.75 | 12.74 | 12.69 |
| Parallel suite | 112.59 | 112.65 | 112.59 |
| Isolate suite | 414.65 | 412.27 | 414.73 |

Kept heap reservation alone. Counting at send added two words to every
fragment and needed a second accounting site for monitor messages. Neither
broader workload showed a clear gain. A combined request over the limit
failed before any block was taken. An accepted request kept its buffer
through a collection, including with collection stress enabled.

## Names kept by discarded calls (2026-12-17, Apple M3 Max, macOS arm64)

A call by name encodes a function cell number. The loader sets the symbol's
called bit so that a collection cannot give that number to a different name.
It stays set after the calling code dies. Turning it off without another root
broke calls from a nested closure and a procedure live only on the stack.

Counted private names that would disappear without the bit, excluding names
marked by other edges, numbered globals, functions and arities. This is an
upper bound since live code can still need a name. The kernel suite left one,
`stlib-regression.pages`, in a conditional test. THORN, the typed, native,
module and C FFI tests, loading HTTP response, JSON streaming, the Datalog
suite and its call graph left none. No earlier collection in those runs
had a higher count.

Compared the existing bit with two alternatives.

- Keep private targets as extra constants of anonymous code. This needs a
  temporary array and a second reservation to fit them before nested code.
  It leaves rejected named definitions marking their targets permanently.
- Flag code containing private calls. Scan its packed instructions when
  collecting it and again when promoting it to permanent storage. This
  makes the collector interpret instruction operands and their lengths.

Both passed collection at every allocation, reuse of freed cells, later
definition and redefinition, promotion of a closure and image reload.
Discarding 10,000 closures each calling a different undefined name, then
collecting twice, left 13,004 symbols with the bit and 3,004 with either
alternative. Live heap fell from 523 to 289 KiB. Trapping errors from
10,000 different undefined calls also kept 10,000 extra names with the bit.
Reusing one target or using fresh names as literals showed no growth.

In twelve rotating rounds neither alternative gave a clear improvement on
the ten workloads. With 5,000 closures still live, fifty collections took
16.04 ms with the bit. Extra constants added 7.4% and scanning added 14.4%.
Kept the bit. Revisit if a long-running application repeatedly compiles
fresh unresolved targets and retention becomes material.

## A failed assignment to a global was ignored (2026-12-24, Apple M3 Max, macOS arm64)

`objects.set` returned the value it stored, or the cleared word after an
error. `save.global` dropped that result and always returned 0, so
startup, saving and the closed build went on after running out of memory.
Numbering a global for the first time can collect before it fails, and
some of them could then use addresses read before the collection. Found while
checking by types which values the runtime holds across a collection.

Forced a collection and an error at each assignment. Before, saving with
a failed entry point reported success and wrote an executable that ran
the launcher. A closed build that failed to set `shen-jit.*isolate*` also
reported success. Now both exit with 1 and leave no file, and a failure at
startup prints that the launcher cannot start.

`objects.set` now returns a boolean. Only the `set` primitive needs the
value, which it already has. Returning a status from `save.global` alone
left two problems: unbinding stores the cleared word, which looks like the
error, and comparing the result with the stored value reads that value
after a possible collection. Reading everything before the assignment, or
in another order, would only have hidden the stale addresses.

In six alternating runs, 20 million compiled assignments took 11.2 ms
before and after, and 1,094 / 1,060 ms through the primitive's helper.
Numbering 100,000 new globals took 23.1 / 23.0 ms. The macOS runtime kept
its size.

## Dead slots of suspended calls (2026-12-24, M3 Max)

A user reported that a non-tail recursion over a string took quadratic
memory. Each suspended frame kept its suffix, which it never read again,
since the collector scans the whole stack. Copying 97,000 characters
peaked at 7.7 GB. Both runtimes now clear such slots before a collection
(design.md, where it describes the stack scan), and it finishes
with a 4 MB heap limit.

The baseline below is the build before this change, with the runs in
alternation.

- **Rejected: the mask in the site table.** The walk then needs the
  program lock. Eight isolates that each allocate under 2,000 frames took
  15 times as long, and 25% longer with shallow stacks. The mask now
  sits in a word before the return address, which needs no lock.
- **Rejected: one liveness walk per slot and call,** with the JIT's
  `dead?`. The kernel suite took 4% longer, loading THORN 9% and THORN's
  `set` 11 to 13%. Discarding the masks cost the same, so all of it was
  the analysis. Over the kernel, port and lowerer it took 5.6 steps per
  instruction.
- **Kept: one backward pass per function.** The kernel suite, stage 1 and
  THORN are within about 1%, and the 65 benchmark rows over 2 ms did not
  move. A build that compared each mask with an exact walk found no
  difference in 46 suites. The C runtime has the same pass, and is level
  to 2% slower on the kernel suite and THORN.
- **The cost of deep stacks.** Each collection walks every suspended
  frame. A loop that only allocates takes 2% longer under 2,000 frames
  and 32% under 100,000. In eight isolates it takes 11% longer under 100
  frames and 75% under 2,000 (25% in the C runtime). Clearing only when
  the heap is about to grow was not tried.
  Stepping from frame to frame by address, as the C runtime does, and not
  by index then took 6% off the loop under 100,000 frames and 9% off the
  eight isolates under 2,000.

A count over the kernel, port and lowerer found about 65% of the slots
it checked dead. Code with float, word or vector registers clears
nothing. Nor does a call that `shen-jit.apply` makes, as its mask is
always empty: a recursion through it over 20,000 characters still runs
out of memory with a 64 MB heap limit.

At first code with a handler cleared nothing either, as 155 of the 4,294
calls counted are in such code. A recursion through `trap-error` then
kept its values as before, and its handlers could catch the resulting
out-of-memory error: over 20,000 characters with a 64 MB heap limit, a
sum came out as 3,271. Now each call also keeps what the later handlers
of its function read, and the sum is right with a 4 MB limit. With 1 GB
it peaks at 38 MB, down from 318 MB.

One set of slots serves all of a function's handlers. In the C runtime
over the kernel suite it missed 92 of 36,467 dead slots, against an
exact walk that follows the active handlers. No mask was wrong there or
in the 23 suites of a Shen/0 build with the same check. The kernel
suite, stage 1 and THORN take the same time as before.

The Shen/0 pass at first took `jump-unless-entry` as reading every slot,
so a call before a dynamic call with several arguments cleared nothing.
The exact walk did the same and could not show it. A right fold over
20,000 characters peaked at 316 MB, against 37 MB in the C runtime and
in both now. With the walk corrected, 23 suites and THORN found no wrong
mask, and times did not change.

**Not done: reading a string's head early.** The kernel puts `(hdstr S)`
where a pattern's `X` is used. If that is after the recursion, as in
`(let R (fold F Xs) (F X R))`, each frame still needs its string and
memory is quadratic. The lowerer could read the head before the call, at
the cost of a slot and of reads on paths that never use it. No program
that needs it is known. `(F X (fold F Xs))` reads it first, and so does
naming it in a `let`, which [performance.md](../performance.md#data)
now advises. Lists share their tails and stay linear.

## Out-of-memory errors lost at the limit (2026-12-24, Apple M3 Max, macOS arm64)

A large allocation refused at `SHEN_JIT_MAX_HEAP` collected with a request
of 0 small words. That fits any room, so the reserve for the error stayed
closed. With fewer than about 6 words left below it, the message or its
exception could not be made. A handler received `[]`, and an uncaught
error lost its text. It was rare on a heap filled once, but repeatable in a
program that caught one such error, kept 2 more pairs and then asked for
a large vector. Reported from outside against the C runtime, and present
in both.

Both runtimes now open the reserve when they refuse a large object, up to
what the limit leaves after live large blocks, and making the exception
can use it even under GC stress. In C, `raise_with` tries once more after
a failure, which also covers errors raised with no refused object.

`test.large-reserve` and `test_error_reserve` leave one word below the
reserve. The C test fails in all four of its cases without the fix.

## Dead slots of the running frame: left (2026-12-25, Apple M3 Max, macOS arm64)

A loop that uses one buffer of 9 MB a turn runs out of memory at 16 MB
with half the heap free, and needs 20 MB. Its own frame still holds the
last buffer when the next is allocated, in C too. Clearing covers
suspended frames only.

A prototype published the frame only up to its last live slot, with no
new instructions: 33 lines added and 9 removed in five files. The loops
then ran at 11 MB, and `test-core` passed. A dead slot below a live one,
frames over 63 slots and typed code still keep theirs. It changes what
the collector scans, for a case that needs a tight limit and objects of
nearly half of it, so we documented the limit instead.

## Protect the inactive survivor space (2026-12-25, Apple M3 Max, macOS arm64)

Poisoning catches many stale pointers only when the program uses the
word it read. Denying access catches the read itself. The collector
probe keeps a pointer across an allocation that fails after moving its
root. The relocated cycle survives, the ordinary build reads poison
through the old pointer and the guarded build faults at that load.

With both debug options and `SHEN_JIT_GC_STRESS=1`, three alternating
runs of `tests/isolates.shen` took 20.586, 19.521 and 19.674 seconds
with poisoning alone and 23.660, 23.710 and 23.703 seconds with
protection. All passed 94 checks. Keep the two protection calls per
collection for the earlier diagnosis. The 20.5% median cost applies to
this stress workload. Only guarded builds under stress request protection,
and Windows keeps poisoning alone.

## Dead blocks for objects a little smaller (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

An object of 256 KB or more takes a dead block of exactly its size, or a new one, as in the C runtime. But
C had its blocks from `malloc`, which keeps the pages of freed ones, and ours are mapped and unmapped. With sizes that
differ, nearly every object paid a page fault for each of its pages, which takes two to three times as long as clearing them.
The benchmark's row of 300 to 550 KB showed 1.7 times C's time. Larger and more varied sizes showed four.

Now an object also takes a dead block up to a quarter larger. The whole block counts towards the limit, and so
nothing else changes. Guarded builds still ask for the exact size, so that the guard page follows the object.

| µs each | M3 Max: 0.21 | before | after | Ryzen: 0.21 | before | after |
| --- | --- | --- | --- | --- | --- | --- |
| 400 KB, always | 3.1 | 3.1 | 3.1 | 10.9 | 10.8 | 11.1 |
| 300 to 550 KB | 2.9 | 7.1 | 3.3 | 14.6 | 25.6 | 12.4 |
| 300 to 2,800 KB | 26 | 92 | 16 | 91 | 386 | 111 |
| 2 to 34 MB | 396 | 1,052 | 862 | 1,555 | 5,730 | 4,717 |
| 64 bytes appended to a string of 512 KB | 38 | 41 | 10 | 43 | 115 | 42 |

The peak of memory over these is the same: 117 MB, and 120 on the Ryzen, where C took 352 and 155.

On the M3 Max, blocks up to an eighth larger gave 27 µs for 300 to 2,800 KB, a quarter 17 and a half 16.
Only the row of up to 34 MB gains from more: 646 with a half and 543 with twice the size. There few objects
fit between two collections, so few dead blocks are at hand. It is left at that, since a block may stay
in use for long and holds the difference. [Later](#dead-blocks-up-to-twice-as-large-2026-12-30-apple-m3-max-and-ryzen-5-5600x)
such a block gives it back.

## Dead blocks up to twice as large (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

Making and writing buffers of 2 to 34 MB whose sizes differ still took 1.5 times what it took in 0.21 on the M3 Max
and 1.9 times on the Ryzen. There were two causes. A new block was cleared though the system had just zeroed it,
which also touches all its pages. And few objects of that size fit between two collections, so few dead
blocks are at hand and most are too large or too small.

- **A new block is not cleared.** Its first word tells: it is 0, and a block that held an object has a header there.
- **An object takes a dead block up to twice as large**, where it was a quarter larger.
- **A survivor gives back the rest.** When a collection keeps an object whose block is more than a quarter larger than it,
  the pages after the object are unmapped. So nothing holds more for long than before. Windows frees a mapping only as a
  whole, so there the library's `munmap` now decommits them. Messages in blocks of the C library keep theirs.

Each case runs in a process of its own with a limit of 1 GB. Sizes follow a fixed sequence. The best time of ten
runs in two processes, µs for each buffer, and the largest peak of resident memory:

| 2 to 34 MB | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| Made only | 690, 395 MB | 1,086, 113 MB | 127, 39 MB | 2,419, 139 MB | 5,605, 115 MB | 1,125, 39 MB |
| Made and written | 983, 376 MB | 1,510, 113 MB | 571, 114 MB | 3,769, 141 MB | 7,103, 114 MB | 2,694, 83 MB |
| The same, the last four alive | 1,240, 738 MB | 1,011, 423 MB | 855, 388 MB | 3,032, 533 MB | 5,096, 432 MB | 3,283, 363 MB |
| The same, every eighth kept | 1,157, 550 MB | 1,013, 316 MB | 624, 281 MB | 3,073, 369 MB | 4,940, 313 MB | 2,604, 190 MB |
| One that doubles from 64 KB | 728, 173 MB | 1,339, 133 MB | 1,082, 98 MB | 6,910, 146 MB | 7,481, 134 MB | 7,254, 82 MB |

| Smaller | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| 300 to 2,800 KB, written | 72, 640 MB | 54, 53 MB | 41, 48 MB | 176, 79 MB | 234, 54 MB | 169, 47 MB |
| The same, the last four alive | 55, 529 MB | 54, 62 MB | 45, 55 MB | 167, 85 MB | 234, 66 MB | 179, 56 MB |
| 1 MB, then a little over half of it, kept | 29, 238 MB | 30, 239 MB | 30, 241 MB | 156, 234 MB | 156, 235 MB | 151, 257 MB |

The last row is the worst for memory: every buffer that is kept can take a dead block of nearly twice its size, and
holds it until the next collection. On Windows the other rows take 11 to 31% less time and none peaks higher. Before it
could decommit there, the last row peaked at 348 MB instead of 236, as the whole blocks counted.

What was compared, over the same cases, in another run, and the row of a half in one of five runs each:

| | M3 Max: written, 2 to 34 MB | Last four alive | 1 MB and half | Ryzen: written | Last four alive | 1 MB and half |
| --- | --- | --- | --- | --- | --- | --- |
| Only not clearing | 1,346 | 948 | 239 MB | 5,440 | 4,094 | 236 MB |
| And half as large again | 940 | 831 | 239 MB | 3,850 | 3,492 | 234 MB |
| Twice, never given back | 575 | 610 | 329 MB | 2,689 | 3,001 | 359 MB |
| Twice, all given back | 574 | 869 | 241 MB | 2,694 | 3,662 | 255 MB |
| Twice, given back above a quarter | 583 | 772 | 241 MB | 2,695 | 3,292 | 255 MB |

Never giving it back takes half as much memory again where such buffers are kept. Giving back all of it
costs more than keeping up to a quarter, since the next object then finds smaller blocks.

What is still slower than in 0.21 is the buffer that doubles, 1.5 times on the M3 Max and 5% on the Ryzen, and
there also the cases with four alive, by 7 to 8%. All of them peak at a tenth to seven tenths of its memory.

## Keeping an isolate's dead blocks for longer, taken out again (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

Strings of 0.3 to 3 MB from four isolates [took](benchmarks.md#whole-programs-after-the-work-on-speed-for-024-2026-12-30-apple-m3-max-and-ryzen-5-5600x)
1.5 times what they took in 0.21 on the M3 Max and 1.2 times on the Ryzen. The parts were timed apart, with four isolates
and 800 strings of 256 KB. "Tried" is the change below:

| Median ms, thousand page faults | M3 Max: 0.21 | now | tried | Ryzen: 0.21 | now | tried |
| --- | --- | --- | --- | --- | --- | --- |
| Strings made once, sent again and again | 42, 15 | 51, 16 | | 97, 169 | 97, 150 | |
| Made each time and dropped, nothing sent | 17, 3 | 49, 173 | 15, 3 | 147, 15 | 159, 685 | 154, 12 |
| Made each time and sent | 70, 18 | 97, 184 | 77, 17 | 247, 108 | 219, 770 | 243, 116 |

So sending costs about what it did, and making costs more. An isolate starts with a heap of 16,384 words, where each large
object brings on a collection. A dead block is kept until the next one, so an object can take only the block of the
one just before it. A string made from a buffer needs two. One of them is unmapped and mapped again, and the system
clears all its pages. The C library, which gave out the C runtime's blocks, keeps the pages of those it gets back.
0.21 on Linux with `MALLOC_MMAP_THRESHOLD_=131072 MALLOC_MMAP_MAX_=100000`, which makes the library map every
large block, takes as long as this runtime does: the whole program goes from 425 to 640 ms, where this runtime takes 599.

**Tried: a dead block that the runtime mapped stays until the second collection after the one that found it dead,** with one
more state of a block.

| Median ms, peak MB | M3 Max: 0.21 | now | tried | Ryzen: 0.21 | now | tried |
| --- | --- | --- | --- | --- | --- | --- |
| 200 strings of 0.3 to 3 MB from four isolates, each read as bytes in the main program, three times | 115, 2,570 | 270, 1,592 | 200, 1,727 | 416, 2,426 | 553, 1,086 | 412, 1,220 |
| The same, not read | 83, 2,741 | 155, 1,662 | 147, 1,589 | 284, 2,569 | 340, 1,086 | 340, 1,107 |
| 400 buffers of mixed sizes from one isolate | 204, 619 | 175, 330 | 153, 339 | 268, 119 | 306, 92 | 285, 95 |

**It was taken out, since ordinary programs do not need it.** Medians of 9 runs or more on the M3 Max, in alternation:

| Median ms, peak MB | now | tried |
| --- | --- | --- |
| A JSON file of 3.5 MB, read and decoded four times | 194, 101 | 194, 102 |
| JSON decoded as it arrives; decoded again after each chunk | 247, 44; 120, 68 | 246, 44; 119, 68 |
| A file of 60 MB copied by `fs-copy` | 94, 42 | 95, 42 |
| 16 JSON files of 0.5 to 1.2 MB, read and decoded by four isolates, three times | 170, 105 | 169, 107 |
| The same files only read, 20 times | 135, 66 | 133, 70 |
| Small documents parsed by four isolates; parsed values sent back; rows sent back | 116, 47; 131, 51; 270, 51 | 117, 47; 131, 51; 271, 51 |
| Three stages of messages | 334, 47 | 331, 47 |
| The guide rendered by `tools/guide.shen` | 105, 52 | 105, 52 |
| A change map of six commits | 1,025, 163 | 1,028, 163 |

The page faults are the same in each row to within a hundred. The only gain is in programs whose isolates make large strings and buffers
one after another, and the peak rises there. The large strings are left as they are: twice the page faults of 0.21, for half to two thirds of
its peak.

**Also rejected:**

- **Blocks from the C library for all large objects once there are threads.** Faster on the Ryzen, with peaks two to five
  times higher.
- **Messages' blocks kept for two collections too.** Faster by another 15% on the M3 Max, level on the Ryzen, and one
  case then peaks higher than in 0.21. The C library already keeps their pages.
- **Taking a dead block without a collection and without counting it.** Peaks up to nine times higher.
- **Collecting by the heap's goal and not by its capacity** in an isolate. Slower.
