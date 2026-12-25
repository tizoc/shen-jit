"""A diagnosed trap must still terminate the process at the failing check."""
from pathlib import Path
import signal
import subprocess
from tempfile import TemporaryDirectory

from support import build, launch, NATIVE, NEW, TARGETS, host, run as execute


def run():
    with TemporaryDirectory() as temp:
        root = Path(temp)
        src = root / "checks.shen"
        flags = ("--diagnose-traps", "--strip")
        # A frameless leaf reaches the stub with just a return address.
        # Align rsp before the two pushes and the Win64 home slots.
        src.write_text("(define main {i32 --> i32} N -> (+ N 1))")
        host(NEW, "compile.shen", *flags, "windows-x86-64", src, root / "win")
        win = (root / "win").read_bytes()
        assert b"_write" in win and b"integer overflow in main" in win
        assert bytes.fromhex("48 83 e4 f0 52 52 48 83 ec 20") in win

        cases = [
            ("(+ N 2147483647)", "integer overflow"),
            ("(do (i64.checked-quot 4 0) N)", "division by zero"),
            ("(do (i64.checked-rem (i64.of-halves 2147483648 0) -1) N)", "division overflow"),
            ('(do (read-le32 (bytes "abc") 0) N)', "byte range out of bounds"),
            ("(let R (stack-record row) I (usize.of 2) (row.data R I))", "index out of bounds"),
        ]
        for i, (body, reason) in enumerate(cases):
            prefix = "(defstruct row (data : (array i32 2))) (mutable row)\n" if "stack-record" in body else ""
            src.write_text(prefix + f"(define main {{i32 --> i32}} N -> {body})")
            message = f"Shen/0 trap: {reason} in main".encode()
            for target in TARGETS:
                image = build(root, target, src, *flags)
                assert message in image, (target, body)
                if target == NATIVE:
                    result = subprocess.run([launch(root, f"failure{i}", image)], capture_output=True, timeout=5)
                    assert result.returncode in (-signal.SIGILL, -signal.SIGTRAP), result
                    assert result.stderr.startswith(message) and bytes(src) in result.stderr, result

        src.write_text('(define main {i32 --> i32} N -> (do (at (bytes "a") (usize.from-u32 (u32.bits-i32 N))) N))')
        build(root, NATIVE, src, *flags, reject=b"unproved byte access")

        # Two identical expressions have different source ranges even when
        # inlined. Only the second expression is reached with argc == 1.
        expr = "(+ X 2147483647)"
        program = f"""(define plus {{i32 --> i32}} X -> (if (= X 0) {expr} {expr}))
(define main {{i32 --> i32}} N -> (plus N))"""
        src.write_text(program)
        start = program.rindex(expr)
        plain = build(root, NATIVE, src)
        assert b"Shen/0 trap:" not in plain
        image = build(root, NATIVE, src, *flags, "--smt")
        result = subprocess.run([launch(root, "second", image)], capture_output=True, timeout=5)
        assert b"in plus " in result.stderr and f"1 {start} {start + len(expr)}]".encode() in result.stderr, result
        src.write_text("""(define main {i32 --> i32} N ->
          (if (= (i64.checked-quot 7 -1) -7) (+ N 41) 0))""")
        execute(launch(root, "success", build(root, NATIVE, src, *flags)), 42)
        host(NEW, "compile.shen", *flags, "--diagnose-traps", NATIVE, src, root / "out", reject=b"usage:")


if __name__ == "__main__":
    run()
