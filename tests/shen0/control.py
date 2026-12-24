"""Results pass through let-ok, and do does not drop a failure."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, build, host, launch, run as execute

# Each step notes its digit, so the trace gives the order and the steps
# that ran. A step fails with its own number when told to.
STEPS = """(pre.record trace (n i32 0))
(define mark {i32 --> i32}
  N -> (do (pre.put trace n (wrap+ (wrap* (pre.get trace n) 10) N)) N))
(define start {i32 --> i32} N -> (pre.put trace n 0))
(define step {i32 --> i32 --> (result.t (i32 * i32))}
  N Bad -> (let _ (mark N) (if (= N Bad) (err N) (ok (wrap* N 10)))))
(define flag {i32 --> boolean} N -> (> (mark N) 0))
"""

CHAIN = STEPS + """
(define chain {i32 --> (result.t (i32 * usize))}
  Bad -> (let-ok A (step 1 Bad)
                 B (step (wrap+ (quot A 10) 1) Bad)
                 _ (step 3 Bad)
                 A (step 4 Bad)
           (do (mark 5) (ok (usize.from-u32 (u32.bits-i32 (wrap+ A B)))))))
(define sum {(result.t (i32 * usize)) --> i32}
  (:ok N) -> (i32.truncate-usize N)
  (:err E) -> (wrap- 0 E))
(define check {i32 --> i32 --> i32 --> boolean}
  Bad Want Ran -> (let _ (start 0)
                       Got (sum (chain Bad))
                    (and (= Got Want) (= (pre.get trace n) Ran))))
(define main {i32 --> i32}
  _ -> (if (and (check 0 60 12345) (check 1 -1 1) (check 2 -2 12)
                (check 3 -3 123) (check 4 -4 1234))
           42 (pre.get trace n)))"""

# The last expression of the body is still a tail call.
LOOP = """(define next {i32 --> (result.t (i32 * i32))}
  N -> (if (= N 1000001) (err 42) (ok (wrap+ N 1))))
(define loop {i32 --> (result.t (i32 * i32))}
  N -> (let-ok M (next N) (loop M)))
(define main {i32 --> i32} N -> (code (loop N)))
(define code {(result.t (i32 * i32)) --> i32} (:ok _) -> 0 (:err E) -> E)"""

# Written keeps the loan of Out, so it can index a view of itself and
# leave a function that lends Out.
INTO = """(define bump {u8 --> u8} X -> (wrap+ X 1))
(returns-from twice 1)
(define twice {(span u8) --> (span u8) --> (slice u8) --> (result.t (i32 * (span u8)))}
  Out Work In -> (let-ok Half (into Work (map (fn bump) In))
                         Written (into Out (map (fn bump) Half))
                   (ok Written)))
(define first-of {(result.t (i32 * (span u8))) --> i32}
  (:ok Bytes) -> (if (< 0 (length Bytes)) (i32.from-u8 (at Bytes 0)) 0)
  (:err E) -> (wrap- 0 E))
(define size {(span u8) --> (slice u8) --> (result.t (i32 * usize))}
  Out In -> (let-ok Written (into Out (map (fn bump) In)) (ok (length Written))))
(define size-of {(result.t (i32 * usize)) --> i32}
  (:ok N) -> (i32.truncate-usize N)
  (:err E) -> (wrap- 0 E))
(define main {i32 --> i32}
  _ -> (let In (stack-bytes 2 [40 0])
            Work (stack-bytes 2)
            Out (stack-bytes 2)
            Short (stack-bytes 1)
         (if (and (= (size-of (size Out In)) 2) (= (size-of (size Short In)) -1)
                  (= (first-of (twice Short Work In)) -1))
             (first-of (twice Out Work In))
             0)))"""

NAMES = """(namespace parse (export pair failure))
(define digit {i32 --> (result.t (i32 * i32))}
  N -> (if (< N 10) (ok N) (err N)))
(define pair {i32 --> i32 --> (result.t (i32 * i32))}
  A B -> (let-ok X (digit A)
                 Y (digit B)
           (ok (wrap+ (wrap* X 10) Y))))
(define failure {(result.t (i32 * i32)) --> boolean}
  (:ok _) -> false
  (:err _) -> true)
(namespace app (import parse))
(define value {(result.t (i32 * i32)) --> i32} (:ok N) -> N (:err _) -> 0)
(define main {i32 --> i32}
  _ -> (let _ (parse.failure (parse.pair 1 2))
         (if (parse.failure (parse.pair 4 12)) (value (parse.pair 4 2)) 0)))"""

# A let-ok ends the scope of a literal, like let. A nested one and a
# typed one supply the initializer. An ignored flag leaves the literal
# after it without a type of its own.
SCOPES = STEPS + """
(define both {i32 --> (result.t (i32 * i32))}
  N -> (let-constant X 7
         (let-ok Y (step X 0)
                 X (let-ok Z (step 2 0) (step (wrap+ Z 1) 0))
                 W (type (let-ok V (step 1 0) (ok (= V 10))) (result.t (i32 * boolean)))
           (if W (ok (wrap+ X Y)) (err 9)))))
(define value {(result.t (i32 * i32)) --> i32} (:ok N) -> N (:err _) -> 0)
(define main {i32 --> i32}
  N -> (let K (wrap+ (let _ (flag 1) 237) N)
         (wrap- (value (both N)) K)))"""

FAILING = STEPS + """
(define wide {i32 --> (result.t (usize * i32))} N -> (ok N))
(define plain {i32 --> i32} N -> N)
"""

VALUE = "(define test {i32 --> (result.t (i32 * i32))}\n  N -> %s)"
PLAIN = "(define test {i32 --> i32}\n  N -> %s)"
IGNORED = b"ignored result.t/boolean value in do; check it or bind _ in let"

REJECTED = [
    # The errors, the initializer and the body must all agree.
    (VALUE, "(let-ok A (wide N) (ok A))", b"type error in test", None),
    (VALUE, "(let-ok A (step N 0) B (wide A) (ok B))", b"type error in test", None),
    (VALUE, "(let-ok A (plain N) (ok A))", b"type error in test", None),
    (VALUE, "(let-ok A (step N 0) (plain A))", b"type error in test", None),
    (PLAIN, "(let-ok A (step N 0) A)", b"type error in test", None),
    (VALUE, "(let-ok A (step A 0) (ok A))", b"type error in test", None),
    (VALUE, "(let-ok A (step N 0))", b"expected binding pairs and a body in let-ok", None),
    (VALUE, "(let-ok A (step N 0) B (ok A))", b"expected binding pairs and a body in let-ok", None),
    (VALUE, "(let-ok a (step N 0) (ok N))", b"expected a variable in let-ok", None),
    # do keeps its last value, but neither of the ones before it.
    (PLAIN, "(do (step N 0) 0)", IGNORED, "(do (step N 0) 0)"),
    (PLAIN, "(do (flag N) 0)", IGNORED, "(do (flag N) 0)"),
    (PLAIN, "(do (= N 1) 0)", IGNORED, "(do (= N 1) 0)"),
    (PLAIN, "(do (plain N) (flag N) 0)", IGNORED, "(flag N)"),
    (PLAIN, "(do (flag N) (plain N) 0)", IGNORED, "(flag N)"),
    (PLAIN, "(do (let _ (plain N) (flag N)) 0)", IGNORED, None),
    (PLAIN, "(let F (flag N) (do F 0))", IGNORED, "(do F 0)"),
    # Every definition is checked, as is code after a jump table.
    (PLAIN, "(let K (jump-table N 1 -> (plain 2) _ -> 3) (do (flag K) K))", IGNORED, "(do (flag K) K)"),
    # The compiler's own forms are not available to a program.
    (PLAIN, "(pre.discard (flag N) 0)", b"private discard requires (let _ Value Body)", None),
    (PLAIN, "(if (pre.ok? (step N 0)) 1 0)", b"private result projections", None),
]

ACCEPTED = """
(define last-flag {i32 --> boolean} N -> (do (plain N) (flag N)))
(define last-result {i32 --> (result.t (i32 * i32))} N -> (do (plain N) (step N 0)))
(define main {i32 --> i32}
  N -> (let _ (last-result N) _ (last-flag N) _ (= N 1) 42))"""

ESCAPES = [
    """(let Out (stack-bytes 2) (let-ok Written (into Out (map (fn bump) In)) (ok Written)))""",
    """(let-ok N (count In)
         Written (let Out (stack-bytes 2) (into Out (map (fn bump) In)))
      (ok Written))""",
]

ESCAPE = """(define bump {u8 --> u8} X -> (wrap+ X 1))
(define count {(slice u8) --> (result.t (i32 * usize))} In -> (ok (length In)))
(returns-from leak 1)
(define leak {(span u8) --> (slice u8) --> (result.t (i32 * (span u8)))}
  B In -> %s)
(define main {i32 --> i32} N -> N)"""


def run():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source, image = root / "control.shen", root / "image"
        programs = {"chain": CHAIN, "loop": LOOP, "into": INTO, "names": NAMES, "scopes": SCOPES,
                    "accepted": FAILING + ACCEPTED}
        for name, code in programs.items():
            source.write_text(code)
            for target in TARGETS:
                built = build(root, target, source)
                if target == NATIVE:
                    execute(launch(root, name, built), 42)

        # The specification shows this program, and the guide its middle.
        spec = Path("tools/shen0/spec.md").read_text()
        normalize = spec[spec.index("(define normalize {"):spec.index("\n\n(define status {")]
        example = spec[spec.index("(define shift {"):]
        example = example[:example.index("```")]
        shown = example[example.index("(define total"):example.index("\n\n(define main")]
        assert shown in Path("docs/shen0.md").read_text()
        source.write_text(normalize + "\n" + example)
        execute(launch(root, "example", build(root, NATIVE, source)), 42)

        # Both spellings of a dropped integer give the same program.
        images = []
        for form in ("(do (mark N) 42)", "(let _ (mark N) 42)"):
            source.write_text(STEPS + f"(define main {{i32 --> i32}} N -> {form})")
            images.append(build(root, NATIVE, source, "--strip"))
        assert images[0] == images[1]

        def reject(code, reason, place=None):
            source.write_text(code)
            msg = host(NEW, "compile.shen", NATIVE, source, image, reject=reason)
            if place:
                start = code.index(place, code.index("(define test"))
                end = start + len(place)
                assert f" {start} {end}]".encode() in msg, (place, msg)
            else:
                assert b"control.shen" in msg, msg

        for form, body, reason, place in REJECTED:
            reject(FAILING + form % body + "\n(define main {i32 --> i32} N -> N)", reason, place)
        for name in ("let-ok", "pre.discard"):
            reject(f"(define {name} {{i32 --> i32}} N -> N)\n(define main {{i32 --> i32}} N -> N)", b"control.shen")
        for body in ESCAPES:
            reject(ESCAPE % body, b"a stack view cannot leave its lexical scope")
        # The loan of a let-ok body must be the one its function lends.
        reject((ESCAPE % "(let-ok W (into C (map (fn bump) In)) (ok W))")
               .replace("leak {(span u8)", "leak {(span u8) --> (span u8)").replace("  B In ->", "  B C In ->"),
               b"cannot prove result borrows argument 1")


if __name__ == "__main__":
    run()
