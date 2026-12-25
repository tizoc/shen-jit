"""Compare the hosted packer with the C encoder and its checked decoder.

Run make build/legacy/pack-runtime bootstrap first, then python3 -B tests/shen0/runtime/pack.py.
"""
import os
from pathlib import Path
from random import Random
import subprocess
from tempfile import TemporaryDirectory


def examples():
    # Binary data, ties across repeated blocks, and runs beyond the chain limit.
    rng = Random(73)
    base = bytes(rng.randrange(256) for _ in range(65536))
    yield 0, base, base[:8]
    yield 0, base, base[1:-1]
    yield 0, base, base[-256:] + base[:128] + base[16384:17184] + b"\0\r\n\xff"
    yield 0, b"x" * 4096, b"x" * 2048
    yield 0, base * 2, base
    # Segment padding can leave different binaries with the same file size.
    yield 0, base, base
    yield 0, base, base[:-4] + b"tail"
    for n in (127, 128, 16383, 16384):
        yield 0, base, bytes(n) + base[:255] + bytes(n)
    # Invalid input and no useful delta must leave an existing output alone.
    yield 1, b"", b""
    yield 1, base, b""
    yield 1, base, base + b"x"
    yield 1, base, base[:7]
    yield 1, base, bytes(256)


def check(directory):
    suffix = ".exe" if os.name == "nt" else ""
    oracle = Path("build/legacy/pack-runtime" + suffix)
    host = Path("build/shen0-jit" + suffix)
    base, runner, expected, output = (directory / name for name in ("base", "runner", "C", "delta"))
    env = dict(os.environ, PATH="", SHEN_JIT_MAX_HEAP="1G")
    env.pop("SHEN_JIT_IMAGE", None)
    for number, (status, builder, small) in enumerate(examples(), 1):
        base.write_bytes(builder)
        runner.write_bytes(small)
        output.write_bytes(b"previous")
        c = subprocess.run([oracle, base, runner, expected], capture_output=True, timeout=30)
        shen = subprocess.run([host, "script", "tools/pack-runtime.shen", base, runner, output],
                              env=env, capture_output=True, timeout=30)
        assert shen.returncode == c.returncode == status, (number, c, shen)
        assert output.read_bytes() == (expected.read_bytes() if not c.returncode else b"previous"), number
    print(number, "packed delta cases matched")


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        check(Path(directory))
