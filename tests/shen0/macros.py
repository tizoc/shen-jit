"""Explicit host expansions must reach the ordinary Shen/0 checks."""
from pathlib import Path
from tempfile import TemporaryDirectory

from support import NEW, host


def run():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source, output = root / "macro.shen0", root / "macro"
        defs = root / "helpers.shen"
        args = ("compile.shen", "--unsafe", "linux-arm64", source, output)
        defs.write_text("""(shen.x.namespace demo
  (externals [forms minimum constant layout box words slot wrap+ #minimum generate recur fail answer declarations])
  (export expand)
(define inc N -> (+ N 1))
(define expand
  [_ declarations] -> [forms [constant minimum (inc 40)] [layout box words slot]]
  [_ answer X] -> [wrap+ X #minimum]
  [_ recur] -> [generate recur]
  [_ fail] -> (simple-error "expander failed")
  [_ X] -> X))
""")
        directive = f'(host-macros "{defs}" (generate expand))'
        header = "(linux layout vm-memory)\n"
        program = """(namespace lib (export box minimum)
  (generate declarations))
(namespace app (import (lib box minimum))
  (define main {i32 --> usize --> i32} N _ -> (generate answer #box.words)))"""
        expected = program.replace("(generate declarations)", "(constant minimum 41) (layout box words slot)")
        source.write_text(header + expected.replace("(generate answer #box.words)", "(wrap+ #box.words #minimum)"))
        host(NEW, *args)
        plain = output.read_bytes()
        for _ in range(2):
            source.write_text(header + directive + "\n" + program)
            host(NEW, *args)
            assert plain == output.read_bytes()

        source.write_text(directive + "\n  (define main {i32 --> i32} N -> (generate (+ N 1)))")
        host(NEW, "compile.shen", "--diagnose-traps", *args[1:])
        assert bytes(source) + b":2:3" in output.read_bytes()

        def reject(text, reason):
            source.write_text(directive + "\n" + text)
            assert bytes(source) in host(NEW, *args, reject=reason)

        reject(directive, b"duplicate host macro")
        reject(f'(host-macros "{defs}" (absent inc))', b"missing host expander")
        for form, reason in (("fail", b"expander failed"), ("recur", b"recursive host macro"),
                             ("true", b"type error"), ("#absent", b"absent")):
            reject("(define main {i32 --> i32} N -> (generate " + form + "))", reason)

        source.write_text('(linux buffer)\n' + directive + """
(returns-from fake 1)
(define fake {(arena u8) --> usize --> (slice u8)} A H -> (generate (bytes "fake")))
(define main {i32 --> usize --> i32} N _ -> 0)""")
        host(NEW, *args, reject=b"cannot prove result borrows a sealed buffer")

        # A hostile ambient macro must neither rewrite the host file nor
        # run on the guest tree. Restore the exact list even on failure.
        driver = root / "isolation.shen"
        source.write_text(header + directive + "\n" + program)
        driver.write_text(f"""(module.load "tools/shen0/compiler.shenmod")
(define demo.poison X -> (simple-error "ambient macro ran"))
(let Old (value *macros*)
     Input (shen0.read-source "{source}")
     Trap [[demo.poison | (function demo.poison)]]
     _ (set *macros* Trap)
     _ (shen0.source-profile Input)
     Passed (shen-jit.same? Trap (value *macros*))
     Failed (trap-error (do (shen0.source-profile (append Input Input)) false) (/. E true))
     Restored (and Passed Failed (shen-jit.same? Trap (value *macros*)))
     _ (set *macros* Old)
  (if Restored true (simple-error "ambient macros changed")))
""")
        host(root, driver.name)


if __name__ == "__main__":
    run()
