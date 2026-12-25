"""Unaligned ELF64 relocation writes, static words and stable arena handles across rehashes."""
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from support import NEW, NATIVE, build, host, launch, run as execute

ENCODER = r"""
(layout rela (offset 8) (info 8) (addend 8))
(record relocation (symbol : u32) (kind : u32))

(define wrote? {(result.t (i32 * usize)) --> boolean}
  (:ok _) -> true
  (:err _) -> false)

\\ The destination stays with the caller. Reject a short row before
\\ writing any field. All offsets fit after the subtraction check.
(define encode {(span u8) --> usize --> i64 --> (ref relocation) --> i64 --> i32}
  B Start Offset R Addend ->
    (let N (length B)
      (if (and (<= Start N) (<= (size-of rela) (wrap- N Start)))
          (let Info (bit-or (shl (i64.from-u32 (relocation.symbol R)) 32)
                            (i64.from-u32 (relocation.kind R)))
            (if (and (wrote? (branch-le B (wrap+ Start (offset-of rela offset))
                                        (size-of rela offset) Offset))
                     (wrote? (branch-le B (wrap+ Start (offset-of rela info))
                                        (size-of rela info) Info))
                     (wrote? (branch-le B (wrap+ Start (offset-of rela addend))
                                        (size-of rela addend) Addend)))
                42
                2))
          7)))
"""


def static_words(root, args):
    # A word needs padding after i32. Writes keep its high half and leave
    # the fields on both sides alone. Main also runs before any write.
    source, image = root / "words.shen", root / "image"
    text = """(namespace state (export check)
(constant seed 1311768467463790320)
(static cell (before : i32 7) (word : usize #seed) (after : i32 -9) (last : usize 4294967295))
(define around {i32 --> boolean}
  _ -> (and (= (cell.before) 7) (= (cell.after) -9)))
(define swap {usize --> usize}
  X -> (let Old (cell.word)
         (do (cell.word-> X) Old)))
(define count {i32 --> usize}
  0 -> (cell.last)
  N -> (do (cell.last-> (wrap+ (cell.last) 4294967297)) (count (wrap- N 1))))
(define check {i32 --> i32}
  _ -> (cases (not (= (cell.word) #seed)) 1
              (not (= (swap (usize.of-halves 2147483648 1)) #seed)) 2
              (not (= (swap 0) (usize.of-halves 2147483648 1))) 3
              (not (= (count 3) 17179869186)) 4
              (not (= (cell.word-> 81985529216486895) 81985529216486895)) 5
              (not (= (cell.word) 81985529216486895)) 6
              (not (around 0)) 7
              true 42)))
(define main {i32 --> i32} N -> (state.check N))"""
    source.write_text(text)
    host(NEW, *args, source, image)
    execute(launch(root, "words", image.read_bytes()), 42)

    layout = struct.pack("<i4xQi4xQ", 7, 1311768467463790320, -9, 2**32 - 1)
    for target in ("linux-arm64", "linux-x86-64", "macos-arm64"):
        assert build(root, target, source).count(layout) == 1, target

    for before, after, reason in [
        ("(last : usize 4294967295)", "(last : usize 4294967295.5)", b"not an exact usize literal"),
        ("(last : usize 4294967295)", "(last : usize -1)", b"not an exact usize literal"),
        ("(last : usize 4294967295)", "(last : i64 0)", b"invalid field type"),
        ("(cell.word-> X)", "(cell.word-> (i32.truncate-usize X))", b"type error"),
        ("(cell.word-> X)", "(cell.before-> X)", b"type error"),
        ("(cell.word-> X)", "(cell.missing-> X)", b"undefined function cell.missing->"),
    ]:
        assert before in text
        source.write_text(text.replace(before, after))
        host(NEW, *args, source, image, reject=reason)
    for forms, body, reason in [
        ("(static cell (n : i32 0))", "(cell.n 1)", b"cell.n takes no arguments"),
        ("(static cell (n : i32 0))", "(cell.n->)", b"cell.n-> takes one value"),
        ("(static cell (n : i32 0))", "(invoke cell.n 1)", b"cell.n is not a static callback"),
        ("(static cell (n : i32 0) (n : i32 1))", "0", b"duplicate definition of cell.n"),
        ("(static cell (n : i32 0))\n(define cell.n {i32 --> i32} N -> N)", "0", b"duplicate definition of cell.n"),
        ("(static cell (n i32 0))", "0", b"invalid or duplicate field in cell"),
        ("(static-array cells i32 4)", "(cells)", b"cells takes an index"),
        ("(static-array cells i32 4)", "(cells-> 1)", b"cells-> takes an index and a value"),
        ("(static-array cells i32 4)", "(cells 4)", b"index outside an array of 4"),
        ("(static-array cells u8 4)", "(cells 0)", b"cells is a view, use at and put-byte"),
        ("(static-array cells i32 4)\n(define cells {i32 --> i32} N -> N)", "0", b"duplicate definition of cells"),
        ("(static-array length i32 4)", "0", b"invalid static-array declaration"),
        ("(static hook (run : fn-i32 f))\n(define f {i32 --> i32} N -> N)", "(hook.run)", b"call hook.run with invoke"),
        ("(static hook (run : fn-i32 f))\n(define f {i32 --> i32} N -> N)", "(hook.run-> f)", b"hook.run-> takes (fn F)"),
    ]:
        source.write_text(f"{forms}\n(define main {{i32 --> i32}} N -> {body})")
        host(NEW, "compile.shen", "linux-arm64", source, image, reject=reason)


def run():
    system = NATIVE.split("-")[0]
    linux = system == "linux"
    args = ("compile.shen", NATIVE) if linux else ("macos.shen",)
    signature = "{i32 --> usize --> i32} N _" if linux else "{i32 --> i32} N"
    header = f"({system} layout encoder files)\n"
    main = f"""
(define main {signature} ->
  (let B (stack-bytes 25)
       Start (cases (= N 1) (usize.of 1)
                    (= N 2) (usize.of 2)
                    true (usize.of-halves 4294967295 4294967295))
       R (stack-record relocation)
       _ (relocation.symbol-> R 2147483649)
       _ (relocation.kind-> R 3)
       Status (encode B Start 305419896 R -7)
    (if (= ({system}.write-all 1 (read-only B)) 0) Status 3)))
"""
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        static_words(root, args)
        source, image = root / "rela.shen", root / "image"
        source.write_text(header + ENCODER + main)
        host(NEW, *args, source, image)
        full = image.read_bytes()
        source.write_text(header.replace("encoder", "encoder branches") + ENCODER + main)
        host(NEW, *args, source, image)
        assert image.read_bytes() == full
        source.write_text(header.replace("encoder", "branches") + ENCODER + main)
        host(NEW, *args, source, image)
        for service, data in [("encoder", full), ("branches", image.read_bytes())]:
            exe = launch(root, service, data)
            row = struct.pack("<QQq", 305419896, (2147483649 << 32) | 3, -7)
            for extra, status, expected in [(0, 42, b"\0" + row), (1, 7, bytes(25)), (2, 7, bytes(25))]:
                result = subprocess.run([exe] + ["x"] * extra, capture_output=True, timeout=10)
                assert (result.returncode, result.stdout, result.stderr) == (status, expected, b""), result

        source.write_text(header + ENCODER + f"(define main {signature} -> (offset-of rela missing))")
        host(NEW, *args, source, image, reject=b"unknown layout or field missing")
        source.write_text(header + ENCODER + f"(define main {signature} -> (i32.bits-u32 (relocation.kind 1)))")
        host(NEW, *args, source, image, reject=b"type error")


if __name__ == "__main__":
    run()
