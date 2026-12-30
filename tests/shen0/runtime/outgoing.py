"""Exercise the platform call bridge independently of guest descriptors."""
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory

BUILD = runpy.run_path("tests/shen0/runtime/fixture.py")
C = r"""
#include <stdarg.h>
#include <stdint.h>
typedef uintptr_t W;
#define MIXED W a, double u, W b, double v, W c, double w, W d, double x, W e, double y, W f, double z, double g, double h
static int valid(MIXED) {
    return a==1 && b==2 && c==3 && d==4 && e==5 && f==6 &&
           u==7.0 && v==8.0 && w==9.0 && x==10.0 && y==11.0 && z==12.0 && g==13.0 && h==14.0;
}
W mixed_word(MIXED) { return valid(a,u,b,v,c,w,d,x,e,y,f,z,g,h) ? 42 : 0; }
double mixed_float(MIXED) { return valid(a,u,b,v,c,w,d,x,e,y,f,z,g,h) ? 42.5 : 0; }

static W check(W n, va_list args) {
    for (W i=n; i<=6; i++)
        if (va_arg(args, W)!=i) return 0;
    return 42;
}
W var_one(W a, ...) {
    va_list args; va_start(args,a); W r=check(2,args); va_end(args);
    return a==1 ? r : 0;
}
W var_two(W a,W b, ...) {
    va_list args; va_start(args,b); W r=check(3,args); va_end(args);
    return a==1 && b==2 ? r : 0;
}
W var_three(W a,W b,W c, ...) {
    va_list args; va_start(args,c); W r=check(4,args); va_end(args);
    return a==1 && b==2 && c==3 ? r : 0;
}
"""
DRIVER = """
(constant launch.image-heap-limit 262144)

(define check.fill {usize --> usize --> i32}
  _ 14 -> 0
  A I -> (let N (wrap+ I 1)
             X (if (< I 6) N (usize.bits-float (float.from-i64 (i64.bits-usize N))))
           (do (vm.store A I X) (check.fill A N))))

(define check.probe {usize --> usize --> usize --> (slice u8) --> boolean --> usize --> boolean}
  VM Lib A Name Double Fixed ->
    (let Addr (ffi.symbol Lib Name)
      (and (> Addr 0)
           (= (outgoing.call (storage.state.make VM) Addr A
                             (if Double #foreign.ctype.double #foreign.ctype.int64) Fixed)
              (if Double (usize.bits-float 42.5) 42)))))

(define check.calls {usize --> usize --> (arena u8) --> i32}
  VM Lib Arena ->
    (let W (arena-words Arena 14 1)
         A (ffi.address (read-only W))
         _ (check.fill A 0)
      (cases (= false (check.probe VM Lib A (bytes "mixed_wordc#0;") false 0)) 2
             (= false (check.probe VM Lib A (bytes "mixed_floatc#0;") true 0)) 3
             (= false (check.probe VM Lib A (bytes "var_onec#0;") false 1)) 4
             (= false (check.probe VM Lib A (bytes "var_twoc#0;") false 2)) 5
             (= false (check.probe VM Lib A (bytes "var_threec#0;") false 3)) 6
             true 0)))

(define check.mixed {usize --> (arena u8) --> i32}
  VM Arena ->
    (let Lib (ffi.open (bytes "./mixed.soc#0;"))
      (if (= Lib 0) 1
          (let R (check.calls VM Lib Arena) (do (ffi.close Lib) R)))))

(define launch.storage-run {(handle storage.state) --> i32}
  VM -> (if (and (stubs.open VM) (outgoing.open VM))
             (let R (arena.with (usize.of 4096) (check.mixed (storage.state.base VM)))
               (do (outgoing.close VM) (stubs.close VM) R))
             1))
"""

if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        root = Path(directory)
        exe = root/"outgoing"
        lib = root/"mixed.so"
        fixture = root/"mixed.c"
        fixture.write_text(C)
        subprocess.run(["cc", "-shared", "-O2", "-fPIC", fixture, "-o", lib], check=True, timeout=90)
        sig = "{i32 --> i32} _" if BUILD["MAC"] else "{i32 --> usize --> i32} _ _"
        source = BUILD["source"](DRIVER + f"(define main {sig} -> (storage.with 0))")
        BUILD["compile_guest"](exe, source, True)
        subprocess.run([exe], cwd=root, check=True, timeout=15)
        print(BUILD["TARGET"], "two mixed results and three variadic signatures passed")
