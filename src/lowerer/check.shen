\\ Checks for the shen-jit lowerer (test code).
\\
\\ Run from the shen-jit directory, after src/lowerer/stage0.shen, under the
\\ same host, once make has written build/tools/lower.shen and native.shen:
\\
\\   HOST script src/lowerer/check.shen [KLAMBDA-DIR [SBC-DIR]]
\\
\\ 1. Reads every build/stage0/*.sbc file back with a small reader for the
\\    stage 0 syntax and compares it with a fresh in-memory lowering.
\\ 2. Checks the structure of every code object: slot, window, constant,
\\    code and capture bounds, labels, primitive arities, call kinds against
\\    the sealed definitions and their arities, nested code shapes.
\\ 3. Runs a forward dataflow over each instruction list: every slot read is
\\    written on all paths (so a call's window, which clobbers every slot
\\    from A up, never holds a live value), handlers are balanced at every
\\    return and tail call, exception only starts a handler, jumps go
\\    forward, and no code falls off the end.
\\ 4. Unit cases with expected instruction lists, malformed inputs that the
\\    lowerer must reject, and broken code objects that this checker must
\\    reject.
\\ 5. Checks that normalization's output, for every definition and unit case,
\\    is the language the emitter takes: only its nodes, of their shapes,
\\    each variable bound where it is used, and each primitive given its
\\    arity. Most bad shapes would make the emitter loop, and an unbound
\\    variable would fail check 2 as a capture, but a dynamic call with two
\\    arguments, or a binder left out of scope, which makes its uses
\\    constants, would make code that checks 2 and 3 accept.

(set *hush* true)
(load "src/lowerer/host.shen")
(load "build/tools/namespaces.shen")
(stage0.namespaces.initialise)
(load "build/tools/lower.shen")
(load "build/tools/native.shen")
(set *hush* false)
(set *maximum-print-sequence-size* 100000)

(set shen-jit.check.*failures* 0)
(set shen-jit.check.*quiet* false)

(define shen-jit.check.fail
  Where Message X
  -> (do (set shen-jit.check.*failures* (+ 1 (value shen-jit.check.*failures*)))
         (if (and (not (value shen-jit.check.*quiet*)) (<= (value shen-jit.check.*failures*) 40))
             (output "FAIL ~A: ~A ~R~%" Where Message X)
             skip)
         false))

(define shen-jit.check.defuns
  Forms -> (mapcan (/. X (if (and (cons? X) (= (hd X) defun)) [X] [])) Forms))

\\ ---------------------------------------------------------------------------
\\ A reader for the stage 0 syntax (see stage0.shen), on bytes. Floats stay as
\\ [shen-jit.check.float Text] and are compared by their printed form.

(define shen-jit.check.read-sbc
  Path -> (shen-jit.check.read-all (read-file-as-bytelist Path)))

(define shen-jit.check.read-all
  [] -> []
  [B | Bs] -> (shen-jit.check.read-all Bs) where (element? B [10 32])
  Bs -> (let R (shen-jit.check.read-form Bs)
          [(hd R) | (shen-jit.check.read-all (tl R))]))

(define shen-jit.check.read-form
  [40 | Bs] -> (shen-jit.check.read-list Bs [])
  [34 | Bs] -> (shen-jit.check.read-string Bs [])
  Bs -> (shen-jit.check.read-token Bs []))

(define shen-jit.check.read-list
  [41 | Bs] Acc -> [(reverse Acc) | Bs]
  [B | Bs] Acc -> (shen-jit.check.read-list Bs Acc) where (element? B [10 32])
  [] _ -> (simple-error "sbc: unterminated list")
  Bs Acc -> (let R (shen-jit.check.read-form Bs)
              (shen-jit.check.read-list (tl R) [(hd R) | Acc])))

(define shen-jit.check.read-string
  [34 | Bs] Acc -> [(shen-jit.check.bytes->string (reverse Acc) "") | Bs]
  [92 120 H L | Bs] Acc -> (shen-jit.check.read-string
                             Bs [(+ (* 16 (shen-jit.check.hex H)) (shen-jit.check.hex L)) | Acc])
  [92 C | Bs] Acc -> (shen-jit.check.read-string Bs [C | Acc]) where (element? C [34 92])
  [C | Bs] Acc -> (shen-jit.check.read-string Bs [C | Acc]) where (and (>= C 32) (<= C 126))
  _ _ -> (simple-error "sbc: bad string"))

(define shen-jit.check.hex
  C -> (- C 48) where (and (>= C 48) (<= C 57))
  C -> (- C 87) where (and (>= C 97) (<= C 102))
  _ -> (simple-error "sbc: bad hex digit"))

(define shen-jit.check.bytes->string
  [] S -> S
  [B | Bs] S -> (shen-jit.check.bytes->string Bs (cn S (n->string B))))

(define shen-jit.check.read-token
  [B | Bs] Acc -> (shen-jit.check.read-token Bs [B | Acc]) where (not (element? B [10 32 40 41]))
  Bs Acc -> [(shen-jit.check.token (reverse Acc)) | Bs])

(define shen-jit.check.token
  [] -> (simple-error "sbc: empty token")
  Bytes -> (let Text (shen-jit.check.bytes->string Bytes "")
             (cond ((= Text "true") true)
                   ((= Text "false") false)
                   ((not (shen-jit.check.numeric? Bytes)) (intern Text))
                   ((shen-jit.check.integer-text? Bytes) (shen-jit.check.integer Bytes))
                   (true [shen-jit.check.float Text]))))

(define shen-jit.check.digit?
  B -> (and (>= B 48) (<= B 57)))

(define shen-jit.check.numeric?
  [B | _] -> true where (shen-jit.check.digit? B)
  [B C | _] -> (shen-jit.check.digit? C) where (element? B [43 45 46])
  _ -> false)

(define shen-jit.check.integer-text?
  [45 | Bs] -> (shen-jit.check.integer-text? Bs)
  Bs -> (and (cons? Bs) (shen-jit.check.all-digits? Bs)))

(define shen-jit.check.all-digits?
  [] -> true
  [B | Bs] -> (and (shen-jit.check.digit? B) (shen-jit.check.all-digits? Bs)))

(define shen-jit.check.integer
  [45 | Bs] -> (- 0 (shen-jit.check.integer Bs))
  Bs -> (shen-jit.check.digits Bs 0))

(define shen-jit.check.digits
  [] N -> N
  [B | Bs] N -> (shen-jit.check.digits Bs (+ (* 10 N) (- B 48))))

(define shen-jit.check.same?
  [shen-jit.check.float T] X -> (and (number? X) (= (str X) T))
  X [shen-jit.check.float T] -> (and (number? X) (= (str X) T))
  [X | Xs] [Y | Ys] -> (and (shen-jit.check.same? X Y) (shen-jit.check.same? Xs Ys))
  X Y -> (and (number? Y) (= (str X) (str Y))) where (number? X)
  X Y -> (= X Y))

\\ Where the lowerer's code is held to more than hand-written code: its
\\ constants are literals, a sealed call matches the sealed definition's arity,
\\ and a parameter it has overwritten is read only as a tail call's argument.

(define shen-jit.check.literal?
  [shen-jit.check.float _] -> true
  [X | Xs] -> (and (shen-jit.check.literal? X) (shen-jit.check.literal? Xs))
  X -> (stage0.lower.literal? X))

(define shen-jit.check.arity
  F -> (trap-error (get F shen-jit.check.arity) (/. E -1)))

(define shen-jit.check.sealed?
  F N -> (= (shen-jit.check.arity F) N))

(define shen-jit.check.open?
  F -> (and (symbol? F) (= (shen-jit.check.arity F) -1) (not (stage0.lower.fixed? F))))

\\ On entry with N arguments: slot 1 and the parameters are set.
(define shen-jit.check.entry-state
  N -> (let Params (shen-jit.check.range 2 (+ N 1))
         [(append [1 | Params] (map (/. P [param P]) Params)) | []]))

\\ ---------------------------------------------------------------------------
\\ Normalized code (see shen-jit.lower.norm). At most one failure for each
\\ definition: the checks stop at the first.

(define shen-jit.check.normalized
  [defun F Params Body] -> (do (set stage0.lower.*inline-depth* 0)
                               (set stage0.lower.*fresh* 0)
                               (shen-jit.check.norm F Params
                                                    (stage0.lower.norm Params (stage0.lower.share Body))))
  X -> (do (set stage0.lower.*inline-depth* 0)
           (set stage0.lower.*fresh* 0)
           (shen-jit.check.norm eval-kl [] (stage0.lower.norm [] X))))

(define shen-jit.check.norm
  W S [const X] -> (shen-jit.check.assert (or (not (shen-jit.symbol? X)) (not (element? X S))) W "bound variable as a constant" X)
  W S [var X] -> (shen-jit.check.assert (element? X S) W "unbound variable" X)
  W S [if C X Y] -> (shen-jit.check.norms W S [C X Y])
  W S [and X Y] -> (shen-jit.check.norms W S [X Y])
  W S [or X Y] -> (shen-jit.check.norms W S [X Y])
  W S [do X Y] -> (shen-jit.check.norms W S [X Y])
  W S [let Tag [const _] Body] -> (shen-jit.check.norm W S Body) where (element? Tag ["loop" "inlining"])
  W S [let X V Body] -> (and (or (number? X) (shen-jit.check.binder W X)) (shen-jit.check.norm W S V)
                             (shen-jit.check.norm W [X | S] Body))
  W S [lambda X Body] -> (and (shen-jit.check.binder W X) (shen-jit.check.norm W [X | S] Body))
  W S [freeze X] -> (shen-jit.check.norm W S X)
  W S [prim Op Args] -> (and (shen-jit.check.norms W S Args)
                             (shen-jit.check.assert (= (length Args) (shen-jit.check.prim-arity Op))
                                                    W "primitive arity" [Op | Args]))
  W S [call F Args] -> (and (shen-jit.check.binder W F) (shen-jit.check.norms W S Args))
  W S [apply F] -> (shen-jit.check.norm W S F)
  W S [apply F X] -> (shen-jit.check.norms W S [F X])
  W S [trap X E H] -> (and (shen-jit.check.norm W S X) (or (number? E) (shen-jit.check.binder W E))
                           (shen-jit.check.norm W [E | S] H))
  W _ X -> (shen-jit.check.fail W "not normalized" X))

(define shen-jit.check.norms
  _ _ [] -> true
  W S [X | Xs] -> (and (shen-jit.check.norm W S X) (shen-jit.check.norms W S Xs))
  W _ X -> (shen-jit.check.fail W "improper list" X))

(define shen-jit.check.binder
  W X -> (shen-jit.check.assert (shen-jit.symbol? X) W "not a symbol" X))

\\ ---------------------------------------------------------------------------
\\ Unit cases: [Form Sealed Expected], where Sealed pairs names with arities
\\ and Expected is the code object (of the defun, when Form is one). Strings
\\ are read with the stage 0 reader above: the Shen reader would curry
\\ applications of known functions such as code and return.

(define shen-jit.check.units
  -> [
      \\ let: the value goes to the next free slot, which the body then uses.
      ["(defun f (X Y) (let Z (+ X 1) (foo Z (cons Y ()))))" [[foo | 2]]
       "(code f 2 5 (1 ())
          ((prim 4 + 2 (const 0)) (move 2 4) (prim 3 cons 3 (const 1))
           (tail-call-sealed 0 foo 2)) ())"]
      \\ A tail call computes its arguments in place, except one whose
      \\ parameter a later argument still reads, as when they swap.
      ["(defun f (X Y) (foo Y X))" [[foo | 2]]
       "(code f 2 5 () ((move 4 3) (move 3 2) (move 2 4) (tail-call-sealed 0 foo 2)) ())"]
      \\ Nested lambdas: the inner one captures X through the middle one. The
      \\ middle one also takes both arguments at once, at label 0.
      ["(defun f (X) (lambda Y (lambda Z (cons X (cons Y Z)))))" []
       "(code f 1 4 () ((closure 3 0 2) (return 3))
          ((code lambda 1 7 () ((entry 2 0) (capture 4 0) (closure 3 0 4 2) (return 3) (label 0)
                                (capture 5 0) (prim 6 cons 2 3) (prim 4 cons 5 6) (return 4))
            ((code lambda 1 7 () ((capture 4 0) (capture 6 1) (prim 5 cons 6 2)
                                  (prim 3 cons 4 5) (return 3)) ())))))"]
      \\ trap-error with a literal handler, in tail position.
      ["(defun f (X) (trap-error (hd X) (lambda E (error-to-string E))))" []
       "(code f 1 5 ()
          ((push-handler 0) (prim 3 hd 2) (pop-handler) (return 3) (label 0)
           (exception 3) (prim 4 error-to-string 3) (return 4)) ())"]
      \\ A lambda applied where it is written is a let: no closure is made.
      ["(defun f (X) ((lambda Y (cons Y Y)) X))" []
       "(code f 1 4 () ((prim 3 cons 2 2) (return 3)) ())"]
      \\ A handler that ignores the exception does not load it, which makes it
      \\ quiet.
      ["(defun f (X) (trap-error (hd X) (lambda E 0)))" []
       "(code f 1 4 (0)
          ((push-handler 0) (prim 3 hd 2) (pop-handler) (return 3) (label 0)
           (return (const 0))) ())"]
      \\ trap-error with a handler value, as an operand.
      ["(defun f (X H) (cons (trap-error (hd X) H) 1))" []
       "(code f 2 10 (1)
          ((push-handler 0) (prim 5 hd 2) (pop-handler) (jump 1) (label 0) (exception 6)
           (move 8 3) (move 9 6) (call-value 5 7 1) (label 1)
           (prim 4 cons 5 (const 0)) (return 4)) ())"]
      \\ cond: the true clause ends the chain.
      ["(defun f (X) (cond ((= X 1) a) (true b)))" []
       "(code f 1 4 (1 a b)
          ((prim 3 = 2 (const 0)) (jump-if-false 3 0) (return (const 1))
           (label 0) (return (const 2))) ())"]
      \\ cond with fallthrough to raise-cond.
      ["(defun f (X) (cond ((= X 1) a) ((and (cons? X) (= (hd X) 2)) b)))" []
       "(code f 1 5 (1 a 2 b)
          ((prim 3 = 2 (const 0)) (jump-if-false 3 0) (return (const 1))
           (label 0) (prim 3 cons? 2) (jump-if-false 3 1) (prim 4 hd 2)
           (prim 3 = 4 (const 2)) (jump-if-false 3 1) (return (const 3)) (label 1)
           (prim 3 raise-cond) (return 3)) ())"]
      \\ and/or as a test (jumps), and as values (if A (if B true false) false).
      ["(defun f (X Y) (if (or (= X 1) (and Y X)) (or X Y) (and X Y)))" []
       "(code f 2 5 (1 true false)
          ((prim 4 = 2 (const 0)) (jump-if-false 4 1) (jump 2) (label 1)
           (jump-if-false 3 0) (jump-if-false 2 0) (label 2)
           (jump-if-false 2 5) (jump 6) (label 5) (jump-if-false 3 3) (label 6)
           (const 4 1) (jump 4) (label 3) (const 4 2) (label 4) (return 4)
           (label 0) (jump-if-false 2 7) (jump-if-false 3 7) (const 4 1) (jump 8)
           (label 7) (const 4 2) (label 8) (return 4)) ())"]
      \\ Named calls, sealed and open, in and out of tail position; do.
      ["(defun f (X) (do (foo X) (bar (foo X))))" [[foo | 1]]
       "(code f 1 7 ()
          ((move 6 2) (call-sealed 3 4 foo 1) (move 5 2) (call-sealed 2 3 foo 1)
           (tail-call 0 bar 1)) ())"]
      \\ thaw of a freeze beta-reduces directly without allocating a closure.
      ["(defun f (X) (thaw (freeze (foo X))))" []
       "(code f 1 3 () ((tail-call 0 foo 1)) ())"]
      \\ Not when freeze is a variable: thaw applies what it returns.
      ["(defun f (freeze) (thaw (freeze 1)))" []
       "(code f 1 8 (1) ((move 6 2) (const 7 0) (call-value 4 5 1) (tail-call-value 3 0)) ())"]
      \\ A dynamic call with two arguments is ((X Y) 3): one call when X takes
      \\ both at once, else one argument at a time.
      ["(defun f (X Y) (X Y 3))" []
       "(code f 2 8 (3)
          ((move 5 2) (move 6 3) (const 7 0) (jump-unless-entry 2 2 0) (tail-call-value 4 2)
           (label 0) (move 6 2) (move 7 3) (call-value 4 5 1) (move 6 4) (const 7 0)
           (tail-call-value 5 1)) ())"]
      \\ A first argument to compute goes to a slot that both ways read.
      ["(defun f (X Y) (X (hd Y) 3))" []
       "(code f 2 9 (3)
          ((prim 4 hd 3) (move 6 2) (move 7 4) (const 8 0) (jump-unless-entry 2 2 0)
           (tail-call-value 5 2)
           (label 0) (move 7 2) (move 8 4) (call-value 5 6 1) (move 7 5) (const 8 0)
           (tail-call-value 6 1)) ())"]
      \\ Not a second one, which waits for the first application.
      ["(defun f (X Y) (X 3 (hd Y)))" []
       "(code f 2 9 (3)
          ((move 7 2) (const 8 0) (call-value 5 6 1) (prim 6 hd 3) (tail-call-value 4 1)) ())"]
      \\ A lexically bound head is a dynamic call, even when it names a primitive.
      ["(defun f (hd) (hd 1))" []
       "(code f 1 6 (1) ((move 4 2) (const 5 0) (tail-call-value 3 1)) ())"]
      \\ 8 and 8.0 are distinct constants; equal strings are shared.
      [[defun f [] [cons 8 [cons (+ 7.5 0.5) [cons 8 [cons "s" "s"]]]]] []
       [code f 0 3 [8 (+ 7.5 0.5) "s"]
        [[prim 2 cons [const 2] [const 2]] [prim 2 cons [const 0] 2]
         [prim 2 cons [const 1] 2] [prim 2 cons [const 0] 2] [return 2]] []]]
      \\ A chain with constant heads takes one slot, but not a parameter's.
      ["(defun f (X) (let Y (cons a (cons b X)) (foo (cons c (cons d Y)))))" [[foo | 1]]
       "(code f 1 5 (a b c d)
          ((prim 3 cons (const 1) 2) (prim 3 cons (const 0) 3) (prim 4 cons (const 3) 3)
           (prim 2 cons (const 2) 4) (tail-call-sealed 0 foo 1)) ())"]
      \\ An expression for eval-kl; type is erased.
      ["(type (+ 1 2) number)" []
       "(code eval-kl 0 2 (3) ((return (const 0))) ())"]
      ])

\\ Malformed inputs that must raise (lower-case variables: the Shen reader
\\ rejects some of these shapes).
(define shen-jit.check.malformed
  -> [[defun f [x 1] x]
      [defun f [x x] x]
      [defun f x x]
      [defun hd [x] x]
      [defun do [x y] y]
      [defun f [x] [lambda x y x]]
      [defun f [x] [lambda [x] x]]
      [defun f [x] [let [x] 1 x]]
      [defun f [x] [let x 1]]
      [defun f [x] [defun g [] 1]]
      [defun f [x] [hd x x]]
      [defun f [x] [if x 1]]
      [defun f [x] [cond [x]]]
      [eval-kl 1 2]])

\\ Broken code objects the checker itself must reject.
(define shen-jit.check.broken
  -> ["(code f 0 4 () ((return 3)) ())"
      "(code f 0 6 (1) ((const 2 0) (call 3 2 foo 0) (return 2)) ())"
      "(code f 0 4 (1) ((push-handler 0) (const 2 0) (return 2) (label 0) (exception 2) (return 2)) ())"
      "(code f 0 5 (1) ((push-handler 0) (const 2 0) (const 3 0) (pop-handler) (return 2) (label 0) (exception 4) (return 3)) ())"
      "(code f 0 4 (1) ((const 2 0) (exception 3) (return 2)) ())"
      "(code f 0 4 (1) ((label 0) (const 2 0) (jump 0)) ())"
      "(code f 0 4 (1) ((const 2 0)) ())"
      "(code f 0 4 (1) ((const 2 0) (jump-if-false 2 0) (label 0) (label 0) (return 2)) ())"
      "(code f 0 4 (1) ((const 2 0) (prim 3 cons 2) (return 3)) ())"
      "(code f 0 4 () ((capture 2 0) (return 2)) ())"
      "(code f 0 4 () ((call 2 2 foo 1) (return 2)) ())"
      "(code f 1 4 () ((move 2 2) (return 2)) ())"
      "(code f 1 4 (1) ((const 2 0) (move 3 2) (return 3)) ())"
      "(code f 1 4 () ((tail-call 0 foo 2)) ())"
      "(code f 0 4 () ((tail-call-value 0 0)) ())"
      "(code f 0 4 () ((call-sealed 2 2 hd 1) (return 2)) ())"])

(define shen-jit.check.must-reject
  Code -> (let Before (value shen-jit.check.*failures*)
               Quiet (set shen-jit.check.*quiet* true)
               Checked (shen-jit.check.code broken (shen-jit.check.form Code) 0 top)
               Loud (set shen-jit.check.*quiet* false)
               Rejected (> (value shen-jit.check.*failures*) Before)
            (do (set shen-jit.check.*failures* Before)
                (shen-jit.check.assert Rejected "checker" "accepted broken code" Code))))

(define shen-jit.check.form
  S -> (hd (shen-jit.check.read-all (shen.str->bytes S))) where (string? S)
  X -> X)

(define shen-jit.check.run-units
  -> (do (map (/. U (shen-jit.check.unit U)) (shen-jit.check.units))
         (shen-jit.check.inline-units)
         (shen-jit.check.thaw-units)
         (shen-jit.check.frozen-units)
         (map (/. M (shen-jit.check.must-fail M)) (shen-jit.check.malformed))
         (map (/. C (shen-jit.check.must-reject C)) (shen-jit.check.broken))
         (output "unit cases: ~A, malformed cases: ~A, broken codes: ~A~%"
                 (length (shen-jit.check.units)) (length (shen-jit.check.malformed))
                 (length (shen-jit.check.broken)))))

(define shen-jit.check.thaw-units
  -> (let T [apply [var g]]
          C [const true]
       (map (/. Case (let Body (hd (tl Case))
                         (shen-jit.check.assert (= (hd Case) (stage0.lower.thaws g Body true))
                                                "unit" "wrong tail thaw count" Body)))
            [[2 [if C T T]] [-1 [if T T T]] [1 [do C T]] [-1 [do T C]]
             [-1 [call f [C T]]] [-1 [apply T C]] [-1 [apply [var f] T]]
             [0 [call f [C C]]] [-1 [trap C e T]] [-1 [let g C T]]])))

(define shen-jit.check.frozen-units
  -> (let T [apply [var g]]
          B [call shen.bind! [T [var y] [var b] [var g]]]
       (do (map (/. Case (let Body (hd (tl Case))
                           (shen-jit.check.assert
                            (= (hd Case) (stage0.lower.frozen-uses g Body [0 | false]))
                            "unit" "wrong frozen uses" Body)))
                [[[0 | false] [const B]] [[1 | false] T] [[2 | true] B]
                 [[3 | true] [if [var x] B T]] [[] [var g]] [[] [lambda g T]]
                 [[] [let g T B]] [[] [trap T g B]] [[] [do B [var g]]]])
           (let E [const 7]
                Bind [call shen.bind! [[var a] [var b] [var c] [var g]]]
                Nested [freeze [call shen.bind! [T [var b] [var c] [var h]]]]
             (do (shen-jit.check.assert
                  (not (stage0.lower.inline-thaw? g E Bind))
                  "unit" "binding continuation reaches thaw emission" Bind)
                 (shen-jit.check.assert
                  (and (stage0.lower.inline-thaw? g E Nested)
                       (= [freeze [call shen.bind! [E [var b] [var c] [var h]]]]
                          (stage0.lower.frozen-in g E Nested)))
                  "unit" "ordinary nested thaw needs only substitution" Nested)))
           (shen-jit.check.assert
            (= [word float stage0.lower.bits slot]
               (stage0.lower.param-kinds [w f b x]
                [do [let w [type w fixnum] [type w float]]
                    [f1 [type f word.t] [type f float] [type b word.t]
                        [lambda type [type b float]] [lambda x [type x fixnum]]]] true))
            "unit" "wrong parameter kinds" []))))

(define shen-jit.check.unit
  [Form Sealed Expected]
  -> (let Arities (map (/. P (put (hd P) shen-jit.check.arity (tl P))) Sealed)
          Got (stage0.lower.toplevel (shen-jit.check.form Form) (map (function hd) Sealed))
          Code (if (= (hd Got) defun) (shen-jit.check.without-inline (hd (tl (tl Got)))) Got)
       (do (shen-jit.check.assert (shen-jit.check.same? Code (shen-jit.check.form Expected))
                                    "unit" "unexpected lowering" [Form Got])
           (shen-jit.check.lowered Got)
           (shen-jit.check.normalized (shen-jit.check.form Form))
           (map (/. P (put (hd P) shen-jit.check.arity -1)) Sealed))))

\\ Inlining: a call to a sealed g with an inline body becomes the body. The
\\ argument goes to a fresh variable, then to g's parameter, both sharing its
\\ slot, as any let of one variable to another does. At stage 0 recursive
\\ bodies and bodies containing float literals are never inlined.
(define shen-jit.check.inline-units
  -> (do (shen-jit.host.index-defuns
           [[defun g [y] [g y]] [defun g [y] [cons y y]] [defun g [y] [cons y 2]]
            [defun k [x h] [h x]] [defun p [h] [cons h h]] [defun r [x] [r x]]])
         (shen-jit.check.assert (and (stage0.sealed? r) (empty? (stage0.inline-body r))
                                     (not (stage0.sealed? f)))
                                "unit" "sealed without an inline body" r)
         \\ The first eligible definition of g wins.
         (shen-jit.check.unit ["(defun f (X) (g (hd X)))" [[g | 1]]
                                 "(code f 1 5 () ((prim 3 hd 2) (prim 4 cons 3 3) (return 4)) ())"])
         \\ A lambda argument the body only applies is applied where it is written: no closure.
         (shen-jit.check.unit ["(defun f (X) (k (hd X) (lambda Y (cons Y X))))" [[k | 2]]
                                 "(code f 1 5 () ((prim 3 hd 2) (prim 4 cons 3 2) (return 4)) ())"])
         \\ So is one bound by a let whose body has variables of the parameters' names, which the
         \\ arguments may use: here they swap.
         (shen-jit.check.unit ["(defun f (X K) (let G (lambda X (+ X K)) (if (= X 0) K (G X))))" []
                                 "(code f 2 5 (0) ((prim 4 = 2 (const 0)) (jump-if-false 4 0) (return 3)
                                    (label 0) (prim 4 + 2 3) (return 4)) ())"])
         (shen-jit.check.unit ["(defun f (X Y) (let G (lambda X (lambda Y (cons X Y))) (G Y X)))" []
                                 "(code f 2 5 () ((prim 4 cons 3 2) (return 4)) ())"])
         \\ One the body uses as a value stays a closure.
         (shen-jit.check.unit ["(defun f (X) (p (lambda Y (cons Y X))))" [[p | 1]]
                                 "(code f 1 5 () ((closure 3 0 2) (prim 4 cons 3 3) (return 4))
                                    ((code lambda 1 5 () ((capture 4 0) (prim 3 cons 2 4) (return 3)) ())))"])
         (shen-jit.check.unit ["(defun f (X) (let Y X (let Z Y (cons Z Y))))" []
                                 "(code f 1 4 () ((prim 3 cons 2 2) (return 3)) ())"])
         (shen-jit.check.deref-units)
         (shen-jit.host.index-defuns [])
         (shen-jit.check.assert (and (not (stage0.sealed? g)) (empty? (stage0.inline-body g)))
                                "unit" "fresh index" g)
         \\ Two more leaves fit the 48-leaf limit, three do not.
         (let A [cons x x] B [cons A A] C [cons B B] D [cons C C]
           (shen-jit.check.assert (and (stage0.lower.small? [hd D])
                                       (not (stage0.lower.small? [cons x D])))
                                  "unit" "inline size limit" D))
         \\ A call named var still has arguments. Data in a constant is opaque.
         (let Names (stage0.lower.binders
                       [let x [lambda y [var y]]
                         [trap [const [lambda hidden x]] e [call var [[lambda z [var x]]]]]])
           (shen-jit.check.assert (and (element? x Names) (element? y Names) (element? e Names)
                                       (element? z Names) (not (element? hidden Names)))
                                  "unit" "bound names" Names))
         (shen-jit.check.assert (= [[] [[y] [lambda z y]] [] [[y] [cons y 2]]]
                                     [(stage0.lower.inline-form g [y] [g y] true)
                                      (stage0.lower.inline-form g [y] [lambda z y] true)
                                      (stage0.lower.inline-form g [y] [cons y 1.5] true)
                                      (stage0.lower.inline-form g [y] [cons y 2] true)])
                                  "unit" "inline bodies" g)))

\\ shen.lazyderef of an atom or a cons is that value, as neither is a Prolog variable,
\\ once shen.lazyderef is sealed: its stub here calls itself, so it has no inline body.
\\ Not of a variable, nor when the bindings may have effects or cons is bound.
(define shen-jit.check.deref-units
  -> (do (shen-jit.host.index-defuns [[defun shen.lazyderef [x b] [shen.lazyderef x b]]])
         (shen-jit.check.unit ["(defun f (B) (shen.lazyderef 5 B))" [[shen.lazyderef | 2]]
                                 "(code f 1 3 (5) ((return (const 0))) ())"])
         (shen-jit.check.unit ["(defun f (X B) (shen.lazyderef (cons X 1) B))" [[shen.lazyderef | 2]]
                                 "(code f 2 5 (1) ((prim 4 cons 2 (const 0)) (return 4)) ())"])
         (shen-jit.check.unit ["(defun f (X B) (shen.lazyderef X B))" [[shen.lazyderef | 2]]
                                 "(code f 2 4 () ((tail-call-sealed 0 shen.lazyderef 2)) ())"])
         (shen-jit.check.unit ["(defun f (B) (shen.lazyderef 5 (foo B)))" [[shen.lazyderef | 2]]
                                 "(code f 1 8 (5) ((const 4 0) (move 7 2) (call 3 5 foo 1) (move 2 4)
                                    (tail-call-sealed 0 shen.lazyderef 2)) ())"])
         (shen-jit.check.unit ["(defun f (cons B) (shen.lazyderef (cons 1 2) B))" [[shen.lazyderef | 2]]
                                 "(code f 2 8 (1 2) ((move 5 2) (const 6 0) (const 7 1) (jump-unless-entry 2 2 0)
                                    (call-value 2 4 2) (jump 1) (label 0) (move 6 2) (const 7 0) (call-value 4 5 1)
                                    (move 6 4) (const 7 1) (call-value 2 5 1) (label 1)
                                    (tail-call-sealed 0 shen.lazyderef 2)) ())"])))

\\ A defun's code ends with its inline body; the units compare the rest.
(define shen-jit.check.without-inline
  [code N A F K I Codes | _] -> [code N A F K I Codes])

(define shen-jit.check.must-fail
  Form -> (trap-error (do (stage0.lower.toplevel (shen-jit.check.form Form) [])
                          (shen-jit.check.fail "malformed" "no error for" Form))
                      (/. E (output "  rejected: ~A~%" (error-to-string E)))))

(define shen-jit.check.lowered
  [defun F Code] -> (shen-jit.check.code F Code 0 top)
  Code -> (shen-jit.check.code toplevel Code 0 top))

\\ ---------------------------------------------------------------------------
\\ Main

(define shen-jit.check.main
  [_ In Out | _] -> (shen-jit.check.all In Out)
  _ -> (shen-jit.check.all ".deps/kernel/klambda/" "build/stage0/"))

(define shen-jit.check.all
  In Out
  -> (let Read (map (/. F [(hd F) | (shen-jit.check.defuns (shen-jit.host.read-kl (hd (tl F))))])
                      (shen-jit.host.kernel-inputs In))
          Inputs (shen-jit.host.select-overrides Read)
          Defuns (mapcan (/. I (tl I)) Inputs)
          Arities (map (/. D (put (hd (tl D)) shen-jit.check.arity (length (hd (tl (tl D))))))
                       Defuns)
          Sealed (shen-jit.host.index-defuns Defuns)
          Compared (map (/. I (shen-jit.check.compare-file I Out Sealed)) Inputs)
          Units (shen-jit.host.index-defuns [])
       (do (shen-jit.check.run-units)
           (output "~A failures~%" (value shen-jit.check.*failures*)))))

(define shen-jit.check.compare-file
  [File | Defuns] Out Sealed
  -> (let Expected (map (/. D (stage0.lower.defun D Sealed)) Defuns)
          Read (shen-jit.check.read-sbc (cn Out (cn File ".sbc")))
       (do (shen-jit.check.assert (shen-jit.check.same? Read Expected) File
                                    "sbc file differs from the lowering" File)
           (map (/. D (shen-jit.check.lowered D)) Read)
           (map (/. D (shen-jit.check.normalized D)) Defuns)
           (output "~A: ~A defuns checked~%" File (length Read)))))

(shen-jit.check.main (value *argv*))
