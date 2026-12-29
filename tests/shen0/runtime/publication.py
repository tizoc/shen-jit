"""Exercise publication through a foreign reader on the host architecture, and the reset of a kept worker."""
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory

BUILD = runpy.run_path("tests/shen0/runtime/fixture.py")
DRIVER = """
(constant launch.image-heap-limit 262144)

(define probe.write {usize --> usize --> usize --> usize --> usize --> usize}
  E Op C A B -> (probe.run E (vm.load (vm.load E 0) #storage.state.emit) Op C A B))

(define probe.run {usize --> usize --> usize --> usize --> usize --> usize --> usize}
  E H Op C A B ->
    (jump-table Op
      0 -> (if (emit.start (decode.build.make E)) H 0)
      1 -> (if (emit.create (decode.build.make E) #emit.machine.enter) H 0)
      2 -> (machine.finish (machine.cursor.make H))
      3 -> (machine.resolve (machine.cursor.make H) A)
      4 -> (machine.pos (machine.cursor.make H))
      5 -> 0
      6 -> (do (slab.free (machine.cursor.make H) A) (usize.of 1))
      7 -> (emit.label (decode.build.make E))
      8 -> (encoder.op (decode.build.make E) #emit.machine.pad 0 0 0)
      9 -> (encoder.op (decode.build.make E) #emit.machine.address #emit.r.r0 0 0)
      10 -> (encoder.op (decode.build.make E) #emit.machine.return #emit.r.r0 0 0)
      11 -> (emit.aligned (decode.build.make E))
      12 -> (encoder.op (decode.build.make E) #emit.machine.imm #emit.r.r0 B 0)
      13 -> (machine.bind (machine.cursor.make H) A B)
      14 -> (if (slab.redirect (machine.cursor.make H) C A B 0 0) 1 0)
      15 -> (encoder.op (decode.build.make E) #emit.machine.branch 0 0 0)
      16 -> (do (vm.store H #machine.cursor.wide A) (usize.of 1))
      17 -> (do (vm.store H #machine.cursor.next (wrap+ H #machine.scratch 1049600)) (usize.of 1))
      18 -> (encoder.op (decode.build.make E) #emit.machine.eq #emit.r.r0 #emit.r.r0 0)
      19 -> (encoder.op (decode.build.make E) #emit.machine.f-move A B 0)
      20 -> (encoder.op (decode.build.make E) #emit.machine.f-arg A B 0)
      21 -> (encoder.op (decode.build.make E) #emit.machine.f-sub A B A)
      _ -> 0))

\\\\ Only macOS keeps a worker. Its reset leaves each area's room, and so the word that says where the room for = ends.
(define probe.reset? {(handle storage.state) --> boolean}
  VM ->
    (and (io.open VM) (storage.ensure VM #storage.space.equals #data.room)
         (do (storage.state.program-> VM (storage.state.base VM))
             (worker.reset VM)
             (and (= (storage.state.program VM) 0)
                  (= (storage.state.equal-last VM)
                     (storage.address VM #storage.space.equals
                                      (wrap- (storage.capacity VM #storage.space.equals) 2)))))))

(define launch.storage-run {(handle storage.state) --> i32}
  VM ->
    (if (and (machine.open VM) (storage.ensure VM #storage.space.compiler 2))
        (let E (storage.base VM #storage.space.compiler)
             _ (vm.store E 0 (storage.state.base VM))
             Lib (ffi.open (bytes "./probe.soc#0;"))
             F (if (> Lib 0) (ffi.symbol Lib (bytes "exercisec#0;")) 0)
             R (if (> F 0) (ffi.call F E
                                    (ffi.callback (fn probe.write)) 0 0 0 0) 1)
          (do (if (> Lib 0) (ffi.close Lib) 0) (machine.shutdown VM)
              (if (and (= R 0) (= #outgoing.apple (usize.of 1)) (not (probe.reset? VM))) 2 (i32.truncate-usize R))))
        1))
"""

with TemporaryDirectory() as directory:
    root = Path(directory)
    exe = root / ("publication.exe" if BUILD["WIN"] else "publication")
    subprocess.run(["cc", "-shared", "-fPIC", "-pthread", "-O2", Path(__file__).with_suffix(".c"),
                    "-o", root / "probe.so"], check=True, timeout=90)
    sig = "{i32 --> i32} _" if BUILD["MAC"] else "{i32 --> usize --> i32} _ _"
    source = BUILD["source"](DRIVER + f"(define main {sig} -> (storage.with 0))")
    BUILD["compile_guest"](exe, source, True)
    subprocess.run([exe], cwd=root, check=True, timeout=30)
