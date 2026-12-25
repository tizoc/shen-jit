"""Check the shared-library ABI and native loader without a runtime shim."""
import os
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

from support import host, NATIVE, NEW, TARGETS

HERE = Path(__file__).resolve().parent
SOURCE = """({platform} arena ffi)
(c-export "test_add" math.plus)
(c-export "test" math.sum)
(c-export "test_alloc" alloc)
(c-export "test_next" next)
(c-export "test_callback" callback)

(static state (n : i32 2))

(define next {{usize --> usize}}
  _ -> (do (state.n-> (wrap+ (state.n) 1))
           (usize.from-u32 (u32.bits-i32 (state.n)))))

(define run {{(arena u8) --> i32}}
  A -> (if (> (arena.alloc A 64) 0) 42 1))

(define alloc {{usize --> usize}}
  N -> (usize.from-u32 (u32.bits-i32 (arena.with N (fn run)))))

(define callback {{usize --> usize}}
  F -> (ffi.call F 1 2 3 4 5 6))

(namespace math (export plus sum))
(define plus {{usize --> usize --> usize}} X Y -> (wrap+ X Y))
(define sum {{usize --> usize --> usize --> usize --> usize --> usize --> usize}}
  A B C D E F -> (wrap+ A B C D E F))
"""


def native(root, lib, system):
    def command(*args):
        run(args, cwd=root, check=True, timeout=30)

    if system == 'macos':
        command('codesign', '-s', '-', lib)
    cc = os.environ.get('CC', 'gcc' if system == 'windows' else 'cc')
    exe = root / ('consumer.exe' if system == 'windows' else 'consumer')
    command(cc, HERE / 'shared.c', '-o', exe, *(['-ldl'] if system == 'linux' else []))
    command(exe, lib)
    flags = {'macos': ['-Wl,-rpath,@loader_path'], 'linux': ['-Wl,-rpath,$ORIGIN'],
             'windows': []}
    command(cc, '-DLINKED', HERE / 'shared.c', lib, *flags[system], '-o', exe)
    command(exe)


def check(root):
    src = root / 'test.shen0'
    for target in (*TARGETS, 'windows-x86-64'):
        system = target.split('-')[0]
        lib = root / ('sample.' + {'macos': 'dylib', 'linux': 'so', 'windows': 'dll'}[system])
        src.write_text(SOURCE.format(platform=system))
        host(NEW, 'shared.shen', '--unsafe', target, src, lib)
        image = lib.read_bytes()
        src.write_text(src.read_text() + '(define dead {usize --> usize} N -> (wrap+ N 2))')
        host(NEW, 'shared.shen', '--unsafe', target, src, lib)
        assert lib.read_bytes() == image
        if target == NATIVE:
            native(root, lib, system)
        print(target, len(image), 'bytes', 'linked and reloaded' if target == NATIVE else '')

    valid = '(define f {usize --> usize} X -> X)'
    export = '(c-export "value" f)'
    for text, error in [
        (valid, b'missing c-export'),
        (export + export + valid, b'duplicate C export'),
        (export + '(define f {i32 --> i32} X -> X)', b'one to six'),
        (export + '(namespace m (define f {usize --> usize} X -> X))', b'one to six'),
        (export.replace(' f)', ' m.f)') + '(namespace m (define f {usize --> usize} X -> X))',
         b'private to m'),
        (export.replace('value', 'bad-name') + valid, b'invalid C name'),
        ('(linux ffi)' + export + valid, b'requires --unsafe'),
        (export + valid + '(define dead {usize --> usize} X -> (sys.word X))', b'reserved'),
    ]:
        src.write_text(text)
        host(NEW, 'shared.shen', 'linux-arm64', src, root / 'bad', reject=error)


if __name__ == '__main__':
    with TemporaryDirectory() as directory:
        check(Path(directory))
