(shen.x.namespace shen0.lower
  (use shen0.inline => inline)
  (import shen0.allocate allocate discard-slots)
  (import shen0 function-site inherit-site trap-site code.message code.message-> code.failures compute unwrap-op call-info code.layout assumptions put? put-type bits field-width fits? certified? edges emit integers kernel-args
                argument-slots physical position push-slots scalar? signed? slot-count
                code.targets code.targets-> code.literals code.literals-> code.layout->
                code.writable code.writable->
                code.verifier code.loop-depth code.loop-depth-> code.cursor-depth
                code.cursor-depth-> code.invariants code.invariants->
                code.fast code.fast-> code.leaves code.leaves->)
  (use shen-jit)
  (externals (external shen0.instructions))
  (externals [target-first dispatch ref u8 address array-view atomic back branch bytes bulk clone done first fixed fn-i32
              i32 i64 install into-capacity linux local machine main mixed none
              put-byte save-word seq shadow size sys sys.boot
              sys.restorer sys.sample sys.worker usize widen])
  (export emit-exports emit-program function-address location lower-functions patch-targets prepare-image
          target-hole)

\\ Programs and functions

\\ A library has C entry points instead of process startup. Protect the
\\ exported bodies from both inlining and the private register ABI.
(define emit-exports
  C Ds Layout Exports ->
    (let _ (prepare-image C Layout Ds)
         Entries (map (/. E (export-entry C E)) Exports)
         Starts (restorer C (lower-functions C Ds (map (function hd) Exports)))
         _ (patch-targets C (code.targets C) Starts)
      [Entries Starts]))

(define export-entry
  C [F N Name] ->
    (let At (position C)
         _ (emit C [c-entry N])
         _ (target-hole C call F)
         _ (emit C [c-return N])
      [Name At]))

(define emit-program
  C [return i32 N] _ -> (do (emit C [status N]) (emit C exit) [])
  C [Kind Ds [File Mem Slots]] Protected ->
    (let _ (prepare-image C [File Mem Slots] Ds)
         _ (emit-startup C Slots)
         _ (emit C (if (= Kind linux) initial-stack argc))
         _ (target-hole C call (if (= Kind linux) sys.boot main))
         _ (emit C argument)
         _ (emit C exit)
         Starts (restorer C (lower-functions C Ds Protected))
         _ (patch-targets C (code.targets C) Starts)
      Starts))

\\ Collect summaries before rewriting any body, for both ELF and Mach-O.
(define prepare-image
  C Layout Definitions ->
    (do (code.layout-> C Layout)
        (code.leaves-> C (inline.summaries Definitions))))

(define lower-functions
  C Ds Protected ->
    (let Slots (nth 3 (code.layout C))
         Bodies (inline.expand Ds Slots Protected (code.leaves C))
         Info (call-info Bodies Slots)
         Roots (append Protected (hd Info))
         Counts (shen.dict 256)
         _ (map (/. Row (map (/. F (shen.dict-> Counts F (+ 1 (calls Counts F))))
                             (tl Row))) (nth 2 Info))
         _ (code.fast-> C (mapcan (/. D (private-entry C D Roots)) Bodies))
         Starts (emit-functions C Bodies Counts)
      (let All (append Starts (entries C (code.targets C) []))
        (do (trap-stubs C (code.failures C)) All))))

(define trap-stubs
  _ [] -> skip
  C [[At Text] | Rest] ->
    (do (emit C [patch jump At (position C)])
        (literal-bytes C Text)
        (emit C [write 2 halt])
        (emit C halt)
        (trap-stubs C Rest)))

\\ Intern C entries separately from ordinary bodies.
\\ A known function has one stable C entry even when its address
\\ occurs in multiple expressions. Its private entry stays unchanged.
(define entries
  _ [] Seen -> (reverse Seen)
  C [[pointer [c-entry F N] _] | Rest] Seen ->
    (let Key [c-entry F N]
      (if (cons? (assoc Key Seen))
          (entries C Rest Seen)
          (let At (position C)
               _ (emit C [c-entry N])
               _ (target-hole C call F)
               _ (emit C [c-return N])
            (entries C Rest [[Key At] | Seen]))))
  C [_ | Rest] Seen -> (entries C Rest Seen))

\\ Direct word calls can pass four extra arguments in registers.
\\ Only leaves that keep those registers intact can omit the frame.
(define all-items?
  _ [] -> true
  Pred [X | Rest] -> (and (Pred X) (all-items? Pred Rest)))

(define private-entry
  C [F Params Body] Roots ->
    (let N (length Params)
      (if (and (>= N 2) (<= N 5) (not (element? F Roots))
               (not (element? [] Params))
               (all-items? (/. X (and (> (occurrences X Body) 0)
                                  (= (occurrences X Body) (occurrences [local usize X] Body)))) Params))
          (let Leaf (and (<= N 4) (word-body? C F false Body true))
            (if (or Leaf (> (loop-calls C Body) (occurrences F (edges [] Body))))
                [[F (incoming (- N 1)) Leaf]] []))
          (if (and (>= N 2) (<= N 26) (not (element? F Roots)) (nth 3 (emit C registers)))
              [[F [] false]]
              []))))

\\ A private stack call can pop its slots with the ARM64 frame
\\ restore, whose field holds 31 slots, up to five of them saved
\\ registers. A register call has no stacked arguments.
(define registers?
  [_ [_ | _] _] -> true
  _ -> false)

(define stack-call?
  [_ [] false] -> true
  _ -> false)

(define incoming
  1 -> [[1 6]]
  2 -> [[1 6] [2 8]]
  3 -> [[1 6] [2 8] [3 2]]
  \\ The left operand register is loaded last and consumed on entry.
  4 -> [[1 1] [2 6] [3 8] [4 2]])

\\ The overflow tests of a product and of narrow types use a register
\\ that can hold an argument, as division does. No operation writes the
\\ loop register, so a function of one argument can use them all.
(define word-op?
  _ _ true -> true
  T Op _ -> (or (element? Op [eq lt le gt ge add sub mul band bor bxor shl shr sar rotr rotl])
                (and (element? Op [checked-add checked-sub]) (>= (bits T) 32))))

(define word-body?
  _ _ _ [local _ _] _ -> true
  _ _ _ [literal _] _ -> true
  _ _ _ [wide _ _] _ -> true
  \\ ARM64 names the high product's destination. On x86-64 mul
  \\ overwrites rdx, which may still hold a private argument.
  C F One [binary T Op A B] _ ->
    (and (or (word-op? T Op One) (and (= Op mul-high) (nth 3 (emit C registers))))
         (word-body? C F One A false) (word-body? C F One B false))
  C F One [branch T A B] Tail ->
    (and (word-body? C F One T false) (word-body? C F One A Tail) (word-body? C F One B Tail))
  C F One [bind _ _ A B] Tail -> (and (word-body? C F One A false) (word-body? C F One B Tail))
  C F One [seq A B] Tail -> (and (word-body? C F One A false) (word-body? C F One B Tail))
  C F One [read-field _ A] _ -> (word-body? C F One A false)
  C F One [write-field _ A B] _ -> (and (word-body? C F One A false) (word-body? C F One B false))
  C F One [sys sys.word [machine sys.word A]] _ -> (word-body? C F One A false)
  C F One [call F Args] true -> (all-items? (/. A (word-body? C F One (nth 2 A) false)) Args)
  C F One [call G Args] _ -> (word-body? C F One (inline.replacement (assoc G (code.leaves C)) Args) false)
    where (not (= F G))
  _ _ _ _ _ -> false)

\\ Count static call sites after expansion. Keep the register
\\ restores local for frequently called functions.
(define calls
  Counts F -> (let Hit (shen-jit.dict-find Counts F) (if (cons? Hit) (tl Hit) 0)))

(define emit-functions
  _ [] _ -> []
  C [[F Params Body] | Rest] Counts ->
    (let Start (position C)
         _ (trap-error
             (let _ (if (= F sys.sample) (emit C signal-frame) skip)
                  E (verified-body C F Params Body)
                  Entry (assoc F (code.fast C))
                  Leaf (if (= Entry []) (unframed? C F Params E) (nth 3 Entry))
                  _ (emit C (if Leaf loop-enter enter))
                  _ (loop-entry C F Params (if (or Leaf (registers? Entry)) [] E))
                  _ (if Leaf (code.loop-depth-> C (length Params)) skip)
               (allocate C Start (< (calls Counts F) 10) (length Params) (if (= Entry []) [] (nth 2 Entry))
                         (cases Leaf leaf-return
                                (stack-call? Entry) [leave (length Params)]
                                true leave)
                         (/. G (do (code.message-> G (function-site F)) (lower G E Params [F 0] [])))))
             (/. E (error "emitting ~S at byte ~A: ~A" F (position C) (error-to-string E))))
      [[F Start] | (emit-functions C Rest Counts)]))

\\ The loop register holds a unary argument across either a small
\\ scalar expression or the same bodies accepted for private leaves.
(define unframed?
  C F [X] E -> (and (not (= X [])) (or (<= (inline.leaf-size E) 5) (word-body? C F true E true)))
  _ _ _ _ -> false)

\\ In proof mode an inconclusive store-range query selects the byte loop.
(define verified-body
  C F Params Body ->
    (let Wide (widen-loop F Params Body)
      (if (or (shen-jit.same? Wide Body) (= (code.verifier C) []) (certified? C widen [] []))
          Wide
          Body)))

(define emit-startup
  _ [] -> []
  C [[_ _ fn-i32 At F] | Rest] -> (do (install-pointer C At F) (emit-startup C Rest))
  C [_ | Rest] -> (emit-startup C Rest))

\\ The signal restorer starts at the kernel frame. It has no prologue.
(define restorer
  C Starts ->
    (let At (position C)
         _ (emit C [kernel 139 15])
      [[sys.restorer At] | Starts])
    where (cons? (assoc sys.sample Starts))
  _ Starts -> Starts)

\\ write-bytes returns 0 on completion, 1 on error or no progress.
\\ Retry EINTR and advance both the address and remaining count on short writes.
(define emit-output
  C _ "" -> (emit C [literal 0])
  C Fd S ->
    (let _ (literal-bytes C S)
         Retry (position C)
         _ (emit C [write Fd])
         _ (jump-back C interrupted Retry)
         Failed (emit C [hole failed])
         _ (emit C advance)
         _ (jump-back C remaining Retry)
         _ (emit C [literal 0])
         Done (emit C [hole jump])
         _ (emit C [patch failed Failed (position C)])
         _ (emit C [literal 1])
      (emit C [patch jump Done (position C)])))

(define target-hole
  C Kind F -> (let At (emit C [hole Kind])
                (code.targets-> C [[Kind F At] | (code.targets C)])))

(define patch-targets
  _ [] _ -> []
  C [[Kind F At] | Rest] Starts ->
    (do (emit C [patch Kind At (function-address F Starts)])
        (patch-targets C Rest Starts)))

(define function-address
  F [[F At] | _] -> At
  F [_ | Rest] -> (function-address F Rest))

\\ Expressions

\\ Stack lists locals from the top, including unnamed operand slots.
\\ Tail is [F Loop] in tail position, discard for an unread result, [] otherwise.
\\ Path records facts for this arm.
\\ Each clause leaves the result in registers and restores the stack.
(define lower
  C E Stack Tail Path ->
    (let Site (trap-site E)
      (if (= Site []) (lower-expr C E Stack Tail Path)
          (let Old (code.message C)
               _ (code.message-> C Site)
               _ (lower-expr C E Stack Tail Path)
            (code.message-> C Old)))))

(define lower-expr
  _ [Kind | _] _ discard _ -> skip where (element? Kind [literal wide local])
  \\ In a leaf loop a discarded, proved byte store needs neither
  \\ the descriptor result nor a saved length. Keep the index live.
  C [put-byte [local pair X] I V] Stack discard Path ->
    (write-local C X I V Stack Path)
    where (and (not (= (code.loop-depth C) 0)) (proven? [local pair X] I Path))
  C [sys sys.save [save-word A X]] Stack discard Path -> (lower-atomic C sys.save A X Stack Path)
  \\ A fused word store leaves no result, so only these can use one.
  C [write-field [At usize] [local usize X] Value] Stack discard Path ->
    (do (lower C Value Stack [] Path)
        (emit C [write-field At 8 (cursor C Stack X)]))
    where (not (= [] (cursor C Stack X)))
  C [write-field [At E] Base Value] Stack discard Path ->
    (do (store-operands C Base Value Stack Path) (emit C [write-field At (field-width E)]))

  C [dispatch Index Last Rows Body] Stack Tail Path ->
    (lower-table C Index Last Rows Body Stack Tail Path)
  C [literal N] _ _ _ -> (emit C [literal N])
  C [wide Hi Lo] _ _ _ -> (emit C [wide Hi Lo])
  C [local T X] Stack _ _ -> (loop-slot C slot T Stack (local-slot X Stack))
  C [bind X T Value Body] Stack Tail Path -> (lower-binding C X T Value Body Stack Tail Path)
  C [seq A B] Stack Tail Path ->
    (do (lower C A Stack discard Path) (lower C B Stack Tail Path))
  C [branch Test Yes No] Stack Tail Path -> (lower-branch C Test Yes No Stack Tail Path)
  C [call F Args] Stack Tail Path -> (lower-call C F Args Stack Tail Path)
  C [binary T Op A B] Stack _ Path -> (lower-binary C T Op A B Stack Path)

  C [convert T U A] Stack _ Path ->
    (do (lower C A Stack [] Path)
        (emit C [convert T U]))
  C [pair A B] Stack _ Path ->
    (do (lower C A Stack [] Path)
        (emit C save)
        (lower C B [[] | Stack] [] Path)
        (emit C pop)
        (emit C join))
  C [first E] Stack _ Path -> (lower C E Stack [] Path)
  C [second E] Stack _ Path -> (do (lower C E Stack [] Path) (emit C second))
  C [variant Tag T E] Stack _ Path ->
    (do (lower C E Stack [] Path) (emit C [variant Tag T]))
  C [tag E] Stack _ Path -> (do (lower C E Stack [] Path) (emit C tag))

  C [scratch X Size E] Stack Tail Path -> (lower-scratch C X Size E Stack Tail Path)
  C [array-view At N] _ _ _ -> (do (location C At) (emit C [count N]) (emit C view))
  C [bytes S] _ _ _ -> (do (literal-bytes C S) (emit C view))
  C [size B] Stack _ Path -> (lower-size C B Stack Path)
  C [Op B I] Stack _ Path ->
    (lower-load C Op B I Stack Path) where (element? Op [at at-i32 at-usize])
  C [Op B I V] Stack _ Path ->
    (lower-store C (put-type Op) B I V Stack Path) where (put? Op)
  C [load-le K B I] Stack _ Path ->
    (do (lower C B Stack [] Path) (emit C save-pair)
        (lower C I [[] | Stack] [] Path)
        (emit C [load-le K]))
  C [store-le K B I W] Stack _ Path -> (store-little-endian C K B I W Stack Path)
  C [read-field [At usize] [local usize X]] Stack _ Path ->
    (emit C [read-field At 8 (cursor C Stack X)]) where (not (= [] (cursor C Stack X)))
  C [read-field [At E] Base] Stack _ Path ->
    (do (lower C Base Stack [] Path) (emit C [read-field At (field-width E)]))
  C [write-field [At E] Base Value] Stack _ Path ->
    (do (operands C Base Value Stack Path) (emit C [write-field At (field-width E)]))
  C [field-index Base N I E] Stack _ Path ->
    (do (operands C Base I Stack Path)
        (emit C [check-array N])
        (emit C [field-index (field-width E)]))
  C [fetch At N I] Stack _ Path ->
    (do (array-index C N I Stack Path)
        (location C At)
        (emit C fetch-indexed))
  C [store At N I Value] Stack _ Path ->
    (do (array-index C N I Stack Path)
        (emit C save)
        (lower C Value [[] | Stack] [] Path)
        (location C At)
        (emit C store-indexed))
  C [fetch At] _ _ _ -> (do (location C At) (emit C fetch))
  C [store At Value] Stack _ Path ->
    (do (lower C Value Stack [] Path) (location C At) (emit C store))
  C [fetch usize At] _ _ _ -> (do (location C At) (emit C fetch-usize))
  C [store usize At Value] Stack _ Path ->
    (do (lower C Value Stack [] Path) (location C At) (emit C store-pointer))

  C [address F N] _ _ _ -> (target-hole C pointer [c-entry F N])
  C [address F] _ _ _ -> (target-hole C pointer F)
  C [install At F] _ _ _ -> (do (install-pointer C At F) (emit C [literal 0]))
  C [indirect At Arg] Stack _ Path ->
    (do (lower C Arg Stack [] Path)
        (emit C argument)
        (location C At)
        (emit C indirect))

  C [sys _ E] Stack Tail Path -> (lower C E Stack Tail Path)
  C [write Fd S] _ _ _ -> (emit-output C Fd S)
  C [literal-byte S I] Stack _ Path ->
    (do (lower C I Stack [] Path)
        (literal-address C S)
        (emit C [indexed at]))
  C [machine Op A] Stack _ Path -> (do (lower C A Stack [] Path) (emit C Op))
  C [bulk target-first [[usize Target] [usize First] | Rest]] Stack _ Path ->
    (do (lower C Target Stack [] Path)
        (emit C [kernel-arg 6 direct])
        (direct-args C Rest 1 Stack Path)
        (lower C First Stack [] Path)
        (emit C [kernel-arg 0 direct])
        (emit C sys.ccall))
    where (and (plain-word? First) (all-items? (/. A (direct-arg? C (nth 2 A))) Rest))
  C [bulk target-first Args] Stack _ Path ->
    (do (stage C Args Stack Path)
        (emit C save)
        (kernel-args C 6)
        (emit C [kernel-arg 6])
        (emit C sys.ccall))
  \\ Plain words go straight to their argument registers.
  C [bulk Op [[usize First] | Rest]] Stack _ Path ->
    (do (direct-args C Rest 1 Stack Path)
        (lower C First Stack [] Path)
        (emit C [kernel-arg 0 direct])
        (emit C Op))
    where (and (plain-word? First)
               (all-items? (/. A (and (= (hd A) usize) (direct-arg? C (nth 2 A)))) Rest))
  C [bulk Op Args] Stack _ Path -> (lower-service C Op Args Stack Path)
  C [kernel Arm X86 Args] Stack _ Path ->
    (lower-service C [kernel Arm X86] Args Stack Path)
  C [clone Args] Stack _ Path ->
    (do (stage C Args Stack Path)
        \\ Linux exchanges the child-tid and TLS arguments on ARM64
        \\ and x86-64. Both name the same control block when TLS is set.
        (emit C child-control)
        (kernel-args C 2)
        (emit C [kernel 220 56])
        (child-entry C))
  C [atomic Op A X] Stack _ Path -> (lower-atomic C Op A X Stack Path)
  C [save-word A X] Stack _ Path ->
    (do (lower-atomic C sys.save A X Stack Path) (emit C [literal 0])))

\\ Only a self transfer reuses the frame. For an ordinary call, stage
\\ arguments left to right. The private entry determines who pops the slots.
(define lower-call
  C F Args Stack [F Loop] Path ->
    (let Depth (length Stack)
         _ (transfer C Args Stack Path (- Depth 1))
         _ (emit C [v-drop (- Depth (argument-slots Args))])
      (jump-back C jump Loop))
  C F Args Stack Tail Path ->
    (let Body (inline.replacement (assoc F (code.leaves C)) Args)
      (if (= Body [])
          (let Entry (assoc F (code.fast C))
            (cases (stack-call? Entry)
                     (do (stage C Args Stack Path)
                         (target-hole C call F))
                   (registers? Entry)
                     (do (pass-words C Args Stack Path (nth 2 Entry))
                         (emit C wide-argument)
                         (target-hole C call F))
                   true
                     (let T (stage C Args Stack Path)
                          _ (if (= T []) skip (emit C (if (= (bits T) 64) wide-argument argument)))
                          _ (target-hole C call F)
                       (discard-slots C (- (argument-slots Args) 1)))))
          (lower C Body Stack (if (= Tail discard) discard []) Path))))

\\ The signed offsets are relative to the first entry. Patch every
\\ key of a clause to one body, and all holes to the default.
(define lower-table
  C [binary T sub A B] Last Rows Body Stack Tail Path ->
    (let _ (lower-binary C T sub A B Stack Path)
         Kind [jt-range T Last]
         Miss (emit C [hole Kind])
         Slots (table-slots C 0 Last)
      (table-arms C Rows Body Stack Tail Path Slots Kind Miss)))

(define table-slots
  C I Last ->
    (let Kind [jt-entry I]
         At (emit C [hole Kind])
      [[Kind At] | (if (= I Last) [] (table-slots C (+ I 1) Last))]))

(define table-label
  C [Kind At] -> (emit C [patch Kind At (position C)]))

(define table-arms
  C [Gaps] Default Stack Tail Path Slots Kind Miss ->
    (do (emit C [patch Kind Miss (position C)])
        (map (/. K (table-label C (nth (+ 1 K) Slots))) Gaps)
        (lower C Default Stack Tail Path))
  C [Keys | More] [branch Test Yes No] Stack Tail Path Slots Kind Miss ->
    (let _ (map (/. K (table-label C (nth (+ 1 K) Slots))) Keys)
         _ (lower C Yes Stack Tail (assumptions Test true Path))
         End (emit C [hole jump])
         _ (table-arms C More No Stack Tail (assumptions Test false Path) Slots Kind Miss)
      (emit C [patch jump End (position C)])))

(define lower-branch
  \\ A dominating literal bound implies every smaller unsigned test.
  C [binary usize lt [wide 0 I] [size [local pair X]]] Yes No Stack Tail Path ->
    (lower C Yes Stack Tail [[true [binary usize lt [wide 0 I] [size [local pair X]]]] | Path])
    where (dominates? [size [local pair X]] [wide 0 I] Path)
  C [into-capacity Test] Yes _ Stack Tail Path ->
    (lower C Yes Stack Tail (assumptions Test true Path))
  \\ A discarded constant or local needs no code. Jump past the other
  \\ arm, negating the test when the constant comes first.
  C P A Z Stack discard Path ->
    (let Done (edges-to C P Stack Path false)
      (do (lower C A Stack discard (assumptions P true Path)) (resolve-edges C Done)))
    where (element? (hd Z) [literal wide local])
  C P Z A Stack discard Path ->
    (lower-branch C [binary boolean eq P [literal 0]] A Z Stack discard Path)
    where (element? (hd Z) [literal wide local])
  C Test Yes No Stack Tail Path ->
    (lower-arms C Test Yes No Stack Tail Path (branch-layout C Tail Yes No)))

(define lower-arms
  C Test Yes No Stack Tail Path [First Exit] ->
    (let Else (edges-to C Test Stack Path (not First))
         _ (lower C (if First Yes No) Stack Tail (assumptions Test First Path))
         End (if (= Exit back) [] (emit C [hole jump]))
         _ (resolve-edges C Else)
         _ (lower C (if First No Yes) Stack Tail (assumptions Test (not First) Path))
      (if (= End [])
          skip
          (emit C [patch jump End (position C)]))))

\\ Return the jumps for one truth value. The other falls through.
\\ A short circuit either joins those jumps or skips just the RHS.
(define edges-to
  C [local boolean X] Stack Path Truth ->
    (test-edge C [binary boolean eq [local boolean X] [literal 0]] Stack Path (not Truth))
  \\ An unsigned word is positive exactly when it is nonzero.
  C [binary usize gt A [wide 0 0]] Stack Path Truth ->
    (edges-to C [binary usize eq A [wide 0 0]] Stack Path (not Truth))
  C [seq A B] Stack Path Truth ->
    (do (lower C A Stack discard Path) (edges-to C B Stack Path Truth))
  \\ Expose a leaf comparison before choosing the branch, while the
  \\ caller still knows whether to jump on true or false.
  C [call F Args] Stack Path Truth ->
    (let Body (inline.replacement (assoc F (code.leaves C)) Args)
      (if (= Body [])
          (test-edge C [call F Args] Stack Path Truth)
          (edges-to C Body Stack Path Truth)))
  C [binary boolean eq [literal 0] X] Stack Path Truth ->
    (edges-to C X Stack Path (not Truth))
  C [binary boolean eq X [literal 0]] Stack Path Truth ->
    (edges-to C X Stack Path (not Truth))
  \\ Expanding a whole body binds its arguments. Look for a comparison
  \\ behind a binding that lower-binding would only give another name.
  C [bind X T [local T Y] Body] Stack Path Truth ->
    (edges-to C Body (alias-slot X (local-slot Y Stack) Stack)
              [[shadow X T [local T Y]] | Path] Truth)
    where (= (occurrences X Stack) 0)
  C [branch P Q [literal 0]] Stack Path Truth ->
    (short-edges C P Q Stack Path Truth false)
  C [branch P [literal 1] Q] Stack Path Truth ->
    (short-edges C P Q Stack Path Truth true)
  C Test Stack Path Truth -> (test-edge C Test Stack Path Truth))

(define test-edge
  C Test Stack Path Truth ->
    (let Kind (condition C Test Stack Path)
         Jump (cases (= Truth false) Kind
                     (= Kind zero) nonzero
                     true [taken (nth 2 Kind) (nth 3 Kind)])
      [[Jump (emit C [hole Kind])]]))

(define short-edges
  C P Q Stack Path Truth Stop ->
    (let Left (edges-to C P Stack Path Stop)
         Right (edges-to C Q Stack (assumptions P (not Stop) Path) Truth)
      (if (= Truth Stop)
          (append Left Right)
          (do (resolve-edges C Left) Right))))

(define resolve-edges
  C Jumps -> (map (/. J (table-label C J)) Jumps))

\\ Read an immutable base directly into the left operand register
\\ after computing the value. Special loop cursors have their own homes.
(define cursor
  C Stack X ->
    (let D (- (length Stack) (local-slot X Stack))
      (cases (= D (code.loop-depth C)) loop-get
             (= D (code.cursor-depth C)) cursor-get
             true [])))

(define store-operands
  C [local T X] V Stack Path ->
    (let I (local-slot X Stack)
         D (- (length Stack) I)
         R (cached-argument C Stack I)
      (do (lower C V Stack [] Path)
          (emit C (cases (= D (code.loop-depth C)) loop-left
                         (= D (code.cursor-depth C)) cursor-left
                         (= R []) (read-slot Stack I [left-slot])
                         true [cached-left R]))))
  C A V Stack Path -> (operands C A V Stack Path))

(define lower-binding
  \\ Check a literal table against its known byte length. Only the
  \\ dominated read can use the index and literal address directly.
  C X pair [bytes S]
    [branch [binary usize lt [local usize I] [size [local pair X]]]
            [convert u8 usize [at [local pair X] [local usize I]]] [wide 0 0]]
    Stack Tail Path ->
      (lower-branch C [binary usize lt [local usize I] [wide 0 (shen-jit.bytes-length S)]]
                    [literal-byte S [local usize I]] [wide 0 0] Stack Tail Path)
  C X T [local T Y] Body Stack Tail Path ->
    (lower C Body (alias-slot X (local-slot Y Stack) Stack)
             Tail [[shadow X T [local T Y]] | Path])
    where (= (occurrences X Stack) 0)
  C X T Value Body Stack Tail Path ->
    (do (lower C Value Stack [] Path)
        (emit C [v-def (+ 1 (length Stack))])
        (lower C Body [X | Stack] Tail [[shadow X T Value] | Path])
        (emit C v-end))
    where (not (element? T [pair tagged]))
  C X T Value Body Stack Tail Path ->
    (do (lower C Value Stack [] Path)
        (save-argument C T)
        (lower C Body (push-slots T X Stack) Tail [[shadow X T Value] | Path])
        (discard-slots C (slot-count T))))

(define fold-operand
  E -> (inherit-site E (fold-binary E)) where (= (hd E) binary)
  X -> X)

(define fold-binary
  [binary T Op A B] -> (fold-integers T Op (fold-operand A) (fold-operand B)))

(define fold-integers
  T Op A B -> (compute T Op A B)
    where (and (element? (hd A) [literal wide]) (element? (hd B) [literal wide]))
  \\ Polyadic wrapping sums associate to the right. Collect literal
  \\ offsets on the right without changing the order of dynamic terms.
  usize add [wide H L] [binary usize add X [wide I J]] ->
    [binary usize add X (compute usize add [wide H L] [wide I J])]
  usize add [wide H L] B -> [binary usize add B [wide H L]]
  T Op A B -> [binary T Op A B])

(define lit-value
  T N -> (if (and (signed? T) (>= N 2147483648)) (- N 4294967296) N))

(define bounds-of
  T [literal N] -> (let V (lit-value T N) [V V])
  T [wide 0 N] -> [N N] where (not (signed? T))
  T [binary T rem _ [literal K]] -> [0 (- K 1)] where (and (not (signed? T)) (> K 0))
  T [binary T rem _ [wide 0 K]] -> [0 (- K 1)] where (and (not (signed? T)) (> K 0))
  T [binary T band _ [literal M]] -> [0 M] where (not (signed? T))
  T [binary T band [literal M] _] -> [0 M] where (not (signed? T))
  T [binary T band _ [wide 0 M]] -> [0 M] where (not (signed? T))
  T [binary T band [wide 0 M] _] -> [0 M] where (not (signed? T))
  T [convert S T _] -> [0 (- (shen-jit.shift-left 1 (bits S)) 1)]
    where (and (< (bits S) (bits T)) (not (signed? S)) (<= (bits S) 32))
  T [convert S T _] -> (let H (shen-jit.shift-left 1 (- (bits S) 1)) [(- 0 H) (- H 1)])
    where (and (< (bits S) (bits T)) (signed? S) (signed? T) (<= (bits S) 32))
  _ _ -> [])

(define value-fits?
  T V -> (if (signed? T)
             (and (>= V -2305843009213693951) (<= V 2305843009213693951))
             (and (>= V 0) (<= V 2305843009213693951)))
    where (= (bits T) 64)
  T V -> (fits? T V))

(define small-bound?
  Limit [Lo Hi] -> (and (>= Lo (- 0 Limit)) (<= Hi Limit))
  _ _ -> false)

(define interval-fits?
  T checked-add [Lo1 Hi1] [Lo2 Hi2] ->
    (and (value-fits? T (+ Lo1 Lo2)) (value-fits? T (+ Hi1 Hi2)))
    where (and (small-bound? 2147483648 [Lo1 Hi1]) (small-bound? 2147483648 [Lo2 Hi2]))
  T checked-sub [Lo1 Hi1] [Lo2 Hi2] ->
    (and (value-fits? T (- Lo1 Hi2)) (value-fits? T (- Hi1 Lo2)))
    where (and (small-bound? 2147483648 [Lo1 Hi1]) (small-bound? 2147483648 [Lo2 Hi2]))
  T checked-mul [Lo1 Hi1] [Lo2 Hi2] ->
    (and (value-fits? T (* Lo1 Lo2)) (value-fits? T (* Lo1 Hi2))
         (value-fits? T (* Hi1 Lo2)) (value-fits? T (* Hi1 Hi2)))
    where (and (small-bound? 1073741824 [Lo1 Hi1]) (small-bound? 1073741824 [Lo2 Hi2]))
  _ _ _ _ -> false)

(define stable?
  [local _ _] -> true
  [size [local pair _]] -> true
  [Op | _] -> (element? Op [literal wide])
  _ -> false)

(define sub-proven?
  _ _ _ [] -> false
  T A B [[shadow X | _] | _] -> false
    where (or (= A [local T X]) (= B [local T X]) (= A [size [local pair X]]) (= B [size [local pair X]]))
  T A B [[true [binary T Op X Y]] | _] -> true
    where (or (and (= X B) (= Y A) (element? Op [lt le]))
              (and (= X A) (= Y B) (element? Op [gt ge])))
  T A B [[false [binary T Op X Y]] | _] -> true
    where (or (and (= X B) (= Y A) (element? Op [gt ge]))
              (and (= X A) (= Y B) (element? Op [lt le])))
  T A B [_ | Rest] -> (sub-proven? T A B Rest))

(define checked-op
  C T Op A B Path ->
    (if (or (interval-fits? T Op (bounds-of T A) (bounds-of T B))
            (and (= Op checked-sub) (not (signed? T)) (stable? A) (stable? B) (sub-proven? T A B Path))
            (certified? C [overflow T Op] [A B] Path))
        (unwrap-op Op)
        Op)
    where (element? Op [checked-add checked-sub checked-mul])
  _ _ Op _ _ _ -> Op)

(define lower-binary
  C T Op A B Stack Path ->
    (let FA (fold-operand A)
         FB (fold-operand B)
         Actual (checked-op C T Op FA FB Path)
      (select-binary C (fold-integers T Actual FA FB) Stack Path)))

(define select-binary
  C [binary T Op A B] Stack Path ->
    (let Unary (unary-form T Op A B)
      (if (= Unary [])
          (do (if (swap-operands? C T Op A B)
                  (operands C B A Stack Path)
                  (operands C A B Stack Path))
              (emit C [binary T Op]))
          (lower C Unary Stack [] Path)))
  C Value _ _ -> (emit C Value))

\\ Bulk memory operations use the first three syscall argument registers.
(define lower-service
  C Op Args Stack Path ->
    (do (stage C Args Stack Path)
        (emit C save)
        (kernel-args C (length Args))
        (emit C Op)))

(define lower-atomic
  C sys.save A X Stack Path -> (do (store-operands C A X Stack Path) (emit C sys.save))
  C Op A X Stack Path ->
    (do (lower C A Stack [] Path)
        (emit C save)
        (lower C X [[] | Stack] [] Path)
        (emit C pop)
        (emit C Op)))

(define literal-address
  C S -> (let At (emit C [hole data])
           (code.literals-> C [[At S] | (code.literals C)])))

(define literal-bytes
  C S -> (do (literal-address C S) (emit C [count (shen-jit.bytes-length S)])))

(define lower-scratch
  C X [T N] E Stack Tail Path ->
    (let Bytes (if (= T u8) N (* 4 N))
         Slots (push-zeros C Bytes Stack)
         _ (emit C [scratch N])
         _ (emit C (if (= T ref) save save-pair))
         Fact (if (= T ref) [shadow X usize []] [shadow X pair [fixed N]])
         _ (lower C E [X | Slots] Tail [Fact | Path])
      (discard-slots C (+ 1 (- (length Slots) (length Stack))))))

(define lower-size
  C [local pair X] Stack _ ->
    (let I (local-slot X Stack) R (cached-argument C Stack I)
      (emit C (if (= R []) (read-slot Stack I [length-slot]) [cached (+ R 1)])))
  C B Stack Path -> (do (lower C B Stack [] Path) (emit C second)))

\\ A proven local access needs only the base. Index evaluation cannot
\\ change the immutable descriptor, so load that word last.
(define lower-load
  C Op [local pair X] I Stack Path ->
    (let Slot (local-slot X Stack)
         R (cached-argument C Stack Slot)
         _ (lower C I Stack [] Path)
      (emit C (if (= R []) (read-slot Stack Slot [indexed Op]) [cached-indexed Op R])))
    where (proven? [local pair X] I Path)
  C Op B I Stack Path ->
    (do (access C B I Stack Path)
        (emit C [load-view Op])))

(define store-view
  u8 -> store-byte
  i32 -> store-i32
  usize -> store-usize)

(define lower-store
  C T B I V Stack Path ->
    (do (access C B I Stack Path)
        (emit C save)
        (lower C (if (= T u8) (byte-source V) V) [[] [] | Stack] [] Path)
        (emit C pop)
        (emit C (store-view T))))

(define store-little-endian
  C K B I W Stack Path ->
    (do (lower C W Stack [] Path)
        (emit C keep-word)
        (lower C I Stack [] Path)
        (emit C keep-left)
        (lower C B Stack [] Path)
        (emit C [store-le K])
        (lower C [variant 1 usize [binary usize add I [wide 0 K]]] Stack [] Path)))

\\ Locals and arguments

\\ Load a slot address into x1 or rsi. Function addresses use x0 or rax.
(define location
  C Offset -> (let At (emit C [hole data])
                (code.writable-> C [[At Offset] | (code.writable C)])))

\\ A local is immutable. A same-kind alias can share its physical
\\ slot (both slots for a tagged value). Keep shadowing on the normal
\\ path so an older name in a nearer slot cannot hide the new alias.
(define local-slot
  X [X | _] -> 0
  X [Names | _] -> 0 where (and (cons? Names) (element? X Names))
  X [_ | Rest] -> (+ 1 (local-slot X Rest)))

(define alias-slot
  X 0 [Name | Rest] -> [[X | (if (cons? Name) Name [Name])] | Rest]
  X I [Name | Rest] -> [Name | (alias-slot X (- I 1) Rest)])

(define install-pointer
  C Offset F ->
    (do (target-hole C pointer F) (location C Offset) (emit C store-pointer)))

\\ After evaluating the target, simple argument loads use only the
\\ accumulator. Delay the first immutable word until the accumulator
\\ is free. The normal kernel-arg barriers protect live local values.
(define plain-word?
  [local usize _] -> true
  [wide _ _] -> true
  _ -> false)

(define direct-arg?
  C [call F Args] -> (direct-arg? C (inline.replacement (assoc F (code.leaves C)) Args))
  _ [read-field [_ usize] A] -> (plain-word? A)
  _ E -> (plain-word? E))

(define direct-args
  _ [] _ _ _ -> skip
  C [[usize Arg] | Rest] I Stack Path ->
    (do (lower C Arg Stack [] Path)
        (emit C [kernel-arg I direct])
        (direct-args C Rest (+ I 1) Stack Path)))

\\ Stage left to right. Install register arguments only after the
\\ final expression, so even a nested call cannot clobber an argument.
(define pass-words
  C [[usize E]] Stack Path [] -> (lower C E Stack [] Path)
  \\ Constants cannot change during argument evaluation. Set their
  \\ final registers on the return walk, after any nested calls.
  C [[usize [wide 0 N]] | Args] Stack Path [[_ R] | Rs] ->
    (do (pass-words C Args Stack Path Rs)
        (emit C [direct literal R N])) where (< N 65536)
  \\ An immutable word needs no staging interval of its own.
  C [[usize [local usize X]] | Args] Stack Path [[_ R] | Rs] ->
    (do (pass-words C Args Stack Path Rs)
        (emit C (read-slot Stack (local-slot X Stack) [left-slot]))
        (emit C [direct mov R 1]))
    where (= (code.loop-depth C) 0)
  C [[usize E] | Args] Stack Path [[_ R] | Rs] ->
    (do (lower C E Stack [] Path)
        (emit C [v-def (+ 1 (length Stack))])
        (pass-words C Args [[] | Stack] Path Rs)
        (emit C v-left)
        (emit C [direct mov R 1])))

(define stage
  \\ A final aggregate already occupies its stack slots.
  _ [[i32 []]] _ _ -> []
  C [[T E]] Stack Path -> (do (lower C E Stack [] Path) T)
  \\ A nonfinal literal view goes straight from the relocation
  \\ register to its outgoing slot. No accumulator result is needed.
  C [[pair [bytes S]] | Rest] Stack Path ->
    (do (literal-address C S)
        (emit C [save-pair (shen-jit.bytes-length S)])
        (stage C Rest (push-slots pair [] Stack) Path))
  C [[T E] | Rest] Stack Path ->
    (do (lower C E Stack [] Path) (save-argument C T)
        (stage C Rest (push-slots T [] Stack) Path)))

\\ The final argument remains in a register. Save a tagged argument
\\ in reverse physical order so its payload is on top.
(define save-argument
  C tagged -> (do (emit C save-tag) (emit C save-pair))
  C pair -> (emit C save-pair)
  C _ -> (emit C save))

\\ Only branches, let bodies and the last expression of do inherit Tail.
\\ Stack storage is zeroed in fixed 16-byte slots. No pointer survives
\\ the scope, and a self transfer from inside it is rejected by edges.
(define push-zeros
  _ N Stack -> Stack where (<= N 0)
  C N Stack -> (do (emit C zeros) (push-zeros C (- N 16) [[] | Stack])))

\\ Checked access

(define access
  C B I Stack Path ->
    (do (lower C B Stack [] Path) (emit C save-pair)
        (lower C I [[] | Stack] [] Path)
        (if (or (proven? B I Path) (certified? C [size B] I Path))
            skip
            (emit C check-index))))

(define array-index
  C N I Stack Path ->
    (do (lower C I Stack [] Path)
        (if (or (array-proven? N I Path) (certified? C [wide 0 N] I Path))
            skip
            (emit C [check-array N]))))

\\ The length is fixed. Only a low mask or a dominating unsigned
\\ comparison of this very local can discharge the runtime check.
(define array-proven?
  N [binary usize band _ [wide 0 Mask]] _ -> (< Mask N)
  N [local usize X] Path -> (dominates? [wide 0 N] [local usize X] Path)
  _ _ _ -> false)

(define proven?
  [array-view _ N] [wide 0 I] _ -> (< I N)
  [local pair X] [local usize Y] Path -> (dominates? [size [local pair X]] [local usize Y] Path)
  [local pair X] [wide H L] Path -> (dominates? [size [local pair X]] [wide H L] Path)
  _ _ _ -> false)

\\ The source checker admits aliases. Independently replay only direct
\\ unsigned guards on immutable locals or literal indices. A shadow hides
\\ older evidence. Never reuse byte contents, arithmetic or callee effects.
(define dominates?
  _ _ [] -> false
  [size [local pair X]] [wide 0 I] [[shadow X pair [fixed N]] | _] -> (< I N)
  [size [local pair X]] _ [[shadow X | _] | _] -> false
  _ [local usize X] [[shadow X | _] | _] -> false
  Limit [wide 0 I] [[true [binary usize lt [wide 0 J] Limit]] | _] -> true where (<= I J)
  Limit I [[true [binary usize lt I Limit]] | _] -> true
  Limit I [[false [binary usize ge I Limit]] | _] -> true
  Limit I [[true [binary usize gt Limit I]] | _] -> true
  Limit I [[false [binary usize le Limit I]] | _] -> true
  B I [_ | Rest] -> (dominates? B I Rest))

\\ Loop entry and tail calls

\\ The final argument arrives in a register. Keep it in x10 or rdi
\\ across back edges only if every call is a self transfer and no
\\ service, callback or system operation can clobber it. A dummy
\\ final parameter for an aggregate is unnamed. Match physical depth
\\ from the bottom, so aliases, shadowing and staged arguments work.
\\ Count only calls that survive leaf selection. A leaf expansion can
\\ still evaluate arguments containing real calls. Check them too.
(define loop-calls
  C [call G Args] ->
    (+ (let Body (inline.replacement (assoc G (code.leaves C)) Args)
         (if (or (= Body []) (= (hd Body) bulk)) 1 0))
       (loop-calls C Args))
  C [A | Rest] -> (+ (loop-calls C A) (loop-calls C Rest))
  _ _ -> 0)

(define loop-entry
  C F Params [dispatch _ _ _ Body] -> (loop-entry C F Params Body)
  C F [X | Rest] Body ->
    (let Depth (+ 1 (length Rest))
         Two (and (emit C second-cursor?) (two-cursors? Body))
         _ (emit C loop-enter)
         _ (code.loop-depth-> C Depth)
         Cursor (if Two
                    (do (emit C cursor-enter) (- Depth 1))
                    0)
         _ (code.cursor-depth-> C Cursor)
         Cached (if (emit C cache-loop?)
                    (cache-loop C (invariants Body [X | Rest] none) Depth 0)
                    [])
      (code.invariants-> C Cached))
    where (and (not (= X []))
               (let Edges (edges [] Body)
                 (and (cons? Edges)
                      (= Edges (map (/. G F) Edges))
                      (= (loop-calls C Body) (length Edges))
                      (not (element? true
                             (map (/. Op (> (occurrences Op Body) 0))
                                  [indirect write kernel machine clone sys]))))))
  C _ _ _ ->
    (do (code.loop-depth-> C 0)
        (code.cursor-depth-> C 0)
        (code.invariants-> C [])))

\\ clone returns twice. The child has a new stack with a single word
\\ pointing to the parent's control record. It must never unwind into
\\ the parent or use exit_group. Only the parent resumes the expression.
(define child-entry
  C ->
    (let Child (emit C [hole zero])
         Parent (emit C [hole jump])
         _ (emit C [patch zero Child (position C)])
         _ (emit C child-argument)
         _ (target-hole C call sys.worker)
         _ (emit C argument)
         _ (emit C [kernel 93 60])
      (emit C [patch jump Parent (position C)])))

\\ Stage left to right and commit on the way back. I is the current
\\ destination slot, counting from SP. Saving an argument advances SP
\\ as far as the next destination. Skipping it moves only the latter.
\\ Compare physical slots so a shadowing local still gets evaluated.
(define transfer
  _ [[i32 []]] _ _ _ -> skip
  _ [] _ _ _ -> skip
  C [[T [local T X]] | Rest] Stack Path I ->
    (transfer C Rest Stack Path (- I (slot-count T)))
    where (= (local-slot X Stack) (- (+ I 1) (slot-count T)))
  \\ A write changes the payload but returns the same descriptor.
  \\ Issue it here, before evaluating any later argument.
  C [[pair [put-byte [local pair X] J V]] | Rest] Stack Path I ->
    (do (write-local C X J V Stack Path)
        (transfer C Rest Stack Path (- I 1)))
    where (and (> (code.loop-depth C) 0) (= (local-slot X Stack) I)
               (proven? [local pair X] J Path))
  \\ Commit the accumulator before updating an independent counter.
  \\ No remaining argument can read the newly written slot.
  \\ Keep two-index loops on their existing transfer path.
  C [[T E] [usize [binary usize Op [local usize X] [wide 0 N]]]] Stack Path 1 ->
    (do (lower C E Stack [] Path)
        (emit C [replace T 1 (- (length Stack) 1)])
        (emit C [loop-adjust Op N]))
    where (and (scalar? T) (not (= T usize)) (counter? C Stack X Op N))
  C [[usize [binary usize Op [local usize X] [wide 0 N]]]] Stack _ 0 ->
    (emit C [loop-adjust Op N])
    where (counter? C Stack X Op N)
  C [[T E]] Stack Path I ->
    (do (lower C E Stack [] Path) (loop-slot C replace T Stack I))
  C [[usize E] Last] Stack Path I ->
    (do (transfer C [Last] Stack Path (- I 1))
        (lower C E Stack [] Path)
        (emit C cursor-put))
    where (and (> (code.cursor-depth C) 0) (stable-input? E Stack I [Last]))
  C [[usize E] Last] Stack Path I ->
    (do (lower C E Stack [] Path) (emit C save)
        (transfer C [Last] [[] | Stack] Path I)
        (emit C restore) (emit C cursor-put))
    where (not (= (code.cursor-depth C) 0))
  C [[T E] | Rest] Stack Path I ->
    (do (transfer C Rest Stack Path (- I 1))
        (lower C E Stack [] Path)
        (emit C [replace T I (- (length Stack) I)]))
    where (delay-argument? T E Stack I Rest)
  \\ A staged word lives only until the remaining arguments are
  \\ committed. Give it an ordinary interval, including across calls.
  C [[usize E] | Rest] Stack Path I ->
    (do (lower C E Stack [] Path)
        (emit C [v-def (+ 1 (length Stack))])
        (transfer C Rest [[] | Stack] Path I)
        (emit C v-left)
        (emit C [direct mov 0 1])
        (emit C [replace usize I (- (length Stack) I)]))
  C [[T E] | Rest] Stack Path I ->
    (do (lower C E Stack [] Path)
        (save-argument C T)
        (transfer C Rest (push-slots T [] Stack) Path I)
        (map (/. Move (do (emit C (if (= (hd Move) pair) restore-pair restore))
                          (emit C [replace (hd Move) I (- (length Stack) I)])))
             (physical [T E]))))

(define jump-back
  C Kind To -> (let At (emit C [hole Kind]) (emit C [patch Kind At To])))

(define write-local
  C X I V Stack Path ->
    (do (operands C I (byte-source V) Stack Path)
        (emit C (read-slot Stack (local-slot X Stack) [write-byte]))))

(define loop-slot
  C slot usize Stack I -> (emit C cursor-get)
    where (and (> (code.cursor-depth C) 0) (= (- (length Stack) I) (code.cursor-depth C)))
  C Op T Stack I ->
    (if (= (- (length Stack) I) (code.loop-depth C))
        (emit C (if (= Op slot) loop-get loop-put))
        (let R (cached-argument C Stack I)
          (cases (= R []) (emit C (if (= Op slot)
                                     (read-slot Stack I [slot T])
                                     [replace T I (- (length Stack) I)]))
                 (= T pair) (emit C [cached-pair R])
                 true (emit C [cached R])))))

\\ Identify a slot from the bottom while retaining its original
\\ distance from the top for rebasing after allocation.
(define read-slot
  Stack I Op -> [v-read (- (length Stack) I) Op I])

(define cached-argument
  C Stack I ->
    (let Slots (code.invariants C)
      (if (= Slots [])
          []
          (let Hit (assoc (- (length Stack) I) Slots)
            (if (= Hit []) [] (nth 2 Hit))))))

(define cache-loop
  _ [] _ _ -> []
  _ _ _ 3 -> []
  C [[_ pair] | Rest] Depth 2 -> (cache-loop C Rest Depth 2)
  C [[I T] | Rest] Depth R ->
    (do (emit C [cache R I 0 T])
        (if (= T pair) (emit C [cache (+ R 1) I 8 pair]) skip)
        [[(- Depth I) R] | (cache-loop C Rest Depth (+ R (if (= T pair) 2 1)))]))

\\ Match physical slots on every back edge, excluding the last
\\ argument (already in a register), tags and shadowed names.
(define preserved
  [] _ _ _ -> []
  [[T [local T X]] | Args] Stack Offset I ->
    [[I T] | (preserved Args Stack Offset (+ I 1))]
    where (= (local-slot X Stack) (+ Offset I))
  [_ | Args] Stack Offset I -> (preserved Args Stack Offset (+ I 1)))

(define invariants
  [dispatch _ _ _ Body] Stack More -> (invariants Body Stack More)
  [call _ Args] Stack More ->
    (let Actual (reverse (mapcan (function physical) Args))
         Slots (preserved (tl Actual) Stack (- (length Stack) (length Actual)) 1)
      (if (= More none) Slots (intersection Slots More)))
  [branch _ A B] Stack More -> (invariants A Stack (invariants B Stack More))
  [seq _ E] Stack More -> (invariants E Stack More)
  [bind X T [local T Y] Body] Stack More ->
    (invariants Body (alias-slot X (local-slot Y Stack) Stack) More)
    where (= (occurrences X Stack) 0)
  [bind X T _ E] Stack More -> (invariants E (push-slots T X Stack) More)
  _ _ More -> More)

\\ Every checked self call has the same parameter types. Two trailing
\\ usize arguments let us keep the penultimate one in x11 on ARM64.
(define cursor-args?
  [[usize _] [usize _] | _] -> true
  _ -> false)

(define two-cursors?
  [dispatch _ _ _ Body] -> (two-cursors? Body)
  [call _ Args] -> (cursor-args? (reverse Args))
  [branch _ A B] -> (or (two-cursors? A) (two-cursors? B))
  [seq _ E] -> (two-cursors? E)
  [bind _ _ _ E] -> (two-cursors? E)
  _ -> false)

\\ Slot zero must still denote the register argument, with no pending
\\ saves, shadowing binding or second register cursor.
(define counter?
  C Stack X Op N ->
    (and (element? Op [add sub]) (< N 128) (= (code.cursor-depth C) 0)
         (= (local-slot X Stack) 0) (= (length Stack) (code.loop-depth C))))

\\ Earlier parameter slots survive all remaining transfers. Delay
\\ only scalar reads and nontrapping wrapping arithmetic. Preserve
\\ staging before a call or complex update in the following argument.
(define delay-argument?
  T [local T X] Stack I Rest ->
    (and (scalar? T) (stable-input? [local T X] Stack I Rest))
  T [binary T Op A B] Stack I Rest ->
    (and (element? Op [add sub]) (element? T (integers))
         (<= (inline.leaf-size (nth 2 (hd Rest))) 1)
         (stable-input? A Stack I Rest) (stable-input? B Stack I Rest))
  _ _ _ _ _ -> false)

\\ Destinations still pending lie strictly below I. A local in a
\\ slot below all destinations is a let, also safe to read later.
(define stable-input?
  [literal _] _ _ _ -> true
  [local _ X] Stack I Rest ->
    (let J (local-slot X Stack)
      (or (>= J I) (< J (- I (argument-slots Rest)))))
  _ _ _ _ -> false)

\\ Branch and operand selection

\\ Branch on the inverse condition without materializing a boolean.
\\ Keep the original test for path assumptions in both arms.
(define condition
  C [binary T Op A [literal N]] Stack Path ->
    (do (lower C A Stack [] Path) [compare T Op literal N])
    where (and (< N 4096) (element? Op [eq lt le gt ge]))
  C [binary T Op A [wide 0 N]] Stack Path ->
    (do (lower C A Stack [] Path) [compare T Op literal N])
    where (and (< N 4096) (element? Op [eq lt le gt ge]))
  C [binary T Op A B] Stack Path ->
    (let R (if (= (code.invariants C) []) [] (right-register C B Stack))
      (if (= R [])
          (do (operands C A B Stack Path) [compare T Op])
          (do (lower C A Stack [] Path) [compare T Op R])))
    where (element? Op [eq lt le gt ge])
  C Test Stack Path -> (do (lower C Test Stack [] Path) zero))

(define branch-layout
  _ [F _] Y N ->
    (let A (loop-arm F Y) B (loop-arm F N)
      (if (and (= A done) (not (= B done)))
          [false B]
          [true A]))
  _ _ _ _ -> [true done])

\\ A tail-position leaf expansion can fall through. Put the
\\ looping path first and omit the jump over the other arm when
\\ every path through the first arm already jumps back.
(define loop-arm
  F [call F _] -> back
  F [bind _ _ _ E] -> (loop-arm F E)
  F [seq _ E] -> (loop-arm F E)
  F [branch _ Y N] -> (let A (loop-arm F Y)
                      (if (= A (loop-arm F N)) A mixed))
  _ _ -> done)

(define operands
  C A B Stack Path ->
    (do (lower C A Stack [] Path) (emit C keep-left)
        (lower C B Stack [] Path))
    where (simple-right? B)
  C A B Stack Path ->
    (do (lower C A Stack [] Path) (emit C [v-def (+ 1 (length Stack))])
        (lower C B [[] | Stack] [] Path) (emit C v-left)))

(define right-register
  C [size [local pair X]] Stack ->
    (let R (cached-argument C Stack (local-slot X Stack))
      (if (= R []) [] (+ R 1)))
  C [local T X] Stack -> (cached-argument C Stack (local-slot X Stack))
  _ _ _ -> [])

\\ Reorder only an immutable integer local in a commutative operation.
\\ Keep the existing stack layout across nested calls.
(define swap-operands?
  C T Op [local T _] B ->
    (and (element? Op [add mul checked-add checked-mul band bor bxor])
         (not (= T float)) (not (simple-right? B))
         (or (> (code.loop-depth C) 0) (local-bits? B)))
  _ _ _ _ _ -> false)

\\ A unary machine operation evaluates its input once. An empty
\\ replacement leaves both operands on the ordinary binary path.
(define unary-form
  T shl [binary T shr A [literal N]] [literal N] ->
    [machine [mask T shl N] A]
    where (and (> N 0) (< N 32) (< N (bits T)))
  \\ ARM64 rotates only to the right.
  T rotl A [literal N] -> (unary-form T rotr A [literal (if (= N 0) 0 (- (bits T) N))])
    where (immediate-shift? T rotl N)
  T Op A [literal N] ->
    [machine [shift T (if (and (= Op shr) (signed? T)) sar Op) N] A]
    where (immediate-shift? T Op N)
  T Op A [literal N] -> (immediate T Op A N)
  T Op A [wide 0 N] -> (immediate T Op A N)
  _ _ _ _ -> [])

(define immediate
  T band A M -> [machine [mask T M] A]
    where (and (> M 0) (= 0 (shen-jit.bit-and M (+ M 1))))
  T Op A N -> [machine [adjust T Op N] A]
    where (and (< N 4096)
               (or (element? Op [add sub eq lt le gt ge])
                   (and (element? Op [band bor bxor]) (single-run? N))))
  _ _ _ _ -> [])

\\ Adding the lowest set bit clears exactly its contiguous run.
\\ A single run is a logical immediate on both machines.
(define single-run?
  0 -> false
  N -> (= 0 (shen-jit.bit-and N (+ N (shen-jit.bit-and N (- 0 N))))))

(define local-bits?
  [local _ _] -> true
  [binary _ Op A B] -> (and (element? Op [band bor bxor]) (local-bits? A) (local-bits? B))
  _ -> false)

\\ These right operands write only the result registers. In particular
\\ they leave the left operand in x1 or rcx intact.
(define simple-right?
  \\ Immediate shifts of locals use only the result register.
  [binary T Op [local T _] [literal N]] ->
    (immediate-shift? T Op N)
  [local T _] -> (not (= T tagged))
  [size [local pair _]] -> true
  [wide _ _] -> true
  [literal _] -> true
  _ -> false)

(define immediate-shift?
  T Op N -> (and (element? Op [shl shr sar rotr rotl]) (< N (bits T))))

\\ The store already takes the low byte.
(define byte-source
  [convert i64 u8 V] -> V
  V -> V)

\\ Widening

(define widen-loop
  F [W N I B] [branch Zero Done [branch End Fail [branch Short Error Step]]] ->
    [branch Zero Done [branch End Fail [branch Short Error
      (widths [4 8 2] [local pair B] [local usize I] [local usize N] [local i64 W] Step)]]]
    where (= [Zero Done End Short Step]
             [[binary usize eq [local usize N] [wide 0 0]]
              [variant 1 usize [local usize I]]
              [binary usize ge [local usize I] [size [local pair B]]]
              [binary usize gt [local usize N] [binary usize sub [size [local pair B]] [local usize I]]]
              [call F [[pair [put-byte [local pair B] [local usize I] [convert i64 u8 [local i64 W]]]]
                       [usize [binary usize add [local usize I] [wide 0 1]]]
                       [usize [binary usize sub [local usize N] [wide 0 1]]]
                       [i64 [binary i64 shr [local i64 W] [literal 8]]]]]])
  _ _ Body -> Body)

\\ Recognize the checked little-endian loop by its entire successful
\\ path, independent of function and parameter names. Preserve the error
\\ arms and zero case. At dispatch, 0 < N <= length - I, so a store of
\\ N bytes fits and I + N cannot wrap. Other widths take the byte step.
(define widths
  [] _ _ _ _ Step -> Step
  [K | Ks] B I N W Step ->
    [branch [binary usize eq N [wide 0 K]]
      [store-le K B I W] (widths Ks B I N W Step)]))
