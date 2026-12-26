# Buffers, I/O and measurements across libraries

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

## Independent bounded chunk I/O (2026-11-07, M3 Max, macOS arm64)

- Added optional `lib/io.shen` and `lib/io-file.shen`, over existing buffers and FFI only: no runtime
  changes and no kernel stream/file helpers. Memory sources snapshot input; fixed memory sinks borrow
  writable ranges. Native files use POSIX descriptors or Windows binary CRT descriptors with UTF-16
  paths. Opens prevent descriptor inheritance. Static builds keep the managed core and explicitly
  report that the file backend is unavailable.
- Per-endpoint capacities bound scratch copies, including the blocking FFI's copies when other threads
  run. Readers retain unread bytes and defer terminal errors until queued input is consumed. Returned
  chunks own their data. Writers distinguish accepted input from delivered output; failed flushes retain
  an offset into the pending suffix, so retries never replay acknowledged bytes. This is a correctness
  baseline with bounded copies, not a measured throughput improvement or zero-copy claim.
- A reader/writer leases its direction, preventing accidental bypass of queued data. Close flushes,
  invalidates the endpoint, closes once and remembers its result. Scopes preserve callback failure as
  primary and cleanup errors as secondary. File identities use existing non-memory pointers solely as
  descriptor guards: image loading zeros them before any old descriptor can be used. There is no GC
  descriptor cleanup, seek, socket adapter, pipe creation, cancellation or deadline promise yet.
- `make test-io` passes 153 checks: 97 scripted/memory, 1 typed client, 49 native/foreign, 2 independent
  byte comparisons and 4 image/GC/type checks. Native workloads cross multiple 64 KiB chunks and run
  while another thread repeatedly collects. A targeted image-loaded workload collects at every
  allocation. Tests cover partial transfers, no-progress writes, logical margins, read-only and dead
  owners, limits without losing the next byte, close/flush failures, native error capture and stale
  images. Windows uses path-conversion tests instead of bad-fd injection, which can abort in the CRT.
- The full fast tier passes, including 209 CLI checks and 70,304 override comparisons per mode.
  The API has its own `docs/io.md` page linked from the guide. Guide rendering and its examples pass;
  CI and Linux source-tarball suites run `test-io`, including explicit FFI skips on static builds.

- **Four found by a review of the I/O library (2026-11-10),** each with a check in `tests/io.shen` or
  `tests/frame.shen` that failed before. A backend that raised during `io.flush` left no failure behind, so the
  next `io.write` was taken; it fails the flush now, with what was taken as progress. `io.close` then reported 0 for
  such a flush, and uses that progress. A framer stopped by an exception remembered 0 for the frame it was reading,
  and keeps what that `next` had read. `io.window-fill` took a negative or real count, and a closed reader with
  input still buffered; it checks both, as the other reader operations do.

## Buffer views and cursors (2026-11-07, macOS arm64)

- The API reference lives on its own `docs/buffers.md` page, linked from the guide and rendered with it.
- Added optional Shen-only buffer/cursor libraries over existing bytes and sized pointers, with logical
  bounds, shared original owners, copies, overlapping moves, content comparison and typed declarations.
  Cursor capture allocates before advancing; scans can use flat owner/start/end instead of per-byte records.
  Closing the original foreign owner raises through a retained view, including at an empty boundary.
- Complete JSON and big-endian packet examples exercise text/binary data without stream dependencies.
  JSON preserves number tokens, validates UTF-8/surrogates and rejects duplicate keys; framing checks the
  payload limit before capture. These are examples, not a general parser compiler or a throughput claim.
- `handle.close` kills its shared pointer before calling Release: a callback that freed storage and then
  raised previously skipped invalidation. The regression checks metadata before attempting another read,
  so it can fail against the old code without dereferencing freed memory.
- `make test-buffer` passes 72 managed checks, 73 format checks, 2 typed checks, 17 foreign/handle checks and
  4 image/type checks, including a targeted run collecting at every allocation after loading an image.
  Managed view/cursor state survives an image; foreign owners reload closed. CI runs this target on every
  platform, with foreign allocation cases skipped explicitly on static builds.
- The optional Python JSON oracle passes 256 generated cases (seed 193), independently decoding expected
  values and preserving numeric tokens. It includes UTF-8 boundary scalars, nested containers and escapes.

## Byte buffers and bit operations (2026-11-03)

- **Decision:** checked primitives on tagged values, with buffers as objects in the Shen heap, which the collector frees and saved
  executables keep. Raw slots in the bytecode, the first design, wait for a concrete need.
- **Numbers, per item:** `u8` in a Shen loop 1.36 ns, the same as `<-address`, against 2.02 for `pos` with `string->n`; FNV-1a 2.26; C,
  not vectorised, 0.32. The executable grew 24 KB, to 1.02 MB.
- **Memory outside the heap is a pointer with a length** (2026-11-05, M3 Max, not a quiet machine, on the same run). A new object type would have needed new cases in the collector, images, printing and the FFI, and pointers already load dead in images, have
  `pointer-kill` and go to C without a copy. A dead pointer has length 0, so the ordinary bounds check refuses it, with no branch of its own. **Inlined from the start:** a `u32` read in a native loop takes 1.47 ns against a buffer's 1.33, `u8` 1.46 against 1.29, `s32` 1.45 against 1.30 and a `u32` store 1.31 against 1.17, in about 20 lines of JIT, and a buffer's path keeps
  the instructions it had. Going through C was a shortcut considered for the first version, and not measured. `f64` calls C for both: 7.1 ns on a pointer and 7.3 on a buffer, in a loop that adds, against C's 0.68 for the same work. **Rejected:** unchecked access, as before, and raw addresses in slots. **Rejected:** freeing by the collector for now, as a weak list and collection pressure belong in a
  library of their own over this, later; `shen-jit.pointer-sized` will then need to keep the pointer it came from alive. **Raw frame slots, the first design, cannot work:** the collector scans the guest stack linearly, reading every word as a value, so a slot it should skip needs frame maps. If raw values come, they live only in code that neither calls nor allocates.
- **`f64` reads inline** (2026-11-05, M3 Max, load 2 to 4, not a quiet machine, against the binary before, in alternation, three rounds each). A read alone went from 5.1 ns to 1.56 on a pointer and from 5.25 to 1.43 on a buffer; in a loop that adds, from 7.0 to 3.4 and from 7.25 to 3.2, against C's 0.68. A real holds the word as it is in memory, so it takes about 10 lines of JIT and no floating point. What is left of the gap is the boxed add, through its C helper. `f32` needs a conversion, `s64` a range check, and `f64!` two cases for what it stores: they stay in C until something measures them.
- **`lib/mmap.shen`** (2026-11-05), in Shen alone, on macOS, Linux and Windows. **Rejected: `CreateFileA`.** It takes 7 arguments, one past what the FFI passes, and the C library's `_open`, `_lseeki64`, `_chsize_s` and `_close` make the flow the same on each system, with its messages too, so that only the mapping differs. They need `_O_BINARY`, or `_open` takes a Ctrl-Z off the end of a file opened to write, which a test now holds. **Rejected: a private writable mapping for `mmap.read`,** so that a store could not crash: its documentation charges all of the file to commit on Windows, and Linux's overcommit counts it too, which would refuse a file larger than memory, the main use. Not measured. What `mmap.read` gives is read only, below. Reading past the end of a file something has made shorter still ends the process, as no check could catch that.
- **Memory that releases itself: guarded pointers, and `lib/handle.shen` over them** (2026-11-05, M3 Max, load 2, not a quiet machine). `(shen-jit.pointer-guard P V)` copies P and holds V strongly; once nothing reaches the copy, a collection puts V on a list that Shen takes. About 60 lines of C, and the library is about 50 of Shen, with no change to any other collection: an empty list costs one loop over nothing, and a pointer is a word larger, for what keeps alive the pointer it was sized from. Made and let go, with 64 bytes behind it, a handle costs 134 ns against 50 for `memory.alloc` and `memory.free` alone, and 84 ns when closed by hand, over a million of them. **Rejected: running C's `free` in the sweep,** the smallest: it fixes one signature, while `munmap` needs the length, and nothing but C could release. **Rejected: bringing the pointer back from the dead, as Chez's guardians do,** which takes another drain, and puts in question a pointer already queued that another's value reaches. V as a root needs neither, as Go's finalizers do it: what one value uses outlasts it, at the price of V not being able to refer to its own pointer. **Rejected: finding V by searching the guards, for `handle.close`:** that same word of the pointer holds it, with no search. **Not built: releasing at a safe point on any allocation.** Only `handle.wrap` and `handle.sweep` release, as running Shen from an allocation would need a hook in every path that can collect. The 64 MB limit that brings a collection is a guess, not tuned. A frame can hold what an earlier frame left in a slot it has not written, which the tests had to work around by making what dies deep in the stack, and which holds for file streams already.
- **Read-only pointers** (2026-11-05). A size of 1 in the pointer's header marks one. A store's path back from `SLOW_POINTER` compares the whole header where a read compares its low byte, so it costs no instruction, on either path. **Rejected: a second length for stores,** which took a word per pointer for the same effect. **Rejected: a private writable mapping,** above. The header does make `=` see the difference, as compiled code compares headers first, so C now does too: a read-only pointer does not equal a writable one to the same address.
- **Reals inline** (2026-11-05, M3 Max, load 2 to 4, not a quiet machine, in alternation). `+`, `-`, `*`, `/` and the comparisons load each operand into a float register on the slow path, after the fixnum test fails, and allocate in line, which replaced three C helpers for arithmetic and the whole dispatcher for `/` and comparisons. A loop adding `f64` reads went from 3.4 ns to 2.65. `f64!` stores inline too. fib, list walks, string building and loading four libraries, timed old against new five rounds each, did not move, and the executable is 18 KB larger with everything in this section.
- **Raw loops, as real registers** (2026-11-05, same conditions). Five programs written for this, in `tests/bench/numeric*`, whose results match C's to the last digit (at first but for relaxation, whose C grouped its sum differently, since corrected), in seconds (`make bench-numeric`, C by clang -O2 -ffp-contract=off):

  | Program | C | Boxed, reals through C | Boxed, reals inline | Real registers | Registers against C |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | Matrix multiplication, 400 | 0.038 | 0.92 | 0.387 | 0.141 | 3.7 |
  | Mandelbrot, 400, 200 iterations | 0.0145 | 0.124 | 0.082 | 0.0166 | 1.1 |
  | Spectral norm, 500 | 0.0072 | 0.243 | 0.127 | 0.0306 | 4.2 |
  | N bodies, 64, 200 steps | 0.0011 | 0.075 | 0.0355 | 0.0087 | 7.9 |
  | Red-black relaxation, 512, 200 sweeps | 0.0225 | 1.70 | 0.62 | 0.262 | 11.6 |

  On the Windows machine (x86-64, gcc -O2): 0.156, 0.0196, 0.0392, 0.0104 and 0.370 against C's 0.0204, 0.0130, 0.0151, 0.0016 and 0.0236. Collections were about 6% of the boxed runs, so boxing costs its load, allocation and store, each read straight back, more than collecting. Mandelbrot, with no memory, comes close to C: what is left elsewhere is the checks on each access, a tag, a header, an index tag and a bound. **Float registers, not slots,** since the collector reads every slot as a value: raw slots would need frame maps. That confines them to code that calls nothing, which keeps the checker's rules short, and a C call that returns saves them to the native frame, so an allocation or a primitive in the loop is fine. About 200 lines of C and 250 of Shen, with no cost to code not using them. **Rejected: unboxing in the JIT, transparently.** A real known from `f64` or a constant could stay unboxed through a block, but `(* X X)` on a parameter is not known to be real, so Mandelbrot would gain nothing without two versions of each loop, and every function would pay for the analysis. **Not built: an instruction for a square root in Shen outside these loops.**
- **Word registers, and memory worked out once in a loop** (2026-11-05, M3 Max, load 2 to 13, not a quiet machine). 64-bit integers that wrap, for what a hash or a random number generator needs, turned out to matter most as indices: a word index has no tag to test and no overflow to check. And a loop's memory checked once, its base and lengths kept, drops the tag and header tests and two taken branches from every access. In seconds, the raw programs against C:

  | Program | C | Slot indices | Word indices | Words, memory kept | Against C |
  | --- | ---: | ---: | ---: | ---: | ---: |
  | Matrix multiplication | 0.039 | 0.141 | 0.104 | 0.052 | 1.3 |
  | Mandelbrot | 0.0157 | 0.0166 | 0.0183 | 0.0185 | 1.2 |
  | Spectral norm | 0.0078 | 0.0306 | 0.0160 | 0.0154 | 2.0 |
  | N bodies | 0.0011 | 0.0087 | 0.0064 | 0.0030 | 2.6 |
  | Red-black relaxation | 0.0239 | 0.262 | 0.199 | 0.098 | 4.1 |

  On the Windows machine (x86-64, gcc -O2), whose word registers are all in the native frame: 0.0905, 0.0198, 0.0362, 0.0054 and 0.158 against 0.0203, 0.0130, 0.0151, 0.0016 and 0.0237. **The registers were there after all:** the earlier worry was that x86-64 has no saved registers to spare, but these need not be saved, as they are saved around C anyway. x86-64 has 2 scratch registers beyond the 5 the JIT uses, arm64 has 11, and Windows has none, since it counts more as saved. Past those a register is a place in the native frame, which SLJIT's operands make no different to write. **Kept: working out memory on the way in, for any loop,** which also takes a plain Shen loop over bytes in a pointer from 1.46 ns to 1.06 with no change to it. About 90 lines of C. It reloads wherever C has run, in `fill`, as a collection moves a buffer and anything may kill a pointer: each return from C that can do either goes through it, audited, and tests hold a buffer moving under a loop and a pointer killed during one. **Rejected: an instruction naming the memory,** which would raise on entry where a loop that never touches it now does not. What is not memory gets length 0 instead, and its first access raises as it did. Up to 4 per function, the first found. **Rejected: 32-bit operations of their own,** as a mask does it. **Real registers went from 12 to 48,** with those past the first 12 in the native frame, since a real program names more than that and the alternative was memory with its checks.
- **A real program: a path tracer** (2026-11-05, same conditions), `tests/bench/trace.shen`, written to use all of this and to find what is missing: a room of spheres, a xorshift64* generator in word registers, an image developed and hashed with FNV-1a, written through `lib/mmap.shen`, with buffers from `lib/handle.shen`. It produced the same image as `trace.c`, to the last bit, on its first run, in 0.585 s against 0.240, and 0.737 against 0.351 on Windows. Keeping memory saved 17% there, as a path is short: without it, 0.642 against 0.535 in the same binary. **What it showed is missing: a nested loop.** There is one `(loop)` per function, so testing spheres, bouncing and drawing a direction share one loop with a word saying which it is doing. That works, and it reads worse than three loops. Sound enough to add if another program asks: a slot's state at a loop head is already handled, and only the checker's rule and the JIT's jump target would change.
- **Loops within loops** (2026-11-05, M3 Max, load 3, not a quiet machine), as the tracer asked. `(loop L)` marks a head and `(again L)` jumps back to it, as many as a function wants, in place of the one `(loop)` that a self tail call came back to, which no release had. **Two forms would have been more to explain and check than one,** and a loop no longer repeats its parameters at each back jump. The JIT needed little: `dead_after` follows the jump back, and nothing else it does looks past a loop's head. So the rule that a slot written after the head counted as unset there went away, and a slot can now go round a loop. **Checked in one pass:** going back must bring everything set at the head, which is what makes one pass enough, and a head is reached only by falling into it or by `again`, so no state arrives there that the pass has not seen. It is what a Mandelbrot row needs, and what lets a whole program be one piece of native code, with no boxing between its loops. In seconds, the same programs, all their loops now in one function, against C: matrix multiplication 0.048 (0.038), Mandelbrot 0.0165 (0.0150), spectral norm 0.0139 (0.0075), N bodies 0.0028 (0.0012), relaxation 0.091 (0.0227), and the tracer 0.515 (0.227), where it was 0.585 with a boxed call per path. Each still matches C to the last digit.
- **A crash in memory kept for a loop** (2026-11-05), in no release, found by reading the code. A call to C that does not collect, which `=` makes on lists and vectors and `cn` on strings, saved and restored word registers and not the base and lengths kept after them, which C is free to overwrite. One buffer was spared, as its registers happened to be ones that C left alone. With four, `=` on two long lists read through a garbage base and segfaulted. They are saved with the rest now.
- **One comparison, and registers by how deep** (2026-11-05, M3 Max, load 3 to 4, not a quiet machine, and the Windows machine, x86-64, gcc -O2; medians of 5). The machine code of the relaxation's inner loop showed about 9 instructions for each access against C's 1 or 2: the base, the length and the index each moved to a work register, and two comparisons. So **memory reached at one width, and only at word indices, keeps limits in place of its lengths**, the first index without room for that width, which makes an access one comparison, with base and index used where they are. **The JIT gives out machine registers**, by use with each loop counting 8 times what is around it, across real registers, word registers and the base and limits of kept memory. That replaced the builder's count of uses, which knew nothing of depth and left kept memory what remained. **Code with loops and more raw integers than fit takes the saved registers its slots would have had,** which is what x86-64 needed: with nothing in a register to use, the first two gave it nothing, and the relaxation got slower. **On arm64 real registers get all 27 float registers,** not 12, as only the one entry from C saves the extra ones, which took the tracer from 0.43 to 0.35. An integer as an index now counts as a word index, or one constant field would keep its block from the single comparison.

  | Program | C | Before | Now | C, Windows | Before | Now |
  | --- | ---: | ---: | ---: | ---: | ---: | ---: |
  | Matrix multiplication | 0.0386 | 0.0508 | 0.0438 | 0.0207 | 0.0900 | 0.0430 |
  | Mandelbrot | 0.0147 | 0.0161 | 0.0160 | 0.0130 | 0.0182 | 0.0181 |
  | Spectral norm | 0.0074 | 0.0141 | 0.0138 | 0.0148 | 0.0340 | 0.0323 |
  | N bodies | 0.0012 | 0.0029 | 0.0016 | 0.0016 | 0.0054 | 0.0029 |
  | Red-black relaxation | 0.0236 | 0.0929 | 0.0457 | 0.0237 | 0.1574 | 0.0581 |
  | Path tracer | 0.2247 | 0.5367 | 0.3685 | 0.3515 | 0.6649 | 0.5629 |

  Every result still matches C's. Mandelbrot is timed alone, as it moved up to 8% with what else ran before it, in both directions. Beyond its target: the benchmark suite's geometric mean was 1.00 over 66 rows with no result differing, its worst row, vector equality at 1.11, showed nothing timed alone, and the workloads never used for tuning stayed within 4%, the longest within 1%. **What is left against C is now mostly not the JIT's:** spectral norm with its conversions and literals named by hand takes 0.0079 against C's 0.0074 and 0.0138 as written, and clang merges the relaxation's 5 checks into 2 and vectorises most of its loop. Linux x86-64 was not timed; it has the same four registers as Windows.
- **Rejected: testing a loop's condition at its bottom** (same conditions), by repeating a head's word test at each `again`, as C does. On arm64 3% on the relaxation and nothing elsewhere. On Windows, a build with it took 0.053 on the relaxation against 0.058, and no other program differed. About 30 lines for one row.
- **Rejected: a shift for multiplying by a power of two.** It changed no program's time.
- **Rejected: sorting names by depth in the builder alone.** 7% on the tracer and nothing elsewhere, as kept memory still got no registers.
- **Later, words before kept memory at the last registers, on arm64 only** (2026-11-08): under "Kept memory for eight parameters on arm64", in the Datalog section.
- **Rejected: removing checks that can be proved unnecessary.** With no check at all on these accesses, measured only as a bound, the relaxation took 0.0297 against 0.0442, N bodies 0.0013 against 0.0016, matrix multiplication 0.0357 against 0.0416 and the tracer 0.420 against 0.436, and the others did not move. An analysis would get part of that, for more machinery than all of the above. **C with a check per access is no measure of a check:** it took 0.0259 on the relaxation against 0.0224 without, which looked as if checks cost nothing, but clang had merged them.
- **Not tried: SIMD.** Without clang's vectorisation, C takes the relaxation from 0.0224 to 0.0265 and N bodies from 0.0011 to 0.0014, and matrix multiplication does not move. SLJIT has no float SIMD arithmetic, so it would mean encodings per architecture and a new kind of register.
- **macOS sanitizers** (2026-11-05): `(memory.alloc -1)`, which tests that an impossible size raises, reached AddressSanitizer's `calloc` on macOS, which aborts rather than returning NULL. `make test-san` now sets `allocator_may_return_null=1` for those suites.
- **Rejected for now: an unchecked mode.** The checks are 0.52 ns of a read in the tightest loop. No real program has shown it matters.
- **Rejected: writing them in Shen.** Only `bit-not`, `rotate32` and `bswap32` could move, freeing about 21 of 230 lines of C. `popcount`,
  `clz` and `ctz` take 9 to 11 ns against 2, and `bytes->string` built with `cn` is quadratic, about 64,000 times slower at 64 KB.

## What a review of the libraries found (2026-11-22, Apple M3 Max, against main f219b198)

An outside review of `lib/` listed about 60 findings, each with a fix. Each was checked against the code, and
reproduced where it could be: about a third held as written, a third in part, and the rest were wrong, unreachable, or
not worth their code. The commits after f219b198 fix what held, each with a test that failed before it, where one can
run on macOS. What they measured:

- **One IPv4 header writer.** `net-ipv4.write-header` is a tail call to `write-header-ttl` with 64, and UDP's send
  makes one call with 1 or 64. 20 M header writes took 1.124 s against 1.114 s, 0.5 ns more each for the call and the
  TTL's range check; 5 M UDP sends and receives took 1.20 to 1.23 s either way. Kept for the code it removes.

- **Ref conflicts.** `set-ref!` checked a ref against every other under its lock, through `git.refs`, which reads,
  sorts and walks them all; the lock's directories were made first, so a refused `refs/heads/a/b` left `refs/heads/a/`
  empty, and that blocked `a` for good. It now checks only the ref's proper prefixes, loose or packed, and the refs
  below it, once before the lock and again under it, and removes empty directories where the ref goes, as Git does.
  With 10,000, 20,000 and 40,000 packed refs, `set-ref!` of a loose branch took 0.034, 0.066 and 0.137 s, medians of
  nine in three processes alternated with the old code, where it took 0.061, 0.127 and 0.266. What is left is parsing
  `packed-refs` for each check, 0.07 s at 40,000, which reading a packed ref's value costs too.

- **Strings read in place.** The library's byte order, `bytes<`, which sorts every index, tree and ref list, copied
  both strings with `shen-jit.string->bytes` and read them through checked views, and `prefix?`, `suffix?`, `after`,
  `before`, `size` and `nth-byte` copied theirs too. They now read the strings with `shen-jit.u8`,
  `shen-jit.bytes-length` and `shen-jit.bytes->string`, which take strings as read-only memory, in fewer lines.
  Medians of nine runs, three processes each alternated with the old code: sorting 200,000 paths of the form
  `src/moduleN/subN/file-N.c` with `order-by` took 0.170 s where it took 1.358; on a repository of 50,000 files in 500
  directories, `committed-index` of HEAD took 0.106 s where it took 0.357, `status-records` with `git.no` 0.622 s
  where it took 0.898, and with `git.normal` 1.340 s where it took 1.613. The machine was not quiet, so the numbers
  are noisy.

- **Joining text.** `join-text` was right-recursive with `cn`, so each piece copied all that followed it, and deleting
  a packed ref, which joins the lines of `packed-refs` that remain, was quadratic. It now appends the pieces to a
  `buffer.builder`. With 10,000, 20,000 and 40,000 packed refs, `delete-ref!` of a packed tag took 0.017, 0.034 and
  0.068 s, medians of nine in three processes alternated with the old code, where it took 0.46, 1.81 and 7.11.

- **One split per commit in a log.** `log-record` split a commit's body into lines for its subject and parents, and
  `one-header` split it again to find the committer. `one-header` now hands its lines to `one-header-line`, which
  `log-record` calls with the lines it has. A warm `each-commit` over a linear history of 50,000 commits, in one pack,
  took 0.067 s, medians of fifteen in three processes alternated: 0.110 on main, and 0.094 with the strings read in
  place and the one-pass join but without this.

- **One walk of HEAD's history in a merge.** `merge!` first looks for HEAD among the other commit's ancestors and for
  that commit among HEAD's, each walk stopping at its goal, so a fast-forward and a merge already made stay cheap;
  then `merge-bases` walked all of HEAD's ancestors again. The second search, when it fails, has marked exactly those,
  so `merge-bases` now takes its dictionary, and `mark-ancestors` is gone. Marking HEAD's ancestors first and finding
  the bases from them alone, with no searches, was not done: a fast-forward would then walk all of HEAD's history,
  where its search usually stops after the new commits. A merge of two branches over a linear history of 50,000
  commits, cold, in one process each, took 0.466 s, medians of five alternated: 0.569 on main, and 0.531 with the
  day's earlier changes but not this.

- **Streamed literals byte by byte.** A literal of several bytes has one bounds check, on its last byte; read from a
  reader, that check waited for all of them before comparing the first, so a short malformed HTTP request waited out
  its deadline. The stream's rewrite now checks and compares each byte in turn, and a complete parse's code is
  unchanged. A first version nested each byte's test inside the last: `http.read-request` of a ten-field head from an
  in-memory reader took 2.740 µs against main's 2.694. The chain kept, one test after another, takes 2.703 against
  2.715, and `http.parse-request` 1.943 against 1.955 (medians of 9, alternated).

- **A UTF-8 sequence checked byte by byte.** JSON's `<sequence>` read a lead byte's continuation bytes before testing
  the lead byte, so a stream ending in one waited for input. The tests now come first. `json.decode` of 728 KB of
  multi-byte strings took 3.86 ms against main's 3.93, and `json.read` of it 4.39 against 4.31, with the code shifted
  by three unrelated definitions 3.92 against 4.01 and 4.43 against 4.37: within where the code lies.

- **A cursor over a keyed relation's merges.** When its component is done, a relation of one tuple a key is made again
  from its live tuples, each with the merge it came in (`compact-h`), and that merge was found by reading the list of
  merges from its start for every tuple: compaction cost the tuples times the rounds, most of a shortest-path run. The
  list is now a cursor that moves on with the position, as is `datalog.explain`'s reading of it (`with-merges`). The
  docs' `shortest` program on an N by N grid, weights 1 to 5, medians in alternation with main: 150 by 150 (89,400
  edges, 299 rounds) took 0.32 s where it took 0.90, and 300 by 300 (358,800 edges, 599 rounds) 3.73 s where it took
  12.23. `make bench-datalog` is unchanged: none of its workloads keeps one tuple a key.

- **An add's facts in front.** `datalog.add` appended its facts to all those a database keeps, copying the list, and a
  demand database's later query of a pattern is an add of one seed fact, so each query copied every fact. The new
  facts go in front, which can change only which tuple a `choice` fed by facts keeps after its component is evaluated
  again, which the guide leaves open. Over 810,000 facts, 200 queries of distinct keys on a demand database took
  0.0127 s where they took 0.260, and 50 adds of one fact to a run 0.066 s where they took 0.111 (medians of 5,
  alternated).

- **Strings by byte index.** `tlstr` copies the rest of a string, so checking that a field needs no quotes or holds no
  tab, doubling quotes, comparing strings for `datalog.sorted`, `strlen` and `substr` were quadratic in a string's
  length. They read bytes in place now, in about as many lines. On 200,000 tuples of two paths of 25 to 37 bytes,
  `relation->bytes` took 0.085 s as tsv and 0.092 as csv, where it took 0.272 and 0.291, `datalog.sorted` 0.684 s
  where it took 2.440, and a run of `strlen` and `substr` rules 0.073 s where it took 0.164 (medians, alternated).

Left out, and why:

- A child's and its pipes' pointers left live after a failed spawn: nothing reaches them, so there is no use after
  free. Busy flags left set when a process cleanup raises: only running out of memory raises there.
- `strerror` across isolates: known error numbers give constant strings, so at worst a message is garbled. Pointer
  kinds in the Tree-sitter adapter and bounds in the TUN adapter: only the libraries' own code calls them.
- EOPNOTSUPP in the Linux rename fallback: the kernel reports an unsupported rename flag as EINVAL.
- On Windows, a dotted program name tried as it is, which would run the `npm` script beside `npm.cmd`; `path_at`
  reading past its base, which is always a full path; `\\?\Volume` prefixes from `fs.real-path`, not what Windows
  gives for a DOS name as far as can be told here; and `fs.getenv`'s ANSI, which the guide states.
- In `mmap`, one `open(O_RDWR|O_CREAT|O_TRUNC)`, whose flags differ by platform and which is variadic; `O_CLOEXEC`,
  as the process library closes inherited descriptors itself; and a mapping lost when its pointer cannot be made,
  which only running out of memory does. The same for `getaddrinfo`'s list in `socket`.
- A socket wait charged a whole slice for EINTR: only Ctrl-C and the profiler's signal interrupt one. Handle
  accounting across an image: at most one collection more.
- One copy less in `feed-write`: about 3% on a 32 MB `cat`, for a change to the adapter's interface.
- Reads out of bounds through `buffer.make` and in HyperLogLog: every access is checked and raises. A native handler
  label reached by falling through: it reads a valid exception, so it is meaningless, not unsafe.
- A stream's end reported before an earlier `require` failure: the documented design. Closing a source that another
  response holds active: that needs a callback to come back in, and the fix proposed would stop closing fresh
  sources.
- `udp.store-inbox`'s MTU check: reassembly is already capped at the link MTU. `ssm6?` as FF3x::/96: RFC 4607
  reserves FF3x::/32. One segment after a repeated SYN: RFC 5681 requires it. A reset for a bad ACK in SYN-RECEIVED:
  a peer made alone has no listener to send it. DHCP options of the wrong length: each reads as absent, which is
  safe. Bitmaps in the fragment tables: a few hundred bytes, on no per-packet path.
- Datalog: aggregates sharing a variable's name, a documented rule with a clear error; `*fresh*`, which is bounded;
  word registers in nested scans and one native insert loop for four, whose registers were fitted to the 16 there
  are; and one fixpoint for `ready-h` and `close-h`, which would need a function argument and read worse.
- Git: whitespace after empty quotes, which Git keeps too; no prune after a concurrent change, which would leave
  directories; `refs/remotes/origin/<branch>` in a clone, as documented; `merge-by`'s recursion, as 1M entries sort
  in 0.29 s and the stack grows to 1 GiB; re-sorting the log's frontier, about one commit; and a lazy ignore memo,
  `diff-split`'s append and one skip-worktree test, which gain nothing.

## Where the libraries' work goes (2026-12-03, Apple M3 Max at load 2 to 3.7, against main 37c37fdb)

Workloads people run, sampled with `sample` every millisecond under `SHEN_JIT_PERF_MAP`, self time by function from
`tests/bench/profile.py`, summed over the runs:

- **The kernel's test suite,** ten runs: flat. Copying 8%, then the typechecker, the kernel's compiler and the lowerer,
  none above 6%. Nothing to aim at.
- **`make bench-datalog`'s first program:** 87% in `element?` and `=` under `datalog.run-naive`, the plain evaluator
  the benchmark runs beside the others, which is meant to stay simple. The joins themselves are native and small.
- **A change map** (`tools/change-map-gather.shenmod`, 3775df53 to 7ae02b9a): the gatherer waits on its children 90%
  of the time; they load and lower libraries, the work the kernel's suite measures.
- **JSON,** 430 KB of objects decoded and encoded 300 times: encoding took 2.8 times as long as decoding, 8.3 against
  2.9 ms, `buffer.check` 13.7% of it and the builder's appends a quarter. Below.
- **`shen-git diff HEAD~200 HEAD`:** 83% in Myers' snake loops: under "Local Git repositories", with a file added or deleted whole searched no more and only the lines both sides have searched, the diff of 300 commits takes an eighth of the time.
- **The `sqlite-http` example** under one client keeping its connection, a read, an increment and the list of 100
  counters in turn: the list's JSON is most of the server's work, and the `Date` header's `shen.mod` 2%, a tenth of
  a small response's. Below.
- **`tests/bench/profile.py` read the report's totals as part of the tree.** Where a function is five calls deep in
  itself, `sample` adds "Total number in stack" before "Sort by top of stack", with each such function's count over
  every level, and the script took those lines for nodes: the kernel's suite read 41% in `equal_pairs`, one run 408%,
  where it had 3 samples of 63. The tree now ends at whichever comes first.
- **A builder writes its own storage unchecked.** `append-byte!` wrote with `u8->`, `append!` with `copy-into!`,
  and `builder-reserve` took its view's `length`, each checking a view the builder made with `new` and keeps to
  itself until `finish`, three to four checks for each byte or view appended. They use `unchecked-length`,
  `unchecked-u8->` and `unchecked-copy-into!` now, beside the accessors in the buffer module; the byte and the
  appended view are still checked. Encoding the 430 KB, three rounds alternated against main's `lib/`: 8.23 to
  8.53 → 5.54 to 5.65 ms, decoding 2.9 both. The `sqlite-http` example's list of 100 counters, 20,000 requests over
  one kept connection, three rounds alternated: 2.96 to 3.06 → 2.50 to 2.54 s of the server's CPU, 16% less, and
  3.76 to 3.88 → 3.29 to 3.38 s for the client. Every builder gains: JSON, HTTP's heads and bodies,
  Git's quoting.
  - **Primitives in the builder,** `shen-jit.u8!` and `shen-jit.copy-bytes` on the view's fields: 5.32 to 5.46 ms,
    4% less, but the module keeps primitives in its accessors, and the builder calls those.
  - **Rejected: `u8->`, `length` and `copy-into!` written over the unchecked three,** one definition of each
    primitive's use. Called from untyped code, each took longer, as it read the view's start twice and passed two
    more inlining guards: `u8->` 7.2 to 7.5 → 7.8 to 8.0 ns, `length` 4.5 to 4.7 → 4.8 to 4.9, a 64-byte
    `copy-into!` 28.9 to 29.4 → 31.2 to 31.6, and a typed loop calling `u8->` 7.4 to 7.6 → 8.2 to 8.3.
- **JSON reads a string's bytes where they are** (2026-12-03, Apple M3 Max at load 3.7 to 4.1, against main
  81bf6e8d with its `lib/`). `emit-string` copied each string with `shen-jit.string->bytes` to scan it as a view,
  and `put-text` each literal with `buffer.from-string`: the copy, its allocation and zeroing took about a sixth of
  encoding, and `scan-utf8-width`, called for every byte though nearly all are ASCII, 6%. A new
  `buffer.append-string!` appends a string's bytes from one byte offset to another, by `shen-jit.copy-bytes`,
  which reads a string as it reads bytes; `emit-string` scans the string itself, an ASCII byte stepped over in the
  loop, and appends its runs so. 24,000 members encoded, five rounds alternated: 19.5 to 19.9 → 14.5 to 14.6 ms.
- **The builder tests for room where it appends** (2026-12-03, Apple M3 Max at load 3.7 to 4.4, against main
  4a681e13 with its `lib/`). Each append called `builder-reserve` to make room, though there nearly always is some.
  The test is now a body small enough to inline, and the growth a definition of its own, `builder-grow`. Two million
  appends, two rounds alternated: `append-byte!` 7.8 to 8.1 → 7.1 to 7.2 ns, a two-byte `append-string!` 14.3 to
  15.1 → 13.2 to 13.9; JSON's 24,000 members encoded, three rounds: 14.3 to 14.4 → 13.5 to 13.7 ms.
  - **Rejected: fewer appends in JSON,** a member's punctuation appended as one string where it is next to more:
    `,"` before a key, `":` after it, `":"` where a string value follows. 14.4 to 14.5 → 14.6 to 14.7 ms: an
    `append-string!` of two bytes takes as long as two `append-byte!`, 14 ns, as its copy is a call to C.
- **An object's keys compared while it has few** (2026-12-03, Apple M3 Max at load 4.1 to 4.4, against main
  00899884 with its `lib/`). Decoding and encoding made a dictionary of 8 for each object to refuse a key seen twice,
  and hashed each key into it. A key set is now a list of up to 8 keys, each new one compared with those, and a
  dictionary past that. Three rounds alternated, 6,000 objects of 4 members: encoding 13.7 to 14.0 → 11.8 to 11.9
  ms, decoding 3.00 to 3.07 → 2.44 to 2.48; 600 objects of 40 members, where the 8 go into a dictionary: encoding
  4.04 to 4.18 both, decoding 3.51 to 3.58 → 3.55 to 3.62.
- **`copy-bytes` without the dispatcher** (2026-12-03, Apple M3 Max at load 2.4 to 2.9, against main 65052635). The
  JIT sent every `shen-jit.copy-bytes` to `sj_primitive`: the dispatch, both operands' memory found again in C, and
  `memmove`, 6 to 9 ns for a few bytes, so that a two-byte `append-string!` took as long as two `append-byte!`. It
  now tests both operands as a byte store and a byte read do, a string or a pointer with a length among them, and the
  starts and the count as fixnums that fit, and calls `memmove` as a leaf, as `cn` calls its copy; anything else
  takes the slow path, which raises as before. Two million copies: 2 and 16 bytes 6.1 to 9.5 → 2.9 to 4.7 ns, 1,024
  bytes 18.2 → 14.4; a two-byte `append-string!` 12.7 to 13.0 → 9.6 to 9.9 ns; JSON's 6,000 objects, three rounds
  alternated: encoding 11.2 to 11.5 → 10.4 to 10.6 ms, decoding level at 2.28 to 2.32.
- **A member's punctuation in one append, after all** (2026-12-03, Apple M3 Max at load 3.5, against main c6dfee00).
  Rejected earlier the same day, when a two-byte `append-string!` took as long as two `append-byte!`; with
  `copy-bytes` a leaf call it takes 9.8 ns against 13.4. `,"` goes out before a key, `":` after it, or `":"` where a
  string value follows, which then ends with its own closing quote: `emit-string-run` takes the text that closes the
  run. The output is the same. 6,000 objects of four members, five rounds alternated: encoding 10.61 to 10.82 → 10.16
  to 10.31 ms.
- **A string's plain run by `bytes.span`** (2026-12-05, Apple M3 Max, against main 9057dd23 with its `lib/`).
  `emit-string-run` tested a byte at a time for one to escape or past ASCII; one `bytes.span` over the class of
  the rest now finds it, as the decoder's `bytes.find` finds an escape. 3,000 objects of three members, best of
  15, three rounds alternated: a string of 210 ASCII bytes 2.56 to 2.59 → 1.17 to 1.18 ms, of 192 with accents
  2.58 to 2.60 → 2.18 to 2.22, of 3 bytes 1.10 both; of 140 with a quote or backslash in every five, so that
  each run is a byte, 6.34 to 6.43 → 6.54 to 6.64, a call to `span` for each.
  - **Not done: UTF-8 by the decoder's `<utf8>` rule,** in place of `scan-utf8-width`, JSON's second table of
    it. `grammar` runs a rule over a whole range only, and a sequence ends inside one.
- **A number token checked where it is** (2026-12-05, Apple M3 Max, against main 7e4ef3e9 with its `lib/`).
  `json.number` copied each token into a view to parse it, and `json.integer` copied it again to read its digits;
  `grammar.parse-range` parses the string in place, and the digits are read from it. 20,000 tokens, best of 15,
  three rounds alternated: `json.integer` 1.49 to 1.55 → 1.06 to 1.08 ms, decoding their array and reading each
  3.80 to 3.85 → 2.95 to 3.02, encoding them 1.34 to 1.40 → 1.06 to 1.07; 20,000 floats encoded 13.8 to 14.0 →
  13.5 to 13.6, most of it `str`.
- **Rejected: a view whole from when it is made, and a `check` of only what can change.** `check` tests that it has
  a view, that its storage is not a string, that a pointer is not closed and that the storage reaches the view's end.
  None of it guards memory: the byte primitives test the storage's type and bounds at each access, and a closed
  pointer's length is 0. Typed code's types prove the first. `make`, `wrap` and `slice` could test the storage once,
  as neither a view nor the length of bytes or a pointer changes but on closing, and `check` test only the view and a
  closed pointer. From untyped code, `u8->` 7.2 to 8.0 → 6.0 to 6.3 ns, `length` 4.6 to 4.8 → 3.3 to 3.7,
  `cursor.read` 11.2 to 12.2 → 10.1 to 10.5, a 64-byte `copy-into!` 29 to 31 → 27.5 to 28.3; JSON, the `sqlite-http`
  list (2.46 to 2.52 s of the server's CPU both) and `shen-git log`, `status` and `ls-tree -r` did not move. And typed
  loops over views lost their registers: the lowerer gives a typed definition an inline body only where its code
  computes in registers (`inline-of`), which `check` did through its test of the length alone, so the loop called
  `buffer.u8` again. Dropping only the string test kept them, and gained nothing. Taking it would need such a body
  for every typed definition that only tests and raises, for a gain no workload shows.
- **The `Date` header by fixnum division.** `http.date-value` found a date's parts with the kernel's `shen.mod`, which
  makes a list of doubled divisors and subtracts them, and `leap?` asked it for each year from 1970. With
  `fxquotient` and `fxremainder`: 3.45 to 3.57 → 0.60 to 0.61 µs a date, the same dates from 1970 to 9999. The
  `sqlite-http` example's 20,000 reads of one counter over kept connections, after the same seeding and 500 lists,
  three rounds alternated: 0.80 to 0.83 → 0.74 s of the server's CPU, a tenth less.
- **A large object's keys in a tree, not a dictionary** (2026-12-26, Apple M3 Max at load 2 to 4, against main
  886d366a with its `lib/`). Dictionaries hash with a fixed function, so keys can be chosen to fall in one bucket:
  8-byte keys with 17 equal hash bits made `json.parse` quadratic, 20,000 of them 1.24 s and 40,000, half a
  megabyte, 4.7 s. Past 256 keys the key set now moves to a crit-bit tree, whose paths are bounded by the bits of a
  key: 9.0 and 18 ms, as for other keys, and 75,000 34 to 40 ms. 300 objects of 256 colliding keys, the worst for
  the dictionary that is left, took 71 ms, against 12 for other keys.
  - **Cost:** objects past 256 keys take about twice as long, 24,000 keys decoded in 3.8 → 7.3 to 7.5 ms. Smaller
    ones are level: 6,000 objects of 4 members, 2,000 of 12 and 600 of 40, two rounds alternated.
  - **Rejected: the tree from the ninth key on.** Decoding objects of 12 to 40 keys took 27 to 30% longer.
  - **Rejected: a seed for every dictionary.** The order of `shen.dict-fold` would change from run to run, and
    images hold symbols' hashes. A random prefix for each key is no defence either: XXH3 adds up its 16-byte
    blocks at middle lengths, so keys that collide without the prefix can still collide with it.

## Not tried yet

- **True parallelism.** `thread` is real threads, one at a time; parallelism is the more advanced case, for later. It needs allocation
  per thread, a stop-the-world handshake and locks around symbols, the JIT and dictionaries.
- **Waiting without the lock on files other than stdin.** A blocking read of a FIFO holds the lock, and Ctrl-C does not end it.
- **Built-in line editing:** vendoring `linenoise` (about 1,200 lines, POSIX only), used only when stdin is a terminal.
- **Backtraces:** a setting that captures at every raise, arguments in the output, and source positions, which means threading locations
  from the reader through the kernel's compiler.
- **A sampling profiler on Windows,** which could attribute about 6% of the kernel test suite that remains unexplained there.
- **Other platforms:** Windows on arm64 (SLJIT supports it; no machine yet), other architectures, and a static musl build.
- **Windows tests:** CLI cases for `\` paths and `PATH`, and non-ASCII text at the console.
