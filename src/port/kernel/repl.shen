(target "toplevel.shen")

\\ Mark the REPL's handler for backtraces and remember which isolates
\\ belong to this input. Only the REPL's own read exits on EOF.
(override read-evaluate-print)

(define read-evaluate-print
  -> (do (shen-jit.mark-toplevel)
         (set shen-jit.*input-mark* (shen-jit.isolate 14 [] []))
         (let Package (value *package*)
              Line (package-user-input Package (shen-jit.repl-read (stinput)))
              History (update-history)
           (do (shen-jit.module.repl-input)
               (evaluate-lineread Line History (value *tc*))))))

\\ Stop the interrupted input's isolates. A module failure supplies its
\\ own diagnostic in place of the usual trace. An empty mark is the
\\ REPL's own exit, which raises only in an embedded runtime.
(override toplevel-display-exception)

(define toplevel-display-exception
  E -> (simple-error (error-to-string E)) where (= (value shen-jit.*input-mark*) [])
  E -> (let Message (error-to-string E)
         (do (if (= Message "interrupted")
                 (shen-jit.isolate 14 (value shen-jit.*input-mark*) [])
                 skip)
             (pr Message (stoutput))
             (if (shen-jit.module.report-failure Message (stoutput))
                 skip
                 (pr (shen-jit.trace-text Message) (stoutput))))))
