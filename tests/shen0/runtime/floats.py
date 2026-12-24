"""Floats to text and back, against Python's exact conversions."""
from decimal import Decimal, localcontext
import random
import struct
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

EXE = sys.argv[1] if len(sys.argv) > 1 else "build/shen-jit"
COUNT = int(sys.argv[2]) if len(sys.argv) > 2 else 4000
READ = """(define check.lines
  [] -> true
  [S | Ss] -> (do (output "~A~%" (str (shen-jit.decimal S 0))) (check.lines Ss)))
"""


def value(bits):
    return struct.unpack("<d", struct.pack("<Q", bits))[0]


def bits(x):
    return struct.unpack("<Q", struct.pack("<d", x))[0]


def exact(x):
    """All the digits of a float, or of the point halfway to the next one."""
    return format(x, "e")


def halfway(b):
    with localcontext() as c:
        c.prec = 1200
        return (Decimal(value(b)) + Decimal(value(b + 1))) / 2


def shown(x):
    """The first of 15, 16 and 17 digits that reads back as x."""
    return next(t for t in ("%.*g" % (n, x) for n in (15, 16, 17)) if float(t) == x)


def numerals(count):
    rnd = random.Random(1)
    edges = [1, 2, 3, 2**52 - 1, 2**52, 2**52 + 1, 2**63 - 2**52 - 1, bits(1.0), bits(1.0) - 1, bits(2.0**-1022)]
    edges += [bits(10.0**n) + d for n in range(-307, 309, 7) for d in (-1, 0, 1)]
    edges += [bits(2.0**n) + d for n in range(-1022, 1024, 31) for d in (-1, 0, 1)]
    edges += [rnd.randrange(1, 2**63 - 2**52) for _ in range(count)] + [rnd.randrange(1, 2**52) for _ in range(count // 8)]
    for b in edges:
        yield repr(value(b)), value(b)
    for b in rnd.sample(edges, len(edges) // 4):
        if b + 1 < 2047 << 52:
            with localcontext() as c:
                c.prec = 1200
                middle = halfway(b)
                for x in (middle, middle * (1 + Decimal(10)**-1000), middle * (1 - Decimal(10)**-1000)):
                    yield exact(x), float(exact(x))
    for _ in range(count):
        t = "%.*f" % (rnd.randrange(8), rnd.uniform(0, 10**rnd.randrange(12)))
        yield t, float(t)
    for t in ("0", "0.0", "1e400", "1e-400", "2.4703282292062327e-324", "2.4703282292062328e-324",
              "1.7976931348623158e308", "1.7976931348623159e308", "9" * 900, "0." + "0" * 300 + "1" * 900):
        yield t, float(t)


cases = [(t.replace("e+", "e"), x) for t, x in numerals(COUNT)]
with TemporaryDirectory() as directory:
    source = Path(directory) / "decimal.shen"
    chunks = [cases[i:i + 200] for i in range(0, len(cases), 200)]
    source.write_text(READ + "\n".join(
        "(check.lines [" + " ".join(f'"{t}"' for t, _ in chunk) + "])" for chunk in chunks))
    r = subprocess.run([EXE, "eval", "-l", source], capture_output=True, text=True, timeout=120)
lines = [line for line in r.stdout.splitlines() if line and (line[0].isdigit() or line[0] in "-+")]
assert len(lines) == len(cases), (len(lines), len(cases), r.stdout[-300:], r.stderr[-300:])
wrong = []
for (text, x), line in zip(cases, lines):
    want = "inf" if x == float("inf") else shown(x)
    got = line.replace("+inf.0", "inf")
    # The spelling adds .0 to a whole number and writes no plus sign or leading zero in an exponent.
    same = got == want if "inf" in (want, got) else bits(float(got)) == bits(x) and Decimal(got) == Decimal(want)
    if not same:
        wrong.append((text[:60], want, line))
assert not wrong, (len(wrong), wrong[:5])
print("decimal", len(cases), "numerals read and shown as Python does")
