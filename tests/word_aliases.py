"""Check native register reuse against Python's 64-bit arithmetic."""
import os
from pathlib import Path
import subprocess
import sys

MASK = (1 << 64) - 1
INPUTS = (0, 1, 3, 16, -1, -17, (1 << 61) - 1, -(1 << 61))


def shift(op, x, n):
    n &= 63
    if op == "shift-left":
        return (x << n) & MASK
    if op == "shift-right-signed" and x >> 63:
        x -= 1 << 64
    return (x >> n) & MASK


def programs():
    # D used to hold the shift count. As the second count it now holds
    # the first result. Also try an independent count and a live D.
    for first, second in (("shift-left", "shift-right"), ("shift-right", "shift-left"),
                          ("shift-right-signed", "shift-left")):
        for k in (0, 1, 2, 3, 31, 32, 33, 63, 64, 65):
            for count, dest, live in (("D", "D", False), (k, "X", True), (k, "D", False)):
                code = (f"(word X A) (word D {k}) (word D ({first} X {k})) "
                        f"(word {dest} ({second} D {count}))")
                if live:
                    code += " (word X (bit-xor X D))"
                values = []
                for a in INPUTS:
                    d = shift(first, a & MASK, k)
                    values.append(shift(second, d, d if count == "D" else k) ^ (d if live else 0))
                yield code, dest, values

    # Product in a new register or overwriting a factor. Overwrite a
    # factor, accumulator or product, and sometimes read the product again.
    for tmp in ("D", "X"):
        for dest in ("D", "X", "Y", "Z"):
            for op in ("+", "-"):
                code = (f"(word X A) (word Y (+ X 7)) (word Z (- X 13)) "
                        f"(word {tmp} (* X Y)) (word {dest} ({op} Z {tmp}))")
                live = dest != tmp and dest != "Z"
                if live:
                    code += f" (word {dest} (bit-xor {dest} {tmp}))"
                values = []
                for a in INPUTS:
                    d = a * (a + 7)
                    values.append(((a - 13 + (d if op == "+" else -d)) ^ (d if live else 0)) & MASK)
                yield code, dest, values

    # Keep values live across a diamond and backedge, including spills.
    code = " ".join(f"(word R{i} (+ A {i}))" for i in range(13))
    code += """ (word X R0) (word I 3) (loop top)
        (jump-unless-word (< X 0) positive) (word X 7) (jump join)
        (label positive) (word X (+ X I)) (label join)
        (word I (- I 1)) (jump-unless-word (> I 0) done) (again top) (label done)"""
    code += "".join(f" (word X (bit-xor X R{i}))" for i in range(13))
    values = []
    for a in INPUTS:
        x = a & MASK
        for i in (3, 2, 1):
            x = 7 if x >> 63 else (x + i) & MASK
        for i in range(13):
            x ^= (a + i) & MASK
        values.append(x)
    yield code, "X", values


def main(shen, directory):
    path = Path(directory) / "word-aliases.shen"
    path.parent.mkdir(parents=True, exist_ok=True)
    expected = []
    with path.open("w") as out:
        for n, (code, dest, values) in enumerate(programs()):
            print(f"(define-native alias.case{n} (A) {code} (return-word {dest}))", file=out)
            for a, x in zip(INPUTS, values):
                signed = x if x < 1 << 63 else x - (1 << 64)
                want = str(signed) if -(1 << 61) <= signed < 1 << 61 else f"the word {signed} does not fit in an integer"
                expected.append((code, a, want))
                arg = "(- -2305843009213693951 1)" if a == -(1 << 61) else a
                print(f'(output "answer ~A~%" (trap-error (alias.case{n} {arg}) (/. E (error-to-string E))))', file=out)
    result = subprocess.check_output([shen, "eval", "-m", "native", "-l", str(path)],
                                     env=dict(os.environ, SHEN_JIT_MAX_HEAP="256M"), timeout=60, text=True)
    rows = [line[7:] for line in result.splitlines() if line.startswith("answer ")]
    if len(rows) != len(expected):
        sys.exit(f"Expected {len(expected)} answers, got {len(rows)}")
    errors = [f"{code} with {a}: expected {want}, got {got}"
              for (code, a, want), got in zip(expected, rows) if want != got]
    print(f"{len(rows)} word alias checks, {len(errors)} failed")
    if errors:
        sys.exit("\n".join(errors[:5]))


if __name__ == "__main__":
    main(*sys.argv[1:])
