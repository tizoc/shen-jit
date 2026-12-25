"""Stable, scoped growth through a region handle."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute

CHECK = """
(define compare-prefix {(span usize) --> (span usize) --> i32}
  Old New ->
    (if (and (= (length Old) 8192) (= (length New) 8193)
             (< 8191 (length Old)) (< 8191 (length New)) (< 8192 (length New))
             (= (at New 8191) 99) (= (at New 8192) 0)
             (= (fill-words Old 8192 1 7) 1))
        (do (put-usize New 8191 42)
            (put-usize New 8192 11)
            (if (= (at New 8192) 11) (i32.truncate-usize (at Old 8191)) 1))
        2))

(define grow {region --> (span usize) --> i32}
  R Old ->
    (if (< 8191 (length Old))
        (do (put-usize Old 8191 99)
            (if (and (region.grow R 8193)
                     (= (region.grow R 8192) false)
                     (= (region.grow R 8194) false)
                     (= (region.grow R (usize.of-halves 4294967295 4294967295)) false))
                (region.use R (compare-prefix Old))
                3))
        4))

(define empty {(span usize) --> i32}
  W -> (if (= (length W) 0) 0 5))

(define probe {region --> i32}
  R -> (if (and (= (region.use R (fn empty)) 0)
                (region.grow R 0) (region.grow R 1)
                (region.grow R 8192) (region.grow R 8192))
           (region.use R (grow R))
           6))

(define check {usize --> i32}
  N -> (if (and (= (region.with (usize.of 0) (fn probe)) 115)
                (= (region.with (usize.of-halves 2 1) (fn probe)) 115))
           (region.with N (fn probe))
           7))
"""

ARENA = """
(define full {(arena u8) --> i32}
  A -> (let Extra (arena-words A 1 42) 1))

(define exact {usize --> (arena u8) --> i32}
  N A -> (let W (arena-words A N 2)
              Last (wrap- N 1)
           (if (and (< Last (length W)) (= (at W Last) 0)
                    (= (arena.used A) (wrap+ 40 (shl N 3))))
               (do (put-usize W Last 42)
                   (if (= (full A) 42) (i32.truncate-usize (at W Last)) 3))
               4)))

(define check-arena {i32 --> i32}
  _ -> (if (and (= (region.arena (usize.of 32) (fn full)) 115)
                (= (region.arena (usize.of 41) (fn full)) 115)
                (= (region.arena (usize.of 1073741832) (fn full)) 115)
                (= (region.arena (usize.of 40) (fn full)) 42)
                (= (region.arena (usize.of 65536) (exact (usize.of 8187))) 42))
           (region.arena (usize.of 65544) (exact (usize.of 8188)))
           5))
"""


def run():
    system = NATIVE.split("-")[0]
    mac = system == "macos"
    args = ("compile.shen", "--smt", NATIVE)
    sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
    main = f"(define main {sig} -> (check 8193))"
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, dest = root / "region.shen", root / "image"
        src.write_text(f"({system} region words)\n{CHECK}\n{main}")
        host(NEW, *args, src, dest)
        execute(launch(root, "grow", dest.read_bytes()), 42)

        src.write_text(f"({system} region arena)\n{ARENA}\n"
                       f"(define main {sig} -> (check-arena 0))")
        host(NEW, *args, src, dest)
        execute(launch(root, "arena", dest.read_bytes()), 42)

        for expr, error in [
            ("(sys.region-commit 0 0 0)", b"reserved Linux service name sys.region-commit"),
            ("(region.arena (usize.of 40) (fn empty))", b"type error"),
            ("(sys.word-span 0 1)", b"reserved Linux service name sys.word-span"),
            ("(sys.region 0)", b"reserved Linux service name sys.region"),
            ("(sys.base R)", b"reserved Linux service name sys.base"),
            ("(region.use (usize.of 0) (fn empty))", b"type error"),
            ("(region.use W (fn empty))", b"type error"),
            ("(region.grow (usize.of 65536) 1)", b"type error"),
            ("(= R R)", b"type error"),
            ("(wrap+ R 1)", b"type error"),
            ("(vm.load R 0)", b"type error"),
            ("(put-usize W 0 R)", b"type error"),
            ("(at W 0)", b"unproved usize"),
        ]:
            src.write_text(f"({system} region)\n"
                           "(define empty {(span usize) --> i32} W -> 0)\n"
                           f"(define bad {{region --> (span usize) --> i32}} R W -> (do {expr} 0))\n"
                           f"(define main {sig} -> 0)")
            host(NEW, *args, src, dest, reject=error)
        for form, error in [
            ("(define leak {region --> region} R -> R)", b"unsupported native type region"),
            ("(define leak {region --> (result.t (i32 * region))} R -> (ok R))", b"unsupported native type"),
            ("(record keep (handle : region))", b"expected a field type or fixed array, got region"),
            ("(pre.record keep (handle region 0))", b"invalid field type or function in keep.handle"),
        ]:
            src.write_text(f"({system} region)\n{form}\n(define main {sig} -> 0)")
            host(NEW, *args, src, dest, reject=error)

        if not mac:
            src.write_text("""(linux region workers)
(define probe {region --> i32} R -> 0)
(define worker {i32 --> i32} N -> (region.with (usize.of 42) (fn probe)))
(define main {i32 --> usize --> i32} N P -> 0)""")
            host(NEW, *args, src, dest, reject=b"worker reaches forbidden effect sys")
