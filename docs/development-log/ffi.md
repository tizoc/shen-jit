# Calling C, GMP and native libraries

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Shen calls plain C functions, and C written for Shen takes and returns Shen values and calls back. Built on 2026-11-04 and
2026-11-05. Lines of code: 75 of C for nesting; 460 in `ffi.c`, about 110 elsewhere and 82 of Shen to call C; 333 in `ffi.c`,
about 30 elsewhere and a 140-line header for C written for Shen. Timings are from an Apple M3 Max.

## Who writes the glue (2026-11-04)

- **Both, kept apart.** `define-foreign` declares a plain C function with its conversions, as in Chez, with no C compiler.
  `define-foreign-procedure` declares C written against `shen.h`, as in OCaml, the only form that reaches Shen's values.
  One form joined by a raw `shen` type (Chez's `scheme-object`) was the most to specify.
- **Rejected: parsing C declarations (LuaJIT).** A C parser in Shen, and layouts per platform are still needed.

## The call

**Foreign headers and lookup** (2026-12-17, Apple M3 Max, macOS arm64,
against the build with compiler-owned slow paths). A foreign procedure
had a spare header field and a separate arity word. Putting the arity
in the header saves eight bytes per copy. The JIT can now test the
whole header and skip the closure checks on a match. Across 4,724
definitions only the 21 such checks changed in the normalized SLJIT
trace. Compilation took 52.74 ms against 52.98 ms over 30 pairs.

Calls through the stub and first calls in float registers share the
cached address check. With one caller of the library lookup left,
Clang inlined it into the cache check and left a call even on hits.
This cost 12% on integer addition and 37% on a zero-argument procedure
returning a constant. Keep the lookup out of line. Over 24 alternating
pairs of 800,000 calls, addition took 2.5% less time, or 5.2% less
through a function value. The constant procedure took 3.6% more,
about 0.14 ms over the loop. Splitting plain calls into a separate
non-inlined function recovered that time but slowed addition by 2.9%.
Neither split helped the FFI suites. Kept the shared stub. Over 16
pairs the plain and procedure suites, SQLite and memory each changed
by less than 1%.

- **Chosen, 2026-11-04: one shared SLJIT stub, one C helper, casts.** A foreign function is a procedure type, taking
  the dead `T_PRIM`'s slot, entered through a stub like the arity and compile stubs. It calls `h_foreign`, which
  converts the arguments and calls through a cast that fills every argument register: 6 integers and 8 doubles. No
  code per signature, no new instruction, no dependency. POSIX needs 2 casts, by result type. Win64 fills registers
  by position, so it needs 32: 16 masks of which of the first four arguments are doubles, by 2 result types.
- **Rejected:**
  - An SLJIT stub per signature: `sljit_emit_icall` stops at 4 arguments, and `sqlite3_prepare_v2` takes 5, `mmap` 6.
  - libffi: a dependency to vendor and link statically, and expected to be slower per call. Not measured.
  - Assembly trampolines per platform: three calling conventions to maintain.
  - Only functions shaped `shen_value f(shen_value...)`, as in OCaml: `cos` would need a C wrapper.
  - Building on `prim` instructions: `vm->args` has five slots, so it would stop at four arguments.
- **Casting is not standard C.** GCC turns a call through an incompatible cast into a trap when it can see the
  target, which pointers from `dlsym` and `GetProcAddress` do not show it.
- **Tried before building, 2026-11-04.** 19 checks up to 6 integers and 8 doubles interleaved, plus `cos`, `pow`,
  `strlen`, `htons` and `socket`, on macOS arm64. An earlier form on Linux x86-64 and arm64. The mask table on
  Windows 10 with `ucrtbase` and `ws2_32`. All passed.
- **Variadics need their own casts.** Through the ordinary cast a variadic function returned garbage on Apple arm64.
  `(varargs N)`, integers only, exists for `fcntl`. Doubles and `printf` stay out.
- **No fast paths, by measurement.** A C helper behind `publish` costs about 2 ns a call (2026-11-04), so a foreign call's
  cost is its conversions and the C function: roughly 7 ns with nothing to convert, 10 ns for two integers and an integer
  or a double and a new double, 13 ns with a 16-byte string, at a load of about 3 (2026-11-05). A Shen call costs under 1 ns.

## Types (2026-11-04)

- **Named by width,** with no `int` or `long`. `long` is 32 bits on Windows, and a C `int` result leaves the upper half
  of the register undefined, so it must be declared `int32`. A `bool` result tests the low byte, all C defines.
- **An `int64` result past 62 bits raises.** A real would lose low bits silently, which is worse for handles.
- **NULL is `[]` both ways.** A pointer object with address 0 keeps `pointer?` true, but needs a `null?` of its own.
- **Strings are copied for the call.** A Shen string whose length is a multiple of 8 has no NUL terminator.
- **`T_POINTER` holds a kind and an address.** Rejected: a pointer as a fixnum, unchecked and saved silently in images.

## How C sees values

- **Raw `shen_value`, as in OCaml and Chez,** 2026-11-04. Rejected: JNI's handles (an indirection per access and a
  table), Lua's stack (index juggling in every function), Erlang's environments (Shen has mutable vectors).
- **A function table, tested against exports, 2026-11-04.** Exported symbols work on only one release configuration: static
  glibc gives `undefined symbol` with or without `-rdynamic`, and a stripped macOS executable exports nothing. Rejected:
  extensions linked statically (OCaml's `-custom`), a toolchain and a build per extension.
- **Written for a later collector,** perhaps like OCaml's. The header promises neither that objects move nor that they stay,
  stores go only through `shen_vector_set` and `shen_root_set`, where a barrier would go, and it names no layout beyond the
  fixnum encoding and a few constants. Its one assumption: the heap does not move while a thread holds the lock and makes no API call.
- **Reads never allocate or raise,** 2026-11-04. Raising allocates, so a read that raised could collect and invalidate
  every value in scope. A read of the wrong type gives `SHEN_NONE` or NULL.
- **Misuse ends the process by `_Exit(70)`,** 2026-11-05: `abort` means a crash report on macOS and perhaps a dialog on Windows.
- **Not stable until 1.0,** 2026-11-05. `SHEN_API_VERSION` says when `shen.h` has changed; from 1.0 the table only grows.
- **`shen_memory`,** 2026-12-03: what the byte primitives read, a buffer, a string or a pointer given a length, for C
  to read, so that Git's adapter inflates a mapped pack where it lies. `shen_bytes_data` gives only a buffer, which C may
  write, and `shen_pointer` no length to check against. Appended to the table, so `SHEN_API_VERSION` is 2. Git's
  adapter checks it at each entry, as curl's does at open: built against 2 and loaded by a runtime of 1, it called
  past the table's end, and the process died of SIGBUS; now that raises `git: incompatible Shen C API`.

## Errors (2026-11-04)

- **By value: `SHEN_ERROR` and `shen_raise`,** as every helper works already. Rejected: `longjmp` (skips C cleanup, hard for
  C++ and Rust) and JNI's pending exception (the same checks, and a call made while one is pending must be defined).
- **A boundary handler, in place of a floor in `h_unwind`.** `shen_call` pushes a handler with no address; `h_unwind` pops
  it and returns NULL unchanged, so an error never jumps across C frames. `jit_call` itself stays without it, as a
  top-level call with no handlers must still count as uncaught.
- **A native stack bound per thread, in place of a depth count.** Nesting without end raises `stack overflow`.

## Roots

**Keep the chunk index** (2026-12-17, same machine and baseline as
the foreign header change). Tried linked blocks with a used count
and blocks with all the boxes put on the free list at creation.
Reusing one box could be 10% faster but repeatedly making and deleting
16,384 boxes took 12–21% longer across block sizes and layouts. Both
designs needed extra bookkeeping in the collector. Kept the indexed
chunks and removed the loop initializing unused values. Collection
only visits boxes handed out at least once. Forced failures growing
the directory and allocating chunks, then collected and retried at
0, 256 and 512 boxes. Every live value survived.

- **Locals: `shen_root` over the existing root stack, as `CAMLlocal`.** A procedure's arguments arrive rooted, and
  returning resets the count, so an early `return` is safe. Rejected: Chez's rule alone (nothing checks it) and API
  calls taking rooted references (more verbose).
- **So a rule covers evaluation order:** never nest two allocating calls. `shen_cons(vm, shen_cons(vm, a, b), c)` may
  read `c` before the inner call moves it. The runtime had this bug on 2026-11-04.
- **Long-lived: allocator-owned slots with create, get, set and delete, as in `ocaml-boxroot`,** 2026-11-04. One pointer
  that fits `void *`, in constant time. Rejected: registering a C variable's address (removal searches), generational
  global roots (no gain with this collector, and `shen_root_set` keeps them open), integer references (a lookup per
  access), pinning (a copying collector cannot pin small objects).
- **A root is three words: its table, its value and a link,** 2026-11-05, where a `RootArray` slot was planned.
  `shen_root_delete` takes no `vm`, so its wrapper needs the table from the root. The link cannot share the value's slot,
  as a thread deleting a root may run during another thread's collection, which writes the slot.
- **Why deleting needs no lock.** Delete pushes the root on one process-wide lock-free list by compare-and-swap, through
  its link, and touches nothing else. Whoever holds the lock swaps out the whole list at the next `shen_root_new` or
  collection. Until then the value is scanned as usual and just lives a little longer. So a root can go with no `vm` at
  hand, while the lock is released, from a thread of C's own, and later from a finalizer or a Rust `Drop`.

## Threads and callbacks

- **A foreign call holds the lock by default** (2026-11-04), so buffers stay put; `blocking` and `shen_release`/`shen_acquire`
  give it up. `blocking` copies `bytes` arguments out and back, as another thread's collection may move the buffer. Without
  the copies the test fails under stress on macOS arm64.
- **Callbacks: C trampolines with the closure in a root reached through `userdata`.** Rejected for now: a fixed pool of
  stubs, which LuaJIT limits to 500 to 1000. Generated stubs are under "Not tried yet".

## Images and static builds

- **Resolve lazily by name, at the first call,** 2026-11-04. A saved program finds its functions again, a pointer loads
  dead and raises when passed to C, and `save-executable` refuses nothing new. Rejected: refusing to save.
- **Static glibc `dlopen` works, but loads a second libc** (tried in Docker, 2026-11-04). So nothing `malloc`'d by one
  side is freed by the other, and no `FILE *` crosses, on Linux as on Windows.
- **Linux releases are dynamic on an old glibc; static ones stay beside them without the FFI** while they pay for their
  two archives, 2026-11-05. A call there raises `foreign: this static build cannot load libraries`.

## Streamed libcurl downloads (2026-11-08, Apple M3 Max, macOS arm64)

- Added `curl.request-to`, `curl.get-to` and `curl.request-with-sink` over our own I/O endpoints.
  The first two borrow a sink; the third opens one from the final response head and closes it on
  success or failure. Short writes retry before the next delivery, and a later error or exception
  keeps their exact cumulative progress. Close failures remain secondary to a transfer/write error.
  Streamed responses retain fields/trailers and a written count, with no collected body.
- Used synchronous same-thread callbacks, supported by the existing C API: acquire the VM lock,
  create a bounded owned chunk, write it completely, unroot callback values, and release before
  libcurl continues. This needs no multi loop, pause queue or worker. The request remains busy
  across reentrant Shen calls, preventing request/close on the active client. A raw callback error
  keeps the lock until returning to Shen so its pending exception survives native cleanup. The
  result builder now unroots its local before returning, since callbacks allocate again afterward.
- Payload storage no longer scales with response length: there is no native response-body buffer
  in this path. Delivery defaults to 16 KiB, independently of the total body quota. Stream quotas
  may exceed the buffered API's 256 MiB cap. Network timeouts cannot interrupt arbitrary sink code;
  blocking endpoints need their own write deadlines. The adapter ABI is now 2 and must be rebuilt.
- Independent loopback fixtures passed 8 and 64 MiB streams with 4 KiB delivery chunks, a 4 MiB
  initial semispace and a 16 MiB heap cap. Both retained 1761 KiB after collection. In four fresh
  processes alternating 8/64/8/64 MiB, sampled peak RSS was 30.17/32.02/31.88/30.70 MiB, using `ps`
  with 20 ms sleeps between samples. These include loading/compiling the libraries and allocator retention; they
  are memory observations, not throughput measurements or a universal process-memory cap.
- With the first sink write blocked for 200 ms and the server's send buffer set to 8 KiB, the
  64 MiB source produced about 192–320 KiB before backpressure stopped it. The remainder completed
  after release. The queued network prefix is outside the application chunk bound. Tests also
  create the first Shen worker from a sink, collect during callbacks, catch a raw callback exception,
  reject reentrant request/close, retain partial timeout/write progress, and check verified TLS.
- `tools/curl-fetch.shen` now streams up to 1 GiB in 16 KiB chunks. Its opener requires 2xx before
  touching the destination; failures after writing starts can leave a partial file and report the
  accepted count. A 20 MiB file passes under the 16 MiB heap cap; rejected statuses preserve the
  existing file and truncated responses leave the expected partial bytes. The reference examples
  execute against the fixture. All 191 libcurl checks, the fast tier and ASan/UBSan pass on macOS,
  with both adapter and runtime instrumented. Linux/Windows evidence remains for CI.

## Bounded libcurl client (2026-11-08, Apple M3 Max, macOS arm64)

- Added optional `lib/curl.shen` and a small adapter, `lib/curl.c`, over the public C API.
  libcurl's write/header callbacks collect bounded native buffers while the VM lock is released;
  the adapter copies request inputs before release and creates rooted managed results after
  reacquisition. A plain FFI call to the default FILE writer would not give portable buffered
  results: Windows libcurl DLLs require a write callback with application-provided WRITEDATA.
- Reusable easy handles retain connections while every request resets its options and pointers.
  The independent Python fixture observed the same peer port across requests, then checked that
  POST data, custom fields and CA-file policy did not leak into subsequent requests. Final headers
  exclude interim/redirect blocks, trailers remain separate, and header budgets span all blocks.
  Binary uploads use explicit lengths; response bytes stay owned across request, close and images.
- A busy guard rejects overlapping request/close without invalidating an active transfer. Close
  invalidates the shared pointer while holding the VM lock, before native cleanup releases it.
  A fixture-controlled blocked response exercises this without depending on a timing race. A
  separate worker collects during a blocked binary POST, with collection on every allocation
  during result conversion. Saved clients are stale; saved responses remain usable.
- System libcurl 8.7.1 passed 109 checks, including pure validation, independent HTTP and HTTPS,
  certificate rejection and explicit trust, hostname checks, forbidden HTTPS downgrade, timeout,
  partial-body progress, collection limits, typing, executed reference examples, concurrent use,
  images/GC and the downloader. The downloader uses the independent file I/O library and does not
  touch an existing destination for transport errors or a non-2xx status. It buffers at most 16 MiB.
- The fast tier and `make test-san` pass. Both the adapter and runtime were instrumented for the
  native fixtures with AddressSanitizer and UBSan. This is macOS evidence; CI now builds and tests
  the adapter on dynamic Linux and Windows too, and explicitly skips it on static builds. The
  source/build script are shipped; a freshly extracted binary archive built the adapter and passed
  its native fixture/downloader checks. There is no automatic compilation when loading Shen code.
  `docs/curl.md` is its own rendered reference page. No throughput or retained-memory comparison
  was made. Streaming sinks, multi transfers and cancellation remain separate work.

## Bignums over GMP (2026-11-23, Apple M3 Max, GMP 6.3, at a load of 3 to 10)

- **Built:** `lib/bignum.shen`, in Shen alone over the FFI, named for what it gives and not for GMP. A bignum is a
  fixnum where it fits one, and otherwise a struct of its signed number of limbs and their bytes, with no limb to
  spare, so that `=`, `hash`, images, messages and the collector need nothing. Sums, products, comparisons and
  divisions by a fixnum call GMP's `mpn` functions on the byte buffers. The rest copy operands into `mpz_t` registers
  outside the heap, one set for each isolate, and results out of them. The struct's layout is relied on, as every
  program compiled against `gmp.h` does: reading its size and limb pointer takes no call.
- **The first version used the registers throughout,** and `mpn` functions were rejected as more code: signs, carries
  and trimming are Shen's with them, and the registers stay for what they lack, as `mpn_tdiv_qr` takes seven arguments
  and the FFI six, and there is no modular power. That was wrong: 123 lines more, and half or more of a small
  operation was copying. Best of three runs, as sealed executables:

  | Operation | Registers | Limbs in place |
  | --- | ---: | ---: |
  | `bignum.+` on fixnums (the kernel's `+`, 0.8) | 2.0 ns | 2.0 ns |
  | `bignum.+`, 160 bits | 75 ns | 36 ns |
  | `bignum.*`, 160 bits | 88 ns | 44 ns |
  | `bignum.<`, 160 bits | 52 ns | 19 ns |
  | `bignum.+`, 160 bits and 5 | 73 ns | 28 ns |
  | `bignum.*`, 160 bits by 10 | 80 ns | 30 ns |
  | `bignum.quotient`, 160 bits by 10 | 85 ns | 38 ns |
  | `bignum.remainder`, 160 bits by 10 | 92 ns | 27 ns |
  | `bignum.quotient` of two of 160 bits | 62 ns | 62 ns |
  | `bignum.*` of fixnums that overflows | 76 ns | 66 ns |
  | `bignum.+`, 30,000 bits | 385 ns | 232 ns |
  | `bignum.*`, 30,000 bits | 19.5 µs | 19.8 µs |
  | The 100,000th Fibonacci number, by sums | 42 ms | 26 ms |
  | 5000! | 1.4 ms | 1.3 ms |

  A new buffer and the call to `mpn_add` take 25 ns of the 36. Python took 33 ns for a sum and 77 for a product of 160
  bits, 0.91 µs and 408 µs at 30,000, 102 ms for the Fibonacci number and 5.8 ms for 5000!.
- **Rejected: an adapter in C,** with `include/shen.h`. An `mpn_add_n` into a new buffer took 22 ns in one, and an
  `mpz_add` with its result in a buffer 49. It needs a compiler and GMP's headers, and a closed program needs `--keep`
  for each procedure, where C functions need nothing.
- **Rejected: values that are pointers to GMP's integers,** released by `lib/handle.shen`. They would be dead in a saved
  image, could not go to an isolate, would not be `=` by value, and their limbs would bring no collection.
- **GMP ends the process** for a division by zero, a root of a negative integer or a conversion of an infinity, and when
  it runs out of memory. The first are checked before each call, and a result is limited to 2^31 bits, estimated first.
- **Checked** against Python's integers, 6,010 cases in `make test-bignum` and 80,100 more over ten seeds, 4,010 with a
  collection every 1000 words and as many with every primitive in C; the 109 checks also with a collection at every
  allocation, and with the standard library, whose `negative?` had stopped the module loading.
- **Left out:** rationals and GMP's floats, in-place operations, random integers, and a call that can be interrupted.
  Division of one large integer by another still copies, at 62 ns for 160 bits.

## SQLite and sockets (2026-11-05)

First libraries, to test whether declarations cover real use: 128 and 206 lines of Shen with no C.

- **`shen-jit.pointer-kill` was the one addition.** Closing a database twice would have crashed in C.
- **Sockets are always non-blocking,** in place of a blocking `recv`. The wait is in `poll`, in 100 ms slices with the lock
  given up, so no buffer is copied and Ctrl-C ends it: within 100 ms on macOS and Linux, 92 ms through a Windows console.
- **`bytes` passes a buffer's start, so `socket.send` copies through a 64 KB chunk.** 100 MB on loopback ran at about
  3 GB/s, so the copy is not the limit. An offset type waits for a profile.
- **A SQLite connection belongs to one thread.** Apple's build is in multi-thread mode and `sqlite.step` gives up the lock.
- **2026-11-10, five found by a review of the libraries over C,** each with a check that failed before. SQLite's
  `transaction` ran COMMIT outside its handler, so a deferred foreign key left the transaction open, and rolled back
  unconditionally, so after `INSERT OR ROLLBACK` "cannot rollback - no transaction is active" took the place of the
  constraint's error: COMMIT is inside now, and a rollback only while `sqlite3_get_autocommit` says one is open.
  TEXT came back through a NUL-terminated string, cut at a NUL: it is read with its length now, as a blob is, and
  bound with it. `socket.readable?` passed its wait to `poll`, where -1 waits for ever, and a real one reached its
  `int32`. curl parsed the response fields inside the handler that wraps the whole transfer, so a malformed one
  reported progress 0; it keeps the accepted count now.
- **2026-11-10, a cleanup helper, kept.** Thirteen places in `lib/` cleaned up by hand: `trap-error`, the cleanup,
  `(simple-error (error-to-string E))`, and often the cleanup again after success, which is where the rollback above
  replaced its error. The libraries that return errors as values already had scopes, `io.with-endpoint` and
  `curl.with-client`, with `io.finish` keeping the first error; the SQLite example had written its own. So the port
  has `shen-jit.finally` and `shen-jit.on-error`, about 10 lines, typed: the body's error is raised after the
  cleanup, with a cleanup's own error added to its message, as dropping it hides a leak and raising it hides the
  cause. In the port, as user code needs it as much as the libraries, which load no common library. The pure
  resource sites use it: a statement and a transaction in SQLite, `mmap.map`, the socket, file and temporary-file
  openers, and `io-socket`'s; `sqlite.with-database` is built on it, and the example's `with-db` is gone. Left:
  `io`'s busy flag, on every endpoint call, whose closure the helper would add to a hot path, and the readers that
  record different state on each path (frames, HTTP heads and bodies, `io.flush`). Of this review's bugs it would
  have prevented the rollback one; most were checks made after acquiring, or progress counts.

## Bugs found while building it

- **2026-11-04, a leaf's frame not reserved.** Leaves skip the stack check, so a nested call near the end of the stack
  wrote past its block: one bus error in about 6,000 runs. Guard Malloc then named the writer at most alignments.
- **2026-11-04, C roots shared by threads.** The new test crashed in 3 runs of 3 under stress, and passes 3 of 3 per thread.
- **2026-11-05, Apple clang merged a `switch` over three variadic casts** into one call with the last's type:
  `var_one(3, 1, 2, 3)` read 3, 0, 0. Each is now a function of its own, not inlined.
- **2026-11-05, a string result pointing into a byte argument** (`fgets`) could move while the string was made.
- **2026-11-05, stale values show only sometimes:** after an even number of collections an old pointer is back inside the heap.
- **2026-11-05, release archives left out `lib/` and `include/`,** so a binary could not have loaded `lib/ffi.shen`.
- **Whether the tests can fail, 2026-11-05.** Not resetting roots on return, not scanning `shen_root_new`'s roots and not
  rooting arguments each end the run under stress.
- **2026-11-10, three found by a review of `ffi.c`,** each with a test that failed before:
  - `shen_intern`, `shen_make_pointer`, `shen_raise` and `shen_raise_value` read their text after allocating, so text
    in a byte buffer in the heap read stale; under stress, the poison. They copy it first, as `shen_make_string` did.
  - `vm->exception` was not a thread's own, so C that raised and then gave up the lock could return another thread's
    error, or `[]`, which made the handler's `error-to-string` raise. A thread keeps it now, as it keeps its roots.
  - A `blocking` call gave each `bytes` argument its own copy, so one buffer given twice lost what C wrote through the
    first, and only once a thread had started. A buffer given twice is one copy now.
- **2026-11-10, two in `lib/mmap.shen`, found by a review of the libraries over bytes:** `mmap.create` checked its size
  with `integer?`, which holds for `1.0` too, so `creat` emptied the file before the call refused the real and left
  the descriptor open; it wants a fixnum first now. `mmap.close` ignored what `munmap` or `UnmapViewOfFile` gave, so
  a failed unmap killed the pointer and returned `true` with the mapping still there; it raises now, and the pointer
  stays.
- **2026-11-10, found by a review of the JIT:** `jit_call_nested` checked the C stack before pushing its boundary, so
  "stack overflow" was raised to the guest's handler: under one that ignores its error, quietly, with no exception for
  C to read, and C's `shen_exception` gave `SHEN_NONE`, which ends the process. The boundary goes first now.

## Not tried yet

| Left out | Estimated lines of C | What would bring it back |
| --- | ---: | --- |
| Callback stubs from SLJIT, like `foreign-callable` | 120 to 150 | A wanted library without `userdata`, such as `qsort` or some GUI toolkits |
| Finalizers on pointers, over a weak list | 40 | Leaks in a real program, or Rust's `Drop` |
| Structs by value, `float`, variadics with doubles | 100 each | raylib, for instance; a C wrapper costs ten lines meanwhile |
| `peek`/`poke` beyond `pointer->bytes` | 30 | A library that needs writing through pointers |
| Inlined or `noalloc` calls | 150 | A profile with the 2 ns helper call on top |
| Embedding, a `shen_startup` | 100 | Someone asking for it |
| C threads calling in, like `caml_c_thread_register` | 80 | A library calling back from its own threads |
| Interrupt polling from C | 15 | A long C loop that matters |
| Rust bindings: a crate on the table, as in `ocaml-interop` | - | Wanted eventually; reads and root deletion were kept ready for it |
| Shen streams over sockets, buffered line reading | - | Real use; `T_STREAM` holds a `FILE *`, and Winsock has no `fdopen` |

Not run as of 2026-11-05: static musl, upstream clang's function sanitizer on the casts (Apple clang 17 does not check),
the old-glibc container on GitHub's runners, and sockets beyond loopback.

## Closed builds and native procedures (2026-12-12)

On macOS arm64, the twelve native procedures reached by shen-git at c95bad02 needed twelve
manual `--keep` options. The filesystem and Git byte adapters never look up Shen code by name.
The bindings now say `no-lookup`, so the builder can follow ordinary calls and callbacks passed
as values. Replacing a binding also replaces that promise.

With the same runtime, the regular executable measured 4,103,976 bytes and the closed one
856,360 bytes (79% smaller). Both still load the same two adapters, excluded from those sizes.
The 18 Git integration checks passed with the closed build.

## A root boundary for each procedure (2026-12-17, Apple M3 Max)

Saving the total root count on entry restored it on return but allowed a procedure to
pop its arguments or even an enclosing procedure's locals in the meantime. Save the
previous lower bound too and install the new one above the arguments. The procedure
owns only newer roots. Boxes and their cross-thread deletion queue are independent.

Against checking only total depth, twelve rotated runs of 2.4 million empty calls took
1.7% longer (12.06 ms baseline), nested callbacks 1.7% less. Enabling the boundary only
under GC stress cost 12.9% on empty calls and missed ordinary misuse. Kept the unconditional
check. The C adapter, plain FFI and memory suites showed no slowdown. Peak occupied heap
for the two loops together stayed at 9,949 KB. All 91 C adapter checks also passed with
collection on every allocation.

## An error raised over another (2026-12-24, macOS arm64)

Typed code that called a missing C function of doubles in registers
reported `cannot resolve foreign function`. The C reference names the
function and its library. `foreign.double` returned 0 both after
`foreign.address` had raised that error and where nothing had been
raised, so its caller raised a second error over the first.

Now every failure in `foreign.double` raises its own error and the caller
raises none. Successful calls keep their path.

The errors for a missing C function and for a library built for another
version of the C API had a related fault. If memory ran out while
`foreign.missing` or `foreign.version` made the error's text, it raised a
second error whose text was the internal cleared word. Asking that error
for its text failed as well, so a handler could not report it and the
program ended with an empty `uncaught error:`. The out-of-memory error now
stands. A test in `tests/cli.sh` calls a missing function with the heap
full to within 40 pairs of its limit. Found while checking which values
the runtime holds across a collection.

The version error could still lose its number: "was built for Shen C API
, and this runtime's is 2". It made a string of each number for the
message, and an out-of-memory error from that was replaced by the one
being built. The error for a wrong number of arguments did the same
("freeze: expected  arguments, got 1"). Now `message.number` writes the
digits into the message and allocates nothing. The test covers all three
errors. The C reference formats them with `snprintf`.

Nine more kinds of error with the heap nearly full showed one other lost
part. A program that asked for the text of `(hd 123456789)` then could get
"hd:  is not a pair". The text of an offending value is a string of its own,
and `message.string` skipped one that could not be made. At first the
rendering stopped there and passed the failure up.

Now, as in the C reference, `message.value` writes the value straight into
the message's buffer and allocates nothing, and no longer needs a root for
each level of the value. Only the message itself can run out of memory, and
asked again with room the error gives its whole text. `str` shares
`message.atom`, so each kind of value is spelled in one place. 613 lines of
output over all kinds, cut at every length, are the same as before. The
macOS runtime keeps its size. `str` of `true` takes 34 ns instead of 25 and
of a function 57 instead of 35 (2026-12-24, Apple M3 Max, best of three runs
of 3 million). Numbers and symbols take the same time.

An isolate that ended with the heap full printed "isolate failed" when its
message did not fit, and now prints "out of memory". One whose backtrace
did not fit printed "?" after the message, and now leaves the backtrace out.

## Roots after their isolate, and long lists of names (2026-12-25)

`shen_root_delete` can come from any thread, but crashes once the root's
isolate has ended, as its boxes are unmapped with it. State the lifetime
in `shen.h` instead. Keeping the blocks mapped would leak one for each
isolate that leaves a root, and a delete racing the end needs a lock.

The names given for one library share a key of 2,048 bytes, in C too, and
a longer list is reported as not found. Sizing the key from the names
took 16 lines for 12 and worked. Nothing comes near the limit, so
document it.

## Finding a NUL in a string for C (2026-12-29)

A string given to C is copied with a NUL after it, and one with a NUL inside is refused. The
Shen/0 runtime looked for it with a loop over the bytes, about 0.33 ns each on the M3 Max and
0.46 on the Ryzen VM, where the C runtime called `memchr`. Now it makes the copy and compares
`strlen` of it with the size, as it does for file names. ns a call of `strlen`, before and
after, best of 7:

| Length | M3 Max | Ryzen VM |
| --- | --- | --- |
| 0 | 36.6, 38.1 | 56.0, 55.2 |
| 7 | 42.3, 40.3 | 60.3, 55.0 |
| 16 | 43.1, 39.7 | 66.1, 56.5 |
| 1,024 | 389, 83 | 524, 73 |
| 65,536 | 21,708, 3,030 | 30,058, 1,933 |

The C runtime took 3,162 and 1,889 ns for the last. A string with a NUL is now copied before
it is refused.

## A copy from a pointer clears nothing first (2026-12-29)

`shen-jit.pointer->bytes` cleared the new buffer, then copied over all of it. Now it only sets
the last word, whose padding `=` compares. 256 bytes take 22.6 ns instead of 27.8 on the M3
Max and 27.3 instead of 32.0 on the Ryzen VM, and 64 KB 815 instead of 1,176 and 2,007
instead of 2,912.

## Where the time of a C call goes (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

A call of `abs` through `define-foreign` took 17.4 ns on the M3 Max and 26.5 on the
Ryzen, against 7.7 and 16.2 with the C runtime of 0.21. The question was whether the
Shen/0 runtime did more work or did the same work with more instructions. Both paths
were read from the compiled call to its result and traced one instruction at a time.
It was some of each.

**Work that C did not do**, now gone:

- C kept the strings of a call in a fixed area on its stack, and long ones in blocks of
  their own, so an address was final once written. Here they share one buffer, which can move
  when a later one makes it grow, so a string first got its offset and another pass made
  that an address. Now the address is written at once, and the arguments are
  converted a second time in the rare call where the buffer moved.
- A string was copied through the bridge by `memcpy` and checked by `strlen`, whatever its
  length. The C compiler calls these directly, but here each costs a trip through
  the bridge. Under 64 bytes, a string is now copied by words, with a test for a zero
  byte in each.
- An `int32` result went through the general reader of fields in a buffer.
- The 112 bytes for the arguments were cleared at each call. C cleared them too.
  They need not be: a slot that this call does not fill reaches a register that the
  callee does not read.
- The buffer's capacity was tested by a call. Now only a buffer that is too small makes one.

| ns a call | 0.21 | before | after |
| --- | --- | --- | --- |
| `abs` | 7.7, 16.3 | 16.5, 25.3 | 10.6, 16.6 |
| a string of 0 | 10.6, 19.8 | 27.1, 40.4 | 14.6, 22.8 |
| a string of 7 | 12.9, 20.5 | 30.2, 39.5 | 14.6, 23.0 |
| a string of 16 | 11.7, 20.3 | 29.4, 40.8 | 17.0, 24.7 |
| a string of 1,024 | 65.6, 44.2 | 72.1, 58.4 | 60.6, 44.0 |

Each cell has the M3 Max first and the Ryzen second.

**What is left is code, not work.** `abs` now takes 304 instructions against 185. Loads,
stores and tests are 48 against 54, as C also has a stack protector. The difference is
44 moves between registers, 41 in the bridge that loads every argument register, where C
made a direct call, 24 for constants and addresses, 8 that save or restore registers
and 8 branches. The Ryzen runs most of them in parallel with the rest and is level
with 0.21. The M3 Max needs 2.7 ns more.

Tried and left out: calling a function that takes and returns only words without the bridge that
loads every register. It saves 20 instructions and 0.3 ns on the M3 Max, costs
0.6 ns on the Ryzen, and is a second way to make a call. The bridge is not where
the time goes.

"call C with a string of 65,536" takes 1.9 µs on the Ryzen, but in some runs 16. That is
glibc's `memcpy`, for about 0.6% of the distances between source and destination, and
0.21 has it too.

`shen-jit.pointer->bytes` of 256 bytes goes from 17.9 to 17.2 ns on the M3 Max and from
21.2 to 19.4 on the Ryzen by testing for the operation first in `pointer.invoke`, as
it is the frequent one, and by taking the new buffer's address without looking up its
type. 0.21 takes 12.9 and 15.6. Of the difference, 330 instructions against 252, most
is saved registers, moves and branches between functions.

## One check of the space for a C call's arguments (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

Three ways of starting a VM each reserved the 512 words where a call's arguments are converted, and each call checked
that they were there. The runtime now reserves them once as it starts, for all three, and since the area never shrinks a
call does not ask. A call goes from 10.65 to 10.39 ns on the M3 Max and does not change on the Ryzen VM.

**Rejected:** `storage.ensure` in place of the comparison written out in the conversion of a string. It takes 2 ns more a
string, and calls 7 to 17% longer.

## A C call in one function (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

A call still took 2 to 3 ns more than in 0.21 on the M3 Max. One call with an integer was traced in both runtimes: 294
instructions against 185, and 32 taken branches against 22. With a string of 7 characters both take 42 branches, for 387 instructions
and 305, and the time is the same. So on that machine the time follows the branches. What this runtime did more, in order:

- **A check that nothing needs.** Each call into the runtime compared the end of its frame with the mark of how far the stack
  has been used, in a function of its own for a C call and written out for a primitive. Compiled code has already reserved
  its frame and 64 words after it against the same mark. 0.21 has no such check. A build that crashes where the check
  would have acted ran `test-core`, `test-embed`, `test-closed-library` and the two GC stress suites of the kernel without a crash.
  A build that must crash there did at once. The check is gone, and so is its second copy.
- **Three functions, one after another,** for the arguments' number, the address and the call, each with five pairs of saved
  registers. It is one function now, with the ordinary path first at each test.
- **A wrapper between C's convention and ours** where compiled code enters the runtime. On ARM64 and System V x86-64, C passes
  a single argument in the register that we use, so the wrapper of a function with one argument did nothing. The Shen/0
  compiler now gives its own address. A primitive got its request as a second argument. It is stored in the VM, as
  the number of arguments of a C call already was, so primitives gain this too.
- **The type of the result turned into a boolean** for the bridge, which now compares the type itself.

| ns a call | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| `int32` to `int32` | 7.8 | 10.6 | 9.1 | 16.0 | 15.7 | 12.3 |
| a pointer, no result | 8.1 | 11.0 | 9.0 | 16.4 | 15.4 | 11.7 |
| a byte buffer | 8.7 | 11.1 | 9.3 | 17.0 | 16.1 | 12.8 |
| two buffers and an `int64` | 13.1 | 16.7 | 14.1 | 20.4 | 20.6 | 17.7 |
| a string of 7 | 13.8 | 15.0 | 13.0 | 20.5 | 21.0 | 17.8 |
| a string of 16 | 13.0 | 16.6 | 14.5 | 20.1 | 22.8 | 20.0 |
| a string of 100 | 17.1 | 20.3 | 17.8 | 21.3 | 23.0 | 20.3 |
| two strings | 24.1 | 20.6 | 18.2 | 25.9 | 28.0 | 25.5 |
| three doubles | 14.7 | 15.0 | 12.8 | 21.2 | 20.8 | 17.3 |

Medians of 5 runs. A program of 12 million calls, a third with a string, goes from 169 to 145 ms on the M3 Max, where 0.21 takes 130,
and from 230 to 191 on the Ryzen, where it takes 217. Primitives that call the runtime take 3 to 12% less: `write-byte`, `str` of a
string, an error that is caught, `bytes->string`, a new byte buffer. `pointer->bytes` of 256 bytes takes 1 ns longer on the M3 Max.
The launcher is 170 bytes smaller.

**What is left** on the M3 Max, about 1 ns for a number, is the frame and the jump table of the conversion, the copy of
the arguments that a function with a variable number of them needs on Apple's systems, and an epilogue that several exits share.

**Rejected:**

- **Skipping Apple's copy where a function takes no variable arguments.** The test costs a taken branch: 0.5 ns slower.
- **An `int32` result extended with shifts,** and the type read after the conversion. No difference.
- **Direct entries for functions with more arguments,** by giving a private function the registers of C's convention. It needs a
  second way to pass arguments in the compiler. Storing the request gains the same.
