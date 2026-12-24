\\ What a suspended call keeps alive (docs/design.md, "Garbage collection"). A collection clears the
\\ slots that callers never read again, so each case collects deep inside a call and then reads what
\\ the caller still needs. *fr.n* is the length of the deep recursions, less under GC stress. The
\\ heap limit that the Makefile sets is far below what they take if their frames keep dead values.

(set fr.passed 0)
(set fr.failed 0)

(define fr.check
  Name Expected Got -> (if (= Expected Got)
                           (set fr.passed (+ 1 (value fr.passed)))
                           (do (set fr.failed (+ 1 (value fr.failed)))
                               (output "FAIL ~A: wanted ~S, got ~S~%" Name Expected Got))))

(define fr.deep
  0 -> (do (shen-jit.collect) 2)
  N -> (+ 1 (fr.deep (- N 1))))

(define fr.raise
  0 -> (do (shen-jit.collect) (simple-error "raised"))
  N -> (+ 1 (fr.raise (- N 1))))

(define fr.fresh
  N -> [N (+ N 1) (str N)])

\\ Slots that only a handler reads, or that are read after it.
(define fr.handler
  L -> (let A (fr.deep 5)
            B (trap-error (+ (fr.raise 5) (hd L)) (/. E (hd (tl L))))
            C (fr.deep 5)
         [A B C (hd (tl (tl L)))]))

(define fr.inner
  L -> (let M (fr.fresh 7)
            R (trap-error (let X (fr.deep 3)
                               Y (fr.fresh X)
                            (do (fr.raise 3) Y))
                          (/. E [(hd M) (hd L)]))
         (fr.three R (fr.deep 2) M)))

(define fr.three
  X Y Z -> [X Y Z])

\\ The handler is in an outer frame.
(define fr.outer
  L -> (trap-error (fr.middle (fr.fresh 1) L) (/. E [caught (hd L)])))

(define fr.middle
  A L -> (let B (fr.fresh 2)
           (do (fr.raise 4) [A B L])))

\\ A slot read on one path and dead on the other.
(define fr.branch
  C L -> (let X (fr.deep 3)
           (if C [X | L] [X (fr.deep 1)])))

(define fr.map
  F [] -> []
  F [X | Y] -> [(F X) | (fr.map F Y)])

(define fr.capture
  Y -> (let F (/. X [X (hd Y)])
         (let A (fr.deep 3)
           (F A))))

(define fr.apply
  F X Y -> (let R (F X Y)
                S (fr.deep 2)
             [R S X Y]))

(define fr.many
  A B C D E F G H -> (let X (fr.deep 2)
                          Y (fr.fresh X)
                          Z (fr.deep 1)
                       [A B C D E F G H X Y Z]))

\\ Each frame holds the rest of the string, which it never reads again.
(define fr.copy
  "" -> ""
  (@s X Xs) -> (cn X (fr.copy Xs)))

(define fr.string
  0 S -> S
  N S -> (fr.string (- N 1) (cn "a" S)))

(define fr.copies?
  N -> (let S (fr.string N "")
         (= S (fr.copy S))))

\\ The same with a handler in each frame, which reads another slot.
(define fr.caught
  "" _ -> (simple-error "raised")
  (@s _ Xs) N -> (+ N (trap-error (fr.caught Xs N) (/. E N))))

\\ A right fold, which calls F with two arguments after the recursion.
(define fr.fold
  _ "" -> 0
  F (@s _ Xs) -> (let R (fr.fold F Xs) (F 1 R)))

(define fr.worker
  [N Out] -> (channel.send Out (fr.copies? N)))

(define fr.spawn
  0 _ -> []
  K N -> (let R (channel.new 1)
              _ (isolate.spawn fr.worker [N (channel.sender R)])
           [R | (fr.spawn (- K 1) N)]))

(define fr.receive
  [] -> []
  [R | Rs] -> (let X (channel.receive R)
                [X | (fr.receive Rs)]))

\\ The lowerer's jumps go forward. This one goes back to the only read of slot 2, after the call.
(set fr.back (shen-jit.install
  [code fr.back 1 8 [5] [[jump 1] [label 0] [return 2]
                         [label 1] [const 6 0] [call 3 4 fr.deep 1] [jump 0]] []]))

\\ A handler before the code it protects, the only reader of slot 2.
(set fr.before (shen-jit.install
  [code fr.before 1 8 [5] [[jump 1] [label 0] [return 2]
                           [label 1] [push-handler 0] [const 6 0] [call 3 4 fr.raise 1]
                           [pop-handler] [return 3]] []]))

\\ A handler that reads the slot the call would have written.
(set fr.result (shen-jit.install
  [code fr.result 1 8 [5] [[prim 3 cons 2 2] [push-handler 0] [const 6 0] [call 3 4 fr.raise 1]
                           [pop-handler] [return 3] [label 0] [return 3]] []]))

\\ Slot 3 is read only by the test for a procedure, and slot 4 only where that fails.
(set fr.entry (shen-jit.install
  [code fr.entry 1 10 [5] [[prim 3 hd 2] [prim 4 tl 2] [const 8 0] [call 5 6 fr.deep 1]
                           [jump-unless-entry 3 1 0] [return 5] [label 0] [return 4]] []]))

(fr.check handler [7 [2] 7 z] (fr.handler [1 [2] z]))
(fr.check handler-inside [[7 a] 4 [7 8 "7"]] (fr.inner [a]))
(fr.check handler-outside [caught q] (fr.outer [q]))
(fr.check branch-read [5 a b] (fr.branch true [a b]))
(fr.check branch-dead [5 3] (fr.branch false [a b]))
(fr.check dynamic-call [[3 1] [4 2] [5 3]] (fr.map (/. X [(fr.deep X) X]) [1 2 3]))
(fr.check capture [5 k] (fr.capture [k]))
(fr.check two-arguments [[a | b] 4 a b] (fr.apply (/. X Y (do (fr.deep 1) [X | Y])) a b))
(fr.check many-slots [1 [2] "3" [4] 5 [6] "7" [8] 4 [4 5 "4"] 3] (fr.many 1 [2] "3" [4] 5 [6] "7" [8]))
(fr.check backward-jump [a b [c]] ((value fr.back) [a b [c]]))
(fr.check backward-handler [a b [c]] ((value fr.before) [a b [c]]))
(fr.check handler-reads-result [[a] a] ((value fr.result) [a]))
(fr.check entry-tested 7 ((value fr.entry) [(/. X X) b]))
(fr.check entry-missed [b [c]] ((value fr.entry) [a b [c]]))
(fr.check deep-copy true (fr.copies? (value *fr.n*)))
(fr.check deep-handlers (+ (value *fr.n*) 1) (fr.caught (fr.string (value *fr.n*) "") 1))
(fr.check deep-fold (value *fr.n*) (fr.fold (/. X Y (+ X Y)) (fr.string (value *fr.n*) "")))
(fr.check isolates [true true true true] (fr.receive (fr.spawn 4 (value *fr.n*))))

(output "~A passed, ~A failed (frames)~%" (value fr.passed) (value fr.failed))
