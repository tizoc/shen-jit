# Shen/0

Shen/0 is a statically checked systems programming profile of Shen.
The compiler runs in hosted Shen. The native programs it writes can
run without an interpreter, collector or managed runtime. The
[Shen/0 runtime](../../src/runtime/README.md) is one such program.
It implements its own collector and JIT to run ordinary Shen.

Use `.shen0` for guest programs, `.shen` for hosted drivers and macro
libraries, and `.program` for source composition manifests.
See the [language specification](spec.md) for the supported forms and
safety rules and [compiler internals](internals.md) for a walk through
the generated code.

## Compile a program

Build Shen/JIT with `make`. The [lines](examples/lines/lines.shen0) example
counts the lines of standard input. From the repository root, run

```sh
build/shen-jit script tools/shen0/compile.shen --program linux-arm64 tools/shen0/examples/lines/lines-linux.program /tmp/lines
build/shen-jit script tools/shen0/analyze.shen --program linux-arm64 tools/shen0/examples/lines/lines-linux.program
```

Each platform has its own manifest beside it. The other targets are
`linux-x86-64`, `macos-arm64` and `windows-x86-64`.
`tools/shen0/macos.shen` takes the same flags and leaves out the target.

Add `--diagnose-traps` before the target for [source locations on failed
checks](spec.md). Use it for debugging, since it adds code and source paths.

The compiler does not make its output executable. Run `chmod +x` on it
and, on macOS, sign it with `codesign --sign - FILE`. The start of
[compiler internals](internals.md) has a script that does this for the
current host. The test suite does it for its own programs.

For Windows x64, cross-compile the same program from the repository root.

```sh
build/shen-jit script tools/shen0/compile.shen --program windows-x86-64 tools/shen0/examples/lines/lines-windows.program lines.exe
python3 -B tests/shen0/pe.py --emit argv.exe
```

Run `python tests/shen0/pe.py --run argv.exe` on Windows to check
argument quoting, empty strings and UTF-8 conversion. The fixture
also checks the section permissions and import tables.

## Build a shared library

Save the following as `answer.shen0`.

```shen
(c-export "answer" add)
(define add {usize --> usize --> usize}
  A B -> (+ A B))
```

From the repository root, run

```sh
build/shen-jit script tools/shen0/shared.shen linux-x86-64 answer.shen0 libanswer.so
```

Declare `uintptr_t answer(uintptr_t, uintptr_t);` in a C consumer.
The same driver writes libraries for `linux-arm64`, `windows-x86-64`
and `macos-arm64`. On macOS sign the dylib before loading it, for
example with `codesign -s - libanswer.dylib` for local testing.
A trap ends the whole host process, so a sum that overflows here stops
the C program. The guide shows [an `add` that handles overflow
itself](../../docs/shen0.md#shared-libraries).
See [shared libraries](spec.md#shared-libraries) for the ABI and
[the native consumer](../../tests/shen0/shared.c) for both linking modes.

## Names and source files

| Host namespace | Responsibility |
| --- | --- |
| `shen0` | Input, type and ownership checks, services, output state and the Linux and Windows driver |
| `shen0.expansion` | Explicit [hosted macro expansion](compiler/macros.shen) |
| `shen0.inline` | Leaf summaries, whole-body expansion and call-site substitution |
| `shen0.lower` | Expression emission, stack slots, calls and patches |
| `shen0.allocate` | Scalar intervals, stack offsets and instruction replay |
| `shen0.instructions` | Shared instruction names, grouped by operation in [code.shen](compiler/code.shen) |
| `shen0.machine` | Instruction selection, encoders and binary layouts |
| `shen0.mac` | Mac services, entry convention, imports and image assembly |
| `shen0.flow` | [Datalog analysis](compiler/analysis.shen) of reachability and effects |
| `shen0.proof` | [SMT proofs](compiler/proofs.shen) for optional bounds and overflow check removal |
| `shen0.runtime` | [Driver](runtime.shen) for the Shen/0 runtime and closed runner, which `make` runs |
| `shen0.runtime-input` | [Declarations](compiler/runtime-input.shen) derived from the runtime's build ID |

The ELF, PE and Mach-O writers use `prepare-image` to collect layout and function
summaries before rewriting any bodies. Each image has its own `code`
struct. The two instruction selectors and the lowerer read the same
instruction names with `(external shen0.instructions)`. Each writer
checks literal size against the remaining code buffer. They compute
their own file offsets and write their own headers before calling
[`fill-image`](compiler/elf.shen) to initialize writable data, patch
references and copy the finished code.

Register a portable guest service in [`portable-services`](compiler/linux.shen).
File services parameterize their platform's scope dependency. Linux
and Windows validate explicit requests in caller order.
[macOS](compiler/mac-front.shen) selects public roots in table order and
translates the shared I/O names.
The common dependency walk orders files only after that selection.
Keep authorization and worker isolation ahead of pruning.
See [the contract](spec.md#raw-linux-services) of the unsafe `raw-linux`
and `raw-workers` services before requesting them.

The [module manifest](compiler.shenmod) gives the common load order.
Namespace headers list imports and exports. The `externals` lists keep
source and instruction symbols literal. For example, `pre.get` is a
Shen/0 storage operation.

[lib/](lib/) contains the services supplied to Shen/0 programs.
Related services share files and use ordinary Shen/0 namespaces.
The platform header selects services and their dependencies. Each
namespace declares its exports and imports. For example, `sys.buffer`
imports the arena operations it needs and programs call `buffer.new`
through the existing service interface. Private `sys.*` names remain
reserved. Sharing a file grants no extra permissions.

The compiler checks every selected definition before dropping unused
functions. Pass `--keep-unused` to keep those of the application, and
`--strip` to leave function names out of the executable.

Eight files also run on the host, including [branch.shen0](lib/branch.shen0).
Shen/JIT loads their definitions in `shen0.machine`. For a service
requested by a guest, `from-reader` takes the same definitions and
their source locations from inside that wrapper. Only compiler-selected
library files receive this treatment.
The compiler and the native runtime share the ARM branch displacement
fields and x86 conditional branch prefix defined there.

### Guest function namespaces

Use a namespace to keep a helper local and expose a qualified name to
other parts of a program.

```shen
(namespace counter (export next)
  (define bump {i32 --> i32} N -> (+ N 1))
  (define next {i32 --> i32} N -> (bump N)))

(namespace app (import counter)
  (define main {i32 --> i32} N -> (counter.next N)))
```

- Put `(export Name ...)` and `(import Namespace ...)` before the
  definitions. Inside `counter`, both `bump` and `counter.bump` refer to
  the same private helper. A caller in another namespace must import
  `counter` and use an exported name such as `counter.next`. Flat source
  can use exported names directly.
- To call `next` locally, write `(import (counter next))`. Select an enum,
  record or layout to bring in its family of names. For example, with
  `(import (storage state))`, use `(handle state)`, `(state.capacity VM)`
  and `#state.capacity`. Other exports still need their qualifier.
- A namespace with only header clauses, such as `(namespace counter
  (export next))`, covers subsequent forms up to the next namespace
  or file boundary. Blocks with the same name share definitions and
  exports. Imports apply only in their declaring block. Source selection
  still determines which files participate. Imports can be mutual.
- The compiler prefixes local names, including dotted names. Inside
  `counter`, `(constant minimum 0)` gives `#minimum` and an export of
  `minimum` makes `#counter.minimum` available to clients. Export an
  enum, record or layout by name to expose its members. The entry point
  `main` and static storage declarations remain program-wide.
- See [storage.shen0](../../src/runtime/core/storage.shen0) for the
  VM header and [heap.shen0](../../src/runtime/core/heap.shen0) for a
  client. A parameter of type `(handle storage.state)` lets the checker
  reject a different record at the call site. The field getter
  `(storage.state.capacity VM)` lowers to a word load. Its address is
  `(storage.state.capacity-address VM)` and its word index is
  `#storage.state.capacity`.
- [Resolution](compiler/modules.shen) checks calls and callback references
  before typechecking. Export controls source visibility. The compiler
  still uses the resolved call graph to select private register entries,
  inline helpers and prune dead code. Exporting a name alone does not
  publish its address or force it into the executable.

### Explicit host macros

A guest file can select exported functions from a trusted hosted Shen
namespace. For example, the [runtime's declaration](../../src/runtime/launcher.shen0)
includes

```shen
(host-macros "src/runtime/syntax.shen"
  (when on-true) (unless on-false))
```

In a discarded position, `(unless Done (flush VM))` then expands to
`(if Done 0 (flush VM))`. A declaration applies across the selected
build. [The expander](compiler/macros.shen) ignores ambient REPL macros.
Its output goes through normal namespace resolution and checking.
See [the contract](spec.md#explicit-host-macros) for determinism,
diagnostics and declaration generation.

## Try a larger program

Analyze [specialize](examples/specialize.shen0) and look for `dec` in
the key for `repeat`. [special.shen](compiler/special.shen) specializes
the callback. For a complete application, use `--program` with the
[Linux](examples/copy/copy-linux.program) or
[Mac](examples/copy/copy-macos.program) manifest. Follow
[copy.run](examples/copy/copy.shen0) from the bottom up. Track Source
through `(output Source)` and `(transfer Source)`, then Destination
through `(send Destination)`. The file scopes retain responsibility for
closing the descriptors on success and failure.

[crc.shen0](examples/crc/crc.shen0) prints the CRC-32 of a file. It
builds its digits with `into` and passes errors on with `let-ok`.
[wav.shen0](examples/wav/wav.shen0) lists the chunks of a WAV file and
describes its sound. Contracts on its helpers make the compiler refuse
a call that could divide by zero or read a field of the wrong width,
and an arena holds both the file and a record that indexes it. Each has
manifests for Linux and macOS, like copy.

## Validation

Run `make test-shen0` from the repository root on dynamic Linux or macOS
with Python 3 and a C compiler. It builds examples in isolation, checks
rejected programs and executable formats, and exercises native code,
FFI and runtime services. Linux also checks the static syscall wrappers.

In a checkout with `legacy/`, `make test-legacy-shen0` compares layouts,
images and launcher behaviour with C. See [runtime validation](../../src/runtime/README.md)
for the executable and bootstrap tests.
