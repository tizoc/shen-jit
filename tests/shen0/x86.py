"""Check x86 encoding boundaries on every host, including the REX byte register rule."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import host


def run():
    cases = [
        ("slot usize 0", "48 8b 04 24"),
        ("slot i32 1", "8b 44 24 10"),
        ("slot pair 7", "48 8b 44 24 70 48 8b 54 24 78"),
        ("slot usize 8", "48 8b 84 24 80 00 00 00"),
        ("replace usize 134217727", "48 89 84 24 f0 ff ff 7f"),
        ("r-param 14 1", "4c 8b 74 24 10"),
        ("read-field 0 4", "8b 00"),
        ("write-field 0 8", "48 89 01"),
        ("direct compare 9 [sys.word 13 0]", "4d 3b 4d 00"),
        ("direct compare literal [sys.word 12 127] 127", "49 83 7c 24 7f 7f"),
        ("direct compare literal [sys.word 5 128] 128", "48 81 bd 80 00 00 00 80 00 00 00"),
        ("direct add 9 [sys.word 12 -8]", "4c 89 c8 49 03 44 24 f8"),
        ("direct mask 0 255", "a8 ff"),
        ("direct mask 3 127", "f6 c3 7f"),
        ("direct mask 5 1", "40 f6 c5 01"),
        ("direct mask 12 7", "41 f6 c4 07"),
        ("direct mask 8 256", "41 f7 c0 00 01 00 00"),
        ("mask usize 127", "83 e0 7f"),
        ("mask usize 255", "25 ff 00 00 00"),
        ("direct literal 6 65535", "be ff ff 00 00"),
        ("direct literal 8 0", "45 31 c0"),
        ("direct literal 13 1", "41 bd 01 00 00 00"),
        ("wide 0 0", "31 c0"),
        ("wide 0 4294967295", "b8 ff ff ff ff"),
        ("wide 4294967295 2147483648", "48 c7 c0 00 00 00 80"),
        ("wide 4294967295 2147483647", "48 b8 ff ff ff 7f ff ff ff ff"),
        ("direct bxor 9 9 [sys.word 12 8]", "4d 33 4c 24 08"),
        ("direct mul-fold 14 15", "4c 89 f8 49 f7 e6 48 31 d0"),
        ("binary usize mul-high", "48 f7 e1 48 89 d0"),
        ("binary usize mul-fold", "48 f7 e1 48 31 d0"),
        ("shift usize shr 1", "48 d1 e8"),
        ("shift usize shr 2", "48 c1 e8 02"),
    ]
    # Without it a processor can run what new code replaced.
    words = [("sys.publish", "53 31 c0 0f a2 5b 31 c0")]
    # Win64 preserves rsi/rdi and puts argument five above the four
    # home slots. Check both directions of a six-word callback.
    windows = [
        ("[c-entry 1]", "57 56 55 48 89 cf"),
        ("[c-return 1]", "5d 5e 5f c3"),
        ("[c-entry 6]", "57 56 55 48 8b 44 24 40 4c 8b 54 24 48 "
                        "51 51 52 52 41 50 41 50 41 51 41 51 50 50 4c 89 d7"),
        ("[c-return 6]", "48 83 c4 50 5d 5e 5f c3"),
        ("sys.ccall", "41 51 41 50 48 83 ec 20 4d 89 d1 49 89 d0 "
                      "48 89 f2 48 89 f9 41 ff d3 48 83 c4 30"),
    ]
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        p = root / "enc.shen"
        p.write_text("""(module.load "tools/shen0/compiler.shenmod")
(module.load "tools/shen0/x86.shenmod")
(let C (shen0.code (/. Code X (shen0.machine.x86-64 Code X)))
  (if (and (shen0.emit C [compact? jump 132])
           (not (shen0.emit C [compact? jump 133]))
           (shen0.emit C [compact? zero 133])
           (not (shen0.emit C [compact? zero 134]))
           (shen0.emit C [compact? jump -126])
           (not (shen0.emit C [compact? jump -127]))
           (not (shen0.emit C [compact? [jt-entry 0] 8])))
      true (error "incorrect rel8 range")))
(define encode
  Encoder Op -> (let B (shen-jit.bytes 64)
             C (shen0.code-in B Encoder)
             _ (shen0.emit C Op)
          (shen-jit.write-bytes B 0 (shen0.position C) (stoutput))))
""" + "".join(f"(encode (function shen0.machine.x86-64) [{op}])\n" for op, _ in cases)
        + "".join(f"(encode (function shen0.machine.x86-64) {op})\n" for op, _ in words)
        + "".join(f"(encode (function shen0.machine.windows-x86-64) {op})\n" for op, _ in windows))
        raw = host(root, p.name)
        for op, expected in cases + words + windows:
            b = bytes.fromhex(expected)
            assert raw.startswith(b), (op, raw[:len(b)].hex(), expected)
            raw = raw[len(b):]
        assert not raw


if __name__ == "__main__":
    run()
