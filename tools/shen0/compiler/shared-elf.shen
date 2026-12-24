(shen.x.namespace shen0.machine
  (use shen0 => core)
  (use shen-jit)

\\ Runtime lookup uses the same single-bucket SysV hash as executable
\\ imports. A static linker also needs section headers for .dynsym.
(define elf.section
  B I Name Type Flags Offset Size Link Info Align Ent ->
    (do (image.pair B I Name Type)
        (image.le B (+ I 8) 8 Flags)
        (image.le B (+ I 16) 8 (if (= Flags 0) 0 Offset))
        (image.le B (+ I 24) 8 Offset)
        (image.le B (+ I 32) 8 Size)
        (image.pair B (+ I 40) Link Info)
        (image.le B (+ I 48) 8 Align)
        (image.le B (+ I 56) 8 Ent)))

(define elf.functions
  _ _ _ _ _ _ _ [] -> []
  B Entry Sym Str Chain I Name [[S At] | More] ->
    (let P (+ Sym (* I 24))
         _ (image.pair B P Name 65554)
         _ (image.le B (+ P 8) 8 (+ Entry At))
         _ (image.le B (+ Chain (* 4 I)) 4 (if (= More []) 0 (+ I 1)))
         Next (elf.string B (+ Str Name) S)
      (elf.functions B Entry Sym Str Chain (+ I 1) (- Next Str) More)))

(define elf.exports
  B Entry Code Sym Str Size Hash Dyn Table End Imports Exports Soname Next Id ->
    (let Names (image.align End 8)
         Sections (+ Names 64)
         Start (+ 1 (length Imports))
         Count (+ Start (length Exports))
         _ (image.le B 24 8 0)
         _ (image.le B 120 56 0)
         _ (image.le B 40 8 Sections)
         _ (image.le B 58 2 64)
         _ (image.le B 60 2 6)
         _ (image.le B 62 2 5)
         _ (elf.string B (+ Names 1) (bytes ".textc#0;.dynsymc#0;.dynstrc#0;.dynamicc#0;.shstrtab"))
         _ (elf.section B (+ Sections 64) 1 1 6 Entry Code 0 0 4 0)
         _ (elf.section B (+ Sections 128) 7 11 2 Sym (* 24 Count) 3 1 8 24)
         _ (elf.section B (+ Sections 192) 15 3 2 Str Size 0 0 1 0)
         _ (elf.section B (+ Sections 256) 23 6 3 Dyn Table 3 0 8 16)
         _ (elf.section B (+ Sections 320) 32 3 0 Names 42 0 0 1 0)
         _ (elf.string B (+ Str Id) Soname)
         _ (if (= Start 1) [] (image.le B (+ Hash (+ 8 (* 4 Start))) 4 Start))
      (elf.functions B Entry Sym Str (+ Hash 12) Start Next Exports)))

(define elf-library
  Machine [C Lit [File Mem _] Exports Functions] Name ->
    (let Code (core.position C)
         Base (elf.got Machine Code)
         Imports (core.patch-imports C Machine Base (core.code.imports C) [])
         Layout (elf.layout Machine (elf.page Machine) Code Lit File Mem Imports Exports (bytes Name))
         Image (core.fill-image C (hd Layout) (nth 2 Layout) (nth 3 Layout) 544)
      (names.append Machine Image (nth 2 Layout) Code Functions))))
