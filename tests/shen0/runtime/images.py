"""Restore shared and cyclic graphs and reject invalid images through the launcher."""
import os
from pathlib import Path
from struct import pack, unpack_from
import subprocess
from tempfile import TemporaryDirectory


def save(path):
    # Build in a named definition for permanent code and constants.
    # A dynamic argument keeps the pair out of the constant pool.
    source = """
    (define ah-capture X -> (/. Y (cons X (cons ah-name Y))))
    (define ah-build N ->
      (let G (absvector 10)
         P (cons N [])
         V (absvector 4096)
         B (shen-jit.string->bytes "12345678")
         R (shen-jit.bytes->pointer B 0 ah-name)
      (do (address-> V 0 P)
          (address-> V 1 G)
          (address-> G 0 424242)
          (address-> G 1 G)
          (address-> G 2 P)
          (address-> G 3 P)
          (address-> G 4 V)
          (address-> G 5 ah-name)
          (address-> G 6 (ah-capture P))
          (address-> G 7 (shen-jit.pointer-read-only R))
          (address-> G 8 (trap-error (simple-error "ah-err") (/. E E)))
          (address-> G 9 2305843009213693951)
          (set ah-graph G) 0)))
    (set ah-wide 2305843009213693951)
    (ah-build 42)
    """
    subprocess.run(["build/shen-jit", "--save", path, "eval", "-q", "-e", source],
                   env=dict(os.environ, SHEN_JIT_MAX_HEAP="1G"), check=True, timeout=30)


def escaped_root(image):
    # The small fixture normally packs its moving global in four bytes.
    # Re-encode just that slot in the wide form, keeping the same value.
    symbols, objects, words = unpack_from("<QQQ", image, 48)
    heap = 120 + (symbols // 4) * 20 + objects * 8
    root = image.index(pack("<QQ", 2607, 424242 * 4), heap) - heap + 1
    pos = heap + words * 8
    for table in range(3):
        while True:
            _, count = unpack_from("<II", image, pos)
            pos += 8
            if not count:
                break
            for _ in range(count):
                slot, = unpack_from("<I", image, pos)
                if table == 2 and slot == ((1 << 30) | root):
                    return (image[:pos] + pack("<IQ", (1 << 30) - 1, root)
                            + image[pos + 4:-16] + pack("<Q", len(image) + 8) + image[-8:])
                pos += 12 if slot == (1 << 30) - 1 else 4
    raise AssertionError("missing packed global")


def broken(image):
    # Locate the known fixture in the trusted image only.
    symbols, objects = unpack_from("<QQ", image, 48)
    program = 120 + (symbols // 4) * 20
    heap = program + objects * 8
    root = image.index(pack("<QQ", 2607, 424242 * 4), heap)
    fields = unpack_from("<10Q", image, root + 8)
    assert root > heap and fields[1] == root - heap + 1
    closure, pointer = (heap + (fields[i] & ~7) for i in (6, 7))
    string = image.index(pack("<Q", 8 << 8 | 15) + b"12345678", program)
    for name, at, word in [
        ("interior", root + 24, fields[2] + 8),
        ("wrong-tag", root + 24, fields[2] - 2),
        ("closure-entry", closure + 8, 1),
        ("owner", pointer + 16, fields[2]),
        ("address", pointer + 24, 1),
        ("no-type", string, 8 << 8 | 7),
    ]:
        yield name, image[:at] + pack("<Q", word) + image[at + 8:]


def corruptions(image):
    for length in (0, 119, 135, len(image) - 1):
        yield f"short-{length}", image[:length]

    def change(at, data):
        return image[:at] + data + image[at + len(data):]

    for at in (0, 4, 40, 48, len(image) - 16, len(image) - 1):
        yield f"flip-{at}", change(at, bytes([image[at] ^ 1]))
    for at in (56, 64):
        yield f"oversize-{at}", change(at, b"\xff" * 8)

    # Locate an installed code object in the trusted base fixture, without
    # depending on symbol numbering or the order of kernel definitions.
    symbols, objects, heap = unpack_from("<3Q", image, 48)
    start = 120 + (symbols // 4) * 20
    roots = start + (objects + heap) * 8
    live = next(i for i in range(120, start, 20) if unpack_from("<I", image, i)[0])
    yield "bad-symbol-cell", change(live + 12, bytes(8))
    yield "symbol-names-symbol", change(live, pack("<I", (3 << 30) | 6))
    yield "free-list", change(96, pack("<Q", symbols // 4 + 1))
    yield "root-terminator", change(len(image) - 24, pack("<I", 1))
    yield "root-count", change(roots + 4, b"\xff" * 4)
    yield "oversize-string", change(start, b"\x0f" + b"\xff" * 7)
    base = 1 << 61
    for code in range(start, start + objects * 8, 8):
        if image[code:code + 16] != b"\x47" + bytes(15):
            continue
        ref = unpack_from("<Q", image, code + 64)[0]
        blob = start + ref - base - 1
        if start <= blob < roots and image[blob] == 23:
            break
    else:
        raise AssertionError("no installed program bytecode")
    yield "constant-range", change(code + 40, b"\xff" * 8)
    yield "misplaced-symbol", change(code, pack("<Q", 31))
    yield "shared-code", change(code, pack("<Q", 199))
    yield "native-entry", change(code + 8, pack("<Q", 1))
    for name, value in [("interior", ref + 8), ("wrong-tag", ref + 2),
                        ("past-end", base + objects * 8 + 1)]:
        yield name, change(code + 64, pack("<Q", value))
    size = unpack_from("<Q", image, blob)[0] >> 8
    assert size >= 5
    data = blob + 8
    yield "unknown-op", change(data, b"\xfe\x01")  # rotated opcode 127
    yield "word-overflow", change(data, b"\x80" * 4 + b"\x10")
    yield "nonminimal", change(data, b"\x80\x00")
    yield "unterminated", change(data + size - 1, b"\x80")
    # OP_CLOSURE with two zero operands and more captures than remaining bytes.
    yield "capture-count", change(data, b"\x06\x00\x00\xfe\x7f")


def check():
    data = Path("build/shen-jit.img").read_bytes()
    limit = 4 * 1024 * 1024
    args = ["eval", "-e", "(+ 20 22)"]

    def run(path, stdin=b""):
        return subprocess.run(["build/shen-jit", "--image", path, *args], input=stdin,
                              capture_output=True, timeout=10)

    with TemporaryDirectory() as directory:
        path = Path(directory) / "input.img"
        for raw in (data, b"prefix!" + data + data, bytes(limit - len(data)) + data):
            path.write_bytes(raw)
            for result in (run(path), run("/dev/stdin", raw)):
                assert (result.returncode, result.stdout) == (0, b"42\n"), result
        bad = list(corruptions(data))
        # Both paths accept prefixes beyond the old pipe limit. The
        # seekable path skips a sparse prefix larger than a GiB.
        larger = bytes(limit + 1 - len(data)) + data
        path.write_bytes(larger)
        assert run(path).stdout == b"42\n"
        assert run("/dev/stdin", larger).stdout == b"42\n"
        with path.open("wb") as f:
            f.seek((1 << 30) + 1 - len(data))
            f.write(data)
        assert run(path).stdout == b"42\n"
        save(path)
        graph = path.read_bytes()
        path.write_bytes(escaped_root(graph))
        expr = """(let G (value ah-graph) _ (shen-jit.collect)
                    (and (shen-jit.same? G (<-address G 1))
                         (shen-jit.same? (<-address G 2) (<-address G 3))
                         (= 42 (hd (<-address G 2)))))"""
        assert subprocess.check_output(["build/shen-jit", "--image", path, "eval", "-e", expr],
                                       timeout=10) == b"true\n"
        bad.extend(broken(graph))
        bad.append(("empty", b""))
        for name, raw in bad:
            path.write_bytes(raw)
            result = run(path)
            assert result.returncode > 0 and not result.stdout, (name, result)
    print("File and pipe restoration matched, rejected", len(bad), "invalid files")


check()
