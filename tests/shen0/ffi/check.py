"""Run from the repository root. Public FFI service and ABI checks."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from support import host, NATIVE, NEW, TARGETS


def elf(data, arm):
    count, = struct.unpack_from('<H', data, 56)
    rows = [struct.unpack_from('<II6Q', data, 64 + i*56) for i in range(count)]
    assert [row[0] for row in rows] == [6, 3, 1, 1, 1, 2, 0x6474e551, 0x6474e552]
    _, _, start, _, _, size, *_ = rows[1]
    loader = b'/lib/ld-linux-aarch64.so.1' if arm else b'/lib64/ld-linux-x86-64.so.2'
    assert data[start:start+size] == loader + b'\0'
    assert [r[1] for r in rows[2:7]] == [4, 5, 6, 6, 6]
    got, end = rows[-1][2], rows[-1][2] + rows[-1][5]
    assert got == rows[4][2] and end < len(data)
    dyn = rows[5][2]
    entries = list(struct.iter_unpack('<QQ', data[dyn:dyn+rows[5][5]]))
    tags = dict(entries)
    def string(i):
        return data[tags[5]+i:].split(b'\0', 1)[0]

    assert [string(i) for k, i in entries if k == 1] == [b'libpthread.so.0', b'libdl.so.2', b'libc.so.6']
    names = []
    for addr, kind, symbol, addend in struct.iter_unpack('<QIIQ', data[tags[7]:tags[7]+tags[8]]):
        assert got <= addr <= end-8 and kind == (1025 if arm else 6) and not addend
        offset, = struct.unpack_from('<I', data, tags[6]+symbol*24)
        names.append(string(offset))
    assert sorted(names) == [b'dlclose', b'dlopen', b'dlsym']


def check(root, target):
    mac = target == 'macos-arm64'
    script = 'macos.shen' if mac else 'compile.shen'
    system = 'macos' if mac else 'linux'
    header = f'({system} arena ffi)\n'
    main = ('(define main {i32 --> i32} N -> BODY)' if mac else
            '(define main {i32 --> usize --> i32} N _ -> BODY)')
    source = root/'main.shen'
    args = [] if mac else [target]
    flags = ['--unsafe']
    probe = (HERE/'probe.shen0').read_text()
    program = header + probe + main.replace('BODY', '(arena.with (type 4096 usize) (fn test-foreign))')
    source.write_text(program)
    host(NEW, script, *args, source, root/'bad', reject=b'requires --unsafe')
    host(NEW, 'analyze.shen', target, source, reject=b'requires --unsafe')
    for code, reason in [
        (header + main.replace('BODY', '(sys.dlclose 0)'), b'reserved Linux service name'),
        (program.replace('(fn increment)', '(fn test-foreign)'), b'C callback requires'),
        (program.replace('(fn increment)', 'H'), b'callback target is unknown'),
        (program.replace('(fn increment)', '(fn ffi.call)'), b'C callback requires'),
        (f'({system})\n(define echo {{usize --> usize}} X -> X)\n' +
         main.replace('BODY', '(do (ffi.callback (fn echo)) 0)'), b'requires the ffi service'),
    ]:
        source.write_text(code)
        host(NEW, script, *flags, *args, source, root/'bad', reject=reason)
    if not mac:
        source.write_text('(linux ffi workers)\n(define worker {i32 --> i32} X -> (ffi.close 0))\n'
                          + main.replace('BODY', '0'))
        host(NEW, script, *flags, *args, source, root/'bad', reject=b'worker reaches forbidden effect')
        source.write_text(header + main.replace('BODY', '0'))
        host(NEW, script, *flags, *args, source, root/'unused')
        assert b'libdl.so' not in (root/'unused').read_bytes()
    source.write_text(program)
    facts = host(NEW, 'analyze.shen', '--unsafe', target, source)
    assert b'pointer ' in facts and b'sys.ccall' in facts and b'ffi.callback' in facts
    for checked in (False, True):
        out = root/(target + str(checked))
        options = ['--smt', *flags] if checked else ['--unsafe']
        host(NEW, script, *options, *args, source, out)
        if not mac:
            elf(out.read_bytes(), target == 'linux-arm64')
            report = host(NEW, script, '--report', *options, target, source, root/'reported')
            assert (root/'reported').read_bytes() == out.read_bytes()
            assert report.count(b'root [c-entry') == 3 and b'linkage+padding' in report
        if target == NATIVE:
            out.chmod(0o755)
            if mac:
                subprocess.run(['codesign', '-s', '-', out], check=True)
            subprocess.run([out], cwd=root, check=True, timeout=10)
    print(target, 'checked', 'and executed' if target == NATIVE else '')


with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    subprocess.run(['cc', '-fPIC', '-shared', '-O1', HERE/'probe.c',
                    '-o', root/'probe.so'], check=True)
    for target in TARGETS:
        check(root, target)
