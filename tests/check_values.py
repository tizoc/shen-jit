"""Run tools/check-values.shen on each runtime built from src/runtime, then on copies with planted mistakes.

It must report nothing for the first, and each mistake."""
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

SHEN = Path(sys.argv[1] if len(sys.argv) > 1 else "build/shen-jit").absolute()
IDENTITY = Path("build/shen0-image.id").absolute()

TARGETS = ["linux-arm64", "linux-x86-64", "macos-arm64", "windows-x86-64"]
ROLES = ["builder", "runner", "embedded", "library"]
RUNTIMES = [(target, role) for target in TARGETS for role in ROLES]
RUNTIMES += [(target, role) for target in TARGETS[:2] for role in ("static", "static-runner")]

# The header again, after a plant that opens another namespace.
DICT = Path("src/runtime/primitives/dict.shen0").read_text().split("\n\n", 1)[0] + "\n"

# What is wrong, the file, its text, what replaces it and part of the report.
PLANTS = [
    # Read before a collection and used after it.
    ("a value read before the allocation", "primitives/dict",
     "(let P (heap.alloc VM 4)\n                    D (primitives.arg VM 0)",
     "(let D (primitives.arg VM 0)\n                    P (heap.alloc VM 4)",
     "dict.insert passes data.get 1 a value read before a collection"),
    ("an argument stored instead of its root", "core/objects",
     "(do (vm.store A 0 (vm.load Roots 0))", "(do (vm.store A 0 X)", "objects.pair X was read before a collection"),
    ("a parameter instead of the state's copy", "core/runtime",
     "(vm.store A #exc.message (state.exception VM))", "(vm.store A #exc.message Message)",
     "runtime.raise-root Message was read before a collection"),
    ("a list read before a child is built", "program/install",
     "(encode L (nth (vm.load (loader.roots L) 0) 5))", "(encode L (nth Form 5))",
     "install.construct passes install.nth 1 a value read before a collection"),
    ("an address inside an object", "primitives/dict",
     "(copy (data.get (primitives.arg VM 0) #table.buckets) 1", "(copy B 1",
     "dict.snapshot passes dict.copy 1 a value read before a collection"),
    ("an earlier operand", "primitives/primitives",
     "      #prim.cons -> (cons VM)\n",
     "      #prim.cons -> (do (vm.store (value.ptr A) 0 (cons VM)) A)\n",
     "primitives.invoke A was read before a collection"),
    ("an address read before room is made", "core/heap",
     "    (if (or (room? VM N) (collect VM N))\n        (let A (state.hp VM)\n"
     "          (do (state.hp-> VM (after A N)) A))\n        0))",
     "    (let A (state.hp VM)\n      (if (or (room? VM N) (collect VM N))\n"
     "          (do (state.hp-> VM (after A N)) A)\n          0)))",
     "heap.alloc returns a value read before a collection"),
    ("a value compared after a collection", "concurrency/isolates",
     "(not (and (value.fix? Op) (<= Op (value.fix #isolate.since))))",
     "(and (heap.collect VM 0) (= Op (primitives.arg VM 1)))",
     "isolates.invoke compares a word that a collection may have moved"),
    ("a value in the embedding interface", "embed",
     "(and (= (value.tag Key) #tag.symbol)\n                         (objects.set VM Key (vm.load R 0)))",
     "(let Roots (vm.load R 0) _ (objects.string (state.base VM) (bytes \"\"))\n"
     "                      (objects.set VM Key Roots))",
     "embed.modules passes objects.set 3 a value read before a collection"),
    # Kept in work memory or a record across a collection.
    ("a plan kept across a collection", "core/promote",
     "         _ (storage.publish VM #space.mapping 0)\n         _ (plan.vm->", "         _ (plan.vm->",
     "read before a collection"),
    ("arguments for C that have moved", "ffi/foreign",
     "(if (args (state.base VM) (foreign.desc.base D) 0 N 0 0)",
     "(if (let _ (args (state.base VM) (foreign.desc.base D) 0 N 0 0) true)",
     "gives C work memory with values that have moved"),
    # Stored where the collector does not look.
    ("a value in a queue outside the heap", "concurrency/channels",
     "(> (push VM C F) 0)", "(> (push VM C Value) 0)", "channels.push stores"),
    ("a value in a static field", "primitives/dict",
     "(record hash-state (budget : usize))\n",
     "(record hash-state (budget : usize))\n(pre.record kept (word usize 0))\n"
     "(define misplaced {value --> usize}\n  V -> (pre.put kept word V))\n",
     "dict.misplaced stores V, a value, in a static field"),
    ("code in an area of numbers", "core/heap",
     "(let A (storage.address VM #space.natives I)\n             (do",
     "(let A (storage.address VM #space.bodies I)\n             (do", "heap.native stores Code, a value"),
    ("a value in the second word of a permanent object", "program/image",
     "(vm.store Dest I (storage.promoted V))", "(vm.store Dest 1 V)", "image.fields stores a value in a fixed object"),
    ("a value in a permanent object", "program/image",
     "(vm.store Dest I (storage.promoted V))", "(vm.store Dest I V)", "image.fields stores a value in a fixed object"),
    ("a value that may move in permanent data", "concurrency/isolates",
     "(if (and (value.pointer? Value) (not (storage.permanent? VM (value.ptr Value))))\n"
     "                     #vm.cleared Value)", "Value", "isolates.constant stores Value, a value"),
    # Names that say otherwise.
    ("a value in a number's field", "program/install",
     "_ (loader.children-> L Children)\n",
     "_ (loader.children-> L Children)\n               _ (loader.used-> L Form)\n",
     "install.construct stores a value in a field without its name"),
    ("a value in a handle field", "program/install",
     "_ (loader.children-> L Children)\n",
     "_ (loader.children-> L Children)\n               _ (loader.vm-> L (state.make Form))\n",
     "install.construct stores a value in a field without its name"),
    ("the heap pointer through an imported handle in a record", "program/install",
     "_ (loader.children-> L Children)\n",
     "_ (loader.children-> L Children)\n               _ (loader.used-> L (state.hp (loader.vm L)))\n",
     "install.construct stores a value in a field without its name"),
    ("a value following an indexed state handle", "core/storage",
     "(layout state words\n",
     "(define misplaced {(handle state) --> i32}\n"
     "  V -> (state.limit-> V (state.hp (state.parent V))))\n"
     "(layout state words (parent 5 : (handle state))\n",
     "storage.misplaced stores a value in a field without its name"),
    ("a value in a record that shares its short name", "primitives/dict",
     "(record hash-state (budget : usize))\n",
     "(record hash-state (budget : usize))\n"
     "(define misplaced {(ref hash-state) --> (handle state) --> usize}\n"
     "  H VM -> (hash-state.budget-> H (state.hp VM)))\n"
     "(namespace other)\n(record hash-state (kept : value))\n" + DICT,
     "dict.misplaced stores a value in a field without its name"),
    ("a value under a signature without its name", "primitives/dict",
     "(define insert {(handle state) --> value -->", "(define insert {(handle state) --> usize -->",
     "passes dict.insert 2 a value without its name"),
    ("a movable result under signature labels", "core/objects",
     "(define pair {(handle state) --> value --> value --> value}",
     "(define pair {(handle state) --> First : value --> value --> Result : fixed}",
     "objects.pair returns as fixed a word that may move"),
    ("a movable constant in machine code", "jit/arithmetic",
     "(or (= (value.tag V) #tag.special) (= (value.tag V) #tag.symbol)) V 0)",
     "(or (= (value.tag V) #tag.special) (= (value.tag V) #tag.pair)) V 0)",
     "arithmetic.identity returns as fixed a word that may move"),
    ("a hash of an address that moves", "primitives/dict",
     "true (mix (if (= Tag #tag.proc) (usize.of 80) Head))", "true (mix Head)",
     "dict.list passes dict.mix 1 a value without its name"),
    ("a store through the tag", "primitives/data", "(vm.store (value.ptr A) I", "(vm.store A I",
     "data.address uses as an address with its tag A"),
    ("a header read through the tag", "primitives/dict",
     "Header (vm.load P 0)\n                            T (value.type Header)",
     "Header (vm.load X 0)\n                            T (value.type Header)",
     "dict.value uses as an address with its tag X"),
    # Roots and failures.
    ("a window closed before the allocation", "primitives/data",
     "R (with-roots VM I 1 (objects.new VM #type.string Size))",
     "R (objects.new VM #type.string Size)",
     "message.exception reads a root after its window closed"),
    ("a failed allocation used", "primitives/primitives",
     "          (if (= A 0) (objects.oom VM)\n              (do (vm.store A 0 (arg VM 0))\n"
     "                  (vm.store A 1 (arg VM 1))\n                  (bit-or A #tag.pair)))))",
     "          (do (vm.store A 0 (arg VM 0))\n                  (vm.store A 1 (arg VM 1))\n"
     "                  (bit-or A #tag.pair))))",
     "primitives.cons uses as an object a failure's value, A"),
    ("an ignored failure", "launch",
     "(if (and (save.global VM (bytes \"*hush*\") (vm.load R 0))",
     "(if (and (or (save.global VM (bytes \"*hush*\") (vm.load R 0)) true)",
     "launch.run passes save.global 3 a value read before a collection"),
    ("a failure taken for a success", "launch",
     "(= (io.with-arg (i32.of 0) (arg VM)) 0)", "(= (io.with-arg (i32.of 0) (arg VM)) 1)",
     "launch.args loses a failure"),
    ("an error left behind a status", "embed",
     "(do (state.exception-> VM #vm.nil) #status.memory)", "#status.memory", "embed.initialize loses a failure"),
]


def check(root, target, role):
    result = subprocess.run([SHEN, "script", "tools/shen0/runtime.shen", "--check-values", target, role, IDENTITY],
                            cwd=root, capture_output=True, text=True, timeout=60,
                            env=dict(os.environ, SHEN_JIT_PATH="lib", SHEN_JIT_MAX_HEAP="1G"))
    return result.returncode, result.stdout, result.stderr


def tree(root):
    shutil.copytree("src/runtime", root / "src/runtime")
    for name in ("tools", "lib", "VERSION", "src/lowerer"):
        (root / name).symlink_to(Path(name).absolute())


def clean(target, role):
    code, out, err = check(".", target, role)
    assert code == 0, out + err
    return out


def plant(row):
    what, file, old, new, report = row
    with TemporaryDirectory() as directory:
        root = Path(directory)
        tree(root)
        path = root / "src/runtime" / (file + ".shen0")
        text = path.read_text()
        assert text.count(old) == 1, (what, text.count(old))
        path.write_text(text.replace(old, new))
        code, out, err = check(root, "linux-arm64", "embedded" if file == "embed" else "builder")
        assert code and report in out and "values held across a collection" in err, (what, out, err)


with ThreadPoolExecutor(min(12, os.cpu_count() or 1)) as pool:
    runs = [pool.submit(clean, *runtime) for runtime in RUNTIMES]
    jobs = runs + [pool.submit(plant, row) for row in PLANTS]
    failures = [str(e) for job in jobs if (e := job.exception())]
print("".join(job.result() for job in runs if not job.exception()), end="")
if failures:
    sys.exit("\n".join(failures))
print(f"check-values: {len(PLANTS)} planted mistakes found")
