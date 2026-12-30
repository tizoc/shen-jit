#!/bin/sh
# Command-line tests: what the REPL, eval and script print. Each check looks
# for a line in the output. Usage: tests/cli.sh path/to/shen-jit
SHEN=$1
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
# A native Windows program knows C:/..., not MSYS2's /tmp.
# Its kill ends a native program instead of interrupting it: a console is
# needed to send one a Ctrl-C, so tests/ctrlc_windows.py does that. There is
# no profiler there either.
posix=yes
if command -v cygpath > /dev/null; then dir=$(cygpath -m "$dir"); posix=no; fi
pass=0
fail=0

check() { # name, file with the output, the expected line
    if grep -qxF -- "$3" "$2"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL $1: no line \"$3\" in:"
        sed 's/^/    /' "$2"
    fi
}

followed() { # name, file, a line, and what the next line must not start with
    if awk -v line="$3" -v next_="$4" 'found { exit index($0, next_) == 1 ? 0 : 1 } $0 == line { found = 1 } END { if (!found) exit 0 }' "$2"; then
        fail=$((fail + 1))
        echo "FAIL $1: \"$3\" missing, or followed by \"$4\""
    else
        pass=$((pass + 1))
    fi
}

contains() { # name, file, text that some line must contain
    if grep -qF -- "$3" "$2"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        echo "FAIL $1: no \"$3\" in:"
        sed 's/^/    /' "$2"
    fi
}

absent() { # name, file, a line that must not be there
    if grep -qF -- "$3" "$2"; then
        fail=$((fail + 1))
        echo "FAIL $1: unexpected \"$3\" in:"
        sed 's/^/    /' "$2"
    else
        pass=$((pass + 1))
    fi
}

# Arity and call counts accept 255. A closure can hold 4096 captures.
cat > "$dir/counts.shen" <<'SHEN'
(define load-code Arity Instructions ->
  (output "~A~%" (trap-error (do (shen-jit.install [code f Arity 258 [] Instructions []]) loaded)
                              (/. E (error-to-string E)))))
(load-code 255 [[tail-call 0 f 255]])
(load-code 256 [[return 2]])
(load-code 0 [[tail-call 0 f 256]])
(load-code 0 [[entry 256 0] [label 0] [return 2]])

(define capture-slots
  0 Slots -> Slots
  N Slots -> (capture-slots (- N 1) [2 | Slots]))
(define capture-result Count Index ->
  (trap-error
    (let Slots (capture-slots (- Count 1) [3])
         Body [code lambda 1 4 [] [[capture 3 Index] [return 3]] []]
         Make (shen-jit.install [code make-wide-closure 2 5 []
                                  [[closure 4 0 | Slots] [return 4]] [Body]])
         Closure (Make 1 42)
      (Closure 0))
    (/. E (error-to-string E))))
(output "last capture: ~A~%" (capture-result 4096 4095))
(output "~A~%" (capture-result 4097 4096))
(output "~A~%" (capture-result 4097 4095))
SHEN
"$SHEN" script "$dir/counts.shen" > "$dir/counts.out" 2>&1
check count-255 "$dir/counts.out" "loaded"
check function-arity-limit "$dir/counts.out" "function has more than 255 parameters"
check call-argument-limit "$dir/counts.out" "call has more than 255 arguments"
check entry-arity-limit "$dir/counts.out" "entry has more than 255 parameters"
check capture-4095 "$dir/counts.out" "last capture: 42"
check capture-index-limit "$dir/counts.out" "capture index exceeds 4095"
check capture-count-limit "$dir/counts.out" "closure has more than 4096 captures"

# A wide lambda gets its captures through a freeze. Repeated references use
# their original slots across both closures.
awk 'BEGIN {
    print "(define wide-closure Base ->"
    print "  (let"
    for (i = 1; i <= 257; i++) printf "    C%d (+ Base %d)\n", i, i
    printf "    (freeze (/. Ignored [C257 C257 "
    for (i = 256; i >= 1; i--) printf "C%d ", i
    print "C257 C129 C1]))))"
    printf "(output \"wide closure: ~A~%%\" (= ((thaw (wide-closure 0)) 0) [257 257 "
    for (i = 256; i >= 1; i--) printf "%d ", i
    print "257 129 1]))"
}' > "$dir/wide-closure.shen"
"$SHEN" script "$dir/wide-closure.shen" > "$dir/wide-closure.out" 2>&1
check wide-capture-order "$dir/wide-closure.out" "wide closure: true"

# Backtraces at the REPL: the frames of an error that reaches the top level,
# innermost first, a run of one name on one line, and none for an error the
# program catches.
cat > "$dir/repl.in" <<'EOF'
(define f X -> (+ 1 (g X)))
(define g X -> (+ (hd X) 1))
(f 5)
(define r 0 -> (hd 0) N -> (+ 1 (r (- N 1))))
(r 50)
(trap-error (f 5) (/. E caught))
(define again X -> (trap-error (hd X) (/. E (simple-error (cn "again: " (error-to-string E))))))
(define outer X -> (+ 1 (again X)))
(outer 5)
(define ma 0 -> (hd 0) N -> (+ 1 (mb (- N 1))))
(define mb N -> (+ 1 (ma N)))
(ma 40)
(define k -> (shen-jit.backtrace))
(define kk -> [(k)])
(kk)
EOF
"$SHEN" < "$dir/repl.in" > "$dir/repl.out" 2>&1
check repl-chain "$dir/repl.out" "  in g"
check repl-chain-outer "$dir/repl.out" "  in f"
check repl-run "$dir/repl.out" "  in r (51 times)"
followed repl-caught "$dir/repl.out" "(5-) caught" "  in"
check repl-reraise "$dir/repl.out" "  in again"
check repl-reraise-outer "$dir/repl.out" "  in outer"
check repl-limit "$dir/repl.out" "  ... 57 more"
check repl-backtrace "$dir/repl.out" "(14-) [[k kk]]"
absent repl-machinery "$dir/repl.out" "in shen.loop"

# With typechecking on, the kernel runs the input inside its own handlers
# and raises errors again: the trace is still that of the running code, and
# a type error, which no running code raised, has none. An error raised in a
# kernel function shows its frame.
cat > "$dir/tc.in" <<'EOF'
(tc +)
(define g {number --> number} X -> (+ X (/ 1 0)))
(define f {number --> number} X -> (+ 1 (g X)))
(f 5)
(f a)
(tc -)
(define u X -> (+ 1 (nth X [1 2])))
(u 10)
EOF
"$SHEN" < "$dir/tc.in" > "$dir/tc.out" 2>&1
check tc-chain "$dir/tc.out" "  in g"
check tc-chain-outer "$dir/tc.out" "  in f"
followed tc-type-error "$dir/tc.out" "(4+) type error" "  in"
check kernel-frame "$dir/tc.out" "  in nth"
check kernel-frame-caller "$dir/tc.out" "  in u"

# Uncaught errors in eval and script: the trace follows the message on
# stderr, and the exit status is 1.
"$SHEN" eval -e '(define g X -> (+ (hd X) 1))' -e '(define f X -> (+ 1 (g X)))' -e '(f 5)' \
    > "$dir/eval.out" 2>&1
echo "status $?" >> "$dir/eval.out"
check eval-message "$dir/eval.out" "shen-jit: uncaught error: hd: 5 is not a pair"
check eval-chain "$dir/eval.out" "  in g"
check eval-chain-outer "$dir/eval.out" "  in f"
check eval-status "$dir/eval.out" "status 1"

# A type error in a checked file: where it is follows the kernel's message, on stderr from the
# launcher (lib/type-errors.shen), and in the REPL. A program that catches it sees the message alone.
printf '(define fine\n  {number --> number}\n  X -> (+ X 1))\n\n(define bad\n  {number --> number}\n  X -> (+ X "oops"))\n' \
    > "$dir/bad.shen"
"$SHEN" eval -e '(tc +)' -l "$dir/bad.shen" > "$dir/type-error.out" 2>&1
echo "status $?" >> "$dir/type-error.out"
check type-error-message "$dir/type-error.out" "shen-jit: uncaught error: type error in rule 1 of bad"
contains type-error-place "$dir/type-error.out" "bad.shen:7:13 [98,104) Expected number, found a string literal."
check type-error-argument "$dir/type-error.out" "    Argument 2 of + requires number."
check type-error-status "$dir/type-error.out" "status 1"
printf '(tc +)\n(load "%s")\n' "$dir/bad.shen" | "$SHEN" > "$dir/type-error-repl.out" 2>&1
contains type-error-repl "$dir/type-error-repl.out" "bad.shen:7:13 [98,104) Expected number, found a string literal."
"$SHEN" eval -e '(tc +)' -e "(trap-error (load \"$dir/bad.shen\") (/. E (output \"caught ~A\" (error-to-string E))))" \
    > "$dir/type-error-caught.out" 2>&1
contains type-error-caught "$dir/type-error-caught.out" "caught type error in rule 1 of bad"
absent type-error-caught-place "$dir/type-error-caught.out" "  @ "
# A type error comes from the checker, not running code: no backtrace follows its place, from the
# launcher or the REPL. An error that a checked file's form raises as it runs keeps its own, through
# the handlers that clean up after the load (shen-jit.finally).
"$SHEN" eval -e '(tc +)' -e "(load \"$dir/bad.shen\")" > "$dir/type-error-eval.out" 2>&1
check type-error-eval-place "$dir/type-error-eval.out" "    Argument 2 of + requires number."
absent type-error-eval-trace "$dir/type-error-eval.out" "  in "
printf '(define g\n  {number --> number}\n  X -> (+ X (/ 1 0)))\n(g 1)\n' > "$dir/raises.shen"
printf '(tc +)\n(load "%s")\n(load "%s")\n' "$dir/bad.shen" "$dir/raises.shen" | "$SHEN" > "$dir/load-trace.out" 2>&1
followed type-error-repl-trace "$dir/load-trace.out" "    Argument 2 of + requires number." "  in"
followed checked-load-trace "$dir/load-trace.out" "division by zero" "  in shen-jit"
check checked-load-frame "$dir/load-trace.out" "  in g"
# What the REPL read is placed too, by quoting the culprit. An atom written at the top level has no
# place, so it gets the message alone: no partial function in the locator, whose prompt would read
# the next input as its answer.
printf '(tc +)\n(+ 1 "a")\n1 : string\n(+ 1 2)\n' | "$SHEN" > "$dir/type-error-input.out" 2>&1
check type-error-input "$dir/type-error-input.out" '  at "a" in (+ 1 "a"): Expected number, found a string literal.'
check type-error-input-top "$dir/type-error-input.out" "(2+) type error"
absent type-error-input-partial "$dir/type-error-input.out" "partial function"
contains type-error-input-next "$dir/type-error-input.out" "3 : number"
"$SHEN" --seal eval -e '(define g X -> (+ (hd X) 1))' -e '(define f X -> (+ 1 (g X)))' -e '(f 5)' \
    > "$dir/sealed.out" 2>&1
check sealed-chain "$dir/sealed.out" "  in g"
check sealed-chain-outer "$dir/sealed.out" "  in f"
# The predicate and branch may fuse. An inline span ending between them
# must be gone at the error, while both enclosing spans remain.
"$SHEN" eval -e '(shen-jit.install [defun span-test
    [code span-test 1 4 []
      [[inline span-outer 7] [inline span-inner 4] [inline span-test-only 1]
       [prim 3 number? 2] [jump-if-false 3 0] [prim 3 hd 2]
       [label 0] [return 2]] []]])' -e '(span-test 1)' > "$dir/spans" 2>&1
check span-inner "$dir/spans" "  in span-inner"
check span-outer "$dir/spans" "  in span-outer"
absent span-ended "$dir/spans" "  in span-test-only"
# Live origins require neither a source index nor a parser installation.
echo '(define origin-inner X -> (hd X))' > "$dir/inner.shen"
echo '(define origin-outer X -> (+ 1 (origin-inner X)))' > "$dir/outer.shen"
(
    unset SHEN_JIT_TRACE_SOURCES
    "$SHEN" eval -l "$dir/inner.shen" -l "$dir/outer.shen" -e '(origin-outer 1)'
) > /dev/null 2> "$dir/plain"
check origin-off "$dir/plain" '  in origin-inner'
check origin-outer-off "$dir/plain" '  in origin-outer'
SHEN_JIT_TRACE_SOURCES=1 "$SHEN" --seal eval -l "$dir/inner.shen" -l "$dir/outer.shen" \
    -e '(origin-outer 1)' > /dev/null 2> "$dir/origins"
check origin-inline "$dir/origins" "  in origin-inner @ $dir/inner.shen"
check origin-loaded "$dir/origins" "  in origin-outer @ $dir/outer.shen"
echo '(define origin-typed { number --> number } X -> (simple-error "bad"))' > "$dir/typed file.shen"
echo '(shen.module (version 1) (name origin-typed) (sources tc+ "typed file.shen"))' > "$dir/origin-typed.shenmod"
SHEN_JIT_TRACE_SOURCES=1 "$SHEN" eval -m "$dir/origin-typed.shenmod" -e '(origin-typed 1)' \
    > /dev/null 2> "$dir/origins"
check origin-checked "$dir/origins" "  in origin-typed @ $dir/typed file.shen"
echo "(define same N -> (do (load \"$dir/second.shen\") (+ 1 (same 0))))" > "$dir/first.shen"
echo '(define same N -> (simple-error "new"))' > "$dir/second.shen"
SHEN_JIT_TRACE_SOURCES=1 "$SHEN" eval -l "$dir/first.shen" -e '(same 1)' \
    > /dev/null 2> "$dir/origins"
check origin-new "$dir/origins" "  in same @ $dir/second.shen"
check origin-active "$dir/origins" "  in same @ $dir/first.shen"

# A negated test is a test of its argument with the branches swapped: a value that is no Boolean
# still raises as not raised it, with not's frame.
"$SHEN" eval -e '(define cli-not X -> (if (not X) a b))' -e '(cli-not 5)' > "$dir/not.out" 2>&1
check not-message "$dir/not.out" "shen-jit: uncaught error: 5 is not a boolean"
check not-frame "$dir/not.out" "  in not"
check not-frame-caller "$dir/not.out" "  in cli-not"
"$SHEN" eval -e '(define cli-and-not A X -> (if (and A (not X)) a b))' -e '(cli-and-not true 5)' > "$dir/and-not.out" 2>&1
check and-not-message "$dir/and-not.out" "shen-jit: uncaught error: 5 is not a boolean"
check and-not-frame "$dir/and-not.out" "  in not"
# A call of a function defined later, which the kernel writes one argument at a time, when the
# function takes fewer arguments than the call gives: its lambda form, applied after all the
# arguments are evaluated (docs/semantics.md).
"$SHEN" eval -e '(define cli-one-caller A -> (cli-one A (do (set cli-log [second | (value cli-log)]) 2)))' \
    -e '(define cli-one A -> (do (set cli-log [applied | (value cli-log)]) (/. B [B A])))' \
    -e '(set cli-log [])' -e '(cli-one-caller 1)' -e '(value cli-log)' > "$dir/fewer.out" 2>&1
check fewer-result "$dir/fewer.out" "[2 1]"
check fewer-order "$dir/fewer.out" "[applied second]"

# A lambda passed to a small sealed function that applies it runs in place, with no closure: the
# arguments' effects keep their order, a variable it captures keeps its value, and a lambda applied
# twice is applied twice.
"$SHEN" --seal eval -e '(define cli-then X F -> (F X))' -e '(define cli-twice X F -> (F (F X)))' \
    -e '(define cli-order -> (cli-then (do (set *cli-seen* [a]) 1) (/. Y (do (set *cli-seen* [b | (value *cli-seen*)]) (+ Y 1)))))' \
    -e '(define cli-add X -> (cli-then 1 (/. Y (+ X Y))))' \
    -e '(output "lambda-arg ~A ~A ~A ~A~%" (cli-order) (value *cli-seen*) (cli-add 4) (cli-twice 1 (/. Y (* Y 3))))' \
    > "$dir/lambda-arg.out" 2>&1
check lambda-arg "$dir/lambda-arg.out" "lambda-arg 2 [b a] 5 9"

# Small sealed functions that call each other, in tail position or where their errors' messages
# are made: neither is contained, as a message inlines no body that calls, so inlining either ends.
cat > "$dir/contained.shen" <<'SHEN'
(define cli-ef X -> (if (string? X) X (simple-error (cn "ef " (cli-eg "x")))))
(define cli-eg X -> (if (string? X) X (simple-error (cn "eg " (cli-ef "y")))))
(define cli-eh X -> (@s (cli-eg X) "!"))
(define cli-even? N -> (if (= N 0) true (cli-odd? (- N 1))))
(define cli-odd? N -> (if (= N 0) false (cli-even? (- N 1))))
(define cli-parity N -> (if (cli-even? N) even odd))
(output "contained ~A ~A ~A ~A~%" (cli-eh "a") (trap-error (cli-eh 1) (/. E (error-to-string E)))
        (cli-parity 10) (cli-parity 7))
SHEN
"$SHEN" --seal eval -l "$dir/contained.shen" > "$dir/contained.out" 2>&1
check contained "$dir/contained.out" "contained a! eg y even odd"
# Two that are contained, as each calls the other only on its way to a raise, outside its message,
# and two that are primitives and each other: neither inlines inside itself.
cat > "$dir/each-other.shen" <<'SHEN'
(define cli-ei X -> (if (> X 0) X (do (cli-ej X) (simple-error "ei"))))
(define cli-ej X -> (cli-ei (- X 1)))
(define cli-ek X -> (cli-el (tl X)))
(define cli-el X -> (cli-ek (tl X)))
(define cli-em X -> [(cli-ej X) (trap-error (cli-ek [1 2 3]) (/. E ended))])
(output "each-other ~A ~A~%" (cli-em 2) (map (/. F (tl (tl (shen-jit.inline-body F)))) [cli-ei cli-ej]))
SHEN
"$SHEN" --seal eval -l "$dir/each-other.shen" > "$dir/each-other.out" 2>&1
check each-other "$dir/each-other.out" "each-other [1 ended] [[contained] [contained]]"

# Functions the kernel did not know when compiling a call, such as one
# defined later at the top level, are called through fn: by name when the
# arity matches, with currying and fn's error otherwise.
"$SHEN" eval -e '(define fa X -> (fb X))' -e '(define fb X -> (+ X 1))' -e '(fa 1)' \
    -e '(define fc X -> (fd X))' -e '(define fd X Y -> [X Y])' -e '((fc 1) 2)' \
    -e '(define fe X -> (fk X 2))' -e '(define fk X -> (/. Y [k X Y]))' -e '(fe 1)' \
    -e '(define fx X -> (fundef X))' -e '(trap-error (fx 1) (/. E (error-to-string E)))' \
    -e '(define fb X Y -> [b X Y])' -e '((fa 1) 2)' > "$dir/fn.out" 2>&1
check fn-forward "$dir/fn.out" "2"
check fn-partial "$dir/fn.out" "[1 2]"
check fn-over "$dir/fn.out" "[k 1 2]"
check fn-undefined "$dir/fn.out" "fn: fundef is undefined"
check fn-redefined "$dir/fn.out" "[b 1 2]"
# A message that ends with a newline, as some of the kernel's do, has its
# trace on the next line.
"$SHEN" eval -e '(ps map)' > "$dir/eval-nl.out" 2>&1
sed -n '/^shen-jit: uncaught error: map not found\.$/{n;p;}' "$dir/eval-nl.out" > "$dir/eval-nl.next"
check eval-newline "$dir/eval-nl.next" "  in ps"

# -e and -s evaluate every form that their text reads as, and take the last
# value: defstruct is read as several definitions.
"$SHEN" eval -e '(defstruct cli-point x y)' -e '(cli-point.y (cli-point.make 3 41))' \
    -e '(set *cli-a* 1) (+ (value *cli-a*) 41)' -s '*cli-b*' '(set *cli-c* 5) (+ (value *cli-c*) 38)' \
    -e '(value *cli-b*)' > "$dir/eval-forms.out" 2>&1
echo "status $?" >> "$dir/eval-forms.out"
check eval-defstruct "$dir/eval-forms.out" "41"
check eval-last-value "$dir/eval-forms.out" "42"
check eval-set-forms "$dir/eval-forms.out" "43"
check eval-forms-status "$dir/eval-forms.out" "status 0"

printf '(define g X -> (+ (hd X) 1))\n(define f X -> (+ 1 (g X)))\n(f 5)\n' > "$dir/script.shen"
"$SHEN" script "$dir/script.shen" > "$dir/script.out" 2>&1
echo "status $?" >> "$dir/script.out"
check script-chain "$dir/script.out" "  in g"
check script-status "$dir/script.out" "status 1"

# Errors name the value they are about.
cat > "$dir/msg.in" <<'EOF'
(define test X Y -> (+ X Y))
(test 1 "A")
(test 1 [a b])
(define u X -> (undefined-u X))
(u 1)
EOF
"$SHEN" < "$dir/msg.in" > "$dir/msg.out" 2>&1
check msg-string "$dir/msg.out" '(1-) "A" is not a number'
check msg-list "$dir/msg.out" "(2-) [a b] is not a number"
check msg-undefined "$dir/msg.out" "(4-) fn: undefined-u is undefined"

# A cons run lowered into one slot, in a loop whose argument is computed in
# place from its own slot, across collections, and a long literal.
cat > "$dir/run.shen" <<'SHEN'
(define grow 0 Y -> Y N Y -> (grow (- N 1) (cons a (cons b Y))))
(define mixed 0 Y -> Y N Y -> (mixed (- N 1) (cons a (cons (length Y) Y))))
(define keep Y -> (let X (cons a (cons b Y)) [X Y]))
(output "~A ~A ~A ~A~%" (length (grow 200000 [])) (hd (tl (grow 2 [q]))) (hd (tl (mixed 2 [q]))) (keep [q]))
SHEN
"$SHEN" script "$dir/run.shen" > "$dir/run.out" 2>&1
check cons-run-one-slot "$dir/run.out" "400000 b 3 [[a b q] [q]]"
awk 'BEGIN { printf "(define big -> ["; for (i = 1; i <= 5000; i++) printf "%d ", i; print "])"
    print "(define total [] -> 0 [X | Xs] -> (+ X (total Xs)))"
    print "(output \"~A ~A ~A~%\" (hd (big)) (length (big)) (total (big)))" }' > "$dir/literal.shen"
"$SHEN" script "$dir/literal.shen" > "$dir/literal.out" 2>&1
check long-literal "$dir/literal.out" "1 5000 12502500"

# A c#N; escape past a byte is UTF-8, in source and from a string. Compare
# byte values as ASCII so the check does not depend on grep's text encoding.
cat > "$dir/escape.shen" <<'SHEN'
(output "~A~%" (shen.str->bytes "c#955;c#128512;"))
(let Quoted (cn (n->string 34) (cn "c#233;c#955;" (n->string 34)))
  (output "~A~%" (shen.str->bytes (hd (read-from-string Quoted)))))
SHEN
"$SHEN" script "$dir/escape.shen" > "$dir/escape.out" 2>&1
check escape-source "$dir/escape.out" "[206 187 240 159 152 128]"
check escape-read-from-string "$dir/escape.out" "[233 206 187]"

# Deep non-tail recursion grows the stack many times; the first argument,
# passed in a register as well as in its slot, must survive each growth.
printf '(define mk 0 Acc -> Acc N Acc -> (mk (- N 1) [N | Acc]))\n(define deep [] -> 0 [_ | Xs] -> (+ 1 (deep Xs)))\n(output "~A ~A~%%" (deep (mk 300000 [])) (length (append (mk 300000 []) [a])))\n' \
    > "$dir/deep.shen"
"$SHEN" script "$dir/deep.shen" > "$dir/deep.out" 2>&1
check deep-recursion "$dir/deep.out" "300000 300001"

# A literal past the fixnum range is the nearest float, which adding up its digits in
# doubles is not, and the largest fixnum and 1e18 stay integers.
cat > "$dir/big.shen" <<'EOF'
(output "~A ~A ~A~%" 2305843009213693951 2305843009213693952 -2305843009213693952)
(output "~A ~A~%" 123456789012345678901234567890 1e18)
(output "~A ~A ~A ~A~%" 1e100 1e308 1.5e300 1.7976931348623157e308)
(output "~A ~A~%" 1e309 -1e300)
(output "~A~%" (= -2305843009213693952 (- -2305843009213693951 1)))
EOF
"$SHEN" script "$dir/big.shen" > "$dir/big.out" 2>&1 < /dev/null
check literal-past-fixnum "$dir/big.out" "2305843009213693951 2.305843009213694e18 -2.305843009213694e18"
check literal-many-digits "$dir/big.out" "1.2345678901234568e29 1000000000000000000"
check literal-exponent "$dir/big.out" "1e100 1e308 1.5e300 1.7976931348623157e308"
check literal-infinite "$dir/big.out" "+inf.0 -1e300"
check literal-smallest-fixnum "$dir/big.out" "true"

if [ "$posix" = yes ]; then
# Ctrl-C at the REPL stops a loop that
# makes no calls, even one inside the program's own trap-error, and the REPL
# goes on; sealed, the loop jumps straight to its own body. The REPL installs
# its handler when it starts, so the signal waits for the first prompt's
# output.
printf '(define spin N -> (spin (+ N 1)))\n(trap-error (spin 0) (/. E caught))\n(+ 1 2)\n' > "$dir/int.in"
for seal in "" --seal; do
    "$SHEN" $seal < "$dir/int.in" > "$dir/int.out" 2>&1 &
    pid=$!
    n=0
    while ! grep -q "(fn spin)" "$dir/int.out" && [ $n -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    sleep 0.25
    n=0
    while kill -0 $pid 2>/dev/null && ! grep -q interrupted "$dir/int.out" && [ $n -lt 40 ]; do
        kill -INT $pid 2>/dev/null
        sleep 0.25
        n=$((n + 1))
    done
    n=0
    while kill -0 $pid 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null
    check "interrupt$seal" "$dir/int.out" "(1-) interrupted"
    check "interrupt-continues$seal" "$dir/int.out" "(2-) 3"
done
# Two functions that call each other in tail position and nothing else,
# each too large to inline into the other, see the interrupt at their entry
# checks. Loaded from a file, both calls are direct: ping does not call
# pong through fn, as it would if it were defined at the REPL before it.
printf '(define ping N -> (if (= N -1) (ping 0) (pong (+ N 1))))\n(define pong N -> (if (= N -1) (pong 0) (ping (+ N 1))))\n' > "$dir/pingpong.shen"
printf '(load "%s")\n(trap-error (ping 0) (/. E caught))\n(+ 1 2)\n' "$dir/pingpong.shen" > "$dir/int2.in"
for seal in "" --seal; do
    "$SHEN" $seal < "$dir/int2.in" > "$dir/int2.out" 2>&1 &
    pid=$!
    n=0
    while ! grep -q "loaded" "$dir/int2.out" && [ $n -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    sleep 0.25
    n=0
    while kill -0 $pid 2>/dev/null && ! grep -q interrupted "$dir/int2.out" && [ $n -lt 40 ]; do
        kill -INT $pid 2>/dev/null
        sleep 0.25
        n=$((n + 1))
    done
    n=0
    while kill -0 $pid 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null
    check "interrupt-tail-calls$seal" "$dir/int2.out" "(1-) interrupted"
    check "interrupt-tail-calls-continue$seal" "$dir/int2.out" "(2-) 3"
done
fi
# A sealed loop that tests its argument against a number.
"$SHEN" --seal eval -e '(define sum-to 0 A -> A N A -> (sum-to (- N 1) (+ A N)))' -e '(sum-to 100000 0)' \
    > "$dir/sealed-loop.out" 2>&1
check sealed-loop "$dir/sealed-loop.out" "5000050000"
# A sealed call to a function not defined yet binds at its first call, to what it finds then, though
# a later load bound its own call to a definition since unsealed and replaced, as after a failed
# module load. The handlers keep the target from being inlined.
"$SHEN" eval -e '(shen-jit.seal +)' \
    -e '(eval-kl [defun cli-fa [X] [trap-error [cons a [cli-target X]] [lambda E e]]])' \
    -e '(eval-kl [defun cli-target [X] [trap-error v1 [lambda E e]]])' \
    -e '(eval-kl [defun cli-fb [X] [trap-error [cons b [cli-target X]] [lambda E e]]])' \
    -e '(eval-kl [shen-jit.sealing cli-target])' \
    -e '(eval-kl [defun cli-target [X] [trap-error v2 [lambda E e]]])' \
    -e '(output "forward-sealed ~A~%" (eval-kl [cons [cli-fa 0] [cli-fb 0]]))' > "$dir/forward-sealed.out" 2>&1
check forward-sealed "$dir/forward-sealed.out" "forward-sealed [[a | v2] b | v1]"

# Saving an image: what eval defines
# loads with the kernel, an image saved from a saved image keeps both, and
# sealed definitions stay sealed.
"$SHEN" --save "$dir/app.img" eval -e '(define triple X -> (* 3 X))' > /dev/null 2>&1
SHEN_JIT_IMAGE="$dir/app.img" "$SHEN" eval -e '(output "~A~%" (triple 14))' > "$dir/save.out" 2>&1
check save-load "$dir/save.out" "42"
# Code that compiled before the global it reads was set, in an image saved before it was.
"$SHEN" --save "$dir/late.img" eval -e '(define late X -> (trap-error (value *late*) (/. E X)))' \
  -e '(late 1)' > /dev/null 2>&1
SHEN_JIT_IMAGE="$dir/late.img" "$SHEN" eval \
  -e '(let A (late 2) _ (set *late* 3) (output "~A ~A~%" A (late 4)))' > "$dir/late.out" 2>&1
check save-late-global "$dir/late.out" "2 3"
SHEN_JIT_IMAGE="$dir/app.img" "$SHEN" --seal --save "$dir/app2.img" \
    eval -e '(define quad X -> (* 4 (triple X)))' > /dev/null 2>&1
SHEN_JIT_IMAGE="$dir/app2.img" "$SHEN" eval -e '(output "~A ~A~%" (triple 2) (quad 2))' > "$dir/save2.out" 2>&1
check save-again "$dir/save2.out" "6 24"
SHEN_JIT_IMAGE="$dir/app2.img" "$SHEN" eval -e '(define quad X -> X)' > "$dir/save3.out" 2>&1
check save-sealed "$dir/save3.out" "shen-jit: uncaught error: quad is sealed and cannot be redefined"
# Reinstalling a leaf keeps the old procedure callable and invalidates
# inlined callers. A saved image must retain both procedures and bodies.
"$SHEN" --save "$dir/reinstall.img" eval \
    -e '(define plus3 X -> (+ X 3))' -e '(define via-plus3 X -> (plus3 X))' \
    -e '(set *first-result* (via-plus3 5))' -e '(set *old-plus3* (shen-jit.function plus3))' \
    -e '(set *old-body* (shen-jit.inline-body plus3))' -e '(define plus3 X -> (+ X 3))' \
    -e '(set *new-plus3* (shen-jit.function plus3))' -e '(set *new-body* (shen-jit.inline-body plus3))' \
    -e '(define plus3 X -> (+ X 5))' > /dev/null 2>&1
SHEN_JIT_IMAGE="$dir/reinstall.img" "$SHEN" eval \
    -e '(output "~A~%" [(value *first-result*) (via-plus3 5) ((value *old-plus3*) 5) ((value *new-plus3*) 5)
          (shen-jit.same? (value *old-plus3*) (value *new-plus3*)) (shen-jit.same? (value *old-body*) (value *new-body*))])' \
    > "$dir/reinstall.out" 2>&1
check save-reinstall "$dir/reinstall.out" "[8 10 8 8 false false]"
# A lambda that captures nothing is made once, with its definition, and stays one closure in an image.
"$SHEN" --save "$dir/lambda.img" eval -e '(define lam _ -> (/. X [X]))' \
    -e '(define same-twice F -> (shen-jit.same? (F 1) (F 2)))' > /dev/null 2>&1
SHEN_JIT_GC_STRESS=1 SHEN_JIT_IMAGE="$dir/lambda.img" "$SHEN" eval \
    -e '(output "~A ~A~%" (same-twice (function lam)) ((lam 0) 5))' > "$dir/save-lambda.out" 2>&1
check save-lambda "$dir/save-lambda.out" "true [5]"

# Modules (docs/modules.md): -m takes a name, looked for under SHEN_JIT_PATH's directories and then
# the installation's lib/, beside a copied executable here, or a descriptor's path; a saved image
# keeps what it loaded. tests/modules.shen checks the loader itself.
SHEN_JIT_PATH="$PWD/tests/modules" "$SHEN" eval -m a -e '(output "~A~%" (mod-a 2))' > "$dir/mod.out" 2>&1
check module-by-name "$dir/mod.out" "23"
"$SHEN" eval -m tests/modules/a.shenmod -e '(output "~A~%" (module.loaded))' > "$dir/mod2.out" 2>&1
check module-by-path "$dir/mod2.out" "[b c/d a]"
mkdir -p "$dir/installed/lib"
cp "$SHEN" "$dir/installed/"
printf '(shen.module (version 1) (name here) (sources tc- "here.shen"))\n' > "$dir/installed/lib/here.shenmod"
printf '(define here-f -> found)\n' > "$dir/installed/lib/here.shen"
"$dir/installed/$(basename "$SHEN")" eval -m here -e '(output "~A~%" (here-f))' > "$dir/mod3.out" 2>&1
check module-installed "$dir/mod3.out" "found"
"$SHEN" --save "$dir/modules.img" eval -m tests/modules/b.shenmod > /dev/null 2>&1
SHEN_JIT_IMAGE="$dir/modules.img" "$SHEN" eval -e '(output "~A~%" (module.loaded))' > "$dir/mod4.out" 2>&1
check module-saved "$dir/mod4.out" "[b]"
"$SHEN" --help > "$dir/help.out" 2>&1
check module-help "$dir/help.out" "            -m, --module <NAME or FILE.shenmod>"
"$SHEN" eval -m nowhere > "$dir/mod5.out" 2>&1
contains module-missing "$dir/mod5.out" "module: no nowhere.shenmod in"
printf '(shen.module (version 1) (name args) (requires b) (sources tc- "args.shen"))\n' > "$dir/args.shenmod"
printf '(define args-f -> (tl (value *argv*)))\n(output "args ~S ~A~%%" (args-f) (mod-b 1))\n' > "$dir/args.shen"
SHEN_JIT_PATH="$PWD/tests/modules" "$SHEN" script "$dir/args.shenmod" one two > "$dir/mod6.out" 2>&1
check module-script "$dir/mod6.out" 'args ["one" "two"] 10'
absent module-script-quiet "$dir/mod6.out" "(fn args-f)"

# Checked module sources still run and warn, but their inferred types stay quiet.
cat > "$dir/quiet.shen" <<'EOF'
(define quiet-f {number --> number}
  N -> N)
(output "module output ~A~%" (quiet-f 42))
EOF
printf '(shen.module (version 1) (name quiet) (sources tc+ "quiet.shen"))\n' > "$dir/quiet.shenmod"
printf '(shen.module (version 1) (name quiet-user) (requires quiet) (sources tc- "quiet-user.shen"))\n' > "$dir/quiet-user.shenmod"
printf '(output "dependency result ~A~%%" (quiet-f 3))\n' > "$dir/quiet-user.shen"
"$SHEN" eval -e '(declare quiet-f [string --> string])' -m "$dir/quiet.shenmod" > "$dir/quiet.out" 2>&1
check module-explicit-output "$dir/quiet.out" "module output 42"
check module-type-warning "$dir/quiet.out" "warning: changing the type of quiet-f may create errors"
absent module-no-type-report "$dir/quiet.out" "(fn quiet-f)"
absent module-no-inference-report "$dir/quiet.out" "typechecked in"
absent module-no-timing-report "$dir/quiet.out" "run time:"
"$SHEN" eval -m "$dir/quiet-user.shenmod" > "$dir/quiet-user.out" 2>&1
check module-dependency-output "$dir/quiet-user.out" "module output 42"
check module-dependency-defined "$dir/quiet-user.out" "dependency result 3"
absent module-dependency-no-type-report "$dir/quiet-user.out" "(fn quiet-f)"
"$SHEN" eval -e '(tc +)' -l "$dir/quiet.shen" > "$dir/quiet-load.out" 2>&1
contains checked-load-type-report "$dir/quiet-load.out" "(fn quiet-f) : (number --> number)"
contains checked-load-inference-report "$dir/quiet-load.out" "typechecked in"

# build makes an executable from a descriptor that names its main: sealed unless --open, and named
# after the module's last part by default, here hello, from app/hello.
"$SHEN" build tests/modules/hello.shenmod -o "$dir/hello" > "$dir/build.out" 2>&1
echo "status $?" >> "$dir/build.out"
check build-status "$dir/build.out" "status 0"
"$dir/hello" one two > "$dir/hello.out" 2>&1
check build-run "$dir/hello.out" 'hello ["one" "two"] 20'
check build-sealed "$dir/hello.out" "redefined: mod-b is sealed and cannot be redefined"
"$SHEN" build tests/modules/hello.shenmod -o "$dir/hello-open" --open > /dev/null 2>&1
"$dir/hello-open" > "$dir/hello-open.out" 2>&1
check build-open "$dir/hello-open.out" "redefined: yes"
# A library that comes with Shen/JIT loads sealed wherever it loads, typed or not.
"$SHEN" eval -m option -e '(define option.some X -> X)' > "$dir/library-sealed.out" 2>&1
check library-sealed "$dir/library-sealed.out" "shen-jit: uncaught error: option.some is sealed and cannot be redefined"
mkdir -p "$dir/built"
here=$PWD
(cd "$dir/built" && "$SHEN" build "$here/tests/modules/hello.shenmod") > /dev/null 2>&1
if [ -f "$dir/built/hello" ] || [ -f "$dir/built/hello.exe" ]; then pass=$((pass + 1)); else
    fail=$((fail + 1)); echo "FAIL build-default-name: no hello in $dir/built"; fi
"$SHEN" build tests/modules/a.shenmod -o "$dir/no-main" > "$dir/no-main.out" 2>&1
contains build-no-main "$dir/no-main.out" "has no (main Function), the entry point it needs"
# A saved image cannot supply modules compiled before the build chose its mode. Check both
# a cached dependency and the root itself, and that the refusal leaves the loader usable.
SHEN_JIT_IMAGE="$dir/modules.img" "$SHEN" build tests/modules/hello.shenmod -o "$dir/inherited" > "$dir/inherited.out" 2>&1
echo "status $?" >> "$dir/inherited.out"
check build-inherited-status "$dir/inherited.out" "status 1"
contains build-inherited-module "$dir/inherited.out" "build: module b is already loaded; build from an image without it"
if [ -f "$dir/inherited" ]; then fail=$((fail + 1)); echo "FAIL build-inherited: wrote an executable"; fi
"$SHEN" eval -m tests/modules/hello.shenmod \
    -e "(trap-error (shen-jit.apply (shen-jit.function shen-jit.module.build-command) [[\"tests/modules/hello.shenmod\" \"-o\" \"$dir/inherited-root\"]]) (/. E (output \"~A~%\" (error-to-string E))))" \
    -e '(output "after ~A ~A~%" (module.use [b]) (shen-jit.sealed? (gensym probe)))' > "$dir/inherited-root.out" 2>&1
contains build-inherited-root "$dir/inherited-root.out" "build: module app/hello is already loaded"
check build-inherited-restored "$dir/inherited-root.out" "after [] false"
# Modules first loaded during a build can still be shared by several dependencies.
cp tests/modules/hello.shen "$dir/diamond.shen"
printf '(shen.module (version 1) (name diamond) (requires b a) (main hello-main) (sources tc- "diamond.shen"))\n' > "$dir/diamond.shenmod"
SHEN_JIT_PATH="$PWD/tests/modules" "$SHEN" build "$dir/diamond.shenmod" -o "$dir/diamond" > "$dir/diamond-build.out" 2>&1
"$dir/diamond" > "$dir/diamond.out" 2>&1
check build-shared-dependency "$dir/diamond.out" "redefined: mod-b is sealed and cannot be redefined"
# A built program looks for modules where it runs: building leaves the module path as it was.
printf '(define paths-main -> (output "path ~S~%%" (hd (module.path))))\n' > "$dir/paths.shen"
printf '(shen.module (version 1) (name paths) (main paths-main) (sources tc- "paths.shen"))\n' > "$dir/paths.shenmod"
"$SHEN" build "$dir/paths.shenmod" -o "$dir/paths" > /dev/null 2>&1
SHEN_JIT_PATH="$dir/elsewhere" "$dir/paths" > "$dir/paths.out" 2>&1
check build-module-path "$dir/paths.out" "path \"$dir/elsewhere\""
# A typed program, (typed), builds under (optimise +), so what typechecks compiles with its types,
# its libraries' too, and always sealed; without (typed), under (optimise -), nothing does.
"$SHEN" build tests/typed/app.shenmod -o "$dir/typed-app" > /dev/null 2>&1
"$dir/typed-app" > "$dir/typed-app.out" 2>&1
check build-typed "$dir/typed-app.out" "2.5 55 annotated true true false true"
"$SHEN" build tests/typed/app-untyped.shenmod -o "$dir/untyped-app" > /dev/null 2>&1
"$dir/untyped-app" > "$dir/untyped-app.out" 2>&1
check build-untyped "$dir/untyped-app.out" "2.5 55 annotated false false false false"
"$SHEN" build tests/typed/app.shenmod -o "$dir/typed-open" --open > "$dir/typed-open.out" 2>&1
contains build-typed-open "$dir/typed-open.out" "is a typed program, which is always sealed, so --open does not apply"
# Optimization metadata still identifies its installed procedure after an image reload.
"$SHEN" --seal --save "$dir/typed-metadata.img" eval -e '(optimise +)' -m tests/typed/fields.shenmod \
    -e '(if (element? shen-jit/ffi (shen.x.features.current)) (module.load "tests/typed/foreign.shenmod") skip)' \
    > "$dir/typed-metadata-save.out" 2>&1
SHEN_JIT_IMAGE="$dir/typed-metadata.img" "$SHEN" --seal eval -e '(optimise +)' -e '(tc +)' \
    -l tests/typed/saved-fields.shen -e '(tc -)' -e '(shen-jit.code saved-field)' \
    -e '(output "field ~A~%" (shen-jit.apply (shen-jit.function saved-field) [(spot.make 7 8)]))' \
    -e '(if (element? shen-jit/ffi (shen.x.features.current)) (do (tc +) (load "tests/typed/saved-foreign.shen") (tc -) (output "~A~%" (shen-jit.code saved-foreign)) (output "foreign ~A~%" (= (foreign-cos 1.5) (shen-jit.apply (shen-jit.function saved-foreign) [1.5])))) (output "foreign static~%"))' \
    > "$dir/typed-metadata.out" 2>&1
contains typed-image-field-code "$dir/typed-metadata.out" "shen-jit.field"
check typed-image-field-result "$dir/typed-metadata.out" "field 7"
if grep -q '^foreign static$' "$dir/typed-metadata.out"; then
    check typed-image-static "$dir/typed-metadata.out" "foreign static"
else
    contains typed-image-foreign-code "$dir/typed-metadata.out" "float-call1"
    check typed-image-foreign-result "$dir/typed-metadata.out" "foreign true"
fi

# Large objects live apart from the semispaces and are not copied
#: one survives collections under GC stress, and
# a saved image holds it like any other object.
"$SHEN" --save "$dir/large.img" eval -e '(set big (address-> (absvector 100000) 99999 last))' \
    -e '(do (absvector 60000) (cn (n->string 65) (str (<-address (value big) 99999))))' > "$dir/large.out" 2>&1
check large "$dir/large.out" "Alast"
SHEN_JIT_IMAGE="$dir/large.img" "$SHEN" eval -e '(<-address (value big) 99999)' > "$dir/large2.out" 2>&1
check large-image "$dir/large2.out" "last"

# The executable carries its image: it
# runs from PATH, the runtime alone has none, and a saved image appended to
# the runtime makes an application. Saving under -q does not hush the image.
bin=$(dirname "$SHEN")
(cd "$dir" && PATH="$bin:$PATH" "$(basename "$SHEN")" eval -e '(+ 1 2)') > "$dir/path.out" 2>&1
check path "$dir/path.out" "3"
"$bin/runtime" eval -e 1 > "$dir/bare.out" 2>&1
contains bare-runtime "$dir/bare.out" "cannot load an image from"
"$SHEN" --save "$dir/app3.img" eval -q -e '(define triple X -> (* 3 X))' > /dev/null 2>&1
cat "$bin/runtime" "$dir/app3.img" > "$dir/app" && chmod +x "$dir/app"
"$dir/app" eval -e '(triple 14)' > "$dir/app.out" 2>&1
check application "$dir/app.out" "42"

# shen-jit.finally cleans up however its body ends, and shen-jit.on-error
# only if it raised; the body's error wins, with a cleanup's error added.
cat > "$dir/cleanup.shen" <<'EOF'
(define cleanup.try F -> (trap-error (thaw F) (/. E [raised (error-to-string E)])))
(define cleanup.note X -> (do (set cleanup.notes [X | (value cleanup.notes)]) skip))
(set cleanup.notes [])
(output "finally ~S~%" (cleanup.try (freeze (shen-jit.finally (freeze 1) (freeze (cleanup.note a))))))
(output "finally raised ~S~%"
  (cleanup.try (freeze (shen-jit.finally (freeze (simple-error "body")) (freeze (cleanup.note b))))))
(output "finally both ~S~%"
  (cleanup.try (freeze (shen-jit.finally (freeze (simple-error "body")) (freeze (simple-error "close"))))))
(output "finally cleanup ~S~%"
  (cleanup.try (freeze (shen-jit.finally (freeze 1) (freeze (simple-error "close"))))))
(output "on-error ~S~%" (cleanup.try (freeze (shen-jit.on-error (freeze 2) (freeze (cleanup.note c))))))
(output "on-error raised ~S~%"
  (cleanup.try (freeze (shen-jit.on-error (freeze (hd [])) (freeze (cleanup.note d))))))
(output "partial ~S~%" ((shen-jit.finally (freeze 3)) (freeze skip)))
(output "notes ~S~%" (value cleanup.notes))
EOF
"$SHEN" script "$dir/cleanup.shen" > "$dir/cleanup.out" 2>&1
check finally-value "$dir/cleanup.out" 'finally 1'
check finally-raised "$dir/cleanup.out" 'finally raised [raised "body"]'
check finally-both "$dir/cleanup.out" 'finally both [raised "body; cleanup: close"]'
check finally-cleanup "$dir/cleanup.out" 'finally cleanup [raised "close"]'
check on-error-value "$dir/cleanup.out" 'on-error 2'
check on-error-raised "$dir/cleanup.out" 'on-error raised [raised "hd: [] is not a pair"]'
check finally-partial "$dir/cleanup.out" 'partial 3'
check cleanup-runs "$dir/cleanup.out" 'notes [d b a]'
printf '(tc +)\n(shen-jit.finally (freeze 1) (freeze "x"))\n(+ 1 (shen-jit.on-error (freeze "a") (freeze 1)))\n' \
    > "$dir/cleanup-tc.in"
"$SHEN" < "$dir/cleanup-tc.in" > "$dir/cleanup-tc.out" 2>&1
check finally-typed "$dir/cleanup-tc.out" '(1+) 1 : number'
check on-error-typed "$dir/cleanup-tc.out" '(2+) type error'

# (shen-jit.exit N) ends the process with status N; a script whose first
# line is #! runs directly, and loads with load.
"$SHEN" eval -e '(shen-jit.exit 3)' > /dev/null 2>&1
echo "status $?" > "$dir/exit.out"
check exit-status "$dir/exit.out" "status 3"
printf '#!%s script\n(define twice X -> (* 2 X))\n(output "~A ~A~%%" (twice 21) (tl (value *argv*)))\n' "$SHEN" \
    > "$dir/run.shen"
chmod +x "$dir/run.shen"
"$dir/run.shen" a b > "$dir/shebang.out" 2>&1
check shebang-script "$dir/shebang.out" "42 [a b]"
printf '#!%s script\n(output "~A~%%" (* 3 5))\n' "$SHEN" > "$dir/lib.shen"
"$SHEN" eval -e "(load \"$dir/lib.shen\")" > "$dir/shebang-load.out" 2>&1
check shebang-load "$dir/shebang-load.out" "15"

# Files are read whole in C, as
# bytes or as a string, and a missing file is reported as open reports it.
# Definitions go on shen.*userdefs* once, redefinitions included.
printf 'ab\nc' > "$dir/three.txt"
"$SHEN" eval -e "(read-file-as-bytelist \"$dir/three.txt\")" -e "(read-file-as-string \"$dir/three.txt\")" \
    -e '(trap-error (read-file-as-string "no such file") (/. E (error-to-string E)))' \
    -e '(define f1 X -> X)' -e '(define f2 X -> X)' -e '(define f1 X -> 1)' -e '(value shen.*userdefs*)' \
    > "$dir/files.out" 2>&1
check read-bytes "$dir/files.out" "[97 98 10 99]"
followed read-string "$dir/files.out" "ab" "[97"
check read-missing "$dir/files.out" 'open: cannot open "no such file"'
check userdefs "$dir/files.out" "[f2 f1]"

# Empty files are successful reads, and repeated EOF reads still return -1.
: > "$dir/empty.txt"
"$SHEN" eval -e "(output \"empty-string: ~A~%\" (= (read-file-as-string \"$dir/empty.txt\") \"\"))" \
    -e "(output \"empty-bytes: ~A~%\" (= (read-file-as-bytelist \"$dir/empty.txt\") []))" \
    -e "(let S (open \"$dir/empty.txt\" in) A (read-byte S) B (read-byte S) _ (close S) [A B])" \
    > "$dir/empty.out" 2>&1
check read-empty-string "$dir/empty.out" "empty-string: true"
check read-empty-bytes "$dir/empty.out" "empty-bytes: true"
check read-empty-stream "$dir/empty.out" "[-1 -1]"

# Each input file has a buffer. Two streams on one file longer than it keep
# their own places. A pipe gives a byte once it has one, without waiting to
# fill the buffer. Closing a file, or collecting its stream, frees it.
cat > "$dir/buffers.shen" <<'EOF'
(define rb.all S L -> (let B (read-byte S) (if (= B -1) (reverse L) (rb.all S [B | L]))))
(define rb.two
  F -> (let S (open F in) T (open F in) A (read-byte T) L (rb.all S []) M [A | (rb.all T [])] _ (close S) _ (close T)
         [(length L) (= L M) (= L (read-file-as-bytelist F))]))
(define rb.pipe
  F -> (let S (open F in) A (read-byte S) T (get-time unix) B (read-byte S) U (get-time unix)
         [A B (read-byte S) (> (- U T) 0.4)]))
(define rb.many
  _ _ 0 -> true
  F Close N -> (let S (open F in) _ (read-byte S) _ (if Close (close S) skip)
                    _ (if (= (shen-jit.remainder N 50) 0) (shen-jit.collect) skip)
                 (rb.many F Close (- N 1))))
EOF
awk 'BEGIN { for (i = 0; i < 2000; i++) printf "%05d", i }' > "$dir/long.txt"
"$SHEN" eval -l "$dir/buffers.shen" -e "(rb.two \"$dir/long.txt\")" > "$dir/buffers.out" 2>&1
check read-buffers "$dir/buffers.out" "[10000 true true]"
# Compiled code takes a byte from the buffer itself, and leaves anything else to the runtime.
cat > "$dir/bytes.shen" <<'EOF'
(define by.read S -> (trap-error (read-byte S) (/. E (error-to-string E))))
(define by.write S N N -> (close S)
  S I N -> (do (write-byte (shen-jit.remainder I 256) S) (if (= (shen-jit.remainder I 1000) 0) (pr "pr" S) skip) (by.write S (+ I 1) N)))
(define by.check S N N -> (by.read S)
  S I N -> (let B (by.read S) P (if (= (shen-jit.remainder I 1000) 0) [(by.read S) (by.read S)] [112 114])
             (if (and (= B (shen-jit.remainder I 256)) (= P [112 114])) (by.check S (+ I 1) N) [wrong I B P])))
(define by.other File -> (let S (open File in) A (by.read S) _ (close S) Out (open "/dev/null" out) R [A (by.read S) (by.read Out) (by.read 7) (by.read "x")] _ (close Out) R))
EOF
"$SHEN" eval -l "$dir/bytes.shen" -e "(by.write (open \"$dir/written.bin\" out) 0 20000)" \
    -e "(let S (open \"$dir/written.bin\" in) R (by.check S 0 20000) _ (close S) [end R])" > "$dir/bytes.out" 2>&1
check write-then-read-bytes "$dir/bytes.out" "[end -1]"
if [ "$posix" = yes ]; then
    "$SHEN" eval -l "$dir/bytes.shen" -e "(output \"~S~%\" (by.other \"$dir/three.txt\"))" > "$dir/bytes.out" 2>&1
    refused="is not an open input stream\""
    contains read-byte-refused "$dir/bytes.out" \
        "[97 \"read-byte: #<stream> $refused \"read-byte: #<stream> $refused \"read-byte: 7 $refused \"read-byte: \"x\" $refused]"
fi
if [ "$posix" = yes ]; then
    mkfifo "$dir/slow"
    (printf a; sleep 1; printf b) > "$dir/slow" &
    (ulimit -n 200; exec "$SHEN" eval -l "$dir/buffers.shen" -e "(rb.pipe \"$dir/slow\")" \
        -e "[closed (rb.many \"$dir/long.txt\" true 1000)]" \
        -e "[collected (rb.many \"$dir/long.txt\" false 1000)]") > "$dir/buffers.out" 2>&1
    wait $!
    check read-pipe "$dir/buffers.out" "[97 98 -1 true]"
    check read-closed "$dir/buffers.out" "[closed true]"
    check read-collected "$dir/buffers.out" "[collected true]"
fi

# A directory opens on POSIX, but the read fails. Check the read's message,
# so an open failure or a silently empty result cannot pass.
if [ "$posix" = yes ]; then
    "$SHEN" eval \
        -e "(output \"string: ~A~%\" (trap-error (read-file-as-string \"$dir\") (/. E (error-to-string E))))" \
        -e "(output \"bytes: ~A~%\" (trap-error (read-file-as-bytelist \"$dir\") (/. E (error-to-string E))))" \
        -e "(let S (open \"$dir\" in)
              (do (output \"byte: ~A~%\" (trap-error (read-byte S) (/. E (error-to-string E))))
                  (output \"byte-again: ~A~%\" (trap-error (read-byte S) (/. E (error-to-string E))))
                  (close S)))" > "$dir/read-error.out" 2>&1
    contains read-error-string "$dir/read-error.out" "string: read-file: "
    contains read-error-bytes "$dir/read-error.out" "bytes: read-file: "
    contains read-error-byte "$dir/read-error.out" "byte: read-byte: "
    contains read-error-byte-again "$dir/read-error.out" "byte-again: read-byte: "
fi

# Lambda forms are made when fn first asks for them (docs/overrides.md):
# fn on loaded definitions, after a change of arity, and gensym numbered as
# when every form was made on reading.
printf '(define lz2 X Y -> (+ X Y))\n(define lz1 X -> [X])\n' > "$dir/lazy.shen"
"$SHEN" eval -l "$dir/lazy.shen" -e '(let G lz2 F (fn G) ((F 1) 2))' -e '(let G lz1 (map (fn G) [a b]))' \
    -e '(define lz2 X Y Z -> (+ X (+ Y Z)))' -e '(let G lz2 F (fn G) (F 1 2 3))' -e '(gensym g)' \
    > "$dir/lazy.out" 2>&1
check lazy-form "$dir/lazy.out" "3"
check lazy-map "$dir/lazy.out" "[[a] [b]]"
check lazy-arity "$dir/lazy.out" "6"
gensyms=$("$SHEN" eval -e '(gensym g)' < /dev/null | grep '^g[0-9]*$' | tail -1 | cut -c2-)
check lazy-gensym "$dir/lazy.out" "g$((gensyms + 12))"

# SHEN_JIT_MAX_HEAP: live data past the
# limit raises a catchable "out of memory", and the heap is usable after.
# Without GC stress, which would make building 64 MB of live data slow.
printf '(define mk N Acc -> (if (= N 0) Acc (mk (- N 1) [N | Acc])))\n(trap-error (length (mk 10000000 [])) (/. E (error-to-string E)))\n(length (mk 100000 []))\n' \
    > "$dir/heap.in"
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=64M "$SHEN" < "$dir/heap.in" > "$dir/heap.out" 2>&1
check heap-limit "$dir/heap.out" '(1-) "out of memory"'
check heap-after "$dir/heap.out" "(2-) 100000"
# So does a single vector too large for the limit, with an exception for the handler to read.
printf '(trap-error (absvector 100000000) (/. E (error-to-string E)))\n' > "$dir/big.in"
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=64M "$SHEN" < "$dir/big.in" > "$dir/big.out" 2>&1
check heap-limit-vector "$dir/big.out" '(0-) "out of memory"'
# The limit is on what the heap holds, not on what it has room for: semispaces grown by a list
# since dropped leave room for a large object. Large objects and small ones share the limit,
# and each raises at it, with the heap usable after.
cat > "$dir/limit.shen" <<'EOF'
(define mk N Acc -> (if (= N 0) Acc (mk (- N 1) [N | Acc])))
(define large -> (absvector 65539))
(define try F -> (trap-error (do (thaw F) ok) (/. E (error-to-string E))))
(define hold Acc -> (let V (trap-error (large) (/. E false))
                      (if (= V false) Acc (hold [V | Acc]))))
(output "list dropped, large: ~A~%" (do (length (mk 1500000 [])) (try (freeze (large)))))
(let Held (hold [])
  (do (output "large at the limit: ~A~%" (try (freeze (large))))
      (output "small at the limit: ~A~%" (try (freeze (length (mk 1000000 [])))))
      (output "holding some: ~A~%" (> (length Held) 50))))
(output "large after: ~A~%" (try (freeze (large))))
(output "small after: ~A~%" (try (freeze (length (mk 100000 [])))))
(let List (mk 3000000 [])
  (do (output "large beside a list: ~A~%" (try (freeze (hold []))))
      (output "kept: ~A~%" (length List))))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=64M "$SHEN" script "$dir/limit.shen" > "$dir/limit.out" 2>&1
check limit-list-dropped "$dir/limit.out" "list dropped, large: ok"
check limit-large "$dir/limit.out" "large at the limit: out of memory"
check limit-small "$dir/limit.out" "small at the limit: out of memory"
check limit-held "$dir/limit.out" "holding some: true"
check limit-large-after "$dir/limit.out" "large after: ok"
check limit-small-after "$dir/limit.out" "small after: ok"
check limit-beside-list "$dir/limit.out" "large beside a list: ok"
check limit-kept "$dir/limit.out" "kept: 3000000"
# Small objects made after a large one share the limit with it: the room a collection left them
# shrinks by the large object's words. With the semispace at the limit from the start, a list of
# 3.5 million pairs beside a 4-million-word vector fitted under 64 MB.
cat > "$dir/beside.shen" <<'EOF'
(set beside.n 0)
(define beside.grow Acc -> (do (set beside.n (+ 1 (value beside.n))) (beside.grow [0 | Acc])))
(define beside.try -> (let V (absvector 4000000) (do (trap-error (beside.grow []) (/. E skip)) (<-address V 0))))
(shen-jit.collect)
(beside.try)
(output "within the limit: ~A~%" (<= (+ 4000000 (* 2 (value beside.n))) 8000000))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_SEMISPACE=64M SHEN_JIT_MAX_HEAP=64M "$SHEN" script "$dir/beside.shen" > "$dir/beside.out" 2>&1
check limit-small-after-large "$dir/beside.out" "within the limit: true"
# Floats and strings that primitives make at the limit raise "out of memory", which a handler takes
# like any other error, after an earlier one was caught.
cat > "$dir/made.shen" <<'EOF'
(trap-error (simple-error "earlier") (/. E skip))
(define made.floats V I -> (do (address-> V I (* 1.5 I)) (made.floats V (+ I 1))))
(define made.strings V I -> (do (address-> V I (str I)) (made.strings V (+ I 1))))
(output "floats: ~A~%" (trap-error (made.floats (absvector 4000000) 0) (/. E (error-to-string E))))
(output "strings: ~A~%" (trap-error (made.strings (absvector 4000000) 0) (/. E (error-to-string E))))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=64M "$SHEN" script "$dir/made.shen" > "$dir/made.out" 2>&1
check limit-float "$dir/made.out" "floats: out of memory"
check limit-string "$dir/made.out" "strings: out of memory"
# A limit below the first semispace starts the heap at the limit. Small objects stopped at the
# 32 MB semispace while large ones stopped at the limit: 16 MB of pairs fitted under 8 MB, and a
# 300 KB buffer beside them did not.
cat > "$dir/below.shen" <<'EOF'
(define mk N Acc -> (if (= N 0) Acc (mk (- N 1) [N | Acc])))
(output "pairs past it: ~A~%" (trap-error (length (mk 1000000 [])) (/. E (error-to-string E))))
(let Kept (mk 100000 [])
  (output "large within it: ~A~%" (trap-error (shen-jit.bytes-length (shen-jit.bytes 300000)) (/. E (error-to-string E)))))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=8M "$SHEN" script "$dir/below.shen" > "$dir/below.out" 2>&1
check limit-below-semispace "$dir/below.out" "pairs past it: out of memory"
check limit-below-semispace-large "$dir/below.out" "large within it: 300000"
# A large string from compiled tlstr is a large object, which the limit refuses when the heap is full,
# though the reserve a caught "out of memory" leaves the area has room for it.
cat > "$dir/tail.shen" <<'EOF'
(define tail.fill X -> (do (set tail.held X) (tail.fill [0 | X])))
(define tail.try S -> (let Why (trap-error (tail.fill []) (/. E (error-to-string E)))
                           R (trap-error (do (tlstr S) allocated) (/. E (error-to-string E)))
                        (do (set tail.held []) (output "~A, then ~A~%" Why R))))
(tail.try (shen-jit.bytes->string (shen-jit.bytes 524288) 0 524288))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=64M "$SHEN" script "$dir/tail.shen" > "$dir/tail.out" 2>&1
check limit-large-tlstr "$dir/tail.out" "out of memory, then out of memory"
# A failed shen-jit.install gives back the constant slots it took, so that what they held can go: 100
# failures with a 400 KB constant each fit under 8 MB.
cat > "$dir/failed-load.shen" <<'EOF'
(define failed-load
  -> (trap-error (shen-jit.install [code broken 0 2 [(absvector 50000)] [[not-an-op]] []])
                 (/. E (error-to-string E))))
(define retry-load
  0 -> done
  N -> (let R (failed-load) (if (= R "unknown instruction") (retry-load (- N 1)) R)))
(output "~A~%" (retry-load 100))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=8M "$SHEN" script "$dir/failed-load.shen" > "$dir/failed-load.out" 2>&1
check failed-install-gives-back-constants "$dir/failed-load.out" "done"
# A collection while a function without constants is installed may drop the free end of the constant
# slots, where its own empty range starts. The dropped code is made well above keep's frame, so that no
# stale stack slot holds it, and has more constants than any hole takes. keep's frame size alternates,
# as an identical definition would share the old code.
cat > "$dir/no-constants.shen" <<'EOF'
(define many 0 -> [] N -> [N | (many (- N 1))])
(define drop
  0 Constants -> (do (shen-jit.install [code dropped 0 2 Constants [[return [const 0]]] []]) 0)
  N Constants -> (+ 0 (drop (- N 1) Constants)))
(define keep
  Frame -> (do (shen-jit.install [defun kept [code kept 1 Frame [] [[return 2]] []]]) 0))
(define strand
  0 _ -> done
  N Constants -> (do (drop 9 Constants) (keep (+ 3 (shen-jit.bit-and N 1))) (strand (- N 1) Constants)))
(output "~A~%" (trap-error (strand 100 (many 2000)) (/. E (error-to-string E))))
EOF
for stress in 20 50 100; do
    SHEN_JIT_GC_STRESS=$stress "$SHEN" script "$dir/no-constants.shen" > "$dir/no-constants.out" 2>&1
    check "install-without-constants-$stress" "$dir/no-constants.out" "done"
done
# Size settings: less than a word is a word, raised to what the image needs, not no limit, and what
# is not a size is refused.
SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=1 "$SHEN" eval -e '(trap-error (do (absvector 1000000) allocated) (/. E (error-to-string E)))' \
    > "$dir/size.out" 2>&1
check size-below-a-word "$dir/size.out" "out of memory"
for setting in garbage -1 8MBogus 17179869184G; do
    SHEN_JIT_MAX_HEAP="$setting" "$SHEN" eval -e '1' > "$dir/size.out" 2>&1
    echo "status $?" >> "$dir/size.out"
    check "size-refused-$setting" "$dir/size.out" "status 1"
done
# And SHEN_JIT_GC_STRESS, a count, as well.
for setting in garbage -1 1M; do
    SHEN_JIT_GC_STRESS="$setting" "$SHEN" eval -e '1' > "$dir/stress.out" 2>&1
    echo "status $?" >> "$dir/stress.out"
    check "stress-refused-$setting" "$dir/stress.out" "status 1"
done
SHEN_JIT_GC_STRESS=100000 "$SHEN" eval -e '(+ 1 1)' > "$dir/stress.out" 2>&1
check stress-taken "$dir/stress.out" "2"
# A write that fails raises, from write-byte once the buffer fills and from close for what is left.
# Only Linux has it: MSYS2's shell shows one on Windows, which a native program cannot open.
if [ "$(uname -s)" = Linux ] && [ -w /dev/full ]; then
    cat > "$dir/full.shen" <<'SHEN'
(define fill S 0 -> ok S N -> (do (write-byte 65 S) (fill S (- N 1))))
(output "~A~%" (trap-error (fill (open "/dev/full" out) 100000) (/. E (error-to-string E))))
(let S (open "/dev/full" out)
  (do (write-byte 65 S)
      (output "~A~%" (trap-error (close S) (/. E (error-to-string E))))
      (output "~A~%" (close S))))
SHEN
    "$SHEN" script "$dir/full.shen" > "$dir/full.out" 2>&1
    contains write-failed "$dir/full.out" "write-byte: No space left on device"
    contains close-failed "$dir/full.out" "close: No space left on device"
fi
# A Datalog program in a saved image, with what it compiled and what it compiles there.
cat > "$dir/dl.shen" <<'EOF'
(defdatalog dl.kept
  (relation e [symbol symbol])
  (relation t [symbol symbol])
  (rule (t X Y) <-- (e X Y))
  (rule (t X Z) <-- (t X Y) (e Y Z)))
(defdatalog dl.later
  (relation e [symbol])
  (rule (e b) <-- (e a)))
(output "compiled ~R~%" (datalog.sorted (datalog.run dl.kept [[e a b] [e b c]]) t))
EOF
SHEN_JIT_GC_STRESS= "$SHEN" --save "$dir/dl.img" eval -m datalog -l "$dir/dl.shen" > "$dir/dl.out" 2>&1 < /dev/null
check datalog-before-saving "$dir/dl.out" "compiled ((a b) (a c) (b c))"
SHEN_JIT_GC_STRESS= SHEN_JIT_IMAGE="$dir/dl.img" "$SHEN" eval \
    -e '(output "saved ~R~%" (datalog.sorted (datalog.run dl.kept [[e x y] [e y z]]) t))' \
    -e '(output "later ~R~%" (datalog.sorted (datalog.run dl.later [[e a]]) e))' > "$dir/dl2.out" 2>&1 < /dev/null
check datalog-saved "$dir/dl2.out" "saved ((x y) (x z) (y z))"
check datalog-compiled-after-saving "$dir/dl2.out" "later ((a) (b))"
# A write to a pipe that nobody reads raises, where SIGPIPE would end the process. Windows has no such signal.
if [ "$posix" = yes ]; then
    cat > "$dir/pipe.shen" <<EOF
(define fill N -> (do (pr "xxxxxxxxxxxxxxxx" (stoutput)) (fill (+ N 1))))
(let R (trap-error (fill 0) (/. E (error-to-string E)))
     S (open "$dir/pipe.out" out)
  (do (pr R S) (close S)))
EOF
    "$SHEN" script "$dir/pipe.shen" 2> /dev/null | true
    contains pipe-raises "$dir/pipe.out" "Broken pipe"
fi
# SHEN_JIT_SEMISPACE: where each semispace starts, or what the image needs if
# that is more. It still grows, and SHEN_JIT_MAX_HEAP can now be below 32 MB.
SHEN_JIT_GC_STRESS= SHEN_JIT_STATS=1 SHEN_JIT_SEMISPACE=8M "$SHEN" eval -e '(+ 1 2)' > "$dir/semi.out" 2>&1
contains semispace-set "$dir/semi.out" "semispace 8192 KB"
SHEN_JIT_GC_STRESS= SHEN_JIT_STATS=1 SHEN_JIT_SEMISPACE=0 "$SHEN" eval -e '(+ 1 2)' > "$dir/semi.out" 2>&1
contains semispace-zero "$dir/semi.out" "semispace 32768 KB"
SHEN_JIT_GC_STRESS= SHEN_JIT_SEMISPACE=1K "$SHEN" eval -e '(+ 1 2)' > "$dir/semi.out" 2>&1
contains semispace-tiny "$dir/semi.out" "3"
SHEN_JIT_GC_STRESS= SHEN_JIT_STATS=1 SHEN_JIT_SEMISPACE=3000000 "$SHEN" < "$dir/heap.in" > "$dir/semi.out" 2>&1
contains semispace-grows "$dir/semi.out" "(1-) 10000000"
SHEN_JIT_GC_STRESS= SHEN_JIT_SEMISPACE=2M SHEN_JIT_MAX_HEAP=8M "$SHEN" < "$dir/heap.in" > "$dir/semi.out" 2>&1
check semispace-limit "$dir/semi.out" '(1-) "out of memory"'
# No semispace passes 64 GB. A larger setting means that. Only the limit is reserved.
SHEN_JIT_GC_STRESS= SHEN_JIT_SEMISPACE=65G "$SHEN" eval -e '(+ 1 2)' > "$dir/semi.out" 2>&1
check semispace-past-largest "$dir/semi.out" "3"
# Saving at SHEN_JIT_MAX_HEAP: a large object made since loading counts once, so its 500000 words
# and the rest fit a semispace of a million.
SHEN_JIT_GC_STRESS= SHEN_JIT_SEMISPACE=8000000 SHEN_JIT_MAX_HEAP=8000000 "$SHEN" --save "$dir/large.img" eval \
    -e '(shen-jit.collect)' -e '(do (set big (vector 499998)) ok)' > "$dir/large.out" 2>&1 < /dev/null
SHEN_JIT_GC_STRESS= SHEN_JIT_IMAGE="$dir/large.img" "$SHEN" eval -e '(limit (value big))' > "$dir/large.out" 2>&1 < /dev/null
check save-large-at-limit "$dir/large.out" "499998"
# The symbol table, which grows past half full and which a collection shrinks below a quarter. The
# collection that growing it can start may shrink it, when most of its symbols died since the last
# one: here they die by stores, which allocate nothing. The counts take it to 16384 slots and then
# past 8192 symbols, and a stress below the new table's size makes that growth always collect.
cat > "$dir/shrink.shen" <<'EOF'
(define names
  0 _ Acc -> Acc
  N Prefix Acc -> (names (- N 1) Prefix [(cn Prefix (str N)) | Acc]))
(define intern-into
  _ _ [] -> done
  V I [S | Ss] -> (do (address-> V I (intern S)) (intern-into V (+ I 1) Ss)))
(define drop-all
  V I N -> (if (= I N) done (do (address-> V I 0) (drop-all V (+ I 1) N))))
(define intern-each
  [] -> done
  [S | Ss] -> (do (intern S) (intern-each Ss)))
(define repro
  -> (let Held (names 5000 "held-" [])
          Fresh (names 6000 "fresh-" [])
          V (absvector 5000)
       (do (intern-into V 0 Held)
           (shen-jit.collect)
           (drop-all V 0 5000)
           (intern-each Fresh)
           (= (intern "append") append))))
(output "interned after a shrink: ~A~%" (repro))
EOF
SHEN_JIT_GC_STRESS=32768 "$SHEN" script "$dir/shrink.shen" > "$dir/shrink.out" 2>&1
check symbols-shrunk-while-growing "$dir/shrink.out" "interned after a shrink: true"
# Names interned while the program runs, dropped, and interned again after a collection has freed
# some and given their places to others. Each must be the symbol of its own name, and one.
cat > "$dir/names.shen" <<'EOF'
(define name
  Round N -> (cn "n" (cn (str (+ N (* 700 (shen-jit.remainder Round 3)))) (if (> (shen-jit.remainder N 2) 0) "" "-a-longer-name"))))
(define keep
  _ _ 0 -> done
  V Round N -> (do (address-> V N (if (= (shen-jit.remainder N 5) 0) (intern (name Round N)) (hd [0 (intern (name Round N))])))
                   (keep V Round (- N 1))))
(define wrong
  _ _ 0 Bad -> Bad
  V Round N Bad -> (let S (name Round N)
                        X (intern S)
                        Y (intern (name Round N))
                        Kept (<-address V N)
                     (wrong V Round (- N 1)
                            (if (and (symbol? X) (= (str X) S) (= X Y) (or (= Kept 0) (= Kept X))) Bad (+ Bad 1)))))
(define rounds
  _ 0 Bad -> Bad
  V R Bad -> (let _ (keep V R 1000)
                  _ (if (= (shen-jit.remainder R 2) 0) (shen-jit.collect) skip)
               (rounds V (- R 1) (wrong V R 1000 Bad))))
(output "names interned wrongly: ~A~%" (rounds (absvector 1001) 12 0))
EOF
"$SHEN" script "$dir/names.shen" > "$dir/names.out" 2>&1
check names-dropped-and-interned "$dir/names.out" "names interned wrongly: 0"
# And the first collection after it grows to 32768 slots, with every symbol kept and the heap full of
# live pairs: the new table needs the room the old one leaves.
cat > "$dir/table.shen" <<'EOF'
(define names
  0 _ Acc -> Acc
  N Prefix Acc -> (names (- N 1) Prefix [(cn Prefix (str N)) | Acc]))
(define intern-list
  [] Acc -> Acc
  [S | Ss] Acc -> (intern-list Ss [(intern S) | Acc]))
(define fill
  0 Acc -> Acc
  N Acc -> (fill (- N 1) [N | Acc]))
(define repro
  -> (let Before (names 3000 "before-" [])
          After (names 4500 "after-" [])
          Kept (intern-list Before [])
       (do (shen-jit.collect)
           (let More (intern-list After Kept)
                List (fill 1000000 [])
             [(length More) (length List)]))))
(output "kept beside a grown table: ~A~%" (repro))
EOF
SHEN_JIT_GC_STRESS= SHEN_JIT_SEMISPACE=8M "$SHEN" script "$dir/table.shen" > "$dir/table.out" 2>&1
check symbols-grown-in-full-heap "$dir/table.out" "kept beside a grown table: [7500 1000000]"
# With little address space it reserves less for the heap, and still runs.
(ulimit -v 2000000 2> /dev/null; "$SHEN" eval -e '(+ 1 2)') > "$dir/limited.out" 2>&1
check limited-address-space "$dir/limited.out" "3"
# An isolate can find none left where the limit holds, and then says so.
(ulimit -v 2000000 2> /dev/null; "$SHEN" eval \
    -e '(define limited.one X -> X)' \
    -e '(output "isolate ~A~%" (hd (tl (tl (channel.receive (isolate.monitor (isolate.spawn limited.one 0)))))))') \
    > "$dir/limited.out" 2>&1
if grep -qx 'isolate ended' "$dir/limited.out"; then
    check limited-isolate "$dir/limited.out" "shen-jit: an isolate cannot start: out of memory"
else
    check limited-isolate "$dir/limited.out" "isolate normal"
fi
# Without a thread, the channel that the isolate was given comes back, and the program can change,
# as nothing runs. A monitor's channel is free again, so the next one has its number, one after R's.
# On Linux threads count as processes, but not for root.
cat > "$dir/refused.shen" <<'EOF'
(define refused.one R -> (channel.receive R))
(let R (channel.new 1)
     Why (trap-error (do (isolate.spawn refused.one (channel.give R)) started) (/. E (error-to-string E)))
     Each (trap-error (isolate.spawn-each refused.one [(channel.give R)] (/. S started)) (/. E (= Why (error-to-string E))))
     Next (channel.new 1)
     _ (channel.send (channel.sender R) 5)
  (output "~A~%" (if (= Why started) Why
                     [Why Each (- (<-address Next 1) (<-address R 1)) (channel.receive R) (eval [define refused.two -> 6])])))
EOF
(ulimit -u 1 2> /dev/null || ulimit -p 1 2> /dev/null; exec "$SHEN" script "$dir/refused.shen") > "$dir/refused.out" 2>&1
if grep -qx 'started' "$dir/refused.out"; then
    check refused-thread "$dir/refused.out" "started"
else
    check refused-thread "$dir/refused.out" "[isolate.spawn: cannot start a thread true 1 5 (fn refused.two)]"
fi

# Code nests as deep as the native stack allows, and more arguments than a
# call can have are applied in turn.
cat > "$dir/nested.shen" <<'EOF'
(define freezes 0 -> 0 N -> [freeze (freezes (- N 1))])
(define thaws X 0 -> X X N -> (thaws (thaw X) (- N 1)))
(define names 0 -> [] N -> [(gensym x) | (names (- N 1))])
(define lambdas [] X -> X [X | Xs] Y -> [lambda X (lambdas Xs Y)])
(define applied F [] -> F F [X | Xs] -> (applied [F X] Xs))
(define total [X] -> X [X | Xs] -> [+ X (total Xs)])
(define curried
  N -> (let Xs (names N)
            Ns (map (/. X 1) Xs)
         (eval-kl [let f (lambdas Xs (total Xs)) [cons (applied f Ns) [cons [+ 1 (applied f Ns)] []]]])))
(define tried F -> (trap-error (thaw F) (/. E (error-to-string E))))
(output "freezes: ~A~%" (map (/. N (tried (freeze (thaws (eval-kl (freezes N)) N)))) [255 256 2000]))
(output "too deep: ~A~%" (tried (freeze (eval-kl (freezes 100000)))))
(output "curried: ~A~%" (map (/. N (tried (freeze (curried N)))) [255 256 257 600]))
EOF
# macOS make can raise the stack enough to load all 100000 freezes.
(
    if [ "$(uname -s)" = Darwin ]; then ulimit -S -s 8192 || exit 1; fi
    SHEN_JIT_GC_STRESS= "$SHEN" script "$dir/nested.shen"
) > "$dir/nested.out" 2>&1
check nested-code "$dir/nested.out" "freezes: [0 0 0]"
check nested-code-too-deep "$dir/nested.out" "too deep: stack overflow"
check nested-code-curried "$dir/nested.out" "curried: [[255 256] [256 257] [257 258] [600 601]]"

# Runtime tracking works on open definitions and is refused on sealed
# ones; shen-jit.code shows a function's bytecode; SHEN_JIT_STATS ends
# with the live heap by type.
printf '(define fact 0 -> 1 N -> (* N (fact (- N 1))))\n(track fact)\n(fact 2)\n(shen-jit.code fact)\n' > "$dir/debug.in"
"$SHEN" < "$dir/debug.in" > "$dir/debug.out" 2>&1
contains track "$dir/debug.out" "<1> Inputs to fact"
contains code "$dir/debug.out" "(3-) [defun fact [code fact 1 "
"$SHEN" --seal < "$dir/debug.in" > "$dir/debug-sealed.out" 2>&1
check track-sealed "$dir/debug-sealed.out" "(1-) fact is sealed and cannot be tracked"
# The fused branch uses a patchable native guard even in slow mode.
# Ask for a value with a dynamic operand to exercise the C primitive.
SHEN_JIT_SLOW_PRIMS=1 "$SHEN" eval -e '(define guard-probe X -> (+ X 1))
    (set old (shen-jit.inline-body guard-probe))
    (output "before ~A~%" (eval-kl [shen-jit.inlined? guard-probe [value old]]))
    (define guard-probe X -> (+ X 2))
    (eval-kl [shen-jit.inlined? guard-probe [value old]])' > "$dir/guard"
check guard-current "$dir/guard" 'before true'
check guard-replaced "$dir/guard" false
# The trace must contain exactly the user's frame, even while the
# temporary tracking wrapper is active or an old definition is retired.
echo '(define origin-probe X -> (hd X))' > "$dir/probe.shen"
echo '(define origin-probe X -> (tl X))' > "$dir/replaced.shen"
for state in tracked untracked replaced; do
    file=probe
    action='(shen-jit.collect)'
    case $state in
        untracked) action='(untrack origin-probe)' ;;
        replaced) file=replaced; action="(load \"$dir/replaced.shen\")" ;;
    esac
    SHEN_JIT_TRACE_SOURCES=1 "$SHEN" eval -l "$dir/probe.shen" -e "(track origin-probe) $action (origin-probe 1)" \
        > "$dir/calls" 2> "$dir/trace"
    check "origin-$state" "$dir/trace" "  in origin-probe @ $dir/$file.shen"
    grep -c '^  in ' "$dir/trace" > "$dir/count"
    check "origin-$state-frames" "$dir/count" 1
done
contains origin-replaced-body "$dir/trace" 'tl: 1'
show='(define show X -> (hd X))'
caller='(define caller X -> (+ 1 (show X)))'
for mode in fast slow; do
    (
        if [ "$mode" = slow ]; then export SHEN_JIT_SLOW_PRIMS=1; fi
        "$SHEN" eval -e "$show $caller (caller [1]) (set old (shen-jit.function show))
          (track show) (shen-jit.collect) ((value old) [1]) (caller [2])
          (untrack show) (caller [3]) (shen-jit.same? (value old) (shen-jit.function show))"
    ) > "$dir/calls"
    check "track-$mode-identity" "$dir/calls" true
    grep -c 'Inputs to show' "$dir/calls" > "$dir/count"
    check "track-$mode-calls" "$dir/count" 2
done
"$SHEN" eval -e "$show (track show) (trap-error (show 1) (/. E 0))
    (show [4]) (value shen.*call*) (define show X -> (tl X)) (tracked)" > "$dir/calls"
check track-cleared "$dir/calls" '[]'
grep -c '<1> Inputs to show' "$dir/calls" > "$dir/count"
check track-depth "$dir/count" 2
"$SHEN" eval -e "$show (define outer X -> (do (trap-error (show 1) (/. E 0))
    (+ 1 (show X))))
    (track show) (track outer) (outer 2)" > "$dir/calls" 2> "$dir/trace"
check track-inner "$dir/trace" '  in show'
check track-outer "$dir/trace" '  in outer'
contains track-escaped "$dir/trace" 'hd: 2'
"$SHEN" eval -e '(define countdown 0 -> 0 X -> (countdown (- X 1)))
    (countdown 1) (track countdown) (countdown 3) (untrack countdown) (countdown 100000)' > "$dir/calls"
contains track-recursive "$dir/calls" '<4> Inputs to countdown'
"$SHEN" --save "$dir/tracked.img" eval -e "$show (track show) (show [1])" > "$dir/calls"
SHEN_JIT_IMAGE="$dir/tracked.img" "$SHEN" eval -e '[(tracked) (value shen.*call*) (show [2])]' > "$dir/calls"
check track-image "$dir/calls" '[[] 0 2]'

# A nested apply under a user catch must not publish a stale backtrace.
"$SHEN" eval -e "$show (define bad X -> (tl X)) (track show)
    (do (trap-error (shen-jit.apply (shen-jit.function show) [1]) (/. E 0)) (bad 2))" \
    > "$dir/calls" 2> "$dir/trace"
check track-caught "$dir/trace" '  in bad'
absent track-no-stale "$dir/trace" '  in show'
printf '^' | "$SHEN" eval -e "$show (step +) (track show)
    (trap-error (show [1]) (/. E 0)) (value shen.*call*)" > "$dir/calls"
contains track-abort "$dir/calls" '==>0'
"$SHEN" eval -e "$show (track show)
    (output \"worker ~A~%\" (channel.receive (isolate.monitor (isolate.spawn show [1]))))
    (show [2])" > "$dir/calls"
contains track-worker "$dir/calls" ' normal]'
grep -c 'Inputs to show' "$dir/calls" > "$dir/count"
check track-builder-only "$dir/count" 1
# Compile the caller while its target is tracked. Keep the caller tracked
# across changes to the target, then use both ordinary entries again.
"$SHEN" eval -e "$show $caller (track show) (track caller) (caller [1])
    (untrack show) (caller [2]) (shen-jit.collect) (track show) (caller [3])
    (untrack caller) (untrack show) (caller [4])" > "$dir/calls"
check track-restored "$dir/calls" 5
grep -c 'Inputs to show' "$dir/calls" > "$dir/count"
check track-new-sites "$dir/count" 2
grep -c 'Inputs to caller' "$dir/calls" > "$dir/count"
check track-partial "$dir/count" 3
"$SHEN" eval -e "$show $caller (track show) (track caller) (set old (tracked))
    $show [(tracked) (value old)]" > "$dir/calls"
check track-retire-same "$dir/calls" '[[caller] [caller show]]'
# An identical replacement ends tracking but keeps the caller's patch
# available for the next replacement, which changes the code.
"$SHEN" eval -e "$show $caller (caller [1]) (track show) (caller [2])
    $show (set same (caller [3])) (define show X -> (hd (tl X)))
    [(tracked) (value same) (caller [4 5])]" > "$dir/calls"
check track-retire-patch "$dir/calls" '[[] 4 6]'
grep -c 'Inputs to show' "$dir/calls" > "$dir/count"
check track-retire-once "$dir/count" 1

# A save can happen while the tracing wrapper is still on the stack.
"$SHEN" eval -e "$show (track show)
    (define snap-main -> (output \"~A ~A ~A~%\" (tracked) (value shen.*call*) (show [42])))
    (define snapshot X -> (shen-jit.save-executable \"$dir/snapshot\" snap-main))
    (track snapshot) (snapshot 1)" > "$dir/calls"
"$dir/snapshot" > "$dir/snap.out"
check track-save-active "$dir/snap.out" '[] 0 42'
SHEN_JIT_STATS=1 "$SHEN" eval -e '(+ 1 2)' > "$dir/stats.out" 2>&1
contains heap-census "$dir/stats.out" "shen-jit: live heap "
contains heap-peak "$dir/stats.out" "shen-jit: peak occupied heap "
contains heap-large "$dir/stats.out" "KB spare; stack capacity "
contains generated-bytes "$dir/stats.out" "shen-jit: native code generated: "

# Redefining a function frees its old code's constant slots for the next
# definition, so 2000 redefinitions leave the
# number of constant slots where it started.
printf '(define redefine 0 -> done N -> (do (eval [define f X -> [X a "b" (/. Y [Y c])]]) (redefine (- N 1))))\n(redefine 2000)\n' \
    > "$dir/redefine.shen"
slots() { sed -n 's/.* \([0-9]*\) constant slots$/\1/p' "$1"; }
SHEN_JIT_STATS=1 "$SHEN" eval -e 1 > "$dir/slots-start.out" 2>&1
SHEN_JIT_STATS=1 "$SHEN" script "$dir/redefine.shen" > "$dir/slots-end.out" 2>&1
if [ "$(slots "$dir/slots-end.out")" -le "$(( $(slots "$dir/slots-start.out") + 100 ))" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL constant-reuse: $(slots "$dir/slots-start.out") slots at start, $(slots "$dir/slots-end.out") after"
fi
# Temporary callers share a patch bucket with a surviving caller. Free
# them, patch the survivor, then check its call site after another sweep.
cat > "$dir/sites.shen" <<'SHEN'
(define site-inc X -> (+ X 1))
(define site-live X -> (+ 2 (site-inc X)))
(define site-churn
  0 -> (shen-jit.collect)
  N -> (do (eval-kl [+ 2 [site-inc N]]) (site-churn (- N 1))))
(output "warm ~A~%" (site-live 3))
(site-churn 600)
(define site-inc X -> (+ X 10))
(output "patched ~A~%" (site-live 3))
(site-churn 600)
(site-live bad)
SHEN
"$SHEN" script "$dir/sites.shen" > "$dir/sites.out" 2>&1
check site-warm "$dir/sites.out" "warm 6"
check site-patched "$dir/sites.out" "patched 15"
check site-callee "$dir/sites.out" "  in site-inc"
check site-caller "$dir/sites.out" "  in site-live"

# The builder must follow the same temporary body across successive
# collections, even as other temporary bodies are reclaimed.
"$SHEN" eval -e '(set kept (eval-kl [lambda x [+ x 1]]))
    ((value kept) 1) (shen-jit.collect) (eval-kl [[lambda y [+ y 1]] 2])
    (shen-jit.collect) ((value kept) 41)' > "$dir/kept.out"
check native-forwarded "$dir/kept.out" 42

# The native code of code objects that died goes back to the JIT: evaluating
# 2000 expressions, each calling a lambda of its own, compiles 2000 of them,
# and a few hundred at most stay. A definition's code stays, in the program
# space, so redefining one keeps every version.
printf '(define new 0 -> done N -> (do (eval-kl [[lambda x [+ x N]] 1]) (new (- N 1))))\n(new 2000)\n' \
    > "$dir/new.shen"
SHEN_JIT_STATS=1 SHEN_JIT_GC_STRESS=100000 "$SHEN" script "$dir/new.shen" > "$dir/native.out" 2>&1
native() { sed -n "s/.*native code: \([0-9]*\) code objects compiled, \([0-9]*\) freed$/\\$1/p" "$dir/native.out"; }
if [ "$(native 1)" -ge 2000 ] && [ "$(( $(native 1) - $(native 2) ))" -le 500 ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL native-freed: $(native 1) compiled, $(native 2) freed"
fi

if [ "$posix" = yes ]; then
# The profiler: at exit, a flat profile
# on stderr, whose first line is the function that ran the longest.
printf '(define tak X Y Z -> (if (not (< Y X)) Z (tak (tak (- X 1) Y Z) (tak (- Y 1) Z X) (tak (- Z 1) X Y))))\n(tak 30 20 10)\n' \
    > "$dir/tak.shen"
SHEN_JIT_PROFILE=1 "$SHEN" script "$dir/tak.shen" > "$dir/profile.out" 2>&1
if awk 'header { exit $NF == "tak" ? 0 : 1 } /^shen-jit: profile of [0-9]+ samples/ { header = 1 } END { if (!header) exit 1 }' "$dir/profile.out"; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL profile: tak is not the first line of:"
    sed 's/^/    /' "$dir/profile.out"
fi
# And as isolates compile, adding to the names of code that the report, from the builder ending the
# program, sorts.
cat > "$dir/compiling.shen" <<'EOF'
(define make-fns N -> (if (= N 0) done (do (eval [define (intern (cn "f" (str N))) (intern "X") -> [+ (intern "X") N]]) (make-fns (- N 1)))))
(make-fns 3000)
(define call-all N -> (if (= N 0) done (do ((function (intern (cn "f" (str N)))) 1) (call-all (- N 1)))))
(define worker K -> (call-all 3000))
(do (map (/. K (isolate.spawn worker K)) [1 2 3 4]) ok)
(channel.wait-any [(channel.new 1)] 5)
(shen-jit.exit 0)
EOF
SHEN_JIT_PROFILE=1 "$SHEN" script "$dir/compiling.shen" > "$dir/compiling.out" 2>&1 < /dev/null
contains profile-isolates-compiling "$dir/compiling.out" "shen-jit: profile of"
fi

# (shen-jit.save-executable Path Entry) writes a binary and ends the process.
# With an entry point it is a program: all its arguments are its own, and
# what the heap holds lasts, but not where it was built.
mkdir -p "$dir/elsewhere" "$dir/sub"
cat > "$dir/app.shen" <<EOF
(set app.kept 5)
(define app.main
  -> (do (output "args ~S~%" (tl (value *argv*)))
         (output "kept ~A~%" (value app.kept))))
(shen-jit.save-executable "$dir/app" app.main)
(output "not reached~%")
EOF
"$SHEN" eval -l "$dir/app.shen" > "$dir/save.out" 2>&1
echo "status $?" >> "$dir/save.out"
check save-exe-status "$dir/save.out" "status 0"
if [ "${OS:-}" != Windows_NT ]; then
    for mask in 077 022; do
        (umask $mask; "$SHEN" eval -q -e "(shen-jit.save-executable \"$dir/masked$mask\" [])") > /dev/null 2>&1
        ls -l "$dir/masked$mask" | cut -c1-10 > "$dir/mode.out"
        [ $mask = 077 ] && mode=-rwx------ || mode=-rwxr-xr-x
        check "save-exe-umask-$mask" "$dir/mode.out" "$mode"
    done
fi
if grep -q "not reached" "$dir/save.out"; then
    fail=$((fail + 1))
    echo "FAIL save-exe-ends: it went on after saving"
else
    pass=$((pass + 1))
fi
(cd "$dir/elsewhere" && ../app --seal x) > "$dir/app.out" 2>&1
echo "status $?" >> "$dir/app.out"
check save-exe-args "$dir/app.out" 'args ["--seal" "x"]'
check save-exe-kept "$dir/app.out" "kept 5"
check save-exe-run "$dir/app.out" "status 0"
# Arguments arrive as UTF-8 on every platform, including supplementary Unicode scalars on Windows.
cat > "$dir/utf8-main.shen" <<'EOF'
(define utf8.main
  -> (if (= (tl (value *argv*)) ["c#206;c#187;" "c#240;c#159;c#152;c#128;" ""])
         (output "unicode argv ok~%")
         (error "command-line arguments changed")))
EOF
printf '(load "%s/utf8-main.shen")\n(utf8.main)\n' "$dir" > "$dir/utf8-script.shen"
"$SHEN" script "$dir/utf8-script.shen" 'λ' '😀' '' > "$dir/utf8-script.out" 2>&1
check utf8-script-args "$dir/utf8-script.out" "unicode argv ok"
"$SHEN" eval -l "$dir/utf8-main.shen" \
    -e "(shen-jit.save-executable \"$dir/utf8-app\" utf8.main)" > "$dir/utf8-save.out" 2>&1
"$dir/utf8-app" 'λ' '😀' '' > "$dir/utf8-app.out" 2>&1
check utf8-saved-args "$dir/utf8-app.out" "unicode argv ok"
# With a collection at every allocation, nothing but its value keeps the entry point's
# global alive while the image is written.
SHEN_JIT_GC_STRESS=1 "$SHEN" script "$dir/app.shen" > /dev/null 2>&1
"$dir/app" --seal x > "$dir/app-stress.out" 2>&1
check save-exe-stress "$dir/app-stress.out" "kept 5"
# Native code written by hand is saved like any other.
cat > "$dir/native.shen" <<EOF
(define-native native.double (X) (prim R * X 2) (return R))
(define native.main -> (output "double ~A~%" (native.double 21)))
(shen-jit.save-executable "$dir/native" native.main)
EOF
"$SHEN" eval -m native -l "$dir/native.shen" > /dev/null 2>&1
"$dir/native" > "$dir/native.out" 2>&1
check save-exe-native "$dir/native.out" "double 42"
# Buffers are saved with their contents, also a large one, whose block is its own.
cat > "$dir/buffers.shen" <<EOF
(set buffers.small (shen-jit.u32! (shen-jit.bytes 8) 4 123456))
(set buffers.large (shen-jit.u32! (shen-jit.bytes 300000) 299996 654321))
(define buffers.main -> (output "kept ~A ~A~%" (shen-jit.u32 (value buffers.small) 4) (shen-jit.u32 (value buffers.large) 299996)))
(shen-jit.save-executable "$dir/buffers" buffers.main)
EOF
"$SHEN" eval -l "$dir/buffers.shen" > /dev/null 2>&1
"$dir/buffers" > "$dir/buffers.out" 2>&1
check save-exe-buffers "$dir/buffers.out" "kept 123456 654321"
# Prolog variables: by value, printed unbound from a query, and kept in an image.
cat > "$dir/pvar.shen" <<EOF
(defprolog pvar.app
  [] X X <--;
  [H | T] X [H | Y] <-- (pvar.app T X Y);)
(set pvar.kept [(shen-jit.pvar 7)])
(define pvar.main ->
  (output "~S ~S ~S ~S ~S ~S~%"
    (prolog? (is X Y) (return X))
    (prolog? (pvar.app [1 2] [3] R) (return R))
    (prolog? (pvar.app A B [1]) (return [A B]))
    (prolog? (is [X Y] [1 2]) (is Z [Y X]) (return Z))
    ((fn shen-jit.pvar-offset) ((fn shen-jit.pvar) 9))
    (shen-jit.pvar-offset (hd (value pvar.kept)))))
(shen-jit.save-executable "$dir/pvar" pvar.main)
EOF
"$SHEN" eval -l "$dir/pvar.shen" > /dev/null 2>&1
"$dir/pvar" > "$dir/pvar.out" 2>&1
check prolog-variables "$dir/pvar.out" "Var2 [1 2 3] [[] [1]] [2 1] 9 7"
# The port's unifiers against the kernel's, on random terms.
"$SHEN" eval -l tests/prolog-unify.shen 2>&1 | grep -a 'differs\|passed,\|uncaught' > "$dir/unify.out"
check prolog-unify "$dir/unify.out" "1495 passed, 0 failed"
# Refusing a system function's name, in the kernel's words, which end the line.
"$SHEN" eval -e '(trap-error (shen.record-and-evaluate [defun hd [x] x]) (/. E (pr (cn "[" (cn (error-to-string E) "]")))))' > "$dir/refused.out" 2>&1
check refused-name "$dir/refused.out" "[hd is not a legitimate function name"
# From deep in the stack and inside a handler: those frames are not saved.
cat > "$dir/deep.shen" <<EOF
(define deep.main -> (output "deep ok~%"))
(define deep.go
  0 -> (shen-jit.save-executable "$dir/deep" deep.main)
  N -> (+ 1 (deep.go (- N 1))))
(trap-error (deep.go 5000) (/. E E))
EOF
"$SHEN" eval -q -l "$dir/deep.shen" > /dev/null 2>&1
"$dir/deep" > "$dir/deep.out" 2>&1
check save-exe-deep "$dir/deep.out" "deep ok"
# An error in the entry point, and its exit status.
"$SHEN" eval -q -e '(define err.main -> (simple-error "boom"))' \
    -e "(shen-jit.save-executable \"$dir/err\" err.main)" > /dev/null 2>&1
"$dir/err" > "$dir/err.out" 2>&1
echo "status $?" >> "$dir/err.out"
check save-exe-error "$dir/err.out" "shen-jit: uncaught error: boom"
check save-exe-error-status "$dir/err.out" "status 1"
# The first error stops at the user trap. The second crosses both apply
# and cleanup, and must keep the trace of its origin despite cleanup raising.
"$SHEN" eval -q -e '(define caught.first X -> (hd X))
    (define escaped.second X -> (tl X))
    (define protected.call F -> (shen-jit.finally
        (freeze (shen-jit.apply F [1])) (freeze (simple-error "cleanup"))))
    (define through.main -> (do (trap-error (protected.call caught.first) (/. E 0))
                                (protected.call escaped.second)))' \
    -e "(shen-jit.save-executable \"$dir/through\" through.main)" > /dev/null 2>&1
"$dir/through" > "$dir/through.out" 2>&1
contains save-exe-cleanup "$dir/through.out" "tl: 1 is not a pair; cleanup: cleanup"
check save-exe-through "$dir/through.out" "  in escaped.second"
absent save-exe-caught "$dir/through.out" "  in caught.first"
"$SHEN" eval -q -e '(define st.main -> (shen-jit.exit 3))' \
    -e "(shen-jit.save-executable \"$dir/st\" st.main)" > /dev/null 2>&1
"$dir/st" > /dev/null 2>&1
echo "status $?" > "$dir/st.out"
check save-exe-exit "$dir/st.out" "status 3"
# Without an entry point it keeps the launcher. A binary can make another, or
# replace itself, and only ever holds one image.
"$SHEN" eval -q -e '(define lib.f -> lib-ok)' \
    -e "(shen-jit.save-executable \"$dir/lib\" [])" > /dev/null 2>&1
"$dir/lib" eval -q -e "(shen-jit.save-executable \"$dir/lib\" [])" > /dev/null 2>&1
"$dir/lib" eval -e '(lib.f)' > "$dir/lib.out" 2>&1
check save-exe-launcher "$dir/lib.out" "lib-ok"
if [ "$(wc -c < "$dir/lib")" -lt "$(($(wc -c < "$SHEN") + 65536))" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL save-exe-one-image: $(wc -c < "$dir/lib") bytes against $(wc -c < "$SHEN")"
fi
if ls "$dir"/*.tmp > /dev/null 2>&1; then
    fail=$((fail + 1))
    echo "FAIL save-exe-temporary: a temporary file is left"
else
    pass=$((pass + 1))
fi
# The path is relative to *home-directory*, as open's is; the home is not kept.
(cd "$dir" && "$SHEN" eval -q -e '(define home.main -> (output "home [~A]~%" (value *home-directory*)))' \
    -e '(cd "sub/")' -e '(shen-jit.save-executable "home" home.main)') > /dev/null 2>&1
"$dir/sub/home" > "$dir/home.out" 2>&1
check save-exe-home "$dir/home.out" "home []"
# From an image loaded with SHEN_JIT_IMAGE, the runtime is still this binary's.
"$SHEN" --save "$dir/v.img" eval -q -e '(set v.x 9)' > /dev/null 2>&1
SHEN_JIT_IMAGE="$dir/v.img" "$SHEN" eval -q -e "(shen-jit.save-executable \"$dir/v\" [])" > /dev/null 2>&1
"$dir/v" eval -e '(value v.x)' > "$dir/v.out" 2>&1
check save-exe-image "$dir/v.out" "9"
# Type information lasts: checked here against what the binary was saved with.
cat > "$dir/ty.shen" <<EOF
(datatype ty.colour
  ______________
  ty.red : ty.colour;)
(define ty.same
  {ty.colour --> ty.colour}
  C -> C)
EOF
printf '(define ty.good {ty.colour --> ty.colour} C -> (ty.same C))\n' > "$dir/ty-good.shen"
printf '(define ty.bad {number --> ty.colour} N -> (ty.same N))\n' > "$dir/ty-bad.shen"
"$SHEN" eval -q -e '(tc +)' -l "$dir/ty.shen" -e '(tc -)' -e "(shen-jit.save-executable \"$dir/ty\" [])" > /dev/null 2>&1
"$dir/ty" eval -q -e '(tc +)' -l "$dir/ty-good.shen" > "$dir/ty-good.out" 2>&1
echo "status $?" >> "$dir/ty-good.out"
check save-exe-types-accepted "$dir/ty-good.out" "status 0"
"$dir/ty" eval -q -e '(tc +)' -l "$dir/ty-bad.shen" > "$dir/ty-bad.out" 2>&1
echo "status $?" >> "$dir/ty-bad.out"
check save-exe-types-refused "$dir/ty-bad.out" "status 1"
# What it cannot do raises, and the process goes on.
(cd "$dir" && "$SHEN" eval -e '(define two.f X Y -> X)' \
    -e '(output "~A~%" (trap-error (shen-jit.save-executable "x" nosuch) (/. E (error-to-string E))))' \
    -e '(output "~A~%" (trap-error (shen-jit.save-executable "x" two.f) (/. E (error-to-string E))))' \
    -e '(output "~A~%" (trap-error (shen-jit.save-executable "none/x" []) (/. E (error-to-string E))))' \
    -e '(output "still here~%")') > "$dir/bad.out" 2>&1
check save-exe-undefined "$dir/bad.out" "nosuch is not a function of no arguments"
check save-exe-arity "$dir/bad.out" "two.f is not a function of no arguments"
check save-exe-unwritable "$dir/bad.out" 'save-executable: cannot write "none/x"'
check save-exe-goes-on "$dir/bad.out" "still here"
(cd "$dir" && "$SHEN" --save none/x.img eval -q -e 1) > "$dir/bad.out" 2>&1
echo "status $?" >> "$dir/bad.out"
check save-image-unwritable "$dir/bad.out" "shen-jit: cannot write none/x.img"
check save-image-unwritable-status "$dir/bad.out" "status 1"
# Failure after the launch state has changed ends the process. An existing
# directory cannot be replaced by the new executable.
mkdir "$dir/existing"
(cd "$dir" && "$SHEN" eval -e '(shen-jit.save-executable "existing" [])') > "$dir/replace.out" 2>&1
echo "status $?" >> "$dir/replace.out"
check save-replace-failed "$dir/replace.out" "status 1"
contains save-replace-message "$dir/replace.out" "shen-jit: cannot write"
if [ -d "$dir/existing" ] && [ ! -e "$dir/existing.tmp" ]; then
    pass=$((pass + 1))
else
    fail=$((fail + 1))
    echo "FAIL save-replace-cleanup"
fi

# Isolates beside the program (tests/isolates.shen has the rest).
# An isolate that ends the program while the REPL waits for input.
{ printf '(define ex X -> (shen-jit.exit 3))\n(isolate.spawn ex 0)\n'; sleep 0.5; } | "$SHEN" > "$dir/proc2.out" 2>&1
echo "status $?" >> "$dir/proc2.out"
contains isolate-exit "$dir/proc2.out" "status 3"
# The program ends when the builder does, with an isolate still running.
printf '(define forever N -> (forever (+ N 1)))\n(isolate.spawn forever 0)\n(output "main ends~%%")\n' > "$dir/proc3.shen"
"$SHEN" script "$dir/proc3.shen" > "$dir/proc3.out" 2>&1 < /dev/null
echo "status $?" >> "$dir/proc3.out"
check isolate-main-ends "$dir/proc3.out" "main ends"
check isolate-main-ends-status "$dir/proc3.out" "status 0"
# Output written to a file before the program ends with isolates about.
printf '(define forever N -> (forever (+ N 1)))\n(isolate.spawn forever 0)\n(set s (open "%s/proc4.txt" out))\n(pr "written" (value s))\n(shen-jit.exit 0)\n' "$dir" > "$dir/proc4.shen"
"$SHEN" script "$dir/proc4.shen" > /dev/null 2>&1 < /dev/null
printf '\n' >> "$dir/proc4.txt"
check isolate-flushes-files "$dir/proc4.txt" "written"
# An image saved with an isolate still running holds what the builder reaches.
printf '(define forever N -> (forever (+ N 1)))\n(isolate.spawn forever 0)\n(set saved kept)\n' > "$dir/proc6.shen"
"$SHEN" --save "$dir/proc6.img" script "$dir/proc6.shen" > /dev/null 2>&1 < /dev/null
SHEN_JIT_IMAGE="$dir/proc6.img" "$SHEN" eval -e '(value saved)' > "$dir/proc6.out" 2>&1
check isolate-saved-image "$dir/proc6.out" "kept"
# An endpoint saved in an image matches nothing in the next run, whose first channel takes the
# same slot: a receive on it raises at once rather than waiting on that channel.
printf '(set saved-r (channel.new 1))\n(set saved-i (isolate.self))\n' > "$dir/ends.shen"
"$SHEN" --save "$dir/ends.img" script "$dir/ends.shen" > /dev/null 2>&1 < /dev/null
SHEN_JIT_IMAGE="$dir/ends.img" "$SHEN" eval -e '(let R (channel.new 1) W (channel.wait-any [(value saved-r)] 1000) _ (channel.send (channel.sender R) x) (output "~A ~A~%" (if (= W [timeout]) matched (trap-error (channel.receive (value saved-r)) (/. E (error-to-string E)))) (channel.receive R)))' > "$dir/ends.out" 2>&1 < /dev/null
check saved-endpoint-stale "$dir/ends.out" "channel closed x"
# An isolate that ends the program reports statistics without counting the builder's heap.
SHEN_JIT_STATS=1 "$SHEN" eval -e '(define ex X -> (shen-jit.exit 0))' -e '(isolate.spawn ex 0)' -e '(channel.receive (channel.new 1))' > "$dir/exstats.out" 2>&1 < /dev/null
contains isolate-exit-statistics "$dir/exstats.out" "live heap not counted, as an isolate ended the program"
contains isolate-exit-collections "$dir/exstats.out" "shen-jit: exiting isolate: "
absent isolate-exit-roots "$dir/exstats.out" "shen-jit: roots:"
absent isolate-exit-space "$dir/exstats.out" "shen-jit: program space:"
contains isolate-exit-native "$dir/exstats.out" "shen-jit: native code generated:"
# Isolates ending the program at once: the first reports, once, and the others wait for the end. Two
# once ran the reports together, which printed them twice or not at all in about one run in ten.
printf '(define quit X -> (shen-jit.exit 3))\n(map (/. X (isolate.spawn quit X)) [1 2 3 4 5 6 7 8])\n(channel.receive (channel.new 1))\n' > "$dir/exits.shen"
n=0
once=0
while [ $n -lt 50 ]; do
    SHEN_JIT_STATS=1 "$SHEN" script "$dir/exits.shen" > "$dir/exits.out" 2>&1 < /dev/null
    status=$?
    if [ $status -eq 3 ] && [ "$(grep -c ' collections, ' "$dir/exits.out")" -eq 1 ]; then once=$((once + 1)); fi
    n=$((n + 1))
done
echo "reported once: $once" > "$dir/exits.count"
check isolates-exit-at-once "$dir/exits.count" "reported once: 50"
# Shared data is saved with the program, and stays shared once loaded.
printf '(set shared (isolate.share (@v 1 [a "b"] (shen-jit.string->bytes "c") <>)))\n' > "$dir/share.shen"
"$SHEN" --save "$dir/share.img" script "$dir/share.shen" > /dev/null 2>&1 < /dev/null
SHEN_JIT_IMAGE="$dir/share.img" "$SHEN" eval -e '(let S (value shared) (output "~S ~A ~A~%" (<-address S 2) (shen-jit.u8 (<-address S 3) 0) (trap-error (vector-> S 1 2) (/. E (error-to-string E)))))' > "$dir/share.out" 2>&1
check shared-in-image "$dir/share.out" '[a "b"] 99 address->: <1 [a "b"] #<bytes>> is shared, and cannot change'
printf '(define forever N -> (forever (+ N 1)))\n(isolate.spawn forever 0)\n(output "~A~%%" (trap-error (shen-jit.save-executable "%s/proc7" (fn hd)) (/. E (error-to-string E))))\n' "$dir" > "$dir/proc7.shen"
"$SHEN" script "$dir/proc7.shen" > "$dir/proc7.out" 2>&1 < /dev/null
check isolate-save-executable "$dir/proc7.out" "save-executable: other isolates are running"

wait_for() { # text, file
    n=0
    while ! grep -qF -- "$1" "$2" && [ $n -lt 200 ]; do sleep 0.05; n=$((n + 1)); done
}

interrupts_to() { # how many lines saying interrupted to wait for, file; the process is $pid
    n=0
    while kill -0 $pid 2>/dev/null && [ "$(grep -c interrupted "$2")" -lt "$1" ] && [ $n -lt 40 ]; do
        kill -INT $pid 2>/dev/null
        sleep 0.1
        n=$((n + 1))
    done
}

ends() { # how long to give $pid to end; its status is in $status
    n=0
    while kill -0 $pid 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    kill -9 $pid 2>/dev/null
    wait $pid 2>/dev/null
    status=$?
}

if [ "$posix" = yes ]; then
# Ctrl-C is for the REPL's own work: an isolate running beside it goes on, and its
# message after the interrupt shows it was not the one stopped. A FIFO holds back
# what comes after the interrupt until it has been seen: on a busy machine the
# signal can take longer than the wait between tries, and a second one must not
# reach that expression.
mkfifo "$dir/proc8"
"$SHEN" < "$dir/proc8" > "$dir/proc8.out" 2>&1 &
pid=$!
exec 3> "$dir/proc8"
cat >&3 <<'EOF'
(define spin N -> (spin (+ N 1)))
(define beat Out -> (beat-on Out 0))
(define beat-on Out N -> (if (= N 300000000) (channel.send Out beats-went-on) (beat-on Out (+ N 1))))
(set beats (channel.new 1))
(isolate.spawn beat (channel.sender (value beats)))
EOF
wait_for "(4-) <isolate 1>" "$dir/proc8.out"
printf '(spin 0)\n' >&3
sleep 0.2
interrupts_to 1 "$dir/proc8.out"
sleep 0.2
printf '(channel.receive (value beats))\n' >&3
exec 3>&-
ends
contains isolate-interrupt "$dir/proc8.out" "interrupted"
contains isolate-survives-interrupt "$dir/proc8.out" "beats-went-on"

# Ctrl-C while the REPL waits for input, which a FIFO holds open: a half-typed
# expression is dropped, and a program waiting for input stops, even inside its own
# trap-error. With an isolate running beside it the signal still has to reach the
# builder, whose wait it ends. End of input then ends the REPL as usual.
mkfifo "$dir/held"
"$SHEN" < "$dir/held" > "$dir/held.out" 2>&1 &
pid=$!
exec 3> "$dir/held"
wait_for "(0-) " "$dir/held.out"
printf '(+ 1\n' >&3
sleep 0.3
interrupts_to 1 "$dir/held.out"
printf '(+ 3 4)\n' >&3
wait_for "(0-) 7" "$dir/held.out"
printf '(trap-error (read-byte (stinput)) (/. E caught))\n' >&3
sleep 0.3
interrupts_to 2 "$dir/held.out"
printf '(+ 5 6)\n(define beat N -> (beat (+ N 1)))\n(isolate.spawn beat 0)\n' >&3
wait_for "(4-) <isolate 1>" "$dir/held.out"
sleep 0.1
interrupts_to 3 "$dir/held.out"
printf '(+ 7 8)\n' >&3
wait_for "(5-) 15" "$dir/held.out"
exec 3>&-
ends
check interrupt-half-typed "$dir/held.out" "(0-) interrupted"
check interrupt-half-typed-dropped "$dir/held.out" "(0-) 7"
check interrupt-program-reading "$dir/held.out" "(1-) interrupted"
check interrupt-program-reading-continues "$dir/held.out" "(2-) 11"
check interrupt-prompt-beside-isolate "$dir/held.out" "(5-) interrupted"
check interrupt-prompt-beside-isolate-continues "$dir/held.out" "(5-) 15"

# The same for a program that waits for a pipe it opened. Its trap-error sees the interrupt and
# not an error of the read, and it can read the pipe again afterwards.
mkfifo "$dir/pipe" "$dir/piped"
exec 4<> "$dir/pipe"
"$SHEN" < "$dir/piped" > "$dir/piped.out" 2>&1 &
pid=$!
exec 3> "$dir/piped"
printf '(do (set pipe (open "%s" in)) opened)\n' "$dir/pipe" >&3
wait_for "(0-) opened" "$dir/piped.out"
printf '(trap-error (read-byte (value pipe)) (/. E (set seen (error-to-string E))))\n' >&3
sleep 0.3
interrupts_to 1 "$dir/piped.out"
printf 'A' >&4
printf '(read-byte (value pipe))\n(value seen)\n' >&3
wait_for "(3-) " "$dir/piped.out"
# One Ctrl-C is enough when the handler reads again, so this sends only one, once the program runs.
: > "$dir/reads"
printf '(trap-error (do (write-to-file "%s" reads) (read-byte (value pipe))) (/. E (read-byte (value pipe))))\n' "$dir/reads" >&3
wait_for reads "$dir/reads"
sleep 0.3
kill -INT $pid
wait_for "(4-) interrupted" "$dir/piped.out"
exec 3>&- 4>&-
ends
check interrupt-pipe "$dir/piped.out" "(1-) interrupted"
check interrupt-pipe-continues "$dir/piped.out" "(2-) 65"
check interrupt-pipe-error "$dir/piped.out" '(3-) "interrupted"'
check interrupt-pipe-again "$dir/piped.out" "(4-) interrupted"

# Ctrl-C reaches the REPL while it waits for its turn to read, as an isolate waits for input: it
# says so before the input comes, which then goes to the isolate, then to the REPL.
mkfifo "$dir/turns"
"$SHEN" < "$dir/turns" > "$dir/turns.out" 2>&1 &
pid=$!
exec 3> "$dir/turns"
wait_for "(0-) " "$dir/turns.out"
printf '(define take-x X -> (if (= (read-byte (stinput)) 120) done (take-x X)))\n' >&3
printf '(let I (isolate.spawn take-x 0) _ (channel.wait-any [(channel.new 1)] 300) waiting)\n' >&3
wait_for "(1-) waiting" "$dir/turns.out"
sleep 0.2
interrupts_to 1 "$dir/turns.out"
cp "$dir/turns.out" "$dir/turns.before"
printf 'x(+ 1 2)\n' >&3
wait_for "(2-) 3" "$dir/turns.out"
exec 3>&-
ends
check interrupt-waiting-turn "$dir/turns.before" "(2-) interrupted"
check interrupt-waiting-turn-continues "$dir/turns.out" "(2-) 3"
# And a kill reaches an isolate waiting for input that does not come.
mkfifo "$dir/quiet"
printf '(define take X -> (read-byte (stinput)))\n(let I (isolate.spawn take 0) M (isolate.monitor I) _ (channel.wait-any [(channel.new 1)] 200) _ (isolate.kill I) R (channel.wait-any [M] 3000) (output "reading: ~A~%%" (if (= R [timeout]) timeout (hd (tl (tl (channel.receive M)))))))\n' > "$dir/kill-read.shen"
exec 4<> "$dir/quiet"
"$SHEN" script "$dir/kill-read.shen" < "$dir/quiet" > "$dir/kill-read.out" 2>&1
exec 4>&-
check kill-reading "$dir/kill-read.out" "reading: killed"

# Ctrl-C ends the REPL's wait on a channel, in receive and in wait-any, which a signal cannot wake,
# and a parallel map's wait for its isolates; the REPL goes on, and kills the map's isolates, so
# that it can define again.
mkfifo "$dir/chanwait"
SHEN_JIT_GC_STRESS= "$SHEN" eval -m parallel -e '(define blocked X -> (channel.receive (channel.new 1)))' \
    -r < "$dir/chanwait" > "$dir/chanwait.out" 2>&1 &
pid=$!
exec 3> "$dir/chanwait"
wait_for "(0-) " "$dir/chanwait.out"
printf '(channel.receive (channel.new 1))\n' >&3
sleep 0.3
interrupts_to 1 "$dir/chanwait.out"
printf '(+ 1 2)\n' >&3
wait_for "(1-) 3" "$dir/chanwait.out"
printf '(channel.wait-any [(channel.new 1)] 60000)\n' >&3
sleep 0.3
interrupts_to 2 "$dir/chanwait.out"
printf '(+ 3 4)\n' >&3
wait_for "(3-) 7" "$dir/chanwait.out"
printf '(parallel.map 2 blocked [1 2])\n' >&3
sleep 0.3
interrupts_to 3 "$dir/chanwait.out"
printf '(+ 5 6)\n' >&3
wait_for "(5-) 11" "$dir/chanwait.out"
sleep 0.3
printf '(define after-map X -> X)\n' >&3
wait_for "(6-) (fn after-map)" "$dir/chanwait.out"
exec 3>&-
ends
check interrupt-receive "$dir/chanwait.out" "(0-) interrupted"
check interrupt-receive-continues "$dir/chanwait.out" "(1-) 3"
check interrupt-wait-any "$dir/chanwait.out" "(2-) interrupted"
check interrupt-wait-any-continues "$dir/chanwait.out" "(3-) 7"
check interrupt-parallel-map "$dir/chanwait.out" "(4-) interrupted"
check interrupt-parallel-map-continues "$dir/chanwait.out" "(5-) 11"
check interrupt-kills-what-it-spawned "$dir/chanwait.out" "(6-) (fn after-map)"
[ "$status" -eq 0 ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL interrupt-end-of-input: status $status"; }

# A loop that ran before the REPL started, so before it caught Ctrl-C, can still be
# stopped there: otherwise nothing would stop it, the signal no longer ending the process.
printf '(define count-down N -> (if (= N 0) done (count-down (- N 1))))\n(count-down 5)\n' > "$dir/early.shen"
printf '(count-down 100000000000000)\n(+ 1 2)\n' > "$dir/early.in"
for seal in "" --seal; do
    # Clear the previous prompt and interrupt before the background
    # redirection can race wait_for and interrupts_to.
    : > "$dir/early.out"
    "$SHEN" $seal eval -l "$dir/early.shen" -r < "$dir/early.in" > "$dir/early.out" 2>&1 &
    pid=$!
    wait_for "(0-) " "$dir/early.out"
    interrupts_to 1 "$dir/early.out"
    ends
    check "interrupt-compiled-early$seal" "$dir/early.out" "(0-) interrupted"
    check "interrupt-compiled-early-continues$seal" "$dir/early.out" "(1-) 3"
done

# A tail call through a value has no jump back into its own body. It
# needs an entry check even in a small frame with no ordinary calls.
# Compile the closure before the REPL, then pass it to itself.
cat > "$dir/indirect.shen" <<'EOF'
(set early.loop (/. X (X X)))
((value early.loop) (/. Y done))
EOF
printf '((value early.loop) (value early.loop))\n(+ 1 2)\n' > "$dir/indirect.in"
"$SHEN" eval -l "$dir/indirect.shen" --repl after < "$dir/indirect.in" > "$dir/indirect.out" 2>&1 &
pid=$!
wait_for "(0-) " "$dir/indirect.out"
interrupts_to 1 "$dir/indirect.out"
ends
check interrupt-indirect "$dir/indirect.out" "(0-) interrupted"
check interrupt-indirect-continues "$dir/indirect.out" "(1-) 3"

# Ctrl-C after Ctrl-C, some landing while the REPL prints its prompt or the last
# error, outside its handler, where one must not end the session.
"$SHEN" < "$dir/held" > "$dir/burst.out" 2>&1 &
pid=$!
exec 3> "$dir/held"
wait_for "(0-) " "$dir/burst.out"
n=0
while [ $n -lt 300 ]; do kill -INT $pid 2>/dev/null; n=$((n + 1)); done
sleep 0.2
printf '(+ 8 9)\n' >&3
exec 3>&-
ends
contains interrupt-burst "$dir/burst.out" "(0-) 17"
[ "$status" -eq 0 ] && pass=$((pass + 1)) || { fail=$((fail + 1)); echo "FAIL interrupt-burst-status: status $status"; }
fi

# C functions (lib/ffi.shen; tests/ffi.shen has the rest). Saved in an image, one finds its
# function again and a pointer is dead. A backtrace names one, and a static build says what it cannot do.
cat > "$dir/ffi.shen" <<EOF
(shen-jit.library ffi.libc ["libc.so.6" "libSystem.dylib" "ucrtbase.dll"])
(define-foreign ffi.malloc ffi.libc "malloc" (int64) --> pointer)
(define-foreign ffi.free ffi.libc "free" (pointer) --> void)
(define-foreign ffi.strlen ffi.libc "strlen" (string) --> int64)
(set ffi.live (trap-error (ffi.malloc 16) (/. E (do (output "~A~%" (error-to-string E)) (shen-jit.exit 0)))))
(output "strlen ~A~%" (ffi.strlen "abc"))
(output "live ~A~%" (> (shen-jit.pointer-address (value ffi.live)) 0))
(define ffi.main
  -> (do (output "again ~A~%" (ffi.strlen "abcd"))
         (output "address ~A~%" (shen-jit.pointer-address (value ffi.live)))
         (output "~A~%" (trap-error (ffi.free (value ffi.live)) (/. E "raised")))
         (ffi.strlen 1)))
(shen-jit.save-executable "$dir/ffi" ffi.main)
EOF
"$SHEN" eval -m ffi -l "$dir/ffi.shen" > "$dir/ffi.out" 2>&1 < /dev/null
if grep -q "this static build" "$dir/ffi.out"; then
    check ffi-static "$dir/ffi.out" "foreign: this static build cannot load libraries"
else
    check ffi-before-saving "$dir/ffi.out" "strlen 3"
    check ffi-live-pointer "$dir/ffi.out" "live true"
    "$dir/ffi" > "$dir/ffi2.out" 2>&1 < /dev/null
    echo "status $?" >> "$dir/ffi2.out"
    check ffi-found-again "$dir/ffi2.out" "again 4"
    check ffi-pointer-address "$dir/ffi2.out" "address 0"
    check ffi-dead-pointer "$dir/ffi2.out" "raised"
    check ffi-uncaught "$dir/ffi2.out" "shen-jit: uncaught error: foreign: 1 is not a string"
    check ffi-status "$dir/ffi2.out" "status 1"
    # Memory outside the heap is not saved: in an image its pointer is dead, and the ordinary
    # bounds check refuses it.
    cat > "$dir/mem.shen" <<'EOF'
(set mem.kept (memory.alloc 8))
(shen-jit.u8! (value mem.kept) 0 9)
(output "before saving ~A~%" (shen-jit.u8 (value mem.kept) 0))
EOF
    "$SHEN" --save "$dir/mem.img" eval -m memory -l "$dir/mem.shen" > "$dir/mem.out" 2>&1 < /dev/null
    check memory-before-saving "$dir/mem.out" "before saving 9"
    SHEN_JIT_IMAGE="$dir/mem.img" "$SHEN" eval \
        -e '(output "~A ~A~%" (shen-jit.bytes-length (value mem.kept)) (trap-error (shen-jit.u8 (value mem.kept) 0) (/. E (error-to-string E))))' \
        > "$dir/mem2.out" 2>&1 < /dev/null
    check memory-dead-in-image "$dir/mem2.out" "0 bytes: 0 is not a valid index"
    # A handle is dead there too, with nothing left to release it.
    cat > "$dir/handle.shen" <<'EOF'
(set handle.kept (handle.wrap (memory.alloc 8) (/. M (memory.free M))))
(shen-jit.u8! (value handle.kept) 0 9)
(output "before saving ~A~%" (shen-jit.u8 (value handle.kept) 0))
EOF
    "$SHEN" --save "$dir/handle.img" eval -m memory -m handle -l "$dir/handle.shen" > "$dir/handle.out" 2>&1 < /dev/null
    check handle-before-saving "$dir/handle.out" "before saving 9"
    SHEN_JIT_IMAGE="$dir/handle.img" "$SHEN" eval \
        -e '(let K (value handle.kept) (do (set handle.kept []) (shen-jit.collect) (output "~A ~A ~A~%" (shen-jit.bytes-length K) (handle.sweep) (trap-error (handle.close K) (/. E (error-to-string E))))))' \
        > "$dir/handle2.out" 2>&1 < /dev/null
    check handle-dead-in-image "$dir/handle2.out" "0 0 handle.close: #<pointer pointer 0x0> is not a handle"
    cat > "$dir/ffi3.shen" <<EOF
(shen-jit.library ffi.libc ["libc.so.6" "libSystem.dylib" "ucrtbase.dll"])
(define-foreign ffi.strlen ffi.libc "strlen" (string) --> int64)
(define ffi.outer X -> (+ 1 (ffi.strlen X)))
(ffi.outer 1)
EOF
    "$SHEN" eval -m ffi -l "$dir/ffi3.shen" > "$dir/ffi3.out" 2>&1 < /dev/null
    check ffi-backtrace "$dir/ffi3.out" "  in ffi.strlen"
    check ffi-backtrace-caller "$dir/ffi3.out" "  in ffi.outer"
    # The test library is made by the Makefile, and is named in full: a program finds what it names
    # from wherever it runs.
    ffi_test=$PWD/build/ffi_test.so
    if [ "$posix" = no ]; then ffi_test=$(cygpath -w "$PWD/build/ffi_test.dll"); fi
    # What a C library leaves for the end of the process runs, whether the program ends by itself or
    # by shen-jit.exit. One that has made isolates leaves at once, as another may be blocked on input.
    if [ "$posix" = yes ]; then
        printf '(shen-jit.library bye.lib ["%s"])\n(define-foreign bye.set bye.lib "goodbye_at_exit" () --> int32)\n(bye.set)\n' \
            "$ffi_test" > "$dir/bye.shen"
        "$SHEN" eval -m ffi -l "$dir/bye.shen" > "$dir/bye1.out" 2>&1 < /dev/null
        check ffi-at-end "$dir/bye1.out" "goodbye from C"
        check ffi-at-end-destructor "$dir/bye1.out" "unloaded from C"
        "$SHEN" eval -m ffi -l "$dir/bye.shen" -e '(shen-jit.exit 3)' > "$dir/bye2.out" 2>&1 < /dev/null
        echo "status $?" >> "$dir/bye2.out"
        check ffi-at-exit-status "$dir/bye2.out" "status 3"
        check ffi-at-exit "$dir/bye2.out" "goodbye from C"
        check ffi-at-exit-destructor "$dir/bye2.out" "unloaded from C"
        "$SHEN" eval -m ffi -l "$dir/bye.shen" -e '(isolate.spawn hd [0])' -e '(shen-jit.exit 3)' \
            > "$dir/bye3.out" 2>&1 < /dev/null
        echo "status $?" >> "$dir/bye3.out"
        check ffi-at-exit-isolates "$dir/bye3.out" "status 3"
        absent ffi-at-exit-isolates-unload "$dir/bye3.out" "unloaded from C"
    fi
    # Calls that fail with the heap full to within some 110 pairs of the most that fits, so that some
    # find no room for the error's text: they run out of memory, and any other text is whole.
    printf '(shen-jit.library absent.old ["%s"])\n' "$ffi_test" > "$dir/absent.shen"
    cat >> "$dir/absent.shen" <<'EOF'
(define-foreign-procedure absent.set-version absent.old "set_api_version" 1)
(define-foreign-procedure absent.g absent.old "forty_two" 0)
(absent.set-version 1000)
(shen-jit.library absent.none ["./no-such-library.so" "no-such-library.dll"])
(define-foreign absent.f absent.none "a_function_with_a_name_long_enough_to_need_more_room_than_a_few_pairs" () --> void)
(define absent.pairs 0 L -> L
                     N L -> (absent.pairs (- N 1) [N | L]))
(define absent.beside
  N F -> (let Why (trap-error (do (set absent.kept (absent.pairs N [])) (thaw F))
                              (/. E (do (set absent.kept []) (error-to-string E))))
              _ (set absent.kept [])
           Why))
(define absent.most
  N 0 -> N
  N Step -> (absent.most (if (= (absent.beside (+ N Step) (freeze fits)) fits) (+ N Step) N)
                         (if (= Step 1) 0 (/ Step 2))))
(define absent.reasons
  _ _ 0 Whys -> Whys
  F N K Whys -> (absent.reasons F (- N 1) (- K 1) (adjoin (absent.beside N F) Whys)))
(define absent.show
  F -> (map (/. Why (output "~A~%" Why)) (absent.reasons F (+ 10 (absent.most 0 262144)) 120 [])))
(define absent.wrong F -> (F 1))
(define absent.hd X -> (trap-error (hd X) (/. E (simple-error (error-to-string E)))))
(absent.show (freeze (absent.f)))
(absent.show (freeze (absent.g)))
(absent.show (freeze (absent.wrong (freeze 1))))
(absent.show (freeze (absent.hd 123456789)))
EOF
    SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=8M "$SHEN" eval -m ffi -l "$dir/absent.shen" > "$dir/absent.out" 2>&1 < /dev/null
    check ffi-absent-no-room "$dir/absent.out" "out of memory"
    check ffi-absent "$dir/absent.out" \
        "foreign: cannot find a_function_with_a_name_long_enough_to_need_more_room_than_a_few_pairs in absent.none"
    contains ffi-old-library "$dir/absent.out" "foreign: absent.old was built for Shen C API 1000, and this"
    absent ffi-old-library-whole "$dir/absent.out" "C API ,"
    check arity-no-room "$dir/absent.out" "freeze: expected 0 arguments, got 1"
    absent arity-no-room-whole "$dir/absent.out" "expected  arguments"
    check value-no-room "$dir/absent.out" "hd: 123456789 is not a pair"
    absent value-no-room-whole "$dir/absent.out" "hd:  is"
    # An isolate that ends so says why, and a backtrace that finds no room is left out.
    sed -n '/^(define absent.pairs/,/^(define absent.reasons/p' "$dir/absent.shen" | sed '$d' > "$dir/dying.shen"
    cat >> "$dir/dying.shen" <<'EOF'
(define dying.run
  N -> (let Most (absent.most 0 262144)
         (do (set absent.kept (absent.pairs (+ N Most) []))
             (hd 123456789))))
(define dying.each
  0 -> done
  K -> (let Monitor (isolate.monitor (isolate.spawn dying.run (- -20 K)))
            _ (channel.receive Monitor)
         (dying.each (- K 1))))
(dying.each 40)
EOF
    SHEN_JIT_GC_STRESS= SHEN_JIT_MAX_HEAP=8M "$SHEN" eval -l "$dir/dying.shen" > "$dir/dying.out" 2>&1 < /dev/null
    check isolate-no-room "$dir/dying.out" "shen-jit: isolate: out of memory"
    check isolate-value-no-room "$dir/dying.out" "shen-jit: isolate: hd: 123456789 is not a pair"
    absent isolate-no-room-reason "$dir/dying.out" "isolate failed"
    absent isolate-no-room-trace "$dir/dying.out" "not a pair?"

    # Ctrl-C at a REPL that runs an HTTP server returns to the prompt, as the program's handlers
    # cannot hold it back, and leaves the server as it was: listening, until a stop and a run
    # close it. Under GC stress, loading the libraries outlasts the waits, so it runs without.
    if [ "$posix" = yes ]; then
        set -- -m http/listener
        mkfifo "$dir/serve"
        SHEN_JIT_GC_STRESS= "$SHEN" eval "$@" -r < "$dir/serve" > "$dir/serve.out" 2>&1 &
        pid=$!
        exec 3> "$dir/serve"
        printf '(define serve.h Q -> (http.response 200 [] (buffer.new 0)))\n(set serve.s (http.listen "127.0.0.1" 0 serve.h []))\n' >&3
        wait_for "#<http server" "$dir/serve.out"
        printf '(http.run (value serve.s))\n' >&3
        sleep 0.3
        interrupts_to 1 "$dir/serve.out"
        printf '(http.state (value serve.s))\n(http.stop (value serve.s))\n(http.run (value serve.s))\n(http.state (value serve.s))\n' >&3
        wait_for "stopped" "$dir/serve.out"
        exec 3>&-
        ends
        contains serve-interrupted "$dir/serve.out" "interrupted"
        contains serve-left-listening "$dir/serve.out" "listening"
        contains serve-stopped-after "$dir/serve.out" "#<result.ok []>"
        contains serve-closed "$dir/serve.out" "stopped"
        set --
    fi

    # A child finds SIGPIPE at its default: exec resets the handler, as it would not an ignored signal.
    if [ "$posix" = yes ]; then
        cat > "$dir/child.shen" <<EOF
(shen-jit.library child.libc ["libc.so.6" "libSystem.dylib"])
(define-foreign child.system child.libc "system" (string) --> int32)
(child.system "(yes 2> /dev/null; echo \$? > $dir/child.out) | head -1 > /dev/null")
EOF
        "$SHEN" eval -m ffi -l "$dir/child.shen" > /dev/null 2>&1 < /dev/null
        check child-sigpipe "$dir/child.out" "141"
    fi

    # On Linux a file that Shen has open does not reach a child of C code.
    if [ "$(uname -s)" = Linux ]; then
        cat > "$dir/inherit.shen" <<EOF
(shen-jit.library inherit.libc ["libc.so.6"])
(define-foreign inherit.system inherit.libc "system" (string) --> int32)
(set inherit.files [(open "$dir/child.shen" in) (open "$dir/inherit.bin" out)])
(inherit.system "ls -l /proc/self/fd > $dir/inherit.out")
EOF
        "$SHEN" eval -m ffi -l "$dir/inherit.shen" > /dev/null 2>&1 < /dev/null
        contains child-files "$dir/inherit.out" "-> /dev/null"
        absent child-input "$dir/inherit.out" "child.shen"
        absent child-output "$dir/inherit.out" "inherit.bin"
    fi

    # Shen called from C without end stops before the C stack does, as an error any code can
    # catch, on the main thread and in an isolate.
    cat > "$dir/nest-lib.shen" <<EOF
(shen-jit.library c.lib ["$ffi_test"])
(define-foreign-procedure c.call c.lib "call_in_c" 2)
(define-foreign-procedure c.worker-stack c.lib "worker_stack" 0)
(define c.deep N -> (c.call (/. X (c.deep (+ X 1))) N))
EOF
    # The reply can arrive before the worker exits. Wait for its monitor before defining c.down.
    cat > "$dir/nest.shen" <<'EOF'
(output "main: ~A~%" (trap-error (c.deep 0) (/. E (error-to-string E))))
(define c.in-isolate Out ->
  (channel.send Out (trap-error (if (c.worker-stack) (c.deep 0) "invalid worker stack")
                                (/. E (error-to-string E)))))
(let Out (channel.new 1)
     Worker (isolate.spawn c.in-isolate (channel.sender Out))
     Done (isolate.monitor Worker)
     Reply (channel.receive Out)
     _ (channel.receive Done)
  (output "isolate: ~A~%" Reply))
(output "goes on: ~A~%" (c.call (/. X (+ X 1)) 1))
(define c.down N -> (if (= N 0) 0 (+ 1 (c.down (- N 1)))))
(output "stack moved: ~S~%" (let A (cn "a" "b") (cons A (c.call (/. X (c.down 300000)) 1))))
EOF
    cat > "$dir/nest-main.shen" <<EOF
(load "lib/ffi.shen")
(load "$dir/nest-lib.shen")
(load "$dir/nest.shen")
EOF
    "$SHEN" script "$dir/nest-main.shen" > "$dir/nest.out" 2>&1 < /dev/null
    check nested-stack-overflow "$dir/nest.out" "main: stack overflow"
    check nested-stack-overflow-isolate "$dir/nest.out" "isolate: stack overflow"
    check nested-goes-on "$dir/nest.out" "goes on: [1 | 2]"
    check nested-stack-moved "$dir/nest.out" 'stack moved: ["ab" 1 | 300000]'
    # The same under a handler that ignores its error: C still gets the error to read, and goes on.
    cat > "$dir/nest-quiet.shen" <<EOF
(shen-jit.library q.lib ["$ffi_test"])
(define-foreign-procedure q.capture q.lib "caught_exception" 2)
(set q.message missing)
(define q.recur N ->
  (trap-error (let R (q.capture (/. X (q.recur (+ X 1))) N)
                (if (= R no-error) done (do (set q.message (error-to-string R)) done)))
              (/. E ignored)))
(output "result: ~A~%" (q.recur 0))
(output "message: ~A~%" (value q.message))
(output "continues: ~A~%" (+ 20 22))
EOF
    "$SHEN" eval -m ffi -l "$dir/nest-quiet.shen" > "$dir/nest-quiet.out" 2>&1 < /dev/null
    check nested-quiet-result "$dir/nest-quiet.out" "result: done"
    check nested-quiet-message "$dir/nest-quiet.out" "message: stack overflow"
    check nested-quiet-continues "$dir/nest-quiet.out" "continues: 42"

    # A nested call near the end of the guest stack must leave room for a callee that does
    # not check its frame. An overrun usually goes unseen, so where Guard Malloc exists, which
    # faults on it at once, try each alignment of the stack: frames repeat every few words.
    if [ -f /usr/lib/libgmalloc.dylib ]; then
        k=0
        while [ $k -lt 12 ]; do
            cat > "$dir/align.shen" <<EOF
(define c.pad 0 F -> (thaw F) N F -> (hd [(c.pad (- N 1) F)]))
(output "~A~%" (c.pad $k (freeze (trap-error (c.deep 0) (/. E (error-to-string E))))))
EOF
            cat > "$dir/align-main.shen" <<EOF
(load "lib/ffi.shen")
(load "$dir/nest-lib.shen")
(load "$dir/align.shen")
EOF
            DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib "$SHEN" script "$dir/align-main.shen" > "$dir/align.out" 2>&1 < /dev/null
            check "nested-stack-end-$k" "$dir/align.out" "stack overflow"
            k=$((k + 1))
        done
    fi

    # What C must not do ends the process, naming the procedure and what it did. A value left over
    # from before a collection needs collections to show.
    misuse() { # the C function, what the message must contain, and the stress setting if any
        cat > "$dir/misuse.shen" <<EOF
(shen-jit.library c.lib ["$ffi_test"])
(define-foreign-procedure c.misuse c.lib "$1" 0)
(c.misuse)
EOF
        SHEN_JIT_GC_STRESS=$3 "$SHEN" eval -m ffi -l "$dir/misuse.shen" > "$dir/misuse.out" 2>&1 < /dev/null
        contains "misuse-$1" "$dir/misuse.out" "shen-jit: foreign function c.misuse: $2"
    }
    misuse returns_none "it returned SHEN_NONE"
    misuse cons_none "shen_cons was given SHEN_NONE"
    misuse cons_error "shen_cons was given SHEN_ERROR"
    misuse returns_stale "it returned a value from before a collection" 1000
    misuse reads_stale "shen_is_string was given a value from before a collection" 1000

    # Arguments and the enclosing procedure's roots both belong below
    # the innermost procedure's locals, even if it takes no arguments.
    for arity in 1 0; do
        if [ "$arity" = 1 ]; then call='(c.pop 1)'; else call='(c.outer (/. X (c.pop)) 1)'; fi
        cat > "$dir/pop.shen" <<EOF
(shen-jit.library c.lib ["$ffi_test"])
(define-foreign-procedure c.pop c.lib "pop_root" $arity)
(define-foreign-procedure c.outer c.lib "call_in_c" 2)
$call
EOF
        "$SHEN" eval -m ffi -l "$dir/pop.shen" > "$dir/pop.out" 2>&1 < /dev/null
        echo "$?" > "$dir/pop.status"
        check "misuse-pop-status-$arity" "$dir/pop.status" 70
        contains "misuse-pop-$arity" "$dir/pop.out" "shen-jit: foreign function c.pop: shen_unroot was given"
    done

    # Sockets in a saved program, which on Windows has to start Winsock again in its own process.
    cat > "$dir/net.shen" <<EOF
(define net.main
  -> (let L (socket.listen "127.0.0.1" 0)
          Port (socket.port L)
          C (socket.connect "127.0.0.1" Port)
          _ (socket.send C "over the wire")
          _ (socket.close C)
          A (socket.accept L)
       (output "net: ~A~%" (socket.recv-string A 100))))
(shen-jit.save-executable "$dir/net" net.main)
EOF
    "$SHEN" eval -m socket -l "$dir/net.shen" > /dev/null 2>&1 < /dev/null
    "$dir/net" > "$dir/net.out" 2>&1 < /dev/null
    check socket-saved-program "$dir/net.out" "net: over the wire"

    # Ctrl-C at the REPL ends a wait on a socket, in accept and in recv, and the REPL goes on.
    if [ "$posix" = yes ]; then
        mkfifo "$dir/sock"
        "$SHEN" < "$dir/sock" > "$dir/sock.out" 2>&1 &
        pid=$!
        exec 3> "$dir/sock"
        wait_for "(0-) " "$dir/sock.out"
        printf '(load "lib/ffi.shen")\n' >&3
        wait_for "(1-) " "$dir/sock.out"
        printf '(load "lib/socket.shen")\n' >&3
        wait_for "(2-) " "$dir/sock.out"
        printf '(set l (socket.listen "127.0.0.1" 0))\n' >&3
        wait_for "(3-) " "$dir/sock.out"
        printf '(socket.accept (value l))\n' >&3
        sleep 0.3
        interrupts_to 1 "$dir/sock.out"
        printf '(set c (socket.connect "127.0.0.1" (socket.port (value l))))\n' >&3
        wait_for "(5-) " "$dir/sock.out"
        printf '(socket.recv (value c) 10)\n' >&3
        sleep 0.3
        interrupts_to 2 "$dir/sock.out"
        printf '(+ 8 9)\n' >&3
        wait_for "17" "$dir/sock.out"
        exec 3>&-
        ends
        check interrupt-socket-accept "$dir/sock.out" "(3-) interrupted"
        check interrupt-socket-recv "$dir/sock.out" "(5-) interrupted"
        check interrupt-socket-continues "$dir/sock.out" "(6-) 17"
    fi
fi

# An isolate's uncaught error reports its own backtrace, and the reports at exit still come once an
# isolate has started.
cat > "$dir/isolate-traces.shen" <<'EOF'
(define trace-second X -> (tl X))
(let P (isolate.spawn trace-second 0) M (isolate.monitor P) (channel.receive M))
EOF
"$SHEN" script "$dir/isolate-traces.shen" > "$dir/isolate-traces.out" 2>&1
contains isolate-own-backtrace "$dir/isolate-traces.out" "  in trace-second"
SHEN_JIT_STATS=1 "$SHEN" eval -e '(define one X -> X)' -e '(isolate.spawn one 1)' > "$dir/isolate-stats.out" 2>&1
contains isolate-statistics "$dir/isolate-stats.out" "shen-jit: live heap "
contains isolate-root-count "$dir/isolate-stats.out" "shen-jit: roots:"
if [ "$posix" = yes ]; then
    SHEN_JIT_PROFILE=1 "$SHEN" eval -e '(define one X -> X)' -e '(isolate.spawn one 1)' > "$dir/isolate-profile.out" 2>&1
    contains isolate-profile "$dir/isolate-profile.out" "shen-jit: profile of"
    # A directory named shen-jit on PATH before the executable is not the executable.
    mkdir -p "$dir/path-a/shen-jit" "$dir/path-b"
    exe="$(cd "$(dirname "$SHEN")" && pwd)/$(basename "$SHEN")"
    ln -s "$exe" "$dir/path-b/shen-jit"
    PATH="$dir/path-a:$dir/path-b:$PATH" sh -c 'shen-jit eval -e 42' > "$dir/path.out" 2>&1
    check path-skips-directories "$dir/path.out" "42"
fi

# = on terms deeper than the C stack: heads, absvector elements, and a difference at the bottom. Too slow when
# every thousand words collect.
if [ -z "$SHEN_JIT_GC_STRESS" ]; then
cat > "$dir/deep.shen" <<'SHEN'
(define deep-heads 0 Acc -> Acc N Acc -> (deep-heads (- N 1) [Acc]))
(define deep-vectors 0 Acc -> Acc N Acc -> (deep-vectors (- N 1) (let V (absvector 1) (address-> V 0 Acc))))
(define deep-both 0 Acc -> Acc N Acc -> (deep-both (- N 1) [Acc (let V (absvector 1) (address-> V 0 Acc))]))
(output "heads ~S ~S~%" (= (deep-heads 300000 x) (deep-heads 300000 x)) (= (deep-heads 300000 x) (deep-heads 300000 y)))
(output "vectors ~S ~S~%" (= (deep-vectors 300000 x) (deep-vectors 300000 x)) (= (deep-vectors 300000 x) (deep-vectors 300000 y)))
(output "both ~S ~S~%" (= (deep-both 16 x) (deep-both 16 x)) (= (deep-both 16 x) (deep-both 16 y)))
(define deep-wide 0 Leaf -> [] N Leaf -> [(deep-heads 1000 Leaf) | (deep-wide (- N 1) Leaf)])
(output "wide ~S ~S~%" (= (deep-wide 300 x) (deep-wide 300 x)) (= (deep-wide 300 x) (deep-wide 300 y)))
(define deep-row V N N _ _ -> V V I N At X -> (deep-row (address-> V I [(if (= I At) X I)]) (+ I 1) N At X))
(define deep-rows N At X -> (= (deep-row (absvector N) 0 N At same) (deep-row (absvector N) 0 N At X)))
(define deep-row-tests N -> [(deep-rows N 0 same) (deep-rows N 0 x) (deep-rows N (- N 1) x) (deep-rows N 0 same)])
(output "rows ~S~%" (map (fn deep-row-tests) [255 256 257 3000 20000 257]))
SHEN
"$SHEN" eval -l "$dir/deep.shen" 2>&1 > "$dir/deep.out"
check deep-equal-heads "$dir/deep.out" "heads true false"
check deep-equal-vectors "$dir/deep.out" "vectors true false"
check deep-equal-both "$dir/deep.out" "both true false"
check deep-equal-wide "$dir/deep.out" "wide true false"
check deep-equal-rows "$dir/deep.out" "rows [[true false false true] [true false false true] [true false false true] [true false false true] [true false false true] [true false false true]]"
# Cyclic terms raise a catchable error instead of overflowing or terminating the process.
"$SHEN" eval -e '(let A (absvector 2) B (absvector 2) _ (address-> A 0 A) _ (address-> A 1 A) _ (address-> B 0 B) _ (address-> B 1 B) (output "~A~%" (trap-error (= A B) (/. E (error-to-string E)))))' \
    > "$dir/cyclic-equal.out" 2>&1
check cyclic-equal "$dir/cyclic-equal.out" "=: cyclic or oversized term"
fi

# Names outside ASCII, which Windows takes only as UTF-16: a file that open writes and reads, a source
# to load, an executable run from such a directory, what build writes there, an image that
# SHEN_JIT_IMAGE names, and a directory of modules that SHEN_JIT_PATH lists.
wide="$dir/dé"
mkdir -p "$wide"
printf '(define from-file -> loaded)\n' > "$wide/café.shen"
"$SHEN" eval -e "(cd \"$wide\")" -e '(let S (open "café.txt" out) (do (pr "written" S) (close S)))' \
    -e '(output "read ~A~%" (read-file-as-string "café.txt"))' -l "café.shen" -e '(output "~A~%" (from-file))' \
    > "$dir/wide.out" 2>&1
check wide-open "$dir/wide.out" "read written"
check wide-load "$dir/wide.out" "loaded"
if [ -f "$wide/café.txt" ]; then pass=$((pass + 1)); else
    fail=$((fail + 1)); echo "FAIL wide-name: no $wide/café.txt"; ls "$wide"; fi
cp "$SHEN" "$wide/"
"$wide/$(basename "$SHEN")" eval -e '(output "~A~%" (+ 40 2))' > "$dir/wide-self.out" 2>&1
check wide-executable "$dir/wide-self.out" "42"
"$SHEN" build tests/modules/hello.shenmod -o "$wide/hello" > /dev/null 2>&1
"$wide/hello" one > "$dir/wide-build.out" 2>&1
check wide-build "$dir/wide-build.out" 'hello ["one"] 20'
"$SHEN" --save "$wide/app.img" eval -e '(define triple X -> (* 3 X))' > /dev/null 2>&1
SHEN_JIT_IMAGE="$wide/app.img" "$SHEN" eval -e '(output "~A~%" (triple 14))' > "$dir/wide-image.out" 2>&1
check wide-image "$dir/wide-image.out" "42"
cp -R tests/modules "$wide/"
SHEN_JIT_PATH="$wide/modules" "$SHEN" eval -m a -e '(output "~A~%" (mod-a 2))' > "$dir/wide-module.out" 2>&1
check wide-module-path "$dir/wide-module.out" "23"

echo "cli tests: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
