"""Times single operations, in ns, under two or more builds of shen-jit.

    python3 tests/bench/operations.py [--rounds N] [--only GROUP,...]
                                      [--pin CPU] OLD NEW...

The groups are the files in tests/bench/operations/: calls to C, isolates,
values (what the JIT compiles inline), primitives and typed (loops of a typed
program); and process, which starts and saves executables and gives ms. A row
is the best of the rounds, whose order alternates between the builds, with the
ratio of each build to the first. A row whose results differ says so, and the
exit status is then 1. A build that prints no rows of a group, or other rows
than the first run did, stops everything. --pin keeps every group but isolates
on one processor, on Linux.

They find what one operation costs, so that a loss shows where a program would
hide it. They do not say how much a program gains: make bench,
make bench-independent and tests/bench/releases.py do."""
import argparse, os, subprocess, sys, tempfile, time
from pathlib import Path

HERE = Path(__file__).resolve().parent / 'operations'
GROUPS = {
    'calls': ['ffi', 'memory', 'rows.shen', 'foreign.shen', 'calls.shen'],
    'isolates': ['ffi', 'rows.shen', 'foreign.shen', 'isolates.shen'],
    'values': ['rows.shen', 'values.shen'],
    'primitives': ['rows.shen', 'primitives.shen'],
}


def run(command, pin=None):
    keep = (lambda: os.sched_setaffinity(0, {pin})) if pin is not None else None
    p = subprocess.run([str(x) for x in command], stdin=subprocess.DEVNULL, capture_output=True, preexec_fn=keep)
    out = p.stdout.decode(errors='replace')
    if p.returncode or 'uncaught error' in out + p.stderr.decode(errors='replace'):
        sys.exit(f'{command[0]} failed:\n{(out + p.stderr.decode(errors="replace"))[-600:]}')
    return out


def rows(out):
    for line in out.splitlines():
        f = line.lstrip('"').split('|')
        if f[0] == 'row' and len(f) == 4:
            yield f[1], float(f[2]), f[3]


def matching(binary, group, found, names):
    """The rows of one run. They must be those of the group's first run, which NAMES holds."""
    found = list(found)
    got = sorted({name for name, _, _ in found})
    wanted = names.setdefault(group, got)
    if not got:
        sys.exit(f'{binary}: {group} printed no rows')
    if got != wanted:
        sys.exit(f'{binary}: {group} printed other rows than its first run: {got}, not {wanted}')
    return found


def shen(binary, files):
    command = [binary, 'eval']
    for f in files:
        command += ['-l', HERE / f] if f.endswith('.shen') else ['-m', f]
    return command


def process(binary, work, pin):
    saved = work / ('saved' + Path(binary).suffix)
    for name, times, command in (('start', 10, [binary, 'eval', '-e', '1']),
                                 ('save an executable', 2, [binary, 'eval', '-e', f'(shen-jit.save-executable "{saved.as_posix()}" [])']),
                                 ('start what was saved', 10, [saved, 'eval', '-e', '1'])):
        for _ in range(times):
            start = time.perf_counter()
            run(command, pin)
            yield name + ', ms', (time.perf_counter() - start) * 1000, ''


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument('--rounds', type=int, default=5)
    p.add_argument('--only', default='calls,isolates,values,primitives,typed,process')
    p.add_argument('--pin', type=int)
    p.add_argument('binaries', nargs='+', metavar='BINARY')
    a = p.parse_args()
    binaries = [os.path.abspath(b) for b in a.binaries]
    best, results, order, names, differ = {}, {}, [], {}, False
    with tempfile.TemporaryDirectory(prefix='shen-jit-operations-') as work:
        works = [Path(work) / str(i) for i in range(len(binaries))]
        for i, b in enumerate(binaries):
            works[i].mkdir()
            if 'typed' in a.only:
                run([b, 'build', HERE / 'typed.shenmod', '-o', works[i] / 'typed'])
        for group in a.only.split(','):
            for r in range(a.rounds):
                for i in sorted(range(len(binaries)), reverse=r % 2 == 1):
                    pin = None if group == 'isolates' else a.pin
                    if group == 'process':
                        found = process(binaries[i], works[i], pin)
                    else:
                        found = rows(run([works[i] / 'typed'] if group == 'typed' else shen(binaries[i], GROUPS[group]), pin))
                    for name, t, result in matching(binaries[i], group, found, names):
                        key = group, name
                        if key not in best:
                            best[key] = [float('inf')] * len(binaries)
                            order.append(key)
                        best[key][i] = min(best[key][i], t)
                        results.setdefault(key, set()).add(result)
    group = None
    for key in order:
        if key[0] != group:
            group = key[0]
            print(('\n' if key != order[0] else '') + group)
        ts = best[key]
        digits = 2 if ts[0] < 100 else 0
        line = f'  {key[1]:34}' + ''.join(f'{t:12,.{digits}f}' for t in ts)
        line += ''.join(f'{t / ts[0]:7.2f}' for t in ts[1:])
        if len(results[key]) > 1:
            differ = True
            line += '  RESULTS DIFFER: ' + ', '.join(sorted(results[key]))
        print(line)
    return 1 if differ else 0


if __name__ == '__main__':
    sys.exit(main())
