"""Check hosted runtime declarations against independent image and stage fixtures."""
import os
from pathlib import Path
import re
from struct import unpack
import subprocess
from tempfile import TemporaryDirectory

with TemporaryDirectory() as tmp:
    identity = Path(tmp) / "image.id"
    identity.write_bytes(b"0123456789abcdef")
    words = unpack("<2Q", identity.read_bytes())

    header = Path("src/lowerer/stage0.h").read_text()
    names = re.findall(r'"([a-z0-9-]+)"', header.split("stage0_files[] = {")[1].split("};")[0])
    count = int(re.search(r"SEALED_FILES = (\d+)", header)[1])
    clauses = " ".join(f"{i} -> (usize.of-halves {n >> 32} {n & 0xffffffff})"
                       for i, n in enumerate(words))
    files = " ".join(f'(stage.file VM (bytes "/{name}.sbc") {str(i < count).lower()})'
                     for i, name in enumerate(names))
    checks = []
    for target in ("macos-arm64", "linux-arm64", "linux-x86-64", "windows-x86-64"):
        mac = target == "macos-arm64"
        signature = "{i32 --> i32} N" if mac else "{i32 --> usize --> i32} N _"
        expected = f"""(constant outgoing.apple {int(mac)})
(constant outgoing.sysv {int(target.endswith('x86-64'))})
(constant outgoing.windows {int(target == 'windows-x86-64')})
(define image.build {{usize --> usize}} {clauses} _ -> 0)
(define main {signature} -> (launch.run-main N))
(define stage.version {{usize --> value}} VM -> (objects.string VM (bytes "{Path('VERSION').read_text().strip()}")))
(define stage.os {{usize --> value}} VM -> (objects.string VM (bytes "{'macOS' if mac else 'Windows' if target.startswith('windows') else 'Linux'}")))
(define stage.files {{usize --> boolean}} VM -> (and {files}))"""
        path = Path(tmp) / target
        path.write_text(expected)
        checks += ["-e", f"""(let P (shen0.runtime-input.forms "platform" "{target}" "{identity}")
         More (mapcan (/. Part (shen0.runtime-input.forms Part "{target}" "{identity}")) ["entry" "stage"])
         Actual [(nth 2 P) (nth 3 P) (nth 4 P) (nth 8 P) | More]
    (if (= Actual (read-from-string-unprocessed (read-file-as-string "{path}"))) true
        (simple-error "metadata mismatch for {target}")))"""]
    subprocess.run(["build/shen-jit", "eval", "-l", "tools/shen0/compiler/runtime-input.shen", *checks],
                   check=True, timeout=30, env=dict(os.environ, SHEN_JIT_MAX_HEAP="1G"),
                   stdout=subprocess.DEVNULL)
    print("Explicit identity, calling conventions and sealed stage list matched on all target profiles")

    driver = ["build/shen-jit", "script", "tools/shen0/runtime.shen", "--unsafe", "--smt"]
    flags = ["--diagnose-traps", "--guard-pages", "--runner", "--static"]
    output = Path(tmp) / "runner"
    args = ["linux-x86-64", identity, output]
    env = dict(os.environ, SHEN_JIT_MAX_HEAP="1G", SHEN_JIT_PATH="lib")
    subprocess.run([*driver, *flags, *args], check=True, timeout=60, env=env)
    image = output.read_bytes()
    assert b"Shen/0 trap:" in image
    output.unlink()
    subprocess.run([*driver, *reversed(flags), *args], check=True, timeout=60, env=env)
    assert output.read_bytes() == image
    for flag in flags:
        result = subprocess.run([*driver, flag, flag, *args], capture_output=True, timeout=30, env=env)
        assert result.returncode and b"duplicate runtime option" in result.stderr, result

    for invalid in (b"", b"0" * 15, b"0" * 17, b"0" * 15 + b"g", b"ABCDEF0123456789"):
        identity.write_bytes(invalid)
        result = subprocess.run(["build/shen-jit", "eval", "-l", "tools/shen0/compiler/runtime-input.shen",
                                 "-e", f'(shen0.runtime-input.forms "platform" "linux-arm64" "{identity}")'],
                                capture_output=True, timeout=30)
        assert result.returncode == 1 and b"16 lowercase hex digits" in result.stderr, result

    if not Path("legacy/runtime/ops.h").exists():
        raise SystemExit(0)
    # Cross-check the production tables at the common bytecode boundary.
    driver = Path(tmp) / "inventory.shen"
    driver.write_text((Path("src/runtime") / "inventory.shen").read_text() + """
(output "~A~%~A~%~A~%" (shen0.inventory.expand [inventory-table widths])
        (shen0.inventory.expand [inventory-table opcodes])
        (shen0.inventory.expand [inventory-table primitives]))
(map (/. Row (output "~A:~A~%" (hd Row) (hd (tl Row)))) (shen0.inventory.ops))
""")
    fmt, ops, prim, *roles = subprocess.check_output(
        ["build/shen-jit", "script", driver], text=True, timeout=30).splitlines()
    rows = re.findall(r'X\(OP_(\w+),\s*"([^"]*)",\s*"(\w*)"', Path("legacy/runtime/ops.h").read_text())
    assert fmt == "".join("c" if op in ("CLOSURE", "PRIM") else str(len(r)) for op, _, r in rows)
    assert ops.split() == [name for _, name, _ in rows]
    assert roles == [op.lower().replace("_", "-") + ":" + r for op, _, r in rows]

ops = Path("legacy/runtime/ops.h").read_text()
prims = Path("legacy/runtime/prims.c").read_text()
names = {k: n + s for k, s, n in re.findall(r'\[((?:P|PRIM)_\w+)\]\s*=\s*\{"([^"]+)",\s*(\d)\}', prims)}
order = re.findall(r'\b(?:P|PRIM)_\w+', ops.split("enum Prim {")[1].split("P_COUNT")[0])
assert prim.split() == [names[k] for k in order]
