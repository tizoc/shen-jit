"""Check bounded reads through the handle, an alias and the sealed view."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch

CHECK = """
(define check {(arena u8) --> i32}
  A ->
    (let H (buffer.new A)
         Alias H
         Other (buffer.new A)
      (if (and (= (buffer.read A 0 0 1) 114)
               (= (buffer.read A H 0 131073) 114)
               (= (arena.used A) 104)
               (= (buffer.read A Other -1 0) 111)
               (= (buffer.push A Other 42) 0)
               (= (buffer.read A Other 0 1) 114))
          (let Status (buffer.read A H 0 LIMIT)
               B (buffer.sealed A Alias)
            (if (= Status 0)
                (if (and (= (arena.length A H) (length B))
                         (= (buffer.read A Alias 0 0) 114)
                         (= (buffer.clear A Alias) -1)
                         (= (arena.get A Other 0) 42))
                    (SYSTEM.write-prefix B (i32.truncate-usize (length B)))
                    94)
                (if (and (= (length B) 0) (= (arena.length A H) 0)
                         (= (arena.get A Alias 0) -1)
                         (= (buffer.push A Alias 42) 0)
                         (= (arena.get A H 0) 42))
                    Status 95)))
          96)))
"""


def run():
    system = NATIVE.split("-")[0]
    mac = system == "macos"
    args = ("compile.shen", "--smt", NATIVE)
    signature = "{i32 --> i32} N" if mac else "{i32 --> usize --> i32} N _"
    main = f"(define main {signature} -> (arena.with (usize.of 131192) (fn check)))"
    data = bytes(range(256)) * 257
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, dest = root / "check.shen", root / "image"
        for limit in (0, 65537):
            body = CHECK.replace("SYSTEM", system).replace("LIMIT", str(limit))
            src.write_text(f"({system} buffer-in stream)\n{body}\n{main}")
            host(NEW, *args, src, dest)
            exe = launch(root, f"read-{limit}", dest.read_bytes())
            for n in sorted({0, max(0, limit - 1), limit, limit + 1}):
                result = subprocess.run([exe], input=data[:n], capture_output=True, timeout=10)
                want = (0, data[:n]) if n <= limit else (101, b"")
                assert (result.returncode, result.stdout) == want and not result.stderr, (n, result)

            if limit:
                partial_error(exe)


def partial_error(exe):
    # Keep the writer open. After a short read the next read gets EAGAIN.
    reader, writer = os.pipe()
    try:
        os.set_blocking(reader, False)
        os.write(writer, b"prefix")
        result = subprocess.run([exe], stdin=reader, capture_output=True, timeout=10)
        assert (result.returncode, result.stdout, result.stderr) == (111, b"", b""), result
    finally:
        os.close(reader)
        os.close(writer)
