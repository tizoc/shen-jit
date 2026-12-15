\\ Compiles the lowerer, as one source (build/port/lower.shen, which the Makefile makes
\\ from the lowerer's files), or a port source such as src/port/struct.shen, to KLambda,
\\ as the kernel's make.shen does for kernel sources, so stage 0 can lower it with the
\\ kernel:
\\
\\   HOST script src/lowerer/tokl.shen OUT-FILE SOURCE-FILE

\\ The arities of the port primitives the lowerer calls, so calls to them compile
\\ as direct calls whatever the host knows of them.
(put shen-jit.track arity 2)
(put shen-jit.install arity 1)
(put shen-jit.symbol? arity 1)
(put shen-jit.sealed? arity 1)
(put shen-jit.inline-body arity 1)
(put shen-jit.function arity 1)
(put shen-jit.same? arity 2)
(put shen-jit.fixnum? arity 1)
(put shen-jit.float arity 1)
\\ And those the module loader's build calls, and the struct port's typed helpers.
(put shen-jit.seal arity 1)
(put shen-jit.sealing arity 1)
(put shen-jit.finally arity 2)
(put shen-jit.not-builder arity 1)
(put shen-jit.tagged? arity 2)
(put shen-jit.struct-ref arity 3)
(put shen-jit.property arity 3)
(put shen-jit.save-executable arity 2)
(put shen-jit.save-closed arity 3)
(put shen-jit.run-before-save arity 0)
\\ The composed overrides call across the module boundary. The bootstrap hosts
\\ have different arities for these names, or none at all.
(put shen-jit.exit arity 1)
(put shen-jit.module.command arity 1)
(put shen-jit.module.build-command arity 1)
(put shen-jit.module.shenmod? arity 1)
(put shen-jit.module.quiet-load arity 1)
(put module.load arity 1)
(put shen-jit.module.load-forms arity 3)
(put shen-jit.module.note-datatype arity 1)
\\ Runtime helpers and primitives used by the kernel layer.
(put shen-jit.absvector3 arity 3)
(put shen-jit.append arity 2)
(put shen-jit.arity arity 1)
(put shen-jit.beta-parts arity 4)
(put shen-jit.buffer->list arity 4)
(put shen-jit.builder? arity 0)
(put shen-jit.bytes arity 1)
(put shen-jit.compiled-kl arity 3)
(put shen-jit.decimal arity 2)
(put shen-jit.deref arity 3)
(put shen-jit.deref-pair arity 2)
(put shen-jit.destroy-types arity 1)
(put shen-jit.dict-entries arity 1)
(put shen-jit.dict-find arity 2)
(put shen-jit.dict-put arity 3)
(put shen-jit.dict-remove arity 2)
(put shen-jit.digits arity 1)
(put shen-jit.digits-text arity 2)
(put shen-jit.element? arity 3)
(put shen-jit.filled-vector arity 2)
(put shen-jit.fold-entries arity 3)
(put shen-jit.gc arity 2)
(put shen-jit.hash arity 2)
(put shen-jit.horner arity 2)
(put shen-jit.insert-at arity 5)
(put shen-jit.integer? arity 1)
(put shen-jit.isolate arity 3)
(put shen-jit.lower.toplevel arity 2)
(put shen-jit.make-form arity 2)
(put shen-jit.map-prefix arity 3)
(put shen-jit.mark-toplevel arity 0)
(put shen-jit.module.loading-list arity 0)
(put shen-jit.module.repl-input arity 0)
(put shen-jit.module.report-failure arity 2)
(put shen-jit.new-prolog-vector arity 0)
(put shen-jit.newlines arity 6)
(put shen-jit.newpv arity 2)
(put shen-jit.nonempty-vector? arity 1)
(put shen-jit.number-start? arity 1)
(put shen-jit.on-error arity 2)
(put shen-jit.pvar arity 1)
(put shen-jit.pvar-offset arity 1)
(put shen-jit.pvar? arity 1)
(put shen-jit.quiet? arity 0)
(put shen-jit.read-file arity 2)
(put shen-jit.read-source arity 4)
(put shen-jit.recorded? arity 1)
(put shen-jit.remove-prefix arity 3)
(put shen-jit.repl-read arity 1)
(put shen-jit.reuse-prolog-vector arity 2)
(put shen-jit.set-arity arity 2)
(put shen-jit.skip-line arity 3)
(put shen-jit.skip-whitespace arity 1)
(put shen-jit.string-contents arity 3)
(put shen-jit.symbol-kind arity 1)
(put shen-jit.symbol-run arity 3)
(put shen-jit.symbol-value arity 1)
(put shen-jit.to-return arity 1)
(put shen-jit.trace-text arity 1)
(put shen-jit.typecheck arity 4)
(put shen-jit.u8 arity 2)
(put shen-jit.unified arity 3)
(put shen-jit.unify= arity 4)
(put shen-jit.unify=! arity 4)
(put shen-jit.vector-element arity 1)
(put shen-jit.vector? arity 1)
(put shen-jit.walk-parts arity 4)
(put shen-jit.work-through arity 3)
(put shen-jit.write-bytes arity 4)
\\ And the byte primitives the module loader's paths use.
(put shen-jit.bytes-length arity 1)
(put shen-jit.bytes->string arity 3)
\\ The struct expander calls these from the pinned namespace extension. Older bootstrap
\\ hosts do not know their arities yet; compilation must still make the same direct calls.
(put shen.x.namespaces.register-syntax arity 2)
(put shen.x.namespaces.register-definitions arity 2)
(put shen.x.namespaces.publish arity 2)

\\ Some port sources use namespaces, which the bootstrap hosts' own extension is too old to read.
\\ The kernel's, renamed as check.shen loads it (build/tools/namespaces.shen, from the Makefile),
\\ expands them as read-file reads them.
(set *hush* true)
(load "build/tools/namespaces.shen")
(stage0.namespaces.initialise)
(set *hush* false)

\\ The KLambda is printed with ~R, which would cut lists longer than this to
\\ "... etc": a function with more than 20 clauses would be lost.
(set *maximum-print-sequence-size* 100000)

(define shen-jit.tokl.main
  [_ Out Source] -> (shen-jit.tokl.run Source Out)
  _ -> (simple-error "usage: HOST script src/lowerer/tokl.shen OUT-FILE SOURCE-FILE"))

\\ Reading defprolog also generates variables, before the per-definition reset.
(define shen-jit.tokl.run
  Source Out -> (let _ (set shen.*gensym* 0)
                     Code (map (fn shen-jit.tokl.kl) (read-file Source))
                     Text (shen-jit.tokl.text Code)
                     Write (write-to-file Out Text)
                  (output "~A definitions written to ~A~%" (length Code) Out)))

\\ The compiler names variables with gensym, whose count differs by host. From
\\ zero in each definition, every host names them alike, so that the output does
\\ not depend on it, and a change to one function does not rename the rest.
(define shen-jit.tokl.kl
  [define F | Rules] -> (do (set shen.*gensym* 0) (shen.shendef->kldef F Rules))
  X -> (simple-error (make-string "tokl: unexpected top-level form ~R" X)))

(define shen-jit.tokl.text
  [] -> ""
  [X | Y] -> (@s (make-string "~R~%~%" X) (shen-jit.tokl.text Y)))

(shen-jit.tokl.main (value *argv*))
