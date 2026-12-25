"""Unaligned ELF64 relocation writes and stable arena handles across rehashes."""
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from support import NEW, NATIVE, host, launch

ENCODER = r"""
(layout rela (offset 8) (info 8) (addend 8))
(record relocation (symbol : u32) (kind : u32))

(define wrote? {(result.t (i32 * usize)) --> boolean}
  (:ok _) -> true
  (:err _) -> false)

\\ The destination stays with the caller. Reject a short row before
\\ writing any field. All offsets fit after the subtraction check.
(define encode {(span u8) --> usize --> i64 --> (ref relocation) --> i64 --> i32}
  B Start Offset R Addend ->
    (let N (length B)
      (if (and (<= Start N) (<= (size-of rela) (wrap- N Start)))
          (let Info (bit-or (shl (i64.from-u32 (relocation.symbol R)) 32)
                            (i64.from-u32 (relocation.kind R)))
            (if (and (wrote? (branch-le B (wrap+ Start (offset-of rela offset))
                                        (size-of rela offset) Offset))
                     (wrote? (branch-le B (wrap+ Start (offset-of rela info))
                                        (size-of rela info) Info))
                     (wrote? (branch-le B (wrap+ Start (offset-of rela addend))
                                        (size-of rela addend) Addend)))
                42
                2))
          7)))
"""


def run():
    system = NATIVE.split("-")[0]
    linux = system == "linux"
    args = ("compile.shen", NATIVE) if linux else ("macos.shen",)
    signature = "{i32 --> usize --> i32} N _" if linux else "{i32 --> i32} N"
    header = f"({system} layout encoder files)\n"
    main = f"""
(define main {signature} ->
  (let B (stack-bytes 25)
       Start (cases (= N 1) (usize.of 1)
                    (= N 2) (usize.of 2)
                    true (usize.of-halves 4294967295 4294967295))
       R (stack-record relocation)
       _ (relocation.symbol-> R 2147483649)
       _ (relocation.kind-> R 3)
       Status (encode B Start 305419896 R -7)
    (if (= ({system}.write-all 1 (read-only B)) 0) Status 3)))
"""
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source, image = root / "rela.shen", root / "image"
        source.write_text(header + ENCODER + main)
        host(NEW, *args, source, image)
        full = image.read_bytes()
        source.write_text(header.replace("encoder", "encoder branches") + ENCODER + main)
        host(NEW, *args, source, image)
        assert image.read_bytes() == full
        source.write_text(header.replace("encoder", "branches") + ENCODER + main)
        host(NEW, *args, source, image)
        for service, data in [("encoder", full), ("branches", image.read_bytes())]:
            exe = launch(root, service, data)
            row = struct.pack("<QQq", 305419896, (2147483649 << 32) | 3, -7)
            for extra, status, expected in [(0, 42, b"\0" + row), (1, 7, bytes(25)), (2, 7, bytes(25))]:
                result = subprocess.run([exe] + ["x"] * extra, capture_output=True, timeout=10)
                assert (result.returncode, result.stdout, result.stderr) == (status, expected, b""), result

        source.write_text(header + ENCODER + f"(define main {signature} -> (offset-of rela missing))")
        host(NEW, *args, source, image, reject=b"unknown layout or field missing")
        source.write_text(header + ENCODER + f"(define main {signature} -> (i32.bits-u32 (relocation.kind 1)))")
        host(NEW, *args, source, image, reject=b"type error")

        # Cross the 6/8 and 12/16 growth thresholds, then look up the original key.
        inserts = " ".join(f'(intern.bytes A (bytes "key{i}"))' for i in range(1, 13))
        source.write_text(f"""({system} intern-output)
(define rehash {{(arena u8) --> i32}}
  A ->
    (let First (intern.bytes A (bytes "key0"))
         _ (do {inserts})
         Again (intern.bytes A (bytes "key0"))
         Row (arena.alloc A 20)
         Out (stack-bytes 21)
      (if (and (> First 0) (= First Again) (= (intern.count A) 13)
               (= (arena.put-le32x5 A Row 0 1 2 3 4 42) 0)
               (= (intern.copy-record A Row 0 Out 1 20) 42)
               (= (intern.copy-record A Row 0 Out 2 20) -1))
          (intern.write-all 1 A Again)
          1)))
(define main {signature} -> (arena.with (usize.of 4096) (fn rehash)))
""")
        host(NEW, *args, source, image)
        exe = launch(root, "rehash", image.read_bytes())
        assert subprocess.check_output([exe], timeout=10) == b"key0"


if __name__ == "__main__":
    run()
