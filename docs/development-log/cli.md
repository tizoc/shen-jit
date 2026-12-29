# The REPL, errors, profiling and saved programs

[Development log](../development-log.md) · [Terms and machines](../development-log.md#terms-used-throughout)

## The REPL and small decisions

- **Host values and module roots** (2026-12-16, Apple M3 Max, macOS
  arm64, against the build after numbering nested code). Use the same
  rooted assignment for the host strings, standard streams and isolate
  flag. Check that interning succeeded before taking a global slot.
  Module paths and command-line arguments also share one operation for
  adding a string to a rooted list. Eight injected interning failures
  at startup and stage 1 exited with status 1.
  - Tried setting the module roots from Shen. A saved builder with a
    six-line C bridge and 15 lines of Shen replaced 35 lines of C.
    That saves at most 14 lines before keeping the helper and its
    dependencies in closed programs and matching the path length limit.
    The bridge set two globals and called guest code before the entry
    point. Over 50 pairs, startup took 0.7% longer for an empty search
    path, 2.7% longer for three directories and 1.8% longer for 500.
    Keep the direct C construction.

- **End of input ends the process, status 0 (2026-11-01).** The kernel's REPL, and so Shen/Scheme, prints "empty stream" at every
  prompt for ever, so piped input never finished. A read in user code still raises the error.
- **Line editing (2026-11-01):** documented `rlwrap`. `isocline` and `replxx` were rejected as more than this needs.
- **`(shen-jit.exit N)`, no plain `exit` (2026-11-02):** a sealed `exit` would refuse programs that define their own.
- **`track`, `spy` and `step` checked (2026-11-02), nothing to change.** `track` is refused on sealed definitions.
- **Found by a review of the rest of the runtime (2026-11-10),** each with a check in `tests/cli.sh` that failed before:
  - A size setting took what `strtoull` gave: `1` to `7` bytes and `garbage` meant no limit, `-1` a huge one,
    `8MBogus` 8 MB, and a large G value wrapped to 0. Sizes are now digits and at most one K, M or G, rounded up to a
    word; anything else ends the process with a message, and an empty value is unset.
  - Looking up the executable on PATH took a directory named `shen-jit` before the binary, which the shell had passed
    over, and failed to load an image from it. It takes regular files only.
  - A failed `shen-jit.install` kept the constant slots it had filled as roots: 100 failures with a 400 KB constant
    ran out of an 8 MB heap. They are cleared and freed.
  - **Left as they are:** the C reader, which reads only the stage 0 files the build makes, has no nesting limit, reads
    number tokens of 64 bytes or more as symbols, rounds `2305843009213693951.0` through a double, keeps `8e0` a real
    and reads `+1.5` as a symbol. None of these occurs in what it reads; Shen source goes through the kernel's reader.

## Ctrl-C and standard input

- **Design (2026-11-02).** The handler only sets a flag and clears `check_limit`, the limit compiled code checks at function entry.
  Lowering `stack_limit` itself was rejected: it is also the dirty mark above which slots are clear.
- **Loops pay only under the REPL.** Self tail calls jump past the entry check, so loops test the flag at the back edge. That cost
  6 to 16% on the tightest loops and 2.6% over the canonical benchmarks, so only code compiled once the REPL catches Ctrl-C has it.
  Under `script` and `eval` SIGINT keeps its default and ends the process.
- **A program's `trap-error` cannot swallow it:** "interrupted" is raised again at every check until the REPL's handler is innermost.
- **Three bugs, each found by a real Ctrl-C through a pty (2026-11-04),** which earlier tests had missed:
  - At the prompt, or in a program reading stdin, it was dropped, so a half-typed expression could not be abandoned.
  - A loop compiled before the REPL started, as `eval -l FILE -r` allows, had no check, and with SIGINT caught nothing could stop
    it. The REPL now has all code compile again: 2.35 to 2.68 ms to start it, nothing for `script` or `eval`.
  - One landing while the REPL printed its prompt or an error, outside its handler, ended the REPL with "uncaught error:
    interrupted". It is now dropped: about 680,000 signals in 2 s, three runs, where before it died within 966.
- **stdin has its own buffer and read (2026-11-04),** which fixes the first bug. stdio's read would restart after a signal under
  `SA_RESTART`, which writes need, and does not say when it is about to wait. The wait is in `select`, which a signal always ends,
  and only the wait is without the lock. Threads block SIGINT, so that it reaches the main thread.
- **`read-byte` on a pipe a program opened (2026-12-29).** Since input files have a buffer of their own, any signal
  that ended the wait raised "read-byte: Interrupted system call". On macOS 0.23 did so too, but its static Linux build
  read again. After Ctrl-C the flag stayed set as well, so a program's `trap-error` caught the read's error first. Now
  Ctrl-C raises "interrupted", and after any other signal the read goes on. Reading again whatever the signal was
  rejected: in the C runtime Ctrl-C leaves such a read blocked. The flag is checked before each read, as for stdin,
  and not after one that a signal ended: a handler that read again waited until a second Ctrl-C, in 0.23 too.
- **A signal while `pr` or `write-byte` waits is left to the host (2026-12-29).** If its handler was installed without
  `SA_RESTART`, the write raises "Interrupted system call" and output is lost. Of 200,000 bytes sent to a full pipe,
  8,192 arrived on macOS and 65,536 on Linux arm64, and all of them with `SA_RESTART`. The guide and `shen_embed.h` now
  ask hosts for it. Writing again could repeat a byte, as C does not say whether it kept the one that failed. An output
  buffer of the runtime's own would know, but a host that exits without closing the runtime would lose what is in it.

## Backtraces (2026-11-02)

Built from a table of call sites the JIT records when it compiles, so nothing is paid until an error asks.

- **When to capture took two tries.** "No handler is active" cannot work, as the kernel's REPL wraps every evaluation in `trap-error`.
  "The REPL's handler is innermost" is not enough either: with typechecking on, the kernel raises again from its own frames. A trace
  is kept when the innermost handler, if any, belongs to a frame at or below the REPL's, only if the walk reached the expression being
  evaluated, and only the first in each evaluation.
- **Rejected: breakpoints, stepping and inspecting locals.** They need an interpreter or deoptimisation back to bytecode, the machinery
  that made the earlier prototype large.
- **Inlined bodies (2026-11-03)** stay in backtraces, at a cost in the first version: `h_prim` noted its own return address, so it kept
  a frame, about 1 ns on every primitive called through C (`append` 1.21, `trap-error` raising 1.22 to 1.33). Slow paths in inlined
  bodies now store the site themselves.
- **Saved programs printed no backtrace (2026-12-14, macOS arm64).** An open or closed executable that called `hd` on a number
  printed only the error, although `shen-jit.backtrace` just before it returned the frames. The walk never reaches `eval-kl` when
  `main` calls a saved entry directly, and only the launcher needs that boundary, to tell running code from reader and checker errors:
  `main` now marks the VM. The closed build then differed from the sealed one in `tests/closed.sh`, as it dispatches through
  `shen-jit.apply`, whose nested call pushes a handler that always passes the error on. Those handlers are counted apart, so they
  allow a trace inside the callee, while a guest handler or a foreign callback still stops capture. The walk still stops at C. Without
  the mark, both new cases fail; without the count, the existing `raises` case does. Found while prototyping source locations
  in backtraces.

## Profiler and heap statistics

- **`SHEN_JIT_PROFILE=1` (2026-11-02)** prints a flat profile from a SIGPROF timer, in about 180 lines of C. Not on Windows.
- **Its bias misled us once.** Samples land where system calls return, so it over-counts C. Loading 9,000 definitions it gave 23% to
  SLJIT's executable allocator; timed directly, all JIT compilation took 23 ms of 645. Time a profile's claim before acting on it.
- **`SHEN_JIT_STATS`** prints collections and pauses (2026-11-01), then the live heap by type after a final collection (2026-11-02).
  That showed two thirds of the live heap at startup was kernel bytecode (707 of 1,113 KB); packed bytecode followed the same day,
  699 to 181 KB, and the image 1.22 to 0.70 MB.
- **Neither report came once a thread had started (2026-11-10),** as the process then ends with `_exit`, which skips
  `atexit`. They register through `thread_at_exit`, which `thread_exit` runs first.

## Saving programs

- **`--save IMAGE` and the single-file executable (2026-11-02).** An image saved with `-q` kept its `*hush*` and printed nothing. On
  macOS `codesign --verify` rejects an appended image, which matters only for notarized distribution.
- **`(shen-jit.save-executable Path Entry)` (2026-11-03)** writes a binary from inside Shen with no build directory, about 1.0 MB and 90
  lines of C. It never returns, as an image holds no frames, so it works from any depth.
- **Bug (2026-11-04):** it interned its entry-point symbol and kept only the cell. Nothing else reached that symbol, so a collection
  could free it, and the saved binary ran as the launcher. It reproduced at GC stress 1 and 10, and at 1000 on a release build.
- **Shebang scripts (2026-11-02):** the port's `read-file` drops a first line starting with `#!`; `read-file-as-bytelist` does not.

## Errors and messages (2026-11-02)

- **Errors name their values:** `"A" is not a number` where the message began with nothing, `undefined function foo`, `foo: expected 2
  arguments, got 3`. The printer stops after 60 bytes, which also ends a circular value.
- **Cost:** raising is unchanged, and quiet handlers build nothing. A handler reading the text of a failed `<-address` took 44 ns per
  raise, where the old message without a value took 17. The printer avoids `snprintf`, at 145 ns at first.
- **`SHEN_JIT_MAX_HEAP`** raises a catchable "out of memory". At the limit the last tenth of the heap is a reserve: without one, a heap
  full of live data left no room for the error, and the handler received `[]`.
  - **Two holes in it,** found by reading the primitives (2026-11-10). Primitives that make a real or a string returned the
    constructor's failure without raising, so at the limit `(* 1.5 X)`, `str`, `get-time`, the wide reads and `bytes->string` of
    a pointer gave the handler `[]` again, and the process ended. The 15 places now go through one `made`, as `ffi.c` does. And a
    large object made after a collection left the area the room the limit had left it then, so small objects beside it could
    take the heap past the limit until the next collection: 3.5 million pairs beside a 4-million-word vector, under 64 MB. It
    now takes its words from that room.

## String escape CLI check (2026-11-07)

- Windows x86-64 CI failed only `escape-source`: its non-ASCII grep check rejected output that displayed
  the expected lambda and emoji. The same run passed all 1,088 eval-kl cases, including the UTF-8 byte
  values. The fixture also printed a standalone byte 233, which is deliberately preserved by `n->string`
  and is not valid UTF-8 by itself. A text search over that output is not a portable byte assertion.
- The fixture now prints byte lists as ASCII and checks exact lines for both source escapes and
  `read-from-string`, including preservation of byte 233. No runtime behavior changes. The fast tier
  passes on macOS arm64, including all 198 CLI checks; shell syntax and whitespace checks pass too.

## File read errors (2026-11-07, macOS arm64)

- Reading a directory returned an empty string or byte list, or -1 through `read-byte`, although stdio set
  its error indicator. `read_file` now checks that indicator after each `fread`, saves the error before
  closing, and frees its buffer before raising rather than returning partial data. The ordinary file
  path of `read-byte` checks it when `fgetc` returns EOF too. Actual EOF and empty files keep their results.
- Against the previous binary, four CLI regressions failed and the runtime test reported two failed checks.
  The CLI reads a directory through both whole-file helpers and twice through a stream on POSIX; a
  write-only stdio file exercises a failed read in the C runtime test without relying on directory opening.
  Empty-file tests check both whole-file results and repeated EOF. The fixed runtime passes its tests and all
  196 CLI checks. This changes error handling, with no performance claim.

## A failed `--save` says so (2026-12-25)

The Shen/0 launcher exited 1 without a word when `--save`, or stage 1 in
the build, could not write its image. The C launcher named the file. The
message belongs to `launch`, which both paths go through: `save` cannot
import it, as the test probes build the runtime without it.

## The mode of a saved executable (2026-12-25)

A saved or built executable was 0755 whatever the umask, so under 077 any
local user who reached it could read the heap in it. The C launcher does
the same. mkstemp makes a private file and chmod ignores the umask, so
compute the mode from it. POSIX can only read the umask by setting it.
Set 077 for that moment, so that a file another thread makes is private
rather than open. Windows ignores the mode.

## A semispace over 64 GiB (2026-12-25)

The Shen/0 launcher exited 1 without a word when `SHEN_JIT_SEMISPACE` was
over 64 GiB, the largest region it reserves. Take the largest instead, as
`SHEN_JIT_MAX_HEAP` does.

## Retry a large initial heap (2026-12-25)

Clamping 65 GiB to 64 GiB still asked for three writable 64 GiB regions.
The CLI test passed on macOS but failed to load the same small image on
the Linux and Windows CI machines. Keep the requested maximum and retry
the initial allocation at the usual size, allowing for the image.
A probe with a 16,384-word reservation and a 32,768-word request used
to fail. It now gives a 1,024-word image a 4,096-word allocation window
and still refuses an image larger than the reservation.
