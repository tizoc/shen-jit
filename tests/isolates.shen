\\ Isolates (docs/design.md, "The builder and isolates"): spawning, what crosses and how,
\\ channels, monitors, kill, and the program fixed while isolates run. The builder runs this file;
\\ every check ends in it, so an isolate that never answers hangs the suite rather than passing it.
\\ Everything is defined first: the builder cannot define while another isolate runs.

(set pt.passed 0)
(set pt.failed 0)

(define pt.check
  Name Expected Got -> (if (= Expected Got)
                           (set pt.passed (+ 1 (value pt.passed)))
                           (do (set pt.failed (+ 1 (value pt.failed)))
                               (output "FAIL ~A: wanted ~S, got ~S~%" Name Expected Got))))

(define pt.message
  F -> (trap-error (do (thaw F) none) (/. E (error-to-string E))))

\\ Spawns F with [Argument Replies], and gives the first reply once the isolate has ended. A worker
\\ that has replied may still be ending, and a definition beside it is refused, so each check that
\\ spawns waits for its isolates to end before the next definition.
(define pt.ask
  F Argument -> (let R (channel.new 1)
                     P (isolate.spawn F [Argument (channel.sender R)])
                     M (isolate.monitor P)
                     Reply (channel.receive R)
                     _ (channel.receive M)
                  Reply))

(define pt.drop-prefix
  0 X -> X
  N [_ | Xs] -> (pt.drop-prefix (- N 1) Xs))

(define pt.reply
  [X Out] -> (channel.send Out X))

(define pt.suffix
  S N -> (pt.drop S (- (pt.length S) N)))

(define pt.length
  "" -> 0
  S -> (+ 1 (pt.length (tlstr S))))

(define pt.drop
  S 0 -> S
  S N -> (pt.drop (tlstr S) (- N 1)))

(define pt.third
  [_ _ X] -> X)

\\ Whether a message ends with a text, as a dictionary's printed form varies.
(define pt.message-of
  Text -> [ends Text])

(define pt.message-of-text
  M -> (if (and (string? M) (>= (pt.length M) 28)) [ends (pt.suffix M 28)] [ends M]))

(define pt.ready
  [ready R] -> R)

(define pt.shared
  [X Out] -> (channel.send Out [(shen-jit.same? (hd X) (hd (tl X))) X]))

(define pt.cycle
  [V Out] -> (channel.send Out (shen-jit.same? V (<-address V 1))))

\\ Rows of 200 numbers with garbage of several sizes between one and the next, so that they lie in
\\ separate runs of memory. Each ends in the same list.
(define pt.scattered
  0 _ _ -> []
  N X End -> (let _ (absvector (+ 1 (shen-jit.bit-and (shen-jit.shift-right X 8) 4095)))
                  Row (pt.numbers 200 End)
               [Row | (pt.scattered (- N 1) (shen-jit.bit-and (+ (* X 1103515245) 12345) 1073741823) End)]))

(define pt.numbers
  0 End -> End
  N End -> [N | (pt.numbers (- N 1) End)])

(define pt.same-end?
  [] _ -> true
  [Row | Rows] End -> (and (shen-jit.same? (pt.drop-prefix 200 Row) End) (pt.same-end? Rows End)))

(define pt.symbols
  [S Out] -> (channel.send Out [S (shen-jit.same? S (intern (str S))) (intern "pt-made-in-a-isolate")]))

(define pt.names
  0 Acc -> Acc
  N Acc -> (pt.names (- N 1) [(intern (cn "pt.concurrent." (str N))) | Acc]))

(define pt.intern
  Out -> (channel.send Out (pt.names 5000 [])))

(define pt.twice
  X -> (* 2 X))

(define pt.call
  [F Out] -> (channel.send Out [((fn F) 21) (map (fn F) [1 2]) (map (function pt.twice) [3])]))

(define pt.lambda
  [_ Out] -> (channel.send Out (/. X [X])))

\\ Force several batches of global slots while both VMs are running.
(define pt.globals
  0 -> true
  N -> (let S (intern (cn "pt.slot." (str N)))
         (and (trap-error (do (value S) false) (/. E true))
              (= (set S N) N)
              (pt.globals (- N 1))
              (= (value S) N))))

(define pt.grow-globals
  [N Out] -> (channel.send Out (pt.globals N)))

(define pt.collect-worker
  [S R Out] -> (do (channel.send Out ready)
                   (let Kind (shen-jit.symbol-kind S)
                        Arity (shen-jit.arity S)
                        _ (shen-jit.collect)
                        _ (channel.receive R)
                     (channel.send Out [S Kind Arity (trap-error (value S) (/. E unbound))]))))

(define pt.start
  [_ Out] -> (channel.send Out [(trap-error (value *pt.global*) (/. E unbound))
                                 (do (set *pt.global* mine) (value *pt.global*))
                                 (trap-error (get pt.twice pt.note) (/. E none))
                                 (value *hush*)
                                 (string? (value *version*))
                                 (trap-error (eval [+ 1 2]) (/. E (error-to-string E)))]))

(defprolog pt.member
  X [X | _] <--;
  X [_ | Y] <-- (pt.member X Y);)

(define pt.prolog
  [_ Out] -> (channel.send Out [(prolog? (pt.member X [a b]) (return X)) (prolog? (pt.member c [a b]))]))

(define pt.collect
  _ 0 -> []
  R N -> [(channel.receive R) | (pt.collect R (- N 1))])

(define pt.send-all
  [Xs Out] -> (do (map (/. X (channel.send Out X)) Xs) (channel.close Out)))

(define pt.echo
  Requests -> (pt.echoed Requests (channel.next Requests)))

(define pt.echoed
  _ [closed] -> done
  Requests [ok M] -> (do (channel.send (hd M) (tl M)) (pt.echo Requests)))

(define pt.fail
  X -> (simple-error (cn "failing with " (str X))))

(define pt.down
  F X -> (let P (isolate.spawn F X) M (isolate.monitor P) Down (channel.receive M)
           [(hd Down) (= (hd (tl Down)) P) (pt.third Down)]))

(define pt.wait
  R -> (channel.receive R))

(define pt.block
  _ -> (channel.receive (channel.new 1)))

(define pt.wait-catching
  Out -> (let Never (channel.new 1)
           (trap-error (do (channel.send Out ready) (channel.receive Never))
                       (/. E (do (channel.send Out (error-to-string E)) cleaned)))))

(define pt.count
  0 Acc -> Acc
  N Acc -> (pt.count (- N 1) (+ Acc 1)))

(define pt.count-then-send
  [N Out] -> (channel.send Out (pt.count N 0)))

(define pt.save
  [_ Out] -> (channel.send Out (pt.message (freeze (shen-jit.save-executable "pt-never" [])))))

(define pt.sum
  [L Out] -> (channel.send Out (sum L)))

(define pt.compare
  [X Out] -> (channel.send Out [(= X (cn "abcdefgh" "i")) (= (@v X <>) (@v (cn "abcdefgh" "i") <>))
                                (if (= [X] [(cn "abcdefgh" "i")]) yes no) (= X (cn "abcdefgh" "j"))]))

(pt.check "= in a worker, as a value and as a test" [true true yes false] (pt.ask pt.compare "abcdefghi"))

(define pt.in-turn
  0 -> true
  K -> (and (= (pt.ask pt.reply K) K) (pt.in-turn (- K 1))))

(define pt.send-full
  Out -> (let R (channel.new 1)
              S (channel.sender R)
              _ (channel.send S first)
              _ (channel.send Out ready)
           (channel.send S second)))

(define pt.wait-empty
  Out -> (do (channel.send Out ready) (channel.wait-any [] 86400000)))

(define pt.wait-long
  Out -> (do (channel.send Out ready) (channel.wait-any [(channel.new 1)] 86400000)))

\\ First compiled in an isolate, before anything has set the global.
(define pt.late-global
  [N Out] -> (let Before (pt.read-late)
                  _ (set pt.late N)
               (channel.send Out [Before (pt.read-late)])))

(define pt.read-late
  -> (trap-error (value pt.late) (/. E unset)))

(define pt.poll-on
  In -> (do (channel.wait-any [In] 0) (pt.poll-on In)))

(define pt.wait-polling
  Out -> (do (channel.send Out ready) (pt.poll-on (channel.new 1))))

(define pt.spin
  Out -> (do (channel.send Out ready) (pt.spin-on 0)))

\\ A buffer of 300,000 bytes, whose bytes are their offsets' low eight bits, and back what one is
\\ given holds after a store and a collection.
(define pt.big-bytes
  N -> (pt.fill-big (shen-jit.bytes N) 0 N))

(define pt.fill-big
  B N N -> B
  B I N -> (do (shen-jit.u8! B I (shen-jit.bit-and I 255)) (pt.fill-big B (+ I 1) N)))

(define pt.big-echo
  [B Out] -> (let _ (shen-jit.u8! B 0 7)
                  _ (shen-jit.trim-heap)
               (channel.send Out [(shen-jit.bytes-length B) (shen-jit.u8 B 0) (shen-jit.u8 B 299999) B])))

(define pt.spin-on
  N -> (do (isolate.check-kill) (pt.spin-on (+ N 1))))

\\ Spawns F with a sender, and kills it once it has sent: how it ended.
(define pt.kill-when-ready
  F -> (let R (channel.new 1)
            P (isolate.spawn F (channel.sender R))
            M (isolate.monitor P)
            _ (channel.receive R)
            _ (isolate.kill P)
         (pt.third (channel.receive M))))

(defstruct pt-point
  x
  (mutable y))

\\ What an isolate gets that was shared: whether it is the sender's own, and what it reads in it.
(define pt.shared-in
  [V Out] -> (channel.send Out [V (<-address V 2) (pt-point.y (<-address V 3))]))

(define pt.share-here
  [X Out] -> (channel.send Out (isolate.share X)))

\\ A loop over a buffer's bytes, which reads them through the registers it keeps for them.
(define pt.sum-bytes
  B I N Acc -> (if (= I N) Acc (pt.sum-bytes B (+ I 1) N (+ Acc (shen-jit.u8 B I)))))

(define pt.fill-bytes
  B I N -> (if (= I N) B (do (shen-jit.u8! B I 7) (pt.fill-bytes B (+ I 1) N))))

(set *pt.global* builder)
(put pt.twice pt.note builder)

\\ This must be the first use of isolates here: starting them collects, which would move the list.
(pt.check "the first operation is refused by its own value"
  "shen-jit.isolate: [alpha beta gamma] is not an operation"
  (pt.message (freeze (shen-jit.isolate [alpha beta gamma] 1 2))))

\\ ---------------------------------------------------------------------------------------------
\\ What a definition's code may hold: what the reader makes, and nothing a form has to be built
\\ around.

(pt.check "code that holds a vector is refused"
  "pt.holds-a-vector: code may hold only symbols, numbers, strings, booleans and lists of them"
  (let V (vector 2) (pt.message (freeze (eval-kl [defun pt.holds-a-vector [] V])))))

(pt.check "and so is code that holds a closure"
  "pt.holds-a-closure: code may hold only symbols, numbers, strings, booleans and lists of them"
  (let F (let Y 1 (/. X (+ X Y))) (pt.message (freeze (eval-kl [defun pt.holds-a-closure [] F])))))

\\ ---------------------------------------------------------------------------------------------
\\ The program is fixed while another isolate runs, and can change again once none does. This is
\\ the file's first spawn, so nothing else runs meanwhile.

(pt.check "defining beside an isolate raises, and works once it has ended"
  ["the program cannot change while other isolates run" killed [later 20]]
  (let P (isolate.spawn pt.wait (channel.give (channel.new 1)))
       M (isolate.monitor P)
       Refused (pt.message (freeze (eval [define pt.later (intern "X") -> [cons later [cons (intern "X") []]]])))
       _ (isolate.kill P)
       Down (pt.third (channel.receive M))
       _ (eval [define pt.later (intern "X") -> [cons later [cons (intern "X") []]]])
    [Refused Down (pt.later 20)]))
(pt.check "arity and foreign definitions wait for all workers to end"
  (let Busy "the program cannot change while other isolates run"
    [Busy Busy Busy 2 -1])
  (let P (isolate.spawn pt.block [])
       Q (isolate.spawn pt.block [])
       MP (isolate.monitor P)
       MQ (isolate.monitor Q)
       Arity (pt.message (freeze (shen-jit.set-arity pt.temp 2)))
       Foreign (pt.message (freeze (shen-jit.foreign pt.temp 1)))
       _ (isolate.kill P)
       _ (channel.receive MP)
       Still (pt.message (freeze (shen-jit.set-arity pt.temp 2)))
       _ (isolate.kill Q)
       _ (channel.receive MQ)
       Set (shen-jit.set-arity pt.temp 2)
       Clear (shen-jit.set-arity pt.temp -1)
    [Arity Foreign Still Set Clear]))

\\ ---------------------------------------------------------------------------------------------
\\ What crosses: copied, with sharing and cycles kept; symbols and the program's functions as they
\\ are.

\\ What an isolate is to call goes by name, and nothing else does.
(define pt.inc X -> (+ X 1))
(define pt.plus N X -> (+ N X))
(define pt.calls [F X Out] -> (channel.send Out (shen-jit.call-target F X)))
(define pt.called F X -> (let R (channel.new 1)
                              P (isolate.spawn pt.calls [(shen-jit.target F) X (channel.sender R)])
                              M (isolate.monitor P)
                              Y (channel.receive R)
                              _ (channel.receive M)
                              _ (channel.close R)
                           Y))
(pt.check "a target is the name, or the list, that it was given" [pt.inc [pt.plus 2] pt.not-yet]
  [(shen-jit.target pt.inc) (shen-jit.target [pt.plus 2]) (shen-jit.target pt.not-yet)])
(pt.check "an isolate calls it" [4 5] [(pt.called pt.inc 3) (pt.called [pt.plus 2] 3)])
(pt.check "a function is no target, nor a closure"
  ["#<procedure> is not a symbol" "#<procedure> is not a symbol" "#<procedure> is not a symbol"]
  [(pt.message (freeze (shen-jit.target (shen-jit.function pt.inc))))
   (pt.message (freeze (shen-jit.target (let N 2 (/. X (+ X N))))))
   (pt.message (freeze (shen-jit.target [(let N 2 (/. X (+ X N))) 1])))])

\\ A target with arguments is called through shen-jit.apply, from C. An isolate's stack starts small,
\\ and the caller must survive growth, a trim and another deep call.
(define pt.deep
  0 -> 0
  N -> (+ 1 (pt.deep (- N 1))))
(define pt.deep-plus N X ->
  (let R (pt.deep X)
       _ (shen-jit.trim-heap)
    (+ N (if (= (pt.deep X) R) R -1))))
(pt.check "a target's callee can grow the stack" [100002 200002]
  [(pt.called [pt.deep-plus 2] 100000) (pt.called [pt.deep-plus 2] 200000)])

(pt.check "a value goes there and back" [a "text" 1.5 -7 [nested (@p 1 2)] true []]
  (pt.ask pt.reply [a "text" 1.5 -7 [nested (@p 1 2)] true []]))

(pt.check "sharing is kept" [true [[1 2] [1 2]]] (let L [1 2] (pt.ask pt.shared [L L])))

(pt.check "rows scattered in memory keep their elements and their shared end" [true true]
  (let X (pt.scattered 40 1 [the end])
       Msg (pt.ask pt.reply X)
    [(= X Msg) (pt.same-end? Msg (pt.drop-prefix 200 (hd Msg)))]))

(pt.check "a cycle is kept" true (let V (absvector 2) (do (address-> V 0 cycle) (address-> V 1 V) (pt.ask pt.cycle V))))

\\ A vector that needs a block, followed by enough small objects to grow the
\\ address map. Both paths must keep the shared tail and stop at program space.
(pt.check "a copied spine keeps aliases and its permanent suffix" [true true true true true true]
  (let End (isolate.share [end])
       Tail [2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 | End]
       V (absvector 40)
       _ (address-> V 0 [1 | Tail])
       _ (address-> V 1 Tail)
       _ (address-> V 2 V)
       Msg (pt.ask pt.reply V)
       Shared (isolate.share V)
       _ (address-> V 1 changed)
       _ (shen-jit.collect)
    [(shen-jit.same? (tl (<-address Msg 0)) (<-address Msg 1))
     (shen-jit.same? Msg (<-address Msg 2))
     (shen-jit.same? (pt.drop-prefix 16 (<-address Msg 1)) End)
     (shen-jit.same? (tl (<-address Shared 0)) (<-address Shared 1))
     (shen-jit.same? Shared (<-address Shared 2))
     (shen-jit.same? (pt.drop-prefix 16 (<-address Shared 1)) End)]))

\\ A pair can end in an earlier object even when another entry follows it.
\\ The last pair below leads back to the vector instead of another pair.
(define pt.tail-links
  V -> (and (shen-jit.same? (tl (<-address V 1)) (<-address V 0))
            (shen-jit.same? (tl (<-address V 2)) V)))

(pt.check "tails lead to an earlier list and back to the enclosing vector" [true true]
  (let Tail [1 2]
       V (absvector 3)
       _ (address-> V 0 Tail)
       _ (address-> V 1 [a | Tail])
       _ (address-> V 2 [b | V])
       Msg (pt.ask pt.reply V)
       Shared (isolate.share V)
       _ (shen-jit.collect)
    [(pt.tail-links Msg) (pt.tail-links Shared)]))

\\ The next entry after this pair has its own block, outside the fragment.
(pt.check "a large buffer as a tail and as a head" [true 73]
  (let B (shen-jit.bytes 300000)
       _ (shen-jit.u8! B 299999 73)
       Msg (pt.ask pt.reply [B | B])
       _ (shen-jit.collect)
    [(shen-jit.same? (hd Msg) (tl Msg)) (shen-jit.u8 (tl Msg) 299999)]))

(pt.check "a vector is copied" [true false] (let V (@v 1 2 3 <>) W (pt.ask pt.reply V) [(= V W) (shen-jit.same? V W)]))

(pt.check "a symbol is one symbol in every isolate" [true true true]
  (let S (gensym pt-sym)
       Got (pt.ask pt.symbols S)
    [(shen-jit.same? (hd Got) S) (hd (tl Got)) (shen-jit.same? (pt.third Got) (intern "pt-made-in-a-isolate"))]))

(pt.check "concurrent interning across table growth" true
  (let R (channel.new 1)
       P (isolate.spawn pt.intern (channel.sender R))
       M (isolate.monitor P)
       Here (pt.names 5000 [])
       There (channel.receive R)
       _ (channel.receive M)
    (= Here There)))

(pt.check "a function goes by its name" [42 [2 4] [6]] (pt.ask pt.call pt.twice))

(pt.check "what fn makes in the builder stays there" "#<procedure> cannot be sent: only the program's functions can"
  (pt.message (freeze (channel.send (channel.sender (channel.new 1)) (fn pt.twice)))))

(pt.check "a closure is refused" "#<procedure> cannot be sent: only the program's functions can"
  (pt.message (freeze (channel.send (channel.sender (channel.new 1)) [(/. X X)]))))

(pt.check "a lambda that captures nothing, in a definition, is one closure, which crosses by pointer" [true [5]]
  (let A (pt.ask pt.lambda 0)
       B (pt.ask pt.lambda 0)
    [(shen-jit.same? A B) (A 5)]))

(pt.check "a stream is refused" "#<stream> cannot be sent"
  (pt.message (freeze (channel.send (channel.sender (channel.new 1)) (stoutput)))))

(pt.check "the end of a stream is refused" "the end of a stream cannot be sent"
  (pt.message (freeze (channel.send (channel.sender (channel.new 1)) [shen-jit.end-of-stream]))))

(pt.check "a receive endpoint moves only at spawn" true
  (let M (pt.message (freeze (channel.send (channel.sender (channel.new 1)) (channel.new 1))))
    (and (string? M) (= "can move only at spawn, through channel.give" (pt.suffix M 44)))))

(pt.check "spawn wants a defined function of one argument"
  "isolate.spawn: pt.nothing is not a function of one argument that the builder defined"
  (pt.message (freeze (isolate.spawn pt.nothing 1))))

(pt.check "or one argument exactly"
  "isolate.spawn: pt.check is not a function of one argument that the builder defined"
  (pt.message (freeze (isolate.spawn pt.check 1))))

\\ ---------------------------------------------------------------------------------------------
\\ An isolate starts as a program does: nothing of the builder's.

(pt.check "an isolate has its own globals and properties"
  [unbound mine none false true "eval: only the builder can evaluate or define code"]
  (pt.ask pt.start []))

(pt.check "the builder's global is its own" builder (value *pt.global*))

(pt.check "global slots start unbound in the worker, builder and next worker"
  [true true true]
  (let R (channel.new 1)
       P (isolate.spawn pt.grow-globals [600 (channel.sender R)])
       M (isolate.monitor P)
       Builder (pt.globals 600)
       Worker (channel.receive R)
       _ (channel.receive M)
    [Worker Builder (pt.ask pt.grow-globals 600)]))

\\ Anonymous installation can grow the frame bound and constant table
\\ during a worker collection, even though named definitions are refused.
(pt.check "a worker collects beside anonymous installation and global numbering"
  [ready 42 [pt.concurrent 1 -1 unbound]]
  (let R (channel.new 1)
       G (channel.new 1)
       P (isolate.spawn pt.collect-worker [pt.concurrent (channel.give G) (channel.sender R)])
       M (isolate.monitor P)
       Start (channel.receive R)
       F (shen-jit.install [code pt.big 0 4096 [42] [[return [const 0]]] []])
       _ (set pt.concurrent 7)
       _ (channel.send (channel.sender G) done)
       Reply (channel.receive R)
       _ (channel.receive M)
    [Start (thaw F) Reply]))

(pt.check "each isolate has its own value of a global first used in one" [[unset 1] [unset 2] unset]
  (let A (pt.ask pt.late-global 1)
       B (pt.ask pt.late-global 2)
    [A B (pt.read-late)]))

(pt.check "Prolog runs in an isolate" [a false] (pt.ask pt.prolog []))

\\ ---------------------------------------------------------------------------------------------
\\ Channels.

(pt.check "a sender parks while the channel is full, and its close ends the stream"
  [1 2 3 4 5 true]
  (let R (channel.new 1)
       M (isolate.monitor (isolate.spawn pt.send-all [[1 2 3 4 5] (channel.sender R)]))
       Got (pt.collect R 5)
       End (channel.next R)
       _ (channel.receive M)
    (append Got [(= End [closed])])))

(pt.check "a channel read to its end is freed" "channel closed"
  (let R (channel.new 2)
       S (channel.sender R)
       _ (channel.send S 1)
       _ (channel.close S)
       _ (channel.receive R)
       _ (channel.next R)
    (pt.message (freeze (channel.receive R)))))

(pt.check "a receive at the end of a stream raises" ["channel closed" "channel closed"]
  (let R (channel.new 2)
       S (channel.sender R)
       _ (channel.close S)
       R2 (channel.new 1)
       _ (channel.close (channel.sender R2))
    [(pt.message (freeze (channel.receive R))) (pt.message (freeze (channel.receive-any [R2])))]))

(pt.check "next gives each message, then the end once" [[ok 1] [ok [2 3]] [closed] "channel closed"]
  (let R (channel.new 2)
       S (channel.sender R)
       _ (channel.send S 1)
       _ (channel.send S [2 3])
       _ (channel.close S)
       A (channel.next R)
       B (channel.next R)
       C (channel.next R)
    [A B C (pt.message (freeze (channel.next R)))]))

(pt.check "sending on a closed channel raises" "channel closed"
  (let R (channel.new 1) S (channel.sender R) _ (channel.close R)
    (pt.message (freeze (channel.send S 1)))))

(pt.check "receive-any gives the endpoint too" [on-b true]
  (let A (channel.new 1)
       B (channel.new 1)
       _ (channel.send (channel.sender B) on-b)
       Got (channel.receive-any [A B])
    [(hd (tl Got)) (shen-jit.same? (hd Got) B)]))

(pt.check "a given receive endpoint moves to the child" [[x y] "belongs to another isolate"]
  (let Requests (channel.new 2)
       Replies (channel.new 2)
       M (isolate.monitor (isolate.spawn pt.echo (channel.give Requests)))
       Send (channel.sender Requests)
       _ (channel.send Send [(channel.sender Replies) x y])
       Got (channel.receive Replies)
       Refused (pt.message (freeze (channel.receive Requests)))
       _ (channel.close Send)
       _ (channel.receive M)
    [Got (pt.suffix Refused 26)]))

\\ A channel closed after its endpoint was given takes a new one's place; the given endpoint must not
\\ move that one.
(pt.check "a given endpoint of a closed channel moves nothing"
  ["channel.give: only a channel's receiver can give it, while it is open" x]
  (let R (channel.new 1)
       G (channel.give R)
       _ (channel.close R)
       R2 (channel.new 1)
       Message (pt.message (freeze (isolate.spawn pt.wait G)))
       _ (channel.send (channel.sender R2) x)
    [Message (channel.receive R2)]))

(pt.check "only wait-any accepts an empty list" [[timeout] [timeout] "channel.receive-any: no channels"]
  [(channel.wait-any [] 0) (channel.wait-any [] 1) (pt.message (freeze (channel.receive-any [])))])

(pt.check "a closed channel stays ready through polls and slot reuse" [true true [closed] true x]
  (let R (channel.new 1)
       _ (channel.close (channel.sender R))
       First (pt.ready (channel.wait-any [R R] 0))
       Second (pt.ready (channel.wait-any [R] 100))
       End (channel.next R)
       New (channel.new 1)
       _ (channel.send (channel.sender New) x)
       Stale (pt.ready (channel.wait-any [R New] 0))
    [(shen-jit.same? R First) (shen-jit.same? R Second) End (shen-jit.same? R Stale) (channel.receive New)]))

(pt.check "wait-any gives [timeout] once its time has passed" [timeout] (channel.wait-any [(channel.new 1)] 10))

(pt.check "wait-any gives the first that has a message or is closed, and receives nothing" [true true x]
  (let Empty (channel.new 1)
       Full (channel.new 1)
       Closed (channel.new 1)
       _ (channel.send (channel.sender Full) x)
       _ (channel.close (channel.sender Closed))
    [(shen-jit.same? Full (pt.ready (channel.wait-any [Empty Full Closed] 0)))
     (shen-jit.same? Closed (pt.ready (channel.wait-any [Empty Closed] 0)))
     (channel.receive Full)]))

(pt.check "wait-any wakes when a message comes" [true x]
  (let R (channel.new 1)
       M (isolate.monitor (isolate.spawn pt.reply [x (channel.sender R)]))
       Ready (shen-jit.same? R (pt.ready (channel.wait-any [R] 60000)))
       Got (channel.receive R)
       _ (channel.receive M)
    [Ready Got]))

(pt.check "wait-any refuses what is not a receive endpoint" "channel.wait-any: 5 is not a receive endpoint"
  (pt.message (freeze (channel.wait-any [5] 0))))

\\ ---------------------------------------------------------------------------------------------
\\ Monitors and kill, which an isolate sees at its next channel operation.

(pt.check "a normal end" [down true normal] (pt.down pt.reply [x (channel.sender (channel.new 1))]))

(pt.check "an uncaught error ends an isolate" [down true "failing with 5"] (pt.down pt.fail 5))

\\ An isolate ended once its first monitor is told, so the second comes after: it gets down at once,
\\ with the reason, however long the builder took to ask.
(define pt.again
  P -> (let M (isolate.monitor P)
            _ (channel.receive M)
         (pt.third (channel.receive (isolate.monitor P)))))

(pt.check "a monitor of an ended isolate gets down at once, with its reason" normal
  (let R (channel.new 1) (pt.again (isolate.spawn pt.reply [x (channel.sender R)]))))

(pt.check "an error's message" "failing with 5" (pt.again (isolate.spawn pt.fail 5)))

(pt.check "or killed" killed
  (let P (isolate.spawn pt.wait (channel.give (channel.new 1)))
       _ (isolate.kill P)
    (pt.again P)))

(pt.check "kill raises an error that handlers see" ["killed" normal]
  (let R (channel.new 1)
       P (isolate.spawn pt.wait-catching (channel.sender R))
       M (isolate.monitor P)
       _ (channel.receive R)
       _ (isolate.kill P)
       Got (channel.receive R)
    [Got (pt.third (channel.receive M))]))

(pt.check "kill wakes a parked receiver" killed
  (let P (isolate.spawn pt.wait (channel.give (channel.new 1)))
       M (isolate.monitor P)
       _ (isolate.kill P)
    (pt.third (channel.receive M))))

(pt.check "kill reaches a sender on a full channel" killed (pt.kill-when-ready pt.send-full))

(pt.check "kill reaches wait-any with no endpoints" killed (pt.kill-when-ready pt.wait-empty))

(pt.check "kill wakes an isolate in wait-any" killed (pt.kill-when-ready pt.wait-long))

(pt.check "kill reaches an isolate that polls" killed (pt.kill-when-ready pt.wait-polling))

(pt.check "stop-each kills what spawn-each started and waits for each to end" [killed killed killed]
  (isolate.spawn-each pt.block [1 2 3]
    (/. Started (do (isolate.stop-each Started)
                    (map (/. S (pt.third (channel.receive (isolate.monitor (hd S))))) Started)))))

(set pt.started [])
(pt.check "and stops them if what it calls with them raises" ["gave up" [killed killed]]
  (let Why (pt.message (freeze (isolate.spawn-each pt.block [1 2]
                                 (/. Started (do (set pt.started Started) (simple-error "gave up"))))))
    [Why (map (/. S (pt.third (channel.receive (isolate.monitor (hd S))))) (value pt.started))]))

(pt.check "check-kill lets kill reach an isolate busy elsewhere" killed (pt.kill-when-ready pt.spin))

(pt.check "check-kill in the builder" false (isolate.check-kill))

(pt.check "a busy isolate sees kill when it next sends" [killed none]
  (let R (channel.new 1)
       P (isolate.spawn pt.count-then-send [50000000 (channel.sender R)])
       M (isolate.monitor P)
       _ (isolate.kill P)
       Down (pt.third (channel.receive M))
    [Down (pt.message (freeze (channel.close R)))]))

(pt.check "an isolate cannot save" "save-executable: only the builder can save" (pt.ask pt.save []))

(pt.check "the builder cannot save beside isolates" "save-executable: other isolates are running"
  (let P (isolate.spawn pt.wait (channel.give (channel.new 1)))
       M (isolate.monitor P)
       Refused (pt.message (freeze (shen-jit.save-executable "pt-never" [])))
       _ (isolate.kill P)
       _ (channel.receive M)
    Refused))

(pt.check "the builder cannot be killed" true
  (let Me (isolate.self) (shen-jit.same? Me (isolate.kill Me))))

(pt.check "a large buffer crosses, and is the receiver's own" [300000 7 223 7 true 0]
  (let B (pt.big-bytes 300000)
       Got (pt.ask pt.big-echo B)
       _ (shen-jit.collect)
    [(hd Got) (hd (tl Got)) (nth 3 Got) (shen-jit.u8 (nth 4 Got) 0) (= (shen-jit.u8 (nth 4 Got) 299999) 223)
     (shen-jit.u8 B 0)]))

\\ ---------------------------------------------------------------------------------------------
\\ Shared storage: a copy outside every heap, read by pointer in any isolate, which nothing changes.

(pt.check "a shared value equals what was shared" [true true true]
  (let V (@v 1 [a "b" 2.5] (@v x <>) <>)
       S (isolate.share V)
    [(= S V) (= V S) (= (hash S 1000) (hash V 1000))]))

(pt.check "and keeps its sharing and cycles" [true true]
  (let L [1 2]
       V (@v L L 0 <>)
       _ (address-> V 3 V)
       S (isolate.share V)
    [(shen-jit.same? (<-address S 1) (<-address S 2)) (shen-jit.same? S (<-address S 3))]))

(pt.check "what is already shared or has no copy comes back as it is" [true true 5 a]
  (let S (isolate.share [1 2])
    [(shen-jit.same? S (isolate.share S)) (shen-jit.same? S (hd (isolate.share [S]))) (isolate.share 5)
     (isolate.share a)]))

(pt.check "a shared vector reads as any" [true true 3 x true]
  (let S (isolate.share (@v x y z <>))
    [(absvector? S) (vector? S) (limit S) (<-address S 1) (= (map (/. I (<-address S I)) [1 2 3]) [x y z])]))

(pt.check "stores into a shared vector raise"
  ["address->: <1 2> is shared, and cannot change" "address->: <1 2> is shared, and cannot change"
   "shen-jit.newpv: <1 2> is not a vector of bindings"]
  (let S (isolate.share (@v 1 2 <>))
    [(pt.message (freeze (vector-> S 1 3))) (pt.message (freeze (address-> S 1 3)))
     (pt.message (freeze (shen-jit.newpv S 0)))]))

(pt.check "a shared dictionary reads, and cannot change" [1 "is shared, and cannot change" "is shared, and cannot change"]
  (let D (shen.dict 8)
       _ (shen.dict-> D a 1)
       S (isolate.share D)
    [(shen.<-dict S a) (pt.suffix (pt.message (freeze (shen.dict-> S b 2))) 28)
     (pt.suffix (pt.message (freeze (shen.dict-rm S a))) 28)]))

(pt.check "a shared byte buffer reads, in a loop too, and refuses stores" [104 532 532 true true true]
  (let B (shen-jit.string->bytes "hello")
       S (isolate.share B)
    [(shen-jit.u8 S 0) (pt.sum-bytes S 0 5 0) (pt.sum-bytes B 0 5 0) (= S B)
     (not (= (pt.message (freeze (shen-jit.u8! S 0 1))) none))
     (not (= (pt.message (freeze (pt.fill-bytes S 0 5))) none))]))

(pt.check "and copying into one raises" true
  (not (= (pt.message (freeze (shen-jit.copy-bytes (isolate.share (shen-jit.bytes 4)) 0 (shen-jit.bytes 4) 0 4)))
          none)))

(pt.check "a shared record matches, reads, and refuses its setter" [true 1 2 true]
  (let R (isolate.share (pt-point.make 1 2))
    [(pt-point? R) (pt-point.x R) (pt-point.y R) (not (= (pt.message (freeze (pt-point.y-> R 3))) none))]))

(pt.check "a shared value crosses to an isolate by pointer" [true y 9]
  (let S (isolate.share (@v x y (pt-point.make 8 9) <>))
       Got (pt.ask pt.shared-in S)
    [(shen-jit.same? S (hd Got)) (hd (tl Got)) (pt.third Got)]))

(pt.check "an isolate shares, and the builder reads it by pointer" [true [1 "two" 3.0]]
  (let S (pt.ask pt.share-here [1 "two" 3.0])
    [(shen-jit.same? S (isolate.share S)) S]))

(pt.check "what cannot be sent cannot be shared"
  ["#<procedure> cannot be sent: only the program's functions can" "can move only at spawn, through channel.give"]
  [(pt.message (freeze (isolate.share [(/. X X)])))
   (pt.suffix (pt.message (freeze (isolate.share (channel.new 1)))) 44)])

\\ A monitor is closed once its one message is queued: a receive after that raises rather than
\\ waits, and stop-each passes over a monitor already read. An isolate prints what the kernel's
\\ printers print, whose lambda forms it has not got.
(define pt.id
  X -> X)

(define pt.printed
  [_ Out] -> (channel.send Out [(make-string "~S" (@p 1 2)) (make-string "~S" (shen.dict 2))]))

(pt.check "monitoring what is not an isolate raises" "isolate.monitor: 5 is not an isolate"
  (pt.message (freeze (isolate.monitor 5))))

(pt.check "a monitor's second receive raises rather than waits" "channel closed"
  (let M (isolate.monitor (isolate.spawn pt.id 1))
       _ (channel.receive M)
    (pt.message (freeze (channel.receive M)))))

(pt.check "stop-each passes over a monitor already read" true
  (isolate.spawn-each pt.id [1 2 3]
    (/. Started (do (channel.receive (tl (hd Started))) (isolate.stop-each Started)))))

\\ The two that started wait for ever, so the program could not change unless they were stopped.
(pt.check "spawn-each stops those it started when one cannot start" [refused done]
  (let Why (pt.message (freeze (isolate.spawn-each pt.block [1 2 (/. X X)] (/. Started Started))))
       _ (eval [define pt.after-each -> done])
    [(if (string? Why) refused Why) (pt.after-each)]))

\\ Operation 15, which spawn-each uses, makes the monitor that it gives. It took a receiver, and so
\\ could turn one that watched another isolate, or belonged to one, into a monitor of the new one.
(define pt.send-first
  [Out X] -> (channel.send Out X))

(define pt.take
  [R Out] -> (channel.send Out (channel.receive R)))

(pt.check "a spawn with a monitor does not take one that watches another isolate" [refused [down normal] true]
  (let R (channel.new 1)
       Out (channel.new 1)
       A (isolate.spawn pt.take [(channel.give R) (channel.sender Out)])
       M (isolate.monitor A)
       Why (pt.message (freeze (shen-jit.isolate 15 pt.id [M | 1])))
       _ (channel.send (channel.sender R) 1)
       Down (channel.receive M)
    [(if (= Why none) Why refused) [(hd Down) (hd (tl (tl Down)))] (= A (hd (tl Down)))]))

(pt.check "a spawn with a monitor does not take a receiver given to another isolate" [refused sent normal]
  (let R (channel.new 1)
       Out (channel.new 1)
       A (isolate.spawn pt.take [(channel.give R) (channel.sender Out)])
       M (isolate.monitor A)
       Why (pt.message (freeze (shen-jit.isolate 15 pt.id [R | 1])))
       _ (channel.send (channel.sender R) sent)
    [(if (= Why none) Why refused) (channel.receive Out) (hd (tl (tl (channel.receive M))))]))

(pt.check "a spawn with a monitor gives one of the isolate it starts" [true normal]
  (let Started (shen-jit.isolate 15 pt.id 1)
       Down (channel.receive (tl Started))
    [(= (hd Started) (hd (tl Down))) (hd (tl (tl Down)))]))

\\ A channel that is closed is the next one used, so another number means that the monitor's is lost.
(pt.check "a spawn with a monitor that fails leaves no channel" [refused true]
  (let R (channel.new 1)
       Given (channel.give R)
       _ (channel.close R)
       Why (pt.message (freeze (shen-jit.isolate 15 pt.id Given)))
       Next (channel.new 1)
       _ (channel.close Next)
    [(if (= Why none) Why refused) (= (<-address R 1) (<-address Next 1))]))

\\ A handle is a vector, and one in a shared value is marked as such in its header.
(pt.check "a message sent through a shared sender arrives" 42
  (let R (channel.new 1)
       Why (pt.message (freeze (channel.send (isolate.share (channel.sender R)) 42)))
       Got (if (= Why none) (channel.receive R) Why)
       _ (channel.close R)
    Got))

(pt.check "an isolate sends through a sender in a shared value" [7 normal]
  (let R (channel.new 1)
       M (isolate.monitor (isolate.spawn pt.send-first (isolate.share [(channel.sender R) 7])))
       Down (channel.receive M)
       Got (channel.wait-any [R] 0)
    [(if (= Got [ready R]) (channel.receive R) Got) (pt.third Down)]))

(pt.check "a shared handle of an isolate can be monitored" [true normal]
  (let I (isolate.spawn pt.id 1)
       M (trap-error (isolate.monitor (isolate.share I)) (/. E (error-to-string E)))
       Down (channel.receive (isolate.monitor I))
       Got (if (string? M) [down M wrong] (channel.receive M))
    [(= I (hd (tl Got))) (pt.third Down)]))

\\ The second kill ends the isolate if the first did nothing.
(pt.check "a shared handle of an isolate can kill it" [ready killed]
  (let I (isolate.spawn pt.block 1)
       M (isolate.monitor I)
       _ (isolate.kill (isolate.share I))
       Status (hd (channel.wait-any [M] 5000))
       _ (isolate.kill I)
    [Status (pt.third (channel.receive M))]))

(pt.check "an isolate prints tuples and dictionaries" ["(@p 1 2)" "(dict ...)"] (pt.ask pt.printed []))

\\ Handlers, the pairs left to compare and text being made each have a small table to begin with.
(define pt.nested
  0 -> (simple-error "deep")
  N -> (trap-error (pt.nested (- N 1)) (/. E (simple-error (error-to-string E)))))

(define pt.tower
  0 -> []
  N -> [(pt.tower (- N 1))])

(define pt.outgrow
  [N Out] -> (channel.send Out [(pt.message (freeze (pt.nested N))) (= (pt.tower N) (pt.tower N))
                                (= (make-string "~A" (pt.tower N)) (make-string "~A" (pt.tower N)))]))

(pt.check "an isolate's tables outgrow their first place" ["deep" true true] (pt.ask pt.outgrow 3000))

\\ What an isolate registers with shen-jit.at-end runs once as it ends. A shared exception formats
\\ alike each time, keeping nothing of a heap.
(define pt.tell-end
  -> (channel.send (value pt.out) ended-once))

(define pt.register-end
  [_ Out] -> (do (set pt.out Out) (shen-jit.at-end pt.tell-end) done))

(pt.check "an at-end function runs once" [ended-once [timeout]]
  (let R (channel.new 4)
       M (isolate.monitor (isolate.spawn pt.register-end [[] (channel.sender R)]))
       _ (channel.receive M)
       X (if (= (channel.wait-any [R] 0) [timeout]) none (channel.receive R))
    [X (channel.wait-any [R] 0)]))

\\ A dictionary that is not shared but holds the buckets of one that is cannot change them.
(define pt.unshared-wrapper
  D -> (let W (absvector 3)
            _ (address-> W 0 (<-address D 0))
            _ (address-> W 1 (<-address D 1))
            _ (address-> W 2 (<-address D 2))
         W))

(pt.check "a copy of a shared dictionary cannot change its buckets"
  [(pt.message-of "is shared, and cannot change") (pt.message-of "is shared, and cannot change")
   (pt.message-of "is shared, and cannot change")]
  (let D (shen.dict 4)
       _ (shen.dict-> D a 1)
       W (pt.unshared-wrapper (isolate.share D))
    (map (/. F (pt.message-of-text (pt.message F)))
         [(freeze (shen.dict-> W a 2)) (freeze (shen.dict-> W b 2)) (freeze (shen.dict-rm W a))])))

(pt.check "a shared exception formats alike each time" ["three: 3" "three: 3"]
  (let E (isolate.share (trap-error (error "three: ~A" 3) (/. X X)))
       A (error-to-string E)
       _ (shen-jit.collect)
    [A (error-to-string E)]))

\\ ---------------------------------------------------------------------------------------------
\\ Scopes: the isolates spawned in one have ended when it returns or raises.

(define pt.work
  N -> (pt.count N 0))

(define pt.reasons
  Is -> (map (/. I (pt.third (channel.receive (isolate.monitor I)))) Is))

\\ Whether I has ended now: a monitor of one that has has its message at once.
(define pt.ended?
  I -> (let M (isolate.monitor I)
            Ended (= (hd (channel.wait-any [M] 0)) ready)
            _ (channel.close M)
         Ended))

(define pt.pause
  Ms -> (let R (channel.new 1)
             _ (channel.wait-any [R] Ms)
          (channel.close R)))

\\ K isolates spawned in S in turn, each seen to end, and then what S keeps.
(define pt.in-scope
  S 0 -> (length (<-address S 2))
  S K -> (do (channel.receive (isolate.monitor (isolate.spawn-in S pt.id K))) (pt.in-scope S (- K 1))))

(define pt.spawn-in-from
  [S Out] -> (channel.send Out (pt.message (freeze (isolate.spawn-in S pt.id 1)))))

\\ An isolate with a scope of its own, in which it spawns one that counts for a while, sends that
\\ one out, and waits for ever.
(define pt.nest
  [N Out] -> (isolate.scope (/. S (do (channel.send Out (isolate.spawn-in S pt.work N))
                                       (channel.receive (channel.new 1))))))

(set pt.spawned [])
(pt.check "a scope gives what its function does once each isolate in it has ended" [done [true true true]]
  (let Got (isolate.scope (/. S (do (set pt.spawned (map (/. N (isolate.spawn-in S pt.work N))
                                                          [1000000 2000000 3000000]))
                                    done)))
    [Got (map (function pt.ended?) (value pt.spawned))]))

(pt.check "and raises the error one ends with, killing the others" ["failing with 2" [killed "failing with 2"]]
  (let Why (pt.message (freeze (isolate.scope (/. S (set pt.spawned [(isolate.spawn-in S pt.block 1)
                                                                       (isolate.spawn-in S pt.fail 2)])))))
    [Why (pt.reasons (value pt.spawned))]))

(pt.check "if its function raises, it kills those it spawned and raises the same" ["gave up" [killed killed]]
  (let Why (pt.message (freeze (isolate.scope (/. S (do (set pt.spawned [(isolate.spawn-in S pt.block 1)
                                                                           (isolate.spawn-in S pt.block 2)])
                                                         (simple-error "gave up"))))))
    [Why (pt.reasons (value pt.spawned))]))

\\ An isolate that starts may use the record of one that has just ended, before anything else reads
\\ why that one ended. A scope must still see it.
(define pt.scopes
  0 -> ok
  N -> (do (isolate.scope (/. S (isolate.spawn-in S pt.id N))) (pt.scopes (- N 1))))

(define pt.many-scopes
  Out -> (channel.send Out (pt.message (freeze (pt.scopes 300)))))

(pt.check "scopes in isolates at once each see how theirs ended" [none none none none none none]
  (let R (channel.new 6)
       _ (isolate.scope (/. S (map (/. I (isolate.spawn-in S pt.many-scopes (channel.sender R))) [1 2 3 4 5 6])))
    (map (/. I (channel.receive R)) [1 2 3 4 5 6])))

(pt.check "a scope that has ended refuses to spawn" "isolate.spawn-in: the scope has ended"
  (pt.message (freeze (isolate.spawn-in (isolate.scope (/. S S)) pt.id 1))))

(pt.check "spawning in what is not a scope raises" "isolate.spawn-in: 5 is not a scope"
  (pt.message (freeze (isolate.spawn-in 5 pt.id 1))))

(pt.check "a scope belongs to the isolate that made it" "isolate.spawn-in: a scope belongs to the isolate that made it"
  (isolate.scope (/. S (let R (channel.new 1)
                            _ (isolate.spawn-in S pt.spawn-in-from [S (channel.sender R)])
                         (channel.receive R)))))

(pt.check "a scope keeps only the isolates still running" true
  (isolate.scope (/. S (< (pt.in-scope S 100) 32))))

\\ The sixteenth fills the scope, so the next spawn reads the monitors, the last spawned first.
(pt.check "a failure seen as it spawns raises there" ["failing with 16" none]
  (do (set pt.spawned none)
      [(pt.message (freeze (isolate.scope (/. S (do (pt.in-scope S 15)
                                                     (channel.receive (isolate.monitor (isolate.spawn-in S pt.fail 16)))
                                                     (isolate.spawn-in S pt.id 17)
                                                     (set pt.spawned spawned))))))
       (value pt.spawned)]))

\\ The one spawned in the nested scope counts for about a third of a second here, and the second
\\ kill comes while the killed isolate waits for it.
(pt.check "a scope in a killed isolate waits for its own, through a second kill" [killed true]
  (let R (channel.new 1)
       P (isolate.spawn pt.nest [400000000 (channel.sender R)])
       M (isolate.monitor P)
       Inner (channel.receive R)
       _ (isolate.kill P)
       _ (pt.pause 20)
       _ (isolate.kill P)
       Down (channel.receive M)
    [(pt.third Down) (pt.ended? Inner)]))

\\ ---------------------------------------------------------------------------------------------
\\ Many at once, and many in turn.

(pt.check "eight at once" [36 36 36 36 36 36 36 36]
  (let R (channel.new 8)
       S (channel.sender R)
       _ (map (/. I (isolate.spawn pt.sum [[1 2 3 4 5 6 7 8] S])) [1 2 3 4 5 6 7 8])
    (pt.collect R 8)))

(pt.check "two hundred in turn" true (pt.in-turn 200))

(output "~A passed, ~A failed (isolates)~%" (value pt.passed) (value pt.failed))
