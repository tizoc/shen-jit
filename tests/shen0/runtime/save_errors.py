"""Force each allocation and global assignment to fail after creating the temporary executable."""
import os
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory

fixture = runpy.run_path("tests/shen0/runtime/fixture.py")
source = fixture["source"]()
image = Path("build/shen-jit.img").resolve()
with TemporaryDirectory() as directory:
    root = Path(directory)
    output = root / "program"
    output.write_bytes(b"original")
    string = '{} (objects.string (storage.state.base VM) (bytes "{}"))'
    for name, call, failure in (
            ("text", string.format("Text", "shen-jit.*entry*"), "Text (objects.oom VM)"),
            ("empty", string.format("Empty", ""), "Empty (objects.oom VM)"),
            ("home", '(global VM (bytes "*home-directory*") Empty)', "(do (objects.oom VM) false)"),
            ("entry", "(objects.set VM Name Entry)", "(do (objects.oom VM) false)")):
        # Exercise the allocator's real exception path without exhausting
        # the heap needed by the error handler and the following evaluation.
        assert source.count(call) == 1
        exe = root / name
        fixture["compile_guest"](exe, source.replace(call, failure), True)
        result = subprocess.run([
            exe, "--image", image, "eval",
            "-e", '(trap-error (shen-jit.save-executable "missing/app" []) (/. E (error-to-string E)))',
            "-e", '(trap-error (shen-jit.save-executable "program" []) (/. E (error-to-string E)))',
            "-e", "(+ 20 22)"], cwd=root, env=dict(os.environ, SHEN_JIT_MAX_HEAP="1G"),
            timeout=30, text=True, capture_output=True, check=True)
        assert result.stdout.splitlines() == ['save-executable: cannot write "missing/app"',
                                              "out of memory", "42"], result
        assert output.read_bytes() == b"original" and not list(root.glob("program.*"))
print("save path errors, entry failures and temporary file cleanup passed")
