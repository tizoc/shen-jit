\\ Keep port calls and tags unqualified in the composed kernel packages.

(target "core.shen")
(exports [shen-jit.*checked* shen-jit.annotated shen-jit.beta-parts shen-jit.compiled-kl
          shen-jit.defined shen-jit.factorised shen-jit.function shen-jit.module.*library*
          shen-jit.nonempty-vector? shen-jit.recorded? shen-jit.vector?])

(target "declarations.shen")
(exports [update-lambda-table shen *absolute* shen-jit.arity shen-jit.set-arity])

(target "dict.shen")
(exports [shen-jit.dict-entries shen-jit.dict-find shen-jit.dict-put shen-jit.dict-remove
          shen-jit.filled-vector shen-jit.fold-entries shen-jit.quiet?])

(target "load.shen")
(exports [shen-jit.destroy-types shen-jit.module.load-forms shen-jit.module.loading-list
          shen-jit.on-error shen-jit.work-through])

(target "macros.shen")
(exports [char-stream? shen-jit.*free-prolog-vectors* shen-jit.new-prolog-vector
          shen-jit.reuse-prolog-vector shen-jit.walk-parts])

(target "prolog.shen")
(exports [shen-jit.deref shen-jit.deref-pair shen-jit.gc shen-jit.newpv shen-jit.pvar
          shen-jit.pvar-offset shen-jit.pvar? shen-jit.unified shen-jit.unify=
          shen-jit.unify=!])

\\ The bootstrap hosts disagree on which reader helpers are external.
\\ Use the kernel's qualified names on both.
(target "reader.shen")
(exports [shen shen-jit.*exports* shen-jit.*external-symbols* shen-jit.arity
          shen-jit.buffer->list shen-jit.bytes shen-jit.bytes-length shen-jit.decimal
          shen-jit.digits shen-jit.digits-text shen-jit.element? shen-jit.horner
          shen-jit.make-form shen-jit.number-start? shen-jit.read-file
          shen-jit.read-source shen-jit.set-arity shen-jit.skip-line
          shen-jit.skip-whitespace shen-jit.string-contents shen-jit.symbol-run
          shen-jit.symbol-value shen-jit.to-return shen-jit.typecheck shen-jit.u8
          shen.alpha? shen.digit? shen.expt shen.whitespace?])

(target "sequent.shen")
(exports [shen-jit.module.note-datatype])

(target "sys.shen")
(exports [update-lambda-table *absolute* shen-jit.absvector3 shen-jit.append
          shen-jit.builder? shen-jit.dict-find shen-jit.hash shen-jit.integer?
          shen-jit.map-prefix shen-jit.not-builder shen-jit.quiet? shen-jit.remove-signature
          shen-jit.set-arity shen-jit.symbol-kind shen-jit.tagged? shen-jit.vector-element
          shen-jit.vector?])

(target "t-star.shen")
(exports [shen-jit.signature])

(target "toplevel.shen")
(exports [shen-jit.*input-mark* shen-jit.isolate shen-jit.mark-toplevel
          shen-jit.module.repl-input shen-jit.module.report-failure shen-jit.repl-read
          shen-jit.trace-text skip])

(target "track.shen")
(exports [shen-jit.install shen-jit.lower.toplevel shen-jit.remove-prefix shen-jit.track
          shen-jit.track-body shen-jit.track-depth shen-jit.track-exit
          shen-jit.track-wrapper])

(target "types.shen")
(exports [shen-jit.add-signature])

(target "writer.shen")
(exports [shen-jit.bytes-length shen-jit.insert-at shen-jit.newlines
          shen-jit.write-bytes])
