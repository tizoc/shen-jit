"""Namespaces must disappear before checking, pruning and selecting an ABI."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, host, launch, run as execute


def records(root):
    # Both namespaces declare total. Its fields, accessors and references
    # follow it, on the stack and in an arena.
    src, image = root / "records.shen", root / "image"
    mac = NATIVE == "macos-arm64"
    args = ("macos.shen", src, image) if mac else ("compile.shen", NATIVE, src, image)
    main = "{i32 --> i32} _" if mac or NATIVE.startswith("windows") else "{i32 --> usize --> i32} _ _"
    header = f"({NATIVE.split('-')[0]} arena)\n"
    scoped = header + """(namespace left (export total add)
  (constant size 3)
  (record total (sum : i32) (parts : (array i32 #size)))
  (define add {(ref total) --> i32 --> i32}
    T N -> (do (total.parts-> T 2 N) (total.sum-> T (wrap+ (total.sum T) (total.parts T 2))))))
(namespace right (import left) (export run)
  (record total (count : usize))
  (define fill {(arena u8) --> i32}
    A -> (let Mine (arena-record A total 3)
              Theirs (stack-record left.total)
              _ (total.count-> Mine 2)
              _ (left.add Theirs 30)
              _ (left.total.sum-> Theirs (wrap+ (left.total.sum Theirs) 10))
           (wrap+ (left.total.sum Theirs) (i32.truncate-usize (total.count Mine)))))
  (define run {i32 --> i32} _ -> (arena.with 64 (fn fill))))
(define main """ + main + """ -> (right.run 0))"""
    src.write_text(scoped)
    host(NEW, *args)
    execute(launch(root, "records", image.read_bytes()), 42)
    expected = image.read_bytes()

    # The declared name brings its accessors. Whole names work too.
    whole = (scoped.replace("(arena-record A total", "(arena-record A right.total")
             .replace("(total.count M", "(right.total.count M"))
    chosen = (scoped.replace("(import left)", "(import (left total))")
              .replace("(record total (count", "(record tally (count").replace("A total 3", "A tally 3")
              .replace("(total.count", "(tally.count").replace("left.total", "total"))
    for text in (whole, chosen):
        src.write_text(text)
        host(NEW, *args)
        assert image.read_bytes() == expected

    for before, after, reason in [
        ("(export total add)", "(export add)", b"private to left"),
        ("(import left)", "", b"import left"),
        ("(import left)", "(import (left total))", b"conflicting import"),
        ("(export run)", "(export run missing)", b"unknown export"),
        ("(record total (count : usize))", "(record total (count : usize)) (record total (n : i32))",
         b"duplicate definition"),
        ("(left.add Theirs 30)", "(left.add Mine 30)", b"expected [ref left.total], got [ref right.total]"),
        ("{(ref total) --> i32 --> i32}", "{total --> i32 --> i32}",
         b"record left.total is only used by reference"),
        ("{(ref total) --> i32 --> i32}", "{(ref total) --> total}", b"cannot return record left.total"),
        ("(record total (count : usize))", "(record u8 (count : usize))", b"invalid record u8"),
    ]:
        assert before in scoped
        src.write_text(scoped.replace(before, after))
        assert bytes(src) in host(NEW, *args, reject=reason)

    # Every way to mention a private record is refused, by itself.
    for use in ["(let P (stack-record left.total) 0)", "(left.total.sum P)", "(left.total.sum-> P 1)",
                "(probe 0)) (define probe {(ref left.total) --> i32} _ -> 0"]:
        src.write_text(f"{header}(namespace left (record total (sum : i32)))\n(define main {main} -> {use})")
        host(NEW, *args, reject=b"private to left")


def run():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        records(root)
        src = root / "scope.shen"
        image = root / "image"
        scoped = """(namespace left (import right) (export run)
  (define private {i32 --> i32} N -> (wrap+ N 1))
  (define run {i32 --> i32} N -> (right.run (private N))))
(namespace right (import left) (export run)
  (define private {i32 --> i32} N -> (wrap+ N 40))
  (define run {i32 --> i32} 0 -> (wrap+ 1 (left.run 1)) N -> (private N)))
(define main {i32 --> i32} N -> (left.run N))"""
        flat = """(define left.private {i32 --> i32} N -> (wrap+ N 1))
(define left.run {i32 --> i32} N -> (right.run (left.private N)))
(define right.private {i32 --> i32} N -> (wrap+ N 40))
(define right.run {i32 --> i32} 0 -> (wrap+ 1 (left.run 1)) N -> (right.private N))
(define main {i32 --> i32} N -> (left.run N))"""
        for target in TARGETS:
            args = ("compile.shen", target)
            src.write_text(flat)
            host(NEW, *args, src, image)
            expected = image.read_bytes()
            src.write_text(scoped)
            host(NEW, *args, src, image)
            assert image.read_bytes() == expected

        args = ("compile.shen", "linux-arm64", src, image)
        for text, reason in [
            (scoped.replace("(import right)", ""), b"import right"),
            (scoped.replace("(import right)", "(import missing)"), b"unknown namespace"),
            (scoped.replace("(export run)", "(export other)"), b"unknown export"),
            (scoped.replace("(left.run N)", "(left.private N)"), b"private to left"),
            (scoped.replace("(right.run (private N))", "(right.private N)"), b"private to right"),
            (scoped.replace("(left.run N)", "(fn left.private)"), b"private to left"),
            (scoped.replace("(left.run N)", "(pre.bind o k left.private)"), b"private to left"),
            (scoped.replace("(left.run N)", "(if false (left.private N) N)"), b"private to left"),
            (scoped + "\n(pre.record o (k fn-i32 left.private))", b"private to left"),
        ]:
            src.write_text(text)
            assert bytes(src) in host(NEW, *args, reject=reason)

        src.write_text("""(namespace local (export answer)
  (define check {i32 --> i32} N -> (jump-table N 0 -> 42 _ -> 0))
  (define answer {i32 --> i32} N -> (check N)))
(define main {i32 --> i32} N -> (local.answer 0))""")
        host(NEW, *args)
        src.write_text(src.read_text().replace("(local.answer 0)", "(local.check 0)"))
        host(NEW, *args, reject=b"private to local")

        # A function and a constant may share a spelling. Dotted names
        # in different namespaces never collide.
        scoped = """(namespace numbers (export f.inc tag k)
  (constant k 40)
  (enum tag false true)
  (define k {i32 --> i32} X -> X)
  (define f.inc {i32 --> i32} X -> (k (wrap+ #k #tag.true X))))
(namespace app (import numbers)
  (constant k 0)
  (define f.inc {i32 --> i32}
    #numbers.tag.false -> (numbers.f.inc #numbers.tag.true)
    X -> #numbers.k where (= X #numbers.tag.true)
    _ -> #k)
  (define main {i32 --> i32} N -> (f.inc #k)))"""
        src.write_text(scoped)
        host(NEW, *args)
        for change, reason in [
            (("(import numbers)", ""), b"import numbers"),
            (("tag k)", "k)"), b"private to numbers"),
            (("tag k)", "tag)"), b"private to numbers"),
        ]:
            src.write_text(scoped.replace(*change))
            host(NEW, *args, reject=reason)

        # Selecting by declaration imports both k and #k. A different
        # block of the same namespace has its own selection.
        imports = """(namespace app (import (numbers k tag) other)
  (define main {i32 --> i32} _ -> (other.id (k (wrap+ #tag.one #k (more 0))))))
(namespace other (export id)
  (define id {i32 --> i32} N -> N))
(namespace app (import numbers)
  (define more {i32 --> i32} X -> (numbers.k X)))
(namespace numbers (export k tag)
  (constant k 41)
  (enum tag zero one)
  (define k {i32 --> i32} X -> X))"""
        src.write_text(imports)
        host(NEW, *args)
        expected = image.read_bytes()
        src.write_text(imports.replace("(numbers k tag)", "numbers").replace("(k (wrap+", "(numbers.k (wrap+")
                       .replace("#tag.one #k", "#numbers.tag.one #numbers.k"))
        host(NEW, *args)
        assert image.read_bytes() == expected
        src.write_text(imports.replace("(numbers.k X)", "(k X)"))
        host(NEW, *args, reject=b"app.more")
        src.write_text(imports.replace("(numbers k tag) other", "(numbers k tag) (other k)")
                       .replace("export id", "export k id").replace("(define id", "(constant k 0) (define id"))
        host(NEW, *args, reject=b"conflicting import")

        layout = """(linux layout vm-memory)
(namespace graph (export edge)
  (layout edge words id (next 2 : (handle edge)) words)
  (define id {(handle edge) --> usize} P -> (edge.id P)))
(namespace app (import graph)
  (layout chain words (first : (handle graph.edge)))
  (define get {(handle chain) --> usize} P -> (graph.edge.id (chain.first P)))
  (define type {i32 --> i32} X -> X)
  (define main {i32 --> usize --> i32} _ _ ->
    (if (and (= (type (offset-of graph.edge next) i32) 16)
             (= (type #graph.edge.next i32) 2)
             (= (type #graph.edge.words i32) 3))
        (type 42) 0)))"""
        flags = ("compile.shen", "--unsafe", "--keep-unused", "linux-arm64", src, image)
        src.write_text(layout)
        host(NEW, *flags)
        expected = image.read_bytes()
        selected = layout.replace("(import graph)", "(import (graph edge))").replace("graph.edge", "edge")
        src.write_text(selected)
        host(NEW, *flags)
        assert image.read_bytes() == expected
        for change, reason in [
            (("graph edge)", "graph id)"), b"private to graph"),
            (("graph edge)", "graph missing)"), b"unknown import"),
            (("graph edge)", "graph edge edge)"), b"conflicting import"),
            (("define get", "define edge.id"), b"conflicting import"),
            (("(import (graph edge))", "(import (graph edge)) (export edge)"), b"unknown export"),
        ]:
            src.write_text(selected.replace(*change))
            assert bytes(src) in host(NEW, *flags, reject=reason)

        # A circular import can mention a handle and its offsets before
        # encountering the file that declares the layout.
        header, graph, app = layout.split("(namespace ")
        src.write_text(header + "(namespace " + app + "\n(namespace " + graph)
        host(NEW, *flags)
        for before, after, reason in [
            ("(export edge)", "", b"private to graph"),
            ("(import graph)", "", b"import graph"),
        ]:
            src.write_text(layout.replace(before, after))
            host(NEW, *flags, reject=reason)

        # No function or constant mentions edge. Only the word field needs access.
        holder = "(layout chain words (first 2 : (handle graph.edge)))"
        for export, imports, reason in [("", "(import graph)", b"private to graph"),
                                        ("(export edge)", "", b"import graph")]:
            src.write_text(f"""(linux layout vm-memory)
(namespace graph {export} (layout edge words id))
(namespace app {imports} {holder}
  (define main {{i32 --> usize --> i32}} _ _ -> 0))""")
            host(NEW, *flags, reject=reason)

        # A private layout must protect its generated members even
        # when the reference does not mention its handle type.
        private = "(linux layout vm-memory) (namespace graph (layout edge words id))"
        for use in ["#graph.edge.id", "#graph.edge.words", "(words-of graph.edge)",
                    "(graph.edge.id (graph.edge.make 0))", "(graph.edge.id-address P)"]:
            src.write_text(private + f" (define main {{i32 --> usize --> i32}} _ _ -> {use})")
            host(NEW, *flags, reject=b"private to graph")

        # Headers end at file boundaries. A later block can call an
        # earlier local. Even dotted definitions get a namespace prefix.
        (root / "a.shen").write_text("""(namespace lib)
(define fact {i32 --> i32} N -> (wrap+ 1 N))""")
        (root / "b.shen").write_text("""(namespace lib (export api.apply))
(define api.apply {i32 --> i32} N -> (fact N))""")
        (root / "c.shen").write_text("(define main {i32 --> i32} N -> (lib.api.apply N))")
        src.write_text("""(pre.program c)
(source a "a.shen")
(source b "b.shen" a)
(source c "c.shen" b)""")
        host(NEW, "compile.shen", "--program", "linux-arm64", src, image)
        (root / "c.shen").write_text("(define main {i32 --> i32} N -> (lib.fact N))")
        msg = host(NEW, "compile.shen", "--program", "linux-arm64", src, image, reject=b"private to lib")
        assert bytes(root / "c.shen") in msg


if __name__ == "__main__":
    run()
