"""Mixed numeric operations for the saved-bytecode interpreter."""
from pathlib import Path
import signal
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, host, launch, run as execute

CHECK = """
(define reverse-bytes {usize --> usize}
  X -> (usize.bswap X))

(define add-high {usize --> usize --> usize --> usize --> usize}
  A B C D -> (if (= D 0) 0 (wrap+ (usize.mul-high A B) C D)))

(define folded {usize --> usize --> usize}
  A B -> (bit-xor (usize.mul-high A B) (wrap* A B)))

(define distinct {usize --> usize --> usize --> usize}
  A B C -> (bit-xor (usize.mul-high A B) (wrap* A C)))

(define halves {usize --> usize --> usize}
  A B -> (wrap* (bit-and A 4294967295) (shr B 32)))

(define correct? {i64 --> i64 --> boolean}
  X Y ->
    (let A (float.from-i64 X)
         B (float.from-i64 Y)
         Min (i64.of-halves 2147483648 0)
         Max (usize.of-halves 4294967295 4294967295)
         Nan (usize.of-halves 2146959360 49)
      (and (= (reverse-bytes (usize.of-halves (hex "01234567") (hex "89ABCDEF")))
              (usize.of-halves (hex "EFCDAB89") (hex "67452301")))
           (= (usize.bswap (reverse-bytes Nan)) Nan)
           (= (usize.bswap 0) 0)
           (= (usize.bswap Max) Max)
           (= (folded Max Max) Max)
           (= (distinct Max Max 0) (wrap- Max 1))
           (= (usize.mul-high Max 0) 0)
           (= (usize.mul-high Max 1) 0)
           (= (halves Max Max) (usize.of-halves 4294967294 1))
           (= (halves (usize.of-halves 7 11) (usize.of-halves 13 17)) 143)
           (= (add-high Max Max 20 24) 42)
           (= (usize.mul-high Max Max) (wrap- Max 1))
           (= (usize.mul-high (usize.of-halves 1 0) (usize.of-halves 1 0)) 1)
           (= (i64.checked-quot X Y) -2) (= (i64.checked-rem X Y) -1)
           (= (i64.checked-quot Y X) 0) (= (i64.checked-rem Y X) 3)
           (= (i64.checked-quot X -1) 7) (= (i64.checked-rem X -1) 0)
           (= (i64.checked-quot Min 1) Min) (= (i64.checked-rem Min 3) -2)
           (= (usize.bits-float (float.bits-usize Nan)) Nan)
           (= (usize.bits-float (float.from-i64 Min)) (usize.of-halves 3286237184 0))
           (= (usize.bits-float (float.from-i64 9007199254740993)) (usize.of-halves 1128267776 0))
           (= (usize.bits-float (fl- B A)) (usize.of-halves 1076101120 0))
           (= (usize.bits-float (fl/ A B)) (usize.of-halves 3221400234 2863311531))
           (= (usize.bits-float (fl/ B (float.from-i64 0))) (usize.of-halves 2146435072 0)))))
"""


def stripes(root, system, sig):
    # Exercise both pointers unaligned and check that stores stop at eight lanes.
    data = bytes((i * 71 + 23) % 256 for i in range(132))
    key = bytes((i * 17 + 45) % 256 for i in range(73))

    def word(buf, offset):
        return int.from_bytes(buf[offset:offset + 8], "little")

    checks = []
    for lane in range(8):
        total = -1
        for i in range(2):
            p = 4 + i * 64
            x = word(data, p + 8 * lane) ^ word(key, 1 + 8 * (i + lane))
            total += word(data, p + 8 * (lane ^ 1)) + (x >> 32) * (x & 0xffffffff)
        hi, lo = divmod(total % (1 << 64), 1 << 32)
        checks.append(f"(= (vm.load A {lane}) (usize.of-halves {hi} {lo}))")
    src, dest = root / "stripes.shen", root / "stripes.out"
    src.write_text(f"""({system} vm-memory)
(define main {sig} ->
  (let B (stack-bytes 80)
       D (stack-bytes 132 [{' '.join(map(str, data))}])
       K (stack-bytes 73 [{' '.join(map(str, key))}])
       P (vm.address (read-only B))
       A (wrap+ P 8)
       _ (vm.fill A (usize.of-halves 4294967295 4294967295) 8)
       _ (vm.mix-stripes 0 0 0 0)
       _ (vm.mix-stripes A (wrap+ (vm.address (read-only D)) 4)
                           (wrap+ (vm.address (read-only K)) 1) 2)
    (if (and (= (vm.load P 0) 0) (= (vm.load P 9) 0) {' '.join(checks)}) 42 1)))
""")
    host(NEW, "compile.shen", "--unsafe", NATIVE, src, dest)
    execute(launch(root, "stripes", dest.read_bytes()), 42)


def run():
    system = NATIVE.split("-")[0]
    mac = system == "macos"
    driver = ("compile.shen", NATIVE)
    sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        src, dest = root / "numeric.shen", root / "image"
        src.write_text(f"({system})\n{CHECK}\n(define main {sig} -> (if (correct? -7 3) 42 1))")
        host(NEW, *driver, src, dest)
        execute(launch(root, "check", dest.read_bytes()), 42)

        for expr in ("(usize.bswap (i64.of 1))", "(usize.mul-high (i64.of 1) 2)",
                     "(float.from-i64 (usize.of 3))",
                     "(usize.bits-float (i64.of 0))",
                     "(fl/ (float 1) (i64.of 1))", "(i64.checked-rem (usize.of 1) 2)"):
            src.write_text(f"({system})\n(define main {sig} -> (do {expr} 0))")
            host(NEW, *driver, src, dest, reject=b"type error")

        stripes(root, system, sig)
        checked(root)


def checked(root):
    system = NATIVE.split("-")[0]
    mac = system == "macos"
    driver = ("compile.shen", NATIVE)
    sig = "{i32 --> i32} Argc" if mac else "{i32 --> usize --> i32} Argc _"
    src, dest = root / "checked.shen", root / "checked-image"

    src.write_text(f"""({system})
(define add-i8 {{i8 --> i8 --> i8}} A B -> (+ A B))
(define sub-u8 {{u8 --> u8 --> u8}} A B -> (- A B))
(define mul-i16 {{i16 --> i16 --> i16}} A B -> (* A B))
(define mul-u16 {{u16 --> u16 --> u16}} A B -> (* A B))
(define mul-i32 {{i32 --> i32 --> i32}} A B -> (* A B))
(define mul-u32 {{u32 --> u32 --> u32}} A B -> (* A B))
(define mul-i64 {{i64 --> i64 --> i64}} A B -> (* A B))
(define mul-u64 {{u64 --> u64 --> u64}} A B -> (* A B))
(define left-group {{i32 --> i32 --> i32}} A B -> (+ A B 1))
(define main {sig} ->
  (if (and (= (+ (i32.of 10) 12 20) 42)
           (= (* (i32.of 2) 3 7) 42)
           (= (left-group (i32.of -5) 2147483647) 2147483643)
           (= (add-i8 (i8.of 100) 27) 127)
           (= (sub-u8 (u8.of 200) 100) 100)
           (= (mul-i16 (i16.of -128) 256) -32768)
           (= (mul-u16 (u16.of 255) 257) 65535)
           (= (mul-i32 (i32.of -32768) 65536) -2147483648)
           (= (mul-u32 (u32.of 65535) 65537) 4294967295)
           (= (mul-i64 (i64.of 1000000) -1000000) -1000000000000)
           (= (mul-u64 (u64.of 1000000) 1000000) 1000000000000)
           (= (+ (word.of-halves 4294967295 4294967295) 1) (word.of 0)))
      42 Argc))""")
    host(NEW, *driver, src, dest)
    execute(launch(root, "checked-ok", dest.read_bytes()), 42)

    # Dispatch every overflow and soundness-regression trap from one binary via argc.
    x86 = NATIVE.endswith("x86-64")
    trap = signal.SIGILL if x86 else signal.SIGTRAP
    divide = signal.SIGFPE if x86 else signal.SIGTRAP
    divisions = [f"(do (i64.checked-{op} {operands}) 0)"
                 for op in ("quot", "rem")
                 for operands in ("1 0", "(i64.of-halves 2147483648 0) -1")]
    cases = divisions + [
        "(do (add-i8 (i8.of 100) 28) 0)",
        "(do (sub-i8 (i8.of -100) 29) 0)",
        "(do (mul-i8 (i8.of 16) 8) 0)",
        "(do (add-u8 (u8.of 200) 56) 0)",
        "(do (checked-step 255) 0)",
        "(do (sub-u8 (u8.of 0) 1) 0)",
        "(do (mul-u8 (u8.of 16) 16) 0)",
        "(do (add-i16 (i16.of 32767) 1) 0)",
        "(do (sub-u16 (u16.of 5) 6) 0)",
        "(do (mul-u16 (u16.of 256) 256) 0)",
        "(do (add-i32 (i32.of 2147483647) 1) 0)",
        "(do (sub-i32 (i32.of -2147483648) 1) 0)",
        "(do (mul-i32 (i32.of 65536) 32768) 0)",
        "(do (add-u32 (u32.of 4294967295) 1) 0)",
        "(do (sub-u32 (u32.of 0) 1) 0)",
        "(do (mul-u32 (u32.of 65536) 65536) 0)",
        "(do (add-i64 (i64.of-halves 2147483647 4294967295) 1) 0)",
        "(do (sub-i64 (i64.of-halves 2147483648 0) 1) 0)",
        "(do (mul-i64 (i64.of-halves 1 0) (i64.of-halves 1 0)) 0)",
        "(do (add-u64 (u64.of-halves 4294967295 4294967295) 1) 0)",
        "(do (sub-u64 (u64.of 0) 1) 0)",
        "(do (mul-u64 (u64.of-halves 1 0) (u64.of-halves 1 0)) 0)",
        "(do (sub-usize (usize.of 3) 4) 0)",
        "(do (left-trap (i32.of 2147483647) 1 -5) 0)",
        "(do (mutated-field 0) 0)",
        "(do (impure-call 0) 0)",
        "(do (mutated-byte 0) 0)",
        "(do (shadowed-compound (bit-or (usize.from-u32 (u32.bits-i32 Argc)) 3) 3) 0)",
    ]
    arms = "\n    ".join(f"{i + 1} -> {expr}" for i, expr in enumerate(cases))
    src.write_text(f"""({system})
(record r (n : usize))
(define add-i8 {{i8 --> i8 --> i8}} A B -> (+ A B))
(define sub-i8 {{i8 --> i8 --> i8}} A B -> (- A B))
(define mul-i8 {{i8 --> i8 --> i8}} A B -> (* A B))
(define add-u8 {{u8 --> u8 --> u8}} A B -> (+ A B))
(define checked-step {{X : u8 --> R : u8}}
  {{requires (one-of X 1 255)}} {{ensures (one-of R 2 0)}}
  X -> (+ X 1))
(define sub-u8 {{u8 --> u8 --> u8}} A B -> (- A B))
(define mul-u8 {{u8 --> u8 --> u8}} A B -> (* A B))
(define add-i16 {{i16 --> i16 --> i16}} A B -> (+ A B))
(define sub-u16 {{u16 --> u16 --> u16}} A B -> (- A B))
(define mul-u16 {{u16 --> u16 --> u16}} A B -> (* A B))
(define add-i32 {{i32 --> i32 --> i32}} A B -> (+ A B))
(define sub-i32 {{i32 --> i32 --> i32}} A B -> (- A B))
(define mul-i32 {{i32 --> i32 --> i32}} A B -> (* A B))
(define add-u32 {{u32 --> u32 --> u32}} A B -> (+ A B))
(define sub-u32 {{u32 --> u32 --> u32}} A B -> (- A B))
(define mul-u32 {{u32 --> u32 --> u32}} A B -> (* A B))
(define add-i64 {{i64 --> i64 --> i64}} A B -> (+ A B))
(define sub-i64 {{i64 --> i64 --> i64}} A B -> (- A B))
(define mul-i64 {{i64 --> i64 --> i64}} A B -> (* A B))
(define add-u64 {{u64 --> u64 --> u64}} A B -> (+ A B))
(define sub-u64 {{u64 --> u64 --> u64}} A B -> (- A B))
(define mul-u64 {{u64 --> u64 --> u64}} A B -> (* A B))
(define sub-usize {{usize --> usize --> usize}} A B -> (- A B))
(define left-trap {{i32 --> i32 --> i32 --> i32}} A B C -> (+ A B C))
(define take {{(ref r) --> usize}}
  R -> (if (<= 1 (r.n R)) (do (r.n-> R 0) (- (r.n R) 1)) 7))
(define mutated-field {{i32 --> i32}}
  _ -> (let R (stack-record r)
         (do (r.n-> R 1) (if (= (take R) 0) 1 2))))
(define next {{(ref r) --> usize}}
  R -> (let V (r.n R) (do (r.n-> R (wrap- V 1)) V)))
(define impure-call {{i32 --> i32}}
  _ -> (let R (stack-record r)
         (do (r.n-> R 1)
             (if (<= 1 (next R)) (if (= (- (next R) 1) 0) 1 2) 3))))
(define mutated-byte {{i32 --> i32}}
  _ -> (let B (stack-bytes 2 [9 3])
         (if (>= (at B 0) (at B 1))
             (do (put-byte B 0 1) (if (= (- (at B 0) (at B 1)) 0) 1 2))
             3)))
(define shadowed-compound {{usize --> usize --> usize}}
  X Y -> (if (<= (bit-and Y 7) (bit-and X 7))
             (let X (wrap* X 8) (- (bit-and X 7) (bit-and Y 7)))
             0))
(define main {sig} ->
  (jump-table Argc
    {arms}
    _ -> 77))""")
    host(NEW, *driver, src, dest)
    traps_exe = launch(root, "checked-traps", dest.read_bytes())
    for i in range(len(cases)):
        execute(traps_exe, -(divide if i < len(divisions) else trap), *(["x"] * i))
    execute(traps_exe, 77, *(["x"] * len(cases)))

    # A proved operation emits the same bytes as its wrapping form.
    flow = """
(define count {(slice u8) --> usize --> usize --> usize}
  B I N -> N where (>= I (length B))
  B I N -> (count B (ADD I 1) (wrap+ N 1)))
(define digit {usize --> usize} N -> (ADD 48 (rem N 10)))
(define left {(slice u8) --> usize --> usize}
  B I -> (if (<= I (length B)) (SUB (length B) I) 0))
(define gap {usize --> usize --> usize} A B -> (if (<= B A) (SUB A B) 0))"""
    smt = """
(define scale {i32 --> i32} N -> (if (and (>= N -1000) (<= N 1000)) (ADD (MUL N 8) 1) 0))
(define below {usize --> usize} N -> (if (< N 1000) (ADD N 1) 0))"""
    for target in ("linux-arm64", "linux-x86-64"):
        for flags, program in ((), flow), (("--smt",), smt):
            images = []
            for wrap in ("", "wrap"):
                text = program
                for name, op in ("ADD", "+"), ("SUB", "-"), ("MUL", "*"):
                    text = text.replace(name, wrap + op)
                src.write_text(text + "\n(define main {i32 --> i32} _ -> 0)")
                host(NEW, "compile.shen", "--keep-unused", *flags, target, src, dest)
                images.append(dest.read_bytes())
            assert images[0] == images[1], (target, flags)
