# Shipping programs

Use a [module descriptor](modules.md#building-a-program) to build an executable from source
files. To keep an interactive session's definitions, save an image instead. Both approaches
can include the standard library.

## The standard library

`shen-jit` leaves the kernel's standard library out. `shen-jit-stlib` has it already loaded: maths, rationals,
complex numbers, numerals, lists, strings, vector macros, pretty printing, files and tuples. It is about 2.5 MB, and
starts in about the same time.

```sh
shen-jit-stlib eval -e '(prime? 7)'    # true
```

The names it exports are system functions, so a program running on it cannot `define` its own `take` or `drop`.
That is why it is not in the default image.

It is the kernel's precompiled `klambda/stlib.kl`, which a source tarball carries as `generated/stlib/stlib.kl`. The kernel's build of that file
leaves out Encrypt, Regex, Calendar, Data and Tk, whose sources are in its `lib/`. Any binary can load that file and
save itself, which is all `make stlib` does. To add a library or a program of your own, see
[Saving a program](#saving-a-program).

```sh
shen-jit script tools/stlib.shen stlib.kl shen-jit-stlib
```

## Building an executable

Build a module that declares a `main` entry point with `shen-jit build app/app.shenmod -o hello`.
The executable runs the entry point with its arguments in `*argv*`. See
[Building a program](modules.md#building-a-program) for a complete descriptor and the rules
for sealing, [closed builds](modules.md#closed-builds) and [typed programs](modules.md#typed-programs).

See [Optional source maps](cli.md#optional-source-maps) to keep definition locations alongside an executable.

## Saving a program

A program can write its own binary, with nothing but the `shen-jit` it runs on. The result is about 1.7 MB, and
more with the libraries it loads.

```shen
(define main -> (output "hello ~A~%" (hd (tl (value *argv*)))))
(shen-jit.save-executable "hello" main)
```

```sh
shen-jit eval -q -l hello.shen
./hello world    # hello world
```

- **It runs the entry point,** a function of no arguments, instead of the launcher. All its arguments are its own,
  in `*argv*` after its name, and its exit status is 0 unless it calls `shen-jit.exit` or an error reaches the top.
  With `[]` as the entry point, it keeps the launcher: `repl`, `script`, `eval`.
- **It does not return:** it writes the file and ends the process. The path is relative to `*home-directory*`, as
  `open`'s is.
- **The umask applies** to the file, which otherwise anyone can read and run. It holds the whole heap.
- **All the heap lasts:** definitions, globals, property lists, macros, datatypes and type signatures, so code
  loaded later type checks against them. The stack and open files do not, and `*home-directory*` starts empty.
- **It runs only on the kind of system it was made on.** It holds bytecode, compiled to native code on first call
  as always.
- **On macOS** it keeps the runtime's ad-hoc signature, which runs. `codesign --verify` rejects it, as it does
  `shen-jit`, for the image appended to the runtime, which matters only for notarized distribution.

To save the heap as an image instead, without an executable:

```sh
shen-jit --save app.img eval -q -l app.shen
SHEN_JIT_IMAGE=app.img shen-jit eval -e '(main)'
```

An image starts with your program already loaded, and loads only into the build that wrote it. After a build from
source, one appended to the runtime makes an executable of its own:

```sh
cat build/runtime app.img > app && chmod +x app
./app eval -e '(main)'
```
