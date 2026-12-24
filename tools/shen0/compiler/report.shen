(shen.x.namespace shen0
  (use shen-jit)
  (externals [r-save c-entry main reachable root skip startup unreachable])

\\ Walk backwards through both lists. Literals belong to the function
\\ containing their reference.
(define spans
  [] [] _ _ Rows -> Rows
  [[F At] | Rest] [[Ref S] | More] End N Rows ->
    (spans [[F At] | Rest] More End (+ N (shen-jit.bytes-length S)) Rows)
    where (>= Ref At)
  [[F At] | Rest] Strings End N Rows ->
    (spans Rest Strings At 0 [[F At (- End At) N] | Rows]))

(define report-key
  [r-save _ _] -> [startup]
  [c-entry F _] -> F
  F -> F)

(define report-rows
  [] _ _ Code Lit -> (output "unreachable code ~A literals ~A~%" Code Lit)
  \\ Only macOS can enter main without startup code.
  [[_ _ 0 _] | Rest] Roots Live Code Lit -> (report-rows Rest Roots Live Code Lit)
  [[F At Bytes N] | Rest] Roots Live Code Lit ->
    (let Key (report-key F)
         Mark (cases (element? Key Roots) root (element? Key Live) reachable true unreachable)
         _ (output "body ~A ~A ~A ~A ~S~%" At Bytes N Mark F)
      (if (= Mark unreachable)
          (report-rows Rest Roots Live (+ Code Bytes) (+ Lit N))
          (report-rows Rest Roots Live Code Lit))))

(define bodies
  _ [] C -> (report-rows [[main 0 (position C) 0]] [main] [] 0 0)
  [Roots Live] Starts C ->
    (let Order (append (descending Starts) [[[startup] 0]])
         Rows (spans Order (code.literals C) (position C) 0 [])
      (report-rows Rows [[startup] | Roots] Live 0 0)))

\\ Header counts the bytes before the code. Bare lacks the names.
(define report
  Header C [Roots Graph] Starts Bare Image ->
    (let Layout (code.layout C)
         File (hd Layout)
         Size (shen-jit.bytes-length Image)
         Code (position C)
         Lit (literal-size C)
         Budget (+ Code Lit)
         Names (- Size (shen-jit.bytes-length Bare))
         Pad (- Size (+ Header Budget File Names))
         Label (if (cons? (code.imports C)) "linkage+padding" "padding")
         _ (output "file ~A headers ~A code ~A literals ~A ~A ~A initialized ~A zero-fill ~A names ~A~%"
                   Size Header Code Lit Label Pad File (- (nth 2 Layout) File) Names)
         _ (output "budget ~A remaining ~A~%" Budget (- (code-space C) Lit))
         _ (bodies [Roots (reachable-bodies Roots Graph [])] Starts C)
      (map (/. Row (inlined Row Starts)) Graph)))

\\ Byte spans belong to emitted bodies. Attribute each eliminated
\\ function to its immediate caller, even in a chain of expansions.
(define inlined
  [Caller | Callees] Starts ->
    (map (/. F (if (= [] (assoc F Starts))
                   (output "inlined ~S into ~S~%" F Caller)
                   skip))
         Callees)))
