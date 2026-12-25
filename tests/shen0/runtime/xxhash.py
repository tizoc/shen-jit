"""Compare both standalone hash functions with the vendored implementations."""
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory


BUILD = runpy.run_path("tests/shen0/runtime/fixture.py")
DRIVER = """
(define hash3 {usize --> usize --> usize}
  P N -> (vm.with-input P N (fn xxhash.hash3)))

(define hash64 {usize --> usize --> usize}
  P N -> (vm.with-input P N (fn xxhash.hash64)))

(define test {usize --> i32}
  _ -> (let H (ffi.open (bytes "./oracle.soc#0;"))
         (if (= H 0) 2
             (let F (ffi.symbol H (bytes "verifyc#0;"))
                  R (if (= F 0) (usize.of 3)
                        (ffi.call F (ffi.callback (fn hash3)) (ffi.callback (fn hash64))
                                  (ffi.callback (fn xxhash.one-word)) 0 0 0))
               (do (ffi.close H) (i32.truncate-usize R))))))
"""


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        root = Path(directory)
        subprocess.run(["cc", "-O2", "-shared", "-fPIC", "legacy/tests/xxhash.c",
                        "-o", root / "oracle.so"], check=True, timeout=90)
        signature = "{i32 --> i32} _" if BUILD["MAC"] else "{i32 --> usize --> i32} _ _"
        modules = BUILD["modules"](["xxhash"])
        source = f"""({BUILD['SYSTEM']} branches words ffi vm-memory)
{modules}
{DRIVER}
(define main {signature} -> (test 0))
"""
        for checked in (False, True):
            exe = root / ("checked" if checked else "plain")
            BUILD["compile_guest"](exe, source, checked)
            subprocess.run([exe], cwd=root, check=True, timeout=30)
