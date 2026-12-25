"""Exercise isolated Shen/0 release builders and their embedded closed runner."""
import argparse
import os
from pathlib import Path
import runpy
import shutil
from struct import unpack_from
import subprocess
from tempfile import TemporaryDirectory

import static_linux


BUILD = Path("build").resolve()
RELEASE = BUILD / "shen0-release"
SUFFIX = ".exe" if os.name == "nt" else ""


def check_image(path, prefix, trailer):
    data = path.read_bytes()
    size, end = unpack_from("<Q8s", data, len(data) - 16)
    if end != trailer or len(data) != len(prefix) + size or not data.startswith(prefix + b"SJHI"):
        raise ValueError(f"unexpected executable prefix or image in {path.name}")


def reproduce(work, closed, delta, static):
    # Rebuild the runner and delta from the packaged host with no toolchain
    # on its search path. Only macOS signing runs outside this environment.
    build = runpy.run_path("src/runtime/build.py")
    host = RELEASE / ("shen-jit" + SUFFIX)
    env = dict(os.environ, PATH="", SHEN_JIT_PATH="lib", SHEN_JIT_MAX_HEAP="1G")
    env.pop("SHEN_JIT_IMAGE", None)
    runner = work / ("runner" + SUFFIX)
    command = build["command"](runner, identity=BUILD / "shen0-image.id", runner=True, static=static)
    subprocess.run([host, *command], env=env, check=True, timeout=360)
    build["executable"](runner)
    if runner.read_bytes() != closed:
        raise ValueError("release host produced a different runner")
    output = work / "runner.delta"
    subprocess.run([host, "script", "tools/pack-runtime.shen", BUILD / ("shen0-runtime" + SUFFIX),
                    runner, output], env=env, check=True, timeout=60)
    if output.read_bytes() != delta:
        raise ValueError("release host produced a different delta")
    stlib = work / ("shen-jit-stlib" + SUFFIX)
    env["SHEN_JIT_PATH"] = "unused-build-directory"
    subprocess.run([host, "script", "tools/stlib.shen", "build/stlib/stlib.kl", stlib],
                   env=env, check=True, timeout=90, stdout=subprocess.DEVNULL)
    if stlib.read_bytes() != (RELEASE / stlib.name).read_bytes():
        raise ValueError("standard library executable depends on build paths")


def check(work, static=False):
    env = dict(os.environ, SHEN_JIT_MAX_HEAP="1G")
    for name in ("SHEN_JIT_IMAGE", "SHEN_JIT_PATH", "SHEN_JIT_SEAL"):
        env.pop(name, None)

    def run(exe, *args, status=0):
        result = subprocess.run([exe, *args], cwd=work, env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=60)
        if result.returncode != status:
            raise ValueError((result, status))
        return result.stdout.strip()

    base = (BUILD / ("shen0-runtime" + SUFFIX)).read_bytes()
    runner = BUILD / ("shen0-runner" + SUFFIX)
    closed = runner.read_bytes()
    delta = (RELEASE / "runner.delta").read_bytes()
    full, records, size, checksum, magic = unpack_from("<4I8s", delta, len(delta) - 24)
    digest = 2166136261
    for byte in closed:
        digest = ((digest ^ byte) * 16777619) & 0xffffffff
    if (magic != b"SJRT-END" or full != len(base) or records + 24 != len(delta)
            or size != len(closed) or not 0 < records < size <= full or digest != checksum):
        raise ValueError("unexpected closed runner delta footer")

    with TemporaryDirectory() as directory:
        reproduce(Path(directory), closed, delta, static)

    # A runner with no program must never enter an ordinary launcher image.
    image = BUILD / "shen0-jit.img"
    run(runner, status=1)
    run(runner, "--image", image, "eval", "-e", "1", status=1)

    invalid = work / ("invalid" + SUFFIX)
    invalid.write_bytes(closed + image.read_bytes())
    invalid.chmod(0o755)
    run(invalid, "eval", "-e", "1", status=1)

    # Keep builders away from the loose delta, runner and sources. A saved
    # builder needs the entire delta, but a saved application needs none.
    prefix = base + delta
    plain = work / ("shen-jit" + SUFFIX)
    stlib = work / ("shen-jit-stlib" + SUFFIX)
    for exe in (plain, stlib):
        shutil.copy2(RELEASE / exe.name, exe)
        check_image(exe, prefix, b"SJHI-END")
    if plain.read_bytes() != prefix + image.read_bytes():
        raise ValueError("release contains a different launcher image")
    if run(stlib, "eval", "-e", "(arity take)") != "2":
        raise ValueError("missing standard library")

    saved = work / ("saved" + SUFFIX)
    run(plain, "eval", "-q", "-e", f'(shen-jit.save-executable "{saved.name}" [])')
    check_image(saved, prefix, b"SJHI-END")
    if static:
        static_linux.elf(BUILD / "shen0-runtime")
        static_linux.elf(runner)
        for exe in (BUILD / "shen0-jit", plain, stlib, saved):
            static_linux.launcher(exe)
    (work / "tiny.shen").write_text('(define tiny.main -> (output "ready~%"))')
    (work / "tiny.shenmod").write_text(
        '(shen.module (version 1) (name tiny) (main tiny.main) (sources tc- "tiny.shen"))')
    program = work / ("tiny" + SUFFIX)
    for exe in (plain, stlib, saved):
        for flags, expected in (((), base), (("--closed",), closed)):
            run(exe, "build", "tiny.shenmod", *flags)
            check_image(program, expected, b"SJHP-END")
            if static:
                static_linux.elf(program)
            if run(program) != "ready":
                raise ValueError((exe.name, flags, "incorrect application output"))
            program.unlink()
    print(f"release, stlib and saved builders passed, {full} runtime bytes, "
          f"{size} runner bytes, {len(delta)} delta bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--static", action="store_true", default=bool(os.environ.get("STATIC")))
    with TemporaryDirectory() as directory:
        check(Path(directory), parser.parse_args().static)
