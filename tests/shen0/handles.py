"""Word layouts must erase before lowering."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, host, launch, run as execute


TYPED = """
(layout packed (byte 1))
(layout cursor words (address : (handle limit)) count)
(layout limit words address count)
(layout packet words (count 1) (tail 2 : (handle packet)) (flags 5) words)

(define location {(handle packet) --> usize}
  P -> (do (packet.tail-> P P) (packet.tail-address (packet.tail P))))

(define as-cursor {usize --> (handle cursor)}
  X -> (cursor.make X))

(define walk {(handle cursor) --> usize --> usize --> usize --> usize}
  C End I Total ->
    (if (< I End) (walk C End (wrap+ I 1) (wrap+ Total (cursor.count C))) Total))

(define use-cursor {(handle cursor) --> i32}
  C -> (do (cursor.address-> C (limit.make (cursor.base C)))
           (cursor.count-> C 7)
           (if (= (limit.base (cursor.address C)) (cursor.base C))
               (i32.truncate-usize (walk C 6 0 0)) 1)))

(define probe {(pool u8) --> i32}
  R -> (if (and (= (size-of cursor) (usize.of 16)) (= (offset-of cursor count) (usize.of 8))
                (region.grow R (words-of packet))
                (= (location (packet.make (vm.base R))) (wrap+ (vm.base R) (offset-of packet tail)))
                (= #packet.tail (usize.of 2)) (= #packet.flags (usize.of 5))
                (= #packet.words (usize.of 6)) (= (size-of packet) (usize.of 48))
                (= #packet.count (usize.of 1))
                (= (words-of limit) (usize.of 2)))
           (use-cursor (as-cursor (vm.base R))) 2))
"""

RAW = """
(define location {usize --> usize}
  P -> (do (vm.store P 2 P) (wrap+ (vm.load P 2) 16)))

(define as-cursor {usize --> usize}
  X -> X)

(define walk {usize --> usize --> usize --> usize --> usize}
  C End I Total ->
    (if (< I End) (walk C End (wrap+ I 1) (wrap+ Total (vm.load C 1))) Total))

(define use-cursor {usize --> i32}
  C -> (do (vm.store C 0 C)
           (vm.store C 1 7)
           (if (= (vm.load C 0) C)
               (i32.truncate-usize (walk C 6 0 0)) 1)))

(define probe {(pool u8) --> i32}
  R -> (if (and (= 16 (usize.of 16)) (= 8 (usize.of 8))
                (region.grow R 6)
                (= (location (vm.base R)) (wrap+ (vm.base R) 16))
                (= 2 (usize.of 2)) (= 5 (usize.of 5))
                (= 6 (usize.of 6)) (= 48 (usize.of 48))
                (= 1 (usize.of 1))
                (= 2 (usize.of 2)))
           (use-cursor (as-cursor (vm.base R))) 2))
"""


FIELDS = """
(namespace link (export cursor) (layout cursor words count))
(namespace client (import (link cursor)) (export probe)
  (layout other words count)
  (layout packed (byte 1))
  (defstruct box (tag : u8) (owner : (handle cursor)))
  (mutable box)
  (define probe {(arena u8) --> i32}
    A -> (let B (stack-record box)
              C (arena-record A box 3)
           (if (and (= (cursor.base (box.owner B)) 0)
                    (= (cursor.base (box.owner C)) 0))
               (let V (box.owner-> B (cursor.make 42))
                    _ (box.owner-> C (box.owner B))
                 (if (= (cursor.base V) (cursor.base (box.owner C)))
                     (i32.truncate-usize (cursor.base V)) 2)) 1))))
"""


def fields(root):
    src, image = root / "fields.shen", root / "out"
    mac = NATIVE == "macos-arm64"
    args = ("macos.shen", "--unsafe") if mac else ("compile.shen", "--unsafe", NATIVE)
    header = f"({NATIVE.split('-')[0]} layout vm-memory arena)"
    sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
    program = header + FIELDS + f"(define main {sig} -> (arena.with (usize.of 64) (fn client.probe)))"
    src.write_text(program)
    host(NEW, *args, src, image)
    execute(launch(root, "fields", image.read_bytes()), 42)
    for before, after, reason in [
        ("(cursor.make 42)", "(other.make 42)", b"type error"),
        ("(cursor.make 42)", "(usize.of 42)", b"type error"),
        ("cursor.base V", "other.base V", b"type error"),
        ("(handle cursor)", "(handle missing)", b"expected mutable field"),
        ("(handle cursor)", "(array (handle cursor) 2)", b"expected mutable field"),
        ("(handle cursor)", "(handle packed)", b"expected mutable field"),
        ("(handle cursor)", "(ref box)", b"expected mutable field"),
        ("(mutable box)", "(value box)", b"immutable scalar"),
        ("(export cursor)", "", b"private to link"),
    ]:
        src.write_text(program.replace(before, after, 1))
        host(NEW, *args, src, image, reject=reason)


def locations(src, image):
    for call in ("(node.next-> P Q)", "(node.next-> Q P)", "(node.next Q)",
                 "(node.next-address Q)", "(node.count-> P Q)", "(node.next-> P (node.next Q))"):
        text = f"""(linux layout vm-memory)
(layout node words (next : (handle node)) count)
(layout other words count)
(define bad {{(handle node) --> (handle other) --> i32}}
  P Q -> (do {call} 0))
(define main {{i32 --> usize --> i32}} _ _ -> 0)"""
        src.write_text(text)
        msg = host(NEW, "compile.shen", "--unsafe", "linux-arm64", src, image, reject=b"type error")
        # A nested bad getter has its own, more precise location.
        site = "(node.next Q)" if "(node.next Q)" in call else call
        start = text.index(site)
        assert f'["{src}" 4 {start} {start + len(site)}]'.encode() in msg, msg


def run():
    with TemporaryDirectory() as directory:
        root = Path(directory)
        fields(root)
        src, image = root / "program.shen", root / "out"
        locations(src, image)
        for target in TARGETS:
            mac = target == "macos-arm64"
            args = ("macos.shen", "--unsafe", "--smt") if mac else ("compile.shen", "--unsafe", "--smt", target)
            header = "(macos layout vm-memory)" if mac else "(linux layout vm-memory)"
            sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
            main = f"\n(define main {sig} -> (region.with (usize.of 6) (fn probe)))"
            src.write_text(header + RAW + main)
            host(NEW, *args, src, image)
            expected = image.read_bytes()
            src.write_text(header + TYPED + main)
            host(NEW, *args, src, image)
            assert image.read_bytes() == expected, target
            if target == NATIVE:
                execute(launch(root, "handles", expected), 42)

        for before, after, message in [
            ("(limit.make (cursor.base C))", "C", b"type error"),
            ("(limit.make (cursor.base C))", "(cursor.base C)", b"type error"),
            ("limit.base (cursor.address C)", "cursor.base (cursor.address C)", b"type error"),
            ("tail 2 : (handle packet)", "tail 2 : (handle missing)", b"unsupported word field"),
            ("tail 2 : (handle packet)", "tail 2 : (handle packed)", b"unsupported word field"),
            ("tail 2 : (handle packet)", "tail 2 : (ref packet)", b"invalid word field"),
            ("tail 2 : (handle packet)", "tail 1 : (handle packet)", b"overlapping word field"),
            ("packet.tail-address", "cursor.count-address", b"type error"),
            ("(flags 5)", "(flags 5) tail-address", b"duplicate definition"),
            ("(flags 5)", "(flags 2)", b"overlapping word field"),
            ("(flags 5)", "(flags 131072)", b"layout exceeds"),
            ("(flags 5)", "(flags 3.5)", b"exact integer"),
            ("(flags 5)", "words tail", b"invalid word field"),
            ("(flags 5) words)", "(flags 5)) (constant packet.words 3)", b"duplicate constant"),
            ("cursor.count C", "limit.count C", b"type error"),
            ("cursor.count-> C", "limit.count-> C", b"type error"),
            ("cursor.make", "limit.make", b"type error"),
            ("cursor.make", "cursor.base", b"type error"),
            ("words address count", "words count count", b"duplicate constant"),
            ("words address count", "words base count", b"invalid word field"),
            ("layout limit words address count", "layout limit (n 8)", b"words-of requires"),
            ("vm-memory", "", b"requires vm-memory"),
            ("layout cursor words", "sys.layout cursor", b"reserved Linux service name"),
            ("(handle cursor)", "(handle other)", b"unsupported native type"),
        ]:
            src.write_text((header + TYPED + main).replace(before, after, 1))
            host(NEW, *args, src, image, reject=message)
            assert image.read_bytes() == expected


if __name__ == "__main__":
    run()
