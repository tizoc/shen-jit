\\ Isolates add names, globals and compiled code to the program while the builder collects, over and
\\ over: run it with SHEN_JIT_GC_STRESS=1000. The builder holds the program's lock only for the parts of
\\ a collection that need it, and without one of them most runs fail or crash.

(define gc-test.name P N -> (intern (cn P (str N))))

\\ New names only, kept until the end. A freed one would be found again under another name, or twice.
(define gc-test.names
  [P N Out] -> (channel.send Out (trap-error (gc-test.wrong P 1 (gc-test.make P N []) 0) (/. E (error-to-string E)))))

(define gc-test.make
  _ 0 Names -> Names
  P N Names -> (gc-test.make P (- N 1) [(gc-test.name P N) | Names]))

(define gc-test.wrong
  _ _ [] Wrong -> Wrong
  P I [S | Names] Wrong -> (gc-test.wrong P (+ I 1) Names
                             (if (and (= (str S) (cn P (str I))) (= S (gc-test.name P I))) Wrong (+ Wrong 1))))

\\ For each number the first call of a function, a new name, its value and a shared list. Give the
\\ number of those that were right.
(define gc-test.program
  [P N Out] -> (channel.send Out (trap-error (gc-test.add P N 0) (/. E (error-to-string E)))))

(define gc-test.add
  _ 0 Right -> Right
  P N Right -> (let Sum ((function (gc-test.name "gc-test.f" N)) N)
                    Name (gc-test.name P N)
                    _ (set Name [N])
                    Shared (isolate.share [N Name])
                 (gc-test.add P (- N 1)
                   (if (and (= Sum (+ N N)) (= (value Name) [N]) (= Shared [N Name])) (+ Right 1) Right))))

(define gc-test.functions
  0 -> ok
  N -> (let _ (eval [define (gc-test.name "gc-test.f" N) (protect X) -> [+ (protect X) N]]) (gc-test.functions (- N 1))))

\\ Three isolates run F. Until they have answered, the builder makes a function, calls it and drops it,
\\ so that its collections have native code to sweep.
(define gc-test.run
  F P N -> (let In (channel.new 3)
                _ (gc-test.start F P N (channel.sender In) 3)
             (gc-test.collect In 3 [])))

(define gc-test.start
  _ _ _ _ 0 -> ok
  F P N Out K -> (let _ (isolate.spawn F [(@s P (str K) ".") N Out]) (gc-test.start F P N Out (- K 1))))

(define gc-test.collect
  _ 0 Got -> Got
  In Left Got -> (let F (eval-kl [lambda (protect X) [+ (protect X) Left]])
                      _ (if (= (F 1) (+ Left 1)) ok (simple-error "a function of the builder is wrong"))
                   (if (= (channel.wait-any [In] 0) [timeout])
                       (gc-test.collect In Left Got)
                       (gc-test.collect In (- Left 1) [(channel.receive In) | Got]))))

(define gc-test.rounds
  _ _ _ _ 0 Bad -> Bad
  F P N Wanted K Bad -> (gc-test.rounds F P N Wanted (- K 1)
                          (if (= (gc-test.run F (@s P (str K) ".") N) [Wanted Wanted Wanted]) Bad (+ Bad 1))))

(gc-test.functions 3000)

(let Bad (+ (gc-test.rounds gc-test.names "gc-test.a" 20000 0 10 0)
            (gc-test.rounds gc-test.program "gc-test.b" 3000 3000 1 0))
  (output "~A passed, ~A failed (collections while isolates add to the program)~%" (- 11 Bad) Bad))
