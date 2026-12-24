(shen.x.namespace shen0.machine
  (use shen0 => core)
  (use shen0.mac => mac)
  (use shen-jit)
  (externals [macos])

\\ Group adjacent sorted names by their next byte. A unique suffix fits
\\ on one edge. A terminal can itself have children (foo and foobar).
(define trie-groups
  [] -> []
  [[[X | Tail] At] | More] -> (trie-group X More [[Tail At]]))

(define trie-group
  X [[[X | Tail] At] | More] Acc -> (trie-group X More [[Tail At] | Acc])
  X More [[Tail At]] -> [[ [X | Tail] [[[] At]]] | (trie-groups More)]
  X More Acc -> [[[X] (reverse Acc)] | (trie-groups More)])

\\ Three-byte ULEB fields leave the edge table size independent of
\\ its children's positions. Both offsets and code fit in 21 bits.
(define uleb3
  B At X ->
    (do (image.le B At 1 (+ 128 (shen-jit.bit-and X 127)))
        (image.le B (+ At 1) 1 (+ 128 (shen-jit.bit-and (shen-jit.shift-right X 7) 127)))
        (image.le B (+ At 2) 1 (shen-jit.shift-right X 14))))

(define trie-node
  B At [[[] Address] | More] ->
    (do (image.le B At 2 4)
        (trie-children B (uleb3 B (+ At 2) Address) (trie-groups More)))
  B At Rows -> (trie-children B (+ At 1) (trie-groups Rows)))

(define trie-children
  B At Groups ->
    (let N (length Groups)
         Start (image.le B At 1 N)
         End (+ Start (+ (* N 3) (elf.strsize (map (function hd) Groups))))
      (if (> End 16384) (error "Mach-O export trie too large")
          (trie-edges B Start End Groups))))

(define trie-edges
  _ _ End [] -> End
  B At End [[Prefix Children] | More] ->
    (let Next (uleb3 B (elf.string B At Prefix) End)
      (trie-edges B Next (trie-node B End Children) More)))

(define dylib-symbols
  _ _ _ _ [] -> []
  B Sym Strings I [[S At] | Rest] ->
    (let _ (image.pair B Sym (- I Strings) 271)
         _ (image.le B (+ Sym 8) 8 At)
      (dylib-symbols B (+ Sym 16) Strings (elf.string B I S) Rest)))

\\ A dylib starts at virtual address zero, without PAGEZERO, dyld
\\ startup or LC_MAIN. The first writable segment has index one.
(define dylib-data
  B End RW ->
    (do (macho.segment B 184 (bytes "__DATA") End RW RW 3 1)
        (image.le B 208 8 End)
        (macho.section B 256 (bytes "__data") (bytes "__DATA") End RW 3)
        (image.le B 288 8 End)
        336))

(define dylib-commands
  B I Id Link Size Trie Bytes Sym Strings N M ->
    (do (macho.segment B I (bytes "__LINKEDIT") Link 16384 (- Size Link) 1 0)
        (image.le B (+ I 24) 8 Link)
        (image.pair B (+ I 72) 2147483682 48)
        (image.pair B (+ I 88) (if (= N 0) 0 Link) (- Trie Link))
        (image.pair B (+ I 112) Trie Bytes)
        (image.pair B (+ I 120) 2 24)
        (image.pair B (+ I 128) Sym (+ M N))
        (image.pair B (+ I 136) Strings (- Size Strings))
        (image.pair B (+ I 144) 11 80)
        (image.pair B (+ I 160) 0 M)
        (image.pair B (+ I 168) M N)
        (image.pair B (+ I 224) 50 24)
        (image.pair B (+ I 232) 1 720896)
        (image.pair B (+ I 240) 720896 0)
        (image.pair B (+ I 248) 12 56)
        (image.pair B (+ I 256) 24 2)
        (image.pair B (+ I 264) 65536 65536)
        (elf.string B (+ I 272) (bytes "/usr/lib/libSystem.B.dylib"))
        (image.pair B (+ I 304) 13 (image.align (+ 25 (length Id)) 8))
        (image.pair B (+ I 312) 24 1)
        (image.pair B (+ I 320) 65536 65536)
        (elf.string B (+ I 328) Id)))

(define dylib
  [C Lit [_ Data _] Exports Functions] Name ->
    (let Code (core.position C)
         Id (bytes (cn "@rpath/" Name))
         Entry (image.align (+ 704 (length Id)) 16)
         End (macho.end Entry Code Lit)
         Imports (core.patch-imports C 183 (- End Entry) (core.code.imports C) [])
         Names (bytes (mac.names Imports))
         N (macho.imports Names)
         RW (macho.rw Data N)
         Link (+ End RW)
         Bind (macho.bind N (length Names))
         Trie (+ Link Bind)
         Symbols (map (/. E [[95 | (hd E)] (+ Entry (nth 2 E))]) Exports)
         M (length Symbols)
         Tree (shen-jit.bytes 16384)
         Bytes (image.align (trie-node Tree 0 Symbols) 8)
         Sym (+ Trie Bytes)
         Strings (+ Sym (* 16 (+ M N)))
         Start (+ Strings (+ 7 (length Names)))
         Size (image.align (+ Start (elf.strsize (map (function hd) Symbols))) 8)
         _ (if (or (> N 64) (> Size (+ Link 16384))) (error "Mach-O link data too large") true)
         B (shen-jit.bytes Size)
         I (if (= RW 0) 184 (dylib-data B End RW))
         _ (image.pair B 0 4277009103 16777228)
         _ (image.pair B 8 0 6)
         _ (image.pair B 16 (if (= RW 0) 8 9) (+ (- I 32) (+ 304 (image.align (+ 25 (length Id)) 8))))
         _ (image.le B 24 4 133)
         _ (macho.segment B 32 (bytes "__TEXT") 0 End End 5 1)
         _ (macho.section B 104 (bytes "__text") (bytes "__TEXT") Entry Code 2)
         _ (image.le B 136 8 Entry)
         _ (image.le B 168 4 2147484672)
         _ (dylib-commands B I Id Link Size Trie Bytes Sym Strings N M)
         _ (if (= N 0) []
               (do (image.le B Link 4 7426321)
                   (macho.symbols B Names 0 (+ Link 4) (+ Sym (* 16 M)) (+ Strings 7) true)))
         _ (shen-jit.copy-bytes B Trie Tree 0 Bytes)
         _ (dylib-symbols B Sym Strings Start Symbols)
         Image (core.fill-image C B Entry (macho.data End N) (+ Entry Code))
      (names.append macos Image Entry Code Functions))))
