"""Compile every example for each of its targets and run the native ones."""
from pathlib import Path
import random
from shutil import copytree
import subprocess
from tempfile import TemporaryDirectory
import wave
import zlib

from support import NATIVE, NEW, host, launch

EXAMPLES = NEW / "examples"
TARGETS = {"linux": ("linux-arm64", "linux-x86-64"), "macos": ("macos-arm64",),
           "windows": ("windows-x86-64",)}
DATA = [b"", b"\n", b"123456789", b"one\ntwo\nthree", bytes(range(256)) * 700]


def compile_all(root):
    exes, image = {}, root / "image"
    for manifest in sorted(EXAMPLES.glob("*/*.program")):
        name, system = manifest.stem.split("-")
        for target in TARGETS[system]:
            host(NEW, "compile.shen", "--program", target, manifest, image)
            if target == NATIVE:
                exes[name] = launch(root, name, image.read_bytes())
    for name in ("choose", "specialize"):
        for target in sum(TARGETS.values(), ()):
            host(NEW, "compile.shen", target, EXAMPLES / f"{name}.shen0", image)
            if target == NATIVE:
                assert start(launch(root, name, image.read_bytes()))[0] == 42
    return exes


def start(exe, *args, data=b""):
    result = subprocess.run([exe, *args], input=data, capture_output=True, timeout=10)
    assert not result.stderr, result
    return result.returncode, result.stdout


def files(root, exes):
    source, copy = root / "source", root / "copied"
    for data in DATA:
        source.write_bytes(data)
        copy.unlink(missing_ok=True)
        assert start(exes["lines"], data=data) == (0, b"%d\n" % data.count(b"\n"))
        assert start(exes["copy"], source, copy) == (0, b"") and copy.read_bytes() == data
        assert start(exes["crc"], source) == (0, b"%08x\n" % zlib.crc32(data))
    assert start(exes["copy"], source, copy) == (112, b"")
    for name in ("crc", "wav"):
        assert start(exes[name]) == (2, b"")
        assert start(exes[name], root / "none") == (112, b"")


def chunk(tag, data):
    return tag + len(data).to_bytes(4, "little") + data + b"\0" * (len(data) % 2)


def sounds(root, exe):
    path = root / "sound.wav"
    for channels, width, rate, count in [(2, 2, 44100, 88200), (1, 1, 8000, 801), (3, 3, 48000, 7), (1, 4, 1, 0)]:
        with wave.open(str(path), "wb") as out:
            out.setparams((channels, width, rate, count, "NONE", ""))
            out.writeframes(bytes(channels * width * count))
        text = (f"fmt  16\ndata {channels * width * count}\nchannels {channels}\nrate {rate}\n"
                f"bits {width * 8}\nframes {count}\nms {count * 1000 // rate}\n")
        assert start(exe, path) == (0, text.encode())

    # Chunks come in any order, and an odd one is padded.
    form = bytes.fromhex("0100 0100 401f0000 803e0000 0200 1000")
    parts = [chunk(b"da\n\xff", b"odd"), chunk(b"data", bytes(16)), chunk(b"fmt ", form)]

    def sound(parts):
        body = b"WAVE" + b"".join(parts)
        path.write_bytes(b"RIFF" + len(body).to_bytes(4, "little") + body)
        return start(exe, path)

    assert sound(parts) == (0, b"da?? 3\ndata 16\nfmt  16\nchannels 1\nrate 8000\nbits 16\nframes 8\nms 1\n")
    whole = path.read_bytes()
    assert sound(parts[:2])[0] == 6
    assert sound(parts + [chunk(b"more", b"")] * 61)[0] == 0
    assert sound(parts + [chunk(b"more", b"")] * 62) == (5, b"")
    for at, value in [(0, 2), (2, 0), (4, 0), (14, 0), (14, 33)]:
        bad = bytearray(form)
        bad[at:at + 2] = value.to_bytes(2, "little")
        assert sound([parts[1], chunk(b"fmt ", bytes(bad))])[0] == 7, (at, value)

    # A damaged file ends in an error, never in a trap.
    pick = random.Random(1)
    damaged = [whole[:n] for n in range(len(whole))]
    for _ in range(100):
        data = bytearray(whole)
        for _ in range(3):
            data[pick.randrange(len(data))] = pick.choice([0, 1, 127, 128, 255])
        damaged.append(bytes(data))
    for data in damaged:
        path.write_bytes(data)
        assert start(exe, path)[0] in (0, 3, 4, 6, 7), data


def contracts(root):
    """Without its guards the parser does not compile."""
    target = TARGETS["macos"][0]
    copytree(EXAMPLES / "wav", root / "edited")
    source, manifest = root / "edited/wav.shen0", root / "edited/wav-macos.program"
    text = source.read_text()
    for old, new, reason in [("(= Channels 0) ", "", b"requires"), ("(= Rate 0) ", "", b"requires"),
                             ("(+ At 2) 2)", "(+ At 2) 3)", b"requires"), ("  _ -> 4)", "  _ -> 5)", b"ensures")]:
        assert text.count(old) == 1, old
        source.write_text(text.replace(old, new))
        message = host(NEW, "compile.shen", "--program", target, manifest, root / "image", reject=reason)
        assert b"wav.shen0" in message, message


def check():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        exes = compile_all(root)
        contracts(root)
        if "crc" in exes:
            files(root, exes)
            sounds(root, exes["wav"])
        print("examples compiled for", sum(map(len, TARGETS.values())), "targets, ran", " ".join(exes))


if __name__ == "__main__":
    check()
