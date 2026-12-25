"""Literal substitution must emit exactly the corresponding decimal program."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, host, launch, run as execute


def run():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        named(root)
        src = root / "constant.shen"
        image = root / "image"
        text = """(define main {i32 --> i32}
  N ->
    (let-constant K (hex "2a")
      (if (= (u64.of-halves (hex "FEEDFACF") (hex "ffffffff"))
             (u64.of-halves 4277009103 4294967295))
          (let M (let-constant K 1 (wrap+ N K))
               K (wrap+ M K)
            (wrap- K M))
          0)))"""
        decimal = """(define main {i32 --> i32}
  N -> (if (= (u64.of-halves 4277009103 4294967295)
              (u64.of-halves 4277009103 4294967295))
           (let M (wrap+ N 1) K (wrap+ M 42) (wrap- K M))
           0))"""
        for target in TARGETS:
            args = ("macos.shen",) if target == "macos-arm64" else ("compile.shen", target)
            src.write_text(decimal)
            host(NEW, *args, src, image)
            expected = image.read_bytes()
            src.write_text(text)
            host(NEW, *args, src, image)
            assert image.read_bytes() == expected
            if target == NATIVE:
                execute(launch(root, "constant", expected), 42)
        src.write_text("""(define main {i32 --> i32}
  _ -> (let-constant K (hex "02")
         (let-constant L K
           (let B (stack-bytes L [41 1]) K (wrap+ (i32.from-u8 (at B 0)) K)
             (wrap- K 1)))))""")
        host(NEW, "macos.shen" if NATIVE == "macos-arm64" else "compile.shen",
             *([] if NATIVE == "macos-arm64" else [NATIVE]), src, image)
        execute(launch(root, "buffer", image.read_bytes()), 42)
        for expr, reason in [('(hex "")', b"one to eight"),
                             ('(hex "0100000000")', b"one to eight"),
                             ('(hex "G0")', b"invalid hexadecimal digit"),
                             ('(hex "FFFFFFFF")', b"exact i32 literal"),
                             ('(let-constant K (do N 2) K)', b"integer literal")]:
            src.write_text(f"(define main {{i32 --> i32}} N -> {expr})")
            msg = host(NEW, "compile.shen", "linux-arm64", src, image, reject=reason)
            assert bytes(src) in msg, msg
        for expr, reason in [('(hex)', b"expected (hex Digits)"),
                             ('(hex "1" "2")', b"expected (hex Digits)"),
                             ('(let-constant A 1)', b"expected (let-constant"),
                             ('(let-constant A 1 B 2 A)', b"expected (let-constant")]:
            prefix = "(define main {i32 --> i32} N -> (wrap+ N "
            src.write_text(prefix + expr + "))")
            msg = host(NEW, "compile.shen", "linux-arm64", src, image, reject=reason)
            assert f'["{src}" 1 {len(prefix)} {len(prefix + expr)}]'.encode() in msg, msg
        # An unrelated source loaded into the host keeps its own vocabulary.
        (root / "late.shen").write_text("""(define hex X -> X)
(define let-constant X Y Z -> Z)
(if (= (let-constant 1 2 (hex 9)) 9) true (error "macro leak"))""")
        src.write_text(f"""(module.load "tools/shen0/compiler.shenmod")
(module.load "tools/shen0/arm.shenmod")
(load "{root / 'late.shen'}")""")
        host(root, src.name)


def named(root):
    src, image = root / "named.shen", root / "image"
    names = """(constant answer (hex "2a"))
(enum op move (load 7) store)
(enum sign (negative -1) zero)
(constant mask 4294967295)
(enum end (last 2305843009213693951) (first -2305843009213693951))
"""
    body = """(define answer {u8 --> i32}
  #op.move -> #answer
  X -> #sign.negative where (<= X #op.store)
  _ -> #sign.zero)
(define main {i32 --> i32}
  N -> (let B (stack-bytes #op.store)
            _ (put-byte B #op.load #op.move)
         (if (and (= (type #end.last i64) 2305843009213693951)
                  (= (type #end.first i64) -2305843009213693951)
                  (= (u64.of-halves #mask #mask) (u64.of-halves 4294967295 4294967295))
                  (= (answer #op.load) -1)
                  (= (answer 9) 0))
             (answer (at B #op.load))
             1)))"""
    decimal = body
    for key, value in [("answer", 42), ("op.move", 0), ("op.load", 7), ("op.store", 8),
                       ("sign.negative", -1), ("sign.zero", 0), ("mask", 4294967295),
                       ("end.last", 2**61 - 1), ("end.first", -2**61 + 1)]:
        decimal = decimal.replace("#" + key, str(value))
    manifest = root / "names.program"
    manifest.write_text('(pre.program app) (source app "named.shen" ids) (source ids "ids.shen")')
    (root / "ids.shen").write_text(names)
    for target in TARGETS:
        driver = ("macos.shen",) if target == "macos-arm64" else ("compile.shen", target)
        src.write_text(decimal)
        host(NEW, *driver, src, image)
        expected = image.read_bytes()
        src.write_text(body + "\n" + names)
        host(NEW, *driver, src, image)
        assert image.read_bytes() == expected
        src.write_text(body)
        host(NEW, driver[0], "--program", *driver[1:], manifest, image)
        assert image.read_bytes() == expected
        if target == NATIVE:
            execute(launch(root, "named", expected), 42)

    def reject(source, reason):
        src.write_text(source)
        image.write_bytes(b"old")
        msg = host(NEW, "compile.shen", "linux-arm64", src, image, reject=reason)
        assert bytes(src) in msg and image.read_bytes() == b"old", msg
        return msg

    prefix = '(define main {i32 --> i32} _ -> (wrap+ 1 '
    msg = reject(prefix + '#missing))', b'undeclared constant #missing')
    assert f'["{src}" 1 {len(prefix)} {len(prefix)+8}]'.encode() in msg, msg
    for declaration, reason in [
        ("(constant answer 1)", b"duplicate constant"),
        ("(constant op.move 1)", b"duplicate constant"),
        ("(enum op other)", b"duplicate enum"),
        ("(enum x a a)", b"duplicate constant"),
        ("(enum x a (b 0))", b"duplicate enum value"),
        ("(enum x (a 2305843009213693951) b)", b"integer overflow"),
        ("(enum x)", b"invalid constant or enum"),
        ("(enum x (a 1 2))", b"invalid constant name"),
        ("(enum x (a 1.5))", b"exact integer"),
        ("(constant k 2305843009213693952)", b"exact integer"),
        ("(constant k (wrap+ 1 2))", b"exact integer"),
        ("(constant X 1)", b"invalid constant name"),
        ("(constant #x 1)", b"invalid constant name"),
    ]:
        reject(names + declaration + "\n" + body, reason)
    for clause, reason in [("#k -> 1", b"unsupported literal pattern"),
                           ("X -> 1 where (<= X #k)", b"not an exact u8 literal")]:
        reject("(constant k 256)\n"
               f"(define test {{u8 --> i32}} {clause} _ -> 0)\n"
               "(define main {i32 --> i32} _ -> (test 0))", reason)

    for t in ("i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "usize", "word.t"):
        bits = 64 if t in ("usize", "word.t") else int(t[1:])
        top = min(2**61, 2**(bits - int(t.startswith("i")))) - 1
        test = f"(define main {{i32 --> i32}} _ -> (if (= (type #k {t}) {top}) 42 1))"
        src.write_text(f"(constant k {top})" + test)
        host(NEW, "compile.shen", "linux-arm64", src, image)
        if bits < 64:
            reject(f"(constant k {top + 1})" + test, b"not an exact")
            if t.startswith("i"):
                reject(f"(constant k {-top - 2})" + test, b"not an exact")
        if not t.startswith("i"):
            reject("(constant k -1)" + test, b"not an exact")


if __name__ == "__main__":
    run()
