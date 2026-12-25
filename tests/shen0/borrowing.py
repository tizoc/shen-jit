"""Named view origins, range and lifetime checks, and sealed arena delegation."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NEW, NATIVE, host, launch, run as execute

DOCUMENT = """
(defstruct document (source : usize))
(value document)
(define contents {A : (arena u8) --> document --> (slice u8)} {borrows A}
  A Doc -> (buffer.sealed A (document.source Doc)))
"""

VERIFY = """
(define read-source {A : (arena u8) --> usize --> (slice u8)} {borrows A}
  A H -> (contents A (document.make H)))

(define check {(arena u8) --> i32}
  A ->
    (let H (buffer.new A)
         Doc (document.make H)
         _ (buffer.push A H 42)
         Before (contents A Doc)
         _ (buffer.seal A H)
         After (read-source A H)
      (if (and (= (length Before) 0)
               (= (length (contents A (document.make 0))) 0)
               (= (buffer.push A H 1) -1)
               (< 0 (length After)))
          (i32.from-u8 (at After 0))
          7)))
"""


def origins(root):
    from type_cases import check

    pick = """(define pick
  {Left : (slice u8) --> Right : (slice u8) --> boolean --> R : (slice u8)}
  {borrows Left Right}
  A B Flag -> (if Flag A B))
"""

    def program(defs, body="42"):
        return defs + f"\n(define main {{i32 --> i32}} N -> {body})"

    use = """(let X (stack-bytes 1 [42]) Y (bytes "")
                V (views.choose X Y true)
              (if (< 0 (length V)) (i32.from-u8 (at V 0)) 0))"""
    scoped = """(namespace views (export choose)
(define borrows {i32 --> i32} N -> N)
""" + pick + """(define choose
  {X : (slice u8) --> Y : (slice u8) --> boolean --> (slice u8)}
  {borrows X Y}
  P Q F -> (pick Q P (not F))))"""
    check(root, program(scoped, use))
    check(root, program(scoped, use.replace("length V", "length X")), b"guarded for another range")
    check(root, program(scoped, """(let V (let X (stack-bytes 1)
        (views.choose X (bytes "") false)) 42)"""), b"stack view cannot leave")
    check(root, program(pick, """(let A (bytes "*") V (pick A A false)
        (if (< 0 (length A)) (i32.from-u8 (at V 0)) 0))"""))

    static = """(define fixed {(slice u8) --> (slice u8)} {borrows static}
  X -> (bytes "*"))"""
    check(root, program(static, """(let V (let B (stack-bytes 1) (fixed B))
        (if (< 0 (length V)) (i32.from-u8 (at V 0)) 0))"""))
    check(root, program("""(pre.array cells u8 1)
(define fixed {i32 --> (span u8)} {borrows static} _ -> cells)""",
        """(let B (fixed N) (if (< 0 (length B))
             (do (put-byte B 0 42) (i32.from-u8 (at B 0))) 0))"""))
    check(root, program(static.replace('(bytes "*")', 'X')), b"declared origins")
    check(root, program(pick.replace("Flag A B", 'Flag A (bytes "")')), b"declared origins")
    check(root, program(pick.replace("boolean -->", "(slice u8) -->")
                        .replace("(if Flag A B)", "(if true A Flag)")), b"declared origins")
    check(root, program(pick.replace("Left : (slice", "Left : (span")
                        .replace("R : (slice", "R : (span")), b"must supply")
    for contract, reason in [
            ("", b"lifetime contract"), ("{borrows}", b"at least one"),
            ("{borrows Left Left}", b"duplicate borrow"),
            ("{borrows Right Missing}", b"unknown"),
            ("{borrows R}", b"unknown"), ("{borrows static Left}", b"unknown"),
            ("{borrows Left} {borrows Left}", b"duplicate contract"),
            ("{unknown Left}", b"unknown or duplicate contract")]:
        check(root, program(pick.replace("{borrows Left Right}", contract)), reason)
    check(root, program(pick.replace("Right :", "Left :")), b"duplicate signature label")
    check(root, program(pick.replace("Left :", "Left : Other :")), b"signature label")
    # Stripping the header must preserve the original body byte offsets.
    bad = program(pick.replace("(if Flag A B)", "(missing A)"))
    report = check(root, bad, b"type error in pick")
    start = bad.index("(missing A)")
    assert f" {start} {start + len('(missing A)')}]".encode() in report, report


def run():
    linux = NATIVE.startswith("linux")
    system = "linux" if linux else "macos"
    args = ("compile.shen", NATIVE) if linux else ("macos.shen",)
    signature = "{i32 --> usize --> i32} N _" if linux else "{i32 --> i32} N"
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        origins(root)
        source, dest = root / "borrow.shen", root / "image"

        def check(forms, reason=None, modules="buffer"):
            body = "42" if reason else "(arena.with (usize.of 4096) (fn check))"
            source.write_text(f"({system} {modules})\n{forms}\n(define main {signature} -> {body})")
            dest.write_bytes(b"previous")
            host(NEW, *args, source, dest, reject=reason)
            if reason:
                assert dest.read_bytes() == b"previous"
            else:
                execute(launch(root, "borrow", dest.read_bytes()), 42)

        check(DOCUMENT + VERIFY)
        denied = b"cannot prove result borrows a sealed buffer"
        check("""(define fake {A : (arena u8) --> usize --> (slice u8)} {borrows A} A H -> (bytes "fake"))""", denied)
        check("""(define other {A : (arena u8) --> (arena u8) --> (slice u8)} {borrows A}
  A B -> (buffer.sealed B 1))""", denied)
        check("""(define buffer.sealed {A : (arena u8) --> usize --> (slice u8)} {borrows A}
  A H -> (buffer.sealed A H))""", denied, "arena")
        check("""(define first-view {A : (arena u8) --> usize --> (slice u8)} {borrows A} A H -> (second-view A H))
(define second-view {A : (arena u8) --> usize --> (slice u8)} {borrows A} A H -> (first-view A H))""", denied)
        check("""(define identity {(arena u8) --> B : (slice u8) --> (slice u8)} {borrows B} A B -> B)
(define fake {A : (arena u8) --> (slice u8) --> (slice u8)} {borrows A} A B -> (identity A B))""", denied)
        check(DOCUMENT + """
(define wrong {(arena u8) --> document --> document --> i32}
  A Doc Other ->
    (let B (contents A Doc)
         C (contents A Other)
      (if (< 0 (length B)) (i32.from-u8 (at C 0)) 0)))""", b"unproved")
        check(DOCUMENT + """
(define write {(arena u8) --> document --> i32}
  A Doc -> (do (put-byte (contents A Doc) 0 1) 0))""", b"type error")


if __name__ == "__main__":
    run()
