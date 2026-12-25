"""Scoped record identity, initialization, field evaluation and array bounds."""
from pathlib import Path
import signal
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute

POINT = """(record point (x : i32) (y : (array i32 3)))
"""


# Unsigned 32-bit fields must zero-extend and keep the bytes beside them.
UNSIGNED = """(record halves (tag : u8) (lo : u32) (hi : (array u32 3)) (end : u8))
"""


# Natural alignment puts signed at byte 224 and the one-element array at 248.
MIXED = """(record mixed (tag : u8) (id : i32) (data : (array u8 209))
                       (signed : (array i64 2)) (size : usize) (bits : (array word.t 1)))
"""


def run():
    driver = ("macos.shen",) if NATIVE == "macos-arm64" else ("compile.shen", NATIVE)
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source, image = root / "record.shen", root / "image"

        def check(body, reject=None, prefix=POINT):
            source.write_text(prefix + f"(define main {{i32 --> i32}} N -> {body})")
            image.write_bytes(b"previous")
            host(NEW, *driver, source, image, reject=reject)
            if reject:
                assert image.read_bytes() == b"previous"

        check("""(let P (stack-record point)
                      Alias P
                      X (point.y-> (do (point.x-> P 1) Alias)
                                   (do (point.x-> P (wrap+ (point.x P) 2)) (usize.of 2))
                                   (wrap+ (point.x Alias) 39))
                      P (stack-record point)
                   (if (and (= X 42) (= (point.x Alias) 3) (= (point.x P) 0)
                            (= (point.y P 2) 0) (= (point.y Alias 0) 0))
                       (point.y Alias 2)
                       0))""")
        execute(launch(root, "aliases", image.read_bytes()), 42)

        check("""(let P (stack-record point)
                      I (if (= N 4) (usize.of-halves 2147483648 0)
                                    (usize.from-u32 (u32.bits-i32 N)))
                   (if (= N 3) (point.y P I) (point.y-> P I 42)))""")
        exe = launch(root, "bounds", image.read_bytes())
        trap = signal.SIGILL if NATIVE == "linux-x86-64" else signal.SIGTRAP
        execute(exe, 42, "last")
        execute(exe, -trap, "read", "past")
        execute(exe, -trap, "write", "high", "bit")

        check("""(let B (stack-record block)
                      Last (usize.from-u32 (u32.bits-i32 (wrap+ N 62)))
                      _ (block.words-> B Last 42)
                   (block.words B 63))""",
              prefix="(record block (words : (array i32 64)))\n")
        execute(launch(root, "block", image.read_bytes()), 42)

        check("""(let M (stack-record mixed)
                      I (usize.from-u32 (u32.bits-i32 N))
                      Last (usize.from-u32 (u32.bits-i32 (wrap+ N 207)))
                      _ (mixed.tag-> M 251)
                      _ (mixed.id-> M -42)
                      _ (mixed.data-> M 207 128)
                      Byte (mixed.data-> M Last 255)
                      _ (mixed.signed-> M 0 4294967297)
                      Wide (mixed.signed-> M I -4294967298)
                      _ (mixed.size-> M 4294967299)
                      _ (mixed.bits-> M 0 4294967300)
                   (if (and (= Byte 255) (= Wide -4294967298)
                            (= (mixed.tag M) 251) (= (mixed.id M) -42)
                            (= (mixed.data M 207) 128) (= (mixed.data M 208) 255)
                            (= (mixed.signed M 0) 4294967297) (= (mixed.signed M 1) Wide)
                            (= (mixed.size M) 4294967299) (= (mixed.bits M 0) 4294967300))
                       42 0))""", prefix=MIXED)
        exe = launch(root, "mixed", image.read_bytes())
        execute(exe, 42)
        execute(exe, -trap, "past")

        check("""(let H (stack-record halves)
                      I (usize.from-u32 (u32.bits-i32 N))
                      _ (halves.tag-> H 7)
                      _ (halves.end-> H 9)
                      _ (halves.lo-> H 4294967295)
                      Set (halves.hi-> H I 2147483649)
                   (if (and (= Set 2147483649) (= (halves.hi H 1) 2147483649)
                            (= (halves.hi H 0) 0) (= (halves.hi H 2) 0)
                            (= (usize.from-u32 (halves.lo H)) 4294967295)
                            (> (halves.hi H I) 2147483648)
                            (= (halves.tag H) 7) (= (halves.end H) 9))
                       42 0))""", prefix=UNSIGNED)
        execute(launch(root, "unsigned", image.read_bytes()), 42)

        # A word store that takes its value from a register leaves it there. A
        # setter whose result is used must also return it, with the record in
        # an ordinary register, a loop register or neither.
        cell = """(record cell (x : usize) (l : i64) (a : (array usize 2)))
(define first {(ref cell) --> usize --> usize}
  R N -> (if (= N 7) (cell.x-> R N) (first R (wrap+ N 1))))
(define last {usize --> (ref cell) --> usize}
  N R -> (if (= N 7) (cell.x-> R N) (last (wrap+ N 1) R)))
(define signed {(ref cell) --> i64 --> i64}
  R N -> (if (= N 7) (cell.l-> R N) (signed R (wrap+ N 1))))
(define element {(ref cell) --> usize --> usize}
  R N -> (if (= N 7) (cell.a-> R 1 N) (element R (wrap+ N 1))))
(define bound {(ref cell) --> usize --> usize}
  R N -> (if (= N 7) (let X (cell.x-> R N) (wrap+ X (cell.x R))) (bound R (wrap+ N 1))))
"""
        for call, value in [("(first C 1)", 7), ("(last 1 C)", 7), ("(signed C 1)", 7),
                            ("(element C 1)", 7), ("(bound C 1)", 14)]:
            check(f"(let C (stack-record cell) (if (= {call} {value}) 42 0))", prefix=cell)
            execute(launch(root, "setter", image.read_bytes()), 42)

        for expr, reason in [("(mixed.bits M)", b"wrong number of field arguments"),
                             ("(mixed.signed M 2)", b"field index outside length"),
                             ("(mixed.tag-> M 256)", b"not an exact u8 literal"),
                             ("(mixed.size-> M (mixed.bits M 0))", b"type error")]:
            check(f"(let M (stack-record mixed) (do {expr} N))", reason, MIXED)

        check("""(let A (stack-i32 1)
                      V (let P (stack-record point) (put-i32 A 0 42))
                   (if (< 0 (length V)) (at V 0) 0))""")
        execute(launch(root, "outer", image.read_bytes()), 42)

        for name in ("number", "string", "symbol", "main"):
            check("N", b"invalid record", f"(record {name} (x : i32))\n")

        for fields, reason in [("(x : i32) (x : i32)", b"duplicate field"),
                               ("(x : (array i32 0))", b"expected a field type"),
                               ("(x : (ref point))", b"expected a field type"),
                               ("(x : (array word.t 513))", b"exceeds 4096 bytes")]:
            check("N", reason, f"(record bad {fields})\n")
        check("(let B (stack-record block) N)", b"exceeds 256 bytes",
              "(record block (x : u8) (y : (array i64 32)))\n")
        check("(point.x N)", b"type error")
        check("(let P (stack-record other) (point.x P))", b"expected [ref point]",
              POINT + "(record other (x : i32))\n")
        check("(let Q (let P (stack-record point) P) (point.x Q))", b"record scope")
        check("""(let P (stack-record point)
                      Q (let R (stack-record point) P)
                   (point.x Q))""", b"record scope")
        check("N", b"unsupported native type",
              POINT + "(define leak {(ref point) --> (ref point)} P -> P)\n")
        for sig, form in [("{point --> i32}", b"(ref point)"), ("{i32 --> point --> i32}", b"(ref point)")]:
            names = "P" if sig.startswith("{point") else "I P"
            check("N", b"record point is only used by reference, write " + form,
                  POINT + f"(define whole {sig} {names} -> 1)\n")
        check("N", b"cannot return record point, take a (ref point) argument",
              POINT + "(define whole {i32 --> point} N -> N)\n")
        check("(let P (stack-record point) (main N))", b"self tail transfer")
        for expr in ("(point.y P 3)", "(point.y-> P 3 0)"):
            check(f"(let P (stack-record point) {expr})", b"field index outside length")

        system = NATIVE.split("-")[0]
        signature = "{i32 --> usize --> i32} N _" if system == "linux" else "{i32 --> i32} N"

        def arena(body, capacity, status=42, reject=None, flags=(), helpers=""):
            source.write_text(f"""({system} arena)
(record block (bytes : (array u8 4096)))
(record cell (data : u8))
{helpers}
(define probe {{(arena u8) --> i32}} A -> {body})
(define main {signature} -> (arena.with (usize.of {capacity}) (fn probe)))
""")
            host(NEW, driver[0], *flags, *driver[1:], source, image, reject=reject)
            if not reject:
                execute(launch(root, "arena", image.read_bytes()), status)

        # The header and one rounded cell fit exactly. A failed reservation
        # changes neither the cursor nor the first cell and skips its body.
        arena("""(let C (arena-record A cell 111)
                      _ (cell.data-> C 42)
                      R (let B (arena-record A cell -1) (do (cell.data-> C 0) 0))
                   (if (and (= R -1) (= (arena.used A) 48) (= (arena.put A 1 0 0) -1))
                       (i32.from-u8 (cell.data C)) 0))""", 48)
        arena("""(let B (arena-record A block 111)
                      I (wrap- (arena.used A) 41)
                      _ (block.bytes-> B I 255)
                   (if (and (= (block.bytes B 0) 0) (= (block.bytes B 4095) 255))
                       42 0))""", 4136, flags=("--smt",))
        arena("""(let H (arena.alloc A 1)
                      C (arena-record A cell 111)
                      _ (arena.put A H 0 41)
                   (if (= (cell.data C) 0) (wrap+ (arena.get A H 0) 1) 0))""", 88)
        arena("""(let H (arena.alloc A 24)
                   (if (and (= (arena.put-le32 A H 20 42) 0) (= (arena.put-le32 A H 21 0) -1)
                            (= (arena.put-le32 A H 24 0) -1) (= (arena.get-le32 A H 22) -1))
                       (arena.get-le32 A H 20) 0))""", 96)
        flags = ("--report",)
        arena("(let C (arena-record A cell 42) 0)", 40, flags=flags)
        report = host(NEW, "analyze.shen", NATIVE, source)
        for name in (b"sys.room", b"sys.take"):
            assert b" reachable " + name + b" " in report, report
        arena("""(let B (arena-record A block 111)
                   (i32.from-u8 (block.bytes B (wrap- (arena.used A) 40))))""", 4136, -trap)
        arena("(let C (arena-record A cell 2147483648) 0)", 48, reject=b"failure literal")
        arena("(let C (arena-record A cell 0) C)", 48, reject=b"type error")
        arena("(i32.from-u8 (cell.data (usize.of 40)))", 48, reject=b"type error")
        # A generated owner binding must not capture the caller's name.
        arena("""(let Arena1 A
                      C (arena-record Arena1 cell 111)
                      _ (cell.data-> C 42)
                   (if (= (arena.used Arena1) 48) (i32.from-u8 (cell.data C)) 0))""", 48)

        # Count elements, evaluate owner before count exactly once and
        # preserve all 64 bits through the writable alias and read-only view.
        arena("""(let C (arena-record A cell 111)
                      W (arena-words (do (cell.data-> C (wrap+ (cell.data C) 1)) A)
                                     (do (cell.data-> C (wrap* (cell.data C) 2))
                                         (wrap- (arena.used A) 46)) 112)
                      I (usize.of 1)
                   (if (and (< I (length W)) (= (cell.data C) 2)
                            (= (arena.used A) 64) (= (at W I) 0))
                       (let V (put-usize W I (usize.of-halves 2147483648 42))
                         (if (and (= (at (read-only V) I) (usize.of-halves 2147483648 42))
                                  (= (at W I) (at V I)))
                             42 0))
                       0))""", 64, flags=("--smt",))
        report = host(NEW, "analyze.shen", NATIVE, source)
        for name in (b"sys.room", b"sys.take"):
            assert b" reachable " + name + b" " in report, report
        # Read through a computed view after rebinding the outer name.
        arena("""(let W (arena-words A 1 111)
                      Alias W
                      W (arena-words A (length W) 112)
                      I (usize.of 0)
                   (if (and (< I (length W)) (< I (length Alias)))
                       (if (and (= (at (put-usize W I 4294967338) I) 4294967338)
                                (= (at Alias I) 0)) 42 1)
                       2))""", 56, flags=("--smt",))
        # Zero fits even at exhaustion. Multiplication by eight must not
        # wrap a large request into a successful allocation.
        arena("""(let E (arena-words A 0 111)
                      X (let W (arena-words A (usize.of-halves 536870912 1) -1) 0)
                      Y (let W (arena-words A 2 17) 0)
                      V (arena-words A 1 112)
                      Z (arena-words A 0 113)
                   (if (and (= (length E) 0) (= (length Z) 0) (= X -1)
                            (= Y 17) (= (length V) 1) (= (arena.used A) 48))
                       42 0))""", 48, flags=flags)
        for expr in ("(at W 0)", "(put-usize W 0 1)",
                     "(if (< 0 (length W)) (let W (arena-words A 0 1) (do (at W 0) 0)) 0)"):
            arena(f"(let W (arena-words A 1 111) (do {expr} 0))", 48, reject=b"unproved usize")
        arena("""(let W (arena-words A 1 111)
                      V (arena-words A 1 112)
                   (if (< 0 (length W)) (i32.truncate-usize (at V 0)) 0))""",
              56, reject=b"unproved usize", flags=("--smt",))
        arena("(let W (arena-words A 1 111) W)", 48, reject=b"type error")
        arena("(let W (arena-words A 1 111) (do (put-i32 W 0 1) 0))", 48, reject=b"type error")

        # Copy into a fresh inner arena through a captured slice. Failure
        # after the first store must leave the outer owner usable for retry.
        copy = """(define transfer {(slice usize) --> (arena u8) --> i32}
  Old A ->
    (let W (arena-words A 1 111)
      (if (and (< 0 (length Old)) (< 0 (length W)))
          (let _ (put-usize W 0 (wrap+ (at Old 0) 1))
               More (arena-words A 1 112)
            (if (< 0 (length More))
                (do (put-usize More 0 (at W 0))
                    (i32.truncate-usize (at More 0)))
                1))
          2)))"""
        arena("""(let W (arena-words A 1 110)
                   (if (< 0 (length W))
                       (let _ (put-usize W 0 41)
                            Old (read-only W)
                            R (arena.with (usize.of 48) (transfer Old))
                            Retry (arena.with (usize.of 56) (transfer Old))
                         (if (and (= R 112) (= (at Old 0) 41) (= (arena.used A) 48))
                             Retry 3))
                       4))""", 48, helpers=copy, flags=("--smt",))
