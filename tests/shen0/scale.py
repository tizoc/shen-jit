"""Check the executable budget. Run from the root with python3 -B tests/shen0/scale.py."""
from pathlib import Path
from struct import unpack_from
import subprocess
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, host, launch, run

LIMIT = 512 * 1024


def compile_case(root, target, source, output, overflow=False):
    src, dest = root / "scale.shen", root / "image"
    src.write_text(source)
    dest.write_bytes(b"previous")
    mac = target == "macos-arm64"
    driver = ("macos.shen", "--strip") if mac else ("compile.shen", "--strip", "--report", target)
    error = b"code and literals exceed 512 KiB" if overflow else None
    report = host(NEW, *driver, src, dest, reject=error)
    image = dest.read_bytes()
    if overflow:
        assert image == b"previous"
        return
    if mac:
        assert image[176:182] == b"__text"
        size, start = unpack_from("<QI", image, 216)
        size += len(output)  # Mach-O __text excludes the following literals.
    else:
        start, = unpack_from("<Q", image, 24)
        assert start == 176
        size = len(image) - start
        assert f"budget {size} remaining {LIMIT - size}".encode() == report.splitlines()[1]
    assert start + size <= len(image)
    assert image[start:start + size].endswith(output)
    if target == NATIVE:
        exe = launch(root, f"test-{size}", image)
        result = subprocess.run([exe], capture_output=True, timeout=10)
        assert (result.returncode, result.stdout, result.stderr) == (42, output, b"")
        run(exe, 13, "skip")
    return size - len(output)


def literals(root, target, length, overflow=False):
    # Eight different literals keep each below the individual 65535-byte limit.
    n, extra = divmod(length, 8)
    chunks = [c * (n + (i < extra)) for i, c in enumerate("abcdefgh")]
    writes = " ".join(f'(write-bytes 1 "{chunk}")' for chunk in chunks)
    source = f"(define main {{i32 --> i32}} N -> (if (= N 1) (do {writes} 42) 13))"
    return compile_case(root, target, source, "".join(chunks).encode(), overflow)


def branches(root, target, count, overflow=False):
    # After single-site expansion the conditional skips the whole write sequence.
    calls = " ".join(f"(f{i} N)" for i in range(count))
    main = f"(define main {{i32 --> i32}} N -> (if (= N 1) (do {calls} 42) 13))"
    writes = '(write-bytes 1 "x") ' * 32
    functions = [f"(define f{i} {{i32 --> i32}} N -> (do {writes} N))" for i in range(count)]
    return compile_case(root, target, "\n".join([main, *functions]), b"x" * (32 * count), overflow)


def split_image(root, target):
    # On ELF the literals precede code. On Mach-O the last static slot
    # lies beyond both code and literals. Exercise both address patches.
    src, dest = root / "split.shen", root / "split"
    mac = target == "macos-arm64"
    driver = ("macos.shen",) if mac else ("compile.shen", target)
    output = b"z" * 65000
    writes = " ".join(['(write-bytes 1 "' + output.decode() + '")'] * 8)
    source = f"""(pre.array table i32 65536)
(define main {{i32 --> i32}} N ->
  (do (pre.put table 65535 N) {writes} (pre.get table 65535)))"""
    src.write_text(source)
    host(NEW, *driver, src, dest)
    image = dest.read_bytes()
    if mac:
        start, size = unpack_from("<QQ", image, 296)
        assert start % 16384 == 0 and start >= 520000 and size >= 262144
    else:
        page = 65536 if target == "linux-arm64" else 4096
        entry, = unpack_from("<Q", image, 24)
        start, _, _, _, size = unpack_from("<5Q", image, 184)
        assert 520000 <= entry < start and entry % page == start % page == 0
        assert size == 262144
    if target == NATIVE:
        exe = launch(root, "split-test", image)
        result = subprocess.run([exe], capture_output=True, timeout=10)
        assert (result.returncode, result.stdout, result.stderr) == (1, output * 8, b"")
    src.write_text("(pre.array extra u8 1)\n" + source)
    host(NEW, *driver, src, dest, reject=b"static storage exceeds 256 KiB")
    assert dest.read_bytes() == image


def guest_writers(root):
    # Execute the shared size checks as guest code, including unsigned underflow.
    linux = NATIVE.startswith("linux")
    signature = "{i32 --> usize --> i32} _ _" if linux else "{i32 --> i32} _"
    source = root / "writers.shen"
    source.write_text(f"""({NATIVE.split('-')[0]} elf-writer macho-writer)
(define fits? {{usize --> usize --> usize --> boolean --> boolean}}
  Code Lit Mem Expected ->
    (and (= Expected (> (elf.size 183 Code Lit 0 Mem) 0))
         (= Expected (> (elf.size 62 Code Lit 0 Mem) 0))
         (= Expected (> (macho.size Code Lit Mem (bytes "")) 0))))

(define main {signature} ->
  (if (and (fits? 524284 3 262143 true)
           (fits? 524284 4 262144 true)
           (fits? 524284 5 262144 false)
           (fits? 524288 0 262144 true)
           (fits? 524292 0 0 false)
           (fits? 4 0 262145 false))
      42
      1))""")
    driver = ("compile.shen", NATIVE) if linux else ("macos.shen",)
    dest = root / "unsigned"
    host(NEW, *driver, source, dest)
    run(launch(root, "writers", dest.read_bytes()), 42)


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        guest_writers(Path(tmp))
        for target in TARGETS:
            root = Path(tmp)
            split_image(root, target)
            code = literals(root, target, 16384)
            for limit in (65536, 262144, LIMIT):
                for delta in (-1, 0, 1):
                    size = limit + delta
                    emitted = literals(root, target, size - code, size > LIMIT)
                    if size <= LIMIT:
                        assert emitted == code, (target, size, emitted, code)
            # Compact x86-64 encodings need more functions to cross 256 KiB.
            count = 200 if target == "linux-x86-64" else 144
            large = branches(root, target, count)
            assert 262144 < large < LIMIT
            branches(root, target, count * 2, overflow=True)
            print(target, "passed budget boundaries and", large, "bytes of instructions")
