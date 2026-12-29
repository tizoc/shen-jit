# Shen/0 runtime

This directory contains a native implementation of the Shen/JIT runtime.
The [Shen/0 compiler](../../tools/shen0/README.md) runs on hosted Shen.
The resulting launcher supplies its own collector, scheduler and machine
code emitters. The default build and releases use this launcher. The
optional C runtime in `legacy/runtime/` supplies a recovery host and test reference.

## Try it

From a checkout with the [build dependencies](../../docs/building.md)
installed, use the pinned Shen/JIT release or set `SHEN0_HOST` to a compatible launcher.

```sh
make bootstrap
build/shen0-jit eval -e '(+ 20 22)'
build/shen0-jit repl
```

Use `make DIAGNOSE_TRAPS=1` to build the launcher and runner with
[diagnosed Shen/0 checks](../../tools/shen0/spec.md). Run `make` again
to return to an ordinary build. CI enables both debug options for GC
stress except on static Linux x86-64, which exercises the ordinary build.

Use `make GUARD_PAGES=1` alone or with `DIAGNOSE_TRAPS=1` to put an
inaccessible 64 KiB region immediately after each movable storage
allocation and large block the runtime maps. An access there faults in
hardware. Run under a debugger to see the offending instruction.
The guard starts at capacity, so it misses writes past the logical end
that still fit in the allocation. It also misses underruns and accesses
that skip over the guard. It does not guard individual small
objects or blocks supplied by foreign code.

With GC stress enabled, a guarded build on macOS or Linux also tries to
make the evacuated survivor space inaccessible until the next collection.
A stale pointer into that space faults even on a read. Windows and hosts
that refuse the protection keep the usual poison. The allocation area
remains writable.

When invoking `tools/shen0/runtime.shen` directly, the builder and runner
accept `--diagnose-traps`, `--guard-pages`, `--static` (Linux only) and
`--runner` once each in any order after `--unsafe --smt` and before the
target, image ID file and output path.

For independent recovery run `make deps-scheme` and `make bootstrap-scheme`.
After fetching both sets of dependencies, `make check-bootstrap-independent`
compares five generations built from source. In a source archive use `make deps-seed` to fetch the compiler host.
The two builds share the [stage order](../lowerer/stage0.h). The Shen/0
build writes `shen0-image.id`, `shen0-runtime`, `shen0-jit.img` and
`shen0-jit` under `build/`. Use UCRT64 on Windows. Only load trusted images and programs.

For a [release archive](../../docs/building.md#package-the-shen0-runtime),
run `make check-shen0-release` with the same host. The two launchers in
`build/shen0-release/` carry the runner as a delta. Set `SHEN_JIT_PATH=lib`
to use checkout libraries with those launchers. The unpacked archive has
its own adjacent `lib/`.

On Linux use `STATIC=1` for bootstrap, release and the matching checks.
The runtime compiler takes `--static` after `--smt`. The manifest's
`if-static` selects [kernel services](platform/static.shen0),
[streams](platform/static-io.shen0) and [workers](platform/static-threads.shen0).
Keep these callbacks limited to the signatures the runtime actually uses.
Run `python3 -B tests/shen0/runtime/replacement.py --static --stress`
on each Linux architecture to check a static build against static C.
The static release checks also inspect the ELF headers of saved programs.


[The manifest](launcher.shen0) declares `if-builder`. Passing `--runner`
to [the compiler driver](../../tools/shen0/runtime.shen) selects its
second arm. Keep role differences at the entry points so the compiler
can prune whole subsystems. [The release test](../../tests/shen0/runtime/release.py)
checks that ordinary and closed programs get exactly their respective
native prefixes, including when built from a saved launcher.

For differential tests, build a launcher with the C build's ID and image.

```sh
make all legacy
python3 -B src/runtime/build.py --checked --reference
build/shen0-native eval -e '(+ 20 22)'
```

[build.py](build.py) supplies `build/legacy/image.id` explicitly. This allows
both runtimes to read the same image. For static differential tests,
start in a clean tree and pair `make all legacy STATIC=1` with
`python3 -B src/runtime/build.py --reference --static` so the embedded C image
advertises the right features. A bare runtime needs `--image`
or `SHEN_JIT_IMAGE`, and never looks for an image elsewhere. The compiler's SMT checks are
enabled by `--checked` and always run for `make bootstrap`.

## Reading the implementation

Start at [launcher.shen0](launcher.shen0). The [hosted driver](../../tools/shen0/runtime.shen)
selects a platform and a CPU, reads each file and supplies the target
declarations. File order determines native code layout. A file can hold
several namespace headers. Each header controls its own imports, and
only exported names are visible to clients. For example, the `emit`,
`machine` and `slab` namespaces live together in [jit/emit.shen0](jit/emit.shen0).

The two `.shen` files run at build time. [syntax.shen](syntax.shen)
expands scoped cleanup and common instruction forms. Its `let-value` binds
values in turn and returns the first `#vm.cleared`, which means that an
error was raised, without running the rest. `packed-name` is the word that
`objects.short-name` makes of a symbol with that name. [inventory.shen](inventory.shen)
defines the ordered rows used to derive bytecode numbers, installer names,
operand roles and instruction widths. The [inventory test](../../tests/shen0/runtime/runtime_input.py)
compares those tables with the C definitions. Macro expansion precedes
name resolution, typechecking and borrowing checks.

| Start here | Follow the code |
| --- | --- |
| [launch.shen0](launch.shen0) | Read settings, restore the image, root the command line and enter the Shen launcher. |
| [core/value.shen0](core/value.shen0) | Decode tagged words, headerless pairs and object layouts. |
| [core/storage.shen0](core/storage.shen0) | Reserve the VM, permanent program space, root arrays, stack and heap ranges. |
| [core/objects.shen0](core/objects.shen0) | Intern symbols and allocate objects. [Promotion](core/promote.shen0) preserves sharing and cycles. |
| [program/image.shen0](program/image.shen0) | Relocate image records, and check those of an image from outside the executable. [save.shen0](program/save.shen0) writes snapshots and executables. |
| [program/install.shen0](program/install.shen0) | Install symbolic definitions. [closed.shen0](program/closed.shen0) and [closed-flow.shen0](program/closed-flow.shen0) analyze reachability for closed programs. |
| [program/stage.shen0](program/stage.shen0) | Read the stage inputs and build a new image. |
| [primitives/](primitives/) | Implement numeric, dictionary, byte, I/O and other primitive operations. |
| [ffi/](ffi/) | Resolve libraries, marshal arguments, keep foreign roots and implement [the public API](../../include/shen.h). |
| [concurrency/](concurrency/) | Create isolates, publish shared graphs and transfer channel messages. |
| [platform/](platform/) | Provide OS services. Linux and macOS also use the POSIX thread, console and sampling implementations. |
| [diagnostics/](diagnostics/) | Track native sites, reconstruct backtraces and report heap and compilation statistics. |

### Native execution

[The shared stubs](jit/stubs.shen0) enter one native adapter frame.
The first entry into an uncompiled closure invokes [the JIT](jit/jit.shen0).
It [decodes](jit/decode.shen0) and [lowers](jit/lower.shen0) the whole
function, resolves labels and publishes its entry. The emitter selects
[ARM64](jit/arm64.shen0) or [x86-64](jit/x86-64.shen0). Generated code
has no interpreter fallback.

A guest call stores a return label and callee in slots 0 and 1 of a
guest frame, places arguments after them and jumps to the callee's
entry. Returns jump through the saved label. Tail calls reuse the
current frame. S0 holds the frame pointer, S1 the VM, S2 a cached
slot and S3 the heap pointer. R2 carries the argument count and R0
the result. The stack grows in guest memory.

### Collection and publication

A helper that can collect first publishes the heap pointer, active
stack and movable roots. Reload movable values after returning. Native
code may embed the address of a permanent object or a stable root slot.
The value inside a root slot can move.

Every word is a `usize` to the compiler, so signatures, record fields and
the state's layout name those that hold Shen values or lead to them:

| Name | Meaning |
| --- | --- |
| `value` | A Shen value or an address inside an object. It may move at a collection. |
| `fixed` | A value that never moves: a symbol, a permanent object or what a function cell holds. |
| `slots` | The address of words that the collector updates, such as roots. A load from it gives a `value`. |
| `table` | The address of words that hold only `fixed` values. |
| `work` | The address of work memory, which the collector neither updates nor scans. |
| `raw` | Bits that are no value, though they may come from inside an object. |
| `usize` | Any other word: a size, an index or an address outside the heap. |

The build turns the names into `usize`, so they do not change the code.
`make check-values` walks the checked program of every target and kind of
runtime (the builder, the runner, the embedded one, closed libraries and
the static ones) from its entry points, along every path. It reports a
value that is used after a collection, stored where the collector does not
look, or given a name that denies it. It also reports a root read after its
window closed, and a failure that is lost or used as an object. It has no
list of exceptions. The check reads field types after namespace resolution.
A VM field can use `(handle state)` where the module imports `(storage state)`,
or `(handle storage.state)` with a qualified import.

When it reports code that is right, say in the source what the code knows:
a function that only returns its argument, such as `storage.promoted`,
gives a word another name. The check believes it, so keep those few, and
say why each holds.

[The check](../../tools/check-values.shen) lists what it does not see. The
main limits are memory that a caller chooses, values that nothing keeps
alive, the code that the JIT emits and the collector's own correctness.

[The collector](core/heap.shen0)
copies live data into survivor space and tracks large blocks separately.
It first clears the slots that suspended calls never read again, which
[the JIT](jit/liveness.shen0) records before each return address.

Isolates collect their private heaps independently. The program lock
protects compilation and shared publication. A separate lock guards
isolate and channel tables. [Channels](concurrency/channels.shen0)
reserve receive space before adopting large message blocks. Inspect
the failure paths as well as successful transfers when changing ownership.

## Verification

Run the [compiler tests](../../tools/shen0/README.md#validation) and
the following commands from a built checkout. The replacement tests
need the kernel, Tree-sitter dependencies and the usual prerequisites
for `make test-core test-libs`.

```sh
make generated build/tools/native.shen
make check-bootstrap
python3 -B tests/shen0/runtime/replacement.py --stress
```

[bootstrap.py](../../tests/shen0/runtime/bootstrap.py) clears `PATH` for
each generation. Starting with the seed, the host compiles the next
runtime and runs the stage 0 lowerer. The new runtime builds its image
with `--stage1`. The test compares generations C and D byte for byte,
including their separate runtimes, images and complete launchers.
It invokes the platform signing tool by absolute path on macOS.

[replacement.py](../../tests/shen0/runtime/replacement.py) uses a disposable
tree. When present it builds the C reference and runs differential probes. It builds
the default targets with `CC=false` and runs the core and library suites.
`make test-kl test-ops` runs cases in the launcher with
[kl_cases.shen](../../tests/kl_cases.shen). The stress option exercises
both launchers under collection pressure and repeated shutdown. For a
remote build, stage into a fresh directory with `--stage DIR`, transfer
the directory and run the script there with `--run-staged --stress`. When
changing platforms, run `make deps-seed` there first to select a native host.

On dynamic Linux or macOS, `make test-shen0` exercises the production
image loader with files, pipes and corrupted snapshots. It also checks
[collector internals](../../tests/shen0/runtime/heap.shen0), including
stale-pointer poisoning, and runs the interrupt, profile, publication
and FFI fixtures. These checks work from the source archive.

In a checkout, `make test-legacy-shen0` also compares instruction widths
and operand roles with C. The [value checks](../../tests/shen0/runtime/values.py)
compare C enum values and object layouts. The [packer checks](../../tests/shen0/runtime/pack.py)
compare delta bytes and failed writes with the independent C encoder.
The target also compares the two launchers and repeats live proxy shutdown.
Full CI runs these comparisons in the Linux reference job.

### Performance

Run the multi-worker and SIMD benchmarks manually on an idle machine.
Shared CI runners cannot isolate core contention or memory bandwidth. Use
a directory containing the benchmark suite's input files with
`--bench-dir`. Run the following from the repository root after building
both `make` and `make legacy`. The first command uses the production launcher.
Omit `--independent` to measure the checked differential launcher with the C image.
The isolated collector probes still use the common reference image.

```sh
python3 -B tests/shen0/runtime/performance.py --independent --bench-dir "$BENCH_DIR"
python3 -B tests/shen0/runtime/multicore.py --samples 11
python3 -B tests/shen0/runtime/native_bench.py
```

The limits for elapsed time divided by C time are 1.05 for the suite,
1.10 for stage 1, 1.05 for Datalog and 1.05 for collection. The other
drivers report one-, two- and four-worker results and SIMD reads from
strings, shared bytes and external pointers. The compiler enforces a
512 KiB budget for machine code and literals on each target.
