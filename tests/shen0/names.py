"""Read the function names of each executable and library format back."""
from pathlib import Path
import struct
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, host, launch, run

EXAMPLES = NEW / "examples" / "lines"
SOURCE = """
(define grow {i32 --> i32 --> i32} 0 Acc -> Acc N Acc -> (grow (wrap- N 1) (wrap* Acc 3)))
(define main {i32 --> i32} Argc -> (wrap+ (grow Argc 1) (grow 2 Argc)))"""
# Writable data puts the code of a Linux executable on a page of its own.
STATE = """
(static state (count : i32 0))
(define bump {i32 --> i32}
  0 -> (state.count)
  N -> (do (state.count-> (wrap+ (state.count) 21)) (bump (wrap- N 1))))
(define main {i32 --> i32} Argc -> (bump (wrap+ Argc 1)))"""
LIBRARY = """({platform} arena)
(c-export "second" twice)
(c-export "first" entry)
(define grow {{usize --> usize --> usize}} 0 Acc -> Acc N Acc -> (grow (wrap- N 1) (* Acc 3)))
(define twice {{usize --> usize}} N -> (+ (grow N 1) (grow N 2)))
(define use {{(arena u8) --> i32}} A -> (if (> (arena.alloc A 64) 0) 42 1))
(define entry {{usize --> usize}}
  N -> (+ (twice N) (usize.from-u32 (u32.bits-i32 (arena.with (type 4096 usize) (fn use))))))"""
DYNAMIC = [".dynsym", ".dynstr", ".dynamic"]


def text(image, at):
    return image[at:image.index(b"\0", at)].decode()


def elf(image):
    """File offset, size and name of each function, from .symtab."""
    table, size, count, titles = *struct.unpack_from("<Q", image, 40), *struct.unpack_from("<3H", image, 58)
    if not table:
        return None
    assert size == 64 and table + size * count == len(image)
    rows = [struct.unpack_from("<2I4Q2I2Q", image, table + size * i) for i in range(count)]
    names = [text(image, rows[titles][4] + r[0]) for r in rows]
    dynamic = DYNAMIC if ".dynsym" in names else []
    if names == ["", ".text", *dynamic, ".shstrtab"]:
        return None
    assert names == ["", ".text", *dynamic, ".shstrtab", ".symtab", ".strtab"]
    code, symbols, strings = rows[1], *rows[-2:]
    # The entry point is the start of the code. A library has none.
    entry = struct.unpack_from("<Q", image, 24)[0]
    assert entry in (0, code[3]), (hex(entry), hex(code[3]))
    # No loaded segment reaches the names, and the executable one holds the code.
    first, entries = struct.unpack_from("<Q", image, 32)[0], struct.unpack_from("<H", image, 56)[0]
    for i in range(entries):
        kind, flags, offset, _, _, length = struct.unpack_from("<2I4Q", image, first + 56 * i)
        assert kind != 1 or offset + length <= symbols[4]
        if kind == 1 and flags & 1:
            assert offset <= code[4] and code[4] + code[5] <= offset + length
    assert code[3] == code[4] and symbols[6:8] == (count - 1, symbols[5] // 24)
    found = []
    for i in range(1, symbols[5] // 24):
        name, info, _, section, at, length = struct.unpack_from("<I2BH2Q", image, symbols[4] + 24 * i)
        assert (info, section) == (2, 1)
        found.append((at, length, text(image, strings[4] + name)))
    assert sum(row[1] for row in found) == code[5] and found[0][0] == code[4]
    return found


def macho(image):
    at, commands = 32, {}
    for _ in range(struct.unpack_from("<I", image, 16)[0]):
        kind, size = struct.unpack_from("<2I", image, at)
        commands[kind if kind != 25 else text(image, at + 8)] = at
        at += size
    symbols, count, strings, room = struct.unpack_from("<4I", image, commands[2] + 8)
    parts = struct.unpack_from("<6I", image, commands[11] + 8)
    mapped, start, size = struct.unpack_from("<3Q", image, commands["__LINKEDIT"] + 32)
    assert start + size == strings + room == len(image) and size <= mapped and mapped % 16384 == 0
    assert symbols + 16 * count == strings
    # An executable defines _main, and a library its exports.
    library = struct.unpack_from("<I", image, 12)[0] == 6
    defined = parts[1] + parts[3]
    assert parts[0] == 0 and parts[2] == parts[1] and parts[4] == defined and sum(parts[1::2]) == count
    found = []
    for i in range(defined):
        name, kind, section, _, value = struct.unpack_from("<I2BHQ", image, symbols + 16 * i)
        assert (kind, section) == (14 + (i >= parts[1]), 1)
        spelled = text(image, strings + name)
        assert spelled[0] == "_"
        found.append((value - (0 if library else 1 << 32), None, spelled[1:]))
    assert library or [row[2] for row in found[parts[1]:]] == ["main"]
    for i in range(defined, count):
        name, kind = struct.unpack_from("<IB", image, symbols + 16 * i)
        assert kind == 1 and text(image, strings + name).startswith("_")
    return found if parts[1] else None


def pe(image):
    symbols, count = struct.unpack_from("<2I", image, 140)
    if not symbols:
        return None
    strings = symbols + 18 * count
    assert strings + struct.unpack_from("<I", image, strings)[0] == len(image)
    found = []
    for i in range(count):
        zero, name, at, section, kind, storage, extra = struct.unpack_from("<3I2H2B", image, symbols + 18 * i)
        assert (zero, section, kind, storage, extra) == (0, 1, 32, 3, 0)
        found.append((4096 + at, None, text(image, strings + name)))
    return found


READERS = {"linux": elf, "macos": macho, "windows": pe}


def check(root, target, source, *flags):
    dest = root / "image"
    system = target.split("-")[0]
    report = host(NEW, "compile.shen", "--report", *flags, target, source, dest).decode().splitlines()
    image, first = dest.read_bytes(), report[0].split()
    header, extra = int(first[3]), int(first[-1])
    host(NEW, "compile.shen", "--strip", *flags, target, source, dest)
    bare = dest.read_bytes()
    assert first[-2] == "names" and int(first[1]) == len(image) == len(bare) + extra and extra
    # On Linux the code can start on a page after the headers.
    start = struct.unpack_from("<Q", bare, 24)[0] if system == "linux" else header
    end = start + int(first[5]) + int(first[7])
    assert image[start:end] == bare[start:end]
    assert READERS[system](bare) is None
    if system == "macos":
        assert host(NEW, "macos.shen", *flags, source, dest) == b""
        assert dest.read_bytes() == image
    found = READERS[system](image)
    names = {at: (length, name) for at, length, name in found}
    # Every body in the report has its name at its address.
    bodies = 0
    for line in report:
        if not line.startswith("body "):
            continue
        _, at, length, _, _, name = line.split(" ", 5)
        got = names[start + int(at)]
        bodies += 1
        if not name.startswith("["):
            assert got[1] in (name, name + ".c-entry"), (got, line)
        assert got[0] in (None, int(length)), (got, line)
    assert bodies == len(names) == len(found) > 1, (bodies, found)
    return [name for _, _, name in found], image, bare


def check_library(root, target, source):
    """Names add to a library's file and leave what is loaded alone."""
    system = target.split("-")[0]
    dest = root / "library"
    images = []
    for flags in ([], ["--strip"]):
        host(NEW, "shared.shen", *flags, target, source, dest)
        images.append(dest.read_bytes())
    image, bare = images
    assert READERS[system](bare) is None and len(image) > len(bare)
    found = sorted(READERS[system](image))
    names = [row[2] for row in found]
    assert names[:2] == ["first", "second"] and len(set(names)) == len(names), names
    assert {"grow", "twice", "entry"} < set(names), names
    assert any(name.startswith("(arena.with ") for name in names), names
    # The code starts at the first export. Every function has the same code in both.
    start, end = found[0][0], found[-1][0]
    assert image[start:end] == bare[start:end]
    assert names[2:] == [n for n in names if n not in ("first", "second")]


def main():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "names.shen0"
        for target in (*TARGETS, "windows-x86-64"):
            source.write_text(SOURCE)
            names, *images = check(root, target, source)
            assert "grow" in names and "main" in names
            if target == NATIVE:
                for i, image in enumerate(images):
                    run(launch(root, f"names-{i}", image), 12)
            source.write_text(STATE)
            names, *images = check(root, target, source)
            assert "bump" in names, names
            if target == NATIVE:
                for i, image in enumerate(images):
                    run(launch(root, f"state-{i}", image), 42)
            system = target.split("-")[0]
            if system == "linux":
                # An import adds the dynamic section, writable data and glibc.
                source.write_text("(linux ffi)\n(define main {i32 --> usize --> i32} _ _ ->\n"
                                  '  (if (= (ffi.open (bytes "libc.so.6c#0;")) 0) 1 42))')
                names, *images = check(root, target, source, "--unsafe")
                assert "sys.path?" in names, names
                if target == NATIVE:
                    for i, image in enumerate(images):
                        run(launch(root, f"import-{i}", image), 42)
            elif system == "macos":
                # Saving argv takes startup code, which _main names. The body keeps its own name.
                source.write_text("(macos args)\n(define one {(slice u8) --> i32}\n"
                                  "  B -> (if (< 0 (length B)) (i32.from-u8 (at B 0)) 0))\n"
                                  "(define main {i32 --> i32} _ -> (io.with-arg (type 0 i32) (fn one)))")
                names, *images = check(root, target, source)
                assert names.count("main") == 2, names
                if target == NATIVE:
                    for i, image in enumerate(images):
                        run(launch(root, f"argv-{i}", image), 47)
            names, *_ = check(root, target, EXAMPLES / f"lines-{system}.program", "--program")
            assert any(name.startswith("lines.") for name in names), names
            source.write_text(LIBRARY.format(platform=system))
            check_library(root, target, source)
    print("function names passed")


if __name__ == "__main__":
    main()
