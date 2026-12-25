"""Check private collector invariants including poisoning and wrapped symbol probes."""
from pathlib import Path
import signal
import subprocess
from tempfile import TemporaryDirectory

import fixture

signature = "{i32 --> i32} _" if fixture.MAC else "{i32 --> usize --> i32} _ _"
modules = fixture.modules(("value", "storage", "symbols", "heap"))
source = f"""({fixture.SYSTEM} arena region ffi layout vm-memory)
(define main {signature} -> (storage.with 196608))
""" + modules + Path(__file__).with_suffix(".shen0").read_text()
with TemporaryDirectory() as tmp:
    exe = Path(tmp) / "heap"
    fixture.compile_guest(exe, source, True)
    subprocess.run([exe], check=True, timeout=10)

    # Deliberately odd sizes distinguish a guard at the requested end
    # from one after the page-rounded reservation. Run each fault alone.
    guarded = source.replace("(if-guarded runner)", "(if-guarded builder)")
    fixture.compile_guest(exe, guarded, True)
    subprocess.run([exe], check=True, timeout=10)
    # Read the old copy after a failed allocation that moved the root.
    # The ordinary probe sees poison. The same load must fault here.
    stale = guarded.replace("(if-guarded true (= (vm.load (value.ptr Q) 1) Dead))",
                            "(= (vm.load (value.ptr Q) 1) Dead)")
    fixture.compile_guest(exe, stale, True)
    status = subprocess.run([exe], timeout=10).returncode
    assert status in (-signal.SIGBUS, -signal.SIGSEGV), status

    prefix = guarded.split("(define launch.storage-run")[0]
    # Simulate a host that can reserve less than the requested initial
    # semispace. The first allocation window must fit the backed prefix.
    small = """(define launch.storage-run {(handle storage.state) --> i32}
      VM -> (do (storage.state.semispace-> VM 32768)
                (if (and (storage.map-heap VM 16384 4096)
                         (> (heap.restore VM 1024 4096) 0)
                         (= (storage.state.maximum VM) 16384)
                         (= (storage.state.capacity VM) 5120)
                         (= (storage.state.limit-hp VM)
                            (storage.address VM #storage.space.area 4096))
                         (= (heap.restore VM 20000 4096) 0)) 0 1)))"""
    fixture.compile_guest(exe, prefix + small, True)
    subprocess.run([exe], check=True, timeout=10)

    # Reject overflow in the header, page rounding and guard addition.
    limits = """(define launch.storage-run {(handle storage.state) --> i32}
      VM -> (let Top (shl (usize.of 1) 61)
              (if (and (= (heap.map (wrap- (usize.of 0) 1)) 0)
                       (= (storage.guarded-map (wrap- Top 1) 0) 0)
                       (= (storage.guarded-map (wrap- Top 16383) 0) 0)) 0 1)))"""
    fixture.compile_guest(exe, prefix + limits, True)
    subprocess.run([exe], check=True, timeout=10)

    probes = [
        """(if (and (storage.resize VM #storage.space.boxes 1)
                    (= (vm.store (storage.base VM #storage.space.boxes) 0 42) 0)
                    (storage.resize VM #storage.space.boxes 3))
               (let P (storage.base VM #storage.space.boxes)
                 (if (= (vm.load P 0) 42) (vm.store P INDEX 99) 2)) 1)""",
        """(let P (heap.map 32769)
             (if (= P 0) 1
                 (do (vm.store P (wrap+ #heap.block.payload INDEX) 99)
                     (heap.release-block (heap.block.make P)))))""",
    ]
    for body, end in zip(probes, [3, 32769]):
        for index in (end - 1, end):
            probe = "(define launch.storage-run {(handle storage.state) --> i32} VM -> " + body + ")"
            fixture.compile_guest(exe, prefix + probe.replace("INDEX", str(index)), True)
            status = subprocess.run([exe], timeout=10).returncode
            if index == end:
                assert status in (-signal.SIGBUS, -signal.SIGSEGV), (body, status)
            else:
                assert status == 0, (body, status)
