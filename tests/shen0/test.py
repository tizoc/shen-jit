"""From the repository root, run python3 -B tests/shen0/test.py."""
from pathlib import Path
import resource
import shutil
import signal
import subprocess
from tempfile import TemporaryDirectory

import borrowing
import buffer_input
import constants
import macros
import modules
import x86
import handles
import contexts
import control
import flow
import sequences
import scratch
import storage
import records
import region
import traps
import numeric
import lowering
import bulk
import type_cases
import refine
from support import NATIVE, NEW, TARGETS, build, host, launch, run

EXAMPLES = NEW / "examples"


def application(root, target, source, *flags):
    image = root / "application"
    image.write_bytes(b"")
    output = host(NEW, "compile.shen", "--program", *flags, target, source, image)
    assert (b"budget " in output) == ("--report" in flags)
    assert image.stat().st_size > 0
    return image.read_bytes()


def examples(root, target):
    for name in ("choose", "specialize"):
        source = EXAMPLES / (name + ".shen0")
        image = build(root, target, source)
        # Check analyzer roots and call edges on the same source.
        facts = host(NEW, "analyze.shen", target, source)
        assert b"root main" in facts and b"edge " in facts
        if target == NATIVE:
            exe = launch(root, name, image)
            run(exe, 42)
            run(exe, 7 if name == "choose" else 42, "extra")

    platform = target.split("-")[0]
    source = EXAMPLES / "copy" / f"copy-{platform}.program"
    image = application(root, target, source, "--smt")
    facts = host(NEW, "analyze.shen", "--program", target, source)
    assert b"[sys.next-chunk sys.reader send]" in facts and b" indirect]" not in facts
    image = application(root, target, source, "--report")
    if target == NATIVE:
        exe = launch(root, "copy", image)
        src, dst = root / "input file", root / "output file"
        src.write_bytes(bytes(range(256)) * 256 + b"!")
        run(exe, 2)
        run(exe, 112, root / "missing", dst)
        assert not dst.exists()
        run(exe, 0, src, dst)
        run(exe, 112, src, dst)
        assert dst.read_bytes() == src.read_bytes()
        partial = root / "partial"
        run(exe, 111, root, partial)
        assert partial.read_bytes() == b""


def lines(root):
    folder = EXAMPLES / "lines"
    # The guide shows this program and the error its first guard prevents.
    code = (folder / "lines.shen0").read_text()
    assert code in Path("docs/shen0.md").read_text()
    for target in (*TARGETS, "windows-x86-64"):
        source = folder / f"lines-{target.split('-')[0]}.program"
        image = application(root, target, source)
        assert application(root, target, source, "--smt")
        if target == NATIVE:
            exe = launch(root, "lines", image)
            # The second newline of the long line starts the next chunk.
            for text in (b"", b"no newline", b"one\n", b"a\n\nb\nc", b"x" * 65535 + b"\n\n",
                         b"\n" * 200000):
                result = subprocess.run([exe], input=text, capture_output=True, timeout=10)
                assert (result.returncode, result.stderr) == (0, b""), result
                assert result.stdout == b"%d\n" % text.count(b"\n"), result
    for path in folder.iterdir():
        (root / path.name).write_bytes(path.read_bytes())
    assert code.count("(>= I (length Bytes))") == 1
    (root / "lines.shen0").write_text(code.replace("(>= I", "(> I"))
    host(NEW, "compile.shen", "--program", "linux-arm64", root / "lines-linux.program", root / "bad",
         reject=b"unproved byte access [at Bytes I], need (usize.< index (length view))")


def rotations(root, target):
    source = root / "rotate.shen"
    source.write_text("""(define main {i32 --> i32}
  N ->
    (let X (u32.bits-i32 N)
         Y (u64.from-u32 X)
      (if (and (= (rotr X 1) 2147483648)
               (= (rotr Y 33) (u64.of-halves 0 2147483648)))
          42
          7)))
""")
    image = build(root, target, source)
    if target == NATIVE:
        exe = launch(root, "rotate", image)
        run(exe, 42)
        run(exe, 7, "extra")


def tagged_arguments(root, target):
    # Keep both words of the result across 100001 self-tail calls.
    image = build(root, target, Path("tests/shen0/carry.shen0"))
    if target == NATIVE:
        exe = launch(root, "carry", image)
        run(exe, 42)
        run(exe, 7, "extra")


def bounds(root, target):
    for limit in (2, 3):
        source = root / f"bounds-{limit}.shen"
        source.write_text(f"""(pre.array a i32 3)
(define main {{i32 --> i32}}
  N ->
    (let I (usize.from-u32 (u32.bits-i32 N))
      (if (< I {limit})
          (pre.put a (wrap+ I 1) 42)
          7)))
""")
        images = []
        for mode in ((), ("--smt",)):
            image = build(root, target, source, *mode)
            images.append(image)
            if target == NATIVE:
                exe = launch(root, f"bounds-{limit}-{len(mode)}", image)
                run(exe, 42)
                trap = signal.SIGILL if target == "linux-x86-64" else signal.SIGTRAP
                run(exe, 7 if limit == 2 else -trap, "extra")
        # Only I < 2 proves that I + 1 is inside the three-element array.
        assert (images[0] != images[1]) == (limit == 2), (target, limit)


def shared_sources(root, target):
    # Exercise the machine writers as guest code as well as host functions.
    src = root / "writers.shen"
    if target == "macos-arm64":
        system, main = "macos", "{i32 --> i32} N"
    else:
        system, main = "linux", "{i32 --> usize --> i32} N P"
    src.write_text(f"({system} encoder-memory elf-writer macho-writer)\n"
                   f"(define main {main} -> 42)\n")
    build(root, target, src)
    # Only a compiler-injected file can open the host namespace wrapper.
    src.write_text("(shen.x.namespace shen0.machine (define main {i32 --> i32} N -> 42))")
    build(root, target, src, reject=b"expected a typed definition")


def independent(root):
    # Check that the compiler and its services work from an isolated directory.
    work = root / "standalone"
    shutil.copytree(NEW, work / NEW)
    (work / "lib").symlink_to(Path("lib").resolve(), target_is_directory=True)
    host(Path("tests/shen0").resolve(), "namespaces.shen", cwd=work)
    for target in TARGETS:
        system = target.split("-")[0]
        source = EXAMPLES / "copy" / f"copy-{system}.program"
        image = root / "standalone-image"
        image.write_bytes(b"")
        host(NEW, "compile.shen", "--program", "--smt", target, source, image, cwd=work)
        assert image.stat().st_size > 0
        facts = host(NEW, "analyze.shen", "--program", target, source, cwd=work)
        assert b"root main" in facts and b"tools/shen0/lib/" in facts

    # A dependency in the same library file still needs an explicit export.
    (work / NEW / "lib/arena.shen0").write_text("""
(namespace sys.arena)
(define hidden {i32 --> i32} N -> N)
(namespace sys.buffer (import (sys.arena hidden)))
(define unused {i32 --> i32} N -> (hidden N))
""")
    source = work / "private.shen0"
    source.write_text("(linux buffer) (define main {i32 --> usize --> i32} N _ -> N)")
    host(NEW, "compile.shen", "linux-arm64", source, image,
         cwd=work, reject=b"private to sys.arena")


def library_pruning(root):
    src, dest = root / "services.shen0", root / "services"
    for target in (*TARGETS, "windows-x86-64"):
        system = target.split("-")[0]
        mac = system == "macos"
        sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
        args = ("compile.shen", target)
        main = f"(define main {sig} -> 0)"
        src.write_text(f"({system} arena)\n" + main)
        host(NEW, *args, src, dest)
        expected = dest.read_bytes()
        src.write_text(f"({system} arena buffer intern)\n" + main)
        host(NEW, *args, src, dest)
        assert dest.read_bytes() == expected, target

    # Unused application bodies stay only on request, with what they need.
    for target in (*TARGETS, "windows-x86-64"):
        system = target.split("-")[0]
        sig = "{i32 --> i32} _" if system == "macos" else "{i32 --> usize --> i32} _ _"
        src.write_text(f"({system} arena)\n"
                       "(define unused {(arena u8) --> usize} A -> (arena.used A))\n"
                       f"(define main {sig} -> 0)")
        for keep in [(), ("--keep-unused",)]:
            report = host(NEW, "compile.shen", "--report", *keep, target, src, dest)
            image = dest.read_bytes()
            assert report.startswith(b"file %d " % len(image)), report
            assert b" root main\n" in report, report
            assert (b" unreachable unused\n" in report) == bool(keep), report
            assert (b"arena.used" in report) == bool(keep), report
            assert b"arena.alloc" not in report, report
            host(NEW, "compile.shen", *keep, target, src, dest)
            assert dest.read_bytes() == image, target
            if system == "macos":
                host(NEW, "macos.shen", *keep, src, dest)
                assert dest.read_bytes() == image
    src.write_text("(linux arena)\n"
                   "(define unused {(arena u8) --> usize} A -> (arena.used A))\n"
                   "(define main {i32 --> usize --> i32} _ _ -> 0)")
    src.write_text(src.read_text().replace("arena.used", "sys.arena.count-slots"))
    host(NEW, "compile.shen", "linux-arm64", src, dest,
         reject=b"reserved Linux service name")


def private_forms(root):
    manifest = root / "bad.program"
    manifest.write_text('(pre.program app)\n(source app "main.shen" dep)\n(source dep "dep.shen")')
    (root / "main.shen").write_text("(define main {i32 --> i32} N -> N)")
    dep = root / "dep.shen"
    for op, reason in [("pre.success", b"private result"), ("pre.sequence-into", b"private sequence"),
                       ("pre.discard", b"private discard")]:
        form = f"(define forge {{i32 --> i32}} N -> ({op} N))"
        dep.write_text(form)
        for args in [("analyze.shen", "--program", "linux-arm64", manifest),
                     ("macos.shen", "--program", manifest, root / "bad-image")]:
            msg = host(NEW, *args, reject=reason)
            assert f'["{dep}" 1 0 {len(form)}]'.encode() in msg, msg


def permissions(root, target):
    src, dest = root / "permission.shen", root / "unsigned"
    mac = target.startswith("macos")
    system = target.split("-")[0]
    sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
    main = f"(define main {sig} -> 0)"
    driver = "macos.shen" if mac else "compile.shen"
    args = [] if mac else [target]
    src.write_text(f"({system} vm-memory)\n" + main)
    host(NEW, driver, *args, src, dest, reject=b"requires --unsafe")
    host(NEW, "analyze.shen", target, src, reject=b"requires --unsafe")
    src.write_text(f"({system} ffi)\n(define f {{usize --> usize}} P -> (vm.load P 0))\n" + main)
    host(NEW, driver, "--unsafe", *args, src, dest, reject=b"type error in f")
    if not mac:
        src.write_text("(linux vm-memory workers)\n"
                       "(define worker {i32 --> i32} _ -> (vm.store 0 0 0))\n" + main)
        host(NEW, driver, "--unsafe", *args, src, dest,
             reject=b"worker reaches forbidden effect")


def errors(root, target):
    src = root / "bad.shen"
    src.write_text("(define main {i32 --> i32}\n  N -> (missing N))")
    reason = build(root, target, src, reject=b"type error in main")
    assert bytes(src) in reason
    host(NEW, "analyze.shen", target, src, reject=b"type error in main")
    src.write_text("""(define select {(slice u8) --> B : (slice u8) --> (slice u8)} {borrows B}
  A B -> A)
(define main {i32 --> i32} _ -> 0)""")
    build(root, target, src, reject=b"cannot prove result borrows argument 2")
    if target.startswith("linux"):
        flow.workers(root, target)
        flow.graph(root, target)
        image = build(root, target, Path("tests/shen0/handoff.shen0"), "--unsafe")
        if target == NATIVE:
            run(launch(root, "handoff", image), 42)
        src.write_text("(linux io)\n(define main {i32 --> i32} N -> 0)")
        build(root, target, src, "--unsafe", reject=b"internal Linux dependency io")
        for request, missing in [("raw-linux", "signals"), ("signals raw-workers", "raw-linux")]:
            src.write_text(f"(linux {request})\n(define main {{i32 --> i32}} N -> 0)")
            build(root, target, src, reject=b"requires --unsafe")
            build(root, target, src, "--unsafe", reject=f"{missing} must be requested explicitly".encode())
        src.write_text("""(linux signals raw-linux)
(define main {i32 --> usize --> i32} N P -> (if (> (linux.envp 0) 8) 42 1))""")
        image = build(root, target, src, "--unsafe")
        if target == NATIVE:
            run(launch(root, "initial-stack", image), 42)
        src.write_text("(linux process)\n(define main {i32 --> usize --> i32} N P -> 0)")
        build(root, target, src, reject=b"requires --unsafe")
        build(root, target, src, "--unsafe")
        build(root, target, src, "--smt", "--smt", reject=b"usage:")
    else:
        args = ("macos.shen", "--smt", "--smt", src, root / "bad-image")
        assert b"[--unsafe]" in host(NEW, *args, reject=b"usage:")
    host(NEW, "analyze.shen", "--unknown", target, src, reject=b"usage:")


if __name__ == "__main__":
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    with TemporaryDirectory() as tmp:
        borrowing.run()
        buffer_input.run()
        sequences.run()
        scratch.run()
        bulk.run()
        constants.run()
        modules.run()
        macros.run()
        x86.run()
        handles.run()
        contexts.run()
        control.run()
        storage.run()
        records.run()
        region.run()
        traps.run()
        numeric.run()
        type_cases.run()
        refine.run()
        lowering.run()
        private_forms(Path(tmp))
        independent(Path(tmp))
        library_pruning(Path(tmp))
        lines(Path(tmp))
        for target in TARGETS:
            shared_sources(Path(tmp), target)
            flow.loops(Path(tmp), target)
            # The ellipsis in partial record patterns must stay unqualified.
            build(Path(tmp), target, Path("tests/shen0/values.shen0"))
            examples(Path(tmp), target)
            rotations(Path(tmp), target)
            tagged_arguments(Path(tmp), target)
            bounds(Path(tmp), target)
            permissions(Path(tmp), target)
            errors(Path(tmp), target)
            print(target, "compiled and executed" if target == NATIVE else "compiled")
