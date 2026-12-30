# Threads, isolates, shared storage and parallel execution

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

Times are from an Apple M3 Max under macOS unless an entry names another machine. "The Ryzen VM" is a Hyper-V virtual
machine on a Ryzen 5 5600X with Ubuntu 20.04, gcc 9.4 and glibc 2.31. A bare ratio is new time over old time.

## Threads

- **Real threads under one global lock (2026-11-04).** Programs written for Shen/Scheme call `thread`, which is Chez's
  `fork-thread`, as in `(thread (freeze (tk.event-loop)))`, and failed here with an undefined function. We started with
  the simple case: one thread runs at a time, which gives concurrency for work that waits and no speed-up from more
  cores. Join, mutexes and channels are left out, as in Shen/Scheme. `thread` is defined after sealing ends, so that
  programs may define their own.
- **No measurable cost until the first thread.** Each thread's guest stack and handlers are swapped into the VM's fields
  at a switch, so emitted code and hot paths do not change. Against the build before: benchmark campaign 0.997, workloads
  outside the benchmarks 1.00. About 355 lines in all, against an estimate of 120 to 200.
- **Loop checks are needed once threads exist.** A 10 ms ticker asks the way Ctrl-C does, and a thread gives way at a
  frame or loop check, or while it waits on stdin. Without loop checks a spin-wait on a global would hold the lock for
  ever, so the first thread has all code compile again with them. On the Ryzen VM an empty loop then takes 0.54 ns
  against 0.43, and building short lists 1.08 times as long.
- **`exit` could hang:** it flushes every stream, and waits on one that another thread is blocked reading. With threads
  the process flushes what was written and calls `_exit`, so `SHEN_JIT_STATS` prints nothing then.
- **A release woke the whole queue (2026-11-07, Apple M3 Max, against the build before).** Waiters sleep on one of 16
  condition variables, by ticket, in place of one that every release broadcast to. Threads waiting on a socket take the
  lock 10 times a second, so this grew much faster than their number. CPU seconds during a 6 s wait, old then new:
  100 threads 0.56, 0.29; 300 threads 2.25, 1.60; 1000 threads 595, killed at 40 s without finishing, then 21, finishing
  in 6.2 s. Handoffs did not change: 4 threads polling 50000 times each 0.57 to 0.60 s, 0.58 to 0.59 s; 4 busy threads
  under the ticker 0.51 s, 0.52 to 0.53 s. 1024 variables did no better than 16 (1024 then 16: 300 threads 1.25, 1.39;
  1000 threads 23.4, 21.5), so collisions are not what is left at 1000. What is left there is 10000 lock round trips a
  second, which we did not take further, as 1000 idle threads is not the frequent case. Longer poll slices would cut it,
  and would slow the response to Ctrl-C.
- **A closed pipe ended the process (2026-11-07).** SIGPIPE was at its default, so `write-byte` to a pipe nobody read
  died with status 141, and only sockets avoided it, with their own flags. A review of an I/O library found this, as its
  contract promises an error. It now has a handler that does nothing, set at startup, and the write fails and raises.
  `SIG_IGN` was rejected: an ignored signal stays ignored across exec, so a child such as `yes | head` would see EPIPE, and
  every spawn would have to reset it. A handler is reset by exec, as a test checks. Dying quietly when the uncaught error
  is a broken stdout was left out: `| head` now prints one error and exits with status 1, as Python does, and that
  would take a special case at the top level. The flags in `lib/socket.shen` are now redundant, and stay until someone
  changes that file.
- **Not changed: a loop already running when the first thread starts (2026-11-10).** It keeps the code compiled
  without loop checks, so a call that starts the first thread and then spins on it never gives way, and hangs, where
  Shen/Scheme finishes. Compiling the checks in from the start would cost every program without threads what they
  cost with them, as above; patching the jumps of running code would mean recording every loop's back edge. The
  guide says to start a thread before such a loop, or to spin in a function called after.
- **A backtrace shared by every thread (2026-11-10).** A thread kept its handlers, roots and, since that morning, its
  exception, but `vm->trace` was one for all, and a trace is not captured over another: once one thread's error had
  one, every later thread's error showed it. A thread keeps its own now, as it keeps its exception.

- **Removed (2026-11-12),** with isolates in its place, which run in parallel (design D). Nothing in the runtime
  swaps a thread's stack, handlers and roots any more, collections scan one stack, and the ticker and `PREEMPT` are
  gone, with `thread.c`'s 355 lines; what stayed of it, the C stack bounds and leaving with `_exit` while other
  threads may be blocked on a stream, moved to `isolate.c`. A `blocking` foreign call no longer copies its byte
  buffers, as nothing else moves the heap during it. Until isolates serve HTTP connections, the listener serves
  them one at a time, in the program that calls `http.run`, until a handler stops it. Tests that ran a peer in a
  thread take turns instead, a loopback connection waiting in the listen backlog and a short message in the socket,
  or run the peer in an isolate where waiting is the point, as for an 8 MB send; those that had another thread collect
  while C waited were dropped, as no other thread collects an isolate's heap.
  Against the build with isolates, alternating, the benchmark suite's geometric means were 0.99 and 1.00 over two
  rounds; `make test-libs` took 39 s against 92 s, the worker suites gone.

## Structured workers (2026-11-08 to 2026-11-10, Apple M3 Max)

Parallel Datalog queries, as fork/join over a relation split in shards, with the whole lookup relation in each.
8000 facts give 2,208,520 pairs; warm medians of three shuffled rounds.

- **Rejected: processes supervised from Python** (2026-11-08). 393 ms sequentially, 397, 338 and 321 ms with 1, 2
  and 4 workers: evaluation scaled, but turning the results into Python values took most of the time.
- **Processes under a Shen parent, over nonblocking pipes** (2026-11-08). 94 ms sequentially, 97, 49 and 28 ms with
  1, 2 and 4 workers; a cold scope of 4 workers 44 ms against 104 locally. Kept as the baseline, not as code.
- **A runtime per OS thread** (2026-11-09). 4 workers 28.15 ms, against 93.81 sequentially and 27.44 with 4
  processes; starting a scope 4.34 ms against 6.01. No clear warm advantage over processes. Making it possible
  moved the equality depth, the JIT's slow-primitive flag and the list of deleted C roots out of process globals.
- **One read-only index shared by all workers** (2026-11-09). An 18 MiB graph index and 65536 queries: 4 workers
  sharing it 3.42 times serial throughput warm and 1.74 times over a whole scope, at a peak of 102 MiB against 174
  MiB with a private copy each. Small jobs are faster serially. This is what threads give over processes. The view
  has a type of its own, as a pointer type would let it become writable; a byte read tests for it only after the
  test for a pointer has missed, so ordinary reads keep their path. Adding the type to `obj_words`'s switch made
  `=` on trees 1.25 to 1.35 times as slow, by where the compiled comparator's code fell, which the equality change
  under "Equality" fixed and more.
- **Single-threaded cost** (2026-11-10, against main's lowered-node walker fix). Three interleaved rounds give
  a 1.004 geometric mean worker/main time over 98 rows. Numeric and nested-tree equality span 0.961-1.040 and
  0.980-1.043 across 32/64-byte C function alignment and 0/5/32 unrelated Shen definitions compiled first;
  independent workloads span 0.974-1.052, excluding startup. Results remain workload and placement dependent.
- **Supported range:** 1-64 workers. Core/library and normal/stress worker checks pass on macOS arm64,
  Linux x86-64 and Windows x86-64, with static Linux worker checks, both bootstrap hosts and a full 64-worker
  scope. Worker, map and codec suites pass ThreadSanitizer and Rosetta; 20,882,371 differential checks find
  no primitive failures.
- **Not kept from the experiment:** a barrier, primitives for timing, thread CPU time and counts, which only the
  benchmarks used, and reading the shared input by index, which the view replaced; 6 primitives remain.
- **Source-deps batches** (2026-11-09). The call graph of the runtime's own C, exported once as integer indexes in
  the shared buffer, 4096 reach and impact queries: 4.211 ms sequentially and 1.967 ms with 4 workers warm, but
  8.133 and 7.253 ms per batch with the export and a scope of four batches. Writing the report outweighs both, so
  the CLI stays sequential by default. The indexes beat the recursive Datalog walk on their own, apart from threads.
  Byte and value reports agree with sequential execution at 32 and 64 workers. Each child's heap cap is at least
  64 MiB so the application image fits; the 64-worker maximum therefore has 4 GiB of configured child capacity.
  Contiguous shards are this workload's limit: interleaving the same uneven queries took 4 workers from 2.592 to
  1.072 ms. **Rejected for now:** scheduling smaller jobs, which this balanced workload does not need.
- **`parallel.map` over copied values** (2026-11-09, 2026-11-10). 16 coarse jobs 16.053 ms sequentially and 4.528
  ms with 4 workers, 16.098 and 5.791 ms per batch over a scope of four. The first codec wrote each number through
  a temporary buffer view, 78,475 of them per result: writing into one buffer the encoder owns took encoding a
  real result from 10.001 to 1.225 ms, and 4 workers on the source-deps queries from 8.527 to 3.912 ms warm, still
  above packed bytes, which that example's CLI keeps.

- **Removed (2026-11-12),** with `parallel.map`, parallel Datalog and the `source-deps` example's batches over them,
  to come back over isolates: `worker.c`'s 447 lines, six primitives, the shared view's object type and its two
  branches in the JIT's byte paths, three libraries and their tests and page.

## Isolates (2026-11-12, Apple M3 Max with 16 cores, against foreign functions in the program space)

Step 3 of design D: isolates on OS threads over the builder's program, spawned by name, with one copier for
arguments and messages, channels, `receive-any`, monitors, `kill`, the compile lock, installs by rendezvous, and
publication hooks, which the grammar library uses. About 1,310 lines in `isolate.c`, comments included, and 350
elsewhere, against an estimate of 850 in all.

- **Parallel work:** `fib 32` eight times took 105 to 122 ms in sequence, 13 to 15 ms in one isolate, and 15 to 18 ms
  in eight at once, with the machine at a load of 3.
- **Messages:** a small message there and back 3.4 to 4.1 µs; a list of 40,000 elements, numbers, strings and reals,
  there and back 3.1 to 3.4 ms.
- **Spawning:** a spawn with a reply and the isolate's end first took 285 to 311 µs, nearly all in reserving and
  releasing three 64 GiB heap regions: alone, reserving, touching and releasing 192 GiB took 202 µs, and 24 GiB 32 µs.
  An isolate reserves 8 GiB a region, and the whole took 42 to 48 µs. What is left is mostly address space, clearing a
  new stack and global slots, and starting a thread. **Not tried:** keeping ended contexts for new isolates.
- **Channels:** a profile of 200,000 spawns, each leaving its reply channel open, showed the search for a free slot,
  linear then. A free list replaced it. Such channels stay until their receiver ends, as the spec says; freeing a
  channel once its receive endpoint is dropped would need the collector to track endpoints, as it tracks files.
- **Defining beside isolates:** 200 definitions took 4.8 ms beside four busy isolates and 0.7 ms alone, about 20 µs a
  rendezvous.
- **Without isolates,** nothing in emitted code changes: the growth stub compares one more value, and compiling at a
  first call takes a lock only once isolates exist. Benchmark suite, alternating with the build before, geometric
  means 1.01 and 1.00 over two rounds, a 1.20 on one compile-pipeline row in the first round reading 1.01 in the second.
- **Deadlocks found before running:** an isolate waiting for the compile lock, which the builder holds for a whole
  rendezvous, counted as running, so the builder would wait for it for ever; it now waits inside a blocking region,
  and the lock is recursive, as the builder collects while it holds it. An isolate starting during a rendezvous counted
  as running too; it is counted from its first turn. An isolate clearing its interrupt just as the builder set it could
  keep the limit the builder cleared, and frame checks would miss it, so the builder asks again every millisecond.
- **The fix-up:** a name published while an isolate holds its own symbol for it must not give that isolate two symbols.
  The isolate collects once with the fix-up on before anything published can reach it: at its next safe point, and as
  it receives or interns, which may collect anyway.
- **Handles print themselves:** an endpoint or isolate is an absvector whose first element is a tag. With the
  primitive's name as a tag, printing one failed, as the printer calls an absvector's first element when it names a
  function; the tags are now port functions that print them.
- **A bug on the way:** a collection raised the count of function cells to cover cell 0, the reserved one, even in a VM
  that had made none, and its next collection read a chunk that did not exist; `test_runtime` caught it.
- **Checks:** 34 cases, 20 runs in a row, under a collection at every allocation (10 s), and under ThreadSanitizer,
  which reports only the builder's writes of an isolate's interrupt and limit, the protocol Ctrl-C and the thread
  ticker use.
- **Rejected: letting `(fn F)` cross.** Made in the builder, it is a closure compiled into the builder's heap, which
  the spec had crossing by pointer; that would need the builder's lambda forms in the program space. Passing the name
  is enough, as the isolate gets the function with `fn` itself, so a function crosses by its name.
- **Open:** a definition whose promotion failed stays in the builder's heap, where an isolate must not call it, though
  none of 2,611 does with the libraries loaded.
- **The name:** isolates, as what sets them apart is a heap, globals and a property list of their own, with values
  crossing only as copies or shared immutable data, and the name does not tie them to OS threads. Rejected: process,
  which `lib/process.shen` uses for the operating-system processes it starts, with its own `process.kill` and `make
  test-process`; thread, the name of the global-lock feature they replace, which also suggests a shared heap; worker,
  after the worker scopes they replace; actor, since messages go to channels, not to the isolate; fiber or task, which
  suggest many cheap cooperative ones on one thread, a name kept for that if it ever comes.

## Isolates made simpler (2026-11-12, Apple M3 Max, against the build without threads)

The owner's decisions after step 3 (design D's spec, "Simplifications"), each taking machinery out:

- **The program is fixed while isolates run.** Defining, foreign definitions and arities raise in the builder until
  every other isolate has ended. Gone: the rendezvous, the blocking regions around foreign calls, C's release, stdin
  and the compile lock, the re-asking every millisecond, and the publication counter. Few programs need to define
  beside running isolates; one that does defines first, or waits for its isolates' ends.
- **One table of symbols for every isolate.** At the first spawn the builder's own symbols are published, and from
  then on a new name's symbol is made in the program space under a lock, by whichever isolate interns it; any
  isolate numbers globals under the same lock. Gone: isolates' heap symbols, the fix-up collection, the per-isolate
  dictionary of unnumbered globals with its sweep, and symbols crossing by name. **Cost:** no symbol is freed once
  isolates exist. Two races ThreadSanitizer found in the lock-free lookup, on a test of eight isolates interning
  and numbering 3,000 shared names each: a lookup re-read the empty entry where its probe stopped, which another
  isolate could have filled with a different name, and without ordering; it now returns what the probe read. The
  count of global numbers is read atomically by collections. With those, it reports nothing.
- **`kill` at channel operations only.** A safe-point `kill` would need a loop check compiled into every loop once an
  isolate exists, which cost 0.54 ns against 0.43 an empty loop turn on the Ryzen VM when threads needed it (under
  "Threads"). A killed isolate now raises at its next send or receive, or before it starts, and is woken if it
  waits; `ATTEND` and the recompiling at the first spawn are gone. A bug on the way: `send` checked only while the
  channel was full, so a killed isolate sending into room went on; GC stress showed it.
- **A definition's code holds only what the reader makes.** One holding a vector, closure or other value with no
  syntax is refused rather than left in the builder's heap, where an isolate calling it would have crashed. So
  function cells point only into the program space, and collections no longer scan them. Rejected: copying such
  constants as read-only values, which would have needed the store check on every vector store. Native code's
  `(const E)` follows the same rule.
- **Grammars compile after the form that defines them.** Compiling at the end of the outermost load, decided first,
  fails for a script, which is one load: an isolate it spawns would find loops not compiled, and the builder cannot
  compile beside it. Compiling at definition, during macro expansion, comes before any of the file's functions exist,
  as the kernel expands a whole file before evaluating it, so every guard calling one would lose its table. So a load
  runs functions registered with `shen-jit.after-form` after each form, and the grammar library compiles there the
  loops of rules whose forms have run. No guard in the libraries loses its table; two test grammars whose guards are
  defined after them are now tested in place. Laziness had saved about 10 ms of an 80 ms load of the HTTP and JSON
  libraries, 92 loops.
- **Size and speed:** the runtime lost about 220 lines net, `isolate.c` going from 1,377 to 1,182. Benchmark suite,
  alternating: geometric means 0.99 and 1.00 over two rounds. A spawn with its reply and end 47 to 48 µs against 49
  to 52, a small message's round trip 4.1 µs against 4.2 to 4.3, a 40,000-element list's 3.17 to 3.20 ms against 3.37
  to 3.45.

## The HTTP listener on isolates (2026-11-12, Apple M3 Max with 16 cores, against the listener serving in turn)

Step 4 of design D. `http.run` supervises, in its caller, an isolate for each connection, at most `max-connections`,
given the accepted descriptor, which it alone then uses. A handler goes by name, `f` or `[f Arg ...]`, as closures do
not cross, and stops its server with `(http.stop (http.current-server))`, a copy that holds the supervisor's channel.
The supervisor asks a connection to stop by closing a channel the connection looks at, and kills those left once the
grace has passed. The runtime gained `shen-jit.wait-any`, a wait on several receive endpoints with a time limit that
receives nothing, and `shen-jit.check-kill`, which the I/O library's socket waits call between their slices of
100 ms, so that a kill reaches a connection waiting on its socket. The listener has 387 lines, against 327 over
threads in 0.7 and 233 in turn; `isolate.c` 77 more.

- **Requests:** 64 from 8 Python clients, each on a connection of its own, in milliseconds, three runs each:

  | Handler | In turn | One connection at a time | 8 at once |
  | --- | --- | --- | --- |
  | `GET /health` of the `sqlite-http` example | 9 to 13 | 10 to 15 | 12 to 13 |
  | A handler computing `fib 25`, about 0.5 ms | 35 to 37 | 39 to 41 | 12 to 13 |
  | `POST /counters/x`, a SQLite write | 26 to 29 | 32 to 35 | 75 to 150 |

  A connection costs about 30 µs more, its isolate's spawn. Concurrent writes to one SQLite database wait for each
  other in SQLite's busy handler, which sleeps between its attempts; that is the application's to arrange, with WAL or
  one writer (below). Serving in turn, a client that stalls holds every other back until its own timeout.
- **Found on the way: a supervisor that sleeps when full.** Waiting 50 ms between looks once `max-connections` were
  open, as the listener over threads did, made each request at one connection at a time cost 52 ms, 3.3 s for the 64,
  as the next connection waited for the sleep to end. So the supervisor waits on its channel and the connections'
  monitors with `wait-any`, which returns as soon as one ends or tells, and polls the listener only while there is
  room.
- **Rejected: an acceptor isolate** feeding the supervisor accepted descriptors through a channel, which would let the
  supervisor wait on channels alone and never poll: one more isolate, and the descriptor would cross twice, for no
  gain in latency, as the poll returns as soon as a connection arrives.
- **Rejected: the supervisor in an isolate of its own**, so that `http.listen` returns with the server running, as in
  0.7. `http.state`, `http.stats` and `http.wait` would become requests and replies, and the program beside it could
  not define anyway, as the program is fixed while isolates run.
- **Rejected: counting failures from the monitors' reasons.** A connection that fails would have to end with an error,
  which an isolate prints on stderr; it tells the supervisor's channel once instead, before it ends, so the
  supervisor takes the messages after the ends it has seen.
- **Foreign functions:** their address, found at the first call, is stored and read atomically, as connections in
  several isolates may find it at once; they store the same value.
- **`lib/handle.shen`** counts what its handles hold in globals, unbound in an isolate: it now starts each isolate's
  count from nothing.
- **Known:** a connection killed before its function has started leaves its descriptor open; only a grace of 0 can
  kill one that young.
- **Checks:** 43 listener cases, 15 runs in a row and 24 at once on a loaded machine, and under ThreadSanitizer with
  the 42 isolate cases, which reports nothing. The listener's saved image passes under a collection at every
  allocation. The `sqlite-http` example's test has its stalled connections back.

## A write-ahead log for the `sqlite-http` example (2026-11-12, Apple M3 Max, against the listener on isolates above)

Writes from connections in several isolates had become slower than serving in turn, so the example's database keeps
a write-ahead log. 64 `POST /counters/x` from 8 Python clients, in milliseconds:

| | In turn, rollback journal | Isolates, rollback journal | Isolates, write-ahead log |
| --- | --- | --- | --- |
| One connection at a time | 27 to 30 | 32 to 35 | 18 to 21 |
| 8 at once, ten runs | 26 to 30 | 75 to 150 | 26 to 101, median 46 |

Reads and `GET /health` are unchanged. The example's 32 concurrent increments took 8 ms, against 383.

- **The log must stay open.** Each request opens a connection of its own, and the last connection to close
  checkpoints the log and removes it: alone, a write took 2 ms with the log against 0.32 ms without, and 76 µs once
  another connection held the database. `sqlite3_open` reads nothing, so the connection that the server holds while
  it runs (`counter-app.await`) reads the database once.
- **Rejected: `synchronous=NORMAL`.** It gained nothing measurable, 26 to 101 ms for the 64 at once, for a commit that
  can be lost on a power loss.
- **Left: concurrent writers.** SQLite takes one writer at a time and makes the others retry in its busy handler, which
  sleeps 1 ms or more for a write of 76 µs, hence the spread at 8 at once. The fix is one isolate owning the database,
  to which the others send their writes, which also holds it open; left for later.

## Shared storage (2026-11-13, Apple M3 Max, against the write-ahead log above)

Step 5 of design D: `(shen-jit.share X)` copies `X` into the program space through the copier sends use, where any
isolate reads it by pointer and nothing changes it. A fragment is laid out in one run of the program space, taken
under the lock that guards making symbols there, so any isolate can share; the spec's rule that only the builder may
share data holding its own symbols went with the one table of symbols. 77 lines more in the runtime, and the copier into a
heap and into the program space are one function now.

- **Immutable by a header bit, not a range test.** The spec had every store test whether its address lay in the
  program space: the space's bounds, a subtraction and a comparison on every `address->` and byte store. Bit 7 of a
  header, above the type's four bits (twelve types), marks a shared vector or byte buffer instead. Stores already
  test the header's whole low byte, so a shared one fails that and goes to C, which refuses it; reads test it through
  a mask, now without bit 7, with no more instructions. `absvector?`, which loads one byte, and `=` on two objects,
  which compares headers before calling C, take one instruction more each, and a loop keeping a buffer's base and
  length in registers compares once more on entry. C refuses stores through `is_read_only`, `address->`, Prolog's
  binding vectors and dictionaries, whose entries are pairs that only they change.
- **Cost:** benchmark suite, alternating with the build before, geometric means 1.00 and 0.99, no group outside 0.91
  to 1.04. `absvector read` read 1.07 in one round; alone, alternating four times, 30 million reads of three
  elements took 76 to 77 ms on both, `=` on two equal lists of a vector 29 to 30 against 30 to 32 ms, and 50
  million `absvector?` 49.9 ms on both.
- **Sharing:** a list of 40,000 numbers, strings and reals took 3.2 to 3.4 ms to share. A spawn with it there and back
  took 49 to 56 µs shared, against 6.2 to 6.4 ms copied each way.
- **Found on the way:** `tests/source_reference.py` counts calls outside functions in three of the runtime's files,
  which include `value.h`, so a `_Static_assert` there that the type field stays below the bit counted three times; a
  comment holds the rule instead. Two of the new isolate cases waited for ever on an isolate that had failed, the
  suite's documented way of hanging.
- **Checks:** 54 isolate cases, under a collection at every allocation too, an image that keeps shared data shared,
  and ThreadSanitizer on the cases and on eight isolates sharing 2,000 values each while making new symbols, which
  reports nothing.
- **C may still write into a shared byte buffer it is given:** the FFI's `bytes` has no read-only form, and refusing
  shared buffers there would refuse sending a shared response body to a socket; the documentation says C must not.

## A parallel map, and Tree-sitter in isolates (2026-11-13, Apple M3 Max with 16 cores, against `map`)

First part of step 6 of design D. `lib/parallel.shen` is back with one function, `(parallel.map N F Xs)`: at most `N`
isolates, each mapping `F`, a name or `[F | Args]` as the HTTP listener's handlers are, over a run of `Xs`, with a
channel for its reply and a monitor for its end, so that an isolate ending without a reply raises rather than waits.
105 lines with comments, against 0.7's worker scopes, saved images and value codec. The number of isolates is explicit, as
0.7's worker count was: the runtime has no count of cores, and the right number depends on the work.

- **Speed:** `fib 30` eight times took 35 to 47 ms with `map`, 5.6 to 6.4 ms with 8 isolates and 9.5 to 11.3 ms
  with 4. Incrementing 10,000 numbers took 35 µs with `map` and 0.7 to 1 ms in parallel, copying the runs there and
  back and starting the isolates.
- **Tree-sitter:** a language holds its foreign entry's name, and the library called it through `eval-kl`, which an
  isolate refuses; it calls it with `shen-jit.apply` now, so a language loaded in the builder parses in any isolate,
  each parse making its own parser.
- **Left for later in step 6:** Datalog in isolates, which compiles plans and kernels as it runs and keeps state in
  globals and property lists, and with it parallel Datalog and the `source-deps` batches.

## Fixed or adaptive join orders, for Datalog in isolates (2026-11-13, Apple M3 Max, `make bench-datalog`)

An isolate cannot compile, and Datalog chooses join orders as relations grow, compiling a plan for each, so the plans a
run needs depend on its data. Measured before deciding how isolates get theirs: the same build, `*adaptive*` on and
off, two rounds of the main workloads and one of the ordering cases.

- **The main workloads do not care:** closures, same generation, mutual recursion, triangles, the skewed join, the
  kernel's call graph and analysis, and the demand queries are within run-to-run noise both ways, the sparse closure
  74 to 79 ms adaptive and 76 to 88 fixed, with 2 plans fixed against 11 adaptive. Their rules have little to
  reorder.
- **Rules with many atoms do, in their bad written order:**

  | ms | Fixed | Adaptive |
  | --- | --- | --- |
  | Chain, order a / b | 4.8 / 6.8 | 4.9 / 4.9 |
  | Points-to small, order a / b | 277 / 112 | 85 / 112 |
  | Points-to large, order a / b | 5,189 / 506 | 372 / 424 |

  Fixed orders cost up to 14 times as much, as on 2026-11-07, when the order a rule was written in is the bad one;
  adaptive runs compiled 46 and 61 plans for points-to.
- **So:** fixed orders alone would cost isolates up to that on such programs. Any order of a rule's atoms gives the
  same tuples, so an isolate can choose among the plans compiled for it and fall back to one of them, at worst the
  fixed order, when the one it would choose is missing: correct always, adaptive when the builder has met the plans,
  and fixed at worst.

## Datalog in isolates (2026-11-13, Apple M3 Max, against the builder's adaptive runs)

The rest of step 6's design, on the hybrid chosen after measuring fixed against adaptive orders (above). An isolate
cannot compile, so `(datalog.share Name)` prepares a program in the builder and gives it as a shared value, its plans
included, and `(datalog.use Shared)` puts it in an isolate's own property list.

- **Preparing:** a run on no facts with no sizes to go by compiles the plan of every rule and of every variant the
  schedule has; the whole rule's plan with no sizes is compiled for every rule too, with the kernels and closures of the
  indexes the plans look up, and those that loading facts, `holds?`, records, keyed relations, lattices and
  equivalences call, for each arity.
- **Choosing:** an isolate takes the plan the sizes choose if it was compiled, then the same with no sizes to go by, and
  otherwise the whole rule's: `datalog.add` runs variants for whichever relations grew, which no run on no facts plans,
  and the whole rule over all tuples gives what a variant does, with more derivations. A query on columns no prepared
  index has reads every tuple, and a query by demand the builder never asked runs the whole program.
- **Closures made with `eval-kl`:** six places made a closure of a kernel by evaluating a lambda, which an isolate
  cannot. Each now installs a named function once, with its arity, and takes it with `fn`, in the builder as in an
  isolate; plan functions are taken with `fn` too.
- **Points-to, order a,** whose fixed order cost 3.3 and 14 times the adaptive one:

  | ms | Builder, adaptive | Isolate, fixed plans only | Isolate, the builder's plans |
  | --- | --- | --- | --- |
  | Small | 86 | 299 | 85 |
  | Large | 388 | 6,367 | 408; 379 with plans met on the small facts |

  Plans the builder met on the small facts served the large ones.
- **The builder pays nothing measurable:** the Datalog workloads with the library before and after, alternating, two
  rounds, are within noise; `nonlinear, dense` read 3 to 4% slower in both, and alone, four times each, 130 to 133 ms
  against 129 to 138.
- **Found on the way:** an add's variants and the classes of an equivalence, laid out with an index kernel of their
  own, needed what a run on no facts does not make; 60 generated programs, run, added to, removed from and queried
  in isolates against the plain definition, showed both, and pass now, as 300 did once, also with a collection every
  1,000 words.

## Datalog runs in parts, and source-deps batches, over isolates (2026-11-13, Apple M3 Max with 16 cores, against `datalog.run` and batches in turn)

The last of step 6. `(datalog.run-parallel N Name Facts)` takes 0.7's partition, a program whose derived relations
share a first-column key that every rule keeps, with no negation, aggregate, record, equivalence or keyed relation,
and runs it in at most `N` isolates: the builder defines and shares once a copy whose rules hold only for a part's
keys, each isolate runs it on every input fact and its keys' derived facts, and sends back its database.

- **Kept apart, not rebuilt:** 0.7 rebuilt one database in the parent, remapping each worker's interned values and
  building every hash table again, which held its whole-call gain to 1.45 and 1.2 times on the closure and the skewed
  join. Here a part's database is bytes but for its indexes, which hold closures and which it clears, so it crosses as
  a copy of buffers, hash tables included, and the parent keeps the parts: counts add up, membership and queries read
  them all, or the first for an input relation, which each part has whole. `add`, `remove`, `explain` and `stats`
  raise on it, as merging or proving across parts would bring the rebuilding back. About 230 lines, with comments.
- **Whole calls,** facts in memory, best of three after a warm-up, two rounds, in ms:

  | | `datalog.run` | 4 parts | 8 parts | 12 parts |
  | --- | --- | --- | --- | --- |
  | Sparse closure, 1,388,324 paths | 72 to 76 | 28 to 30 | 21 to 22 | 15 to 16 |
  | Dense closure, 88,803 paths | 4.9 to 5.1 | 3.3 to 3.9 | 3.5 to 3.7 | 4.9 to 5.6 |
  | Skewed join, 2,222,705 pairs | 84 to 87 | 35 to 37 | 35 | 25 |

  4.8 and 3.4 times at 12, against 1.45 and 1.2 in 0.7's whole call. The dense closure is too small to gain.
- **source-deps batches:** the graph's adjacency is shared once (0.1 ms for 40,000 nodes), and `parallel.map` runs a
  batch's BFS queries over it; 0.7's byte protocol, worker image and value transport are gone: 245 lines, against
  370. 256 queries over 40,000 nodes and 60,000 edges: 133 ms in turn, 42, 22 and 16 ms in 4, 8 and 12
  isolates.
- **A bug on the way:** the partition's reasons are strings, and a test with `cons?` for one let every program through;
  the tests that expected nonlinear and negated programs to run whole caught it.
- **And one the namespace suite found:** the standard library, which `make stlib` loads, has a `partition` of its own,
  with which `datalog.partition` clashed there; the library shadows it, and `lib/parallel.shen` joins that suite.
- **Checks:** 17 runs in parts against `datalog.run`, with integer, symbol and string keys, constants, derived facts
  given and programs that run whole; the batch's 108 checks against an independent BFS, with 0 to 5, 32 and 64
  isolates giving the same ordered output.

**Writing source-deps batches** (2026-12-12, macOS arm64). The walk already counted the IDs
it marked. Find the next mark with `bytes.find` and stop once the answer is full. Keep the
sorted IDs as packed 32-bit integers through to the writer, which checks them and looks up
each function as it goes. Previously the program built lists of functions for every answer
before writing the first row. Single and batch reports now share the graph rows and their order.

Median CPU time of six alternating runs of each saved executable, serial, with a 256 MiB heap
cap on a busy machine, before and after the changes. For 3,000 queries over 12,000 functions,
226.5 to 187.5 ms with no edges and 369 to 332.5 ms with chains of four. For 250 queries over a
chain of 1,000, 277.5 to 263.5 ms. A runtime export with 471 queries took about 102 ms either way.
The 221,874-row chain report now fits under an 8 MiB cap in turn and with four workers, where
both ran out of memory before. All four reports matched byte for byte. Under 32 MiB, a batch
of 4,096 queries hit the report limit instead of exhausting the heap and left the destination
intact.

## Large messages taken over, and what was left before pushing (2026-11-13, Apple M3 Max, against the commit before)

- **A received large buffer is taken, not copied.** A fragment gives an object of 256 KB or more a block of exactly
  its size, the same shape as a heap's large object, so the receiver takes the blocks of byte buffers and strings into
  its list of large objects as they are, and copies the rest; room for both is made first, so that nothing collects
  once a block is taken. Before, a big message was copied into the young heap and copied again by each collection,
  and the builder gathering a run in parts collected to make room for each part's database, copying the earlier ones
  again. About 60 lines. Runs in parts, best of three, three rounds alternating: the sparse closure in 12 parts 14.7
  to 14.8 → 11.9 to 12.0 ms, the skewed join in 12 parts 25.6 to 27.6 → 20.1 to 21.0, and in 4 parts 28 to 29 → 26
  to 29 and 35 to 37 → 32 to 33.
- **Ideas weighed with Fable**, which ranked the same first: taking the blocks of an isolate that is ending too, so
  that not even the sender copies, would cut peak memory more than time, as the senders copy in parallel, and needs a
  new operation; left until a measurement asks. Rejected: reference-counted buffers shared by the isolates, as an
  Erlang binary is, which would freeze the sender's buffer at a send, need atomics and help only buffers; keeping the
  parts' databases in their isolates, which makes every query N round trips and ties isolates' lives to
  collections; and shared storage that can be freed, which needs every collector to report what it reaches, and still
  copies once.
- **Rejected: trimming a part's tuples to those it has before sending.** Relations grow by doubling, but the hash
  tables, which cannot be trimmed, are most of what crosses: the builder kept 39.0 → 37.4 MB for the sparse closure
  and 77.9 → 70.4 for the skewed join, at the same times within noise.
- **An isolate that cannot start tells its monitors.** Without memory for its context it set its monitors to none, so
  whatever waited on it waited for ever; it now queues `[down P ended]`, laid out by hand as no heap is there to make
  it in. Checked once with the context's creation made to fail by hand after 50 ms, so that the monitor came first.
- **A kill before an isolate started** raised before its function ran, so what its argument held was never cleaned
  up: the HTTP listener, at a grace of 0, could leave a connection's socket open. Now it raises at the first channel
  operation or `check-kill`, as any kill does, and the special case is gone.
- **Ctrl-C at a REPL running an HTTP server**, which the listener's page said stopped it as a failure does, was not
  tested; tested, it returned to the prompt with the server still listening: an interrupt is raised again until the
  REPL's handler is the innermost, so the supervisor's cleanup cannot finish. The page now says what happens, that
  running the server again goes on, and that a stop then a run closes it, which a CLI case checks.
- **Found by ThreadSanitizer:** a new isolate took the GC-stress setting from the builder's record while the builder
  set it to 0 for a moment, receiving; runs in parts start isolates as the builder receives. Isolates now read the
  builder's settings from the isolates' own record, written as they start.
- **`docs/semantics.md`** still listed the removed workers' shared view; it describes shared values now.

## The isolates branch against main (2026-11-13, Apple M3 Max, against 0.7)

The whole of design D's six steps, timed once against `main` at 0.7, which each step had only been timed against the
commit before it, so that small losses would not add up unseen.

- **Benchmark suite,** two rounds alternating: geometric means 0.99 and 0.98, medians 1.00. No row was more than 3%
  slower in both rounds. Faster in both: `vector create (big)` and `absvector create (big)` 0.80 to 0.81, `match
  string (multiple clauses, matching)` 0.83 to 0.90, `string (long) prepend long` 0.92.
- **Independent workloads,** seven rounds, medians in ms, 0.7 then the branch: the kernel's test suite 179 → 175,
  its extension tests 31 → 30, installing the standard library 56 → 56, the contract examples 14 → 13, startup 4 →
  4, and THORN 237 → 233 (set), 200 → 184 (L), 202 → 186 (schubert) and 242 → 221 (ec). Loading and compiling did not
  get slower for promoting definitions into the program space, and THORN, which mostly runs, is 2 to 8% faster.

## Images under a limit on address space (2026-11-13, CI's Linux jobs and Linux arm64 in Docker)

The branch's first CI run failed one CLI case on every Linux job: `limited-address-space`, which starts the
executable under `ulimit -v 2000000` and expects it to run, crashed. The program space reserves 8 GB, halving until
the reservation fits, and its objects start an eighth of the way in; an image stored every pointer into it as an
offset from its start, so with the 1 GB that fit there, every pointer into the objects, symbols' names among them,
landed past where they were. macOS does not enforce `ulimit -v`, so it never showed there. An image now stores a
pointer into the symbols with bit 62 set and one into the objects with bit 61, each from its own start, and its
version is 5. It starts at 2 GB, 1 GB and 600 MB of address space, and `test-kernel` passes in the container.

## A monitor after an end, GC stress and a leak in CI (2026-11-13, CI's Linux jobs, Linux arm64 in Docker and x86-64)

The branch's second CI run failed in three places, none of them the program space.

- **A monitor made after an isolate ended was told `ended`,** not why it ended, as its record kept no reason.
  Every caller spawns, then monitors, so an isolate that ends in between loses its reason: on arm64 a joined Datalog
  run of a small generated program finished in every isolate before the builder monitored the last, and the
  builder took `ended` for a failure; under GC stress on static arm64, the isolates test of an uncaught error got
  `ended` for "failing with 5", the builder being slow to monitor; `parallel.map` could have reported an error so.
  An isolate's record now keeps why it ended, the symbol or the error's text, until it is used again, and a monitor
  that comes after is told that at once; `ended` is left for one that could not start, or whose record is used
  again. The isolates tests monitor an ended isolate again for each reason, which no timing decides; on Linux
  arm64 in Docker they pass plain and under GC stress, and the parallel Datalog suite passed 30 runs of 30.
- **The CLI's Ctrl-C server case under GC stress** took 40 s to load the HTTP libraries, past its waits of 10 s,
  so its interrupt came before the server ran. It runs without GC stress now, as the other slow cases do.
- **And in the third run, a leak,** which only the static x86-64 job looks for, as macOS's AddressSanitizer does not:
  the KL eval cases start isolates, and destroying the builder's VM freed the program but not the isolates'
  record, their table and channels, 6,640 bytes. They are freed with it now, if no other isolate runs, as none does
  when a program ends; one that ran would still use them. Reproduced and checked with LeakSanitizer on Linux arm64
  in Docker, then CI's whole static x86-64 sequence ran on an Ubuntu 24.04 container on a Ryzen 5 5600X.

## What a review of the branch found (2026-11-13, Apple M3 Max, against the branch before)

A review of the whole branch, by a second model reading it cold, found no flaw in the symbol table, channels,
monitors, kill, global numbering, adoption or the Datalog joins' partition and termination, and these at the edges.

- **Loop checks were per VM, but code is shared.** An isolate's context compiled every loop with an interrupt test
  and without tail-call leaves, even in a script, where nothing sets the flag it tests. Whether loops test is now
  the program's, set once the REPL catches Ctrl-C, when everything is compiled again: under the compile lock and the
  lock under which isolates add to the program space, which the walk reads and which a REPL started beside running
  isolates left unlocked. Code first called in an isolate, in a script, three rounds alternating: a counting loop
  89 to 94 → 75 to 78 ms, a list walk 95 to 103 → 93 to 96.
- **Ctrl-C did not reach a builder waiting on a channel,** as a signal handler cannot wake a condition variable: a
  parallel map or a Datalog run in isolates left the REPL dead. The builder now waits in slices of 50 ms and
  raises "interrupted" between them; a CLI case checks receive, wait-any and a parallel map.
- **Isolates left behind.** `shen-jit.spawn-each` and `shen-jit.stop-each` start a call's isolates and stop them,
  waiting for each to end, if one cannot start or the call's wait raises; the parallel map, runs in parts and joins
  use them. Not for Ctrl-C, though: the interrupt is raised again at every function entry until the REPL's handler
  has it, so no cleanup runs. The REPL's handler kills them instead: each input notes how many isolates had been
  spawned (a counter that numbers them already, for gensyms), and an interrupt kills those numbered after it, which
  a dozen lines of C and four in the port do; earlier inputs' isolates go on. A CLI case defines after an
  interrupted parallel map, which raised while its isolates were left waiting. Running cleanups with the
  interrupt held back would also close what they hold, but needs the interrupt kept apart from the checks that
  raise it; not tried.
- **Smaller holes:** a given endpoint is recorded with its generation, so one of a channel closed since cannot move
  the channel that took its place; the builder's collection writes a constant slot of shared code back only if what
  it holds moved, as an isolate may bind it meanwhile; `--save` beside running isolates writes under the lock under
  which they add to the program space, so the image is whole.
- **Joins judged by what they share.** The count of isolates went by every derivation of the last run, but only
  recursive rounds are shared out: a non-recursive rule of 4 million derivations beside a small nonlinear closure
  chose 8 isolates and four times the time. It now goes by the derivations and new tuples of recursive rounds,
  which `fixpoint` counts: that program runs whole, 66.7 ms against 68.8 for the call that now runs it so.
- **Simpler:** the test-only start of an isolate in the builder's VM went, with `vm->builder`, whose four tests are
  the program's owner, and its 20 checks run in a real isolate; one map from address to copy for the copier and
  promotion; wait-any's scan of endpoints is the helper for its waits; `alloc_large` makes room through
  `vm_large_room`; an isolate's state is whether it ended; the symbol count for `SHEN_JIT_STATS` is computed, as
  isolates made it stale. Left as it is: a shared check of "a function's name, or a list of one and its first
  arguments" for the parallel map and the HTTP listener, which would add to the port's API for a dozen lines each.
- **And ThreadSanitizer,** run on the isolates, parallel map and Datalog suites after these, found two reads of
  how many globals are numbered, by an isolate starting, unlocked against an isolate numbering one: harmless, as the
  start commits again under the isolates' lock, but now atomic. Then 12 runs of the Datalog suite and the others
  reported nothing.
- **Left from the review,** low: allocation failures that raise nothing or tell no monitor, a walk of the symbol
  table on an error path outside its reading protocol, and copying a message in without the map, estimated at 20 to
  35% of large structured messages and not measured.

## The isolate and channel interface (2026-11-13, Apple M3 Max, against the branch before)

The functions were `shen-jit.spawn`, `shen-jit.channel` and so on, named after the runtime rather than what they do.
They are two namespaces of the image now, `isolate` (`spawn`, `self`, `kill`, `monitor`, `check-kill`, `share`,
`spawn-each`, `stop-each`) and `channel` (`new`, `sender`, `give`, `send`, `receive`, `next`, `receive-any`,
`wait-any`, `close`), over the same primitive. Two namespaces, as messages go to channels and not to isolates.

- **Typed.** An isolate is of type `isolate`, endpoints `(receiver A)` and `(sender A)`, and results have datatypes.
  A typed function crosses by its name, which typechecks as the function. The types are Shen source that
  `shen-jit.initialise` evaluates as the image is built, as the tool that compiles the port's Shen source takes
  definitions only; what the datatypes define is left off `shen.*userdefs*`, where the kernel had put it.
- **System functions.** Published exports alone left them qualified inside a library's namespace, `channel.new`
  becoming `http.channel.new`, as `shen-jit.*` needed `(use shen-jit)`. As system functions, as the kernel's are,
  every namespace names them as they are. The plain types and the tags stay ordinary words, kept with `externals`:
  as system symbols, no program could define a function named `receiver`, `sender` or `isolate`.
- **The end of a stream.** A receive gave a marker that `shen-jit.end?` recognised, which a typed receive could not
  give, a `(receiver string)` handing back a symbol. `channel.receive` and `receive-any` now raise "channel closed"
  there, as they did on the next receive, which suits replies, whose count is known; `channel.next` gives `[ok X]`
  or `[closed]` for streams. `channel.wait-any` gives `[ready R]` or `[timeout]` for an endpoint or `()`. The
  primitive is unchanged; the port tests for the marker. A million sends and receives in one isolate took 47.5 to
  50.4 ms before and 47.5 to 50.2 after, five rounds alternating, under a load of 2 to 7.
- **Found by reading the documents against the code:** `lib/socket.shen` said a kill reached an isolate between its
  100 ms poll slices, but only `lib/io-socket.shen`'s waits checked; an isolate killed while waiting in
  `socket.accept` never ended. Its waits call `isolate.check-kill` now, and a case kills one there. The rest were
  documents: the HTTP listener said Ctrl-C left its connections served, where the REPL kills them, and two
  libraries said their cleanup ran on Ctrl-C, where the REPL's kill does it.
- **Rejected:** `lib/isolate.shen`, keeping the image's names to the kernel's and `shen-jit.*`: every program that
  spawns, and four libraries, would load it, and the REPL's Ctrl-C and monitors are the runtime's anyway. One
  `receive` giving `[ok X]` or `[closed]` always: a pair for every message, and every reply taken apart.

## The review's leftovers (2026-11-13, Apple M3 Max, against the interface above)

What the review of the branch had left as low, and what reading the documents against the code found after it.

- **Copying in by forwarding.** A message was copied into the receiver's heap through a table from fragment
  addresses to copies, for sharing and cycles. The fragment is the receiver's and is freed next, so its objects
  are forwarded now, as a collection forwards; a large buffer the heap took over is recognised by its block, marked
  taken. Receiving 200,000 lists of a number and a string took 17.4 to 18.7 ms and now 5.0 to 5.7, best of 10, three
  rounds alternating; 100,000 tuples the same; `parallel.map` over 8 isolates each giving 40,000 rows, whole call,
  65 to 68 ms and now 46 to 50. The review had guessed 20 to 35%. It also takes away the table's own failure.
- **Out of memory.** A spawn, `channel.new`, `channel.sender`, `channel.give` and `isolate.self` could give the
  unraised failure of a constructor; they raise "out of memory" now, and `channel.new` frees its channel then. An
  isolate whose down message cannot be made tells its monitors `[down I ended]`, laid out by hand, and if even that
  cannot be made, closes them, where they waited for ever. A global gets no number unless its slot is committed in
  every isolate, where a failed commit faulted later. The first spawn says "out of memory" for that, not that
  isolates start in the builder.
- **Smaller:** `cell_symbol`, for "undefined function" errors and backtraces in isolates, reads the shared symbol
  table as `table_find` does; an isolate that ends the program with `SHEN_JIT_STATS` no longer counts the builder's
  heap, which a census would collect while the builder may run; the builder's `vm_destroy` leaves the program to the
  system while isolates run it, as it left their records; and generations start from a seed per run, so an endpoint
  saved in an image matched the next run's first channel, and now raises "channel closed". A case each for the last
  two.
- **Not done:** a cheaper check of ended connections in the HTTP supervisor, which the review gave as mattering only
  near 1,024 connections at once, the exceptional case.

## One owner for the `sqlite-http` example's database (2026-11-13, Apple M3 Max, against the leftovers above)

- **One owning isolate.** Each request opened a connection of its own, in its connection's isolate, and concurrent
  writers waited in SQLite's busy handler, which sleeps a millisecond or more for a write of tens of microseconds
  (above, "A write-ahead log"). The database now belongs to one isolate, which holds it open while the server runs and
  does each request's work in turn: a handler sends it `[Job Reply]` and waits for `[ok Result]` or `[error Message]`.
  A path alone still works, each job opening the database, as the in-builder tests use it; an export keeps a
  connection of its own, which the write-ahead log lets it hold while the owning isolate writes. 64 `POST /counters/x`
  from 8 Python clients, the same binary, two rounds alternating with the version before: one at a time 15 to 26 ms
  before and 11 to 17 after; 8 at once, ten runs, 9 to 31 ms with a median of 13 to 15 before, and 6 to 7 with a
  median of 6 after.
- **A request waits on the owning isolate's end too,** through a monitor of it, so that one queued to an owner that
  then ended raises rather than waits for ever; 64 writes from 8 clients took a median of 6 ms with the monitor and
  without. The owner drops only "channel closed" from a reply's send, so a kill still ends it.
- **Starting and stopping it.** `counter-app.open` and `counter-app.start` keep what they make, the stream, the owning
  isolate, its monitor and the server, in a vector made first, by stores, which do not allocate, under one cleanup
  that covers making the result too: before the owning isolate starts it closes the channel; after, it closes the
  stream, which ends that isolate, and waits for its end once it is monitored; a server made is stopped and run, which
  closes its listener before allocating anything, and the owning isolate is ended however that ends. Cases: a start
  that cannot listen ends the owning isolate, and the cleanup given a live one and a server that never ran ends it and
  gives back the port.

**Sharing the counter queries** (2026-12-12, macOS arm64, SQLite 3.43.2 and 3.54.1).
POST and PUT share the transaction that inserts zero if absent, updates the counter and reads
it back with the same query as GET. The list and NDJSON export share the ordered SELECT and its
limit. Each of the nine SQL statements now appears once. The request target, port and JSON error
message can be read directly as strings, saving three conversions to byte buffers.

Updating first and inserting only on a miss saved a few milliseconds per 2,000 database jobs,
with little difference over HTTP. On a new counter this skipped an UPDATE trigger that rejected
the write. An upsert returning the PUT input also gave 4 where a trigger had stored 5. The shared
transaction preserved the order of writes and returned the stored value. In six alternating rounds
on a busy machine with SQLite 3.43.2, 1,600 local HTTP requests took a median of 155 ms before
and 158 after for POST, 157 and 154 for PUT.

The old rollback test caught an undefined function. It now increments to the limit, checks that
another increment fails, checks that a failed creation leaves no row, and writes again on the
same connection. The HTTP test checks the 500 response and reads back the unchanged counter.

## What reviews of the isolates found (2026-11-13 and 14, Apple M3 Max, each against the commit before)

After the review of the branch and its leftovers, above, twelve more rounds: mostly another model, which traced each
finding through the code, and a Fable review cut short, which reproduced two. Each finding was checked against the
code and fixed, with a case that fails before where one could be made; none found a speed-up worth its code. By topic,
with what was tried and rejected:

- **Handles as an isolate ends.** What an isolate registers with `shen-jit.at-end` runs once as it ends; then what it
  registers with `shen-jit.at-guards-dead`, the handle library's sweep, runs in rounds: a collection finds dead the
  guarded pointers nothing reaches, and a release that uses another handle keeps it alive until it has run, so only
  what dies is released, in that order, with the globals a release may read still there. The argument slots of calls
  to C and the last error caught are cleared before each collection, the rounds go on while one finds a guard dead,
  and what a release's own collection finds stays queued for the next round. What the globals still hold is left to
  the system, as a program's is when it ends. Before it, all counted dead at once, oldest first, ran a release after
  the one it used (`[inner outer]`); the hooks ran only inside the rounds, so never for an isolate with no guards; and
  dropping the isolate's globals, so that the collector would order what they held, did too little and too much: the
  argument slots of its last call to C kept a handle reached, which the forced last step then released out of order,
  and releases run after the globals went lost what they read, as `mmap.close` lost `*os*` and never unmapped.
  Rejected: ordering what is left by tracing which handles each release reaches, apart from the isolate's other roots,
  a reachability pass of 60 to 100 lines for an isolate that ends holding handles in globals. Cases, each `[outer]` or
  out of order before and `[outer inner]` after: a release that uses the inner handle, passes it to C, catches an
  error naming it, or lets go of it and collects; and a hook with no guards runs, and handles a global holds are left.
- **Monitors.** One is closed once told, so a second receive raises "channel closed": `isolate.stop-each` waited for
  ever on one already read, which the cut-short review reproduced. One made while its isolate ends waits for the end,
  and all are told in one hold of the isolates' lock, so a first one is never read while the isolate still counts as
  running. One that cannot be listed raises "out of memory" rather than being told at once; one whose endpoint cannot
  be made frees its channel; and closed ones leave their isolate's list, where the `sqlite-http` owner, watched once
  by each request, kept one per request for its life.
- **Races in the runtime.** `isolate.share` fills its room in the program space under the lock a save and the REPL's
  walk hold; `h_compile` reads the native entry it returns under the compile lock, which the REPL's recompiling could
  clear; a spawn reads the child's generation under the isolates' lock, as a child that ended at once could have its
  record reused; the start and end functions, and the C API's names, are looked up once at the first spawn, as a
  lookup could miss while another isolate grew the symbol table. A shared exception, whose message slot kept the text
  `error-to-string` made, a pointer from the program space into a heap, is formatted each time. Isolates calling
  `shen-jit.exit` at once each ran the end-of-program reports, so `SHEN_JIT_STATS` printed twice or not at all in 19
  of 200 runs of eight; the first exit takes a lock it keeps until the process ends, and 200 printed once, which a
  case runs 50 times. The profiler's report sorted the names of compiled code while an isolate compiling added to
  them, and read samples a handler still running after the timer stopped could write: the names have a lock of their
  own, as the report has no VM to take the compile lock with, and samples take their slots and store into them
  atomically, the report sorting a copy of those stored; no crash was seen in 40 runs before or after. The curl
  adapter's initialized flag, which two isolates' first calls could read and write at once, is atomic.
- **Starting, and failures to allocate.** An isolate whose slots could not catch up with globals numbered meanwhile
  ran on without them; it ends as one that could not start, as does one whose context cannot be made, its context
  going before it is told ended, and both free the channels given to them. A spawn made the handle it returns after
  the child ran, so a failure there left a child no one could stop; the handle is made first. Growing a root array or
  a shared symbol table keeps the moved list of retired tables at once; promotion and interning give back the program
  space, and the symbol slot, they took before failing, which a save and the REPL's walk read as pairs, and an image
  would bring back as a second symbol; a message's large blocks and small objects are checked against
  `SHEN_JIT_MAX_HEAP` together. Destroying the builder while isolates ran left its record pointing at the freed
  context, which the next global's commit wrote to; the record lets go of it.
- **Writes into shared storage.** `shen_vector_set` stored into a shared vector, which no collection scans, and a
  dictionary checked only its own wrapper, so an unshared copy of a shared one's wrapper, made with `absvector`, could
  change its buckets; both refuse now, on paths that already test their argument, and stores from compiled code are
  unchanged.
- **What a call starts, kept where its cleanup finds it.** `isolate.spawn-each` kept what it had started in its
  arguments, and `parallel.map` and Datalog's parts and joins built on its result before their cleanup took hold, so a
  failure to allocate in between lost isolates that would wait on each other for ever, and keep the program fixed.
  Each keeps what it started in a vector made before the first spawn, by stores, under one cleanup that covers making
  the result. Spawns that failed left the channels made for replies, and for joins the grid, until the builder ended;
  they are closed. A join isolate that replied and ended before its monitor was made, its record then taken by another
  spawn, is told `ended`, which the joins took for a failure though its reply was in; the monitor's isolate is matched
  with the replies, and one that replied did its part. Tried: a test that lands an allocation failure in a gap, by
  filling the heap under `SHEN_JIT_MAX_HEAP` and freeing a pair at a time, which failed four times, none after a
  spawn, as the reserve kept for the error and the collection after it move the failure further than a pair; a hook to
  fail the Nth allocation would do it, and is not worth its code for this.
- **The HTTP listener.** A connection's stop channel was made before its socket was guarded, and neither closed on
  every failure, and a running connection could go unlisted; a failure before the spawn closes both, and after it
  kills the connection, and a monitor whose listing fails is closed. A connection's isolate set up its handler's state
  before its socket became an endpoint, so a failure there left the peer open; it does so inside the endpoint now,
  which closes the socket however it ends; another closer around `io.socket` would close the socket twice when making
  the endpoint fails, as `io.socket` closes it then, and the number could by then be another isolate's. `http.run` of
  a server stopped before it ran closes the listener and finishes before allocating anything, which a case checks by
  the events channel it no longer makes.
- **Ctrl-C and kills that waited.** Isolates take turns reading standard input under a mutex, which the one whose turn
  it is held while it waited for input, so the builder, waiting on the mutex, saw no Ctrl-C until input came. One that
  cannot have the mutex tries it every 10 ms, raising "interrupted", or "killed" in an isolate, between tries, and the
  one waiting for input waits in slices of 100 ms while isolates exist, so a kill reaches it; output is flushed before
  either wait. Keeping the mutex only around the buffer would need a second state, whose reader fills it, and a way to
  wait on it. `socket.connect`'s wait for a pending connection checks for a kill each slice, and a kill at one address
  is passed on rather than taken for that address failing. Cases: the REPL interrupted while waiting for its turn, a
  kill reaching a reader without input, one reaching a pending connection, for which a listening socket stands in, and
  one at the first of two addresses.
- **Printing in isolates.** `shen.tuple`, `shen.pvar` and `shen.dictionary` had lambda forms but no arity, so an
  isolate, whose `fn` makes forms from templates, could not print a tuple, a Prolog variable or a dictionary; their
  arities are recorded.
- **Left as they are.** On Windows a kill reaches an isolate waiting for standard input only once input comes, as the
  read waits in `ReadFile`; ending it needs `CancelSynchronousIo` from the killing thread, with a retry around the
  read and a race at its start to close, about 30 to 60 lines testable only on Windows, and the guide and the design
  say so instead. In an isolate, `read-from-string` fails with "shen.*source-form-handlers* has no value" rather than
  saying it is the builder's; that reader expands, which only the builder does. Freeing a channel whose receive
  endpoint is dropped would need each heap to track its endpoints weakly, as guards are, and to free a channel once
  none survives in its receiver's heap; but a channel can have two endpoints there, the receive endpoint and one
  marked by `channel.give`, and must stay until a spawn takes the marked one, after which the child's copy must be
  tracked: tracking in the collector, the copier and the channel table, for a leak that closing the endpoint, or the
  receiver ending, avoids. It stays a documented limit.

## Less code for isolates (2026-11-14, Apple M3 Max, against the commit before)

Two reviews read the branch for size, not bugs, and found it proportionate to going from a global lock to parallel
isolates, with about 250 lines to spare; what went is below, and the suites pass as before.

- **Down messages, one way.** They were made in the ending isolate's heap and copied out, between two holds of the
  lock, with an `ending` flag for monitors made in between, and laid out by hand only for an isolate that could not
  start. They are all laid out by hand now, from the record that keeps why it ended, as a symbol or text, in one hold
  of the lock that tells the monitors, frees the channels and marks it ended; an isolate that could not start ends the
  same way, and so does a monitor of one that has ended. Monitoring what is not an isolate raises, where it gave
  `[down X ended]`.
- **Smaller pieces.** One `grow_array` for the doubling arrays, nine of them; a message's blocks keep their use alone,
  as one larger than a block is alone in it, so a large string or byte buffer is found without a search; one scan of
  endpoints serves receive, receive-any and wait-any; one `stopped` for a kill or an interrupt; promotion derives its
  slot ranges from the code it copied, keeps one undo array, and ends through one function, which gives the foreign
  path the undo it lacked; loading an image no longer rebuilds the list of free global numbers, which cells never had
  either, at the cost of numbers dead at the save staying unused. With the down messages, the runtime is 152 lines
  shorter, `isolate.c` 1,614 lines to 1,496.
- **`isolate.spawn-each` takes the function to run over what it started**, inside its own cleanup, so that the vector
  `parallel.map`, Datalog's parts and joins and the SQLite example kept for their cleanups goes, and no caller has a
  gap between the spawns and its cleanup. `http.wait`, which since `http.run` supervises only gave `[pending]` before
  it or the result it returned, is removed, and the listener's two 19-field server constructors became one.
- **Grammar loops compile at their first call, or when `grammar.finish` is called.** A load ran hooks after each form,
  through overrides of `shen.load-help`, `shen.eval-and-print` and `shen.work-through`, so that loops compiled as soon
  as their guards' functions existed, for isolates, which cannot compile. They compile at their first call in the
  builder now, and `(grammar.finish)` compiles what is still pending and prepares the reads that code names: a program
  that parses in isolates calls it before it spawns them, and `http.listen` does. The three overrides,
  `shen-jit.after-form` and `shen-jit.loading?` go. Loading the HTTP stack with JSON and grammars took 124 to 135 ms,
  against 138 to 147 for the build of the sixth review's commit, alternating, six runs each. Tried first: a hook the
  builder ran before each spawn, `shen-jit.before-spawn`. A saved image then carried its loops uncompiled, to compile
  at each start, and the listener's image test, which loads one under GC stress, compiled them with a collection at
  every allocation, taking 22 minutes instead of 50 seconds. Running the hook before a save as well would have needed
  calls in `--save` and in `shen-jit.save-executable`, the first primitive to call Shen code; the explicit call needs
  neither, and leaves it to the program. With `spawn-each` and `http.wait`, the port, the libraries and the example
  are 102 lines shorter.
- **Rejected:** always waking a channel's receiver, dropping `receiver_waiting` (15 lines, but an isolate blocked in a
  send would wake for every message to any of its channels); receive-any in the port over wait-any and receive (one
  more lock round trip a message); running Datalog's parts through `parallel.map` (a library dependency); dropping
  parts mode (about 170 lines, but measured 3.4 and 4.8 times faster on the skewed join and the sparse closure); and
  dropping the check that a definition can be promoted before any of it is (about 50 lines, leaving published symbols
  and partial copies behind a refused one).

## A balanced parallel map (2026-11-14, Apple M3 Max, against the map with one run for each isolate)

`parallel.map` gave each isolate one run of `Xs`, so the map waited for the slowest run, however idle the others.
It now cuts `Xs` into up to four runs for each isolate and sends an isolate the next as it replies, on a channel of
its own that the spawn gives it; replies come back on one channel, with the monitors behind it, as before. Once a
run fails no further run starts, and an isolate whose run failed ends; the first error in the order of `Xs` is still
the one raised, as every run before a failed one was sent before it. 86 lines of code became 134, without comments
and blank lines.

- **Checked:** with 2 isolates, 16 elements and the first taking 100 ms, the isolate with the slow element ran 2,
  its own run, where one run each gave it 8; the map took 0.101 s. A case in `tests/parallel.shen` checks it.
- **A kill caught as `F` runs:** the first version went back to wait for a run after replying with the error, so an
  interrupted map, which kills its isolates, left them waiting and the REPL could not define again; `tests/cli.sh`
  caught it. Ending an isolate after a failed run fixed it.
- **Timed** (the best of 5 in a process, three processes for each library in alternation): 64 elements, each
  counting down from 100,000 times its value, took 33.9 ms with 4 isolates for rising values where one run each
  took 47.9, 30.2 against 48.0 for falling ones, and 17.7 against 26.4 with 8 isolates; a plain `map` over the
  rising values took 105 to 113 ms. 64 equal elements took 45.9 against 45.1, within the noise. Incrementing
  1,000,000 numbers took 29.5 against 35.4 with 4 isolates and 29.4 against 30.3 with 8, probably because copying
  smaller runs overlaps the isolates' work.

## Typed isolates and channels (2026-11-18, Apple M3 Max, against the port before)

- **Endpoints and reasons widened where expected.** The port's three widening rules, a receiver or a sender to a
  `channel.endpoint` and a string to an `isolate.reason`, conclude in input mode, so they apply only where the
  caller expects that type, as the libraries' outcome rules do ("Outcome rules that widen only where expected",
  under the lowerer's "Declaration lookup and proof search"). A mixed list `[R S]` takes its element type from its
  context, and `channel.close` still takes either endpoint. 300 fresh typed identity
  functions after `grammar` took 59,400 inferences against 211,500, and the grammar client 18,299 against 48,722,
  each counted from just before the typed source.
- **Workers by name.** The spawn declarations gave the worker an arrow type, which accepted procedures the runtime
  refuses and refused bare worker names; loading the typed isolate clients with checking on showed it.
  `isolate.spawn` and `isolate.spawn-each` take an `(isolate.worker A)`, a name whose unary function's signature is
  checked against the payload, and the rule leaves its conclusion open, so that a `let` can bind the worker before
  the payload's type is known. It costs one inference more for each fresh definition, measured on 300 after `http`
  or `grammar`, and the grammar client took 18,360 against 18,299. Fixtures refuse wrong payloads, closures,
  function values and binary workers, and pass names through namespaces and local bindings.

## Scopes over isolates (2026-11-21, Apple M3 Max, load about 3, against `spawn-each`)

- **Why:** a bare spawn's isolate can outlive the call and the isolate that spawned it, and `spawn-each` stops its
  isolates only when something raises: if `G` returns, they go on. `parallel.map` and the Datalog runs waited for
  theirs by hand; other code had nothing to keep a call's isolates within it.
- **Built:** `isolate.scope` and `isolate.spawn-in`, about 80 lines of the port's KLambda and nothing in the runtime.
  The scope waits for its isolates once its function returns, kills the rest at the first failure, and on an error
  kills, waits and raises the same. An isolate's end unwinds through its scopes, however it ends, so isolates
  spawned only in scopes never outlive the isolate that spawned them, with no parent recorded anywhere. A server's
  long-lived scope reads ended monitors when its entries double, keeping 100 sequential spawns under 32 entries. 2000
  rounds of four isolates that return at once: 0.357 to 0.379 s through scopes, 0.370 to 0.389 s through `spawn-each`
  with each monitor read, three rounds alternating, so the scope costs nothing next to a spawn.
- **The `sqlite-http` example** lost its `Cell`, `kept` and `undo-start`: its owner is spawned in the caller's
  scope, which ends it if the start fails, so only stopping a server already made is left to do by hand.
- **Rejected: kills at any call, through the check Ctrl-C uses.** Clearing an isolate's `check_limit` would raise
  "killed" at its next frame entry with no change to emitted code, so no cost on hot paths, and loops that only
  tail-call would still run on. But a kill could then fall between a library's opening a socket, file or child
  process and its handler for it, which `lib/` was written not to expect: kills land at channel operations and
  `isolate.check-kill` only, as `lib/socket.shen` relies on. Making that safe needs a mask around acquiring, which
  is more machinery than a faster stop after a failure is worth. Loop checks were rejected earlier ("`kill` at
  channel operations only", above).
- **Rejected: a second kill doing nothing,** to keep it from cutting a scope's wait short. An isolate that caught
  the first kill could then never be stopped. The scope's wait catches a kill instead, tries the read again, and
  raises "killed" once all have ended; a test kills twice while an inner scope waits for a counting isolate, and
  fails when the wait gives up on the kill as `stop-each` does.
- **Left alone:** `parallel.map` and the Datalog runs read their own monitors, to tell an isolate that ended without
  replying, so a scope would add a second monitor to each isolate and remove no code. `spawn-each` keeps not waiting
  when `G` returns, as code may hand its isolates out. Raising a failure in the scope's owner while its function
  still runs would need the runtime to raise into the builder, which a kill does not reach; the owners here already
  wait on monitors, so they see a failure as it happens. A parent recorded in the runtime would only police bare
  spawns.

## Small messages without a block (2026-11-22, Apple M3 Max, load 2.5 to 4.3, against main)

From an outside agent's branch, reviewed and measured that day. Every fragment, the copy of a message between
isolates, allocated a block of 4,096 words, 32 KB, even for a list of two numbers. A fragment now has 32 words of its
own, used before any block, and an address map 16 entries before it allocates; copying a fragment in lays a list's
spine out contiguously, in a loop rather than a recursion per pair. 1,000,000 sends of `[N N]` from an isolate to the
builder through a channel of 64, best of 3: 0.674 to 0.211 s.

- **Rejected: waking one sender per dequeue,** in place of all. It passed over a sender marked killed, and an isolate
  stays marked once killed: one that catches "killed" and sends again, as handlers may, waited for good on a full
  channel. A sender that took a slot without being woken also stays listed, so the one signal could go to it while
  another waits. Waking all costs a spurious wakeup at worst, and the time above is the same either way.
- **Rejected: reading `kill_pending` without the lock,** with atomic stores, in `sj_isolate_killed`, which input waits
  call every 100 ms.

## Initialising fewer global slots (2026-12-14)

A worker in a program with `parallel` loaded needed 84 slots. Initialising
8,192 and backing the pages took about 6 µs on an M3 Max and 9.5 µs on
a Ryzen 5 5600X in a Linux VM. Clear 256 slots at a time. The VM header
and first batch fit in 4 KiB on both machines. The writable range still
grows in 64 KiB steps and a new slot still starts unbound in every VM.

Median elapsed µs over eleven rounds in shuffled order after warm-up.
The first case spawned a worker, received its reply on a shared channel
and waited for its monitor, 4,000 times. The second called `parallel.map`
400 times with four workers incrementing eight integers.

| Workload | macOS arm64 | Linux x86-64 |
| --- | ---: | ---: |
| Spawn, reply and end | 45.5 → 40.4 | 51.3 → 42.1 |
| Four-worker map | 244.5 → 218.8 | 276.6 → 260.8 |

A batch of 512 also helped but touched another page on Linux. A smaller
heap reservation helped further on macOS but would limit how large an
isolate can grow. Kept the existing limits. The isolate suite now numbers
600 globals in a worker, checks them in the builder and again in a new
worker, including with collection at every allocation.

## One spare heap reservation on macOS (2026-12-14)

On the M3 Max, reserving the three 8 GiB regions alone took about 15 µs
per worker. The program now keeps at most one of these mappings after a
worker ends without collecting. It clears the full 128 KiB allocation
area before offering the mapping. A worker that collected gives its
mapping back to the OS. Each spawn still starts its own thread and VM.

Repeated the two measurements above and served a small HTTP response
on loopback with `http/listener`. Each request opened a new connection
and checked the status and body. Median elapsed µs, eleven shuffled rounds
for the first two rows and nine rounds of 500 connections for HTTP.

| Workload | Original | Smaller batches | Also keep one reservation |
| --- | ---: | ---: | ---: |
| Spawn, reply and end | 45.4 | 40.2 | 23.7 |
| Four-worker map | 234.1 | 211.2 | 181.6 |
| HTTP request | 130.8 | 128.1 | 110.8 |

Four spares helped the four-worker map more (108 µs in a separate trial),
but left about 96 GiB of address space idle. One captured most of the
HTTP gain. After a burst, median process RSS in seven fresh processes
was 7.1 MiB with smaller batches alone and 7.6 MiB with one spare.
Trimming in the builder released the spare's 24 GiB plus spacing and
brought RSS to 6.4 MiB. The reservation itself holds no live objects.
On the Ryzen VM reserving the heap took under 1 µs. Even four spares
only took the four-worker map from 261 to 250 µs. Left Linux unchanged.

The runtime test dirties the allocation area, checks that two workers
leave only one cleared mapping, and covers collection and explicit trim.

## Committing the Windows worker stack on demand (2026-12-14)

On Windows 10 x86-64 (Ryzen 5 5600X, UCRT64), starting the thread took
more time than setting up its VM. Passing 8 MiB to `pthread_attr_setstacksize`
made winpthreads commit the entire C stack. With the default attribute
the worker gets the 8 MiB reservation already set by the linker.
`VirtualQuery` at worker entry found only 20 KiB committed. This measures
commit charge, not resident memory.

Repeated the two workloads above, eleven shuffled rounds after warm-up.
Median elapsed µs against the runtime before the global slot change.

| Workload | Original | Smaller batches | Also grow the C stack on demand |
| --- | ---: | ---: | ---: |
| Spawn, reply and end | 119.0 | 100.4 | 92.5 |
| Four-worker map | 527.2 | 493.5 | 426.3 |

Committing VM storage in 4 KiB steps instead of 64 KiB gave no clear
gain. In a separate nine-round trial, decommitting and keeping one
spare heap reservation on top of the stack change took a spawn from
93 to 85 µs but a map from 426 to 442 µs and held 24 GiB of address
space idle. Kept the spare on macOS only.

The nested C call test checks the worker's stack reservation and unused
pages on Windows before recursing until Shen catches stack overflow.

## One wait loop for channels (2026-12-16, M3 Max, macOS arm64)

Compared with the version just after sharing image traversal and page operations.
A receive and a timed wait now use the same loop under the isolates' lock.
Cancellation leaves the lock with the caller, so a cancelled send takes the
usual error path. A timed wait keeps one deadline across wakeups and checks
cancellation and readiness once more at expiry. A poll needs no clock read.

Over 24 alternating rounds, 250,000 zero-time polls on an empty channel
took 44% less time and 150,000 polls with the fourth endpoint ready took
30% less. These are tight loops. Capacity-one handoffs and four producers
sharing a channel both changed by +0.1%. A stream of 100,000 messages
through a channel of 64 changed by +1.0%, within noise.

- Keep the receiver's root scope and inline the shared loop into the two
  callers. With a smaller root scope and a separate call, two threads sending
  and receiving 220,000 integers with `receive-any` took 3.0% longer with
  one endpoint and 3.7% longer with four. With the retained version the
  differences were −0.5% and +0.1% over the same 28 rotating rounds.
  Inlining alone did not recover throughput. The stripped executable
  stayed the same size.
- Keep registration on each selected channel. Tried marking the isolate
  instead, and signalling on every empty-to-nonempty transition without
  a mark. With 10,000 sends to unrelated channels while the builder waited
  for one other channel and then a monitor, the builder entered a condition
  wait 175–202 times across the two alternatives, against twice with
  per-channel marks. Neither gave a consistent throughput gain.

## Copying graphs once for shared storage (2026-12-16, M3 Max, macOS arm64)

Compared with the preceding build, alternating the two executables for
24 pairs on messages and collections and 12 on large graphs and workers.
Times below are medians of paired changes.

- Use the sender's address map as the queue of objects left to scan.
  Its entries already record every copy in discovery order. This alone
  saved 7% sending and receiving an 8,000-element list. The fragment
  can use its remaining inline space after a large block too.
- Share the forwarding routine between collections and receives. Writing
  back the destination after every pair cost 7% collecting a list. Keep
  it local until the end of the spine. With both changes the list
  message took 16% less time and collecting 100,000 pairs took 15% less.
  A common loop over all value fields cost 8% on the list message for
  the sender alone and 16% for both ends. Keep direct pair accesses
  there and use the common field range for sharing and closed builds.
- Plan shared values by the same admission rules as sends and fill the
  program block with the copier for permanent definitions. Bypassing
  the fragment just for leaves did as well on a 4 MiB buffer but missed
  the gain on graphs. Direct sharing saved 42% on the buffer and 34%
  on a cycle containing it, a tree and a list. Sharing lists from one
  to eight workers saved 26–36% despite doing the relocation under the
  program lock. Sharing 8,000 pairs requested 523,264 temporary bytes
  in nine allocations against 654,768 in fifteen. Both kept 16,000
  words. The independent kernel and extension tests were within 1%.
- Laying out shared objects strictly in discovery order scattered the
  pairs of a list among the nodes of a tree in the same graph. Repeated
  reads of the list took 27% longer. Planning the spine at once brought
  the difference to −0.7% and let the scan skip those tails. Sharing
  8,000 pairs then took 33% less time than the preceding build.
- Sending and receiving an integer or a pointer to an already shared
  list on one thread cost about 1.5% more, roughly one nanosecond a
  round trip. Parallel map and worker creation were within 0.2%.
  Kept one send path for these cases.

## When a worker stops blocking definitions (2026-12-17, Apple M3 Max)

A reserved worker counts as running even before attachment. Its end permits another
definition, while destroying the program or reusing its slot also waits for VM teardown.
Both exit and spawn failure clear the argument under the lock. One release predicate covers
both consumers. A four-state classification added names without removing either underlying
fact. The builder and publication checks return static diagnostics so callers raise errors
on the failing path only. Raising inside the checks obscured that distinction for check-roots.

Against the inline checks, eight paired runs of the isolate suite took 411 ms at baseline,
0.5% less with the predicate and 0.4% less with derived states. Definition and typed medians
were within 1%. The predicate kept normalized native traces and JIT allocation unchanged.

## Isolate operations in closed programs (2026-12-17, Apple M3 Max)

Pin the fifteen numbers the port sends in one enum shared by dispatch and dependency
analysis. Only spawn takes a worker name. A computed selector still has to be treated as
a possible spawn. Closed tests check the refusal, an explicit dispatch declaration and
whether worker startup survives alongside a channel-only control.

Against the private ordinal enum and literal zero in closed.c, six rotations of the isolate
suite took 394 ms at baseline, +0.3% with the shared enum, +0.7% with just spawn named
across files and −0.3% with a separate spawn primitive. All three intervals included zero.
Naming only spawn split the numbering. A dedicated primitive still needed the old path for
computed selectors and added a second entry in the compiler and runtime. Kept the shared
enum. Six paired closed builds of depends, shen-git, source-deps and the guide moved between
−1.0% and +2.6% in median time and produced identical image payloads for each application.

## Reading a symbol during first assignment (2026-12-17, Apple M3 Max, macOS arm64)

The kind, function cell, sealed and published flags all share a word with the global
number. ThreadSanitizer caught a plain read of each racing the release operation that
assigns that number, even though none of the four fields changed. A probe read them in
a worker beside 768 first assignments and anonymous installs, with 1,536 worker
collections. Both relaxed and acquire loads passed. The isolate test also reproduced
the race with primitives forced through C, then passed with the fix.

Kept relaxed loads for those fields. The cell lookup retains its arm64 offset load.
Acquire added an address calculation and used LDAPR. C readers that use the number
to address a slot still acquire it. Generated code already loads an aligned word and
uses the number directly in the slot address.

Against plain reads, twelve rotating trials with relaxed / acquire loads moved the
isolate suite by +0.1% / −0.1%, parallel by −0.2% / 0.0%, typed compilation by
−0.6% / −0.1% and loading HTTP response with sealing by −0.4% / −0.8%. No clear
speed difference. Stage 1 images matched with a common build ID.

## Publishing a symbol table in one step (2026-12-17, Apple M3 Max, macOS arm64)

A reader could combine the old capacity with a new array and miss an existing name.
Read-only misses therefore had to retry under the writer lock. Put the capacity and
slots in the same allocation and publish one pointer. Linking each shared array to
the last also removes a separate allocation that could fail during growth. Only
insertion needs the locked recheck, since two writers could have missed the same name.
Private arrays still go away as soon as they are replaced.

Compared the split publication, one pointer and locking every shared probe. In nine
rotations, four VM contexts each interning an existing name 150,000 times took
1.18 / 1.18 / 22.39 ms. Missing functions through the C API took 54.74 / 1.21 /
18.62 ms. After inserting 100,000 names, the arrays including eight retired ones
and the old retirement list took 4,186,176 / 4,186,256 bytes. Locking allowed immediate
freeing and needed 2,097,152 bytes. Peak RSS was 12.23 / 12.39 / 12.17 MiB.

With one pointer, twelve rotations against split publication gave −0.3% on startup
from the image, −0.7% on typed tests, 0.0% loading HTTP response, −0.1% on the C
FFI tests, +0.1% on isolates and −0.3% on parallel. Ten rounds interning 20,000
private names and collecting moved −0.3%. No clear workload gain. Kept the single
publication for the simpler read and growth rules. Stage 1 images with the same
build ID matched across all three.

With a reader paused across three resizes, the split lookup missed an existing
symbol on its first probe. The single pointer found it. Both passed duplicate
insertion and failed growth followed by retry under ASan and TSan.

## Statistics from the exiting VM (2026-12-17, Apple M3 Max, macOS arm64)

ThreadSanitizer caught a worker ending the program reading collection counts
as the builder collected, and native code counts as another worker compiled.
It also caught the builder reading shared counts while a worker interned names.
Skipping the builder's heap census alone left all three reads exposed.

Compared passing the exiting VM through a report registry with calling the
profiler directly and passing the VM to one optional statistics function.
Both passed all three cases, simultaneous exits and exit with the builder
blocked reading stdin. The latter also printed the worker's output and one
profile. The single function removes the registry and the separate query
for the exiting VM. Reporting uses the existing publication and compilation
locks in turn, with neither held during output.

In 24 rotating trials with statistics enabled, the old reports, single
function and registry took 4.55 / 4.49 / 4.54 ms on normal return,
4.76 / 4.83 / 4.80 ms on explicit exit, 6.33 / 6.40 / 6.38 ms for competing
exits and 59.43 / 59.57 / 59.46 ms on typed tests. No clear speed difference.

## An isolate that cannot start says so (2026-12-25)

Under `ulimit -v` on Linux an isolate may find no address space. The C
runtime wrote that to stderr. The Shen/0 one only gave `ended` to a
monitor, so `parallel.map` failed with "channel closed" and no cause.
Print the line again. Retrying with a smaller heap was tried and left
out: one isolate then started at 8 GB, but of eight at once still only
one did, as the first takes most of what is left.

## A stride for each run in the address index (2026-12-29)

Copying a message out looks each object up by its address. The Shen/0 runtime's index puts
neighbours in memory side by side, `(x >> 3) xor (x >> 16)`, and went on by one from a taken
slot. A message that lies in many runs, as rows made with other work in between do, then
piled up: runs that share slots push each other along, and each lookup walks over them all.
The C runtime multiplied the address, so it had no such case.

Now a lookup goes on by an odd stride, a mix of the address's 64 KB region, so a run that
meets another steps clear of it as a whole. In ms, before and after, best of 9 and of 3:

| Message | M3 Max | Ryzen VM |
| --- | --- | --- |
| 100 rows of 1,000 numbers, gaps to 512 KB | 10.8, 5.0 | 10.8, 6.7 |
| 1,000 rows of 1,000, gaps to 64 KB | 95, 54 | 134, 81 |
| 1,000 rows of 1,000, gaps to 256 KB | 197, 55 | 230, 80 |
| 300 rows of 3,000, gaps to 1 MB | 46.9, 48.5 | 67.0, 69.5 |
| One list of 1,000,000 | 48.3, 50.6 | 73.2, 75.0 |
| 20,000 records of two strings and a float | 7.2, 7.5 | 9.3, 10.3 |

So a message in one run pays 2 to 5% for it, and records up to 11%. **Rejected:** C's
multiplication, which scatters neighbours too: one list of 1,000,000 took 1.16 times as long
on the M3 Max and 1.34 on the Ryzen VM, for the same gain on scattered rows. Multiplying only
the address of each 64, 128, 512 or 4,096 bytes was worse than either, up to 5 times as long
for a list of 1,000. Working the stride out only after a collision made no clear difference.

## C addresses without the program lock (2026-12-29)

A program function for C holds its address once it has been looked up. The Shen/0 runtime
took the program lock at each call to read it, where the C runtime read it with one load.
Now a call takes the lock only if the address is not there yet, and looks again under it.
`abs` through `define-foreign`, in ns a call, before and after, best of 7:

| Calls | M3 Max | Ryzen VM |
| --- | --- | --- |
| By the builder alone | 26.3, 25.7 | 41.7, 38.0 |
| By one isolate | 38.3, 25.7 | 48.2, 37.7 |
| By four isolates at once, each | 550, 27 | 75.9, 38.3 |

The store that publishes the address is a release, and nothing else is read through it, so
the load needs no order of its own.

## A poll reads no clock (2026-12-29)

`channel.wait-any` with no time to wait read the clock twice under the lock, to make its
deadline and to compare with it. The C runtime had stopped doing so ("One wait loop for
channels"), and the Shen/0 one did not take that over. Now it gives a poll a deadline that
has always passed. An endpoint that is ready is no longer looked up a second time either. ns
a poll, before and after, best of 5:

| Poll | M3 Max | Ryzen VM | C runtime |
| --- | --- | --- | --- |
| One empty channel | 46.9, 29.8 | 69.4, 38.6 | 11.9, 15.7 |
| Four, the last ready | 63.4, 53.4 | 85.8, 69.9 | 16.7, 24 |

The rest of the difference from C is in the calls between the runtime's own small functions,
which the C compiler inlined.

## Copying pairs directly (2026-12-29)

The sender already plans a list's spine before its heads. When the next entry
names the tail, its offset gives the destination without hashing the tail again.
Use the recorded offset even for a dotted list ending in a large buffer, whose
block can lie outside the fragment. A tail seen earlier still needs a lookup.
Write the two fields directly. Planning a pair also skips checking for channel
endpoints and large objects, and records two words without reading the head.
The two tables grow together, so one capacity check covers both.

On the M3 Max against `fce816d3`, medians of six runs of the message rows in
`tests/bench/operations/isolates.shen`. The order alternated over all six
permutations of the baseline, the first integrated version and the one kept.

| Message | Before | After |
| --- | ---: | ---: |
| Receive three numbers | 405 ns | 241 ns |
| Receive 1,000 numbers | 43.9 µs | 20.2 µs |
| Send 100 rows of 1,000 numbers in one run | 3.93 ms | 1.83 ms |
| The same with gaps up to 64 KB | 3.95 ms | 1.86 ms |
| The same with gaps up to 512 KB | 4.01 ms | 1.91 ms |
| Send 20,000 records | 6.31 ms | 4.61 ms |

In a separate run with the same ordering, mapping `reverse` with four workers
over 32 lists of 5,000 numbers each took 3.51 ms against 5.28. The first version
wrote every field back in the general copier too. Sending a vector of 100,000
immediates then took 727 µs against 643. Keeping the test that skips fields
that need no relocation brought it back to 645 µs.

## One table for the isolate operations (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

Polling an empty channel took 21.4 ns on the M3 Max and 29.7 on the Ryzen, against
11.8 and 16.0 with the C runtime. Traced side by side, both take the lock once, test for a
stop, look at the endpoints and read no clock, in 335 instructions in C and
540 here. C chooses the operation with one `switch`. Here three functions did, each with a
chain of comparisons and a call for what was left, and `channel.wait-any` was behind all of
them. Now `isolates.dispatch` has one jump table with every operation, as C does, and
`channels` exports the operations instead of a second dispatcher.

`isolates.valid?`, which checks an endpoint, looked up the type of the vector again for
each of its fields, and no longer does. The two errors about an endpoint leave the
critical section in the function that raises them.

| ns a poll | 0.21 | before | after |
| --- | --- | --- | --- |
| One empty channel | 11.8, 16.0 | 21.4, 29.7 | 17.1, 24.0 |
| Four, the last ready | 16.6, 24.6 | 36.5, 53.3 | 32.4, 44.1 |

It takes 470 instructions now. Of the 135 left over C, 29 are moves, 28 are branches
and calls, 25 save or restore registers and 22 are loads, in the seven functions between the
primitive and the lock. Other isolate operations are within 2%.

## Where the time of a message goes (2026-12-29, Apple M3 Max and Ryzen 5 5600X)

After pairs were copied directly, sending still took up to 3.7 times as long as in 0.21 and
receiving up to 2.7. The phases were timed apart, in one isolate that holds both ends of a
channel, and both runtimes were read and traced for one message.

The two do not do the same work. C copied each object as it found it, looked each
reference up once, and copied everything again into the receiver's heap, following
references. The Shen/0 runtime first plans where everything goes, then writes one
contiguous block, for which it looks each reference up a second time, and the receiver only
copies the block and adds the same distance to every reference inside. This is more work
for the sender and less for the receiver, and it is kept. The time went to how each step was done.

**A test for a pointer without branches.** Four tags out of eight are those of pointers. C's
compiler made one bit test of the four comparisons, and here there were four branches in each of
19 places. `value.pointer?` now uses the formula that the image loader had already. Sending
takes 3 to 10% less, and receiving a vector of 100,000 elements 70 µs instead of 96 on the
M3 Max.

**Two comparisons for permanent storage.** C kept symbols and program objects in one
range, so one comparison said whether a value has to be copied. Here they are two ranges, and
each check called a function with the number of the area. `storage.permanent?` now compares
with both itself. Sending 1,000 numbers takes 10.7 µs instead of 11.7 on the M3
Max and 16.5 instead of 18.5 on the Ryzen, and 10,000 vectors of 10 1.21 ms instead of 1.31 and
1.65 instead of 1.92. One reservation for both ranges would save two more loads and change
how they are reserved and released on every system, and was not tried.

Tried and left out: letting the compiler merge any function that a constant argument makes as
short as its call. The runtime has 2,007 such calls, and the rule shortened two functions
and doubled the time to compile it.

**Pairs are relocated in the loop over objects.** The receiver found the first field, the number of
fields and the size of each object with three calls, and a fourth went through the fields.
Most objects are pairs, which need none of this. Receiving 1,000 numbers takes 2.3 µs instead of
6.5 on the M3 Max and 3.2 instead of 6.8 on the Ryzen.

**The planner looks at an object once.** It compared the type of each object with five types in
turn, each time from its header, after two tests for channel endpoints that only a
vector can pass. Now it chooses by the type, as C did. It also called a function for
each field of a vector to find that a number needs nothing. Sending and receiving a vector of
100,000 integers takes 254 µs instead of 344 on the M3 Max and 299 instead of 434 on
the Ryzen. Sending a string takes 3 to 10% less.

All of it, with the state before pairs were copied directly as "before". Send and receive, in µs:

| | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| `[1 2 3]` | 0.059, 0.056 | 0.163, 0.093 | 0.080, 0.059 | 0.088, 0.048 | 0.232, 0.115 | 0.116, 0.072 |
| 1,000 numbers | 10.8, 4.6 | 37.3, 9.8 | 10.6, 2.3 | 17.5, 4.2 | 48.7, 10.7 | 16.5, 3.3 |
| 100 rows of 1,000 | 1,500, 910 | 3,729, 939 | 1,183, 194 | 3,237, 543 | 5,463, 1,064 | 2,453, 332 |
| 20,000 records | 3,067, 637 | 6,280, 1,231 | 3,261, 562 | 7,435, 703 | 8,834, 1,537 | 5,041, 779 |
| 10,000 vectors of 10 | 709, 302 | 1,956, 376 | 1,208, 253 | 1,021, 434 | 2,573, 495 | 1,655, 337 |
| a vector of 100,000 | 170, 129 | 624, 149 | 412, 96 | 240, 262 | 884, 199 | 622, 117 |

What is left is the second lookup, which small vectors with references to strings feel most,
and a fixed cost for the smallest messages: sending and receiving `[1 2 3]` takes 130 ns
against 110 and 182 against 145. From 30 numbers on it is faster than 0.21. A
first table of 16 entries in place of 64 gains 3 to 5% for three items and loses 10 to 25%
for 10 to 30.

## A scope monitors its isolates from their start (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

`isolate.spawn-each`, and so `isolate.scope`, spawned an isolate and then asked for a monitor of it with
a second operation. An isolate that ends at once can have its record used again between the two,
if another isolate spawns one then. The monitor finds a record with another generation, so it cannot say why its
isolate ended, and says `ended`. A scope took that for an isolate that could not start, and raised.
Six isolates that each ran 1,000 scopes in turn, each scope with one isolate that returns at once, failed
in most runs on the Ryzen and in some on the M3 Max. The C runtime does the same.

Operation 15 of `shen-jit.isolate` spawns and gives `[I | Monitor]`. The monitor is attached under the same
lock that takes the record. The C reference has the operation too, as it runs the same port.

The operation first took the monitor's receiver from its caller, and a review found what that allows. A receiver that
watched another isolate watched the new one instead, and one given to another isolate became a monitor
there. Checking the owner and the state of what is passed was the other way out. Now the operation makes the channel, so there is
nothing to check, and `spawn-each` keeps the pair as it gets it. A program that calls `isolate.spawn` and then `isolate.monitor` can still get
`ended`, as [the guide](../isolates.md) says.

Not done: keeping a record until someone has asked why its isolate ended. Most isolates are
never asked about, and their records would stay.

## What it costs to start and end many isolates (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

With hundreds of isolates alive, one took up to twice as long to start and end as in 0.21. A trace of
500 on the Ryzen showed why. Each isolate made 32 calls that map, commit, unmap or advise memory, and
14 in 0.21. All of them take the lock on the process's memory, and so does the first touch of each page, so
isolates that start or end at the same time wait for each other in the kernel.

The Shen/0 runtime gave each of an isolate's areas 64 KB of its own, at an address of its own.
Four of them (handlers, comparison, conversion for C and I/O buffers) were separate mappings, each
mapped, committed and unmapped by itself. C had all of this in one block, with small tables from
`malloc`.

**One block for the small areas.** They follow the header's words, at their real sizes, and one
call commits them. An isolate now makes 15 such calls. A table that outgrows its place moves out, as it moved before.

**Fewer pages touched.** An isolate touched 13.7 pages for the first time, where in 0.21 it was 5.7, and now it
is 10.7. It copied 4 KB for the name of a directory, of which it now copies the part in use. The handler
table was on a page that nothing touched until the isolate ended, when it runs its last function under a
handler. With 1,000 isolates ending together, each then waited for the lock that all the others needed to unmap
their memory. Before the table moved to a page already in use, ending 1,000 took 300 µs for
each in half of the runs. The median is now 34 µs, and 36 in 0.21.

Start and end, in µs for each isolate, medians:

| | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| one at a time | 24.5 | 22.4 | 21.4 | 42.7 | 57.9 | 54.3 |
| 20 alive | 75.9 | 105.8 | 78.3 | 48.2 | 78.9 | 63.1 |
| 100 alive | 142.3 | 204.7 | 152.2 | 50.2 | 77.5 | 66.8 |
| 500 alive | 173.7 | 275.9 | 226.3 | 59.3 | 102.1 | 69.3 |
| 2,000 alive | 162.6 | 312.6 | 249.7 | 61.8 | 193.5 | 86.5 |
| by four isolates at once | | 69.1 | 56.2 | | 88.4 | 57.3 |

There is no time for the last row in 0.21, as its scopes fail there in the way described above.

Reusing a worker's mappings on Linux, as on macOS, was not tried. It helps isolates that start one after
another, and not many that are alive at once.

**The thread is created without the isolates' lock.** `isolate.spawn` held the lock while it created
the thread, so that the new isolate could not run before the channels it was given were
its own. Creating a thread takes 10 µs or more, and the new isolate, like every other one,
needs the lock at its start and at its end. C handed over the channels first and created the thread
after releasing the lock, and so does the runtime now. If there is no thread, it takes everything
back. The attributes of the thread were in a block that the lock protected, and are now on the
stack, as in C. A thread can end before its spawner has stored it, so its record is not used
again until then. That is the one new rule: C needed none, as it never waits for its threads.

On top of the block above, with 0.21 again for comparison:

| | M3 Max: 0.21 | block alone | now | Ryzen: 0.21 | block alone | now |
| --- | --- | --- | --- | --- | --- | --- |
| one at a time | 24.5 | 21.4 | 21.4 | 42.7 | 54.3 | 46.7 |
| 100 alive | 142.3 | 152.2 | 144.3 | 50.2 | 66.8 | 63.7 |
| 500 alive | 173.7 | 226.3 | 199.0 | 59.3 | 69.3 | 57.0 |
| 2,000 alive | 162.6 | 249.7 | 184.9 | 61.8 | 86.5 | 68.7 |
| by four isolates at once | | 56.2 | 49.3 | | 57.3 | 57.5 |

Without the block it gained nothing: the isolates then waited for the kernel's lock instead.

## The builder collects without the program lock (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

The builder held the program lock for all of a collection while other isolates ran. An isolate that made a new name or
called a function for the first time waited until it was over. The C runtime held its lock only
while it swept native code.

Now the builder takes the lock in two places. One is where it asks whether there are names that its index lacks, as an isolate
that adds a name sets that flag for a moment. The other is the sweep of native code, which shares its
free memory with compilation. All else that a collection writes is the builder's own: its heap, its large blocks,
its files, and the slots of its functions' constants with their owners. It reads the bounds of the program and
the flags of symbols, which only grow while it runs.

An isolate made 400,000 new names while the builder allocated and dropped lists, with a long list kept alive.
Time for each name, and the longest that one took, medians of three runs:

| | M3 Max: 0.21 | before | now | Ryzen: 0.21 | before | now |
| --- | --- | --- | --- | --- | --- | --- |
| the builder waits | 84 ns, 2.4 ms | 131, 4.6 | 133, 4.6 | 163 ns, 7.1 ms | 232, 10.6 | 231, 11.3 |
| 1 million pairs alive | 99 ns, 2.7 ms | 293, 4.9 | 175, 5.1 | 277 ns, 16.8 ms | 690, 14.5 | 408, 15.5 |
| 10 million pairs alive | 94 ns, 2.6 ms | 239, 26.4 | 171, 5.1 | 343 ns, 16.7 ms | 721, 39.1 | 451, 12.7 |

The longest waits that are left are those for the table of names to grow, as in 0.21.

`tests/isolate-collections.shen` has isolates add names, globals, shared values and compiled code while the
builder collects every 1,000 words. Without the lock around the sweep it crashed in 4 of 6 runs on the M3 Max,
and without the one around the names in all 6.

**Releasing the lock only while survivors are traced** was tried first and gained little, 25 ms to 21:
a long list is copied when the roots are scanned, before that.

**What a new name still costs** (1.5 to 1.8 times 0.21, 60 ns against 35 on the M3 Max with 2,000 names). A trace
of one name with its `str` and `cn` has 1,668 instructions, and 1,032 in 0.21. No part stands out: classifying the
characters takes 80 more, the recursive lock 75, making room for one symbol 100, and `str` and `cn` 100. Two changes made no
difference: searching only one of the two tables under the lock, and classifying the name before taking it,
which did not help four isolates at once either.

## One loop finds the channel that is ready (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

A poll ran 451 instructions, and 335 in the C runtime. The rest of the work was the same, over more functions:
`ready` walked the list and called `check` for each channel, which called `valid?` and `find`, each with a frame of its
own except `find`. Measured apart, an empty, a ready and a closed channel cost the same, and each further channel
in the list about 3 ns more than in C.

- `check` is now part of `ready`, one loop as in the C reference, with its errors after it.
- `valid?` compares the whole header with that of a vector of 3, and tests with one mask that the index is a fixnum
  from 0. It then needs no frame, which every operation on a handle gains. The first version compared the
  bit that marks a shared vector too, and so refused the handles in shared values: a send and a monitor raised, and a
  kill did nothing. A review found it, as no test shared a handle. The bit is now set on both sides before
  comparing, which costs nothing on the M3 Max and up to 0.2 ns a channel on the Ryzen.
- The dispatch tested two rare operations before every other one. It tests them only while there are no isolates.
- `interrupt.take?` reads the handlers' depths only when the flag is set.

404 instructions are left. ns a poll, best of 27:

| `channel.wait-any` with a time of 0 | M3 Max, 0.21 | Before | Now | Ryzen VM, 0.21 | Before | Now |
| --- | --- | --- | --- | --- | --- | --- |
| One channel, empty | 11.7 | 17.2 | 14.8 | 15.4 | 23.1 | 20.4 |
| One, ready | 11.7 | 17.9 | 15.4 | 16.3 | 24.3 | 21.7 |
| One, closed | 12.0 | 17.6 | 15.5 | 16.3 | 24.4 | 21.9 |
| Four, all empty | 16.1 | 30.1 | 23.6 | 23.3 | 40.0 | 31.5 |
| Four, the last ready | 16.0 | 31.0 | 24.1 | 25.0 | 41.2 | 32.7 |
| Sixteen, all empty | 36.8 | 84.0 | 60.0 | 54.8 | 107.7 | 76.0 |

The launcher's size is the same. `make bench-operations` has the cases apart.

**`valid?` and `find` written out in the loop** gained 0.5 ns more for one channel, 3 for four and 13 for sixteen on
the M3 Max, and 0.4 to 9 on the Ryzen. That would be a second copy of what makes a handle valid, so they stay
calls. What else is left is spread over the primitive's entry, the dispatch and the
functions around the lock.

## Trying the program lock again before sleeping (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

A new name in an isolate takes 1.7 times what it took in 0.21, and from four isolates at once 1.5 times. Traced on the
M3 Max, a name of 11 characters runs this many instructions between taking the lock and releasing it:

| Under the lock | Now | 0.21 |
| --- | --- | --- |
| Classifying the characters | 192 | 0, as it does it before (134) |
| Taking a slot, with room for its function and arity | 142 | 88 |
| Copying the name out of the heap | 95 | 80 |
| Searching again | 45 | 17 |
| Filling in the symbol and both tables | 158 | 81 |
| Taking and releasing a recursive lock | 175 | 73 |

**Doing less there changed nothing that can be measured.** With one isolate on the M3 Max, of 64 ns: clearing the cells
of 64 symbols at a time instead of one's, 76 instructions less, gained 0 to 1 ns; classifying before the lock
none; both, with four isolates, 0 to 6%. A plain mutex whose owner and depth we keep ourselves gained 2.5 ns on
the M3 Max and none on the Ryzen. It is also wrong as it stands, since a worker that compiles does so as the
builder and takes the lock again under that identity.

**What costs is sleeping.** A thread that finds the mutex taken goes to the kernel at once and has to be woken, which
takes far longer than the lock is held. A first version tried up to 100 times before that, which the next entry
corrects to 20. macOS and Linux have
`pthread_mutex_trylock`, static Linux got one of its own, and on Windows a critical section does it given a count. Best
of 25 runs, ns a name, in the benchmark's loop with `str` and `cn`:

| Isolates at once | M3 Max, 0.21 | Before | Now | Ryzen VM, 0.21 | Before | Now |
| --- | --- | --- | --- | --- | --- | --- |
| One | 62 | 108 | 108 | 97 | 158 | 158 |
| Two | 312 | 583 | 334 | 347 | 577 | 480 |
| Four | 1,150 | 1,614 | 1,221 | 1,059 | 1,541 | 1,202 |

On static Linux two isolates went from 811 to 634 and four from 1,643 to 1,129. On Windows four went from 1,077 to 965,
and two did not change. With 25 tries the M3 Max gained more with four isolates and the Ryzen less, with 400 the
other way round.

**Watching a word that says whether the lock is held**, and taking the mutex once it is free, needs no
`trylock` but gained nothing: all that wait then rush at the mutex, and all but one sleep.

What is left with one isolate is spread over the whole path of a name, 1,650 instructions against 1,040.

## How often to try the program lock (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

The entry above measured up to four isolates, and only the time that passed. Here every isolate makes names, or one
compiles functions while the others make names. Medians of 5 runs, ms that passed and ms of processor time:

| M3 Max, 16 cores | 0.21 | No retry | 20 | 100 | 1,000 |
| --- | --- | --- | --- | --- | --- |
| 4 make names | 44, 121 | 69, 186 | 45, 126 | 77, 256 | 115, 424 |
| 16 | 42, 510 | 76, 902 | 74, 954 | 389, 5,517 | 471, 7,026 |
| 64 | 44, 581 | 73, 1,003 | 70, 947 | 405, 6,021 | 531, 8,033 |
| 1 compiles, 20 make names | 18, 207 | 37, 388 | 37, 384 | 175, 2,512 | 197, 2,831 |

With many threads, 100 tries took five times as long as none and six times the processor time, as each try takes the
cache line from the thread that holds the lock. On the Ryzen VM, with four processors, 4 isolates took 72 ms without a
retry, 68 to 70 with 20, 64 with 40 and 57 with 100, and 16 took 64, 61, 60 and 57. Isolates that only compile take the
same time with any count up to 100 on both. It is now 20, which keeps the gain with four isolates on the M3 Max and loses
nowhere against no retry. The Ryzen VM gives back most of its gain with four.

The static Linux mutex was traced again by hand: a failed try leaves its word alone, so no wake that another thread is
owed can be lost.

## Less machinery around a worker (2026-12-30, Apple M3 Max and Ryzen 5 5600X)

A review of isolates as one design, after the changes above:

- **A worker's areas take their sizes from `storage.maximum`.** The layout repeated those of the arguments, the API roots, I/O
  and the paths, so a larger maximum in one place would have let an area grow into its neighbour. Now it names only
  what is ready at the start, and an area that cannot move gets its maximum.
- **A monitor's channel holds the address of the record it watches.** It held the index and generation. The channel
  forgets the record as it is told, and a record is only used again after that.
- **A thread that ends and one that never started leave through the same function.** Undoing a spawn had its own copy of the
  counting and did not wake a builder waiting for the last isolate, which cannot be waiting then but would have to be
  shown again after each change.
- The group no longer keeps the builder, which each record has, nor whether the builder is waiting: a signal nobody
  waits for costs nothing.
- An isolate whose memory runs out late in its start now says so, as one that fails early did.
- A collection of the builder takes the lock once, to sweep native code, and not also to index names: with isolates, a name is
  published as it is made.

Starting an isolate, polling and messages take what they did, within 3%, except that receiving a list of three takes 7%
longer on the Ryzen VM, about 20 ns.

**Kept, as the shorter form cost time:** `storage.permanent?` written out (through `contains?` messages take 12% longer),
the test for a pointer before the call in `share.fields`, and that of the size before the type in `share.record` (3% on
20,000 records). The spare worker on macOS halves a start, 23.7 against 53.2 µs. The record's states
`starting`, `ended` and `killed` each tell apart two moments that a thread's own number cannot.
