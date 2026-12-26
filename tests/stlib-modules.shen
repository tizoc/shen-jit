\\ Which system names a module is read against in an executable with stlib (in-library in
\\ src/port/module.shen), over the modules in tests/modules/stlib/: lib/ stands for the installation's
\\ libraries. Run from the repository's root: shen-jit-stlib eval -l tests/stlib-modules.shen

(set stm.passed 0)
(set stm.failed 0)

(define stm.check
  _ X X -> (set stm.passed (+ 1 (value stm.passed)))
  Name Expected Got -> (do (output "FAIL ~A: expected ~S, got ~S~%" Name Expected Got)
                           (set stm.failed (+ 1 (value stm.failed)))))

(define stm.stlib
  -> [(find (/. X (> X 1)) [1 2 3]) (count 1 [1 2 1]) (trim [1] [1 2 1]) (shen.sysfunc? find)])

(set stm.roots (value shen-jit.*module-roots*))
(set stm.names (external shen))
(set shen-jit.*module-roots* ["tests/modules/stlib/own" "tests/modules/stlib/lib" "tests/modules/stlib/lib"])

(stm.check "stlib's names are recorded" true (element? find (value shen-jit.*added-system-names*)))
(stm.check "and only those" [false false]
  (map (/. X (element? X (value shen-jit.*added-system-names*))) [append stm.added]))

\\ A library requiring another, whose load fails.
(stm.check "a library that fails" "this library fails"
  (trap-error (module.use [fails]) (/. E (error-to-string E))))
(stm.check "read without stlib's names, after what it requires too" [false false] [(value stm.finds) (value stm.fails)])
(stm.check "stlib afterwards" [2 2 [2] true] (stm.stlib))
(stm.check "no name lost" [] (difference (value stm.names) (external shen)))
(stm.check "a name the library added stays" [stm.added] (difference (external shen) (value stm.names)))
(stm.check "the library's own find" [found missing] [(finds.find 2 [1 2]) (finds.find 3 [1 2])])

\\ A library over a program's module, over a library.
(stm.check "modules loaded" [own over-own] (module.use [over-own]))
(stm.check "a program's module reads stlib's names, a library over it does not" [true false]
  [(value stm.own) (value stm.over-own)])
(stm.check "both finds in a program's module" [2 found] (own.both [1 2 3]))
(stm.check "stlib at the end" [2 2 [2] true] (stm.stlib))
(stm.check "each name once" (length (external shen)) (length (union (external shen) [])))

(set shen-jit.*module-roots* (value stm.roots))
(output "~A passed, ~A failed (system names of modules beside stlib)~%" (value stm.passed) (value stm.failed))
(if (= (value stm.failed) 0) true (simple-error "checks of modules beside stlib failed"))
