(shen.x.namespace shen0.machine (export image.align dylib dll-image elf-library))
(shen.x.namespace shen0.mac (export emit shared libraries names))
(shen.x.namespace shen0
  (use shen0.machine => machine)
  (use shen0.lower => lower)
  (use shen-jit)
  (use shen0.mac => mac)
  (externals [embed-anchor payload c-export linux macos windows args ffi fn-i32 main])
  (export shared-command shared-build basename)

\\ Only portable C identifiers reach an object writer. Store names as
\\ ASCII byte lists in lexical order (required by the PE name table).
(define c-name?
  [] First -> (not First)
  [B | Rest] First ->
    (and (or (= B 95) (and (>= B 65) (<= B 90)) (and (>= B 97) (<= B 122))
             (and (not First) (>= B 48) (<= B 57)))
         (c-name? Rest false)))

(define earlier?
  [] _ -> true
  _ [] -> false
  [X | A] [X | B] -> (earlier? A B)
  [X | _] [Y | _] -> (< X Y))

(define external-name
  [] -> ""
  [X | More] -> (cn (n->string X) (external-name More)))

(define insert-export
  E [] -> [E]
  [_ _ S] [[_ _ S] | _] -> (error "duplicate C export ~A" (external-name S))
  E [X | Rest] -> [E X | Rest] where (earlier? (nth 3 E) (nth 3 X))
  E [X | Rest] -> [X | (insert-export E Rest)])

(define shared-exports
  [] _ _ [] -> (error "missing c-export")
  [] _ _ Exports -> Exports
  [[Site [c-export Name F]] | Rest] Ds Trusted Exports ->
    (let S (machine.bytes (if (string? Name) Name (str Name)))
         D (trap-error (unrestricted (assoc F Ds))
             (/. E (error "~S: ~A" (site Site) (error-to-string E))))
         _ (if (c-name? S true) true (error "~S: invalid C name ~S" (site Site) Name))
         _ (if (and (cons? D) (not (element? F Trusted))
                    (> (nth 2 D) 0) (<= (nth 2 D) 6) (c-signature? (nth 3 D) (nth 2 D)))
               true (error "~S: export ~A needs one to six usize arguments and a usize result" (site Site) F))
      (shared-exports Rest Ds Trusted (insert-export [F (nth 2 D) S] Exports))))

(define export-form?
  [_ [c-export _ _]] -> true
  _ -> false)

(define shared-services
  macos _ Site Modules Unsafe ->
    (map (function mac.shared) (library (mac.libraries Modules Site Unsafe)))
  _ Machine Site Modules Unsafe ->
    (let Names (libraries Modules Machine Unsafe Site)
      (library (if (= Machine 34404)
                   [["windows" "sys.win"] ["io" "sys.arguments"] | Names]
                   (remove ["linux" "sys.args"] Names)))))

\\ Check every definition, including unreachable workers, before choosing
\\ roots. No boot code, process argument vector or implicit main.
(define shared-slots
  [] -> true
  [[_ _ fn-i32 | _] | _] -> (error "static callback slots require executable startup")
  [_ | Rest] -> (shared-slots Rest))

(define shared-check
  Platform Machine [[Site [Platform | Modules]] | Forms] Unsafe ->
    (let Source (source-profile Forms)
         _ (map (function public-form) Source)
         Exports (mapcan (/. P (if (export-form? P) [P] [])) Source)
         Bodies (mapcan (/. P (if (export-form? P) [] [P])) Source)
         Services (shared-services Platform Machine Site Modules Unsafe)
         Prepared (prepare-layout Bodies Modules)
         Library (append Services (hd Prepared))
         Trusted (mapcan (function trusted) Library)
         Typed (typed (append Library (nth 2 Prepared)))
         _ (if (cons? (assoc main (hd Typed))) (error "main is reserved in libraries") true)
         Checked (audit (check-bodies Typed Trusted) Trusted (element? ffi Modules))
         _ (worker-check Checked Modules Typed)
         _ (shared-slots (nth 3 (nth 3 Checked)))
      [Checked (shared-exports Exports (hd Typed) Trusted [])])
  Platform Machine Forms Unsafe ->
    (shared-check Platform Machine [[["library" 0 [] []] [Platform]] | Forms] Unsafe))

\\ An embedded snapshot follows ordinary globals. Only the runtime
\\ driver supplies this payload. Its anchor holds two relative u32s.
(define shared-data
  _ Layout [] -> Layout
  C [File Mem Slots] [[payload B] | _] ->
    (let Anchor (assoc embed-anchor Slots)
         At (nth 4 Anchor)
         Start (machine.image.align Mem 8)
         N (shen-jit.bytes-length B)
         End (+ Start N)
         _ (if (> End 2147483647) (error "embedded image too large") true)
         Layout [End End [[payload At Start B] | Slots]]
      (do (code.layout-> C Layout) Layout))
  C Layout [_ | Rest] -> (shared-data C Layout Rest))

(define shared-code
  Platform Machine Forms Options Emit ->
    (let Check (/. Ignored (shared-check Platform Machine Forms (element? "--unsafe" Options)))
         Pair (if (= Machine 34404) (windows-services Check) (Check 0))
         Checked (hd Pair)
         Exports (nth 2 Pair)
         Ds (nth 2 Checked)
         Layout (nth 3 Checked)
         Info (call-info Ds (nth 3 Layout))
         Roots (append (map (function hd) Exports) (hd Info))
         Live (reachable-bodies Roots (nth 2 Info) [])
         Selected (mapcan (/. D (if (element? (hd D) Live) [D] [])) Ds)
         C (smt (code Emit) (element? "--smt" Options))
         Emitted (lower.emit-exports C Selected Layout Exports)
         Entries (hd Emitted)
         Named (map (/. E [(external-name (hd E)) (nth 2 E)]) Entries)
         Names (library-names Options Platform (position C) Named (nth 2 Emitted))
         N (literal-size C)
      (if (> N (code-space C)) (error "code and literals exceed 512 KiB")
          [C N (shared-data C Layout Options) Entries Names])))

(define shared-build
  "macos-arm64" Forms Options Name ->
    (do (load-module "arm.shenmod") (load-module "macos.shenmod")
        (machine.dylib (shared-code macos 183 Forms Options (function mac.emit)) Name))
  "windows-x86-64" Forms Options Name ->
    (do (load-module "windows.shenmod")
        (machine.dll-image (shared-code windows 34404 Forms Options (function machine.windows-x86-64)) Name))
  "linux-arm64" Forms Options Name ->
    (do (load-module "arm.shenmod")
        (machine.elf-library 183 (shared-code linux 183 Forms Options (function machine.arm64)) Name))
  "linux-x86-64" Forms Options Name ->
    (do (load-module "x86.shenmod")
        (machine.elf-library 62 (shared-code linux 62 Forms Options (function machine.x86-64)) Name))
  Target _ _ _ -> (error "unsupported shared library target ~A" Target))

(define basename
  [] Name -> Name
  [X | _] Name -> Name where (element? X ["/" "c#92;"])
  [X | Rest] Name -> (basename Rest (cn X Name)))

(define shared-command
  [Flag | More] Flags -> (shared-command More [Flag | Flags])
    where (and (element? Flag ["--smt" "--program" "--unsafe" "--strip"]) (not (element? Flag Flags)))
  [Target Path Dest] Flags ->
    (let Forms (read-input Path (element? "--program" Flags))
         Name (basename (reverse (explode Dest)) "")
      (write-image Dest (shared-build Target Forms Flags Name)))
  _ _ -> (error "usage: shared.shen [--smt] [--program] [--unsafe] [--strip] TARGET SOURCE OUTPUT")))
