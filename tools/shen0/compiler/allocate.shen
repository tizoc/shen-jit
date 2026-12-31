(shen.x.namespace shen0.allocate
  (import struct defstruct)
  (import shen0 code.message code.message-> code.failures code.failures-> emit code-in code.buffer next code.imports code.imports-> position reserve code.targets code.targets->
                code.literals code.literals-> code.writable code.writable->
                code.verifier code.verifier->
                code.loop-depth code.loop-depth-> code.cursor-depth code.cursor-depth->
                code.invariants code.invariants-> code.returns code.returns-> code.fast code.fast-> code.leaves code.leaves->)
  (externals (external shen0.instructions))
  (externals [usize word.t rotr])
  (export allocate discard-slots)

\\ One function at a time. A scalar binding or left operand gets an
\\ interval from its definition to its final read in instruction order.
\\ Both arms see the same outer stack. No interval crosses a back edge
\\ because a self transfer commits arguments to their ordinary homes.
(defstruct tape (mutable ops) (mutable locals) (mutable barrier) (mutable reads) (mutable back) (mutable tails))
(defstruct interval start (mutable end) (mutable crosses) (mutable reg))

(define allocate
  C Start Share Parameters Incoming Return Lower ->
    (let Tape (:tape ops <- [] locals <- [] barrier <- -1 reads <- [] back <- false tails <- [])
         G (code-in (code.buffer C) (/. X Op (record C Tape X Op)))
         _ (code.fast-> G (code.fast C))
         _ (code.leaves-> G (code.leaves C))
         _ (code.verifier-> G (code.verifier C))
         _ (code.loop-depth-> G (code.loop-depth C))
         _ (code.cursor-depth-> G (code.cursor-depth C))
         _ (code.invariants-> G (code.invariants C))
         Framed (and (cons? Incoming) (= (code.loop-depth C) 0))
         Pools (emit C registers)
         Words (if Framed [[Parameters (if (nth 3 Pools) 0 7)] | Incoming] [])
         Args (map (/. H (annotate Tape -1 [v-def (hd H)])) Words)
         _ (Lower G)
         Ops (reverse (tape.ops Tape))
         Preserved (nth 2 Pools)
         Homes (if (or Framed (> (code.loop-depth C) 0)) []
                   (homes (reverse (tape.reads Tape)) Parameters Preserved
                          (if (nth 3 Pools) 5 3) (if (tape.back Tape) 1 4) []))
         Reserved (map (/. H (nth 2 H)) Homes)
         Inputs (map (/. Arg (entry-interval Tape Arg (position G))) Args)
         Used (scan (append Inputs Ops) (hd Pools) (without Preserved Reserved) [] Reserved)
         Saved (save-pairs Used)
         Frame (length Saved)
         Labels (vector (* 2 (+ 1 (position G))))
         Moves (map (/. A [direct mov (interval.reg (nth 3 A)) (home (nth 2 A) Words)]) Args)
         Loads (map (/. H [r-param (nth 2 H) (+ Frame (- Parameters (hd H)))]) Homes)
         Shared (and Share (nth 3 Pools))
         _ (open-frame C Start Saved Return (nth 3 Pools))
         _ (map (/. Op (emit C Op)) (append Moves Loads))
         _ (vector-> Labels 1 (position C))
         Registers (if Framed (map (/. A [(nth 2 A) (interval.reg (nth 3 A))]) Args) (append Incoming Homes))
         Ready (map (/. Entry [(hd Entry) (operand (nth 2 Entry) Registers (nth 3 Pools))]) Ops)
         _ (layout-body C Ready Labels Parameters Frame (nth 3 Pools) (tape.ops Tape) Saved Tape)
         Epilogue (if (and (= Saved []) (= Return leaf-return)) (position C) -1)
         Redirect (finish C Saved Return Shared)
         _ (thread-branches C (tape.ops Tape) Labels Redirect false false Epilogue
                            (if (and (= Saved []) (= Return leaf-return)) (tape.tails Tape) []) Start (nth 3 Pools))
         _ (code.targets-> C (append (map (/. Row (retarget Labels Row)) (code.targets G))
                                     (code.targets C)))
         _ (code.literals-> C (append (map (/. Row (relocate Labels Row)) (code.literals G))
                                      (code.literals C)))
      (code.writable-> C (append (map (/. Row (relocate Labels Row)) (code.writable G))
                                 (code.writable C)))))

\\ Measure x86 branches once with full-width displacements. Shortening
\\ any subset can only reduce the distance across the others. Replay
\\ only when something fits, rebuilding the label and import locations.
(define layout-body
  C Ops Labels P N true _ Saved Tape -> (play C Ops Labels [] P N Saved Tape)
  C Ops Labels P N false TapeOps Saved Tape ->
    (let Start (position C)
         Failures (code.failures C)
         Imports (code.imports C)
         Targets (code.targets C)
         _ (play C Ops Labels [] P N Saved Tape)
      (if (thread-branches C TapeOps Labels [] true false -1
                           (if (= Saved []) (tape.tails Tape) []) -1 false)
          (do (next C Start) (code.imports-> C Imports) (code.failures-> C Failures)
              (code.targets-> C Targets) (tape.tails-> Tape [])
              (play C Ops Labels [] P N Saved Tape))
          skip)))

(define place-hole
  C Op Labels I ->
    (vector-> Labels I (emit C (if (= (<-address Labels I) compact) [compact Op] Op))))

\\ A framed private call supplies up to seven extra words. They are
\\ the first intervals, so even the smaller preserved pool fits all
\\ of them. Self transfers need their homes for the entire body.
(define entry-interval
  Tape [v-def D V] End ->
    (do (if (tape.back Tape) (use-at Tape End V) skip)
        [-1 [v-def D V]]))

\\ Instruction ordinals replace byte offsets during recording. A hole
\\ may emit a comparison before the actual branch. Keep both addresses.
(define retarget
  Labels [Kind F I] -> [Kind F (<-vector Labels (* 2 (+ 1 I)))])

(define relocate
  Labels [I | Rest] -> [(<-vector Labels (* 2 (+ 1 I))) | Rest])

(define record
  C _ _ Op -> (emit C Op) where (element? Op [second-cursor? cache-loop? registers])
  _ Tape G Op ->
    (let I (reserve G 1)
         Entry (annotate Tape I Op)
         Entry (if (and (not (= (code.message G) [])) (guarded? Op))
                   [diagnose (code.message G) Entry] Entry)
         _ (tape.ops-> Tape [[I Entry] | (tape.ops Tape)])
      I))

(define guarded?
  [binary _ Op] -> (element? Op [checked-add checked-sub checked-mul checked-quot checked-rem])
  [check-array _] -> true
  [load-le _] -> true
  check-index -> true
  _ -> false)

(define annotate
  Tape I [v-def D] ->
    (let V (:interval start <- I end <- I crosses <- false reg <- [])
         _ (tape.locals-> Tape [[D V] | (tape.locals Tape)])
      [v-def D V])
  Tape I [v-read D Op J] ->
    (let Hit (assoc D (tape.locals Tape))
         _ (if (and (= Hit []) (= Op [slot usize])) (tape.reads-> Tape [D | (tape.reads Tape)]) skip)
         V (if (= Hit []) [] (use-at Tape I (nth 2 Hit)))
      [v-read D Op J V])
  Tape I End ->
    (let Locals (tape.locals Tape)
         V (nth 2 (hd Locals))
         _ (tape.locals-> Tape (tl Locals))
      [End (if (= End v-left) (use-at Tape I V) V)])
    where (element? End [v-left v-end])
  Tape _ [v-drop K] -> (do (tape.back-> Tape true) [v-drop K])
  Tape I Op -> (do (if (clobbers? Op) (tape.barrier-> Tape I) skip) Op))

(define use-at
  Tape I V ->
    (do (interval.end-> V I)
        (interval.crosses-> V (> (tape.barrier Tape) (interval.start V)))
        V))

\\ Classify every operation admitted to a function body by its effect
\\ on the allocator's volatile pool. Startup, loop initialization,
\\ signal entry and return happen outside the tape. Kernel arguments
\\ include r9/r10 on x86, and Mac kernel and write operations call C.
(define clobbers?
  [hole call] -> true
  [hole [jt-range | _]] -> false
  [hole [jt-entry _]] -> false
  [hole [compare | _]] -> false
  [hole Op] -> false where (element? Op [zero jump interrupted failed remaining data data-word pointer])
  [Op | _] -> true where (element? Op [kernel-arg kernel write c-import])
  Op -> true where (element? Op [indirect sys.kernel sys.set-thread sys.ccall sys.invoke child-control sys.copy-words sys.fill-words sys.mix-stripes])
  [Op | _] -> false
    where (element? Op [direct literal wide variant project convert binary mask shift adjust
                        patch replace discard v-drop tail-jump loop-adjust cached cached-left cached-pair indexed cached-indexed
                        read-field write-field field-index load-view scratch count save-pair check-array load-le])
  Op -> false
    where (element? Op [tag second join argument wide-argument child-argument
                        save save-pair save-tag restore restore-pair pop
                        loop-get loop-left cursor-left loop-put cursor-get cursor-put view zeros check-index
                        fetch fetch-usize fetch-indexed store store-indexed store-byte store-i32 store-usize
                        keep-left store-pointer advance bswap sys.sqrt-bits sys.load16 sys.save16 sys.save sys.word sys.pc
                        sys.exchange sys.increment sys.store-release sys.acquire sys.release sys.thread sys.cache-info sys.clean sys.invalidate sys.barrier sys.publish])
  Op -> (error "unclassified register effect ~S" Op))

\\ Save two words per aligned stack slot on both targets.
(define save-registers
  C Saved -> (map (/. R (emit C [r-save R])) Saved))

(define restore-registers
  C Saved -> (map (/. R (emit C [r-restore R])) (reverse Saved)))

\\ ARM64 moves SP once for the link and the saved registers together,
\\ since each move waits for the one before it. Their slots stay the
\\ same. Replace the entry instruction if nothing follows it yet.
(define open-frame
  _ _ [] _ _ -> skip
  C Start Saved Return true ->
    (do (next C Start) (emit C [frame (append (reverse Saved) [[0 30]])]))
    where (and (not (= Return leaf-return)) (= (position C) (+ Start 4)))
  C _ Saved _ true -> (emit C [frame (reverse Saved)])
  C _ Saved _ _ -> (save-registers C Saved))

(define close-frame
  C [] Return _ -> (emit C Return)
  C Saved leaf-return true -> (do (emit C [unframe (reverse Saved) 0]) (emit C leaf-return))
  C Saved Return true ->
    (do (emit C [unframe (append (reverse Saved) [[1 30]]) (if (cons? Return) (- (nth 2 Return) 1) 0)])
        (emit C leaf-return))
  C Saved Return _ -> (do (restore-registers C Saved) (emit C Return)))

\\ Share identical ARM64 restore sequences. Branching to the
\\ first copy preserves the caller's link register. An unframed
\\ leaf already returns in one instruction.
(define finish
  C Saved Return true ->
    (let Known (code.returns C)
         Key [Return | Saved]
         Match (assoc Key Known)
      (if (= Match [])
          (do (code.returns-> C [[Key (position C)] | Known])
              (close-frame C Saved Return true) [])
          (let At (emit C [hole jump])
               Target (nth 2 Match)
            (do (emit C [patch jump At Target]) [[At Target]]))))
    where (not (= Return leaf-return))
  C Saved Return _ -> (do (close-frame C Saved Return (nth 3 (emit C registers))) []))

\\ Walk joins from the outside in. On x86-64 measure the jump to
\\ the same destination that the final pass will use. Shortening
\\ cannot separate two labels or bring distinct labels together.
(define redirect-tail?
  Kind At Plain Start true ->
    (let Pos (if (cons? At) (nth 3 At) At)
      (and (not (element? Kind [data data-word pointer]))
           (not (and (cons? Kind) (element? (hd Kind) [jt-entry jt-range])))
           (or Plain
               (= Pos (+ Start 8))
               (= Pos (+ Start 4)))))
  Kind At Plain _ false ->
    (and Plain
         (not (and (cons? At) (= (hd At) compact)))
         (not (element? Kind [data data-word pointer]))
         (not (and (cons? Kind) (element? (hd Kind) [jt-entry jt-range])))))

(define thread-branches
  _ [] _ _ _ Changed _ _ _ _ -> Changed
  C [[_ [patch Kind I J]] | Rest] Labels Known Trial Changed Epilogue Tails Start Arm ->
    (let Slot (* 2 (+ 1 I))
         At (<-vector Labels Slot)
         To (<-vector Labels (+ 1 J J))
         Hit (assoc To Known)
         Target (if (= Hit []) To (nth 2 Hit))
         TailHit (assoc Target Tails)
         Fits (and Trial (= TailHit []) (emit C [compact? Kind (- Target At)]))
         _ (cases Fits (vector-> Labels Slot compact)
                  Trial skip
                  (and (cons? TailHit) (redirect-tail? Kind At (nth 3 TailHit) Start Arm))
                    (code.targets-> C [[Kind (nth 2 TailHit) At Target] | (code.targets C)])
                  (and (= Kind jump) (= Target Epilogue)) (emit C [patch leaf-return At Target])
                  true (emit C [patch Kind At Target]))
         More (if (= Kind jump) [[(<-vector Labels (+ 1 I I)) Target] | Known] Known)
      (thread-branches C Rest Labels More Trial (or Fits Changed) Epilogue Tails Start Arm))
  C [_ | Rest] Labels Known Trial Changed Epilogue Tails Start Arm ->
    (thread-branches C Rest Labels Known Trial Changed Epilogue Tails Start Arm))

(define save-pairs
  [R S | Rest] -> [[R S] | (save-pairs Rest)]
  Last -> Last)

\\ Linear scan. Expire dead intervals at each definition. A call-live
\\ interval uses a preserved register or its original aligned slot.
(define scan
  [] _ _ _ Saved -> Saved
  [[I [v-def D V]] | Rest] Free Preserved Active Saved ->
    (let Pool (if (interval.crosses V) Preserved (append Free Preserved))
         Live (available I Active)
         R (vacant Pool Live)
         _ (interval.reg-> V R)
         Keep (if (and (element? R Preserved) (not (element? R Saved))) [R | Saved] Saved)
         Next (if (= R []) Live [[R (interval.end V)] | Live])
      (scan Rest Free Preserved Next Keep))
  [_ | Rest] Free Preserved Active Saved -> (scan Rest Free Preserved Active Saved))

(define available
  _ [] -> []
  I [[R End] | Rest] -> [[R End] | (available I Rest)] where (> End I)
  I [_ | Rest] -> (available I Rest))

(define vacant
  [] _ -> []
  [R | Rs] Live -> (if (= [] (assoc R Live)) R (vacant Rs Live)))

\\ Removed lists register-backed slots, by descending logical depth
\\ from the bottom. Expired intervals still omit their stack home
\\ until the lexical binding ends. Only parameters cross saved slots.
(define offset
  J Depth Removed Parameters Frame ->
    (- (+ J (if (<= Depth Parameters) Frame 0)) (nearer Depth Removed)))

(define nearer
  _ [] -> 0
  D [K | Rest] -> (+ 1 (nearer D Rest)) where (> K D)
  _ _ -> 0)

\\ Load a word parameter once, before the back edge. The same depth
\\ names its destination during simultaneous tail transfers. Reserve
\\ some saved registers for locals that live across calls.
(define homes
  [] _ _ _ _ Acc -> Acc
  _ _ _ 0 _ Acc -> Acc
  [D | Ds] P [R | Rs] N Min Acc ->
    (homes Ds P Rs (- N 1) Min [[D R] | Acc])
    where (and (<= D P) (= (assoc D Acc) []) (frequent? Ds D (- Min 1)))
  [_ | Ds] P Rs N Min Acc -> (homes Ds P Rs N Min Acc))

(define frequent?
  _ _ 0 -> true
  [] _ _ -> false
  [D | Ds] D N -> (frequent? Ds D (- N 1))
  [_ | Ds] D N -> (frequent? Ds D N))

(define without
  [R | Rs] Used -> (without Rs Used) where (element? R Used)
  Rs _ -> Rs)

\\ Resolve register operands before replay. Leave rebased stack slots
\\ and aggregate reads to issue. The dedicated cursor differs by ABI.
\\ On x86-64 the last word argument can be computed in its register.
(define operand
  wide-argument _ false -> [r-bind 7]
  wide-argument _ true -> [direct mov 0 0]
  [kernel-arg I direct] _ Arm -> [r-bind (if Arm I (nth (+ I 1) [7 6 2 10 8 9 11]))]
  loop-get _ Arm -> [r-load (if Arm 10 7)]
  cursor-get _ _ -> [r-load 11]
  loop-put _ Arm -> [r-bind (if Arm 10 7)]
  cursor-put _ _ -> [r-bind 11]
  loop-left _ Arm -> [r-left (if Arm 10 7)]
  cursor-left _ _ -> [r-left 11]
  [cached R] _ _ -> [r-load (+ 9 R)]
  [cached-left R] _ _ -> [r-left (+ 9 R)]
  [v-read D Op J V] Homes _ ->
    (let R (if (= V []) (home D Homes) (interval.reg V))
      (cases (= R []) [v-read D Op J V]
             (= Op [left-slot]) [r-left R]
             true [r-load R]))
  [replace T J D] Homes _ ->
    (let R (home D Homes) (if (= R []) [replace T J] [r-bind R]))
  Op _ _ -> Op)

(define home
  D Homes -> (let H (assoc D Homes) (if (= H []) [] (nth 2 H))))

\\ Reduce adjacent instructions only. Keep the ordinal of a branch
\\ for fixups. A patch or a label at function entry starts a new run.
(define combine
  [[I [r-left A]] [_ [direct mov R 1]] | More] ->
    (combine [[I [direct mov R A]] | More])
  [[I [r-load 10]] [_ [r-left A]] [_ [direct mov A 1]] | More] ->
    (combine [[I [r-load 10]] | More])
  [[I [r-load 10]] [_ [direct mov R R]] | More] ->
    (combine [[I [r-load 10]] | More])
  [[_ keep-left] [_ [r-load B]] [J [hole [compare usize _]]] | More] ->
    [[J [hole [direct compare 0 B]]] | More]
  [[I [direct adjust Op 0 A K]] [_ [read-field N 8]] | More] ->
    (let Offset (if (= Op sub) (- N K) (+ N K))
      [[I [direct sys.word 0 A Offset]] | More])
    where (and (< K 128) (< N 128))
  [[I [direct adjust Op 0 A K]] [_ [read-field N W]] | More] ->
    (let Offset (if (= Op sub) (- N K) (+ N K))
      [[I [direct read-field W 0 A Offset]] | More])
    where (and (element? W [1 4]) (< K 128) (< N 128))
  [[I [direct adjust Op 0 A K]] [_ sys.word] | More] ->
    [[I [direct sys.word 0 A (if (= Op sub) (- 0 K) K)]] | More] where (< K 128)
  [[I [r-load A]] [_ bswap] | More] -> (combine [[I [direct bswap 0 A]] | More])
  [[I [direct mov 0 A]] [_ [r-bind R]] | More] -> [[I [direct mov R A]] | More]
  [[I [r-load R]] [_ keep-left] | More] -> (combine [[I [r-left R]] | More])
  [[I [r-left A]] [_ [r-load B]] [J [hole [compare usize _]]] | More] ->
    [[J [hole [direct compare A B]]] | More]
  [[I [r-left A]] [_ [r-load B]] [_ [binary usize Op]] | More] ->
    (combine [[I [direct binary Op 0 A B]] | More])
    where (element? Op [add sub band bor bxor])
  [[_ [r-left A]] [J [hole [compare usize _]]] | More] -> [[J [hole [direct compare A 0]]] | More]
  [[_ [r-load A]] [J [hole [compare T eq literal 0]]] | More] ->
    [[J [hole [direct zero T A]]] | More]
  [[_ [r-load A]] [J [hole [compare usize _ literal N]]] | More] ->
    [[J [hole [direct compare literal A N]]] | More]
  \\ For a contiguous low mask, subtracting the tag makes a match
  \\ exactly the zero residue. Keep the branch ordinal for its patch.
  [[I [r-load A]] [_ [mask usize M]] [J [hole [compare usize eq literal K]]] | More] ->
    [[I [direct adjust sub 0 A K]] [J [hole [direct mask 0 M]]] | More]
    where (and (> K 0) (<= K M) (element? M [1 3 7 15 31 63 127 255]))
  [[_ [r-load A]] [_ [mask usize M]] [J [hole [compare usize eq literal 0]]] | More] ->
    [[J [hole [direct mask A M]]] | More] where (< M 2147483648)
  [[_ [mask usize M]] [J [hole [compare usize eq literal 0]]] | More] ->
    [[J [hole [direct mask 0 M]]] | More] where (< M 2147483648)
  [[I [r-load A]] [_ [adjust usize Op N]] | More] ->
    (combine [[I [direct adjust Op 0 A N]] | More]) where (element? Op [add sub])
  [[I [r-load A]] [_ [read-field N 8]] | More] ->
    (combine [[I [direct sys.word 0 A N]] | More])
  [[I [r-load A]] [_ [read-field N W]] | More] ->
    (combine [[I [direct read-field W 0 A N]] | More])
    where (element? W [1 4])
  [[I [r-load A]] [_ sys.word] | More] -> (combine [[I [direct sys.word 0 A 0]] | More])
  [[I [r-load S]] [_ [r-left A]] [_ [write-field N 8]] | More] ->
    [[I [direct sys.save S A N]] | More]
  [[I [r-left A]] [_ [write-field N 8]] | More] -> [[I [direct sys.save 0 A N]] | More]
  [[I [r-load S]] [_ [direct sys.save 0 A N]] | More] -> [[I [direct sys.save S A N]] | More]
  Ops -> Ops)

(define destination
  \\ Copying the left operand must not overwrite the load address.
  [direct bxor A [sys.word B K]] D -> [direct bxor D A [sys.word B K]] where (not (= D B))
  [direct band 0 A M] D -> [direct band D A M]
  sys.word D -> [direct sys.word D 0 0]
  [read-field N 8] D -> [direct sys.word D 0 N] where (< N 256)
  [read-field N W] D -> [direct read-field W D 0 N] where (and (element? W [1 4]) (< N 256))
  [direct read-field W 0 A N] D -> [direct read-field W D A N]
  [direct bswap 0 A] D -> [direct bswap D A]
  [direct mask 0 A N] D -> [direct mask D A N]
  [direct shift 0 A Op N] D -> [direct shift D A Op N]
  [wide 0 N] D -> [direct literal D N] where (< N 65536)
  [literal N] D -> [direct literal D N] where (and (>= N 0) (< N 65536))
  [direct shift Op 0 A B S N] D -> [direct shift Op D A B S N]
  [direct binary sub 0 A D] D -> []
  [direct binary Op 0 A B] D -> [direct binary Op D A B]
  [direct adjust Op 0 A N] D -> [direct adjust Op D A N]
  [direct sys.word 0 A N] D -> [direct sys.word D A N]
  [r-load A] D -> [direct mov D A]
  _ _ -> [])

\\ ARM64 can put any result in a third register. The operands of
\\ these are still in the registers of an ordinary operation.
(define arm-destination
  bswap D -> [direct bswap D 0]
  [mask usize M] D -> [direct band D 0 M]
  [mask usize shl N] D -> [direct mask D 0 N]
  [shift T Op N] D -> [direct shift D 0 Op N] where (element? T [usize word.t])
  [adjust usize Op N] D -> [direct adjust Op D 0 N] where (element? Op [add sub])
  [binary usize Op] D -> [direct binary Op D 1 0]
    where (element? Op [add sub band bor bxor mul mul-high])
  Op D -> (destination Op D))

(define play
  _ [] _ [] _ _ _ _ -> skip
  C Ops Labels Removed P N Saved Tape -> (replay C (combine Ops) Labels Removed P N Saved Tape))

(define left-absorbs?
  [[_ [r-load _]] [_ [binary usize _]] | _] -> true
  [[_ [r-load _]] [_ [shift usize _ _]] [_ [binary usize _]] | _] -> true
  [[_ [r-load _]] [_ [hole [compare usize _]]] | _] -> true
  _ -> false)

\\ Only x86-64 accepts a memory operand. A fused v-left still
\\ consumes its register binding, just as if replay issued it.
(define x86?
  C -> (not (nth 3 (emit C registers))))

\\ x86-64 writes over an operand, so either can come first only
\\ where the order does not matter. Its products need other registers.
(define direct-op?
  C Op -> (or (element? Op [add band bor bxor])
              (and (element? Op [sub mul mul-high]) (not (x86? C)))))

(define retargeted
  C Op D -> (if (x86? C) (destination Op D) (arm-destination Op D)))

(define replay
  C [[I [r-load A]] [_ [mask usize M]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct band 0 A M]] | Rest] Labels Removed P F Saved Tape) where (not (x86? C))
  \\ A save stages the value for a later pop. The accumulator dies.
  C [[I [r-load R]] [_ save] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [r-save R]] | Rest] Labels Removed P F Saved Tape)
  C [[I [literal 0]] [_ save] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [r-save 31]] | Rest] Labels Removed P F Saved Tape) where (not (x86? C))
  C [[I [wide 0 0]] [_ save] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [r-save 31]] | Rest] Labels Removed P F Saved Tape) where (not (x86? C))
  C [[I [r-load A]] [_ [mask usize shl N]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct mask 0 A N]] | Rest] Labels Removed P F Saved Tape) where (not (x86? C))
  C [[I [r-load A]] [_ [shift T Op N]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct shift 0 A Op N]] | Rest] Labels Removed P F Saved Tape)
    where (element? T [usize word.t])
  C [[I [r-left A]] [_ [r-load B]] [_ [binary usize mul-fold]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct mul-fold A B]] | Rest] Labels Removed P F Saved Tape)
  C [[I [r-left A]] [_ [r-load B]] [_ [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct binary Op 0 A B]] | Rest] Labels Removed P F Saved Tape)
    where (and (element? Op [mul mul-high]) (not (x86? C)))
  C [[I [r-left A]] [_ [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct binary Op 0 A 0]] | Rest] Labels Removed P F Saved Tape)
    where (direct-op? C Op)
  \\ A constant takes the result's register, and leaves the other as it is.
  C [[_ [r-left A]] [I [Constant | N]] [J [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [Constant | N]] [J [direct binary Op 0 A 0]] | Rest] Labels Removed P F Saved Tape)
    where (and (element? Constant [literal wide]) (direct-op? C Op))
  C [[I [v-left V]] [_ [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct binary Op 0 (interval.reg V) 0]] | Rest] Labels (tl Removed) P F Saved Tape)
    where (and (not (= (interval.reg V) [])) (direct-op? C Op))
  C [[I keep-left] [_ [r-load R]] [_ [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct binary Op 0 0 R]] | Rest] Labels Removed P F Saved Tape)
    where (direct-op? C Op)
  \\ The caller can load a stack word straight into its argument
  \\ register. Use the same rebasing as an ordinary stack read.
  C [[_ [v-read D [left-slot] J _]] [_ [direct mov R 1]] | Rest] Labels Removed P F Saved Tape ->
    (do (emit C [r-param R (offset J D Removed P F)])
        (play C Rest Labels Removed P F Saved Tape))
  C [[_ [v-read D [slot usize] J _]] [_ [r-bind R]] | Rest] Labels Removed P F Saved Tape ->
    (do (emit C [r-param R (offset J D Removed P F)])
        (play C Rest Labels Removed P F Saved Tape))
  \\ ARM64 shifts its second register operand in the same instruction.
  C [[I keep-left] [_ [r-load B]] [_ [shift usize Shift N]] [_ [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct shift Op 0 0 B Shift N]] | Rest] Labels Removed P F Saved Tape)
    where (and (element? Shift [shr shl]) (element? Op [add sub band bor bxor]) (not (x86? C)))
  C [[I [r-left A]] [_ [r-load B]] [_ [shift usize Shift N]] [_ [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct shift Op 0 A B Shift N]] | Rest] Labels Removed P F Saved Tape)
    where (and (element? Shift [shr shl]) (element? Op [add sub band bor bxor]) (not (x86? C)))
  \\ On x86-64, shift directly in rax and combine with A without copying A to rcx.
  C [[I [r-left A]] [_ [r-load B]] [_ [shift usize Shift N]] [J [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (play C [[I [direct shift 0 B Shift N]] [J [direct binary Op 0 0 A]] | Rest] Labels Removed P F Saved Tape)
    where (and (element? Op [add band bor bxor]) (x86? C))
  C [[I [v-def D V]] [_ keep-left] [J [r-load R]] [K [shift usize Shift N]] [L [binary usize Op]] | Rest] Labels Removed P F Saved Tape ->
    (do (vector-> Labels (+ 1 I I) (position C))
        (play C [[I keep-left] [K [shift usize Shift N]] [L [binary usize Op]] | Rest] Labels [D | Removed] P F Saved Tape))
    where (and (= J (interval.end V)) (= R (interval.reg V)) (x86? C))
  C [[_ [direct sys.word 0 A K]] [_ [v-left V]] [J [hole [compare usize _]]] | Rest] Labels Removed P N Saved Tape ->
    (play C [[J [hole [direct compare (interval.reg V) [sys.word A K]]]] | Rest] Labels (tl Removed) P N Saved Tape)
    where (and (not (= (interval.reg V) [])) (x86? C))
  C [[_ [direct sys.word 0 A K]] [J [hole [compare usize _ literal M]]] | Rest] Labels Removed P N Saved Tape ->
    (play C [[J [hole [direct compare literal [sys.word A K] M]]] | Rest] Labels Removed P N Saved Tape)
    where (x86? C)
  C [[I [direct sys.word 0 A K]] [_ [v-left V]] [_ [binary usize Op]] | Rest] Labels Removed P N Saved Tape ->
    (play C [[I [direct Op (interval.reg V) [sys.word A K]]] | Rest] Labels (tl Removed) P N Saved Tape)
    where (and (element? Op [add bxor]) (not (= A 0)) (not (= (interval.reg V) [])) (x86? C))
  C [[_ [v-left V]] [J [direct mov R 1]] | Rest] Labels Removed P N Saved Tape ->
    (play C [[J [direct mov R (interval.reg V)]] | Rest] Labels (tl Removed) P N Saved Tape)
    where (not (= (interval.reg V) []))
  C [[_ [v-left V]] [J [hole [compare usize _]]] | Rest] Labels Removed P N Saved Tape ->
    (play C [[J [hole [direct compare (interval.reg V) 0]]] | Rest] Labels (tl Removed) P N Saved Tape)
    where (not (= (interval.reg V) []))
  C [[I [r-load 10]] [J [tail-jump G 0]] | Rest] Labels Removed P N Saved Tape ->
    (let Pos (position C)
         _ (vector-> Labels (+ 1 I I) Pos)
         _ (if (and (= Saved []) (= Removed []))
               (tape.tails-> Tape [[Pos G false] | (tape.tails Tape)]) skip)
         _ (emit C [r-load 10])
         _ (vector-> Labels (+ 1 J J) (position C))
         Next (issue C [tail-jump G 0] Removed P N Saved Tape)
      (play C Rest Labels Next P N Saved Tape))
    where (not (x86? C))
  C [[I Op] [_ [v-def D V]] | Rest] Labels Removed P N Saved Tape ->
    (do (emit C (retargeted C Op (interval.reg V)))
        (play C Rest Labels [D | Removed] P N Saved Tape))
    where (and (not (= (interval.reg V) [])) (not (= (retargeted C Op (interval.reg V)) [])))
  C [[I Op] [_ [r-bind R]] | Rest] Labels Removed P N Saved Tape ->
    (do (vector-> Labels (+ 1 I I) (position C))
        (emit C (retargeted C Op R))
        (play C Rest Labels Removed P N Saved Tape))
    where (not (= (retargeted C Op R) []))
  C [[I Op] [_ keep-left] | Rest] Labels Removed P N Saved Tape ->
    (do (vector-> Labels (+ 1 I I) (position C))
        (emit C (retargeted C Op 1))
        (play C Rest Labels Removed P N Saved Tape))
    where (and (not (left-absorbs? Rest)) (not (= (retargeted C Op 1) [])))
  C [[I [v-read D [slot usize] J V]] [_ keep-left] | Rest] Labels Removed P N Saved Tape ->
    (play C [[I [v-read D [left-slot] J V]] | Rest] Labels Removed P N Saved Tape)
  C [[I [v-def D V]] [J [r-load R]] | Rest] Labels Removed P N Saved Tape ->
    (do (vector-> Labels (+ 1 I I) (position C))
        (play C Rest Labels [D | Removed] P N Saved Tape))
    where (and (= J (interval.end V)) (= R (interval.reg V)))
  C [[I [v-def D V]] [_ [r-load R]] | Rest] Labels Removed P N Saved Tape ->
    (play C [[I [v-def D V]] | Rest] Labels Removed P N Saved Tape) where (= R (interval.reg V))
  C [[I Op] | Rest] Labels Removed P N Saved Tape ->
    (let _ (vector-> Labels (+ 1 I I) (position C))
         Next (if (and (cons? Op) (= (hd Op) hole))
                  (do (place-hole C Op Labels (* 2 (+ 1 I))) Removed)
                  (issue C Op Removed P N Saved Tape))
      (play C Rest Labels Next P N Saved Tape)))

(define issue
  C [diagnose Site Op] Removed _ _ _ _ ->
    (do (code.message-> C Site) (emit C Op) (code.message-> C []) Removed)
  \\ Guest code can overwrite even the registers held by our callers.
  C sys.invoke Removed _ _ _ _ ->
    (let Pools (emit C registers)
         Saved (save-pairs (nth 2 Pools))
      (do (save-registers C Saved)
          (emit C sys.invoke)
          (restore-registers C Saved)
          Removed))
  \\ Every label is known only after the body: see thread-branches.
  _ [patch _ _ _] Removed _ _ _ _ -> Removed
  C [v-def D V] Removed _ _ _ _ ->
    (let R (interval.reg V)
      (if (= R []) (do (emit C save) Removed) (do (emit C [r-bind R]) [D | Removed])))
  C [v-read D Op J _] Removed P N _ _ ->
    (do (emit C (append Op [(offset J D Removed P N)])) Removed)
  C [End V] Removed _ _ _ _ ->
    (let R (interval.reg V)
      (if (= R [])
          (do (emit C pop) Removed)
          (do (if (= End v-left) (emit C [r-left R]) skip) (tl Removed))))
    where (element? End [v-left v-end])
  \\ Only a self transfer discards all current locals. Scratch and
  \\ outgoing argument cleanup already count physical slots.
  C [v-drop K] Removed _ _ _ _ -> (do (discard-slots C (- K (length Removed))) Removed)
  C [tail-jump F K] Removed _ _ Saved Tape ->
    (let Pos (position C)
         _ (if (and (= Saved []) (= K 0) (= Removed []))
               (tape.tails-> Tape [[Pos F true] | (tape.tails Tape)]) skip)
         _ (discard-slots C (- K (length Removed)))
         _ (if (= Saved []) skip
               (if (nth 3 (emit C registers))
                   (emit C [unframe (reverse Saved) 0])
                   (restore-registers C Saved)))
         At (emit C [hole jump])
      (do (code.targets-> C [[jump F At] | (code.targets C)]) Removed))
  C [replace T J] Removed P N _ _ ->
    (do (emit C [replace T (offset J 0 Removed P N)]) Removed)
  C Op Removed _ _ _ _ -> (do (emit C Op) Removed))

(define discard-slots
  _ N -> (error "negative stack cleanup ~A" N) where (< N 0)
  _ 0 -> skip
  C 1 -> (emit C pop)
  \\ Drop dead slots without reading them. Seven aligned slots fit
  \\ a positive signed imm8. Keep real pops for live operands.
  C N -> (let K (if (> N 7) 7 N)
              _ (emit C [discard K])
           (discard-slots C (- N K)))))
