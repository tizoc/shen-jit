"""Stack storage is measured in bytes, view bounds in elements."""
from pathlib import Path
import signal
import subprocess
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute


def run():
    driver = ("macos.shen",) if NATIVE == "macos-arm64" else ("compile.shen", NATIVE)
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source, image = root / "scratch.shen", root / "image"

        def check(body, reject=None):
            source.write_text(f"(define main {{i32 --> i32}} N -> {body})")
            host(NEW, *driver, source, image, reject=reject)

        check("""(let A (stack-i32 64)
                      B (stack-i32 5)
                      Empty (stack-i32 0)
                      _ (put-i32 A 63 -10)
                      _ (put-i32 B 4 52)
                   (if (and (= (length A) 64) (= (length B) 5)
                            (= (length Empty) 0) (= (at A 62) 0) (= (at B 0) 0))
                       (wrap+ (at A 63) (at B 4))
                       1))""")
        execute(launch(root, "scratch", image.read_bytes()), 42)
        for size in ("-1", "65"):
            check(f"(let A (stack-i32 {size}) 42)", b"literal size in 0..64")
        check("(let A (stack-i32 N) 42)", b"type error")
        check("(let A (stack-i32 0) (at A 0))", b"unproved i32")
        check("(let A (stack-i32 64) (do (put-i32 A 64 0) N))", b"unproved i32")
        check("(let A (stack-i32 2) A (stack-i32 1) (at A 1))", b"unproved i32")
        check("(let V (let A (stack-i32 1) (read-only A)) N)", b"stack view")
        check("(let A (stack-i32 1) (main N))", b"self tail transfer")

        # ARM64 reaches slots up to 32,752 bytes above the stack pointer.
        for bindings, reject in [(120, None), (121, b"stack slot beyond ARM64's 32 KiB range")]:
            source.write_text("(define main {i32 --> i32} N -> " + "(let A (stack-bytes 256) " * bindings
                              + "N" + ")" * (bindings + 1))
            host(NEW, "compile.shen", "linux-arm64", source, image, reject=reject)

        # One unaligned word ends exactly at the end of the view.
        # Both operands run once in order. The index expression updates
        # a byte through the writable alias before the load.
        check("""(let B (stack-bytes 9 [0 1 0 3 4 5 6 7 255])
                      X (read-le64 (do (put-byte B 1 (wrap+ (at B 1) 1)) (read-only B))
                                   (do (put-byte B 2 (wrap+ (at B 2) (at B 1))) (usize.of 1)))
                   (if (and (= X (usize.of-halves 4278650373 67305986))
                            (= (read-le16 B 7) 65287)
                            (= (read-le32 B 5) 4278650373))
                       42 0))""")
        execute(launch(root, "unaligned", image.read_bytes()), 42)
        trap = signal.SIGILL if NATIVE == "linux-x86-64" else signal.SIGTRAP
        for width in (16, 32, 64):
            last = 8 - width // 8
            check(f"""(let I (if (= N 3) (usize.of-halves 4294967295 4294967295)
                                  (wrap+ {last} (usize.from-u32 (u32.bits-i32 (wrap- N 1)))))
                          (i32.truncate-usize (read-le{width} (bytes "01234567") I)))""")
            exe = launch(root, f"le{width}", image.read_bytes())
            execute(exe, 48 + last)
            execute(exe, -trap, "short")
            execute(exe, -trap, "wrapped", "offset")
        # A later short read must not trap before the write between loads.
        # The first read must still trap before the write if it is short.
        check("""(let B (bytes "01234567")
                      I (if (= N 1) (usize.of 0)
                            (if (= N 2) (usize.of 1) (usize.of 5)))
                      X (read-le32 B I)
                      _ (write-bytes 1 "a")
                      Y (read-le32 B (wrap+ I 4))
                   (i32.truncate-usize (wrap+ X Y)))""")
        exe = launch(root, "read-order", image.read_bytes())
        for args, status, output in [((), 100, b"a"), (("later",), -trap, b"a"),
                                     (("first", "short"), -trap, b"")]:
            result = subprocess.run([exe, *args], capture_output=True, timeout=10)
            assert (result.returncode, result.stdout, result.stderr) == (status, output, b""), result

        # A guard on an outer name cannot discharge the inner check,
        # even when the program discards the loaded word.
        check("""(let B (bytes "abcd")
                   (if (>= (length B) 4)
                       (let B (bytes "abc") (do (read-le32 B 0) N))
                       0))""")
        execute(launch(root, "short-view", image.read_bytes()), -trap)
        check("(let W (stack-i32 2) (i32.truncate-usize (read-le32 W 0)))", b"type error")
