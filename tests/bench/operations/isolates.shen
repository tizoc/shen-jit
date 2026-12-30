\\ Messages, polls, starting isolates, and what several isolates do at once.

(define ops.sender
  [Out N X] -> (ops.send Out N X))

(define ops.send
  _ 0 _ -> ok
  Out N X -> (do (channel.send Out X)
                 (ops.send Out (- N 1) X)))

(define ops.receive
  _ 0 -> ok
  In N -> (do (channel.receive In)
              (ops.receive In (- N 1))))

(define ops.receiver
  [In N] -> (ops.receive In N))

\\ An isolate sends, and the builder receives as it goes.
(define ops.stream
  Room X N -> (let In (channel.new Room)
                   Out (channel.sender In)
                (isolate.scope (/. S (do (isolate.spawn-in S ops.sender [Out N X])
                                         (ops.receive In N))))))

\\ The builder sends, so its message lies in memory as the builder made it.
(define ops.out
  X N -> (let In (channel.new 64)
              Out (channel.sender In)
           (isolate.scope (/. S (do (isolate.spawn-in S ops.receiver [(channel.give In) N])
                                    (ops.send Out N X))))))

(define ops.random
  X -> (shen-jit.bit-and (+ (* X 1103515245) 12345) 1073741823))

\\ Rows of 1,000 numbers with up to Gap words of garbage between one and the next.
(define ops.scattered
  0 _ _ -> []
  N Gap X -> (let _ (absvector (+ 1 (shen-jit.bit-and (shen-jit.shift-right X 8) (- Gap 1))))
                  Row (ops.ints 1000)
               [Row | (ops.scattered (- N 1) Gap (ops.random X))]))

(define ops.records
  0 -> []
  N -> [[(str N) (cn "name-" (str (* N 7))) (* N 0.5)] | (ops.records (- N 1))])

(define ops.poll
  _ 0 -> ok
  Ins N -> (do (channel.wait-any Ins 0)
               (ops.poll Ins (- N 1))))

(define ops.nothing
  X -> X)

(define ops.starts
  0 -> ok
  N -> (do (isolate.scope (/. S (isolate.spawn-in S ops.nothing N)))
           (ops.starts (- N 1))))

(define ops.parked
  _ 0 Outs -> Outs
  S N Outs -> (let In (channel.new 1)
                   Out (channel.sender In)
                (do (isolate.spawn-in S channel.next (channel.give In))
                    (ops.parked S (- N 1) [Out | Outs]))))

(define ops.close
  [] -> ok
  [Out | Outs] -> (do (channel.close Out)
                      (ops.close Outs)))

(define ops.alive
  N -> (isolate.scope (/. S (ops.close (ops.parked S N [])))))

(define ops.abs-each
  N -> (ops.abs-loop N 0))

(define ops.names
  0 -> ok
  N -> (do (gensym a)
           (ops.names (- N 1))))

(define ops.each
  _ 0 _ _ -> ok
  S K F N -> (do (isolate.spawn-in S F N)
                 (ops.each S (- K 1) F N)))

\\ K isolates run F at once. The row is the time of one of its N operations in one of them.
(define ops.at-once
  Name K F N -> (ops.row Name N (/. M (isolate.scope (/. S (ops.each S K F M))))))

(do (ops.row "receive [1 2 3]" 300000 (/. N (ops.stream 1024 [1 2 3] N)))
    (let X (ops.ints 1000)
      (ops.row "receive 1,000 numbers" 5000 (/. N (ops.stream 16 X N))))
    (let X (ops.scattered 100 1 1)
      (ops.row "send 100 rows in one run" 20 (/. N (ops.out X N))))
    (let X (ops.scattered 100 8192 1)
      (ops.row "send 100 rows, gaps to 64 KB" 20 (/. N (ops.out X N))))
    (let X (ops.scattered 100 65536 1)
      (ops.row "send 100 rows, gaps to 512 KB" 20 (/. N (ops.out X N))))
    (let X (ops.records 20000)
      (ops.row "send 20,000 records" 20 (/. N (ops.out X N))))
    (let X (shen-jit.bytes 1000000)
      (ops.row "send 1 MB of bytes" 200 (/. N (ops.out X N))))
    (let In (channel.new 1)
         More (map (/. X (channel.new 1)) [1 2 3])
         Out (channel.sender In)
         Closed (channel.new 1)
      (do (channel.close (channel.sender Closed))
          (ops.row "poll an empty channel" 1000000 (/. N (ops.poll [In] N)))
          (ops.row "poll a closed channel" 1000000 (/. N (ops.poll [Closed] N)))
          (ops.row "poll four, all empty" 1000000 (/. N (ops.poll [In | More] N)))
          (channel.send Out 1)
          (ops.row "poll a ready channel" 1000000 (/. N (ops.poll [In] N)))
          (ops.row "poll four, the last ready" 1000000 (/. N (ops.poll (append More [In]) N)))))
    (ops.row "start an isolate" 1000 (/. N (ops.starts N)))
    (ops.row "start one of many alive" 500 (/. N (ops.alive N)))
    (ops.at-once "call C in one isolate" 1 ops.abs-each 1000000)
    (ops.at-once "call C in four at once" 4 ops.abs-each 1000000)
    (ops.at-once "new names in one isolate" 1 ops.names 50000)
    (ops.at-once "new names in four at once" 4 ops.names 50000))
