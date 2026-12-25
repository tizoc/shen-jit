# Isolates

An isolate runs a function of one argument that the program defined, on an OS thread of its own. Isolates share the
program's code and nothing else: each has its own heap, globals and property list, and they talk through channels.
They run on several cores at once, within one operating-system process;
[subprocesses](processes.md) are other programs.

## Scopes

A scope keeps the isolates of a call from outliving it, and is the way to spawn them. `(isolate.scope F)` calls `F`
with a scope, in which `(isolate.spawn-in Scope G X)` runs `G` in an isolate of its own, with a copy of `X`, and
returns the isolate. Once `F` returns, the scope waits for each isolate spawned in it to end, and gives what `F` gave.

```shen
(define fib 0 -> 0 1 -> 1 N -> (+ (fib (- N 1)) (fib (- N 2))))
(define fib-of [N Out] -> (channel.send Out [N (fib N)]))

(let Replies (channel.new 4)
     Out (channel.sender Replies)
  (isolate.scope
    (/. Scope (do (map (/. N (isolate.spawn-in Scope fib-of [N Out])) [27 28 29 30])
                  (map (/. I (channel.receive Replies)) [1 2 3 4])))))
\\ [[27 196418] [28 317811] [29 514229] [30 832040]], in the order they finish
```

- **Failures:** if an isolate ends with an error, or is killed, the scope kills the others as soon as it sees it, and
  raises that error once all have ended. `isolate.spawn-in` raises it too, if it sees it first.
- **If `F` raises,** or the scope's wait does, it kills those still running, waits for each to end, and raises the
  same error. A kill of the isolate that waits does not cut the wait short: it raises "killed" once the wait is
  over, so that a scope in a killed isolate waits for its own too. After a Ctrl-C, the REPL kills what the input
  spawned instead.
- **A kill takes effect at a channel operation,** as [Ending and killing](#ending-and-killing) says: an isolate
  busy computing goes on until its next one, so the wait after a failure lasts until then.
- **A scope belongs to the isolate that made it:** spawning in it from another isolate, or once it has returned,
  raises. A scope that a server keeps open reads the monitors of those that have ended as it spawns more, so that it
  does not grow with each isolate it ever had.

[`lib/parallel.shen`](parallel.md) gives `(parallel.map N F Xs)`,
which maps a function named `F` over `Xs` with at most `N` isolates, and returns once all have ended.

`(isolate.spawn F X)` spawns outside any scope: the isolate is the program's, and nothing waits for it or stops it
unless the program does, through a [monitor and a kill](#ending-and-killing). That suits a supervisor that keeps
track of its isolates itself, as the [HTTP listener](http-listener.md)
does with its connections, or one isolate handed to other code to keep; elsewhere, use a scope.

## Channels

- **Channels:** `(channel.new N)` makes a channel that holds up to `N` messages, from 1 to 2^24, and returns its
  receive endpoint, which only the isolate that made it reads. `(channel.sender R)` gives a send endpoint, which can go
  anywhere.
  `channel.send` waits while the channel is full and `channel.receive` while it is empty;
  `(channel.receive-any [R1 R2 ...])` gives `[R Message]` from the first that has one, and
  `(channel.wait-any [R1 R2 ...] Ms)` gives `[ready R]` for the first that has a message or is closed, waiting at
  most `Ms` milliseconds, a whole number up to a day, or `[timeout]` if none has by then, and receives nothing.
- **Closing:** a sender's `(channel.close S)` ends the stream: the receiver gets what was queued, and then a receive
  raises "channel closed". `(channel.next R)` reads a stream instead, giving `[ok Message]` for each message and
  `[closed]` at its end. Inside a namespace, write the patterns as `(with-externals [ok] [ok Message])`
  and `(with-externals [closed] [closed])` to keep both tags literal. The receiver's close drops what is queued.
  Sending on a closed channel raises "channel closed". A channel is freed when its receiver closes it,
  reads its end, or ends, and not before.
- **What crosses:** an argument or a message is copied, with its sharing and cycles. Symbols are the same in every
  isolate, so a function goes by its name, and the isolate that gets it calls `(fn F)`. A lambda or `freeze` written in a
  definition and capturing nothing, `(fn add)` included, is made once, with the definition, and crosses by pointer.
  Other closures, `fn`'s of a name in a variable among them, streams and pointers are refused. A receive endpoint
  moves to a new isolate only in its argument, marked with `(channel.give R)`, and its old holder can no longer read it.
- **An isolate starts as a program does:** its globals are unbound and its property list is empty, so it takes what
  it needs from its argument. Only the program's first isolate, the builder, defines: `eval`, `load` and the like
  raise an error in any other. Its heap starts at 128 KB and grows; `SHEN_JIT_MAX_HEAP` and `SHEN_JIT_GC_STRESS`
  apply to each isolate's heap, and `SHEN_JIT_SEMISPACE` to the builder's alone.
- **The program is fixed while isolates run:** defining raises an error in the builder until every other isolate has
  ended, as a monitor tells, or a scope's return. Define everything first, then spawn. Isolates cannot compile either, so a program whose
  isolates parse with grammars calls `(grammar.finish)` before it spawns them, as `http.listen` does.
- **Symbols are shared:** a symbol made in any isolate is the program's, and stays for as long as it runs, so names
  that come from outside, such as a request's, belong in strings.

## Ending and killing

An isolate ends when its function returns, or raises an error that nothing catches, which is printed to stderr.
`(isolate.monitor I)` returns a receive endpoint that gets `[down I Reason]` when `I` ends, or at once if it has, and
is then closed, so that a second receive raises "channel closed", the reason being `normal`, the error's message,
`killed`, or `ended` for one that could not start or ended long enough ago that its record was used again. One that could
not start also says so on standard error. Under a limit on address space (`ulimit -v`), set `SHEN_JIT_MAX_HEAP`, so that
each reserves less.

`(isolate.kill I)` raises "killed" at `I`'s next channel operation, waking it if it waits on a channel, so that its
handlers can clean up; an isolate busy elsewhere goes on until then, or until it calls `(isolate.check-kill)`, as
socket waits, connecting included, and reading standard input do every 100 ms at most; on Windows, a kill reaches an
isolate waiting for standard input only once input comes. Killing the builder, or an isolate that has ended, does
nothing.

`(isolate.self)` is the isolate running. The program ends when the builder does, or when any isolate calls
`(shen-jit.exit N)`; if several end it at once, the first does, and its status is the program's.

## Starting several outside a scope

`(isolate.spawn-each F Args G)` spawns `F` with each of `Args`, each with a monitor, and gives `(G Started)`,
`Started` being `[[I | Monitor] ...]`. If a spawn fails, or anything after it raises, `G` included, it stops those it
started, as `(isolate.stop-each Started)` does: kills them, waits for each to end and closes the monitors, so that
none is left waiting on one that is gone. Unlike a scope, it does not wait for them once `G` returns: what `G` gives
back may hold isolates that go on, for its caller to end.

## Sharing data

`(isolate.share X)` copies `X` once, with its sharing and cycles, into storage outside every heap, and gives the copy,
which crosses to isolates by pointer rather than being copied again, as a large table many isolates read would. Any
isolate can share. Nothing changes a shared value: a store into one of its vectors or byte buffers raises, and a
shared dictionary cannot change. It is never freed. What cannot be sent cannot be shared.

## Types, namespaces and saving

- **Worker names.** `isolate.spawn-in`, `isolate.spawn` and `isolate.spawn-each` take an `(isolate.worker A)`.
  The name of a one-argument function with signature `A --> B` has this type. For example,
  if `double` takes a number, write `(isolate.spawn-in Scope double 21)` or
  `(isolate.spawn-each double [1 2 3] G)`. Shen checks the payload or each list element
  against `A`. Passing `(fn double)` or a lambda gives a type error. A helper that forwards
  a worker can declare its parameter as `(isolate.worker A)`.
- **Types and namespaces.** An isolate has type `isolate`, a scope `isolate.scope`, and endpoints have types
  `(receiver A)` and `(sender A)`, where `A` is the message type. Results have datatypes including
  `isolate.down` for a monitor's message, whose reason is an `isolate.reason`, `isolate.started` for what
  `spawn-each` gives, and `(channel.next A)`, `(channel.got A)` and `(channel.ready A)` for what `channel.next`,
  `channel.receive-any` and `channel.wait-any` give. `isolate` and `channel` are namespaces: their functions are
  system functions, which any namespace names as they are, and a client can also write `(use channel => c)` and
  `(c.send S X)`. In a namespace, keep the types `isolate`, `receiver` and `sender`, and the tags `ok`, `closed`,
  `ready`, `timeout`, `down`, `normal`, `killed` and `ended`, with `externals`.
- **Endpoint and reason types.** `channel.close` expects a `(channel.endpoint A)`, so it accepts
  either a receiver or a sender carrying `A`. A mixed list `[R S]` typechecks when a function
  expects or returns `(list (channel.endpoint A))`. Given a receiver `R` and a sender `S`,
  `(length [R S])` alone leaves the element type open. Use `(length (endpoints R S))`
  with the helper below. In `[down I Reason]`, the expected `isolate.reason` type accepts a string.

  ```shen
  (define endpoints
    {(receiver A) --> (sender A) --> (list (channel.endpoint A))}
    R S -> [R S])
  ```

- **Saving:** `shen-jit.save-executable` refuses while other isolates run, and in any isolate but the builder.
  `--save` writes the builder's image even so, as the program ends then: what isolates hold is not saved, and what
  they add to the program meanwhile waits until the image is written. An endpoint or isolate saved in an image
  belongs to the run that saved it: once loaded, a receive on it raises "channel closed".
