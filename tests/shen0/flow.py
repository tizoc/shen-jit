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


def added(count):
    return "(wrap+ " * count + "N" + " 1)" * count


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
    for row in (b"root initial", b"root replacement", b"unreachable unused"):
        assert row in facts and row in report, (row, facts, report)
    # A leaf whose calls all run in place needs no body of its own.
    for name in (b"test", b"arg"):
        assert b"reachable " + name in facts and b"reachable " + name not in report, report
        assert b"inlined " + name + b" into main" in report, report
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
    # The branch and comparison cost two units, each addition one. A body
    # of ten units moves anywhere, else all the copies cost up to 120.
    for sites, adds, expand in [(40, 8, True), (10, 9, True), (11, 9, False),
                                (1, 118, True), (1, 119, False)]:
        calls = " ".join(["(choose N)"] * sites)
        source.write_text(f"""(define choose {{i32 --> i32}} N -> (if (= N 0) 0 {added(adds)}))
(define main {{i32 --> i32}} N -> (do N {calls}))
""")
        report = host(NEW, "compile.shen", "--report", target, source, root / "image")
        assert report.count(b"inlined choose into main") == (sites if expand else 0)
        assert (b"reachable choose" in report) != expand

    # A body weighs what was merged into it, so the inner function moves
    # but the outer one, now over the limit for two sites, does not.
    source.write_text(f"""(define inner {{i32 --> i32}} N -> {added(60)})
(define outer {{i32 --> i32}} N -> (inner (wrap- N 1)))
(define main {{i32 --> i32}} N -> (wrap+ (outer N) (outer 7)))
""")
    report = host(NEW, "compile.shen", "--report", target, source, root / "image")
    assert b"inlined inner into outer" in report
    assert b"reachable outer" in report and b"inlined outer" not in report

    # A long chain moves. Each link costs one, to bind its argument.
    # Analysis still describes every link.
    links = 70
    chain = "".join(f"(define f{i} {{i32 --> i32}} N -> (f{i+1} N))\n"
                    for i in range(links))
    source.write_text(chain + f"""(define f{links} {{i32 --> i32}} N -> (if (= N 0) 0 42))
(define main {{i32 --> i32}} N -> (f0 N))
""")
    facts = host(NEW, "analyze.shen", target, source)
    image = root / "image"
    report = host(NEW, "compile.shen", "--report", target, source, image)
    reported = image.read_bytes()
    host(NEW, "compile.shen", target, source, image)
    assert image.read_bytes() == reported
    for i in range(links + 1):
        assert f" reachable f{i} [".encode() in facts
        assert f"inlined f{i} into {f'f{i-1}' if i else 'main'}\n".encode() in report
    assert b" reachable f" not in report

    # A body of bindings or of sequences alone weighs something too. If
    # it was free it would double at every link and exhaust the heap.
    for last, link in [("(let A N A)", "(let A (g{0} N) (g{0} A))"),
                       ("(do N N)", "(do (g{0} 1) (g{0} 2))")]:
        source.write_text(f"(define g0 {{i32 --> i32}} N -> {last})\n" + "".join(
            f"(define g{i+1} {{i32 --> i32}} N -> {link.format(i)})\n" for i in range(24))
            + "(define main {i32 --> i32} N -> (g24 N))\n")
        report = host(NEW, "compile.shen", "--report", target, source, image)
        _, _, _, _, name, size, *_ = report.split()
        assert b"inlined g0 into g1" in report and name == b"code" and int(size) < 2000, report

    # No function on a cycle moves, however long the way back. A call
    # into the cycle does.
    ring = "".join(f"(define r{i} {{i32 --> i32}} N -> (wrap+ (r{(i+1) % links} N) 1))\n"
                   for i in range(1, links))
    source.write_text(ring + """(define r0 {i32 --> i32} N -> (if (<= N 0) 42 (wrap+ (r1 (wrap- N 1)) 1)))
(define enter {i32 --> i32} N -> (r0 (wrap+ N 100)))
(define main {i32 --> i32} N -> (enter N))
""")
    report = host(NEW, "compile.shen", "--report", target, source, image)
    assert b"inlined enter into main" in report and b"inlined r" not in report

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
    source.write_text(f"""(define answer {{i32 --> i32}} N -> {added(60)})
(define choose {{i32 --> i32}} N -> (if (= N 0) 0 (answer N)))
(define unused {{i32 --> i32}} N -> (choose N))
(define main {{i32 --> i32}} N -> (choose N))
""")
    full = host(NEW, "compile.shen", "--report", "--keep-unused", target, source, image)
    assert b"reachable choose" in full and b"inlined choose" not in full
    pruned = host(NEW, "compile.shen", "--report", target, source, image)
    assert b"inlined choose into main" in pruned and b"unused" not in pruned
