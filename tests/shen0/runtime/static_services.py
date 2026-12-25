"""Exercise private Linux service contracts directly in a standalone guest."""
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory

fixture = runpy.run_path("tests/shen0/runtime/fixture.py")
modules = ("value", "storage", "entries", "raw", "native", "streams", "threading")
probe = f"""(linux args raw-linux raw-workers signals buffer-in stream branches region ffi layout vm-memory)
(constant outgoing.sysv {int(fixture["TARGET"] == "linux-x86-64")})
""" + fixture["modules"](modules, static=True) + """
(define launch.storage-run {(handle storage.state) --> i32} _ -> 0)
(define main {i32 --> usize --> i32}
  _ _ ->
    (let B (stack-bytes 160)
         P (vm.address (read-only B))
      (do (vm.store P 0 0)
          (vm.store P 1 100)
          (cases (> (entries.binding (bytes "")) 0) 1
                 (> (entries.binding (bytes "malloc")) 0) 2
                 (= (entries.binding (bytes "mallocc#0;")) 0) 3
                 (> (native.calloc 1 4) 0) 4
                 (> (native.calloc (shl (usize.of 1) 61) 8) 0) 5
                 (> (native.select 0 0 0 0 P) 0) 6
                 (not (= (vm.load P 1) 100)) 7
                 (> (native.sigaction 2 0 P) 0) 8
                 true 0))))
"""
with TemporaryDirectory() as directory:
    exe = Path(directory) / "services"
    fixture["compile_guest"](exe, probe, True)
    subprocess.run([exe], check=True, timeout=5)
    print("static Linux bindings, calloc, select and sigaction passed")
