"""Run fresh compiler processes and check unsigned executable images."""
import os
from pathlib import Path
import platform
import subprocess
from shutil import which

NEW = Path("tools/shen0")
TARGETS = ("linux-arm64", "linux-x86-64", "macos-arm64")
NATIVE = {
    ("Windows", "AMD64"): "windows-x86-64",
    ("Windows", "x86_64"): "windows-x86-64",
    ("Linux", "aarch64"): "linux-arm64",
    ("Linux", "x86_64"): "linux-x86-64",
    ("Darwin", "arm64"): "macos-arm64",
}[platform.system(), platform.machine()]


def host(directory, script, *args, reject=None, cwd=None):
    binary = os.environ.get("SHEN_JIT", "build/shen-jit")
    paths = [directory / script, *args]
    if os.name == "nt":
        # As typed at a Windows prompt. MSYS2's Python joins paths with slashes.
        paths = [str(p).replace("/", "\\") if isinstance(p, Path) else p for p in paths]
    cmd = [Path(which(binary) or binary).absolute(), "script", *paths]
    result = subprocess.run(cmd, cwd=cwd, capture_output=True, timeout=30,
                            env=dict(os.environ, SHEN_JIT_MAX_HEAP="1G"))
    if reject is not None:
        assert result.returncode and not result.stdout and reject in result.stderr, result
        # Internal Shen frame names can change. Keep the entire diagnostic.
        message = result.stderr.partition(b"\n  in ")[0]
        if reject == b"usage:":
            return message.replace(bytes(directory), b"compiler")
        return message
    assert result.returncode == 0 and not result.stderr, result
    return result.stdout


def build(root, target, source, *flags, reject=None):
    mac = target == "macos-arm64"
    dest = root / "output"
    dest.write_bytes(b"previous")
    report = host(NEW, "compile.shen", *flags, target, source, dest, reject=reject)
    image = dest.read_bytes()
    if reject:
        assert image == b"previous"
        return report
    assert image.startswith(b"\xcf\xfa\xed\xfe" if mac else b"\x7fELF")
    if "--report" in flags:
        assert b"budget " in report and b"main" in report
    else:
        assert not report
    return image


def launch(root, name, image):
    exe = root / (name + ".exe" if os.name == "nt" else name)
    exe.write_bytes(image)
    exe.chmod(0o700)
    if NATIVE == "macos-arm64":
        subprocess.run(["codesign", "--sign", "-", "--identifier", "shen0.test", exe],
                       check=True, timeout=10)
    return exe


def run(exe, status, *args):
    result = subprocess.run([exe, *args], cwd=exe.parent, capture_output=True, timeout=10)
    assert (result.returncode, result.stdout, result.stderr) == (status, b"", b""), result
