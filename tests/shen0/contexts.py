"""Direct calls with explicit, scoped context."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute

RECORD = """(record pair-of (first : i32) (second : i32))
(pre.record trace (n i32 0))
(define mark {i32 --> i32}
  N -> (pre.put trace n (wrap+ (wrap* (pre.get trace n) 10) N)))
(define fold {i32 --> (i32 --> i32) --> i32}
  0 F -> 0
  N F -> (wrap+ (F N) (fold (wrap- N 1) F)))
(define add {(ref pair-of) --> i32 --> i32}
  P N -> (wrap+ (pair-of.first P) (pair-of.second P) N))
(define main {i32 --> i32}
  _ -> (let P (stack-record pair-of)
            _ (do (pair-of.first-> P 10) (pair-of.second-> P 5))
            A (fold (do (mark 1) (i32.of 2)) (add (do (mark 2) P)))
            _ (pair-of.first-> P 3)
            B (fold (i32.of 1) (add P))
         (if (= (pre.get trace n) 12) (wrap+ A B) 0)))"""

BORROW = """
(define use {(slice u8) --> ((slice u8) --> i32) --> i32}
  Input K -> (let Other K (Other Input)))
(define bump {u8 --> u8} X -> (wrap+ X 1))
(define count {(result.t (i32 * (span u8))) --> i32}
  (:ok Written) -> (if (< 0 (length Written)) (i32.from-u8 (at Written 0)) 0)
  (:err _) -> -1)
(define fill {(span u8) --> (slice u8) --> i32}
  Out Input -> (count (into Out (map (fn bump) Input))))
(define main {i32 --> i32}
  N -> (let A (stack-bytes 1 [41]) B (stack-bytes 1)
         (use A (fill B))))
"""

ESCAPE = """(define use {i32 --> (i32 --> (span u8)) --> (span u8)} X F -> (F X))
(define leak {B : (span u8) --> i32 --> (span u8)} {borrows B} B X -> B)
(define main {i32 --> i32} N -> (let B (stack-bytes 1) _ (use N (leak B)) 42))"""


def run():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source, image = root / "context.shen", root / "image"
        driver = ("macos.shen",) if NATIVE == "macos-arm64" else ("compile.shen", NATIVE)
        for code, key in [(RECORD, b"[fold i32 add]"), (BORROW, b"[use [slice u8] fill]")]:
            source.write_text(code)
            facts = host(NEW, "analyze.shen", NATIVE, source)
            assert facts.count(key) == 1 and b" indirect]" not in facts, facts
            host(NEW, *driver, source, image)
            execute(launch(root, "context", image.read_bytes()), 42)

        source.write_text(BORROW.replace("(fill B)", "(fill A)"))
        host(NEW, *driver, source, image, reject=b"cannot prove separate")
        # Views keep their positions beside a second input, which comes
        # before or after them, and before the context.
        for sig, params, args in [("(slice u8) --> usize", "Input N", "A 1"),
                                  ("usize --> (slice u8)", "N Input", "1 A")]:
            two = (BORROW.replace("(define use {(slice u8)", "(define use {" + sig)
                   .replace("  Input K ->", f"  {params} K ->").replace("(use A (", f"(use {args} ("))
            source.write_text(two)
            host(NEW, *driver, source, image)
            execute(launch(root, "context", image.read_bytes()), 42)
            source.write_text(two.replace("(fill B)", "(fill A)"))
            host(NEW, *driver, source, image, reject=b"cannot prove separate")
        source.write_text(ESCAPE)
        msg = host(NEW, *driver, source, image,
                   reject=b"partially applied callback leak cannot return a loan")
        call = "(use N (leak B))"
        start = ESCAPE.index(call)
        assert f'["{source}" 3 {start} {start + len(call)}]'.encode() in msg, msg
        source.write_text("""(linux callbacks)
(define add {i32 --> i32 --> i32} C N -> (wrap+ C N))
(define main {i32 --> usize --> i32} N P -> (linux.register N (add N)))""")
        host(NEW, "compile.shen", "--unsafe", "linux-arm64", source, image,
             reject=b"expected a static i32 callback")


if __name__ == "__main__":
    run()
