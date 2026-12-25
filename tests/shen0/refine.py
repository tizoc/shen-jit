"""Direct call preconditions and guarantees on normal returns."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NEW, host
from type_cases import check

READ = """(define get-byte {B : (slice u8) --> I : usize --> u8}
  {requires (< I (length B))}
  Bytes K -> (at Bytes K))
"""
DIV = """(define divide {usize --> D : usize --> usize}
  {requires (not (= D 0))}
  X Y -> (quot X Y))
"""
MAIN = "(define main {i32 --> i32} N -> 42)"


def calls(root):
    # Labels are independent of clause variables, even in normalized patterns.
    scoped = """(namespace access (export read-at)
(define requires {usize --> usize} X -> X)
""" + READ + DIV + """(define read-at
  {B : (slice u8) --> I : usize --> D : usize --> boolean --> usize}
  {requires (< I (length B)) (> D 0)}
  X J Y true -> (divide (usize.from-u8 (get-byte X J)) Y)
  X J Y false -> (read-at X J Y true)))"""
    caller = """
(define guarded {(slice u8) --> usize --> usize --> i32}
  B I D -> (if (and (< I (length B)) (not (= D 0)))
               (let Alias B K I (i32.truncate-usize (access.read-at Alias K D false)))
               0))
(define main {i32 --> i32} N -> (guarded (bytes "T") 0 2))"""
    check(root, scoped + caller)
    for guard in ("(< I (length B))", "(not (= D 0))"):
        check(root, scoped + caller.replace(guard, "true"), b"cannot prove access.read-at requires")
    check(root, scoped.replace("read-at X J Y true", "read-at X (usize.inc J) Y true") + caller,
          b"cannot prove access.read-at requires")

    # The callee can assume both facts. Its caller still has to supply each one.
    code = """(define store-byte
  {Out : (span u8) --> I : usize --> (span u8)}
  {borrows Out} {requires (< I (length Out))}
  B K -> (put-byte B K 42))
(define main {i32 --> i32} N ->
  (let B (stack-bytes 1) C (store-byte B 0) (i32.from-u8 (at C 0))))"""
    check(root, code)
    check(root, code.replace("{borrows Out} {requires (< I (length Out))}",
                             "{requires (< I (length Out))} {borrows Out}"))
    check(root, code.replace("store-byte B 0", "store-byte B 1"), b"cannot prove store-byte")
    check(root, READ + '(define main {i32 --> i32} N -> (i32.from-u8 (get-byte (bytes "*") 0)))')
    check(root, DIV + "(define main {i32 --> i32} N -> (i32.truncate-usize (divide 84 2)))")
    check(root, DIV + "(define main {i32 --> i32} N -> (i32.truncate-usize (divide 84 0)))",
          b"cannot prove divide")

    check(root, READ + '(define main {i32 --> i32} N -> (i32.from-u8 (get-byte (bytes "") 0)))',
          b"cannot prove get-byte")
    check(root, DIV + """(define wrong {usize --> usize --> usize}
  X Y -> (if (> X 0) (let X Y (divide 84 X)) 0))""" + MAIN, b"cannot prove divide")

    widths = ("u8", "u16", "u32", "u64", "usize")
    check(root, "".join(f"""(define mod-{t} {{{t} --> D : {t} --> {t}}}
  {{requires (> D 0)}} N D -> (rem N D))
(define guarded-{t} {{{t} --> {t} --> {t}}}
  N D -> (if (= D 0) N (mod-{t} N D)))
""" for t in widths) + MAIN)

    # A proof belongs to a binding and range, never a mutable projection.
    for use in ("(get-byte C I)", "(let I J (get-byte B I))", "(get-byte B (usize.inc I))"):
        bad = READ + f"""(define unused {{(slice u8) --> (slice u8) --> usize --> usize --> u8}}
  B C I J -> (if (< I (length B)) {use} 0))""" + MAIN
        report = check(root, bad, b"cannot prove get-byte requires")
        start = bad.index("(get-byte ", len(READ))
        end = start + len(use) if use.startswith("(get-byte") else start + len("(get-byte B I)")
        assert f" {start} {end}]".encode() in report, report

    check(root, DIV + """(defstruct box (n : usize))
(mutable box)
(define stale {(ref box) --> usize}
  B -> (if (= (box.n B) 0) 0 (do (box.n-> B 0) (divide 84 (box.n B)))))""" + MAIN,
          b"cannot prove divide")


def declarations(root):
    for predicate, why in [
            ("", b"needs a predicate"), ("(< I (length Missing))", b"parameter label"),
            ("(< B (length I))", b"usize index"), ("(> B 0)", b"unsigned"),
            ("(> Result 0)", b"parameter label"), ("(at B I)", b"unsupported requires"),
            ("(> I 0)} {requires (> I 0)", b"duplicate contract")]:
        code = READ.replace(" --> u8}", " --> Result : u8}").replace("(< I (length B))", predicate)
        check(root, code + MAIN, why)

    check(root, "(define main {i32 --> D : usize --> i32} {requires (> D 0)} N D -> N)",
          b"unavailable on entry")
    check(root, """(define apply {X : usize --> (usize --> usize) --> usize}
  {requires (> X 0)} X F -> (F X))""" + MAIN, b"callback templates")
    unary = "(define half {X : usize --> usize} {requires (> X 0)} X -> (quot 84 X))"
    apply = "(define apply {usize --> (usize --> usize) --> usize} X F -> (F X))"
    for target in ("(fn half)", "(divide 84)"):
        check(root, unary + DIV + apply +
              f"(define main {{i32 --> i32}} N -> (i32.truncate-usize (apply (usize.of 2) {target})))",
              b"needs a direct call")
    check(root, """(define bump {X : u8 --> u8} {requires (> X 0)} X -> X)
(define fill {(span u8) --> (slice u8) --> i32}
  Out Input -> (do (into Out (map (fn bump) Input)) 0))""" + MAIN,
          b"needs a direct call")
    src, dest = root / "entry.shen", root / "entry"
    export = '(c-export "half" half)'
    src.write_text(unary + export)
    report = host(NEW, "shared.shen", "linux-arm64", src, dest, reject=b"needs a direct call")
    assert bytes(src) in report and f" 2 {len(unary)} {len(unary + export)}]".encode() in report, report
    src.write_text("(linux ffi)" + unary +
                   "(define main {i32 --> usize --> i32} N P -> (do (ffi.callback (fn half)) 0))")
    host(NEW, "compile.shen", "--unsafe", "linux-arm64", src, dest, reject=b"needs a direct call")
    check(root, """(pre.record hooks (run fn-i32 f))
(define f {X : i32 --> i32} {requires (> X 0)} X -> X)""" + MAIN, b"unsigned")


INDEX = """(define choose-index
  {B : (slice u8) --> I : usize --> J : usize --> R : usize}
  {ensures (< R (length B))} {requires (< I (length B))}
  Bytes Fallback Candidate ->
    (if (< Candidate (length Bytes)) Candidate Fallback))
"""
POSITIVE = """(define positive {usize --> R : usize}
  {ensures (not (= R 0))}
  N -> (if (= N 0) 1 N))
"""


def returns(root):
    caller = """(define main {i32 --> i32} N ->
  (let B (bytes "a*") A B K (choose-index A 0 1) J K (i32.from-u8 (at B J))))"""
    check(root, INDEX + caller)
    # Resolve the view before the result shadows it.
    check(root, INDEX + caller.replace("K (choose-index A 0 1) J K (i32.from-u8 (at B J))",
                                      "B (choose-index B 0 1) (i32.from-u8 (at A B))"))
    check(root, INDEX + caller.replace("A 0 1", "A 2 1"), b"cannot prove choose-index")
    check(root, INDEX.replace("Candidate Fallback", "Candidate 0") + MAIN,
          b"cannot prove ensures")
    check(root, INDEX.replace("Candidate Fallback", "Candidate (usize.inc Fallback)") + MAIN,
          b"cannot prove ensures")
    check(root, INDEX + """(define wrong {(slice u8) --> (slice u8) --> usize --> u8}
  B C I -> (if (< I (length B)) (let K (choose-index B I I) (at C K)) 0))""" + MAIN,
          b"unproved byte access")
    # Only the selected local has the range. Neither possible input inherits it.
    selected = """(define selected {(slice u8) --> (slice u8) --> boolean --> usize --> u8}
  A B Flag I -> (let V (if Flag A B)
                   (if (< I (length V)) (let K (choose-index V I I) (at V K)) 0)))"""
    check(root, INDEX + selected + MAIN)
    check(root, INDEX + selected.replace("(at V K)", "(at A K)") + MAIN, b"unproved byte access")
    # Even if both arms share a range, a computed argument needs a stable binding.
    check(root, INDEX + selected.replace("choose-index V", "choose-index (if Flag V V)") + MAIN,
          b"unproved byte access")
    check(root, INDEX + """(define shadow {A : (slice u8) --> (slice u8) --> I : usize --> R : usize}
  {requires (< I (length A))} {ensures (< R (length A))}
  A B I -> (let A B (if (< 0 (length A)) 0 I)))""" + MAIN, b"cannot prove ensures")

    # Two obligations on each return, including a recursive tail call.
    code = """(namespace pick (export index)
(define index {B : (slice u8) --> I : usize --> boolean --> R : usize}
  {requires (< I (length B)) (> I 0)}
  {ensures (< R (length B)) (> R 0)}
  X K true -> (let Alias K Alias)
  X K false -> (index X K true)))
(define main {i32 --> i32} N ->
  (let B (bytes "a*") K (pick.index B 1 false)
     (i32.truncate-usize (quot (usize.from-u8 (at B K)) K))))"""
    check(root, code)
    check(root, code.replace("(let Alias K Alias)", "0"), b"cannot prove ensures")
    check(root, code.replace("(let Alias K Alias)", "(let K (usize.of 0) K)"),
          b"cannot prove ensures")

    check(root, POSITIVE + DIV + """(define main {i32 --> i32} N ->
  (let D (positive 2) (i32.truncate-usize (divide 84 D))))""")
    check(root, POSITIVE.replace("1 N", "0 N") + MAIN, b"cannot prove ensures")
    check(root, POSITIVE + """(define forward {usize --> R : usize}
  {ensures (> R 0)} D -> (do (i32.of 0) (positive D)))""" + MAIN)
    check(root, POSITIVE + """(define broken {usize --> R : usize}
  {ensures (> R 0)} D -> (do (positive D) D))""" + MAIN, b"cannot prove ensures")
    check(root, POSITIVE + """(define bad {usize --> usize}
  D -> (let K (positive D) K D (quot 42 K)))""" + MAIN, b"unproved divisor")
    check(root, POSITIVE + """(defstruct box (n : usize))
(mutable box)
(define wrong {(ref box) --> usize}
  B -> (let X (positive (box.n B)) (do (box.n-> B 0) (quot X (box.n B)))))""" + MAIN,
          b"unproved divisor")
    for predicate, why in [
            ("", b"needs a predicate"), ("(> X 0)", b"result label"),
            ("(> Missing 0)", b"result label"), ("(< R (length X))", b"slice or span input"),
            ("(> R 1)", b"unsupported ensures"), ("(> R 0)} {ensures (> R 0)", b"duplicate contract")]:
        check(root, POSITIVE.replace("{usize", "{X : usize").replace("(not (= R 0))", predicate)
              + MAIN, why)
    check(root, POSITIVE.replace("usize", "i32") + MAIN, b"unsigned result")
    check(root, """(define apply {usize --> (usize --> usize) --> R : usize}
  {ensures (> R 0)} X F -> (F X))""" + MAIN, b"callback templates")
    # A checked guarantee adds no obligation to external or indirect callers.
    src, dest = root / "entry.shen", root / "entry"
    src.write_text('(c-export "positive" positive)' + POSITIVE)
    host(NEW, "shared.shen", "linux-arm64", src, dest)
    check(root, POSITIVE + """(define apply {usize --> (usize --> usize) --> usize} X F -> (F X))
(define main {i32 --> i32} N -> (i32.truncate-usize (apply (usize.of 42) (fn positive))))""")


def contract_scope(root):
    # A global constant with the same spelling must not silently change the contract.
    scoped = """(constant w4 3)
(namespace field (export width)
  (constant w4 4)
  (define width {W : usize --> R : usize}
    {requires (one-of W #w4 8)} {ensures (one-of R #w4 8)}
    X -> X))
(define main {i32 --> i32} N -> (if (= (field.width 4) 4) 42 0))"""
    check(root, scoped)
    check(root, scoped.replace("field.width 4", "field.width 3"), b"cannot prove field.width requires")

    imported = """(namespace widths (export w4 tag) (constant w4 4) (enum tag zero one))
(namespace app (import (widths w4 tag))
  (define width {W : usize --> R : usize}
    {requires (one-of W #w4 #tag.one)} {ensures (one-of R #tag.one #w4)}
    X -> X))""" + MAIN
    check(root, imported)
    qualified = imported.replace("(import (widths w4 tag))", "").replace(
        "#w4", "#widths.w4").replace("#tag.one", "#widths.tag.one")
    check(root, qualified, b"import widths")
    check(root, qualified.replace("export w4 tag", "export tag"), b"private to widths")


def contract_sites(root):
    code = "(define f {D : usize --> usize} {requires (> D 0)} D -> (hex))"
    report = check(root, code + MAIN, b"expected (hex Digits)")
    start = code.index("(hex)")
    assert report.count(b'["') == 1 and f" 1 {start} {start + 5}]".encode() in report, report

    broken = code.replace("0)}", "0)").replace("(hex)", "D")
    prefix = "(namespace app "
    report = check(root, prefix + broken + ")" + MAIN, b"unterminated contract")
    assert f" 1 {len(prefix)} {len(prefix + broken)}]".encode() in report, report


def table_returns(root):
    code = """(define w {usize --> R : usize} {ensures (one-of R 1 2 4)}
  X -> (jump-table X 0 -> 1 1 -> 2 _ -> 4))"""
    check(root, code + """(define main {i32 --> i32}
  N -> (let D (w 1) (i32.truncate-usize (quot 84 D))))""")
    check(root, code.replace("1 -> 2", "1 -> 3") + MAIN, b"cannot prove ensures")
    check(root, code.replace("_ -> 4", "_ -> 5") + MAIN, b"cannot prove ensures")
    check(root, """(define w {usize --> R : usize} {ensures (> R 0)}
  X -> (jump-table X 1 -> X 0 -> 1 _ -> 4))""" + MAIN)


def finite_sets(root):
    # A narrow result meets a wider precondition. Both imply nonzero.
    code = """(namespace field (export width)
(define width {boolean --> N : usize}
  {ensures (one-of N 4 2)}
  true -> 2
  false -> 4))
(define use {N : usize --> usize}
  {requires (one-of N 1 2 3 4 8)}
  X -> (quot 84 X))
(define main {i32 --> i32} N ->
  (let W (field.width true) D W (i32.truncate-usize (use D))))"""
    check(root, code)
    check(root, code.replace("(use D)", "(quot 84 D)"))
    check(root, code.replace("(use D)", "(use 2)"))
    check(root, code.replace("(use D)", "(use 16)"), b"cannot prove use requires")
    check(root, code.replace("false -> 4", "false -> 8"), b"cannot prove ensures")
    check(root, code.replace("N 4 2", "N 16 4 2"), b"cannot prove use requires")
    check(root, code.replace("N 4 2", "N 0 4 2").replace("(use D)", "(quot 84 D)"),
          b"unproved divisor")
    check(root, code.replace("N 1 2 3 4 8", "N 0 1 2 3 4 8"), b"unproved divisor")
    check(root, code.replace("D W", "D (usize.of 16)"), b"cannot prove use requires")
    check(root, code.replace("D W", "D (wrap+ W 8)"), b"cannot prove use requires")
    check(root, code.replace("N 4 2", "N 4 2 2"), b"duplicate one-of")
    check(root, code.replace("N 4 2", "N"), b"at least one literal")
    check(root, code.replace("N 4 2", "N 4 -1"), b"exact usize literal")
    check(root, code.replace("N 4 2", "N 4 (wrap+ 1 1)"), b"exact usize literal")
    check(root, code.replace("usize", "i32"), b"unsigned integer")

    guarded = """(define checked {N : usize --> usize}
  {requires (one-of N 1 2)} D -> (quot 84 D))
(define guard {usize --> usize}
  D -> (if (= D 2) (checked D) 0))
(define main {i32 --> i32} N -> (i32.truncate-usize (guard 2)))"""
    check(root, guarded)
    check(root, guarded.replace("(= D 2)", "(= 2 D)"))
    check(root, guarded.replace("(= D 2)", "(= D 3)"), b"cannot prove checked")
    check(root, guarded.replace("(= D 2)", "(not (= D 2))"), b"cannot prove checked")

    forward = """(define relay {X : u8 --> R : u8}
  {requires (one-of X 0 255)} {ensures (one-of R 255 42 0)}
  X -> (let Y X Y))"""
    check(root, forward + MAIN)
    check(root, forward.replace("255 42 0", "255 42") + MAIN, b"cannot prove ensures")
    check(root, forward.replace("X 0 255", "X 0 256") + MAIN, b"exact u8 literal")
    check(root, forward.replace("(one-of X 0 255)", "(> X 0)") + MAIN, b"cannot prove ensures")
    wide = """(define large {u64 --> R : u64}
  {ensures (one-of R 4294967297)} _ -> 4294967297)"""
    check(root, wide + MAIN)
    check(root, wide.replace("-> 4294967297)", "-> 1)") + MAIN, b"cannot prove ensures")


def finite_arithmetic(root):
    code = """(define width {boolean --> W : usize}
  {ensures (one-of W 4 8)} Small -> (if Small 4 8))
(define records {usize --> S : usize --> usize}
  {requires (one-of S 20 24)} Bytes Stride -> (quot Bytes Stride))
(define count {boolean --> usize}
  Small -> (let W (width Small) S (wrap+ W 16) (records 840 S)))
(define main {i32 --> i32} N ->
  (if (= (count false) 35) (i32.truncate-usize (count true)) 0))"""
    check(root, code)
    check(root, code.replace("(records 840 S)", "(quot 840 S)"))
    check(root, code.replace("(records 840 S)", "(records 840 (+ 16 W))"))
    check(root, code.replace("20 24", "20 25"), b"cannot prove records")
    check(root, code.replace("(wrap+ W 16)", "(wrap- 8 W)").replace("(records 840 S)", "(quot 840 S)"),
          b"unproved divisor")
    check(root, code.replace("(width Small) S", "(width Small) W (usize.of 3) S"), b"cannot prove records")

    # Both operand orders, exact machine wrap and aliasing through nested expressions.
    for t, values, expression, results in [
            ("u8", "1 255", "(wrap+ X 1)", "2 0"),
            ("u16", "1 2", "(wrap- 1 X)", "0 65535"),
            ("u32", "1 2147483649", "(wrap* X 2)", "2"),
            ("u64", "4294967296 2", "(wrap* 4294967296 X)", "0 8589934592"),
            ("usize", "4 8", "(+ (* X 2) 4)", "12 20"),
            ("usize", "4 8", "(let Y X Z (- 24 Y) (wrap+ 1 Z))", "17 21")]:
        fn = f"""(define derive {{X : {t} --> R : {t}}}
  {{requires (one-of X {values})}} {{ensures (one-of R {results})}}
  X -> {expression})"""
        check(root, fn + MAIN)
        check(root, fn.replace(f"one-of R {results}", "one-of R 42") + MAIN, b"cannot prove ensures")

    # A field read or a second variable supplies no literal operand.
    check(root, """(defstruct box (n : usize))
(mutable box)
(define stale {(ref box) --> R : usize}
  {ensures (one-of R 20 24)}
  B -> (if (= (box.n B) 4) (do (box.n-> B 3) (wrap+ (box.n B) 16)) 24))""" + MAIN,
          b"cannot prove ensures")
    check(root, """(define two {X : usize --> Y : usize --> R : usize}
  {requires (one-of X 1 2) (one-of Y 3 4)} {ensures (one-of R 4 5 6)}
  X Y -> (wrap+ X Y))""" + MAIN, b"cannot prove ensures")


def run():
    with TemporaryDirectory() as tmp:
        calls(Path(tmp))
        declarations(Path(tmp))
        returns(Path(tmp))
        contract_scope(Path(tmp))
        contract_sites(Path(tmp))
        table_returns(Path(tmp))
        finite_sets(Path(tmp))
        finite_arithmetic(Path(tmp))


if __name__ == "__main__":
    run()
