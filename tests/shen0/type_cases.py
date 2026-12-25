"""Independent typing expectations for cases where the old compiler differs."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute


def check(root, code, reject=None):
    source, dest = root / "case.shen", root / "image"
    source.write_text(code)
    dest.write_bytes(b"previous")
    args = ("macos.shen",) if NATIVE == "macos-arm64" else ("compile.shen", NATIVE)
    report = host(NEW, *args, source, dest, reject=reject)
    if reject is None:
        execute(launch(root, "case", dest.read_bytes()), 42)
    else:
        assert dest.read_bytes() == b"previous"
        assert bytes(source) in report, report
        return report


def joins(root):
    # A result local carries no loan into a join.
    check(root, """(define half {i32 --> (result.t (i32 * i32))} N -> (if (= N 2) (err 1) (ok N)))
(define size {(slice u8) --> i32 --> usize}
  S N -> (let R (half N)
              V (let S (if (= N 1) S (let R (half 2) S)) S)
           (length V)))
(define main {i32 --> i32}
  N -> (if (= (size (bytes "abc") N) 3) 42 0))""")


def operators(root):
    main = "(define main {i32 --> i32} N -> "
    check(root, main + """(if (and (< -1 (i8.of 0)) (<= (u8.of 255) 255)
               (> (i32.of 2) 1) (>= 255 (u8.of 255))
               (= (rotl 1 N) (word.of 2))
               (= (shl (u8.of 1) 7) 128)
               (< (jump-table N 0 -> 1 _ -> 2) (wrap+ N 2))
               (= (wrap+ (jump-table N 0 -> 1 _ -> 2) 1) (type 3 i32)))
          (wrap+ 40 2)
          0))""")
    for op in ("<", "<=", ">", ">="):
        check(root, main + f"(if ({op} 2 1) N 0))", f"ambiguous {op},".encode())
    check(root, main + "(if (> (if true 2 3) 1) N 0))", b"ambiguous >,")
    check(root, main + "(if (> (jump-table N 0 -> 2 _ -> 3) 1) N 0))", b"ambiguous >,")
    check(root, main + "(if (< (u8.of 1) (i8.of 2)) N 0))", b"type error")
    check(root, main + "(do (shr 1 N) 0))", b"ambiguous shr,")


def divisors(root):
    # Keep division under the guard even when the divisor's top bit is set.
    defs, calls = [], []
    for t in ("u8", "u16", "u32", "u64", "usize"):
        high = {"u8": "128", "u16": "32768", "u32": "2147483648"}.get(
            t, f"({t}.of-halves 2147483648 0)")
        defs.append(f"""(define divide-{t} {{{t} --> {t} --> boolean}}
  N D -> (if (= D 0) true
           (let Alias D (and (= (quot N Alias) 1) (= ({t}.rem N D) 1)))))""")
        calls.append(f"(divide-{t} (wrap+ {high} 1) {high})")
        calls.append(f"(divide-{t} 9 0)")
    check(root, "\n".join(defs) + "\n(define main {i32 --> i32} N -> (if (and "
          + " ".join(calls) + ") 42 0))")

    def program(body, t="usize"):
        return f"""(define division {{{t} --> {t} --> {t}}} X D -> {body})
(define main {{i32 --> i32}} N -> (if (= (division 84 2) 42) 42 0))"""

    for guard in ("(not (= D 0))", "(> D 0)", "(< 0 D)"):
        check(root, program(f"(if {guard} (quot X D) 0)"))
    for guard in ("(<= D 0)", "(>= 0 D)"):
        check(root, program(f"(if {guard} 0 (quot X D))"))
        check(root, program(f"(if {guard} (quot X D) 0)"), b"unproved divisor")
    for body in ("(quot X D)", "(if (= D 0) (rem X D) 0)",
                 "(if (= X 0) 0 (quot X D))", "(if (= D 0) 0 (let D X (quot X D)))",
                 "(if (= D 0) 0 (quot X (wrap- D D)))", "(quot X 0)"):
        check(root, program(body), b"unproved divisor")
    check(root, program("(if (= D 0) 0 (quot X D))", "i64"), b"unproved divisor")
    check(root, program("(if (= D 0) 0 (usize.inc D))"), b"unproved usize.inc")


def templates(root):
    # Every caller supplies i32. The declaration must still work for arbitrary A.
    def program(sig, body, arg=21):
        return f"""(define apply-one {{{sig}}} X F -> {body})
(define twice {{i32 --> i32}} X -> (+ X X))
(define main {{i32 --> i32}} N -> (apply-one (type {arg} i32) (fn twice)))"""

    general = "A --> (A --> B) --> B"
    same = "A --> (A --> A) --> A"
    check(root, program(general, "(F X)"))
    check(root, program("i32 --> (i32 --> i32) --> i32", "(+ X X)"))
    check(root, program(general, "X"), b"expected B, got A")
    for sig in (general, same):
        check(root, program(sig, "(F (+ X X))"), b"expected an integer for +, got A")
        check(root, program(sig, "(if (= X X) (F X) (F X))"), b"equality needs")
    check(root, program(same, "(+ X X)"), b"expected an integer for +, got A")

    # A let alias must retain its view's range in the abstract walk too.
    def first(view, alias, value):
        return f"""(define up {{u8 --> i32}} X -> (i32.from-u8 X))
(define first-of {{({view} A) --> (A --> i32) --> i32}}
  S F -> (let T {alias} (if (< 0 (length T)) (F (at T 0)) 0)))
(define main {{i32 --> i32}} N -> (let B {value} (first-of B (fn up))))"""

    direct = first("slice", "S", '(bytes "*")')
    check(root, direct)
    check(root, direct.replace("(length T)", "(length S)"))
    check(root, first("span", "(read-only S)", "(stack-bytes 1 [42])"))
    nested = direct.replace("(slice A)", "(slice (slice u8))")
    check(root, nested, b"expected A, got [slice u8]")

    # B could be boolean even though twice returns i32.
    effect = "A --> (A --> B) --> A"
    check(root, program(effect, "(do (F X) X)"), b"ignored generic value")
    check(root, program(effect, "(let _ (F X) X)", 42))

    # Forward both a named callback and a partial application whose name
    # coincides with the compiler's internal marker for formal callbacks.
    check(root, """(define apply-one {A --> (A --> B) --> B} X F -> (F X))
(define relay {T --> (T --> U) --> U} X K -> (let G K (apply-one X G)))
(define shen0.formal {i32 --> i32 --> i32} Y X -> (+ Y X))
(define widen {u8 --> usize} X -> (usize.from-u8 X))
(define use {u8 --> usize} X -> (relay X (fn widen)))
(define main {i32 --> i32} N -> (relay (type 21 i32) (shen0.formal 21)))""")


def two_inputs(root):
    # Inputs, then the context of the callback, each evaluated once in order.
    trace = """(pre.record trace (n i32 0))
(define mark {i32 --> i32} N -> (pre.put trace n (wrap+ (wrap* (pre.get trace n) 10) N)))
(define both {A --> usize --> (A --> i32) --> i32}
  X N F -> (if (= N 0) (F X) (both X (wrap- N 1) F)))
(define add {i32 --> i32 --> i32} C X -> (wrap+ C X))
(define short {u8 --> i32} X -> (i32.from-u8 X))
"""
    check(root, trace + """(define main {i32 --> i32}
  N -> (let A (both (do (mark 1) (i32.of 30)) (do (mark 2) 5) (add (do (mark 3) 9)))
            B (both (type 3 u8) 1 (fn short))
         (if (= (pre.get trace n) 123) (wrap+ A B) 0)))""")

    use = trace + "(define main {i32 --> i32} N -> %s)"
    for call in ("(both N (fn short))", "(both N 1 2 (fn short))"):
        check(root, use % call, b"expected 3 arguments, the last a known callback")
    check(root, use % "(both N 1 (fn short))", b"cannot specialize A at u8")
    check(root, trace + """(define same {A --> A --> (A --> i32) --> i32} X Y F -> (F Y))
(define main {i32 --> i32} N -> (same (type 1 u8) N (add 1)))""", b"cannot specialize")
    check(root, """(define same {i32 --> i32 --> (i32 --> i32) --> i32} X X F -> (F X))
(define one {i32 --> i32} N -> N)
(define main {i32 --> i32} N -> (same N N (fn one)))""", b"non-exhaustive match")


def budget(root):
    # 31 recursive specializations leave one key for map. The sequence
    # producer and repeated map must not consume any additional keys.
    code = """(define normalize {(slice u8) --> (slice u8)}
  [] -> []
  [13 10 | T] -> [10 | (normalize T)]
  [X | T] -> [X | (normalize T)])
(define copy-byte {u8 --> u8} X -> X)
(define repeat {i32 --> (i32 --> i32) --> i32}
  N F -> (if (> N 0) (repeat (F N) F) 42))
"""
    for count in (31, 32):
        definitions = "".join(f"(define dec-{i} {{i32 --> i32}} X -> (wrap- X 1))\n"
                              for i in range(count))
        calls = "".join(f"_ (repeat N (fn dec-{i}))\n" for i in range(count))
        main = f"""(define main {{i32 --> i32}}
  N -> (let Input (stack-bytes 1 [42])
            Output (stack-bytes 1)
            {calls}
            _ (into Output (normalize Input))
            _ (into Output (map (fn copy-byte) Input))
            _ (into Output (map (fn copy-byte) Input))
         (repeat N (fn dec-0))))"""
        reason = None if count == 31 else b"specialization limit 32 reached at [into copy-byte]"
        check(root, code + definitions + main, reason)


def headers(root):
    header = "(closed result.t ok err)\n"
    main = "(define main {i32 --> i32} N -> 42)"
    check(root, header + main)
    denied = b"invalid or duplicate closed declaration"
    check(root, header + header + main, denied)
    check(root, main + header, denied)

    # Layout expansion removes the declaration, but must not make a
    # subsequent header appear first. Check both platform front ends.
    source, dest = root / "layout.shen", root / "image"
    layout = "(layout pair (lo 4) (hi 4))\n"
    for target in ("macos-arm64", "linux-arm64"):
        mac = target == "macos-arm64"
        args = ("macos.shen",) if mac else ("compile.shen", target)
        platform = "(macos layout)\n" if mac else "(linux layout)\n"
        body = main if mac else "(define main {i32 --> usize --> i32} N P -> 42)"
        source.write_text(platform + header + layout + body)
        host(NEW, *args, source, dest)
        previous = dest.read_bytes()
        source.write_text(platform + layout + header + body)
        for command in ((*args, source, dest), ("analyze.shen", target, source)):
            msg = host(NEW, *command, reject=denied)
            assert f'["{source}" 3 '.encode() in msg, msg
        assert dest.read_bytes() == previous

    manifest = root / "app.program"
    source.write_text(main)
    row = '(source app "layout.shen")\n'
    manifest.write_text("(pre.program app)\n" + header + row)
    host(NEW, "macos.shen", "--program", manifest, dest)
    manifest.write_text("(pre.program app)\n" + row + header)
    host(NEW, "macos.shen", "--program", manifest, dest, reject=b"expected (source")


def run():
    with TemporaryDirectory() as tmp:
        headers(Path(tmp))
        joins(Path(tmp))
        operators(Path(tmp))
        templates(Path(tmp))
        two_inputs(Path(tmp))
        divisors(Path(tmp))
        budget(Path(tmp))


if __name__ == "__main__":
    run()
