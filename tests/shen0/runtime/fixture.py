"""Selected test inputs for probes that replace private runtime functions."""
import os
from pathlib import Path
import re
import runpy
from struct import unpack_from
import subprocess
from tempfile import TemporaryDirectory

HERE = Path("src/runtime")
build = runpy.run_path(str(HERE / "build.py"))
MAC, SYSTEM, TARGET, executable = (build[k] for k in ("MAC", "SYSTEM", "TARGET", "executable"))
WIN = build["WINDOWS"]
manifest = (HERE / "launcher.shen0").read_text()
syntax = manifest[manifest.index("(host-macros"):manifest.index("(files ")]
BASE = ("value", "inventory", "storage", "symbols", "heap", "entries", "windows", "image", "xxhash")


NAMED = "(?:value|fixed|slots|table|work|raw)"


def erase(text):
    """The names for tools/check-values.shen are words to the compiler, as in tools/shen0/runtime.shen."""
    def signature(m):
        return m[1] + re.sub(rf"(?<=[{{\s]){NAMED}(?=[}}\s])", "usize", m[2])

    def fields(m):
        return re.sub(rf"\((\S+) : {NAMED}\)", r"\1" if m[1] == "layout" else r"(\1 : usize)", m[0])

    text = re.sub(r"^(\(define \S+ )(\{[^}]*\})", signature, text, flags=re.M)
    return re.sub(r"^\((layout|record) .*?(?=^\(|^\\|\Z)", fields, text, flags=re.M | re.S)


def sections(static=False):
    """Index namespace headers independently of the files that contain them."""
    files = manifest.replace("jit/CPU", "jit/" + TARGET.split("-", 1)[1])
    platform = "platform/" + SYSTEM
    if not WIN:
        platform += '" "platform/posix'
    if static:
        platform += '" "platform/static" "platform/static-threads" "platform/static-io'
    files = files.replace("platform/OS", platform)
    for group in re.findall(r"\(files ([^)]*)\)", files):
        for name in re.findall(r'"([^"]+)"', group):
            text = erase((HERE / (name + ".shen0")).read_text())
            for section in re.split(r"(?=^\(namespace )", text, flags=re.M):
                if section.strip():
                    yield section.split("\n\n", 1)


def identity(host=Path("build/shen-jit")):
    # Take the expected build ID from the host executable,
    # independently of the file the launcher will receive.
    exe = host.read_bytes()
    start = len(exe) - unpack_from("<Q", exe, len(exe) - 16)[0]
    assert exe[start:start+4] == b"SJHI"
    words = unpack_from("<4Q", exe, start + 8)
    build = "\n".join(f"  {i} -> (usize.of-halves {n >> 32} {n & 0xffffffff})"
                      for i, n in enumerate(words))
    return f"(define image.build {{usize --> usize}}\n{build}\n  _ -> 0)\n"


def modules(names, static=False):
    # Probes select a subset of the launcher and inspect private state.
    # Keep resolution in the compiler, exposing the selected declarations
    # to the flat probe only in this test input.
    units = [(h, b) for h, b in sections(static) if h.split()[1] in names]
    available = {header.split()[1].rstrip(")") for header, _ in units}
    result = [syntax.replace("(if-static dynamic)", "(if-static builder)") if static else syntax]
    for header, body in units:
        owner = header.split()[1].rstrip(")")
        imports = re.search(r"\(import ((?:[^()]|\([^()]*\))*)\)", header)
        items = re.findall(r"\([^()]*\)|[^()\s]+", imports[1]) if imports else []
        used = [item for item in items if item.lstrip("(").split()[0] in available]
        exports = re.findall(r"^\((?:define(?:-table|-emitter)?|constant|enum|record|layout|subview) (\S+)", body, re.M)
        if owner == "inventory":
            exports.extend(("op", "prim"))
        result.append(f"(namespace {owner} (import {' '.join(sorted(used))}) "
                      f"(export {' '.join(exports)})\n{body}\n)\n")
    return "".join(result)


def stage_source():
    header = (HERE.parent / "lowerer/stage0.h").read_text()
    names = re.findall(r'"([a-z0-9-]+)"', header.split("stage0_files[] = {", 1)[1].split("};", 1)[0])
    sealed = int(re.search(r"SEALED_FILES = (\d+)", header)[1])
    assert 0 < sealed < len(names)
    files = "\n         ".join(f'(stage.file VM (bytes "/{name}.sbc") {str(i < sealed).lower()})'
                              for i, name in enumerate(names))
    version = Path("VERSION").read_text().strip()
    assert re.fullmatch(r"[0-9A-Za-z.-]+", version)
    os_name = "Windows" if WIN else "macOS" if MAC else "Linux"
    return f"""
(define stage.version {{usize --> usize}} VM -> (objects.string VM (bytes "{version}")))
(define stage.os {{usize --> usize}} VM -> (objects.string VM (bytes "{os_name}")))
(define stage.files {{usize --> boolean}}
  VM -> (and {files}))
"""


def source(driver=None):
    libc = "/usr/lib/libSystem.B.dylib" if MAC else "libc.so.6"
    errno = "__error" if MAC else "__errno_location"
    dl = libc if MAC else "libdl.so.2"
    if WIN:
        libc, dl, errno = "ucrtbase.dll", "kernel32.dll", "_errno"
    signature = "{i32 --> i32} N" if MAC else "{i32 --> usize --> i32} N _"
    names = {h.split()[1] for h, _ in sections()} - {"launch", "settings", "stage"}
    if driver is None:
        driver = f"(define main {signature} -> (launch.run-main N))\n" + stage_source()
        names.update(("launch", "settings", "stage"))
    return f"""({SYSTEM} {"jit" if SYSTEM == "linux" else ""} args files file-in file-out file-table layout buffer-in file-exact stream branches words decimal region ffi vm-memory)
(define io.libc {{usize --> usize}} _ -> (ffi.open (bytes "{libc}c#0;")))
(constant outgoing.apple {int(MAC)})
(constant outgoing.sysv {int(TARGET.endswith("x86-64"))})
(constant outgoing.windows {int(WIN)})
(define foreign.wide {{usize --> usize --> usize --> usize}} H P N -> {"(win.wide H P N)" if WIN else "H"})
(define foreign.dl {{usize --> usize}} _ -> (ffi.open (bytes "{dl}c#0;")))
(define foreign.error-slot {{usize --> usize}} H -> (ffi.symbol H (bytes "{errno}c#0;")))

""" + identity() + modules(names) + "\n" + driver


def compile_guest(output, source_text, checked):
    with TemporaryDirectory() as directory:
        src = Path(directory) / "runtime.shen"
        src.write_text(source_text)
        flags = ["--smt"] if checked else []
        subprocess.run(["build/shen-jit", "script", "tools/shen0/compile.shen", "--unsafe",
                        *flags, TARGET, src, output], check=True, timeout=90,
                       env=dict(os.environ, SHEN_JIT_MAX_HEAP="1G"))
    executable(output)
