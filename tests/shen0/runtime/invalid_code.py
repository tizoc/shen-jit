"""Reject malformed instruction operands and unbalanced exception frames."""
import subprocess

# These violate the producer contract. The C loader deliberately trusts
# the producer here, so keep them out of the C differential cases.
MALFORMED = (
    "[return [const 0 | 1]]", "[move 2 3 | 9] [return 2]",
    "[prim 2 + 2 2 | 7] [return 2]", "[word-number 2 0 0] [return 2]",
    "[return 2 2]",
    "[move 0 2] [return 2]", "[const 1 0] [return 2]", "[return 0]",
    "[call 3 0 m26-f 1] [return 3]", "[call-value 3 1 0] [return 3]",
    "[exception 2] [return 2]", "[pop-handler] [return 2]",
    "[push-handler 0] [return 2] [label 0] [return 2]",
    "[push-handler 0] [pop-handler] [label 0] [exception 2] [return 2]",
    "[push-handler 0] [jump 1] [pop-handler] [label 1] [return 2] [label 0] [return 2]",
    "[push-handler 0] [pop-handler] [jump 0] [label 0] [return 2]",
    "[label 1] [push-handler 0] [jump 1] [pop-handler] [return 2] [label 0] [return 2]",
)

# Labels are defined once, every target is defined, again goes back to
# its loop, code ends in a transfer, and no handler is left open.
FLOW = (
    "[jump 0] [label 0] [label 0] [return 2]", "[jump 1] [label 0] [return 2]",
    "[jump-if-false 2 0] [return 2]", "[label 0] [jump-if-false 2 1] [return 2]",
    "[loop 0] [loop 0] [again 0]", "[label 0] [again 0]",
    "[again 0] [loop 0] [return 2]", "[again 0]",
    "[move 3 2]", "[jump 0] [label 0]", "[return 2] [move 3 2]",
    "[push-handler 0] [pop-handler]", "[return 2] [push-handler 0] [label 0] [return 2]",
    "[push-handler 0] [jump-if-false 2 1] [return 2] [label 1] [pop-handler] [return 2] [label 0] [exception 3] [return 3]",
    "[jump 1] [label 0] [exception 3] [return 3] [label 1] [push-handler 0] [loop 2] [again 2]",
)
VALID = "[jump-if-false 2 1] [jump 0] [label 1] [return 2] [label 0] [push-handler 2] [pop-handler] [return 2] [label 2] [exception 3] [return 2]"

# Two closures of one child can capture different numbers of slots. The
# child may read only what the shorter one holds, whichever comes first.
CHILD = "[code lambda 1 5 [] [{}] []]"
CAPTURES = (
    ("[closure 4 0] [closure 5 0 2 3] [return 5]", "[capture 3 0] [return 3]", None),
    ("[closure 4 0 2 3] [closure 5 0] [return 4]", "[capture 3 0] [return 3]", None),
    ("[closure 4 0 2] [closure 5 0 2 3] [return 5]", "[capture 3 1] [return 3]", None),
    ("[closure 4 0 2 3] [closure 5 0 2] [return 4]", "[capture 3 1] [return 3]", None),
    ("[closure 4 0 2 3] [closure 5 0 3] [return 4]", "[capture 3 0] [return 3]", b"7"),
    ("[closure 4 0 3] [closure 5 0 2 3] [return 4]", "[capture 3 0] [return 3]", b"8"),
    ("[closure 4 0 2 3] [closure 5 0] [return 4]", "[return 2]", b"9"),
    ("[closure 4 0] [closure 5 0 2 3] [return 4]", "[return 2]", b"9"),
)

command = ["build/shen-jit", "eval"]
for instructions in (*MALFORMED, *FLOW, VALID):
    form = f"[code invalid 1 4 [42] [{instructions}] []]"
    command.extend(["-e", f"(trap-error (do (shen-jit.install {form}) 0) (/. E 42))"])
for instructions, child, _ in CAPTURES:
    form = f"[code captures 2 6 [] [{instructions}] [{CHILD.format(child)}]]"
    command.extend(["-e", f"(trap-error (let F (shen-jit.install {form}) G (F 7 8) (G 9)) (/. E 42))"])
expected = [b"42"] * len(MALFORMED + FLOW) + [b"0"] + [result or b"42" for _, _, result in CAPTURES]
assert subprocess.check_output(command, timeout=15).splitlines() == expected
