"""Regression checks for runtime services, stage reader and closed native flow."""
import os
from pathlib import Path
import re
import runpy
import shutil
import subprocess
from tempfile import TemporaryDirectory

build = runpy.run_path("tests/shen0/runtime/fixture.py")
env = dict(os.environ, SHEN_JIT_MAX_HEAP="1G")
guest = Path("build/shen0-native").resolve()
host = Path("build/legacy/c-shen-jit").resolve()


def run(*args, **opts):
    return subprocess.run(args, capture_output=True, timeout=60, env=env, **opts)


def evaluate(exe, *forms, module="memory"):
    result = run(exe, "eval", "-m", module, *(item for form in forms for item in ("-e", form)))
    assert result.returncode == 0, result.stderr
    return result.stdout.splitlines()[-1]


decimal = [
    '(define decimal-test 0 _ _ _ -> true N S K X -> (and (= X (shen-jit.decimal S K)) (decimal-test (- N 1) S K X)))',
    '(define decimal-worker [R S K X] -> (channel.send R (decimal-test 1000 S K X)))',
    '(let R (channel.new 4) S (channel.sender R) '
    + ''.join(f'_ (isolate.spawn decimal-worker [S "{n}.25" 2 {100*n+25}]) ' for n in range(1, 5))
    + '[ (channel.receive R) (channel.receive R) (channel.receive R) (channel.receive R) '
    + '(shen-jit.decimal "' + '0'*8192 + '1.25e3" -1)])',
]
words = r'''(let B (memory.alloc 8)
                 _ (shen-jit.u32! B 0 123) _ (shen-jit.u32! B 4 0)
                 W (shen-jit.word-op wget B 0)
                 S (shen-jit.word-op wget "c#123;c#0;c#0;c#0;c#0;c#0;c#0;c#0;" 0)
                 _ (memory.free B)
              [(shen-jit.word-op wfixnum W 0) (shen-jit.word-op wfixnum S 0)])'''
for exe in (host, guest):
    assert evaluate(exe, *decimal) == b"[true true true true 125.0]"
    assert evaluate(exe, words) == b"[123 123]"
    assert run(exe, "eval", "-e", "(read-byte (stinput))", preexec_fn=lambda: os.close(0)).stdout.strip() == b"-1"

# Errors name the value at fault, as C does.
rejected = ["(3 4)", "(shen-jit.apply 3 [1])", "(shen-jit.apply (/. X X) 5)", "(intern 3)", "(open 3 in)",
            '(open "a" sideways)', "(read-file 3)", "(close 3)", "(read-byte 3)", "(write-byte 300 (stoutput))",
            "(write-byte 3 4)", "(shen-jit.exit 999)"]
texts = [run(exe, "eval", *(word for form in rejected
                            for word in ("-e", f"(trap-error {form} (/. E (error-to-string E)))"))).stdout
         for exe in (host, guest)]
assert texts[0] == texts[1] and len(texts[0].splitlines()) == len(rejected), texts

with TemporaryDirectory() as temp:
    folder = Path(temp)
    reports = []
    for exe in (host, guest):
        r = subprocess.run([exe, "eval", "-q", "-e", "(put 0 zero-prop [a b c d])",
                            "-e", "(define raw -> (get 0 zero-prop))",
                            "-e", f'(shen-jit.save-closed "{folder}/raw" raw [[] []])'],
                           env=dict(env, SHEN_JIT_STATS="1", SHEN_JIT_CLOSED_REPORT="all"),
                           capture_output=True, timeout=60)
        assert r.returncode == 0 and r.stderr.count(b" collections, ") == 1, r
        reports.append((re.search(rb"(\d+) global slots", r.stderr)[1],
                        re.search(rb"(\d+)  property table", r.stderr)[1]))
    assert reports[0] == reports[1] and int(reports[0][1]) > 0, reports

    stage = folder / "stage"
    shutil.copytree("build/stage0", stage)
    path = stage / "toplevel.sbc"
    path.write_bytes(path.read_bytes().replace(b"()", b"[]", 1))
    r = run(guest, "--stage1", stage, folder / "brackets.img")
    assert r.returncode == 0, r.stderr

    # The second as-written name must win over an adjacent first name.
    # A subsequent failed open must not resolve the previous symbol globally.
    binary = folder / "test"
    shutil.copy2(guest, binary)
    (folder / "lib").symlink_to(Path("lib").resolve())
    for n in (1, 2):
        subprocess.run(["cc", "-shared", "-fPIC", "-x", "c", "-", "-o", folder / f"pick{n}.so"],
                       input=f"int selected(void) {{return {n};}}".encode(), check=True)
    assert evaluate(binary, f'(shen-jit.library picks ["./pick1.so" "{folder}/pick2.so"])',
                    '(define-foreign chosen picks "selected" () --> int32)', '(chosen)', module="ffi") == b"2"
    assert evaluate(binary, f'(shen-jit.library picks ["{folder}/pick2.so"])',
                    '(define-foreign chosen picks "selected" () --> int32)', '(chosen)',
                    '(shen-jit.library unseen [])', '(define-foreign hidden unseen "selected" () --> int32)',
                    '(trap-error (hidden) (/. E local))', module="ffi") == b"local"
    assert evaluate(binary, '(shen-jit.library missing ["./never-present.so"])',
                    '(define-foreign missing-f missing "getpid" () --> int32)',
                    '(trap-error (missing-f) (/. E missing))', module="ffi") == b"missing"

    ffi = Path("build/ffi_test.so").resolve()
    assert evaluate(guest, f'(shen-jit.library nested ["{ffi}"])',
                    '(define-foreign-procedure again-c nested "call_in_c" 2)',
                    '(define nested-test 0 -> 0 N -> (tl (again-c (/. X (nested-test (- X 1))) N)))',
                    '(nested-test 160)', module="ffi") == b"0"

print("decimal isolates, wget, closed stdin, brackets, library search, nested calls and error text passed")

# Equal length, first and last words force a collision. Publish, collect
# and retry with a distinct input string before checking primitive errors.
collision = """
(define hit-test
  R -> (let A "abcdefgh11111111qrstuvwx"
            B "abcdefgh22222222qrstuvwx"
            X (intern A)
            _ (shen-jit.collect)
            Y (intern B)
            _ (map (function intern) ["abcdefgh33333333qrstuvwx" "abcdefgh44444444qrstuvwx"
                                      "abcdefgh55555555qrstuvwx" "abcdefgh66666666qrstuvwx"])
         (channel.send R
           [(= X (intern (cn "abcdefgh" "11111111qrstuvwx")))
            (= Y (intern B)) (= X Y) (= (intern "true") true)
            (= (intern "false") false) (= (intern "") (intern ""))
            (trap-error (intern 7) (/. E caught))])))
"""
for exe in (host, guest):
    check = run(exe, "eval", "-e", collision, "-e",
                "(let R (channel.new 1) _ (isolate.spawn hit-test (channel.sender R)) (channel.receive R))")
    assert check.returncode == 0 and check.stdout.splitlines()[-1] == b"[true true false true true true caught]", check
print("shared intern collision, collection and fallback passed")

# Race misses and resizes while creating enough globals to cross several
# commit boundaries. Every isolate must see its own value for the same key.
grow = [
    '(define many-names 0 _ -> true N V -> '
    '(let S (intern (cn "parallel-key-" (str N))) _ (set S V) '
    '(and (= (value S) V) (many-names (- N 1) V))))',
    '(define grow-index [R Id] -> (channel.send R (many-names 24000 Id)))',
    '(let R (channel.new 4) S (channel.sender R) '
    + ''.join(f'_ (isolate.spawn grow-index [S {i}]) ' for i in range(4))
    + '[(channel.receive R) (channel.receive R) (channel.receive R) (channel.receive R)])',
]
for exe in (host, guest):
    assert evaluate(exe, *grow) == b"[true true true true]"
print("concurrent symbol resize and global assignment passed")

# Exercise states which valid guest code cannot construct. The first
# fread returns short with no EOF. The second asserts EOF. The last
# slurp cannot commit another chunk, and must report allocation failure.
driver = r"""
(constant launch.image-heap-limit 65536)
(static probe (mode : i32 0))
(define probe.read {usize --> usize --> usize --> usize --> usize}
  _ _ _ F -> (do (vm.store F 0 (wrap+ (vm.load F 0) 1)) (usize.of 7)))
(define probe.eof {usize --> usize}
  F -> (if (= (vm.load F 0) 2) 1 0))
(define probe.no-error {usize --> usize}
  _ -> 0)
\\ One millisecond after 1.999999999 must carry into the next second.
(define probe.time {usize --> usize --> usize}
  _ P -> (do (vm.store P 0 1) (vm.store P 1 999999999) (usize.of 0)))
(define probe.wait {usize --> usize --> usize --> usize}
  _ _ P -> (if (and (= (vm.load P 0) 2) (= (vm.load P 1) 999999)) 0 1))
(define probe.deadline {usize --> usize --> usize --> usize}
  VM T F ->
    (let _ (vm.store T #io.stdio.realtime (ffi.callback (fn probe.time)))
         _ (vm.store VM #storage.state.threads T)
         _ (vm.store T #storage.pthread.timed (ffi.callback (fn probe.wait)))
         Result (threads.wait (storage.state.make VM) F (isolates.after (storage.state.make VM) 1))
      (do (vm.store VM #storage.state.threads 0) Result)))
(define probe.check {usize --> i32}
  VM ->
    (let T (storage.base (storage.state.make VM) #storage.space.io)
         F (heap.after T #io.stdio.input)
         _ (vm.store T #io.stdio.fread (ffi.callback (fn probe.read)))
         _ (vm.store T #io.stdio.feof (ffi.callback (fn probe.eof)))
         _ (vm.store T #io.stdio.ferror (ffi.callback (fn probe.no-error)))
         _ (vm.store F 0 0)
      (cases (= false (= (io.slurp (storage.state.make VM) F 0) 14)) 2
             (= false (= (io.slurp (storage.state.make VM) F 524288) (wrap- (usize.of 0) 2))) 3
             (and (= #outgoing.apple (usize.of 0))
                  (or (= false (= (vm.load T #io.stdio.rb) (hex "656272")))
                      (= false (= (vm.load T #io.stdio.wb) (hex "656277"))))) 4
             (= (vm.load VM #storage.state.c-limit) 0) 5
             (= false (= (probe.deadline VM T F) 0)) 6
             true 0)))
(define launch.storage-run {(handle storage.state) --> i32}
  VM ->
    (cases (= (probe.mode) 2) (i32.truncate-usize (api.misuse (storage.state.make 0) (bytes "null") (bytes "(storage.state.base VM)")))
           (= false (io.open VM)) 1
           (= (probe.mode) 3) (i32.truncate-usize (api.misuse VM (bytes "no") (bytes "frame")))
           true (probe.check (storage.state.base VM))))
"""
sig = "{i32 --> i32} N" if build["MAC"] else "{i32 --> usize --> i32} N _"
driver += f"(define main {sig} -> (do (probe.mode-> N) (storage.with 65536)))"
with TemporaryDirectory() as temp:
    exe = Path(temp) / "service"
    build["compile_guest"](exe, build["source"](driver), True)
    for args, expected in [((), 0), (("null",), 70), (("no", "frame"), 70)]:
        result = run(exe, *args)
        assert result.returncode == expected, result
        if expected:
            assert b"foreign function ?:" in result.stderr
print("short reads, OOM, stream modes, stack limit and fatal API diagnostics passed")
