"""Check explicit tables against a hosted define, including native offsets."""
from pathlib import Path
from struct import unpack_from
from tempfile import TemporaryDirectory

from support import NEW, NATIVE, TARGETS, host, launch, run


PICK = """(define-table pick {i32 --> i32}
  -2 -> 7
  X -> 13 where (or (= X 0) (= X 2) (= X 3))
  X -> 29 where (and (>= X 4) (<= X 6))
  _ -> 31)"""


def hosted(root):
    oracle = root / "oracle.shen"
    oracle.write_text("""(defmacro table
  [define-table | Rest] -> [define | Rest])
""" + PICK.replace("i32", "number") + "\n" +
                      "".join(f'(output "~A~%" (pick {x}))\n' for x in range(-4, 9)))
    values = [int(n) for n in host(root, oracle.name).splitlines()]
    assert len(values) == 13
    return [f"(= (pick {x}) {v})" for x, v in enumerate(values, -4)]


def program(root):
    checks = hosted(root)
    source = [PICK, """(enum op (one 1) two three)
(define-table loop {usize --> usize}
  0 -> 100
  X -> (loop (wrap- X 1)) where (and (>= X #op.one) (<= X #op.three))
  _ -> 120)
(define-table full {u8 --> i32}
  X -> 6 where (and (>= X 0) (<= X 255))
  _ -> 4)
(define-table word-range {word.t --> i32}
  X -> 9 where (and (u>= X 2) (u<= X 3))
  _ -> 4)
(define-table edge {i32 --> i32}
  1 -> 10
  4 -> 20
  _ -> 30)"""]
    checks += ["(= (word-range 2) 9)", "(= (word-range 4) 4)",
               "(= (loop 3) 100)", "(= (loop 4294967297) 120)",
               "(= (full 255) 6)", "(= (full 0) 6)", "(= (edge 2) 30)"]
    for name, key in [("i8", -128), ("u8", 255), ("i16", -32768), ("u16", 65535),
                      ("i32", -2147483648), ("u32", 4294967295),
                      ("i64", -4294967296), ("u64", 4294967296),
                      ("usize", 2305843009213693951), ("word.t", 1)]:
        source.append(f"(define-table t.{name} {{{name} --> i32}} {key} -> 8 _ -> 5)")
        checks.extend([f"(= (t.{name} {key}) 8)", f"(= (t.{name} 0) 5)"])
    source.append("(define main {i32 --> i32} _ -> (if (and " + " ".join(checks) + ") 42 1))")
    return "\n".join(source)


def inline_program(root):
    checks = hosted(root)
    source = ["""(enum op zero one two three four five six)
(pre.record ticks (n i32 0))
(define tick {i32 --> i32}
  X -> (do (pre.put ticks n (wrap+ (pre.get ticks n) 1)) X))
(define pick {i32 --> i32}
  V -> (let X (type 31 i32)
         (jump-table (tick V)
           -2 -> 7
           X -> 13 where (one-of X #op.zero #op.two #op.three)
           X -> 29 where (in-range X #op.four #op.six)
           _ -> X)))
(define route {usize --> i32 --> i32}
  Op A -> (let-constant X 3
              (jump-table Op
              #op.zero -> (jump-table A 1 -> 42 _ -> 0)
              X -> (route (wrap- X 1) A) where (or (one-of X 1) (in-range X 2 5))
            _ -> (wrap+ A X))))"""]
    checks.extend(["(= (pre.get ticks n) 13)", "(= (route 5 1) 42)", "(= (route 6 3) 6)"])
    rows = """X -> 7 where (in-range X #op.one #op.three)
  X -> 9 where (one-of X #op.four #op.six)
  _ -> 1"""
    for width in ("i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "usize", "word.t"):
        source.append(f"(define-table t.{width} {{{width} --> i32}} {rows})")
        source.append(f"(define j.{width} {{{width} --> i32}} V -> (jump-table V {rows}))")
        for prefix in ("t", "j"):
            checks.extend(f"(= ({prefix}.{width} {k}) {v})"
                          for k, v in enumerate([1, 7, 7, 7, 9, 1, 9]))
    source.append("(define main {i32 --> i32} _ -> (if (and " + " ".join(checks) + ") 42 1))")
    return "\n".join(source)


def offsets(image, target, tables):
    # The PC-relative address instruction points just past the indirect jump.
    if target == "linux-x86-64":
        jump = bytes.fromhex("48 8d 0d 09 00 00 00 48 63 04 81 48 01 c8 ff e0")
    else:
        jump = b"".join(word.to_bytes(4, "little")
                        for word in (0x10000081, 3097516064, 2332033056, 3592355840))
    assert image.count(jump) == tables, (target, image.count(jump))
    if tables:
        base = image.index(jump) + len(jump)
        entries = unpack_from("<9i", image, base)
        assert all(36 <= d < len(image) - base for d in entries)
        assert entries[1] == entries[3]  # both gaps select the default
        assert entries[2] == entries[4] == entries[5]
        assert entries[6] == entries[7] == entries[8]
        assert len(set(entries)) == 4


def invalid(src, dest):
    for query in ("size-of", "offset-of"):
        src.write_text(f"(linux layout) (define-table {query} {{i32 --> i32}} 1 -> 42 _ -> 0) "
                       "(define main {i32 --> i32} _ -> 0)")
        host(NEW, "compile.shen", "linux-arm64", src, dest, reject=b"reserved layout query")

    src.write_text("""(linux workers vm-memory)
(define-table worker {i32 --> i32} 0 -> 1 _ -> (vm.store 0 0 0))
(define main {i32 --> usize --> i32} _ _ -> 0)""")
    host(NEW, "compile.shen", "--unsafe", "linux-arm64", src, dest,
         reject=b"worker reaches forbidden effect")
    for clauses, reason in [
        ("_ -> 0", b"at least one key"),
        ("1 -> 1", b"final wildcard"),
        ("_ -> 1 0 -> 0", b"final wildcard"),
        ("0 -> 1 0 -> 2 _ -> 3", b"overlapping table key"),
        ("#op.one -> 1 1 -> 2 _ -> 3", b"overlapping table key"),
        ("0 -> 1 4 -> 2 _ -> 3", b"sparse table"),
        ("256 -> 0 _ -> 1", b"exact u8 table key"),
        ("-1 -> 0 _ -> 1", b"exact u8 table key"),
        ("1.5 -> 0 _ -> 1", b"exact u8 table key"),
        ("X -> 0 where (and (>= X 3) (<= X 1)) _ -> 1", b"invalid table range"),
        ("X -> 0 where (or (= X 1) (= X 1)) _ -> 1", b"overlapping table key"),
        ("X -> 0 where (and (>= X 1) (<= X 3)) 2 -> 1 _ -> 2", b"overlapping table key"),
        ("X -> 0 where (and (>= X 1) (<= X 256)) _ -> 1", b"exact u8 table key"),
        ("X -> 0 where (= X (wrap+ X 1)) _ -> 1", b"exact u8 table key"),
        ("X -> 0 where (one-of X 1 #op.one) _ -> 1", b"overlapping table key"),
        ("X -> 0 where (or (in-range X 1 3) (one-of X 3 4)) _ -> 1", b"overlapping table key"),
        ("X -> 0 where (in-range X 2 1) _ -> 1", b"invalid table range"),
        ("X -> 0 where (one-of X) _ -> 1", b"unsupported table guard"),
        ("X -> 0 where (in-range Y 1 2) _ -> 1", b"unsupported table guard"),
        ("X -> 0 where (one-of X 255 256) _ -> 1", b"exact u8 table key"),
        ("X -> 0 where (< X 2) _ -> 1", b"unsupported table guard"),
        ("X -> 0 where (= Y 1) _ -> 1", b"unsupported table guard"),
        ("X -> 0 where (if (= X 1) true (= X 2)) _ -> 1", b"unsupported table guard"),
    ]:
        reject(src, dest, "{u8 --> i32} " + clauses, reason)
        src.write_text(f"(enum op (one 1)) (define t {{u8 --> i32}} V -> (jump-table V {clauses})) "
                       "(define main {i32 --> i32} _ -> (t 1))")
        if "1.5" in clauses or "wrap+" in clauses:
            reason = b"table key"
        message = host(NEW, "compile.shen", "linux-arm64", src, dest, reject=reason)
        assert bytes(src) in message and dest.read_bytes() == b"old", message
    reject(src, dest, "{usize --> i32} X -> 0 where (and (>= X 0) (<= X 256)) _ -> 1",
           b"maximum 256 slots")
    for header in ("{N : usize --> usize}", "{usize --> R : usize}",
                   "{usize --> usize} {requires (> N 0)}", "{usize --> usize} {ensures (> R 0)}"):
        reject(src, dest, header + " 0 -> 1 _ -> 2", b"define-table does not accept labels or contracts")
    reject(src, dest, "{float --> i32} 1 -> 2 _ -> 3", b"single integer argument")
    reject(src, dest, "{i32 --> i32 --> i32} 1 _ -> 2 _ _ -> 3", b"single integer argument")


def reject(src, dest, body, reason):
    src.write_text(f"(enum op (one 1))\n(define-table t {body})\n(define main {{i32 --> i32}} _ -> 0)")
    dest.write_bytes(b"old")
    message = host(NEW, "compile.shen", "linux-arm64", src, dest, reject=reason)
    assert bytes(src) in message and dest.read_bytes() == b"old", message


def check():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, dest = root / "table.shen", root / "unsigned"
        text, inline = program(root), inline_program(root)
        for target in TARGETS:
            mac = target == "macos-arm64"
            driver = "macos.shen" if mac else "compile.shen"
            args = [] if mac else [target]
            for flags in ([], ["--smt"]):
                for suite, count in ((text, 15), (inline, 23)):
                    src.write_text(suite)
                    host(NEW, driver, *flags, *args, src, dest)
                    image = dest.read_bytes()
                    offsets(image, target, count)
                    if target == NATIVE:
                        run(launch(root, "table", image), 42)
            src.write_text(text.replace("define-table", "define"))
            host(NEW, driver, *args, src, dest)
            offsets(dest.read_bytes(), target, 0)
            print(target, "checked 38 tables" + (" and executed" if target == NATIVE else ""))
        invalid(src, dest)


if __name__ == "__main__":
    check()
