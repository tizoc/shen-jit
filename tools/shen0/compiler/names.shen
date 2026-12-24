\\ Append function names to a finished executable or library, for
\\ debuggers, crash reports and profilers. No format loads them, so the
\\ code, its addresses and what it maps stay as they were. Each entry of Names is
\\ [Name At Size], ascending, At relative to the code at file offset Entry.
(shen.x.namespace shen0.machine
  (use shen-jit)
  (externals [macos])
  (export names.append)

(define names.room
  [] -> 0
  [[Name _ _] | Rest] -> (+ 1 (shen-jit.bytes-length Name) (names.room Rest)))

\\ Write each name at To, in the string table at Strings, and its
\\ record at I. Entry is what the format adds to a code offset.
(define names.write
  _ _ _ _ _ _ [] -> []
  Record B Entry I Strings To [[Name At Size] | Rest] ->
    (let N (shen-jit.bytes-length Name)
         _ (shen-jit.copy-bytes B To Name 0 N)
         Next (Record B I (- To Strings) (+ Entry At) Size)
      (names.write Record B Entry Next Strings (+ To N 1) Rest)))

\\ A section table describes .text, the symbols and their names. A
\\ library already ends with a table and its titles, which move after
\\ the names. K is the index of .shstrtab, the last section it had.
(define names.elf
  Image Entry Code Names ->
    (let Old (shen-jit.u32 Image 40)
         Kept (if (= Old 0) (shen-jit.bytes-length Image) (- Old 64))
         K (if (= Old 0) 2 5)
         Start (image.align Kept 8)
         Count (+ 1 (length Names))
         Strings (+ Start (* 24 Count))
         Room (+ 1 (names.room Names))
         Titles (+ Strings Room)
         Title (shen-jit.string->bytes "c#0;.textc#0;.dynsymc#0;.dynstrc#0;.dynamicc#0;.shstrtabc#0;.symtabc#0;.strtabc#0;")
         Table (image.align (+ Titles 58) 8)
         B (shen-jit.copy-bytes (shen-jit.bytes (+ Table (* 64 (+ K 3)))) 0 Image 0 Kept)
         _ (names.write (function names.elf-symbol) B Entry
                        (+ Start 24) Strings (+ Strings 1) Names)
         _ (shen-jit.copy-bytes B Titles Title 0 58)
         _ (if (= Old 0)
               (names.elf-section B (+ Table 64) 1 1 6 Entry Entry Code [0 0 4 0])
               (shen-jit.copy-bytes B (+ Table 64) Image (+ Old 64) 256))
         At (+ Table (* 64 K))
         _ (names.elf-section B At 32 3 0 0 Titles 58 [0 0 1 0])
         _ (names.elf-section B (+ At 64) 42 2 0 0 Start (* 24 Count) [(+ K 2) Count 8 24])
         _ (names.elf-section B (+ At 128) 50 3 0 0 Strings Room [0 0 1 0])
         _ (image.le B 40 8 Table)
         _ (image.le B 58 2 64)
         _ (image.le B 60 2 (+ K 3))
         _ (image.le B 62 2 K)
      B))

(define names.elf-symbol
  B I Name At Size ->
    (do (image.pair B I Name (+ 2 65536))
        (image.le B (+ I 8) 8 At)
        (image.le B (+ I 16) 8 Size)))

(define names.elf-section
  B I Name Type Flags Address Offset Size [Link Info Align Each] ->
    (do (image.pair B I Name Type)
        (image.le B (+ I 8) 8 Flags)
        (image.le B (+ I 16) 8 Address)
        (image.le B (+ I 24) 8 Offset)
        (image.le B (+ I 32) 8 Size)
        (image.pair B (+ I 40) Link Info)
        (image.le B (+ I 48) 8 Align)
        (image.le B (+ I 56) 8 Each)))

\\ LC_SYMTAB comes 120 bytes after the __LINKEDIT command.
(define names.linkedit
  Image At -> (if (= (shen-jit.u32 Image At) 2)
                  (- At 120)
                  (names.linkedit Image (+ At (shen-jit.u32 Image (+ At 4))))))

\\ The writer ends a file with _main or the exports, the imports and
\\ their strings. Local symbols go before them, and their names after
\\ the old ones. __LINKEDIT grows with the file. An executable's code
\\ is above __PAGEZERO, and a library's starts at zero.
(define names.macho
  Image Entry Names ->
    (let I (names.linkedit Image 32)
         Base (if (= (shen-jit.u32 Image 12) 2) 4294967296 0)
         Defined (shen-jit.u32 Image (+ I 164))
         Link (shen-jit.u32 Image (+ I 40))
         Old (shen-jit.u32 Image (+ I 128))
         Count (shen-jit.u32 Image (+ I 132))
         From (shen-jit.u32 Image (+ I 136))
         Kept (- (shen-jit.bytes-length Image) From)
         Locals (length Names)
         Strings (+ From (* 16 Locals))
         Size (image.align (+ Strings Kept (names.room Names)) 8)
         B (shen-jit.copy-bytes (shen-jit.bytes Size) 0 Image 0 Old)
         _ (shen-jit.copy-bytes B (+ Old (* 16 Locals)) Image Old (* 16 Count))
         _ (shen-jit.copy-bytes B Strings Image From Kept)
         _ (names.write (function names.macho-symbol) B (+ Base Entry)
                        Old Strings (+ Strings Kept) Names)
         _ (image.le B (+ I 32) 8 (image.align (- Size Link) 16384))
         _ (image.le B (+ I 48) 8 (- Size Link))
         _ (image.le B (+ I 132) 4 (+ Count Locals))
         _ (image.pair B (+ I 136) Strings (- Size Strings))
         _ (image.pair B (+ I 152) 0 Locals)
         _ (image.pair B (+ I 160) Locals Defined)
         _ (image.pair B (+ I 168) (+ Locals Defined) (- Count Defined))
      B))

(define names.macho-symbol
  B I Name At _ ->
    (do (image.pair B I Name 270)
        (image.le B (+ I 8) 8 At)))

\\ COFF symbols are static functions in the first section, .text. The
\\ string table starts with its own length.
(define names.pe
  Image Names ->
    (let Start (shen-jit.bytes-length Image)
         Strings (+ Start (* 18 (length Names)))
         Room (+ 4 (names.room Names))
         B (shen-jit.copy-bytes (shen-jit.bytes (+ Strings Room)) 0 Image 0 Start)
         _ (names.write (function names.pe-symbol) B 0 Start Strings (+ Strings 4) Names)
         _ (image.le B Strings 4 Room)
         _ (image.pair B 140 Start (length Names))
      B))

(define names.pe-symbol
  B I Name At _ ->
    (do (image.pair B I 0 Name)
        (image.pair B (+ I 8) At (+ 1 (* 32 65536)))
        (image.le B (+ I 16) 2 3)))

\\ Machine is an ELF or COFF machine number, or macos.
(define names.append
  _ Image _ _ [] -> Image
  macos Image Entry _ Names -> (names.macho Image Entry Names)
  34404 Image _ _ Names -> (names.pe Image Names)
  _ Image Entry Code Names -> (names.elf Image Entry Code Names)))

(shen.x.namespace shen0
  (use shen0.machine => machine)
  (use shen-jit)
  (externals [r-save c-entry main macos sys.restorer])
  (export name-functions library-names descending)

\\ Walk backwards through the start table. The synthetic restorer is
\\ emitted last but prepended to it.
(define descending
  [[sys.restorer At] | Rest] -> [[sys.restorer At] | (reverse Rest)]
  Starts -> (reverse Starts))

(define spelling
  [r-save | _] -> "sys.save-registers"
  [c-entry F _] -> (cn (spelling F) ".c-entry")
  F -> (str F) where (symbol? F)
  F -> F where (string? F)
  F -> (make-string "~R" F))

(define spelled
  macos S -> (shen-jit.string->bytes (cn "_" S))
  _ S -> (shen-jit.string->bytes S))

\\ Code before the first body is startup.
(define named
  _ [] 0 Names -> Names
  Machine [] End Names -> [[(spelled Machine "_start") 0 End] | Names]
  Machine [[_ At] | Rest] At Names -> (named Machine Rest At Names)
  Machine [[F At] | Rest] End Names ->
    (named Machine Rest At [[(spelled Machine (spelling F)) At (- End At)] | Names]))

\\ On macOS _main already names the entry point, either startup code
\\ or main itself.
(define bodies-named
  macos [[_ 0] | _] Names -> (remove (assoc (spelled macos "main") Names) Names)
  macos _ Names -> (tl Names)
  _ _ Names -> Names)

(define name-functions
  Options _ _ _ Image _ -> Image where (element? "--strip" Options)
  _ _ _ _ Image [] -> Image
  _ Machine Entry Code Image Starts ->
    (let Names (named Machine (descending Starts) Code [])
      (machine.names.append Machine Image Entry Code (bodies-named Machine Starts Names))))

\\ Exports are entry points before the bodies, as [Name At] in order.
\\ On macOS the writer has already named them.
(define library-names
  Options _ _ _ _ -> [] where (element? "--strip" Options)
  _ macos Code _ Starts -> (tl (named macos (descending Starts) Code []))
  _ Platform Code Exports Starts ->
    (named Platform (append (descending Starts) (reverse Exports)) Code [])))
