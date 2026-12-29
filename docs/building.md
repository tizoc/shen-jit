# Building and testing

## Build from a checkout

From a checkout, `make deps` fetches the pinned kernel, Shen/JIT bootstrap and [shen-compose](https://github.com/tizoc/shen-compose) releases into `.deps/`,
checked by hash. The kernel archive includes precompiled KLambda, sources and tests. CI downloads the same release
for each platform.

The pinned Shen/JIT release runs the lowerer and the [Shen/0](shen0.md) compiler.
The default composer is a binary from the matching shen-compose release.
On Windows use UCRT64 with `unzip`. If you already have compatible executables,
set `SHEN0_HOST` and `SHEN_COMPOSE` to their absolute paths.

```sh
git clone https://github.com/tizoc/shen-jit
cd shen-jit
make deps
make
```

This writes `build/shen-jit`, the Shen/0 launcher with its image and closed runner.
If upgrading a checkout, rerun `make deps` to refresh the seed. See
[build stages](design.md#build-stages-and-startup) for the order of compilation.

### Bootstrap the Shen/0 runtime

Both checkout builds use Make, shell tools and, on macOS, `codesign`.
Neither needs a C compiler. To check successive builds with the default
seed, run `make check-bootstrap` after `make deps`. The checks need Python 3.

For independent recovery from a clean checkout, use
[Shen/Scheme](https://github.com/tizoc/shen-scheme) on Chez Scheme.
This path downloads the kernel, Shen/Scheme and the pinned composer
sources. It runs those sources, the lowerer and the compiler under
Shen/Scheme. The resulting runtime builds its own image.

```sh
make deps-scheme
make bootstrap-scheme
build/shen-jit eval -e '(+ 20 22)'
```

The published Shen/Scheme binary for Linux x86-64 needs a recent glibc.
On older systems set `SHEN_SCHEME` to a compatible local build.
For static Linux add `STATIC=1` to the build and checks.

To compare the two paths, run `make deps deps-scheme` and then
`make check-bootstrap-independent`. It starts each generation in a fresh
directory with no C runtime or generated files. Host commands run with an
empty `PATH`. Three generations from the release and two from Shen/Scheme
must agree byte for byte, from composed overrides through the complete
launcher. On macOS the check also compares unsigned code and verifies the
signatures on the builder and runner.

### Offline recovery from source

Start with a working 64-bit [Chez Scheme](https://github.com/cisco/ChezScheme)
installation including its boot files, GNU Make, a POSIX shell, tar, gzip,
standard shell utilities and either sha256sum or shasum. Use MSYS2 UCRT64
on Windows. macOS also needs codesign. Building Chez itself is a separate
step that can require a C toolchain and Chez boot images. The recovery
build needs no C compiler, Git, Python, network access or installed Shen
implementation.

Get `shen-jit-VERSION-bootstrap.tar.gz` and `SHA256SUMS` from a trusted
release. Verify the archive before extracting it, for example with the
following commands on Linux. Substitute the release number for VERSION.
Use `shasum -a 256 -c -` on macOS if needed.

```sh
grep '  shen-jit-VERSION-bootstrap.tar.gz$' SHA256SUMS | sha256sum -c -
tar xzf shen-jit-VERSION-bootstrap.tar.gz
cd shen-jit-VERSION-bootstrap
make bootstrap-offline
build/shen-jit eval -e '(+ 20 22)'
```

Set `CHEZ` to the absolute path to the Chez executable if necessary.
For static Linux add `STATIC=1`. Copy the complete `build/shen-jit`
(`build/shen-jit.exe` on Windows) to install it. Keep its appended image
and closed runner intact.

The trust boundary includes Chez, the system tools and the kit's sources
and pins. The release checksum checks integrity against the manifest.
Authenticate the manifest independently if its origin is uncertain.
The kit carries three upstream archives in `.deps/sources`. Each build
checks them against the SHA-256 pins in `tools/ci-deps.sh` before extraction.
A missing or changed archive stops the build. Chez compiles the Scheme
sources in the Shen/Scheme distribution, including its published kernel
translations. This host runs shen-compose from source, the lowerer over
the kernel release's KLambda and the Shen/0 compiler. The build verifies
stage 0 against `generated.sha256` and runs the new runtime for stage 1.
Regular CI uses the pinned Shen/Scheme binary for the independent build.
Nightly, manual and release runs use prebuilt Chez to check the offline
kit against the packed launchers on all six targets, byte for byte.

From a checkout, `make deps-source` fills the same cache while online.
Run `make bootstrap-offline` later, or `make bootstrap-kit` to package
the tracked sources and the three verified archives for another machine.
Set `CI_OFFLINE=1` when packing to require a populated cache.

### Cross-compiling the runtime

With either Scheme path, set `TARGET` to `linux-arm64`, `linux-x86-64`,
`macos-arm64` or `windows-x86-64` to stop after generating stage 0 and
the unsigned runtime and runner. For example:

```sh
make bootstrap-offline TARGET=linux-x86-64 STATIC=1
make bootstrap-scheme TARGET=windows-x86-64
```

The binaries are `runtime` and `runner` under `build/cross/TARGET/`
(with `-static` appended to the directory for static Linux). Even with
a matching target, this step never executes or signs the output.
On the target, run the native build without `TARGET` for signing on
macOS, stage 1, packing and verification. Compare cross output with the
native offline build's `build/shen0-runtime.unsigned` and
`build/shen0-runner.unsigned` (insert `.exe` before `.unsigned` on Windows).

### Optional C reference

A Git checkout retains the previous C implementation, SLJIT and xxHash
under `legacy/`. Run `make legacy` to build `build/legacy/c-shen-jit`.
The alias `make bootstrap-c` is still available. See `legacy/README.md`
in the checkout for recovery using a matching stage 0 directory.
Keep each launcher with its own image.

Source and binary releases exclude this directory. In a source archive
run `make deps-seed` or supply `SHEN0_HOST`. The regular checkout and
the independent Scheme build work with the entire directory removed.

### Package the Shen/0 runtime

The normal `make release stlib` targets produce the same executables as the following packaging build.

```sh
make shen0-release SHEN0_HOST=/path/to/shen-jit
make check-shen0-release SHEN0_HOST=/path/to/shen-jit
```

`shen0-release` writes `shen-jit` and `shen-jit-stlib` under
`build/shen0-release/`. Both carry a smaller runtime for programs built
with `--closed`. The development launcher from `make bootstrap` uses
the full runtime for those programs.

`make shen0-package` puts the two executables, libraries, examples, tests,
headers, licenses and guide in a tarball beside the executables, or a ZIP
on Windows. A checkout needs the guide build dependencies. A source
archive already includes the rendered guide. `check-shen0-release` builds
the package, reproduces the runner and its delta, and tests the unpacked
archive. CI runs the bootstrap check on every target using the pinned kernel.

On Linux ARM64 and x86-64, add `STATIC=1` to build a standalone Shen/0
launcher and closed runner. For example, from a source archive with a
working host and Python 3 and binutils for the checks, run

```sh
make STATIC=1 CC=false SHEN0_HOST=/path/to/shen-jit check-shen0-release
```

The archive name ends in `-static.tar.gz`. The launcher needs Linux with
`/proc/self/exe` available to read its embedded image. It uses no dynamic
loader or shared libraries. It supports isolates, native code and the
profiler. It omits the `shen-jit/ffi` feature, so use a dynamic build for
libraries that call C. Saved executables keep the profile of their builder.


### Updating composed overrides

Edit the feature for your change in the [kernel manifest](../src/port/kernel/manifest.shen) or
[the launcher layer](../src/port/launcher/changes.shen). A checkout build runs
shen-compose on the pinned kernel sources and writes only the changed definitions
and additions to `build/overrides/`. Each file there corresponds
to one kernel source file. Keep the feature list in the manifest and the source file list
in `KERNEL_OVERRIDES` in the Makefile up to date. Add port names to the target's
[package exports](../src/port/kernel/packages.shen) and declare any new runtime call
arities in [tokl.shen](../src/lowerer/tokl.shen) so both bootstrap hosts agree.
`make test-overrides` checks that every kernel replacement comes from these layers.
Release tarballs carry the compiled output and build without shen-compose.

```sh
make build/port/overrides.shen
make update-generated
make test-core
```

CI runs the same composition step and checks the compiled output against
`generated.sha256` with both bootstrap hosts.

## Build variables

These can be set on the command line, or in a file `local.mk`, which git ignores:

| Variable | Default | What it is |
| --- | --- | --- |
| `SHEN0_HOST` | `.deps/shen-jit/shen-jit` | The launcher that compiles the runtime from a checkout or source archive |
| `BOOTSTRAP` | `$(SHEN0_HOST)` | The Shen that makes the generated files |
| `COMPOSE_SRC` | `.deps/shen-compose-src` | Composer sources for the independent build |
| `SHEN_COMPOSE` | `.deps/shen-compose/shen-compose` | Composes port overrides from the kernel sources |
| `SHEN_SCHEME` | `.deps/shen-scheme/bin/shen-scheme` | Shen/Scheme for independent recovery, `make bench` and `make bench-independent` |
| `CHEZ` | `scheme` / `chez` / `chezscheme` | Chez Scheme executable for `make bootstrap-offline` |
| `SOURCE_CACHE` | `.deps/sources` | Cache of pinned upstream archives for `make deps-source` and `make bootstrap-offline` |
| `TARGET` | host target | Cross-compilation target for `make bootstrap-scheme`, `make bootstrap-offline` and `make cross-runtime` |
| `KERNEL_KL` | `.deps/kernel/klambda` | The kernel's KLambda directory. Checkout builds need `sources/` and `extensions/` alongside it. |
| `KERNEL_DIR` | `.deps/kernel` | The kernel, for `make test-kernel`, `make test-thorn`, `make test-overrides` and `make bench-independent` |
| `BENCH_DIR` | `.deps/shen-scheme-src` | Shen/Scheme's sources, for `make bench` |
| `STLIB_DIR` | none | The standard library's sources, for `make bench-independent`, which leaves that workload out without them |
| `PANDOC` | `pandoc` | pandoc, for `make guide` and `make dist`. On Linux, `sh tools/ci-deps.sh pandoc DIR` fetches the release CI uses |

`make bench` also needs Shen/Scheme, as above, and `sh tools/ci-deps.sh shen-scheme-src .deps/shen-scheme-src` fetches
its sources.

## Test suites and targets

`make test-core` checks the runtime, the compiler and the port. `make test-libs` checks the
libraries and their applications. Before the first library run, fetch the pinned Tree-sitter
dependencies with `make deps-tree-sitter` or set `TREE_SITTER_SOURCE` and
`TREE_SITTER_C_SOURCE` to existing runtime and C grammar source roots. Tests do not download them.

```sh
make test-core test-libs
```

| Target | What it does |
| --- | --- |
| `make test-shen0` | Standalone compiler, executable formats, FFI and runtime probes on dynamic Linux or macOS with Python 3 and a C compiler |
| `make test-core` | `test`, `check-lowerer`, `check-generated`, `test-kernel`, `test-stlib`, `test-thorn`, `test-native`, `test-ffi`, `test-overrides`, `test-structs`, `test-frames`, `test-isolates`, `test-modules`, `test-type-errors`, `test-closed` and `test-typed` |
| `make test-libs` | `test-buffer`, `test-bytes`, `test-layout`, `test-hyperloglog`, `test-json`, `test-io`, `test-net-udp`, `test-net-tcp`, `test-net-interface`, `test-net-clients`, `test-net-ipv6`, `test-net-multicast`, `test-fs`, `test-process`, `test-tree-sitter`, `test-http`, `test-datalog`, `test-curl`, `test-namespaces`, `test-parallel`, `test-shen-git`, `test-fault-proxy`, `test-bignum`, `test-smt`, `test-prop`, `test-egraph`, `test-regex`, `test-codec` and `test-markdown` |
| `make test` | The launcher JIT, opcode and KLambda checks |
| `make test-jit`, `make test-ops` | Exercise calls, loops, handlers and opcode cases through the launcher |
| `make test-kl` | Run the KLambda cases through the launcher. Only the C harness tests saving without a running executable. The CLI tests cover saving from a launcher. |
| `make test-frames` | What suspended calls keep alive: deep recursion in a small heap, handlers, branches, closures and isolates, and the same with a collection at every allocation |
| `make test-isolates` | Isolates: what one starts with, spawning, channels, monitors, kill, sharing, what crosses, types and namespace clients, and the same with a collection at every allocation in `make test-isolates-stress` |
| `make test-type-errors` | [Type error locations](type-errors.md): 50 failures at their places, the message left as it is, and the hook set only while a checked file loads; what the REPL and the launcher print is in `tests/cli.sh` |
| `make test-modules` | Modules: names, the path, requirements in order and loaded once, type checking per source, features, sources that raise, refused descriptors and typed modules; `-m` and `build` are in `tests/cli.sh`, which `make test-kernel` runs |
| `make test-closed` | Closed executables: that they run as the sealed ones of the same modules, and with a collection at every allocation in `make test-kernel-stress`, and what is refused |
| `make test-typed` | Typed programs: `numbers`, `floats`, `word` and `words`, and typed definitions compiled with their types, values in registers among them, generated ones compared with their untyped compilation |
| `make test-bignum` | Bignums, also against Python's where there is Python 3, with typing, an image, isolates and a closed program; needs GMP's library, and skips what does without it |
| `make test-smt` | `smt` and `refine`: formulas against every value of a box, proofs tried where they do not hold, generated functions whose conditions are tested as they run, refused programs, and typed and closed programs; `make test-smt-z3` compares formulas with Z3, if it is there |
| `make test-prop` | `prop` and `prop/smt`: generators, edge-value biasing, choice-stream shrinking, SMT seeding, typed clients and library oracles (`json`, `buffer`, `word`, `bytes`, `hyperloglog`, `git/diff`) |
| `make test-egraph` | `egraph` and `egraph/smt`: congruence closure, saturation, analyses, extraction, SMT rule verification, typed clients and property cross-tests |
| `make test-regex` | `regex`: RE2-style strings, SRE S-expressions, typed constructors, bounded immutable DFA with SIMD prefiltering, PikeVM fallback/captures, ReDoS timing, isolates and differential property tests |
| `make test-codec` | `codec`: each kind of field read, refused and written, untyped, typed and under `refine`, the executable's own image header, typed loops that `refine` proves and ones it refuses, and properties over generated records and mangled bytes |
| `make test-markdown` | `markdown`: experimental Markdown subset rendering, headings, code blocks, tables, links and escaping (`make test-guide-native` compares the native guide renderer against pandoc) |
| `make test-parallel` | `parallel.map` over isolates: order, balance, errors, what crosses and shared arguments |
| `make test-kernel` | The kernel's test suite, the extension tests, the contract examples and `tests/cli.sh` |
| `make test-stlib` | The executable with the standard library |
| `make test-thorn` | THORN, from the kernel, with no time limit: its inference counts and what goes unproved, as on Shen/Scheme |
| `make test-native` | Native code written by hand: what runs, and what must be refused |
| `make test-structs` | Managed records, mutation, labelled evaluation order, namespace aliases, declaration validation and saved images in both executables |
| `make test-namespaces` | Library exports, aliases, imports, types and scoped DSL vocabulary in the base and stlib executables, and in their saved images |
| `make test-json` | JSON syntax/encoding, Unicode, exact numbers, builders, typing and images/GC |
| `make test-buffer` | Buffer/cursor bounds, copying, foreign lifetime, typed clients, format examples, grammars, typed grammars, grammars in isolates and images/GC |
| `make test-bytes` | Each byte scan and conversion against a loop in Shen, over random ranges and every byte, from typed code and in another isolate |
| `make test-layout` | Binary layouts: generated accessors against raw bytes, ranges, offsets, namespaces and inlining |
| `make test-hyperloglog` | HyperLogLog++ hashes, sparse and dense estimates, merges, every way keys go in against the others, and allocation stress |
| `make test-io` | Bounded chunk I/O, binary files and framing, socket endpoints/echo, native lifetimes, typed results and images/GC |
| `make test-net-udp` | In-memory IPv4/UDP echo, independent wire fixtures, queue and clock behavior, and allocation stress |
| `make test-net-tcp` | In-memory TCP echo, sliding-window recovery, stream backpressure, shutdown, and allocation stress |
| `make test-net-interface` | Shared IPv4 dispatch, UDP overflow, receive retry, and ICMP wire fixtures |
| `make test-net-clients` | DHCP lease lifecycle and DNS response handling |
| `make test-net-ipv6` | IPv6 extension headers and bounded reassembly, UDP checksums, ICMPv6, TCP path MTU, and SLAAC |
| `make test-net-multicast` | IGMP and MLD membership capacity, report deadlines, legacy querier compatibility, and bounded source filters |
| `make test-net-tun test-net-tap` | Linux IPv4 and IPv6 TCP, UDP, and ping over both devices with direct heap allocation checks. Both exercise multicast UDP with IGMP and MLD. TAP also exercises DHCP, DNS, and SLAAC. |
| `make test-http` | Request/response framing, streaming, persistent connections, shutdown, SQLite example, typing and images/GC |
| `make test-datalog` | Datalog answers/errors/generated programs against its plain evaluator, also in isolates, in parts and with joins shared out; Shen/KL dependency analysis and source-fact matching/reach/impact with independent graph oracles |
| `make test-datalog-swipl` | The same generated programs against SWI-Prolog's tabling, if `swipl` is there |
| `make test-ffi` | C functions called from Shen and C written for Shen, against `tests/ffi_lib.c`, memory outside the heap, and the SQLite and socket libraries |
| `make test-curl` | Optional libcurl adapter, independent loopback HTTP/TLS fixtures, downloader, typing and images/GC; needs libcurl development headers, Python 3 and `openssl` |
| `make test-fs` | Filesystem metadata, paths, bounded traversal, replacement, cleanup, typing, images/GC and the copy application; needs a C compiler and Python 3 |
| `make test-shen-git` | The Git library through a typed client, and the `shen-git` client's repositories, patches, packs, modes and outcomes against Git; needs a C compiler, zlib's headers, Git 2.29 or newer and Python 3.8 or newer |
| `make test-fault-proxy` | The `fault-proxy` example's faults, scenarios, logs, control port and stopping, against independent Python clients and upstreams; needs Python 3, and skips on a static build |
| `make test-process` | Child lifecycle, argv/environment/cwd, bounded communication, pipelines, inheritance, typing, images/GC and streaming memory; needs a C compiler and Python 3 |
| `make test-tree-sitter` | Tree/query snapshots, independent C/coordinate oracles, types, images/GC and bounded source facts; needs a C compiler, Python 3 and `make deps-tree-sitter` on shared-capable builds |
| `make test-overrides` | Each kernel function that Shen/JIT replaces beside the kernel's own definition, over generated values, as compiled and through primitive helpers |
| `make check-lowerer` | Checks the stage 0 output against the lowerer's invariants |
| `make check-generated` | Compares the generated files with `generated.sha256`. `make update-generated` rewrites it after a change to the lowerer, the port or the lowered test programs |
| `make check-docs` | Checks documentation links, heading anchors, guide page registration and module coverage |
| `make test-kl-stress`, `make test-kernel-stress` | The same with frequent collections |
| `make test-lib-stress` | The libraries' saved images reloaded with a collection at every allocation, which their own suites leave out |
| `make test-legacy-shen0` | Compare Shen/0 layouts, images and launcher behaviour with the C reference in a checkout |
| `make test-legacy` | C runtime, JIT, stressed opcode and KLambda tests, including self-lowering |
| `make bench-legacy` | Compare the production launcher to C with the Shen/Scheme benchmark sources in `BENCH_DIR` |
| `make test-san` | Reference runtime and adapter sanitizer checks in a checkout |
| `make test-x86` | Reference tests under Rosetta in a checkout |
| `make test-differential` | Compare compiled primitives and forced helpers, also against C when the reference is present |
| `make fuzz-native` | Mutated code objects, run if the checker accepts them |
| `make test-ctrlc-windows` | A real Ctrl-C to the REPL on Windows, through a console |
| `make test-linux` | Every suite on Linux arm64 and x86-64, in Docker, from a source tarball. Needs pandoc, as `make dist` does |
| `make deps` | Fetches the kernel, the Shen/JIT bootstrap and shen-compose |
| `make bench` | The kernel's benchmarks, Shen/Scheme's realistic ones and a few for bytes and vectors, under Shen/JIT and Shen/Scheme, compared. `make bench SEAL=1` runs Shen/JIT sealed |
| `make bench-numeric` | Numeric programs and a path tracer, in C and in Shen with raw registers, and the same as typed programs, the numeric ones with boxed floats too |
| `make bench-independent` | Workloads never used for tuning (the kernel's test suite, installing the standard library, a prover), to check that gains are not fitted to the benchmarks |
| `make bench-operations REFERENCE=/path/to/old/shen-jit` | Single operations in ns, against another build: calls to C, isolates, inline operations, primitives and typed loops |
| `make clean` | Removes what `make` builds in `build/`, keeping the generated files |
| `make guide` | Renders this guide and its documents' pages to `build/guide/`, with [pandoc](https://pandoc.org) |
| `make dist` | Writes a source tarball, `build/shen-jit-VERSION.tar.gz`, with this guide rendered, once the generated files match |

## Compare two release builds

On macOS or Linux, run the following from a checkout with Python 3.8 or later, a C
compiler and the kernel from `make deps`. Give the baseline first and keep each executable
with its own installed libraries. For example, compare an unpacked release
with the result of `make release` on the same machine.

```sh
python3 tests/bench/releases.py /path/to/old/shen-jit build/shen-jit
python3 tests/bench/releases.py --rounds 13 --json /path/to/old/shen-jit build/shen-jit > comparison.json
```

The command runs only on request. Each workload gets one checked warm-up pair
and seven timed pairs by default, alternating which binary goes first. Use
`--kernel DIR` to select the kernel sources. The tool clears `SHEN_JIT_*`
settings for the comparison. Run on an idle machine.

The table gives median wall time, process CPU time and peak resident memory
for startup, the kernel and extension tests, four THORN problems, loading
Datalog, HTTP and Git, and building and running the closed numeric benchmark.
It also gives both executables' sizes and those of the programs they build.
The tool checks the test and prover output and requires all five numeric
results to agree across runs. Each binary builds its own standard library
executable for THORN. All builds go in a temporary directory.

`--json` includes binary hashes, individual samples and medians. Each workload
lists the baseline first. Wall and CPU times are in milliseconds and peak RSS
is in MiB. Each run is started and measured by `tests/bench/rusage.c`, which
the tool builds with `cc`, or `$CC`, into `build/bench/` on first use: a child
on Linux starts from the peak of the process that forks it, and Python's is
larger than some of the peaks measured. On Linux the report gives the peak for
`/bin/true` as `launcher_rss_mib`, where every peak starts. Treat similar peaks
as upper bounds. Do not subtract this value from the measurements.

## Measure the performance history

The [Performance history](performance-history.md) page is written from the data in
`perf-history/`, which only these commands change. They run only on request, and need
Python 3.8 or later, and on macOS and Linux a C compiler, as the comparison above. They
take each release's archive from GitHub, with `gh` if it is installed, as it can also
read a draft, and check it against the release's `SHA256SUMS`.
Archives are kept in `build/history-cache/vVERSION/`. One already there is not fetched
again, so a draft's archives can be copied there by hand.

```sh
make perf-history-sizes
make perf-history MACHINE="Apple M3 Max"
```

`make perf-history-sizes` records the size of each release's archives and executables on
every platform, from the archives alone, in `perf-history/sizes.json`. It keeps the
releases it does not name.

`make perf-history` measures the releases on this machine, on macOS, Linux or Windows. It
runs the tests of the kernel in `KERNEL_DIR`, by default the one from `make deps`. The
series on record ran those of kernel 43.7 and take only runs with that one, so give its
folder to add to them. It writes a run as a file for each release it adds,
`perf-history/runs/MACHINE-PLATFORM/SERIES/VERSION.json`, which is never rewritten. `MACHINE` names
the machine on the page, which is public: give its model, not its host name.

The machine's first run measures every release together and starts its series. A later run
measures only the releases the series lacks, such as a new one, beside its newest and
oldest on record. The page scales the new releases' timings by how that run measured the
newest against its record. The run is kept only if the oldest then matches its record,
within 5% or twice the noise, the smallest memory sample of each matches its record's as
closely, as memory's noise only adds pages, and both collect as often and compile as many code objects. If not, the machine no
longer measures as it did, after an update of its system for example: the run is left in
`build/history-cache`, and `make perf-history FULL=1` measures every release again,
starting another series in a folder of its own, which the page shows instead. A change to the workloads, the
kernel whose tests they run or how `tests/bench/history.py` measures also needs `FULL=1`.

The workloads are those of
`tests/bench/releases.py`. Each round runs each release once, each round starting from
another, after a checked warm-up round. The newest release runs again as if it were another
release: how far its two medians differ is the run's noise, which the page gives. A
workload that a release cannot run is recorded as unavailable. Each release also runs every
workload once more with `SHEN_JIT_STATS=1`, for its collections, peak heap and native code,
which do not depend on the machine's speed. On Windows, memory is the peak working set,
which is not comparable with the other systems' peak resident set, and Defender's scans
slow down new executables: exclude `build/history-cache` and the temporary directory from
them.

`HISTORY_VERSIONS` lists the releases to time, from 0.9, the first with modules on the kernel the
workloads' tests come from. `HISTORY_SIZE_VERSIONS` lists those to size, from 0.1.
`HISTORY_ROUNDS` is the timed runs, 7 by default. On a machine that is on record, only the
releases it lacks are timed, so each release adds a run of three.
Run on an idle machine, and commit only the data. `make guide` first writes the sections and
charts the page shows into `build/perf-history/`, as `make perf-history-page` does, and
`make check-docs` fails if the data does not render. The page is written by hand, and names
each section in a fenced block marked `include`, which both guide renderers read in its
place; a section names its charts in fenced blocks marked `chart`, which they put in the
page as they are, so the page works offline and without loading anything. Each machine's
chart file holds its runs as JSON beside static charts, which `site/perf-history.js`
replaces with a view to explore them.
`perf-history/README.md` describes the data for anyone who wants to process it.

## Test a source tarball

To run the test suites from a source tarball, point `KERNEL_DIR` at a directory with the kernel's `tests` and
`extensions`, and its `klambda` for `make test-overrides`:

```sh
make deps-seed
make stlib
make deps-tree-sitter
make KERNEL_DIR=/path/to/kernel KERNEL_KL=/path/to/kernel/klambda test-core test-libs
```

CI uses two make jobs for each of `test-smt`, `test-tree-sitter` and `test-datalog`.
To run one the same way locally, use `make -j2 test-smt`, for example. Without `-j`,
make runs the groups in order. The fault proxy suite runs two Python processes
so each can stop its own proxies after every case.

Documentation-only changes run the guide checks, including a browser check for overflowing tables.
Code changes run the platform suites and differential tests. CI checks each binary archive before
the longer suites and lists the time for each suite in the job summary. GC stress runs on Linux
x86-64 for code changes and on all six platforms nightly, on manual runs and for release tags.

On Windows, `tests/cli.sh` leaves out the tests that
send a signal, which `make test-ctrlc-windows` covers, or use the profiler. Nightly, manual and
release runs check the C reference and the curl, filesystem, process and Tree-sitter adapters
with ASan and UBSan on Linux and macOS. Both checks must pass before CI drafts a release.

[AGENTS.md](https://github.com/tizoc/shen-jit/blob/main/AGENTS.md) has more on working on it.
