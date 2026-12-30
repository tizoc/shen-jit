"""Check a cross-compiled PE and exercise UTF-8 argv on native Windows."""
import argparse
import os
from pathlib import Path
from struct import unpack_from
import subprocess
from tempfile import TemporaryDirectory


PROGRAM = """(windows args files)
(define echo {(slice u8) --> i32}
  S -> (linux.write-all 1 S))
(define main {i32 --> usize --> i32}
  2 4096 -> (io.with-arg (i32.of 1) (fn echo))
  N _ -> N)
"""


def check(image):
    # Equal 4 KiB file and section alignment lets every RVA index the file.
    def read(fmt, at):
        return unpack_from("<" + fmt, image, at)

    def name(at):
        return image[at:image.index(0, at)]

    pe, = read("I", 60)
    assert image[:2] == b"MZ" and image[pe:pe+4] == b"PE\0\0"
    assert read("HHI", pe + 4) == (0x8664, 3, 0)
    opt = pe + 24
    assert read("H", opt) == (0x20b,)
    assert read("II", opt + 32) == (4096, 4096)
    assert read("H", opt + 70)[0] & 0x140 == 0x140  # ASLR and NX
    assert read("I", opt + 16) == (4096,)
    # Worker stacks inherit the image's initial commitment, even when
    # _beginthreadex sets the reserve size. Leave room for a guard page.
    assert read("QQ", opt + 72) == (8 << 20, 64 << 10)
    for i, (label, flags) in enumerate([(b".text", 3), (b".idata", 2), (b".data", 6)]):
        at = opt + 240 + 40 * i
        assert name(at) == label and read("I", at + 36)[0] >> 29 == flags
        rva, size, offset = read("III", at + 12)
        assert rva % 4096 == 0 and size % 4096 == 0
        assert not size or (offset == rva and offset + size <= len(image))

    row, size = read("II", opt + 120)
    assert size == 3 * 20
    iat, length = read("II", opt + 208)
    seen = {}
    slot = iat
    while read("I", row)[0]:
        lookup, _, _, dll, address = read("IIIII", row)
        assert address == slot
        names = set()
        while read("Q", lookup)[0]:
            hint, = read("Q", lookup)
            assert read("Q", slot) == (hint,) and hint % 2 == 0
            names.add(name(hint + 2))
            slot += 8
            lookup += 8
        assert read("Q", slot) == (0,)
        seen[name(dll)] = names
        slot += 8
        row += 20
    assert slot == iat + length
    # Nothing else, since every start waits for what is loaded here.
    assert seen.keys() == {b"kernel32.dll", b"ucrtbase.dll"}
    assert b"WideCharToMultiByte" in seen[b"kernel32.dll"]
    assert {b"_write", b"_configure_wide_argv"} <= seen[b"ucrtbase.dll"]


def run(exe):
    check(exe.read_bytes())
    for arg in ("", "two words", 'a "quote"', "é水😀", "ends with \\", "*.*"):
        got = subprocess.check_output([exe, arg], timeout=10)
        assert got == arg.encode() + b"\0", (arg, got)
    print("Windows command-line decoding passed")


def build(tmp, exe):
    src = tmp / "argv.shen0"
    src.write_text(PROGRAM)
    cmd = [os.getenv("SHEN_JIT", "build/shen-jit"), "script", "tools/shen0/compile.shen",
           "windows-x86-64", src, exe]
    subprocess.run(cmd, check=True, timeout=30)
    expected = exe.read_bytes()
    check(expected)
    report = subprocess.check_output([*cmd[:3], "--report", *cmd[3:]], timeout=30)
    assert report.startswith(f"file {len(expected)} headers 4096 code ".encode())
    assert exe.read_bytes() == expected
    print("PE32+ sections, imports and deterministic compilation passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--emit", type=Path, help="save the fixture for native execution")
    mode.add_argument("--run", type=Path, help="execute a previously compiled fixture")
    args = parser.parse_args()
    with TemporaryDirectory() as directory:
        root = Path(directory)
        path = args.run or args.emit or root / "argv.exe"
        if not args.run:
            build(root, path)
        if args.run or os.name == "nt":
            run(path.resolve())
