"""Check simultaneous tail updates, argument order and values live across writes."""
from pathlib import Path
import re
import struct
import subprocess
from tempfile import TemporaryDirectory

from support import NATIVE, NEW, TARGETS, build, host, launch, run as execute


def run():
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "updates.shen"
        source.write_text("""(static state (count : i32 0))

(define tick {i32 --> u32}
  X -> (do (state.count-> (wrap+ (state.count) 1))
           (u32.bits-i32 X)))

(define mix {u32 --> u32}
  X -> (bit-xor (rotr X 7) (rotr X 18) (shr X 3)))

(define update {i32 --> i32 --> i32 --> i32 --> i32}
  A B C 0 -> (wrap+ (wrap* A 10) B C)
  A B C N -> (update B A (wrap+ A C) (wrap- N 1)))

(define main {i32 --> i32}
  N ->
    (if (and (= (mix (tick N)) 33570816)
             (= (state.count) 1))
        (update 1 3 10 1)
        (update 1 3 10 2)))
""")
        for target in TARGETS:
            image = build(root, target, source)
            if target == NATIVE:
                exe = launch(root, "updates", image)
                # (A, B, C) passes through (3, 1, 11) and (1, 3, 14).
                execute(exe, 42)
                execute(exe, 27, "extra")

        platform_choice(root)
        stack_returns(root)
        frames(root)
        literal_arguments(root)
        literal_index(root)
        span_argument(root)
        adjustments(root)
        conditions(root)
        nested_tests(root)
        discarded_arms(root)
        merged_calls(root)
        direct_words(root)
        joined_arms(root)
        register_operands(root)
        left_operands(root)
        loop_words(root)
        bare_leaves(root)
        sibling_tail_calls(root)
        direct_narrow_loads(root)
        effects(root)
        pressure(root)
        stack_slots(root)
        leaves(root)
        register_calls(root)
        wrappers(root)
        frequent(root)
        guest(root)


def platform_choice(root):
    source = root / "platform.shen0"
    for target in TARGETS:
        args = ("macos.shen",) if target == "macos-arm64" else ("compile.shen", target)
        def program(body):
            source.write_text(f"(constant os 0)\n(define main {{i32 --> i32}} N -> {body})\n")
            out = root / "choice"
            host(NEW, *args, source, out)
            return out.read_bytes()

        assert program("(if (= (usize.of #os) 1) (wrap+ N 3) N)") == program("N")
        assert program("(if (= (usize.of #os) 0) N (wrap+ N 3))") == program("N")


def compile_native(root, source, *flags):
    driver = ("macos.shen",) if NATIVE == "macos-arm64" else ("compile.shen", *flags, NATIVE)
    image = root / "image"
    host(NEW, *driver, source, image)
    return launch(root, source.stem, image.read_bytes())


def stack_returns(root):
    # ARM64 post-index LDP reaches 31 aligned slots, five of them for saved
    # registers. Alternate that convention with caller cleanup and a final slice.
    source = root / "stack-returns.shen0"
    definitions = []
    calls = []
    for n in (26, 27, 31, 32):
        signature = "i32 --> " * n + "i32"
        names = " ".join(f"A{i}" for i in range(n))
        definitions.append(f"(define sum{n} {{{signature}}} {names} -> (wrap+ A0 A{n-1}))")
        calls.append(f"(sum{n} 9 {'0 ' * (n-2)}10)")
    source.write_text("\n".join(definitions) + f"""
(define size-of {{(slice u8) --> i32}}
  S -> (if (= (length S) 4) 4 0))

(define main {{i32 --> i32}}
  _ -> (let A {calls[0]} B {calls[1]} C {calls[2]} D {calls[3]}
         (wrap+ A B C D (size-of (bytes "abcd")))))
""")
    execute(compile_native(root, source), 80)


def frames(root):
    # Keep one to ten locals across a call, with few arguments and with as many
    # as the callee can drop, and in a loop which calls nothing. The caller
    # holds a local too. Every register must come back.
    source = root / "frames.shen0"
    definitions, checks = [], []
    for k in range(1, 11):
        weights = [3 ** i % 101 for i in range(k)]
        total = "0"
        for i, w in enumerate(weights):
            total = f"(wrap+ {total} (wrap* V{i} {w}))"
        for n in (1, 2, 5, 26, 27):
            names = " ".join(f"A{i}" for i in range(n))
            lets = " ".join(f"V{i} (same (wrap+ A{i % n} {i}))" for i in range(k))
            definitions.append(f"(define keep-{k}-{n} {{{'i32 --> ' * n}i32}}\n"
                               f"  {names} -> (let {lets} (wrap+ (same A{n - 1}) {total})))")
            args = [7 * i + 1 for i in range(n)]
            want = args[-1] + sum((args[i % n] + i) * w for i, w in enumerate(weights))
            checks.append((f"(keep-{k}-{n} {' '.join(map(str, args))})", want))
        lets = " ".join(f"V{i} (bit-xor (wrap+ N Sum) {i * 5 + 1})" for i in range(k))
        definitions.append(f"(define loop-{k} {{i32 --> i32 --> i32}}\n"
                           f"  0 Sum -> Sum\n"
                           f"  N Sum -> (let {lets} (loop-{k} (wrap- N 1) (bit-and {total} 65535))))")
        value = 0
        for step in range(9, 0, -1):
            value = sum(((step + value) ^ (i * 5 + 1)) * w for i, w in enumerate(weights)) & 65535
        checks.append((f"(loop-{k} 9 0)", value))
    source.write_text("(define same {i32 --> i32}\n  X -> (if (= X 1000000) (same 0) X))\n\n"
                      + "\n".join(definitions)
                      + "\n(define check {i32 --> i32 --> i32 --> i32}\n"
                        "  Bad X Want -> (let Mine (same Want) (if (= X Mine) Bad (wrap+ Bad 1))))\n"
                      + "".join(f"\n(define try-{i} {{i32 --> i32}}\n  Bad -> (check Bad {call} {want}))"
                                for i, (call, want) in enumerate(checks))
                      + "\n\n(define main {i32 --> i32}\n  _ -> "
                      + "".join(f"(try-{i} " for i in range(len(checks))) + "42" + ")" * len(checks) + ")\n")
    execute(compile_native(root, source), 42)


def literal_arguments(root):
    # The length pushed on x86-64 must not sign extend at 128.
    source = root / "slices.shen"
    source.write_text(f"""(define check {{(slice u8) --> (slice u8) --> i32 --> i32}}
  A B N -> (if (and (= (length A) 127) (= (length B) 128)
                    (< 0 (length A)) (= (at A 0) 97)
                    (< 127 (length B)) (= (at B 127) 98)) N 0))

(define main {{i32 --> i32}}
  _ -> (check (bytes "{'a' * 127}") (bytes "{'b' * 128}") 42))
""")
    execute(compile_native(root, source), 42)


def literal_index(root):
    # The address relocation must preserve the full unsigned index.
    source = root / "lookup.shen"
    source.write_text("""(define lookup {usize --> usize}
  I -> (let Map (bytes "Ac#0;c#255;")
         (if (< I (length Map)) (usize.from-u8 (at Map I)) 0)))

(define main {i32 --> i32}
  _ -> (if (and (= (lookup 0) 65) (= (lookup 1) 0) (= (lookup 2) 255)
                (= (lookup 3) 0) (= (lookup (usize.of-halves 1 0)) 0))
           42 1))
""")
    execute(compile_native(root, source), 42)


def span_argument(root):
    # A proved store can discard its descriptor result. It still needs
    # the original base, even when the callee receives the index last.
    source = root / "stamp.shen"
    source.write_text("""(define stamp {(span u8) --> usize --> i32}
  B I -> (if (< I (length B)) (do (put-byte B I 42) 0) 1))

(define main {i32 --> i32}
  _ -> (let B (stack-bytes 2)
         (if (and (= (stamp B 0) 0) (= (stamp B 1) 0) (= (stamp B 2) 1)
                  (= (at B 0) 42) (= (at B 1) 42))
             42 1)))
""")
    execute(compile_native(root, source), 42)


def conditions(root):
    source = root / "conditions.shen"
    source.write_text("""(static log (digits : i32 0))
(define mark {i32 --> boolean}
  D -> (do (log.digits-> (wrap+ (wrap* (log.digits) 10) D))
           (= D 2)))
(define one? {i32 --> boolean} X -> (= X 1))
(define below {i32 --> i32} X -> (wrap- (log.digits) X))
(define behind? {i32 --> boolean} X -> (> (below X) 200))
(define main {i32 --> i32}
  N -> (if (and (or (mark 1) (mark 2) (mark 3))
                (not (and (mark 4) (mark 5)))
                (not (one? 2))
                (= false (not (one? N)))
                (not (behind? N)))
           (log.digits)
           7))
""")
    for target in TARGETS:
        image = root / "conditions"
        args = (["macos.shen"] if target == "macos-arm64" else ["compile.shen", target])
        host(NEW, *args, source, image)
        if target == NATIVE:
            exe = launch(root, "condition-run", image.read_bytes())
            execute(exe, 124)
            execute(exe, 7, "extra")
        # Keep one? reachable in both programs. Only the spelling of
        # the final test changes, and both should branch directly.
        negative = root / "negation.shen"
        negative.write_text(source.read_text().replace("(= false (not (one? N)))", "(not (not (= N 1)))"))
        reference = image.read_bytes()
        host(NEW, *args, negative, image)
        assert image.read_bytes() == reference, target
        # behind? calls a function, so the inliner binds its argument.
        # The branch must see the comparison through that alias.
        negative.write_text(source.read_text().replace("(not (behind? N))", "(not (> (below N) 200))"))
        host(NEW, *args, negative, image)
        assert image.read_bytes() == reference, target


def nested_tests(root):
    # A branch finds the comparison at the end of a do, and one passed to
    # an inlined function that only branches on it. Both programs are the
    # ones with the branch written out, and arguments still run in order.
    source = root / "nested.shen"
    stored = "(if (do (put-byte B I 42) (= I Stop)) 7 (fill B (wrap+ I 1) Stop))"
    passed = "(step (mark 1) (= (mark 2) N))"
    step = """(define step {i32 --> boolean --> i32}
  X B -> (if B (wrap+ X (mark 3)) (wrap- X (mark 4))))
"""
    source.write_text(f"""(static log (digits : i32 0))
(define mark {{i32 --> i32}}
  D -> (do (log.digits-> (wrap+ (wrap* (log.digits) 10) D)) D))
{step}(define fill {{(span u8) --> usize --> usize --> i32}}
  B I Stop ->
    (if (< I (length B))
        {stored}
        0))
(define main {{i32 --> i32}}
  N -> (let B (stack-bytes 8)
            X {passed}
         (if (and (= (fill B 0 5) 7) (= (at B 0) 42) (= (at B 5) 42)
                  (= (fill B 0 9) 0) (= (at B 7) 42) (= X (if (= N 2) 4 -3)))
             (log.digits)
             1)))
""")
    direct = root / "direct.shen"
    direct.write_text(source.read_text().replace(step, "")
                      .replace(stored, "(do (put-byte B I 42) (if (= I Stop) 7 (fill B (wrap+ I 1) Stop)))")
                      .replace(passed, "(let X (mark 1) (if (= (mark 2) N) (wrap+ X (mark 3)) (wrap- X (mark 4))))"))
    for target in TARGETS:
        image = root / "nested"
        args = (["macos.shen"] if target == "macos-arm64" else ["compile.shen", target])
        host(NEW, *args, source, image)
        nested = image.read_bytes()
        if target == NATIVE:
            exe = launch(root, "nested-run", nested)
            execute(exe, 124)
            execute(exe, 123, "extra")
        host(NEW, *args, direct, image)
        assert image.read_bytes() == nested, target


def merged_calls(root):
    # A constant argument settles what a merged body computes from it, at
    # any depth. A binding around a merged test goes around the branch, and
    # a leaf with computed arguments runs in place, after both of them.
    # Each program is the one with that written out. A name in the test
    # hides nothing in the arms.
    source = root / "merged.shen"
    offset = "(slot (usize.of 2) X)"
    kind = "(if (odd? X) (mark 1) (mark U))"
    leaf = "(third (mark 3) (mark 4))"
    source.write_text(f"""(static log (digits : i32 0))
(define mark {{i32 --> i32}}
  D -> (do (log.digits-> (wrap+ (wrap* (log.digits) 10) D)) D))
(define first-slot {{usize --> usize}} I -> (let J (wrap+ I 3) (wrap* J 5)))
(define slot {{usize --> usize --> usize}} I X -> (wrap+ X (first-slot (wrap+ I 1))))
(define odd? {{usize --> boolean}}
  T -> (let U (bit-and T 7) (or (= U 1) (= U 3) (= U 5))))
(define third {{i32 --> i32 --> i32}} A B -> (wrap+ A B 8))
(define visit {{usize --> i32 --> i32}}
  X U -> (do {kind}
             (if (let U (bit-and X 7) (= U 5)) (mark U) (mark 6))
             (if (= {offset} (wrap+ X 30)) (mark {leaf}) (mark 9))))
(define main {{i32 --> i32}}
  N -> (let _ (visit (if (= N 1) (usize.of 13) (usize.of 14)) 2)
            D (log.digits)
         (cases (= D 12355) 42 (= D 26355) 43 true 1)))
""")
    direct = root / "written.shen"
    direct.write_text(source.read_text()
                      .replace(offset, "(wrap+ X 30)")
                      .replace(kind, "(let V (bit-and X 7) (if (or (= V 1) (= V 3) (= V 5)) (mark 1) (mark U)))")
                      .replace(leaf, "(let A (mark 3) (let B (mark 4) (wrap+ A B 8)))"))
    for target in TARGETS:
        image = root / "merged"
        args = (["macos.shen"] if target == "macos-arm64" else ["compile.shen", target])
        host(NEW, *args, source, image)
        merged = image.read_bytes()
        if target == NATIVE:
            exe = launch(root, "merged-run", merged)
            execute(exe, 42)
            execute(exe, 43, "extra")
        host(NEW, *args, direct, image)
        assert image.read_bytes() == merged, target


def discarded_arms(root):
    # A discarded constant or local gives no code in either arm, nor at the
    # end of a sequence, a binding or a table's clause inside one. An unsigned
    # word above 0 is one other than 0. Both programs are the same.
    source = root / "discarded.shen"
    arms = """(if (> N 0) (mark 1) 0)
               (if (> N 0) (mark 2) X)
               (if (> N 0) 0 (mark 3))
               (if (> N 0) (do (mark 6) 0) (let Y (mark 7) (do (mark Y) X)))
               (jump-table X 0 -> (mark 1) 1 -> (do (mark 8) X) 2 -> (do (mark 9) 0) _ -> 0)
               (if (> N 0) (mark 4) (mark 5))"""
    source.write_text(f"""(static log (digits : i32 0))
(define mark {{i32 --> i32}}
  D -> (do (log.digits-> (wrap+ (wrap* (log.digits) 10) D)) D))
(define visit {{usize --> i32 --> i32}}
  N X -> (do {arms}))
(define main {{i32 --> i32}}
  N -> (let X (visit (if (= N 1) 0 5) N)
         (if (and (= X (if (= N 1) 5 4)) (= (log.digits) (if (= N 1) 37785 12694))) 42 1)))
""")
    direct = root / "written.shen"
    direct.write_text(source.read_text().replace(arms, """(if (not (= N 0)) (mark 1) 7)
               (if (= N 0) X (mark 2))
               (if (= N 0) (mark 3) X)
               (if (not (= N 0)) (mark 6) (let Y (mark 7) (mark Y)))
               (jump-table X 0 -> (mark 1) 1 -> (mark 8) 2 -> (mark 9) _ -> X)
               (if (not (= N 0)) (mark 4) (mark 5))"""))
    for target in TARGETS:
        image = build(root, target, source)
        if target == NATIVE:
            exe = launch(root, "discarded-run", image)
            execute(exe, 42)
            execute(exe, 42, "extra")
        assert build(root, target, direct) == image, target


def direct_words(root):
    # On x86-64 a word in a register is pushed from there, and the last
    # word argument is computed in RDI, without a copy in RAX.
    source = root / "words.shen"
    source.write_text("""(define total {usize --> usize}
  N -> (if (= N 0) 0 (wrap+ N (total (wrap- N 1)))))
(define spread {(span u8) --> usize --> usize --> usize}
  B N K -> (if (= K 0)
               (length B)
               (wrap+ (wrap* 3 (spread B K (wrap- K 1))) N (spread B N 0))))
(define main {i32 --> i32}
  N -> (let B (stack-bytes 3)
            X (if (= N 1) (usize.of 2) (usize.of 3))
            Y (total X)
            Z (wrap+ (spread B Y X) (total (wrap+ X 5)))
         (if (= (wrap+ Z X (total Y)) (if (= N 1) 84 213)) 42 1)))
""")
    # mov rax,REG or a value into RAX, then push rax twice or mov rdi,rax
    pushed = re.compile(rb"[\x48\x4c]\x89[\xc0\xc8\xd0\xd8\xe0\xe8\xf0\xf8]PP")
    copied = re.compile(rb"([\x48\x49]\x8d[\x40-\x47].|\xb8..\0\0|\x31\xc0)\x48\x89\xc7", re.S)
    for target in TARGETS:
        image = build(root, target, source)
        if target == "linux-x86-64":
            assert not pushed.search(image)
            assert not copied.search(image)
        if target == NATIVE:
            exe = launch(root, "words-run", image)
            execute(exe, 42)
            execute(exe, 42, "extra")


def joined_arms(root):
    # Nested arms end in jumps to jumps. Each arm loads its own constant,
    # which finds the jump after it: none may land on another jump. The
    # arms lie on both sides of what a two-byte branch reaches on x86-64.
    count, first = 40, 40000
    cases = "7"
    for i in range(count):
        cases = (f"(if (= X {i}) {first + i} {cases})" if i % 3 == 0
                 else f"(if (not (= X {i})) {cases} {first + i})")
    checks = " ".join(f"(= (pick {i}) {first + i})" for i in range(count))
    source = root / "joined.shen"
    source.write_text(f"""(define pick {{i32 --> i32}} X -> {cases})
(define main {{i32 --> i32}}
  _ -> (if (and (= (pick {count}) 7) {checks}) 42 1))
""")
    for target in TARGETS:
        image = build(root, target, source)
        word = lambda at: int.from_bytes(image[at:at + 4], "little", signed=True)
        found = 0
        for value in range(first, first + count):
            if target == "linux-x86-64":  # mov eax,VALUE; jmp or ret
                at = image.find(b"\xb8" + value.to_bytes(4, "little")) + 5
                if image[at] == 0xc3:
                    found += 1
                    continue
                if image[at] not in (0xeb, 0xe9):
                    continue
                to = (at + 5 + word(at + 1) if image[at] == 0xe9
                      else at + 2 + int.from_bytes(image[at + 1:at + 2], "little", signed=True))
                jump = image[to] in (0xeb, 0xe9)
            else:  # mov w0,VALUE; b or ret
                at = image.find((0x52800000 | value << 5).to_bytes(4, "little")) + 4
                if (word(at) & 0xffffffff) == 0xd65f03c0:
                    found += 1
                    continue
                if word(at) >> 26 != 5:
                    continue
                to = at + 4 * ((word(at) & 0x3ffffff ^ 0x2000000) - 0x2000000)
                jump = word(to) >> 26 == 5
            assert not jump, (target, value)
            found += 1
        assert found >= count - 1, (target, found)
        if target == NATIVE:
            execute(launch(root, "joined-run", image), 42)


def register_operands(root):
    # The word after a final aggregate is never read, so a call does not
    # clear it, but a last argument that is 0 still arrives. A boolean in a
    # register is tested there, and x86-64 combines words without RCX.
    source = root / "operands.shen"
    source.write_text("""(static trace (count : i32 0))
(define word {usize --> usize}
  V -> (do (trace.count-> (wrap+ (trace.count) 1)) V))
(define again {i32 --> (slice u8) --> usize}
  0 S -> (length S)
  N S -> (again (wrap- N 1) S))
(define total {i32 --> (slice u8) --> usize}
  0 S -> (length S)
  N S -> (wrap+ (total (wrap- N 1) S) (again N S)))
(define finish {(result.t (i32 * i32)) --> i32}
  (:ok N) -> N
  (:err E) -> (wrap- 0 E))
(define settle {i32 --> (result.t (i32 * i32)) --> i32}
  N R -> (if (> N 0) (settle (wrap- N 1) R) (finish R)))
(define last {(slice u8) --> i32 --> i32}
  S 0 -> (if (= (length S) 3) 5 1)
  S N -> (last S (wrap- N 1)))
(define main {i32 --> i32}
  N -> (let B (= N 1)
            K (settle 1 (err 5))
            X (total 2 (bytes "abc"))
            Y (bit-xor (word 7) (word X))
            Z (bit-or (word Y) (word X))
            W (bit-and (word Z) (word 11))
         (if (and (= X 9) (= Y 14) (= Z 15) (= W 11) (= (trace.count) 6)
                  (= K -5) (= (settle 2 (ok 5)) 5)
                  (= (last (bytes "abc") 0) 5) (= (last (bytes "abc") 3) 5))
             (if B 42 24)
             1)))
""")
    for target in TARGETS:
        image = build(root, target, source)
        if target == "linux-x86-64":
            # xor eax,eax; mov edi,eax: only for the 0 passed to last
            assert image.count(bytes.fromhex("31c089c7")) <= 1
            # mov rcx,REG, then and, or, xor of rax with rcx
            assert not re.search(rb"[\x48\x4c]\x89[\xc1\xc9\xd1\xd9\xe1\xe9\xf1\xf9]\x48[\x21\x09\x31]\xc8", image)
            # mov rax,REG, then test eax,eax
            assert not re.search(rb"[\x48\x4c]\x89[\xc0\xc8\xd0\xd8\xe0\xe8\xf0\xf8]\x85\xc0", image)
        else:
            # mov x0,REG, then cbz or cbnz w0
            assert not re.search(rb"\xe0\x03[\x00-\x1f]\xaa[\x00\x20\x40\x60\x80\xa0\xc0\xe0].[\x00-\xff][\x34\x35]", image, re.S), target
        if target == NATIVE:
            exe = launch(root, "operands-run", image)
            execute(exe, 42)
            execute(exe, 24, "extra")


def left_operands(root):
    # A local on the left is read after the right operand, wherever it
    # lives, and a constant leaves it in place. On ARM64 a result is
    # computed in the register that keeps it.
    source = root / "left.shen"
    source.write_text("""(static trace (count : i32 0))
(define word {usize --> usize}
  V -> (do (trace.count-> (wrap+ (trace.count) 1)) V))
(define minus {usize --> usize --> usize}
  X Y -> (wrap- X (wrap* (word Y) 3)))
(define narrow {i32 --> i32 --> i32}
  X Y -> (wrap- X (wrap* Y (wrap+ Y X))))
(define floats {float --> float --> float}
  X Y -> (fl- X (fl* Y (fl+ Y X))))
(define below? {usize --> usize --> boolean}
  X Y -> (< X (wrap+ (word Y) Y)))
(define down {usize --> usize --> usize}
  X 0 -> X
  X N -> (down (wrap- X (wrap* N (wrap+ N 1))) (wrap- N 1)))
(define far {usize --> usize --> usize --> usize --> usize --> usize --> usize --> usize}
  A B C D E F G ->
    (wrap- A (wrap- B (wrap- C (wrap- D (wrap- E (wrap- F (word (wrap* G G)))))))))
(define kept {usize --> usize --> usize}
  X Y -> (let A (shr (word (wrap* X Y)) 4)
              B (bit-and (wrap* A Y) 255)
              C (wrap+ (wrap* B Y) 9)
              D (wrap- (wrap* C X) 11)
              E (shl (shr (wrap* D A) 3) 3)
              F (wrap- (wrap* E C) 70000)
              G (wrap- F 80000)
              H (usize.mul-high (wrap* F Y) (usize.of-halves 9 7))
              I (if (< G (wrap* H Y)) (usize.of 1) 2)
              J (if (< (wrap* H X) G) (usize.of 4) 8)
           (bit-xor A (wrap+ B (bit-xor C (wrap+ D (bit-xor E (wrap+ F G H (wrap* I J)))))))))
(define main {i32 --> i32}
  _ -> (if (and (= (minus 100 7) 79) (= (narrow 100 2) -104)
                (= (minus 1 1) (usize.of-halves 4294967295 4294967294))
                (below? 9 5) (not (below? 10 5)) (= (down 1000 5) 930)
                (= (far 50 40 30 20 10 5 2) 29)
                (= (usize.bits-float (floats (fl/ (float.from-i64 9) (float.from-i64 2)) (float.from-i64 2)))
                   (usize.of-halves 3223388160 0))
                (= (kept 74565 37) (usize.of-halves 240372665 3733222670)))
           42 1))
""")
    for target in TARGETS:
        image = build(root, target, source)
        if target != "linux-x86-64":
            # lsr x0,x0,#N, then mov REG,x0
            assert not re.search(rb"\x00\xfc[\x40-\x7f]\xd3.\x03\x00\xaa", image, re.S), target
        if target == NATIVE:
            execute(launch(root, "left-run", image), 42)


def loop_words(root):
    # A loop takes up to eight words in registers on ARM64 and permutes
    # them at each step. A rotation happens in the register that keeps it,
    # and one kind of word becomes another with no code between. A narrow
    # signed value still extends its sign, and a wide one is still cut.
    source = root / "loops.shen"
    source.write_text("""(define turn {usize --> i32 --> usize}
  X N -> (usize.bits-word.t (word.rotl (word.bits-usize X) N)))
(define six {usize --> usize --> usize --> usize --> usize --> usize --> usize}
  0 A B C D E -> (wrap+ A (wrap* B 2) (wrap* C 3) (wrap* D 5) (wrap* E 7))
  N A B C D E -> (six (wrap- N 1) B C D E (wrap+ A (wrap* N 3))))
(define seven {usize --> usize --> usize --> usize --> usize --> usize --> usize --> usize}
  0 A B C D E F ->
    (wrap- A (wrap+ (wrap* B 2) (wrap* C 3) (wrap* D 5) (wrap* E 7) (wrap* F 11)))
  N A B C D E F -> (seven (wrap- N 1) F A B C D (bit-xor E (wrap* N 9))))
(define eight {usize --> usize --> usize --> usize --> usize --> usize --> usize --> usize --> usize}
  A B C D E F G 0 ->
    (bit-xor A (bit-xor (turn B 3) (bit-xor (turn C 5) (bit-xor (turn D 9)
      (bit-xor (turn E 11) (bit-xor (turn F 13) (turn G 17)))))))
  A B C D E F G N ->
    (eight G A (wrap+ B C) D (turn E 7) (turn (wrap* F A) 1) (turn B 63) (wrap- N 1)))
(define spin {usize --> usize}
  X -> (let Y (wrap* X 2654435761)
            Z (turn Y 31)
            Low (usize.from-u32 (u32.truncate-usize Y))
            Byte (usize.from-u8 (u8.truncate-usize (shr Y 8)))
            Signed (usize.bits-i64 (i64.from-i32 (i32.truncate-usize Y)))
         (wrap+ (turn Z 55) (shr Low 5) (turn Y 33) (wrap* Byte 3) Signed)))
(define main {i32 --> i32}
  _ -> (if (and (= (six 5 1 2 3 4 5) 186)
                (= (seven 6 1 2 3 4 5 6) (usize.of-halves 4294967295 4294966421))
                (= (eight 3 5 7 11 13 17 19 4) (usize.of-halves 2147485312 254186133))
                (= (spin 4886718345) (usize.of-halves 200672329 465247222)))
           42 1))
""")
    for target in TARGETS:
        image = build(root, target, source)
        if target != "linux-x86-64":
            # ror x0,x0,#N, then mov REG,x0
            assert not re.search(rb"\x00.\xc0\x93.\x03\x00\xaa", image, re.S), target
        if target == NATIVE:
            execute(launch(root, "loops-run", image), 42)


def bare_leaves(root):
    # A function of one argument that calls nothing keeps no frame, even
    # with branches, bindings and a loop. Twelve words spill in one, and
    # the caller's own words survive. ARM64 loads a constant from its first
    # nonzero halfword on. Checked and narrow operations and divisions,
    # which use more registers, leave the argument alone. Each function has
    # two callers, since one with a single caller moves into it.
    source = root / "bare.shen"
    types = ["i8", "u8", "i16", "u16", "i32", "u32", "i64", "u64", "usize"]
    keep = "".join(f"""(define keep-{t} {{{t} --> {t}}}
  X -> (if (= (quot (* X 7) 7) X) (- (* X 3) (+ X (+ X (rem X 5)))) 0))
""" for t in types)
    kept = " ".join(f"(= (keep-{t} (keep-{t} ({t}.of 5))) 5)" for t in types)
    names = [f"V{k}" for k in range(1, 13)]
    words = " ".join(f"{v} (wrap+ (wrap* N {k}) {k})" for k, v in enumerate(names, 1))
    scaled = " ".join(f"(wrap* {v} {k})" for k, v in enumerate(names, 1))
    source.write_text(f"""(define many {{usize --> usize}}
  N -> (let {words}
         (if (= N 0) (wrap+ {" ".join(names)}) (bit-xor N (wrap+ {scaled})))))
(define settle {{usize --> usize}}
  N -> (let H (shr N 1)
         (if (<= N 1) N
             (if (= (bit-and N 1) 0) (settle H) (settle (wrap+ N H 1))))))
(define fall {{i32 --> i32}}
  X -> (if (> X 3) (fall (wrap- X 2)) (if (< X -3) (wrap- 0 X) X)))
(define high {{usize --> usize}}
  N -> (let H (usize.mul-high N N) (if (= H 1) (wrap+ (wrap* H 6) N) (wrap- N H))))
(define parts {{i64 --> i64}}
  X -> (wrap+ (i64.checked-quot 100 X) (wrap* 10 (i64.checked-rem 100 X)) X))
{keep}(define main {{i32 --> i32}}
  N -> (let One (settle 27)
            A (many 0)
            B (many (wrap+ One 4))
            C (settle (wrap+ A 1))
         (if (and (= A 78) (= B 3897) (= One 1) (= C 1)
                  (= (high (shl One 32)) 4294967302) (= (high 9) 9)
                  (= (parts 7) 41) (= (parts -3) -26) {kept}
                  (= (fall 10) 2) (= (fall -10) 10) (= (fall -3) -3)
                  (= (shl One 16) 65536) (= (shl One 32) 4294967296)
                  (= (wrap+ (shl One 48) (shl One 16)) 281474976776192)
                  (= (wrap+ (shl One 33) 7) 8589934599))
             42 1)))
""")
    for target in TARGETS:
        image = build(root, target, source)
        if target == "linux-x86-64":
            assert image.count(b"\x5f\xc3") == 1  # pop rdi; ret, in main
        else:
            # stp x0,x30,[sp,#N] with or without !, in main, and mov w0,#0 before a movk
            frames = [w for w, in struct.iter_unpack("<I", image[:len(image) & -4])
                      if w & 0xff407fff == 0xa9007be0]
            assert len(frames) == 1, (target, frames)
            assert not re.search(rb"\0\0\x80\x52[\x00\x20\x40\x60\x80\xa0\xc0\xe0].[\x80-\xff]\xf2", image, re.S), target
        if target == NATIVE:
            execute(launch(root, "bare-run", image), 42)


def adjustments(root):
    # The cursor and the accumulated value survive an occasional call.
    # Exercise narrowing, a high half and both sides of the imm8 limit.
    source = root / "adjustments.shen"
    source.write_text("""(define rare {usize --> usize --> usize}
  X 0 -> X
  X N -> (rare (wrap+ X 127) (wrap- N 1)))

(define rotate {usize --> usize --> usize --> usize --> usize --> usize --> usize --> usize}
  A B C D E F 0 -> (wrap+ (wrap* A 10) B C D E F)
  A B C D E F N ->
    (let R (if (= N 2) (rare C 1) C)
      (rotate B A R D E F (wrap- N 1))))

(define scan {usize --> usize --> usize}
  Sum I ->
    (if (= I 257)
        Sum
        (let Next (if (= I 128) (rare Sum 2) Sum)
          (scan (wrap+ Next 1) (wrap+ I 1)))))

(define main {i32 --> i32}
  _ ->
    (let X (usize.of-halves 1 5)
      (if (and (= (rotate 1 2 3 4 5 6 3) 166)
               (= (scan X 0) (usize.of-halves 1 516))
               (= (wrap+ X 0) X)
               (= (shl (shr X 3) 3) (usize.of-halves 1 0))
               (= (shl (shr X 31) 31) (usize.of-halves 1 0))
               (= (shl (usize.of 1) 61) (usize.of-halves 536870912 0))
               (= (wrap+ (usize.of-halves 4294967295 4294967295) 1) 0)
               (= (wrap* (usize.of-halves 1 1) (usize.of-halves 1 1))
                  (usize.of-halves 2 1))
               (= (shr (wrap+ (i8.of 127) 1) 3) -16)
               (= (rotr (usize.of 1) 1) (usize.of-halves 2147483648 0))
               (= (rotl X 0) X)
               (= (rotl X 31) (usize.of-halves 2147483650 2147483648))
               (= (rotl X 63) (usize.of-halves 2147483648 2147483650))
               (= (rotl (u32.of 5) 31) (u32.of 2147483650))
               (= (wrap- (wrap+ X 4095) 4095) X)
               (= (wrap+ X 4096) (usize.of-halves 1 4101))
               (= (bit-or X 3840) (usize.of-halves 1 3845))
               (= (bit-xor X 127) (usize.of-halves 1 122))
               (= (bit-and (u32.of 4095) 3840) 3840)
               (= (bit-or (u8.of 5) 128) 133)
               (= (bit-xor (i16.of -1) 255) -256)
               (= (bit-or (u16.of 1) 1290) 1291)
               (= (< (i32.of -1) 128) true)
               (> X 4095)
               (< (i16.of -1) 127)
               (>= (u16.of 4095) 4095)
               (= (wrap+ (i32.of -1) -1) -2)
               (= (wrap- X 127) (usize.of 4294967174))
               (= (wrap+ X 128) (usize.of-halves 1 133))
               (= (wrap+ (u8.of 250) 127) 121)
               (= (wrap- (i16.of -32768) 1) 32767)
               (= (wrap+ (i32.of 2147483647) 1) -2147483648))
          42 1)))
""")
    execute(compile_native(root, source), 42)


def pressure(root):
    # Eight distinct words survive a call and three nested scratch scopes.
    # The tagged argument and original slice must survive every back edge.
    source = root / "pressure.shen"
    source.write_text("""(record cell (x : i32))

(define rotate {i32 --> i32 --> i32}
  X 0 -> X
  X K -> (rotate (wrap+ X K) (wrap- K 1)))

(define finish {(result.t (i32 * i32)) --> i32}
  (:ok N) -> N
  (:err E) -> (wrap- 0 E))

(define again {i32 --> (slice u8) --> (result.t (i32 * i32)) --> i32 --> i32}
  X Input Tag K ->
    (if (= K 0)
        (wrap+ X (finish Tag))
        (let A (wrap+ X 1) B (wrap+ X 2) C (wrap+ X 3) D (wrap+ X 4)
             E (wrap+ X 5) F (wrap+ X 6) G (wrap+ X 7) H (wrap+ X 8)
             Y (let S (stack-bytes 17)
                    W (stack-i32 9)
                    P (stack-record cell)
                    _ (put-byte S 16 (u8.of 13))
                    _ (put-i32 W 8 (rotate X 3))
                    _ (cell.x-> P (at W 8))
                 (if (< 1 (length Input))
                     (wrap+ (cell.x P) (i32.from-u8 (at S 16))
                            (i32.from-u8 (at Input 1)))
                     0))
             Z (wrap+ Y A (wrap* B 2) (wrap* C 3) (wrap* D 4)
                        (wrap* E 5) (wrap* F 6) (wrap* G 7) (wrap* H 8))
          (again Z Input Tag (wrap- K 1)))))

(define main {i32 --> i32}
  N -> (again N (bytes "AZ") (if (= N 1) (ok 17) (err 29)) 100001))
""")
    exe = compile_native(root, source)
    for n, offset in ((1, 17), (2, -29)):
        x = n
        # 37 = 1 + sum(1..8), 204 = sum of their squares.
        for _ in range(100001):
            x = (37 * x + 204 + 6 + 13 + ord("Z")) & 255
        execute(exe, (x + offset) & 255, *(["extra"] * (n - 1)))


def stack_slots(root):
    # Final aggregate padding and two live scratch bindings place the
    # incoming slice at slots 31 and 32, across ARM64's paired load limit.
    source = root / "slots.shen"
    source.write_text("""(define first-byte {(slice u8) --> i32}
  B -> (if (< 0 (length B)) (i32.from-u8 (at B 0)) 0))

(define nested {i32 --> (slice u8) --> i32}
  N B -> (let A (stack-bytes 256)
           (if (= N 1)
               (let W (stack-i32 48) (first-byte B))
               (let W (stack-i32 52) (first-byte B)))))

(define main {i32 --> i32}
  N -> (wrap+ (nested N (bytes "A")) (nested N (bytes "B"))))
""")
    exe = compile_native(root, source)
    execute(exe, 131)
    execute(exe, 131, "extra")


def frequent(root):
    # More than sixteen calls to a tiny wrapper. Each operand runs
    # once even though the nested leaf reverses them.
    source = root / "frequent.shen"
    calls = " ".join(["(reverse-diff (tick N) (tick N))"] * 20)
    source.write_text("""(static state (count : i32 0))
(define tick {i32 --> i32}
  N -> (do (state.count-> (wrap+ (state.count) N))
           (state.count)))
(define diff {i32 --> i32 --> i32}
  X Y -> (wrap- X Y))
(define reverse-diff {i32 --> i32 --> i32}
  X Y -> (diff Y X))
(define main {i32 --> i32}
  N -> (wrap+ """ + calls + """ (state.count)))
""")
    execute(compile_native(root, source), 60)


def wrappers(root):
    # A composed leaf may reorder, repeat or drop formals. Actuals
    # with effects still run once each, in written order.
    source = root / "wrappers.shen"
    source.write_text("""(static state (digits : i32 0))
(define mark {i32 --> i32}
  X -> (do (state.digits-> (wrap+ (wrap* (state.digits) 10) X)) X))
(define diff {i32 --> i32 --> i32}
  X Y -> (wrap- X Y))
(define swap {i32 --> i32 --> i32}
  X Y -> (diff Y X))
(define twice {i32 --> i32 --> i32}
  X Y -> (diff X X))
(define again {i32 --> i32 --> i32}
  X Y -> (swap Y X))
(define main {i32 --> i32}
  N -> (if (and (= (swap (mark 1) (mark 2)) 1)
                (= (twice (mark 3) (mark 4)) 0)
                (= (state.digits) 1234)
                (= (again 45 3) 42)
                (= (twice N N) 0)
                (= (swap N 43) 42))
           42 1))
""")
    execute(compile_native(root, source), 42)


def register_calls(root):
    # Stage the earlier words across a nested call. The base arm uses
    # an inline helper and must return instead of taking the back edge.
    # A loop without calls rotates its five arguments in registers.
    source = root / "registers.shen"
    source.write_text("""(define score {usize --> usize --> usize}
  X Y -> (wrap+ (wrap* X 10) Y))
(define rotate {usize --> usize --> usize --> usize --> usize}
  X Y Z N -> (if (= N 0) (score X Y)
                 (rotate Y Z X (wrap- N 1))))
(define across {usize --> usize --> usize --> usize --> usize}
  X Y Z N ->
    (let R (rotate X Y Z N)
      (if (= N 0) (wrap+ R Z) (across Y Z X (wrap- N 1)))))
(define five {usize --> usize --> usize --> usize --> usize --> usize}
  A B C D E -> (wrap+ A (across B C D E) E))
(define spin {usize --> usize --> usize --> usize --> usize --> usize}
  A B C D N -> (if (= N 0) (score (score (score A B) C) D)
                   (spin B C D A (wrap- N 1))))
(define main {i32 --> i32}
  _ -> (if (and (= (spin 1 2 3 4 0) 1234) (= (spin 1 2 3 4 5) 2341)
                (= (five 3 1 4 2 (rotate 0 1 0 0)) 47)
                (= (five 1 1 4 2 2) 28)
                (= (across 1 4 2 (rotate 0 1 0 0)) 43)
                (= (across 1 4 2 2) 25)
                (= (rotate 1 4 2 (rotate 0 1 0 0)) 42)
                (= (rotate 1 4 2 2) 21)) 42 0))
""")
    execute(compile_native(root, source), 42)


def leaves(root):
    # 65535 fits the direct tag projection. 65536 requires the full body.
    source = root / "leaves.shen"
    source.write_text("""(define between {i32 --> i32 --> i32 --> boolean}
  X Lo Hi -> (if (< X Lo) false (<= X Hi)))

(define lim {(result.t (i32 * usize)) --> usize}
  (:ok P) -> P
  (:err _) -> 65535)
(define excess {(result.t (i32 * usize)) --> usize}
  (:ok P) -> P
  (:err _) -> 65536)
(define bump {usize --> usize}
  N -> (usize.wrap+ N 1))
(define main {i32 --> i32}
  N -> (if (between N 2 1) 2
           (if (and (between N 1 1)
                    (= (lim (err 42)) (usize.of 65535))
                    (= (excess (err 42)) (usize.of 65536))
                    (= (lim (ok (bump 2))) (usize.of 3))
                    (= (excess (ok (bump 3))) (usize.of 4)))
              42 1)))
""")
    execute(compile_native(root, source), 42)


def sibling_tail_calls(root):
    # Leaf register-call functions tail-calling other register-call functions:
    # argument permutations, overlapping source/destination registers,
    # cross-arity calls, entry-guard x0 clobbering, and high register pressure
    # with both callee-saved registers and stack spills. A dead self-tail-call
    # keeps each helper acyclic-false so inline.shen cannot inline it away.
    source = root / "sibling-tail.shen"
    source.write_text(r"""(define mix {usize --> usize --> usize}
  X Y -> (let U (wrap* (bit-xor X (shr Y 3)) (usize.of-halves 2654435761 2246822519))
              V (wrap+ (bit-xor U (shr U 17)) (wrap* Y 131))
           (bit-xor V (shr V 13))))

(define sink2 {usize --> usize --> usize}
  A B -> (if (= A 999999) (sink2 (wrap- A 1) B)
             (wrap+ (wrap* A 1009) (wrap* B 17) (bit-and (mix A B) 255))))

(define sink3 {usize --> usize --> usize --> usize}
  A B C -> (if (= A 999999) (sink3 (wrap- A 1) B C)
               (wrap+ (wrap* A 10007) (wrap* B 101) (wrap* C 3)
                      (bit-and (mix (wrap+ A B) C) 255))))

(define sink4 {usize --> usize --> usize --> usize --> usize}
  A B C D -> (if (= A 999999) (sink4 (wrap- A 1) B C D)
                 (wrap+ (wrap* A 100003) (wrap* B 1009) (wrap* C 17) D
                        (bit-and (mix (wrap+ A B) (wrap+ C D)) 255))))

(define id2 {usize --> usize --> usize}
  A B -> (if (> B 10) (sink2 A B)
             (if (= A 999999) (id2 (wrap- A 1) B) (wrap+ A B))))

(define clobber-entry2 {usize --> usize --> usize}
  A B -> (if (= (wrap+ A 1) 0) (sink2 A B)
             (if (= A 999999) (clobber-entry2 (wrap- A 1) B) (wrap+ A B))))

(define swap2 {usize --> usize --> usize}
  A B -> (if (= A 999999) (swap2 (wrap- A 1) B) (sink2 B A)))

(define dup2 {usize --> usize --> usize}
  A B -> (cases (= A 999999) (dup2 (wrap- A 1) B) (= B 0) (sink2 A A) true (sink2 B B)))

(define const2 {usize --> usize --> usize}
  A B -> (cases (= A 999999) (const2 (wrap- A 1) B) (= B 0) (sink2 77 B) true (sink2 A 88)))

(define swap3-ab {usize --> usize --> usize --> usize}
  A B C -> (if (= A 999999) (swap3-ab (wrap- A 1) B C) (sink3 B A C)))

(define rot3-left {usize --> usize --> usize --> usize}
  A B C -> (if (= A 999999) (rot3-left (wrap- A 1) B C) (sink3 B C A)))

(define rot3-right {usize --> usize --> usize --> usize}
  A B C -> (if (= A 999999) (rot3-right (wrap- A 1) B C) (sink3 C A B)))

(define expr3-overlap {usize --> usize --> usize --> usize}
  A B C -> (if (= A 999999) (expr3-overlap (wrap- A 1) B C) (sink3 B (wrap+ A 5) C)))

(define mulhigh3 {usize --> usize --> usize --> usize}
  A B C -> (if (= A 999999) (mulhigh3 (wrap- A 1) B C)
               (sink3 (usize.mul-high A B) (wrap+ B C) (bit-xor A C))))

(define rev4 {usize --> usize --> usize --> usize --> usize}
  A B C D -> (if (= A 999999) (rev4 (wrap- A 1) B C D) (sink4 D C B A)))

(define rot4 {usize --> usize --> usize --> usize --> usize}
  A B C D -> (if (= A 999999) (rot4 (wrap- A 1) B C D) (sink4 B C D A)))

(define swap4-mid {usize --> usize --> usize --> usize --> usize}
  A B C D -> (if (= A 999999) (swap4-mid (wrap- A 1) B C D) (sink4 A C B D)))

(define grow2to4 {usize --> usize --> usize}
  A B -> (if (= A 999999) (grow2to4 (wrap- A 1) B) (sink4 B A (wrap+ A B) (wrap- A B))))

(define shrink4to2 {usize --> usize --> usize --> usize --> usize}
  A B C D -> (cases (= A 999999) (shrink4to2 (wrap- A 1) B C D)
                    (= D 0) (sink2 B C)
                    true (sink2 C D)))

(define unary1to3 {usize --> usize}
  A -> (if (= A 999999) (unary1to3 (wrap- A 1)) (sink3 A (wrap+ A 1) (wrap+ A 2))))

(define pressure-tail {usize --> usize --> usize --> usize}
  A B C ->
    (let L0 (wrap+ A 1)
         L1 (wrap+ B 2)
         L2 (wrap+ C 3)
         L3 (wrap+ L0 L1)
         L4 (wrap+ L1 L2)
         L5 (wrap+ L2 L0)
         L6 (bit-xor L3 L4)
         L7 (bit-xor L4 L5)
         L8 (wrap* L5 3)
         L9 (wrap+ L6 L7)
         L10 (wrap+ L7 L8)
         L11 (wrap+ L8 L0)
         S0 (wrap+ L0 L1 L2 L3)
         S1 (wrap+ L4 L5 L6 L7)
         S2 (wrap+ L8 L9 L10 L11)
      (if (= A 999999) (pressure-tail (wrap- A 1) B C)
          (sink4 S2 S0 S1 (wrap+ L0 L6 L11)))))

(define pressure-branch {usize --> usize --> usize}
  A B ->
    (let L0 (wrap+ A 3)
         L1 (wrap+ B 5)
         L2 (wrap+ L0 L1)
         L3 (bit-xor L0 L2)
         L4 (wrap+ L1 L3)
         L5 (wrap+ L2 L4)
         L6 (wrap+ L3 L5)
         L7 (wrap+ L4 L6)
         L8 (wrap+ L5 L7)
         L9 (wrap+ L6 L8)
         Sum (wrap+ L0 L1 L2 L3 L4 L5 L6 L7 L8 L9)
      (cases (= A 999999) (pressure-branch (wrap- A 1) B)
             (> B 5) (sink2 Sum (wrap+ L0 L9))
             true (sink2 L9 Sum))))

(define branch-last-arg {usize --> usize --> usize}
  A B -> (if (= A 999999) (branch-last-arg (wrap- A 1) B)
             (sink2 A (if (= B 0) (wrap+ A 1) (wrap+ A 2)))))

(define main {i32 --> i32}
  N ->
    (let K (usize.from-u32 (u32.bits-i32 N))
         Guard1 (wrap+ K 111)
         Guard2 (wrap+ K 222)
         Guard3 (wrap+ K 333)
         Z (wrap- K 1)
         Ok (and (= (id2 (wrap+ K 8) (wrap+ K 19)) (sink2 9 20))
                 (= (id2 (wrap+ K 8) (wrap+ K 4)) 14)
                 (= (clobber-entry2 (wrap- Z 1) (wrap+ K 24)) (sink2 (wrap- (usize.of 0) 1) 25))
                 (= (clobber-entry2 (wrap+ K 7) (wrap+ K 24)) 33)
                 (= (swap2 (wrap+ K 10) (wrap+ K 28)) (sink2 29 11))
                 (= (dup2 (wrap+ K 12) Z) (sink2 13 13))
                 (= (dup2 (wrap+ K 12) (wrap+ K 18)) (sink2 19 19))
                 (= (const2 (wrap+ K 16) Z) (sink2 77 0))
                 (= (const2 (wrap+ K 16) (wrap+ K 2)) (sink2 17 88))
                 (= (swap3-ab (wrap+ K 9) (wrap+ K 19) (wrap+ K 29)) (sink3 20 10 30))
                 (= (rot3-left (wrap+ K 9) (wrap+ K 19) (wrap+ K 29)) (sink3 20 30 10))
                 (= (rot3-right (wrap+ K 9) (wrap+ K 19) (wrap+ K 29)) (sink3 30 10 20))
                 (= (expr3-overlap (wrap+ K 9) (wrap+ K 19) (wrap+ K 29)) (sink3 20 15 30))
                 (= (mulhigh3 (usize.of-halves 3 7) (usize.of-halves 5 11) (wrap+ K 18))
                    (sink3 (usize.mul-high (usize.of-halves 3 7) (usize.of-halves 5 11))
                           (wrap+ (usize.of-halves 5 11) 19)
                           (bit-xor (usize.of-halves 3 7) 19)))
                 (= (rev4 (wrap+ K 2) (wrap+ K 6) (wrap+ K 10) (wrap+ K 16)) (sink4 17 11 7 3))
                 (= (rot4 (wrap+ K 2) (wrap+ K 6) (wrap+ K 10) (wrap+ K 16)) (sink4 7 11 17 3))
                 (= (swap4-mid (wrap+ K 2) (wrap+ K 6) (wrap+ K 10) (wrap+ K 16)) (sink4 3 11 7 17))
                 (= (grow2to4 (wrap+ K 22) (wrap+ K 4)) (sink4 5 23 28 18))
                 (= (shrink4to2 (wrap+ K 2) (wrap+ K 6) (wrap+ K 10) Z) (sink2 7 11))
                 (= (shrink4to2 (wrap+ K 2) (wrap+ K 6) (wrap+ K 10) (wrap+ K 18)) (sink2 11 19))
                 (= (unary1to3 (wrap+ K 30)) (sink3 31 32 33))
                 (= (pressure-tail (wrap+ K 3) (wrap+ K 8) (wrap+ K 14))
                    (sink4 245 50 75 92))
                 (= (pressure-branch (wrap+ K 3) (wrap+ K 6)) (sink2 694 232))
                 (= (pressure-branch (wrap+ K 3) (wrap+ K 1)) (sink2 124 386))
                 (= (branch-last-arg (wrap+ K 10) Z) (sink2 11 12))
                 (= (branch-last-arg (wrap+ K 10) (wrap+ K 2)) (sink2 11 13)))
      (if (and Ok (= Guard1 (wrap+ K 111)) (= Guard2 (wrap+ K 222)) (= Guard3 (wrap+ K 333)))
          42 1)))
""")
    for target in TARGETS:
        dest = root / f"sibling-tail-{target}"
        report = host(NEW, "compile.shen", "--report", target, source, dest).decode()
        for name in ("sink2", "sink3", "sink4", "id2", "clobber-entry2", "swap3-ab",
                     "rot3-left", "expr3-overlap", "rev4", "pressure-tail", "pressure-branch",
                     "branch-last-arg"):
            assert f" {name}\n" in report, (target, name)
        if target == NATIVE:
            execute(launch(root, "sibling-tail", dest.read_bytes()), 42)


def direct_narrow_loads(root):
    # Direct 1-byte and 4-byte loads folded with +/- offsets must use
    # unscaled LDUR/LDURB on ARM64 for unaligned or negative offsets and
    # preserve base registers across x10, register params and locals.
    ascii_data = b"0123456789ABCDEF"
    w32 = [struct.unpack_from("<I", ascii_data, i)[0] for i in range(8)]
    b8 = [ascii_data[i] for i in range(8)]
    w32_neg = [struct.unpack_from("<I", ascii_data, 8 - i)[0] for i in range(1, 8)]
    b8_neg = [ascii_data[8 - i] for i in range(1, 8)]
    w64_off1 = struct.unpack_from("<Q", ascii_data, 1)[0]
    w64_hi, w64_lo = w64_off1 >> 32, w64_off1 & 0xFFFFFFFF
    bswap_val = struct.unpack_from(">Q", ascii_data, 0)[0]
    bs_hi, bs_lo = bswap_val >> 32, bswap_val & 0xFFFFFFFF

    def body_for(header, sig):
        checks = []
        for i in range(8):
            checks.append(f"(= (load32-x10-{i} P) {w32[i]})")
            checks.append(f"(= (load8-x10-{i} P) {b8[i]})")
            checks.append(f"(= (load32-reg-{i} P 1) {w32[i]})")
            checks.append(f"(= (load32-local-{i} P Z) {w32[i]})")
        for idx, off in enumerate(range(1, 8)):
            checks.append(f"(= (load32-neg-{off} Q) {w32_neg[idx]})")
            checks.append(f"(= (load8-neg-{off} Q) {b8_neg[idx]})")
        checks.append(f"(= (load32-pair P) {(w32[1] + w32[2] + w32[3] + w32[5] + w32[6] + w32[7]) & 0xFFFFFFFFFFFFFFFF})")
        checks.append(f"(= (load64-off1 P) (usize.of-halves {w64_hi} {w64_lo}))")
        checks.append(f"(= (bswap-and-shift P) (bit-xor (usize.of-halves {bs_hi} {bs_lo}) (shr (usize.of-halves {bs_hi} {bs_lo}) 13)))")

        defs = [header]
        for i in range(8):
            addr = "P" if i == 0 else f"(wrap+ P {i})"
            laddr = "Base" if i == 0 else f"(wrap+ Base {i})"
            defs.append(
                f"(define load32-x10-{i} {{usize --> usize}}\n"
                f"  P -> (if (= P 999999) (load32-x10-{i} (wrap- P 1)) (vm.load32 {addr})))"
            )
            defs.append(
                f"(define load8-x10-{i} {{usize --> usize}}\n"
                f"  P -> (if (= P 999999) (load8-x10-{i} (wrap- P 1)) (vm.load-byte {addr})))"
            )
            defs.append(
                f"(define load32-reg-{i} {{usize --> usize --> usize}}\n"
                f"  P K -> (if (= K 999999) (load32-reg-{i} P (wrap- K 1)) (vm.load32 {addr})))"
            )
            defs.append(
                f"(define load32-local-{i} {{usize --> usize --> usize}}\n"
                f"  P K -> (if (= K 999999) (load32-local-{i} P (wrap- K 1))\n"
                f"           (let Base (wrap+ P K)\n"
                f"                V (vm.load32 {laddr})\n"
                f"             V)))"
            )
        for off in range(1, 8):
            defs.append(
                f"(define load32-neg-{off} {{usize --> usize}}\n"
                f"  Q -> (if (= Q 999999) (load32-neg-{off} (wrap- Q 1)) (vm.load32 (wrap- Q {off}))))"
            )
            defs.append(
                f"(define load8-neg-{off} {{usize --> usize}}\n"
                f"  Q -> (if (= Q 999999) (load8-neg-{off} (wrap- Q 1)) (vm.load-byte (wrap- Q {off}))))"
            )
        defs.append(
            "(define load32-pair {usize --> usize}\n"
            "  P -> (if (= P 999999) (load32-pair (wrap- P 1))\n"
            "           (let A (vm.load32 (wrap+ P 1))\n"
            "                B (vm.load32 (wrap+ P 2))\n"
            "                C (vm.load32 (wrap+ P 3))\n"
            "                D (vm.load32 (wrap+ P 5))\n"
            "                E (vm.load32 (wrap+ P 6))\n"
            "                F (vm.load32 (wrap+ P 7))\n"
            "             (wrap+ A B C D E F))))"
        )
        defs.append(
            "(define load64-off1 {usize --> usize}\n"
            "  P -> (if (= P 999999) (load64-off1 (wrap- P 1)) (vm.load (wrap+ P 1) 0)))"
        )
        defs.append(
            "(define bswap-and-shift {usize --> usize}\n"
            "  P -> (if (= P 999999) (bswap-and-shift (wrap- P 1))\n"
            "           (let X (usize.bswap (vm.load P 0))\n"
            "             (bit-xor X (shr X 13)))))"
        )
        defs.append(
            f"(define main {sig} ->\n"
            f'  (let P (vm.address (bytes "{ascii_data.decode()}"))\n'
            f"       Q (wrap+ P 8)\n"
            f"       Z (usize.of 0)\n"
            f"    (if (and {' '.join(checks)}) 42 1)))"
        )
        return "\n\n".join(defs) + "\n"

    for target in TARGETS:
        mac = target == "macos-arm64"
        os_name = "macos" if mac else "linux"
        sig = "{i32 --> i32} _" if mac else "{i32 --> usize --> i32} _ _"
        src = root / f"narrow-loads-{target}.shen"
        dest = root / f"narrow-loads-{target}"
        src.write_text(body_for(f"({os_name} vm-memory)", sig))
        args = ("macos.shen", "--unsafe", "--report") if mac else ("compile.shen", "--unsafe", "--report", target)
        report = host(NEW, *args, src, dest).decode()
        for name in ("load32-x10-1", "load32-x10-3", "load32-neg-1", "load8-neg-3", "load32-pair", "bswap-and-shift"):
            assert f" {name}\n" in report, (target, name)
        if target == NATIVE:
            execute(launch(root, f"narrow-loads-{target}", dest.read_bytes()), 42)
            if mac:
                dis = subprocess.run(["objdump", "-d", str(dest)], capture_output=True, text=True, check=True).stdout
                assert "x18" not in dis, "corrupted base register x18 in ARM64 narrow load"
                assert "ldur\tw0, [x10, #0x1]" in dis or "ldur\tw0, [x10, #1]" in dis, dis
                assert "ldur\tw0, [x10, #-0x1]" in dis or "ldur\tw0, [x10, #-1]" in dis, dis
                assert "ldurb\tw0, [x10, #-0x1]" in dis or "ldurb\tw0, [x10, #-1]" in dis, dis


def guest(root):
    if NATIVE == "macos-arm64":
        return
    # linux.jit must still release its mapping if the guest overwrites
    # the first preserved register (x19 or r12) before returning 42.
    code = bytes.fromhex("330080d2 400580d2 c0035fd6" if NATIVE == "linux-arm64"
                         else "41bc01000000 b82a000000 c3")
    body = f"(usize.of {len(code)})"
    for i, value in reversed(list(enumerate(code))):
        body = f"(if (< {i} (length B)) (do (put-byte B {i} {value}) {body}) 0)"
    source = root / "guest.shen"
    source.write_text(f"""(linux jit)
(define answer {{(span u8) --> usize}}
  B -> {body})

(define main {{i32 --> usize --> i32}}
  Count Page -> (linux.jit Page (fn answer)))
""")
    execute(compile_native(root, source, "--unsafe"), 42)


def effects(root):
    source = root / "effects.shen"
    # The actual must write before the callee reads the same slot.
    # Keep three computed words live across the output operation.
    source.write_text("""(static-array slots i32 4)

(define combine {i32 --> i32 --> i32}
  X Y -> (let X (wrap+ X Y) (wrap* X 2)))

(define low {i32 --> i32}
  X -> (bit-and (wrap+ X 1) 15))

(define bump {i32 --> i32}
  N -> (slots-> 2 (wrap+ (slots 2) N)))

(define pick {i32 --> i32 --> i32}
  X Y -> (if (= X 1) (wrap+ X X) Y))

(define read-after {i32 --> i32}
  X -> (wrap+ (slots (bit-and (usize.of 1) 3)) X))

(define main {i32 --> i32}
  N -> (let First (pick (bump 1) (bump 2))
            Second (pick (bump 4) (bump 8))
            Total (slots 2)
            _ (slots-> 2 0)
         (if (and (= First 2) (= Second 15) (= Total 15)
                  (= (read-after (slots-> 1 21)) 42)
                  (= (low (bump N)) (wrap+ N 1))
                  (= (slots 2) N)
                  (let X (i32.of 11)
                    (= (combine (bump 1) (wrap+ X (slots 2)))
                       (wrap+ 26 (wrap* N 4)))))
             (let A (wrap+ N 10)
                  B (wrap+ N 13)
                  C (wrap+ N 16)
               (do (write-bytes 1 "ok") (wrap+ A (wrap+ B C))))
             0)))
""")
    exe = compile_native(root, source)
    for args, expected in (([], 42), (["extra"], 45)):
        result = subprocess.run([exe, *args], capture_output=True, timeout=5)
        assert (result.returncode, result.stdout, result.stderr) == (expected, b"ok", b""), result


if __name__ == "__main__":
    run()
