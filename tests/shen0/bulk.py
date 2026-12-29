"""Checked word ranges, overlapping aliases and argument order."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute

CHECK = """
(record log (digits : usize))

(define mark {(ref log) --> usize --> usize}
  L D -> (log.digits-> L (wrap+ (wrap* (log.digits L) 10) D)))

(define matches {(slice usize) --> usize --> usize --> usize --> usize --> boolean}
  W A B C D ->
    (and (< 0 (length W)) (= (at W 0) A)
         (< 1 (length W)) (= (at W 1) B)
         (< 2 (length W)) (= (at W 2) C)
         (< 3 (length W)) (= (at W 3) D)))

\\\\ N words of 5 after the first, and 9 elsewhere.
(define filled? {(slice usize) --> usize --> usize --> boolean}
  W N I -> (if (< I (length W))
               (and (= (at W I) (if (< (wrap- I 1) N) 5 9)) (filled? W N (wrap+ I 1)))
               true))

(define fills {(span usize) --> usize --> boolean}
  W N -> (if (< N 300)
             (and (= (fill-words W 0 302 9) 0) (= (fill-words W 1 N 5) 0)
                  (filled? (read-only W) N 0) (fills W (wrap+ N 1)))
             true))

(define probe {(arena u8) --> i32}
  A ->
    (let L (arena-record A log 111)
         W (arena-words A 4 112)
         E (arena-words A 0 113)
         B (arena-words A 11 114)
         Long (arena-words A 302 115)
         R (read-only W)
         Max (usize.of-halves 4294967295 4294967295)
         High (usize.of-halves 2147483648 42)
         F (fill-words (do (mark L 1) W) (do (mark L 2) 0)
                       (do (mark L 3) 4) (do (mark L 4) High))
         Filled (matches R High High High High)
         _ (fill-words W 1 1 2)
         _ (fill-words W 2 1 3)
         C (copy-words (do (mark L 5) R) (do (mark L 6) 0)
                       (do (mark L 7) W) (do (mark L 8) 1) (do (mark L 9) 3))
      (cases (= false (and (= F 0) Filled (= C 0) (= (log.digits L) 123456789))) 1
             (= false (matches R High High 2 3)) 2
             (= false (and (= (copy-words R 1 W 0 3) 0)
                           (= (copy-words R 0 W 0 4) 0)
                           (matches R High 2 3 3))) 3
             (= false (and (= (fill-words E 0 0 Max) 0)
                           (= (copy-words R 4 E 0 0) 0)
                           (= (copy-words (read-only E) 0 W 4 0) 0))) 4
             (= false (and (= (copy-words R 5 W 0 0) 1)
                           (= (copy-words R 0 W 5 0) 1)
                           (= (copy-words R 0 E 0 1) 1)
                           (= (copy-words (read-only E) 0 W 0 1) 1)
                           (= (fill-words W 5 0 0) 1)
                           (= (copy-words R 3 W 0 2) 1)
                           (= (copy-words R 0 W 3 2) 1)
                           (= (fill-words W 3 2 0) 1)
                           (= (copy-words R Max W 1 2) 1)
                           (= (copy-words R 1 W Max 2) 1)
                           (= (copy-words R 1 W 1 Max) 1)
                           (= (fill-words W 1 Max 0) 1)
                           (= (fill-words W Max 2 0) 1)
                           (matches R High 2 3 3))) 5
             (= false (and (= (fill-words B 0 11 High) 0)
                           (= (fill-words B 5 1 7) 0)
                           (= (copy-words (read-only B) 1 B 0 9) 0)
                           (< 4 (length B)) (= (at B 4) 7) (< 5 (length B)) (= (at B 5) High)
                           (< 8 (length B)) (= (at B 8) High) (< 10 (length B)) (= (at B 10) High))) 6
             (= false (fills Long 0)) 7
             true 42)))
"""


def run():
    system = NATIVE.split("-")[0]
    mac = system == "macos"
    args = ("compile.shen", "--smt", NATIVE)
    signature = "{i32 --> i32} N" if mac else "{i32 --> usize --> i32} N _"
    main = f"(define main {signature} -> (arena.with (usize.of 4096) (fn probe)))"
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, dest = root / "bulk.shen", root / "image"
        source = f"({system} arena words)\n{CHECK}\n{main}"
        src.write_text(source)
        host(NEW, *args, src, dest)
        execute(launch(root, "bulk", dest.read_bytes()), 42)
        for expr, error in [
            ("(copy-words (read-only W) 0 (read-only W) 0 1)", "type error in probe"),
            ("(fill-words (read-only W) 0 1 0)", "type error in probe"),
            ("(copy-words (read-only (stack-bytes 8)) 0 W 0 1)", "type error in probe"),
            ("(sys.copy-words 0 0 0)", "reserved Linux service name sys.copy-words"),
            ("(sys.fill-words 0 0 0)", "reserved Linux service name sys.fill-words"),
            ("(i32.truncate-usize (sys.word-address (read-only W)))",
             "reserved Linux service name sys.word-address"),
        ]:
            src.write_text(f"({system} arena words)\n"
                           f"(define probe {{(arena u8) --> i32}} A -> "
                           f"(let W (arena-words A 1 112) {expr}))\n{main}")
            host(NEW, *args, src, dest, reject=error.encode())
