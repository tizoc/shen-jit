# Calling C

There are two ways to call C from Shen/JIT, kept apart:

- **Plain C,** any existing library, is declared in Shen with `define-foreign`, and needs no compiler.
- **C written for Shen** takes and returns Shen values and can call Shen, with [`include/shen.h`](../include/shen.h), and is
  declared with `define-foreign-procedure`.

Both are in `lib/ffi.shen`, which stays out of the image and has to be loaded before the code that uses it, under `(tc -)`:

```sh
shen-jit eval -m ffi -l program.shen
```

`lib/sqlite.shen`, `lib/socket.shen` and `lib/bignum.shen` are written over it in Shen alone, and show what it covers. **None of this is stable until 1.0:**
it may change before then. `SHEN_API_VERSION` numbers the layout of the table of functions that the C API calls
through: a function renamed in its slot, as `shen_make_real` became `shen_make_float`, keeps the layout and its
number, and adapters built before still work. An adapter that writes `SHEN_ADAPTER` is refused where it was built
against another (see [C written for Shen](#c-written-for-shen)).

## Plain C

```shen
(shen-jit.library libm ["libm.so.6" "libm.dylib" "ucrtbase.dll"])
(define-foreign c-cos libm "cos" (double) --> double)

(c-cos 0)    \\ 1.0
```

A library is named once, by a symbol, with the file names to try in order. `[]` means the executable and what it links, which on Windows
reaches nothing, as the executable exports no symbols. The library is opened at the first call of one of its functions. When no
name opens as written, from the current directory or the system's search, each that is not absolute is tried again from
the executable's directory, so a built program finds a library shipped beside it, or in its `lib/`, wherever it runs. A definition's C name and types are expressions, which lets one definition suit each system:
`lib/socket.shen` has `(socket.type)`, which is `int64` on Windows and `int32` elsewhere.

| Type | As an argument | As a result |
| --- | --- | --- |
| `int64` | a fixnum | raises if it does not fit 62 bits |
| `int32`, `uint32` | a fixnum in range | the low 32 bits, sign- or zero-extended |
| `double` | a float or a fixnum | a new float |
| `string` | copied to a NUL-terminated buffer for the call; a NUL inside raises | copied into a new string; NULL is `[]` |
| `pointer` | a pointer of any kind, or `[]` for NULL | a pointer of kind `pointer`; NULL is `[]` |
| `bytes` | the address of a byte buffer, for the call; C must not write into a shared one (`isolate.share`) | not allowed |
| `bool` | `true` or `false`, as 1 or 0 | the **low byte** alone, all a C `bool` defines |
| `void` | not allowed | `[]` |

A function returning C's `int` leaves the upper half of the result register undefined, so it must be declared `int32`. There is deliberately no
type called `int` or `long`, since `long` is 32 bits on Windows and 64 elsewhere.

**Flags** follow the result:

- **`blocking`** marks a call that may wait. It changes nothing now: nothing else uses an isolate's heap while it waits, so its
  arguments are passed as for any call.
- **`(varargs N)`** marks a variadic function with N fixed arguments, from 1 to 3, all integers. It is needed: Apple's arm64 passes variable arguments
  differently from fixed ones. `fcntl` is one.

**Limits:** at most 6 arguments that are not doubles, and at most 8 that are. No structs by value, and no `float`. A wrapper in C costs a few lines.

A system function cannot be redefined this way, and a library must be named with `shen-jit.library` before it is used.

**Finding functions:** at the first call, so a saved program finds them again in its own process. A function that cannot be found raises
`foreign: cannot find cos in libm`, and a static Linux build raises `foreign: this static build cannot load libraries`.
The names given for one library can total 2,048 bytes, counting one more for each. A longer list raises the first error, even if one of its files exists.

**Errors:** `(shen-jit.errno)` is what the last call declared with `define-foreign` on this thread left in `errno`, or on Windows in `GetLastError`, which is also
`WSAGetLastError`, and there `(shen-jit.c-errno)` is the C library's. Both are saved straight after the call.

**At the end of the process**, the functions that a library registered with `atexit` run, and its destructors, also after
`(shen-jit.exit N)`. A program that has started isolates skips them there, as another isolate may be blocked on input,
and so does one that ends while isolates still run.

**Functions of doubles:** one of one to three `double`s giving a `double`, neither `blocking` nor variadic, as most
of libm is, is called by a [typed program](modules.md#typed-programs) with its arguments and result in the machine's
floating-point registers, where the program keeps its floats: a direct call, with no conversion and no allocation.
Such a call does not save `errno` for `shen-jit.errno`, and the function must not call back into Shen, as through a
`shen_vm` kept from another call, since the program's frame is not published to it.

### Pointers

A pointer's kind is a symbol used when reading the pointer and printing messages.

| Function | What it does |
| --- | --- |
| `(shen-jit.pointer? X)` | Whether X is a pointer |
| `(shen-jit.pointer-kind P)`, `(shen-jit.pointer-address P)` | Its kind, and its address as a fixnum |
| `(shen-jit.bytes->pointer B I Kind)` | The pointer at offset I in a buffer, for out-parameters; `[]` if NULL |
| `(shen-jit.pointer->string P)` | Copies the NUL-terminated string it points to |
| `(shen-jit.pointer->bytes P I N)` | Copies N bytes from offset I. Unchecked by nature |
| `(shen-jit.pointer-kill P)` | For a library, once C has freed what P points to: P then raises when given to C or read |
| `(shen-jit.pointer-sized P N)` | A new pointer to the same address and of the same kind, whose N bytes can be read and written in place, and which keeps P alive |
| `(shen-jit.pointer! B I P)` | Stores a pointer's address at offset I, or NULL for `[]`, and returns B |
| `(shen-jit.pointer-read-only P)` | A new pointer to the same memory, which keeps P alive, and raises when stored to, as any copy of it does |
| `(shen-jit.pointer-guard P V)` | A new pointer like P, with the same length, whose V is handed back once nothing reaches it: see below |
| `(shen-jit.pointer-owner P)` | The pointer that P was sized or made read only from, the V it was guarded with, or `[]` |
| `(shen-jit.pointers-dead)` | The values of the guarded pointers that have died since it was last called, as a list |
| `(shen-jit.collect)` | Collects now |
| `(shen-jit.trim-heap)` | Collects now and asks the OS to reclaim unused heap and guest stack pages in this isolate |

`=` compares kind, address and whether it is read only, and a pointer prints as `#<pointer sqlite3 0x...>`. One saved in an image loads dead.

**Memory outside the heap** is a pointer with a length. Pointers come from C with none, which refuses any read. `shen-jit.pointer-sized` states one, and then
what works on a byte buffer works on the pointer, checked against that length: `shen-jit.u8` to `u32`, `s32`, `s64`, `f32`, `f64`, their stores, `bytes-length`,
`copy-bytes`, `bytes->string`, `bytes->pointer` and `pointer!` ([bytecode.md](bytecode.md), "Byte buffers and bit operations").

```shen
\\ struct point { double x, y; int32_t id; };   /* 24 bytes */
(define-foreign make-points mine "make_points" (int32) --> pointer)
(define-foreign free-points mine "free_points" (pointer) --> void)

(let P (make-points 1000)
     M (shen-jit.pointer-sized P 24000)
  (do (shen-jit.f64! M 72 1.5)                                     \\ x of point 3
      (output "~A ~A~%" (shen-jit.f64 M 72) (shen-jit.s32 M 88))   \\ and its id
      (shen-jit.pointer-kill M)
      (free-points P)))
```

- **It stays where it is,** so C may keep the address, and a `blocking` call passes it as a `pointer` with no copy. The collector neither copies nor scans it.
- **The length is trusted.** It is the one thing not checked, and a wrong one, or memory C has freed, can crash. Kill a pointer once its memory is gone: address and length become
  0, so the ordinary bounds check refuses it.
- **Each sized pointer stands alone.** Killing one kills no other, nor the pointer it came from. It does keep that pointer reachable, which matters if that one is guarded.
- **Nothing frees it for you.** `lib/memory.shen` has `(memory.alloc N)`, which gives N zero bytes, and `(memory.free M)`, over `calloc` and `free`. A saved image holds such a pointer dead, and the
  memory itself is not saved: a byte buffer is what lasts in an image.

`lib/mmap.shen` maps files the same way, on each system: `(mmap.read Path)`, `(mmap.read-write Path)`, `(mmap.create Path N)` and `(mmap.close M)`, over `mmap` and `lseek`, or `CreateFileMappingA` and
`MapViewOfFile`. `mmap.create` takes a positive integer size, and refuses anything else before it touches the file; `mmap.close`
raises if the system cannot unmap, and the pointer then stays as it was. What `mmap.read` gives is read only, so a store raises instead of ending the process; an access past the end of a file that something has since made shorter does end it, as no check can catch that. C can still write through a read-only pointer given to it, which ends the process too.

**Guarded pointers** let Shen release such memory once nothing uses it. `(shen-jit.pointer-guard P V)` makes a copy of P, the guarded pointer, and holds V strongly. Once nothing else reaches the guarded pointer, a
collection puts V on the list that `(shen-jit.pointers-dead)` gives, and Shen does the rest: nothing runs during a collection, and whatever releases the memory can be any Shen function.
`lib/handle.shen` does it in Shen alone, as `(handle.wrap M Release)`, `(handle.close H)` and `(handle.sweep)`, and counts what handles hold to bring a collection, since memory outside the heap brings none by itself.

- **V must not refer to the guarded pointer,** or it stays reached. V may refer to another guarded pointer, which then outlives this one, so what uses another is released first.
- **As an isolate ends,** its guarded pointers die with it: `(shen-jit.at-guards-dead F)` registers `F`, a function of no arguments, which the isolate then calls each time a collection has put values on the list, in rounds, as collections order them. What its globals still hold is not released, as at a program's end. `lib/handle.shen` registers `handle.sweep` so.
- **It says nothing of when.** It needs a collection to be seen at all, and a frame can hold, in a slot it has not written yet, what an earlier frame left there, so a pointer may outlast its last use.
- **A call keeps its arguments.** A guarded pointer given to C stays reached until the call returns, even a `blocking` one. C that keeps the address after that must keep the pointer too.
- **A saved image holds it dead,** with no owner and no guard, and its value is never handed back.

**Typed code:** a declaration whose types are all plain Shen types, and whose result cannot be NULL, also emits a `declare`, with `int64`, `int32`,
`uint32` and `double` as `number`, `bool` as `boolean`, and `string` for an argument. Others leave the declaring to the program, under `(tc -)`, since
`declare` does not typecheck under `(tc +)`, and so does `define-foreign-procedure`, which never emits one. A function defined again
loses the type of its earlier definition when the new one does not emit one.

## C written for Shen

Declare a procedure with its arity, up to 8. In C, `args` is an array already rooted.

```shen
(shen-jit.library mine ["./libmine.so" "./libmine.dylib" "mine.dll"])
(define-foreign-procedure on-each mine "on_each" 2 no-lookup)

(on-each [1 2 3] (/. X (output "~A~%" X)))
```

```c
#include "shen.h"

SHEN_ADAPTER

/* Calls args[1] on each element of args[0]; an error in the callback propagates. */
SHEN_EXPORT shen_value on_each(shen_vm *vm, shen_value *args)
{
    shen_value l = args[0];
    shen_root(vm, &l);                     /* args[] is rooted already; l is not */
    while (shen_is_pair(vm, l)) {
        shen_value x = shen_head(vm, l);
        if (shen_call(vm, args[1], 1, &x) == SHEN_ERROR)
            return SHEN_ERROR;
        l = shen_tail(vm, l);
    }
    return SHEN_TRUE;
}
```

```sh
cc -shared -fPIC -I include -o libmine.so mine.c
```

The optional `no-lookup` tells a [closed build](modules.md#closed-builds) that the procedure
and the code it calls need no Shen functions or globals by name. The example calls a closure
passed as an argument, so the builder can follow it. The declaration applies only to this
binding. It leaves the C calling convention and the adapter files unchanged.

The builder trusts this promise. Leave it off if the adapter uses `shen_function` or
`shen_global` to find names at run time. Otherwise a closed executable may omit a name that
the adapter needs. Without the promise, the builder requires an explicit `--keep` for the
procedure. Also keep each Shen function it looks up.

It links against nothing: `shen_vm` is a pointer to a table of functions, which the wrappers in `shen.h` call through. `shen.h` opens with the rules and lists every function.
`SHEN_ADAPTER`, written once outside any function, exports the `SHEN_API_VERSION` the library was built against: a
runtime whose table has another raises `foreign: mine was built for Shen C API 1, and this runtime's is 2: build it
again` at the first call into it, where calling through that table would jump anywhere. `SHEN_EXPORT` marks each
function Shen calls, which Windows' toolchains then need, as they export only what is marked.

- **A value is valid until the next call that may allocate,** unless it is in a root. Reads do not allocate, so a loop over a list needs no root.
- **Never nest two allocating calls in one expression:** `shen_cons(vm, shen_cons(vm, a, b), c)` may read `c` before or after the inner call.
- **Errors are values.** `shen_raise` and `shen_raise_value` give `SHEN_ERROR`, for C to return; so does `shen_call` when nothing in the callee caught the error,
  and C returns it, or reads `shen_exception` and goes on. No `longjmp` crosses C, so a library calling back is safe.
- **Roots** — `shen_root(vm, &local)` keeps a local up to date. `shen_unroot(vm, n)` drops the last n locals rooted by this procedure.
  Trying to pop automatic arguments or a caller's roots ends the process. Returning, even with an error, drops any remaining locals.
  `shen_root_new` gives a `shen_root_box` that outlives the call, for a callback's closure, say. Deleting one needs no `shen_vm` and no lock, so it can be done from anywhere.
  It belongs to the isolate that made it: delete it before that isolate ends, and never use it after, not even to delete it.
- **Waiting:** `shen_release` and `shen_acquire` mark where C waits, as `blocking` does for a whole call, and change nothing now. Between them, touch no value.
- **Threads:** a callback must come on the thread that called the library: a thread the runtime did not start cannot call in.
- **Memory:** nothing malloc'd by one side is freed by the other, and no `FILE *` crosses.

**Reads never allocate or raise.** One of the wrong type gives `SHEN_NONE`, or NULL, or as `shen.h` says.
`shen_memory` gives what the byte primitives read, for C to read and never write: a buffer's bytes, a
string's, or the memory of a pointer given a length, as a mapped file is.

| Area | Functions in `include/shen.h` |
| --- | --- |
| Constants | `SHEN_NIL`, `SHEN_FALSE`, `SHEN_TRUE`, `SHEN_ERROR`, `SHEN_NONE`, `SHEN_API_VERSION`, `SHEN_ADAPTER`, `SHEN_EXPORT` |
| Predicates | `shen_is_fixnum`, `shen_is_string`, `shen_is_pair`, `shen_is_vector`, `shen_is_symbol`, `shen_is_float`, `shen_is_bytes`, `shen_is_procedure`, `shen_fits_fixnum` |
| Reading | `shen_fixnum`, `shen_number`, `shen_head`, `shen_tail`, `shen_vector_length`, `shen_vector_ref`, `shen_symbol_name`, `shen_string_bytes`, `shen_string_copy`, `shen_bytes_data`, `shen_memory`, `shen_pointer`, `shen_global`, `shen_function` |
| Making & writing | `shen_make_fixnum`, `shen_make_bool`, `shen_make_float`, `shen_make_string`, `shen_make_bytes`, `shen_cons`, `shen_make_vector`, `shen_intern`, `shen_make_pointer`, `shen_vector_set` |
| Roots | `shen_root`, `shen_unroot`, `shen_root_new`, `shen_root_get`, `shen_root_set`, `shen_root_delete` |
| Calling & errors | `shen_call`, `shen_raise`, `shen_raise_value`, `shen_exception`, `shen_exception_message` |
| Waiting | `shen_release`, `shen_acquire` |

**Mistakes end the process, with a message naming the procedure:** passing `SHEN_NONE` or `SHEN_ERROR` on, returning `SHEN_NONE`, or a value left over
from before a collection, where that can be seen. So test with `SHEN_JIT_GC_STRESS=1`: every allocation then collects, and every read checks its value too, which finds
most of what breaks the first rule. A value that a collection had already kept, and that then lives through an even number more, points back into the heap, as the two spaces take turns, and goes unseen.

A callback from a library that takes userdata needs nothing more. It runs inside the foreign call that started it, so `vm` is still valid:

```c
struct walk { shen_vm *vm; shen_root_box *fn; int failed; };

static int walk_callback(void *data, int i)
{
    struct walk *w = data;
    shen_value x = shen_make_fixnum(i);
    shen_value r = shen_call(w->vm, shen_root_get(w->fn), 1, &x);
    if (r == SHEN_ERROR)
        w->failed = 1;
    return r == SHEN_ERROR;
}
```

## How it works

A foreign function is a `T_FOREIGN` object with a procedure's tag. Its header holds the arity, so the JIT can check the type and argument count in one comparison. The three words after the header are `[entry][desc][address]`. Every foreign function enters through the same native stub, beside
the arity and compile stubs. So no instruction is new and there is no code per signature. `desc` is an absvector that `lib/ffi.shen` builds, of the name, the library, its file names, the C name, the result, the flags, the kind of a
pointer returned, and the argument types.

The stub publishes the window and calls `foreign.foreign` in `src/runtime/ffi/foreign.shen0`.
It jumps to the unwinder on `V_CLEARED` and returns through slot 0 on success.

`foreign.foreign` reads the procedure and the arguments from the window, sharing the cached address check and
first-call lookup with the slow path for calls in float registers. On a static Linux build it refuses library
loading directly. For a plain C function, `convert.call` validates and converts the arguments into a 14-word
per-VM bank (plus zero-terminated string copies in `#space.convert`) and invokes a single native outgoing ABI
bridge generated once per VM (`outgoing.call`):

- **Linux x86-64 and ARM64:** loads up to six integer registers and eight floating-point registers from the bank
  and calls the target address.
- **macOS ARM64:** loads the same registers and, for variadic calls, copies the variable arguments past the fixed
  count onto a 16-byte aligned stack area before calling.
- **Windows x64:** loads the first four slots into both the integer (`rcx`, `rdx`, `r8`, `r9`) and floating-point
  (`xmm0`–`xmm3`) registers by position, and pushes any remaining arguments onto the stack.

C written for Shen is given the address of the VM's `api` slot (`src/runtime/ffi/api.shen0`), whose first word is
the function table, and the runtime finds the VM state by a fixed offset. The extension therefore links against
nothing on any target, without requiring exported symbols from the executable.

`shen_call` enters Shen through `runtime.call` (`src/runtime/core/runtime.shen0`), which pushes a boundary handler
with no catch address. Unwinding stops at that boundary and returns `V_CLEARED` (`SHEN_ERROR`), so an error never
jumps across C frames. The handler is not quiet, so the exception message is built for C to read.

A root box that outlives a call (`shen_root_new`) is four words in the VM's non-moving `#space.boxes` range: its
table pointer, its value, an atomic state word (zero while live, or a deleted-list link once freed) and the VM
pointer (or free-list link). `shen_root_delete` takes no `shen_vm`, finding the table and VM from the box itself
and atomically pushing the box onto the VM's deleted list, which that VM drains before reusing boxes. During a
collection, `heap.boxes` traces only live boxes.

Isolates call foreign functions from several threads at once, so those must be safe to call so. Loading a library
takes a lock around the cache of those loaded.

**A later collector.** C reads through calls, allocates through calls, and writes only through `shen_vector_set` and `shen_root_set`, which is where a write barrier would go, and holds nothing across an allocation except in roots. The header names no tag, header bit or layout but
the fixnum encoding and a few constants. The one assumption left is that the heap does not move while C makes no API call, which `shen_bytes_data`, `shen_string_bytes` and `shen_memory` need and any stop-the-world collector gives.

## Embedding Shen/JIT in a native application

On dynamic Linux, macOS and Windows, run `make shared` to build
`build/libshen-jit.so`, `.dylib` or `.dll` with the standard image inside.
`make install-shared PREFIX=...` installs it under `lib` and installs both
headers under `include`. The ordinary launcher needs no shared library.
`make test-embed` builds and runs [a C consumer](../tests/shen0/runtime/embed.c).

Include [shen_embed.h](../include/shen_embed.h) and link the library, or
resolve its only public entry point `shen_get_api` as a `shen_api_getter`.
Pass `SHEN_EMBED_VERSION`, `sizeof(shen_embed_api)` and the address of a
caller-owned table cast to `uintptr_t`. Check for `SHEN_OK` before use.

1. Call `shen_open(&api, NULL, &rt)` for the default image. For a custom
   configuration, zero a `shen_config`, set `size` to its size in bytes and
   pass its address. An optional compatible image and its byte count, and
   a NUL-terminated module search path (colon-separated, semicolons on
   Windows), are borrowed during open. A nonzero `max_heap_words` limits
   the moving heap in eight-byte words. The runtime reserves three regions of
   that size, rounded to 64 KiB, plus about 66 MiB between them. A failed
   open leaves the output null.

   The default on a 64-bit host with ample address space reserves about
   234 GiB of virtual space, including three 64 GiB heap regions. A
   256 MiB heap limit reduces this to about 43 GiB. Pages become writable
   as needed. The runtime retries with smaller reservations if address
   space is scarce. Allow extra room for native code, large objects,
   shared libraries and the host itself. Leave `flags` zero unless the
   program needs `SHEN_ALLOW_FOREIGN`.
2. Call `shen_enter(&api, rt)`. A null result means entry failed. With the
   returned VM, use `shen_eval(&api, vm, "(+ 40 2)")`, `shen_load(&api, vm,
   path)`, or `shen_function` and `shen_call` from `shen.h`. Input strings
   are borrowed for the call. On `SHEN_ERROR`, inspect `shen_exception` or
   `shen_exception_message` before another call. Guest exit requests and
   attempts to save executables or spawn isolates raise exceptions.
   So `(shen.repl)` returns `SHEN_ERROR` at the end of input, but an exit
   typed in it only shows its error.
3. Follow the rooting rules in `shen.h`. A local value can move at the
   next allocation. `SHEN_JIT_GC_STRESS` applies to an embedded runtime
   too, and a value that is not a count makes `shen_open` return
   `SHEN_INVALID`. Keep a persistent root for values that must survive
   `shen_leave(&api, vm)`. Leaving clears temporary roots and the exception.
   Definitions and globals persist until close.
4. Delete persistent roots, leave, then call `shen_close(&api, rt)`.
   All handles become invalid. Unload only after close and discard the table.

Version 1 supports one open runtime per library. Any thread can own it, but
make every call on the thread that opened it, from `shen_open` to `shen_close`.
Opening records the bounds of that thread's stack, so recursion between C and
Shen raises `stack overflow` before it reaches the end. It keeps 256 KiB in
reserve: on a smaller stack every call raises. Allow at least 1 MiB. On a
fiber the bounds are unknown, so give it as much stack as the process's own
limit, or 8 MiB on Windows. A second open or a close during entry returns
`SHEN_BUSY`. The library uses the host's standard streams and leaves its
signal dispositions in place. While Shen code runs, don't call `fflush(NULL)`
or `exit` from another thread: both reach the files that Shen has open for
output, which `write-byte` writes without a lock, and can leave wrong bytes in
them. Flushing a stream of the host's own is safe. Install the host's signal
handlers with `SA_RESTART`: without it, a signal that arrives while `pr` or
`write-byte` waits, as for room in a pipe, makes it raise an error, and output
is lost. Use trusted code and images. File I/O remains
available, and `SHEN_ALLOW_FOREIGN` in `flags` enables native calls. A C
library named without a directory is looked for where the system looks, then
beside the Shen/JIT library.
This API provides no sandbox. Native misuse of `shen.h`, including passing
`SHEN_ERROR` as a value, remains fatal.

## Delivering a closed Shen library

Use `make closed-library` to expose a fixed set of integer functions without
shipping the compiler or a separate image. For example, from a checkout run

```sh
make closed-library LIBRARY=example \
  SOURCE=tests/shen0/runtime/library.shen \
  EXPORTS=tests/shen0/runtime/library.exports
```

Ship `build/example.h` and `build/libexample.so` (or `.dylib` or `.dll`).
The header works from C and C++. Every public name starts with the library's,
so a process can use several such libraries, each with its own session.
[The consumer](../tests/shen0/runtime/library.c) only needs these two files.
`make test-closed-library` runs it. The source runs once at build time.
Every function named in the export file is a root for the same analysis
as a closed executable. Dynamic calls must be resolvable at build time.

The program can call C, as a closed executable can. If it needs an adapter
of its own, ship that beside the library.

Each form names a public suffix, a Shen function, the argument types and
the result type. For example, `("add" demo.plus (fixnum fixnum) fixnum)`
declares a two-argument function. Use `()` for zero arguments. Suffixes
contain only ASCII letters, digits and underscores, starting with a letter,
and so does `LIBRARY`. `open` and `close` are taken.
The initial interface accepts zero to four signed 62-bit integers, passed
in `int64_t`, and returns one through the final pointer. It checks the
declared arity at build time and the returned value at run time.

```c
#include "example.h"

int main(void)
{
    void *rt;
    int64_t result;
    if (example_open(&rt)) return 1;
    uintptr_t status = example_add(rt, 20, 22, &result);
    if (example_close(rt)) return 1;
    return status || result != 42;
}
```

Use one session per library, on the thread that opened it, with the stack
the embedding API needs. Globals persist until close. The output is written only on success. Status 0 means success,
1 incompatible configuration, 2 busy, 3 insufficient memory, 4 invalid
image or missing function, 5 invalid input, 6 a Shen exception and 7 a
result outside the declared type. No Shen value, borrowed pointer or
callback crosses this interface. Use the embedding API for general values,
persistent roots or exception details.
