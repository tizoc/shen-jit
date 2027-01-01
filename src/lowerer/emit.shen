\\ Emission. Env maps the variables of the current code object to slots;
\\ any other variable is captured. Top is the first free slot: every slot
\\ that may still be read lies below it, so windows and temporaries go at or
\\ above it. A Target is a slot below Top, tail to return, effect to discard in register code,
\\ or an exit as below.
\\ Nothing writes a slot while a variable bound to it is in scope, so a let
\\ of one local variable to another shares its slot (inlining makes many).

(shen.x.namespace shen-jit.lower
  (use shen-jit)
  (externals [apply call-sealed call-value capture closure const effect entry exit goto jump jump-if-false
    jump-unless-entry label move none pop-handler prim push-handler skip slot tail-call
    tail-call-sealed tail-call-value trap var w< w<= wof wu< wu<= new word- word-unless-u<])

(define shen-jit.lower.slot
  X Env -> (let Binding (assoc X Env)
             (if (and (cons? Binding) (number? (tl Binding))) (tl Binding) [])))

\\ Inside an inlined loop that is not in tail position, a tail position of its body is an exit,
\\ Target [exit Kind Dest End]: the value goes to Dest, a float or word register, a slot, or
\\ nowhere for effect, and the code jumps to End, after the loop. Neither falls through.
(define expr
  B Env [shen-jit.lower.check-strides Ws Body] Target Top
  -> (do (shen-jit.lower.check-strides B Env Ws) (expr B Env Body Target Top))
  B Env [if C X Y] Target Top -> (shen-jit.lower.if B Env C X Y Target Top)
  B Env [let G [freeze E] Body] Target Top -> (shen-jit.lower.goto B Env G E Body Target Top)
      where (and (final? Target) (> (thaws G Body true) 0))
  B Env [let G [freeze E] Body] Target Top
  -> (expr B Env (frozen-in G E Body) Target Top)
      where (and (not (= Target effect)) (inline-thaw? G E Body))
  B Env [let G [freeze E] Body] D Top -> (frozen-value B Env G E Body slot D Top)
      where (and (number? D) (> (thaws G Body true) 0))
  B Env [apply [var G]] Target _ -> (emit B [jump (goto-label G Env)])
      where (and (final? Target) (in-kind? goto G Env))
  B Env [let "inlining" [const F] Body] Target Top
  -> (mark B F (freeze (expr B Env Body Target Top)))
  B Env [let "loop" [const Info] Body] Target Top
  -> (released B (freeze (inlined-loop B Env Info Body Target Top)))
      where (final? Target)
  B Env [let "loop" [const Info] Body] effect Top -> (loop-value B Env Info Body effect none Top)
  B Env [let "loop" [const Info] Body] D Top -> (loop-value B Env Info Body slot D Top)
  B Env [let X V Body] Target Top
  -> (expr B Env (nest-let X V Body) Target Top)
      where (and (registers? B) (nest-let? B Env X V Body) (unboxed? B Env V))
  B Env [let X V Body] Target Top -> (let Bound (let-bound B Env X V Top) (expr B (hd Bound) Body Target (tl Bound)))
  B Env [do X Y] Target Top
  -> (do (shen-jit.lower.effect B Env X Top)
         (expr B Env Y Target Top))
  B Env [call F Args] Target Top -> (shen-jit.lower.again B Env F Args Top)
      where (and (final? Target) (loops? B F Args))
  B Env X [exit Kind Dest End] Top -> (shen-jit.lower.exit B Env X Kind Dest End Top)
  _ _ [const _] effect _ -> skip
  _ _ [var _] effect _ -> skip
  B Env X effect Top -> (value-h B Env X effect Top)
  B Env [call F Args] tail Top
  -> (let N (length Args)
       (do (loop-args B Env Args 2 (if (> Top (+ N 2)) Top (+ N 2)) [] [])
           (emit B (named-call B F tail 0 N))))
  B Env [call F Args] Target Top
  -> (do (window B Env Args (+ Top 2))
         (emit B (named-call B F Target Top (length Args))))
  B Env [apply [apply F A] X] Target Top
  -> (let Chain (chain F [A X])
       (if (and (simple? (tl (tl Chain))) (< (length Chain) 257))
           (apply-all B Env Chain Target Top)
           (apply-value B Env [apply F A] [X] Target Top)))
  B Env [apply F | Args] Target Top -> (apply-value B Env F Args Target Top)
  B Env [trap X E H] Target Top -> (shen-jit.lower.trap B Env X E H Target Top)
  B Env X tail Top -> (emit B [return (operand B Env X Top)])
  B Env X D Top -> (shen-jit.lower.value B Env X D Top))

(define apply-value
  B Env F Args Target Top
  -> (do (window B Env [F | Args] (+ Top 1))
         (emit B (if (= Target tail)
                     [tail-call-value Top (length Args)]
                     [call-value Target Top (length Args)]))))

\\ Only variables and constants can be read ahead of the first application
\\ and read again if the head has no matching entry. The first argument comes
\\ before that application anyway, so it may be any expression.
(define simple?
  [] -> true
  [[var _] | Xs] -> (simple? Xs)
  [[const _] | Xs] -> (simple? Xs)
  _ -> false)

\\ For ((F A1) ... An), n >= 2, evaluate F once. Use the matching entry
\\ (including the alternate one from finish-closure), else apply one by one.
\\ An A1 to compute goes to a slot first, after F, for either way to read.
(define apply-all
  B Env [Head A | Args] Target Top
  -> (let H (shen-jit.lower.fresh)
          V (shen-jit.lower.fresh)
          S (head-slot B Env Head Top)
          D (if (= S Top) (+ Top 1) Top)
          Computed (shen-jit.lower.value B Env A D (+ D 1))
       (apply-all B [[H | S] [V | D] | Env] [[var H] [var V] | Args] Target (+ D 1)))
      where (not (simple? [A]))
  B Env [Head | Args] Target Top
  -> (let H (shen-jit.lower.fresh)
          S (head-slot B Env Head Top)
          Env1 [[H | S] | Env]
          W (if (= S Top) (+ Top 1) Top)
          N (length Args)
          Fallback (new-label B)
       (do (window B Env1 [[var H] | Args] (+ W 1))
           (emit B [jump-unless-entry S N Fallback])
           (if (= Target tail)
               (do (emit B [tail-call-value W N])
                   (emit B [label Fallback])
                   (apply-each B Env1 [var H] Args tail W))
               (let Done (new-label B)
                 (do (emit B [call-value Target W N])
                     (emit B [jump Done])
                     (emit B [label Fallback])
                     (apply-each B Env1 [var H] Args Target W)
                     (emit B [label Done])))))))

\\ The slot of a variable head, or Top after evaluating any other.
(define head-slot
  B Env [var X] _ -> (shen-jit.lower.slot X Env) where (number? (shen-jit.lower.slot X Env))
  B Env Head Top -> (do (shen-jit.lower.value B Env Head Top (+ Top 1)) Top))

(define apply-each
  B Env F [A] Target Top -> (apply-value B Env F [A] Target Top)
  B Env F [A | As] Target Top
  -> (let R (shen-jit.lower.fresh)
       (do (apply-value B Env F [A] Top (+ Top 1))
           (apply-each B [[R | Top] | Env] [var R] As Target (+ Top 1)))))

\\ (let G (freeze E) Body) in tail position, or at an exit of an inlined loop,
\\ where Body uses G only as (thaw G) in such a position, as the factoriser's
\\ GoTo bindings do: E becomes code at a label after Body and each (thaw G) a
\\ jump to it, so no closure is made. E's variables keep their slots, since
\\ Body only writes at or above Top and ends in a return, a tail call or a
\\ jump out of the loop on every other path. For the same reason the registers Body took go
\\ back before E, which sees only those bound before.
(define shen-jit.lower.goto
  B Env G E Body Target Top
  -> (let L (new-label B)
       (do (released B (freeze (expr B [[G goto L] | Env] Body Target Top)))
           (emit B [label L])
           (expr B Env E Target Top))))

\\ The same where the let's value goes to a slot or a register Dest of Kind: Body and E give it there
\\ as at an exit of an inlined loop, and go on past both.
(define frozen-value
  B Env G E Body Kind Dest Top
  -> (local-exit B Kind Dest (/. Target (shen-jit.lower.goto B Env G E Body Target Top))))

\\ For effect the enclosing expression releases the registers. For a slot, release
\\ the store's temporaries here and give back the bytes.
(define store-value
  B Env Op M I V effect Top -> (stored B Env Op (operand B Env M Top) I V Top)
  B Env Op M I V D Top -> (let OM (operand B Env M Top)
                               Store (released B (freeze (stored B Env Op OM I V Top)))
                            (if (= OM D) skip (emit B [move D OM]))))

\\ A target that never falls through: a tail position, or an exit of an inlined loop.
(define final?
  tail -> true
  [exit | _] -> true
  _ -> false)

(define goto-label
  G Env -> (hd (tl (tl (assoc G Env)))))

\\ The number of (thaw G) in tail position in X, or -1 if X uses G in any
\\ other way or binds G again. Tail says whether X is in tail position.
(define thaws
  G [apply [var G]] true -> 1
  G [var G] _ -> -1
  G [if C X Y] Tail -> (if (< (thaws G C false) 0) -1 (thaws-both G X Tail Y Tail))
  G [let G _ _] _ -> -1
  \\ A frozen E that is itself a label is code in tail position.
  G [let _ [freeze E] Body] true -> (thaws G Body true)
      where (not (shen-jit.lower.occurs? G E))
  G [let H [freeze E] Body] true -> (thaws-both G E true Body true)
      where (> (thaws H Body true) 0)
  G [let _ V Body] Tail -> (thaws-both G V false Body Tail)
  G [do X Y] Tail -> (thaws-both G X false Y Tail)
  G [and X Y] _ -> (thaws-both G X false Y false)
  G [or X Y] _ -> (thaws-both G X false Y false)
  G [lambda G _] _ -> -1
  G [lambda _ Body] _ -> (thaws G Body false)
  G [freeze Body] _ -> (thaws G Body false)
  G [prim _ Args] _ -> (non-tail G Args)
  G [call _ Args] _ -> (non-tail G Args)
  G [apply F | Arg] _ -> (if (< (thaws G F false) 0) -1 (non-tail G Arg))
  G [trap _ G _] _ -> -1
  G [trap X _ H] _ -> (thaws-both G X false H false)
  _ _ _ -> 0)

\\ (let G (freeze E) Body), where Body uses G once, as (thaw G): that thaw
\\ becomes E itself and the let goes, so no closure is made. E then runs
\\ exactly when the thaw would have, with the same values, provided Body
\\ binds no variable of E.
(define inline-thaw?
  G E Body -> (and (single-thaw? G Body)
                   (empty? (intersection (vars-of E)
                                         (binders Body)))))

(define vars-of
  [var X] -> [X]
  [const _] -> []
  [X | Xs] -> (union-all (map (/. Y (vars-of Y)) [X | Xs]))
  _ -> [])

\\ Callers only ask whether a name is bound. Keep duplicates and collect
\\ into one list. Walk the children separately so a suffix of a node is
\\ never mistaken for a binding form. Constants can contain arbitrary data.
(define binders
  X -> (bound-names X []))

(define bound-names
  [let X V Body] Acc -> (bound-names Body [X | (bound-names V Acc)])
  [lambda X Body] Acc -> (bound-names Body [X | Acc])
  [trap X E H] Acc -> (bound-names H [E | (bound-names X Acc)])
  [const _] Acc -> Acc
  [var _] Acc -> Acc
  [X | Xs] Acc -> (bound-parts Xs (bound-names X Acc))
  _ Acc -> Acc)

(define bound-parts
  [X | Xs] Acc -> (bound-parts Xs (bound-names X Acc))
  _ Acc -> Acc)

\\ A non-tail child can only return 0 or -1. Stop at the first invalid
\\ use without constructing a list of [child tail-position] pairs.
(define thaws-both
  G X TX Y TY -> (let N (thaws G X TX)
                   (if (< N 0) -1
                       (let M (thaws G Y TY)
                         (if (< M 0) -1 (+ N M))))))

(define non-tail
  _ [] -> 0
  G [X | Xs] -> (if (< (thaws G X false) 0) -1 (non-tail G Xs)))

\\ Compute X into slot D, which is below Top.
(define shen-jit.lower.value
  B Env X D Top -> (do (reserve B D) (value-h B Env X D Top)))

\\ Recognise stores before giving a discarded result a temporary slot.
(define value-h
  B Env [prim Op [M I V]] D Top -> (store-value B Env Op M I V D Top)
      where (register-store? B Env Op I V)
  B Env [prim shen-jit.copy-bytes [M I W [const 0] [const 8]]] D Top -> (store-value B Env shen-jit.s64! M I W D Top)
      where (word-stored? B Env I W)
  B Env X effect Top -> (shen-jit.lower.value B Env X Top (+ Top 1))
  B _ [const X] D _ -> (emit B [const D (constant B X)])
  \\ A read that register code takes into a register, here into its slot as it is.
  B Env [prim Op Args] D Top -> (emit B [prim D (emitted-prim Op) | (operands B Env Args Top)])
      where (read-into-register? Op)
  \\ A raise in code with registers: what its message reads from them boxed first, and the message,
  \\ which calls make, made as boxed code, so that nothing it computes is in a register across them.
  B Env [prim simple-error [Message]] D Top
  -> (let Spilled (spill B Env (vars-of Message) Top)
          Floats (<-address B 12)
          Off (address-> B 12 boxed)
          O (operand B (hd Spilled) Message (hd (tl Spilled)))
          On (address-> B 12 Floats)
       (emit B [prim D simple-error O]))
      where (registers? B)
  B Env X D Top -> (box B Env X D Top)
      where (unboxed? B Env X)
  B Env [prim Op Args] D Top
  -> (shen-jit.lower.if B Env [prim Op Args] [const true] [const false] D Top)
      where (unboxed-test? B Env Op Args)
  B Env [prim shen-jit.word-op [[const Op] [prim shen-jit.word-op [[const wof] X [const _]]]
                                           [prim shen-jit.word-op [[const wof] Y [const _]]]]] D Top
  -> (value-h B Env (fixnum-order Op X Y) D Top)
      where (element? Op [wu< wu<=])
  B Env [var X] D _ -> (load-var B Env X D)
  \\ A chain of conses with constant heads stays in one slot: only the innermost
  \\ reads other slots. A parameter's slot is left out, as nothing but a tail
  \\ call may read it once written; the tail then goes to a slot above.
  B Env [prim cons [[const A] [prim cons Args]]] D Top
  -> (let K (constant B A)
       (do (value-h B Env [prim cons Args] D Top)
           (emit B [prim D cons [const K] D])))
      where (>= D (+ 2 (<-address B 1)))
  B Env [prim Op Args] D Top
  -> (emit B [prim D Op | (operands B Env Args Top)])
  B Env [lambda X Body] D Top -> (shen-jit.lower.closure B Env [X] Body D Top true)
  B Env [freeze Body] D Top -> (shen-jit.lower.closure B Env [] Body D Top false)
  B Env [and X Y] D Top
  -> (shen-jit.lower.if B Env [and X Y] [const true] [const false] D Top)
  B Env [or X Y] D Top
  -> (shen-jit.lower.if B Env [or X Y] [const true] [const false] D Top)
  B Env X D Top -> (expr B Env X D Top))

(define load-var
  B Env X D -> (let Binding (assoc X Env)
                 (cond ((empty? Binding)
                        (emit B [capture D (capture-index B X)]))
                       ((= (tl Binding) D) skip)
                       (true (emit B [move D (tl Binding)])))))

\\ An operand for X: a local variable's own slot, (const K) for a constant,
\\ or Top, after computing X there.
(define operand
  _ Env [var X] _ -> (shen-jit.lower.slot X Env) where (number? (shen-jit.lower.slot X Env))
  B _ [const X] _ -> [const (constant B X)]
  B Env X Top -> (do (shen-jit.lower.value B Env X Top (+ Top 1)) Top))

(define operands
  _ _ [] _ -> []
  B Env [X | Xs] Top
  -> (let S (operand B Env X Top)
       [S | (operands B Env Xs (if (= S Top) (+ Top 1) Top))]))

\\ Evaluate Xs into consecutive slots from S, each above the previous ones.
(define window
  _ _ [] _ -> skip
  B Env [X | Xs] S -> (do (shen-jit.lower.value B Env X S (+ S 1))
                          (window B Env Xs (+ S 1))))

\\ Whether [var X] occurs anywhere in Y, among the variables vars-of finds, stopping at the first.
(define var-occurs?
  X [var X] -> true
  _ [var _] -> false
  _ [const _] -> false
  X [Y | Ys] -> (if (var-occurs? X Y) true (var-occurs-each? X Ys))
  _ _ -> false)

(define var-occurs-each?
  X [Y | Ys] -> (if (var-occurs? X Y) true (var-occurs-each? X Ys))
  _ _ -> false)

(define named-call
  B F Target A N
  -> (let Sealed (or (= F shen-jit.eval-kl) (element? F (<-address B 2)) (shen-jit.sealed? F))
       (do (reserve B (+ A (+ N 1)))
           (cond ((and (= Target tail) Sealed) [tail-call-sealed A F N])
                 ((= Target tail) [tail-call A F N])
                 (Sealed [call-sealed Target A F N])
                 (true [call Target A F N])))))

\\ What the test and each branch took in registers goes back after it: the else and what follows
\\ see only what was bound before. Each branch first checks a register that the test finds below a
\\ fixnum only in the other, if it may be past the greatest one (enter-branch).
(define shen-jit.lower.if
  \\ An else that jumps to a label: the test jumps there itself.
  B Env C X [apply [var G]] Target Top
  -> (do (test B Env C (goto-label G Env) Top)
         (if-branch B Env C true X Target Top))
      where (and (final? Target) (in-kind? goto G Env)
                 (or (not (registers? B)) (= none (past-unbounded Env (tested Env C) false))))
  \\ In a loop, a test whose else goes round again and whose then leaves: the test is negated, so
  \\ that the round falls through and the way out is jumped to. Each round then takes one branch, the
  \\ loop's own, where it took two.
  B Env C X Y Target Top
  -> (let Out (new-label B)
       (do (released B (freeze (do (test-false B Env C Out Top)
                                   (if-branch B Env C false Y Target Top))))
           (emit B [label Out])
           (released B (freeze (if-branch B Env C true X Target Top)))))
      where (and (final? Target) (negatable? B Env C) (goes-round? B Y) (not (goes-round? B X)))
  \\ An and whose last test is not, inlined: the tests before it jump to the else, which is placed
  \\ after the test of not's argument, which jumps to the then where that is false and falls through
  \\ where it is true. The else is neither copied nor jumped over, and no Boolean is made.
  B Env C X Y Target Top
  -> (let Split (negated-last C)
          Else (new-label B)
          Then (new-label B)
          End (branch-end B Target Y)
       (do (released B (freeze (do (test B Env (hd Split) Else Top)
                                   (test B Env (hd (tl Split)) Then Top)
                                   (emit B [label Else])
                                   (if-branch B Env C false Y Target Top))))
           (jump-to-end B End)
           (emit B [label Then])
           (released B (freeze (if-branch B Env C true X Target Top)))
           (place-end B End)))
      where (and (not (= Target effect)) (cons? (negated-last C)))
  B Env C X Y Target Top
  -> (let Else (new-label B)
          End (branch-end B Target X)
       (do (released B (freeze (do (test B Env C Else Top)
                                   (if-branch B Env C true X Target Top))))
           (jump-to-end B End)
           (emit B [label Else])
           (released B (freeze (if-branch B Env C false Y Target Top)))
           (place-end B End))))

\\ The tests of an and chain before its last, as one, and the test that the last, not inlined, negates;
\\ or none.
(define negated-last
  [and A Last] -> (let Test (negated-test Last)
                    (if (= Test none)
                        (let Split (negated-last Last)
                          (if (= Split none) none [[and A (hd Split)] (hd (tl Split))]))
                        [A Test]))
  _ -> none)

(define if-branch
  B Env C Truth X Target Top -> (expr B (enter-branch B Env C Truth) X Target Top))

\\ Whether X, in tail position, may go round the loop again.
(define goes-round?
  B [if _ X Y] -> (or (goes-round? B X) (goes-round? B Y))
  _ [let "loop" _ _] -> false
  B [let _ _ Body] -> (goes-round? B Body)
  B [do _ Y] -> (goes-round? B Y)
  B [call F Args] -> (loops? B F Args)
  _ _ -> false)

\\ A test of two fixnums or words in registers, which test-false can turn round, past the lets of
\\ one variable to another that an inlined call's arguments make. Floats are left out, as NaN is
\\ neither below nor at or above another, and = in general, but for = of a fixnum and 0, which is
\\ the fixnum below 1 as unsigned words.
(define negatable?
  B Env [let "inlining" _ C] -> (negatable? B Env C)
  B Env [let X V C] -> (negatable? B [[X | (if (unboxed? B Env V) (kind-of Env V) none)] | Env] C)
      where (not (string? X))
  B Env [prim = [X [const 0]]] -> (fixnum-operand? B Env X)
  B Env [prim = [[const 0] X]] -> (fixnum-operand? B Env X)
  B Env [prim Op [X Y]] -> (and (registers? B) (element? Op [< > <= >=])
                                (word-register-kind? (common-kind Env X Y)))
  B Env [prim shen-jit.word-op [[const Op] X Y]] -> (and (element? Op [w< w<= wu< wu<=])
                                                         (unboxed-test? B Env shen-jit.word-op [[const Op] X Y]))
  _ _ _ -> false)

\\ Fall through when C, which negatable? takes, is false; continue at Else when it is true. Its
\\ operands are computed in the same order.
(define test-false
  B Env [let "inlining" [const F] C] Else Top -> (mark B F (freeze (test-false B Env C Else Top)))
  B Env [let X V C] Else Top -> (let Bound (let-bound B Env X V Top) (test-false B (hd Bound) C Else (tl Bound)))
  B Env [prim = [X [const 0]]] Else Top -> (unboxed-test B Env u>= X [const 1] Else Top)
  B Env [prim = [[const 0] X]] Else Top -> (unboxed-test B Env u>= X [const 1] Else Top)
  B Env [prim Op [X Y]] Else Top -> (unboxed-test B Env (negation Op) X Y Else Top)
  B Env [prim shen-jit.word-op [[const Op] X Y]] Else Top -> (unboxed-test B Env (negation Op) X Y Else Top))

(define negation
  < -> >=
  >= -> <
  > -> <=
  <= -> >
  w< -> >=
  w<= -> >
  wu< -> u>=
  wu<= -> u>)

\\ Only the first arm emitted can need a jump over the other. In the negated-last
\\ case this is the else arm. A tail, an exit or a raise cannot fall through.
(define branch-end
  B Target First -> (if (or (final? Target) (raises? First)) none (new-label B)))

(define jump-to-end
  _ none -> skip
  B L -> (emit B [jump L]))

(define place-end
  _ none -> skip
  B L -> (emit B [label L]))

\\ Fall through when X is true; continue at Else when it is false.
(define test
  B Env [and X Y] Else Top -> (do (test B Env X Else Top)
                                  (test B Env Y Else Top))
  B Env [or X Y] Else Top
  -> (let Next (new-label B)
          Then (new-label B)
       (do (test B Env X Next Top)
           (emit B [jump Then])
           (emit B [label Next])
           (test B Env Y Else Top)
           (emit B [label Then])))
  \\ An inlined call's guard is an if: its branches are tests too, rather than
  \\ a Boolean to test again. A constant branch, as in not, is left to the
  \\ JIT, which follows the constant to the one jump it takes.
  B Env [if C X Y] Else Top
  -> (let Other (new-label B)
          Then (new-label B)
       (do (test B Env C Other Top)
           (test B Env X Else Top)
           (emit B [jump Then])
           (emit B [label Other])
           (test B Env Y Else Top)
           (emit B [label Then])))
      where (not (or (constant? X) (constant? Y)))
  \\ The factoriser binds each selector with a let inside the and that
  \\ tests it: the body is a test too, rather than a Boolean to test again.
  B Env [let "inlining" [const F] Body] Else Top
  -> (mark B F (freeze (test B Env Body Else Top)))
  B Env [let "loop" C Body] Else Top
  -> (emit B [jump-if-false (operand B Env [let "loop" C Body] Top) Else])
  B Env [shen-jit.lower.within I C Lim] Else Top
  -> (released B
       (freeze (let Index (if (= C 0)
                             (hd (word-of Env I))
                             (word-instruction-to B Env word- [var I] [const C] Top new))
                 (emit B [word-unless-u< Index (hd (word-of Env Lim)) Else]))))
  B Env [prim Op [X Y]] Else Top -> (unboxed-test B Env Op X Y Else Top)
      where (unboxed-test? B Env Op [X Y])
  B Env [prim shen-jit.word-op [[const Op] X Y]] Else Top -> (unboxed-test B Env Op X Y Else Top)
      where (unboxed-test? B Env shen-jit.word-op [[const Op] X Y])
  B Env [prim shen-jit.word-op [[const Op] [prim shen-jit.word-op [[const wof] X [const _]]]
                                           [prim shen-jit.word-op [[const wof] Y [const _]]]]] Else Top
  -> (test B Env (fixnum-order Op X Y) Else Top)
      where (element? Op [wu< wu<=])
  B Env [let X V Body] Else Top -> (let Bound (let-bound B Env X V Top) (test B (hd Bound) Body Else (tl Bound)))
  B Env [do X Y] Else Top -> (do (shen-jit.lower.effect B Env X Top)
                                 (test B Env Y Else Top))
  B Env X Else Top -> (emit B [jump-if-false (operand B Env X Top)
                                                              Else]))

\\ Two fixnums compared as unsigned 64-bit words where no word register holds them, as in boxed
\\ code, which would box each word: the fixnums with their sign bits flipped, compared as they are,
\\ are in the same order, and the flip tests each for a fixnum, as making its word does. The sign
\\ bit is the least fixnum, computed, as its literal's magnitude is past the greatest one.
(define fixnum-order
  Op X Y -> (let Sign [const (- -2305843009213693951 1)]
              [prim (if (= Op wu<) < <=) [[prim shen-jit.bit-xor [X Sign]] [prim shen-jit.bit-xor [Y Sign]]]]))

(define constant?
  [const _] -> true
  _ -> false)

\\ The protected expression is never in tail position; the handler is when
\\ the trap-error is. E is bound to the exception in slot Top.
(define shen-jit.lower.trap
  B Env X E H Target Top
  -> (let Handler (new-label B)
          End (if (final? Target) none (new-label B))
          S (if (= Target tail) Top Target)
       (do (emit B [push-handler Handler])
           (shen-jit.lower.value B Env X S (if (= Target tail) (+ Top 1) Top))
           (emit B [pop-handler])
           (if (= Target tail)
               (emit B [return S])
               (jump-to-end B End))
           (emit B [label Handler])
           (reserve B Top)
           (if (var-occurs? E H)
               (emit B [exception Top])
               skip)
           (expr B [[E | Top] | Env] H Target (+ Top 1))
           (place-end B End))))

\\ Lower a lambda or freeze body as nested code, then capture the variables
\\ it uses from enclosing scopes, in the order the nested code numbered them.
(define shen-jit.lower.closure
  B Env Params Body D Top Entry
  -> (let Kind (if (empty? Params) freeze lambda)
          Nested (builder Kind (length Params) (<-address B 2))
          C (add-code B (finish-closure Nested Params Body Entry))
          Slots (operands B Env (reverse (<-address Nested 8)) Top)
       (emit B [closure D C | Slots])))

\\ A lambda that returns lambdas, as (/. A B C Body) and lambda forms are,
\\ also takes all their arguments at once: (entry N L) comes first, then
\\ the usual one-argument body, then at L the innermost body with the N
\\ parameters in slots 2 to N+1. Its free variables are the outer
\\ lambda's, so it reads them from the same closure. Only the outermost
\\ lambda of a chain has one, and only when the innermost body is at most
\\ 400 nodes, since it is a second copy. Code lowered at stage 0 (Sealed is
\\ not []) has none: the kernel does not apply its own chains to several
\\ arguments, and its 183 lambda forms would grow the image by 5%; those
\\ fn makes later have them.
(define finish-closure
  B [P] [lambda X Body] true
  -> (let All [P X | (lambda-params Body)]
       (do (if (and (< (length All) 256) (distinct? All))
               (let N (length All)
                    L (new-label B)
                 (do (emit B [entry N L])
                     (plain-return B P X Body)
                     (emit B [label L])
                     (reserve B (+ 1 N))
                     (expr B (shen-jit.lower.bind All 2) (lambda-body Body) tail (+ 2 N))))
               (plain-return B P X Body))
           (code-form B)))
      where (and (empty? (<-address B 2)) (<= (size (lambda-body Body)) 400))
  B [P] [lambda X Body] _ -> (do (plain-return B P X Body) (code-form B))
  B Params Body _ -> (code-form (emit-body B Params Body)))

(define plain-return
  B P X Body -> (let Top (<-address B 7)
                  (do (reserve B Top)
                      (shen-jit.lower.closure B [[P | 2]] [X] Body Top (+ Top 1) false)
                      (emit B [return Top]))))

\\ The entry binds every name at once, so each must be bound once.
(define distinct?
  [] -> true
  [X | Xs] -> (and (not (element? X Xs)) (distinct? Xs))))
