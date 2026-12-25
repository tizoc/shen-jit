"""Image size, relocation, live publication, prefix and launcher regressions."""
import os
from pathlib import Path
import runpy
import shutil
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory


def run(exe, *args, input=None, status=0):
    env = dict(os.environ, SHEN_JIT_MAX_HEAP="1G", SHEN_JIT_SEAL="0")
    result = subprocess.run([exe, *args], input=input, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=60, env=env)
    assert result.returncode == status, (args, result.returncode, result.stdout[-600:])
    return result.stdout


def executable(path, data):
    path.write_bytes(data)
    path.chmod(0o755)
    return path


def number(n):
    return bytes([n]) if n < 128 else bytes([128 | (n & 127)]) + number(n >> 7)


def release(base, runner):
    # Literal edges and one nonzero displacement, as in delta.h.
    delta = b"\x01" + runner[:1] + number(len(runner) - 2) + b"\x00\x01" + runner[-1:] + b"\x00"
    checksum = 2166136261
    for b in runner:
        checksum = ((checksum ^ b) * 16777619) & 0xffffffff
    return base + delta + struct.pack("<4I8s", len(base), len(delta), len(runner), checksum, b"SJRT-END")


def native(exe):
    data = exe.read_bytes()
    assert data[-8:] == b"SJHI-END"
    return data[:-struct.unpack_from("<Q", data, -16)[0]]


def failures(root, exe):
    # A launcher names the file it cannot load and never tries another,
    # even one where a development tree keeps its image.
    (root/"build").mkdir()
    shutil.copy2("build/legacy/c-shen-jit.img", root/"build/shen-jit.img")
    data = exe.read_bytes()
    executable(root/"none", native(exe))
    executable(root/"short", data[:len(data) - 4096])
    executable(root/"damaged", data[:-12] + b"\xff" * 4 + data[-8:])
    executable(root/"whole", data)
    env = dict(os.environ, SHEN_JIT_MAX_HEAP="1G")
    env.pop("SHEN_JIT_IMAGE", None)
    missing = dict(env, SHEN_JIT_IMAGE="absent")
    for name, options, settings, named in [
            ("none", [], env, "./none"), ("short", [], env, "./short"), ("damaged", [], env, "./damaged"),
            ("whole", [], missing, "absent"), ("whole", ["--image", "absent"], env, "absent"),
            ("none", ["--image", "short"], env, "short")]:
        result = subprocess.run(["./" + name, *options, "eval", "-e", "1"], cwd=root, env=settings,
                                capture_output=True, timeout=30)
        expected = f"shen-jit: cannot load an image from {named}\n".encode()
        assert (result.returncode, result.stdout, result.stderr) == (1, b"", expected), (name, options, result)


def prefix(root, exe, image, equal_size):
    runner = native(exe)
    # Keep the two files distinct even when page padding equalizes their sizes.
    base = runner + b"builder"
    if equal_size:
        runner += b"buildeR"
    packed = release(base, runner)
    trailer = image.read_bytes()
    source = executable(root/"stacked", packed + trailer * 2)
    for primitive, args, expected in [
            ("save-executable", "[]", packed),
            ("save-executable", "start", base),
            ("save-closed", "start [[] []]", runner)]:
        out = root/"saved"
        run(source, "eval", "-e", "(define start -> 42)", "-e", f'(shen-jit.{primitive} "{out}" {args})')
        data = out.read_bytes()
        assert data[:-struct.unpack_from("<Q", data, -16)[0]] == expected
    broken = executable(root/"broken", packed[:-9] + bytes([packed[-9] ^ 1]) + packed[-8:] + trailer)
    result = run(broken, "eval", "-e", "(define start -> 42)", "-e",
                 f'(trap-error (shen-jit.save-closed "{out}" start [[] []]) (/. E caught))')
    assert result.endswith(b"caught\n")


def launcher(root, exe):
    out = root/"app"
    define = '(define start -> (output "~A~%" (shen-jit.sealed? missing.test.name)))'
    for keep in ("[]", "[[]]", "[[] | bad]"):
        result = run(exe, "eval", "-e", define, "-e",
                     f'(trap-error (shen-jit.save-closed "{out}" start {keep}) (/. E (error-to-string E)))')
        assert b"save-closed: it takes an entry point" in result and not out.exists()
    run(exe, "eval", "-e", define, "-e", f'(shen-jit.save-executable "{out}" start)')
    assert run(out, "--seal") == b"false\n"
    result = run(exe, "eval", "-e",
                 '(define bad -> (do (pr "first" (stoutput)) (simple-error (cn "last" (n->string 10)))))',
                 "-e", "(bad)", status=1)
    assert result.endswith(b"firstshen-jit: uncaught error: last\n  in bad\n"), result


def concurrent(root, exe):
    # Handshake before returning from the launcher. Keep publishing while --save runs.
    snapshot = root/"live.img"
    for _ in range(3):
        run(exe, "--save", snapshot, "eval", "-q",
            "-e", '(define publish N -> (do (isolate.share [(intern (cn "bg" (str N))) N]) (publish (+ N 1))))',
            "-e", "(define begin S -> (do (channel.send S ready) (publish 1)))",
            "-e", "(let R (channel.new 1) _ (isolate.spawn begin (channel.sender R)) (channel.receive R))")
        assert run(exe, "--image", snapshot, "eval", "-e", "(+ 1 2)") == b"3\n"


def large(root, exe):
    snapshot = root/"large.img"
    run(exe, "--save", snapshot, "eval", "-q", "-e", "(set sample-large (shen-jit.bytes 18874368))")
    args = ("eval", "-e", "(shen-jit.bytes-length (value sample-large))")
    assert run(exe, "--image", snapshot, *args) == b"18874368\n"
    assert run(exe, "--image", "/dev/stdin", *args, input=snapshot.read_bytes()) == b"18874368\n"


def boundaries(root):
    # Probe real offsets at the exact 1 GiB boundary without allocating a GiB.
    build = runpy.run_path("tests/shen0/runtime/fixture.py")
    signature = "i32" if build["MAC"] else "i32 --> usize"
    args = "_" if build["MAC"] else "_ _"
    driver = f"""(constant launch.image-heap-limit 4194304)
(define launch.storage-run {{(handle storage.state) --> i32}} _ -> 0)
(define main {{{signature} --> i32}}
  {args} -> (if (and (= (image.width 134217728 0) 4)
                     (= (image.width 0 134217729) 8)
                     (= (image.width 134217729 0) 8)
                     (= (save.pack (bit-or (shl (usize.of 1) 30) #value.tag.object)) #image.escape)
                     (= (save.pack (bit-or (shl (usize.of 1) 61) #value.tag.object))
                        (bit-or (shl (usize.of 2) 30) #value.tag.object))) 0 1))
"""
    probe = root/"probe"
    build["compile_guest"](probe, build["source"](driver), True)
    run(probe)


if __name__ == "__main__":
    exe = Path(sys.argv[1] if len(sys.argv) > 1 else "build/shen0-native").resolve()
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        for equal_size in (False, True):
            prefix(root, exe, Path("build/legacy/c-shen-jit.img"), equal_size)
        launcher(root, exe)
        failures(root, exe)
        concurrent(root, exe)
        large(root, exe)
        boundaries(root)
        print("image and launcher parity passed")
