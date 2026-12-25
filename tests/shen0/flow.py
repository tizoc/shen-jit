"""Independent source attribution and checked graph expectations."""
from pathlib import Path

from support import NEW, host


def loops(root, target):
    source = root / "loops.shen"
    for name, definition, call in [
        ("normalize", """(define normalize {(slice u8) --> (slice u8)}
  [] -> []
  [13 10 | T] -> [10 | (normalize T)]
  [X | T] -> [X | (normalize T)])""", "(normalize Input)"),
        ("identity", "(define identity {u8 --> u8} X -> X)", "(map (fn identity) Input)"),
    ]:
        source.write_text(definition + f"""
(define main {{i32 --> i32}}
  _ -> (let Input (stack-bytes 1 [65])
            Out (stack-bytes 1)
            _ (into Out {call})
            _ (into Out {call})
         42))""")
        report = host(NEW, "analyze.shen", target, source).decode()
        key = f'[into {name}] ["{source}" 1 0 {len(definition)}]'
        assert report.count(key) == 1, report
        loop, = [line.split()[1] for line in report.splitlines() if key in line]
        main, = [line.split()[1] for line in report.splitlines() if " root main " in line]
        for fact in (f"edge [{main} {loop}]", f"edge [{loop} {loop}]",
                     f"effect [{main} at]", f"effect [{loop} put-byte]"):
            assert fact in report, report
        if name == "identity":
            assert f"edge [{loop} 0]" in report
    source.write_text(source.read_text().replace("X -> X", "X -> (sys.word X)"))
    host(NEW, "analyze.shen", target, source, reject=b"reserved Linux service name")


def workers(root, target):
    source = root / "workers.shen"
    image = root / "worker-image"

    def check(flags, reason=None):
        image.write_bytes(b"old")
        host(NEW, "compile.shen", *flags, target, source, image, reject=reason)
        facts = host(NEW, "analyze.shen", *flags, target, source, reject=reason)
        if reason:
            assert image.read_bytes() == b"old"
        return facts

    for services, flags in [("workers", ()), ("signals workers", ("--unsafe",))]:
        program = f"""(linux {services})
(static shared (n : i32 0))
(define apply-one {{i32 --> (i32 --> i32) --> i32}} X F -> (F X))
(define change {{i32 --> i32}} X -> (shared.n-> X))
(define worker {{i32 --> i32}} N -> (apply-one N (fn change)))
(define main {{i32 --> usize --> i32}} N _ -> N)"""
        source.write_text(program)
        msg = check(flags, b"worker reaches forbidden effect store")
        start = program.index("(define worker")
        end = program.index("\n", start)
        assert f'["{source}" 5 {start} {end}]'.encode() in msg, msg
        source.write_text(program.replace("(shared.n-> X)", '(do (write-bytes 2 "x") X)'))
        assert b" write]" in check(flags)
        source.write_text(program.replace("(shared.n-> X)", "(sys.word X)"))
        check(flags, b"reserved Linux service name")
        source.write_text(program.replace("worker {i32 --> i32} N", "worker {i32 --> i32 --> i32} N M"))
        check(flags, b"type error")

    source.write_text("""(linux arena workers)
(define probe {(arena u8) --> i32} A -> (let W (arena-words A 1 111) 42))
(define worker {i32 --> i32} N -> (arena.with (usize.of 48) (fn probe)))
(define main {i32 --> usize --> i32} N _ -> N)""")
    check((), b"worker reaches forbidden effect sys")

    source = Path("tests/shen0/integrated.shen0")
    check(("--unsafe",), b"worker reaches forbidden effect")


def graph(root, target):
    source = root / "graph.shen"
    source.write_text("""(static slot (target : fn-i32 initial))
(define initial {i32 --> i32} N -> N)
(define replacement {i32 --> i32} N -> (write-bytes 1 "changed"))
(define unused {i32 --> i32} N -> (slot.target-> (fn replacement)))
(define test {i32 --> i32} N -> N)
(define arg {i32 --> i32} N -> N)
(define main {i32 --> i32}
  N -> (if (> (test N) 0) (invoke slot.target (arg N)) 0))""")
    facts = host(NEW, "analyze.shen", target, source)
    assert b"effect [5 write]" in facts and b"edge [5 1]" in facts, facts
    report = host(NEW, "compile.shen", "--report", "--keep-unused", target, source, root / "image")
    for row in (b"root initial", b"root replacement", b"unreachable unused",
                b"reachable test", b"reachable arg"):
        assert row in facts and row in report, (row, facts, report)
    pruned = host(NEW, "compile.shen", "--report", target, source, root / "image")
    assert b"unused" not in pruned and b"root replacement" in pruned
    source.write_text("""(define start {usize --> usize} I -> I)
(define word {(slice u8) --> usize} B -> (read-le16 B (start 0)))
(define main {i32 --> i32} N -> (i32.truncate-usize (word (bytes "ab"))))""")
    facts = host(NEW, "analyze.shen", target, source)
    for row in (b"reachable start", b"local-effect [1 load-le]", b"effect [2 load-le]"):
        assert row in facts, (row, facts)

    signals = Path("tests/shen0/signals.shen0")
    for result in (host(NEW, "analyze.shen", "--unsafe", target, signals),
                   host(NEW, "compile.shen", "--unsafe", "--report", target, signals, root / "image")):
        assert b"root sys.restorer" in result, result

    # Count sites, even when they share a caller. Preserve the original
    # graph for analysis and charge emitted bytes to the surviving body.
    # The branch and comparison cost two units, each addition one.
    for sites, adds, expand in [(16, 3, True), (17, 3, False), (2, 4, False)]:
        value = "N"
        for _ in range(adds):
            value = f"(wrap+ {value} 1)"
        calls = " ".join(["(choose N)"] * sites)
        source.write_text(f"""(define choose {{i32 --> i32}} N -> (if (= N 0) 0 {value}))
(define main {{i32 --> i32}} N -> (do {calls}))
""")
        report = host(NEW, "compile.shen", "--report", target, source, root / "image")
        assert report.count(b"inlined choose into main") == (sites if expand else 0)
        assert (b"reachable choose" in report) != expand

    # One deep caller keeps the helper out of line for both callers.
    links = "".join(f"(define g{i} {{i32 --> i32}} N -> (g{i+1} N))\n" for i in range(4))
    source.write_text(links + """(define g4 {i32 --> i32} N -> (if (= N 0) 0 21))
(define main {i32 --> i32} N -> (wrap+ (g4 N) (g0 N)))
""")
    report = host(NEW, "compile.shen", "--report", target, source, root / "image")
    assert b"reachable g4" in report and b"inlined g4" not in report

    chain = "".join(f"(define f{i} {{i32 --> i32}} N -> (f{i+1} (wrap+ N 1)))\n"
                    for i in range(5))
    source.write_text(chain + """(define f5 {i32 --> i32} N -> (if (= N 0) 0 42))
(define main {i32 --> i32} N -> (f0 N))
""")
    facts = host(NEW, "analyze.shen", target, source)
    image = root / "image"
    report = host(NEW, "compile.shen", "--report", target, source, image)
    reported = image.read_bytes()
    host(NEW, "compile.shen", target, source, image)
    assert image.read_bytes() == reported
    for i, caller in enumerate(("main", "f0", "f1", "f2")):
        assert f"reachable f{i}".encode() in facts
        assert f"inlined f{i} into {caller}".encode() in report
    assert b"reachable f4" in report and b"reachable f5" in report

    # Removing an unreachable installation must leave its target rooted,
    # even if the remaining program contains just one direct call to it.
    source.write_text("""(static slot (target : fn-i32 initial))
(define initial {i32 --> i32} N -> N)
(define target {i32 --> i32} N -> (if (= N 0) 0 42))
(define unused {i32 --> i32} N -> (slot.target-> (fn target)))
(define main {i32 --> i32} N -> (target N))
""")
    report = host(NEW, "compile.shen", "--report", target, source, image)
    assert b"root target" in report and b"unused" not in report

    # Pruning removes one caller, leaving a single site. The old graph
    # still determines roots, but the report must omit the dead edge.
    source.write_text("""(define answer {i32 --> i32} N -> (wrap+ N 41))
(define choose {i32 --> i32} N -> (if (= N 0) 0 (answer N)))
(define unused {i32 --> i32} N -> (choose N))
(define main {i32 --> i32} N -> (choose N))
""")
    full = host(NEW, "compile.shen", "--report", "--keep-unused", target, source, image)
    assert b"reachable choose" in full and b"inlined choose" not in full
    pruned = host(NEW, "compile.shen", "--report", target, source, image)
    assert b"inlined choose into main" in pruned and b"unused" not in pruned
