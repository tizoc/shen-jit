(target "launcher.shen")

\\ Keep the launcher's result tags and the port's entry points unqualified.
(exports [*argv* success error launch-repl show-help unknown-arguments
          shen-jit.exit shen-jit.eval-forms module.load shen-jit.module.command
          shen-jit.module.shenmod? shen-jit.module.quiet-load shen-jit.module.build-command])

\\ Report errors through the kernel before setting the exit status.
(override main)

(define main
  Argv -> (let Result (launch-shen Argv)
               Shown (default-handle-result Result)
            (if (and (cons? Result) (element? (hd Result) [error unknown-arguments]))
                (shen-jit.exit 1)
                Shown)))

\\ Load a module in order with the other deferred eval actions.
(insert-rule-before eval-command-h
  (match ["--quiet" | Rest] Acc -> ...)
  (insert
    [Flag Name | Rest] Acc ->
      (eval-command-h Rest [(freeze (shen-jit.module.command Name)) | Acc])
      where (or (= Flag "-m") (= Flag "--module"))))

\\ A source extension such as defstruct may expand one input to several
\\ forms. Evaluate every form and return the last result.
(override eval-string)

(define eval-string
  Code -> (shen-jit.eval-forms (read-from-string Code)))

(insert-after shen-jit.eval-forms eval-string)

(define shen-jit.eval-forms
  [Form Next | Rest] -> (do (eval Form) (shen-jit.eval-forms [Next | Rest]))
  Forms -> (eval (head Forms)))

\\ Handle build before the unknown-command fallback.
(insert-rule-before launch-shen
  (match [Exe UnknownCommandOrFlag | Args] -> ...)
  (insert
    [Exe "build" | Args] -> (do (shen-jit.module.build-command Args) [success])))

\\ Keep argv and the success result. Plain scripts support source tracking.
(replace-expressions script-command
  (match (quiet-load Script))
  (with (if (shen-jit.module.shenmod? Script)
            (module.load Script)
            (shen-jit.module.quiet-load Script))))

\\ Describe module scripts, build, -m and multi-form evaluation.
(override help-text)

(define help-text
  Exe -> (make-string
"Usage: ~A [--version] [--help] <COMMAND> [<ARGS>]

commands:
    repl
        Launches the interactive REPL.
        Default action if no command is supplied.

    script <FILE> [<ARGS>]
        Runs the script in FILE, or loads the module FILE.shenmod
        describes. *argv* is set to [FILE | ARGS].

    build <FILE.shenmod> [-o <OUTPUT>] [--open | --closed]
          [--keep <FUNCTION>] [--dispatch <CALLER> <FUNCTION>]
        Writes an executable of the module FILE.shenmod describes,
        and those it requires, which runs the module's main. Its
        definitions are sealed unless --open is given. With --closed
        it holds only what main can reach, which cannot evaluate or
        define anything. --keep adds a function, and --dispatch one
        that CALLER calls by a name it computes; give each as often
        as needed.

    eval <ARGS>
        Evaluates expressions and files. ARGS are evaluated from
        left to right and can be a combination of:
            -e, --eval <EXPR>
                Evaluates each form of EXPR and prints the last result.
            -l, --load <FILE>
                Reads and evaluates FILE.
            -m, --module <NAME or FILE.shenmod>
                Loads a module, after those it requires.
            -q, --quiet
                Silences interactive output.
            -s, --set <KEY> <VALUE>
                Evaluates KEY, VALUE and sets as global.
            -r, --repl
                Launches the interactive REPL after evaluating
                all the previous expresions." Exe))
