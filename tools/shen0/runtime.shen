\\ Build from the repository root. The host reads the manifest and all
\\ selected sources directly. No intermediate source file is written.
(module.load "tools/shen0/compiler.shenmod")
(module.load "tools/shen0/runtime.shenmod")

(shen.x.namespace shen0.runtime
  (use shen-jit)
  (use shen0 => core)
  (use shen0.runtime-input => input)
  (use shen0.machine => machine)
  (use shen0.mac => mac)
  (externals [check-values.main define defstruct usize value fixed slots table work raw *argv* c-export bundled embed standalone payload host-macros if-guarded builder runner dynamic raw-linux raw-workers signals files input linux macos windows jit args file-in
              file-out file-table layout buffer-in file-exact stream branches words decimal
              region ffi vm-memory])

(define read-unit
  "windows-x86-64" "platform/OS" -> (read-file-unit "platform/windows")
  "macos-arm64" "platform/OS" -> (append (read-file-unit "platform/macos") (read-file-unit "platform/posix"))
  _ "platform/OS" -> (append (read-file-unit "platform/linux") (read-file-unit "platform/posix"))
  Target "jit/CPU" -> (read-file-unit "jit/x86-64") where (element? Target ["windows-x86-64" "linux-x86-64"])
  _ "jit/CPU" -> (read-file-unit "jit/arm64")
  _ File -> (read-file-unit File))

(define read-file-unit
  File -> (core.read-source (cn "src/runtime/" (cn File ".shen0"))))

(define private-entry
  [_ [c-export | _]] -> []
  Form -> [Form])

(define block
  [Role Static] _ _ [Site [host-macros | Args]] ->
    (let Selected (cases (= Role embed) (subst builder standalone Args)
                         (= Role bundled) (subst builder standalone (subst runner builder Args))
                         true (subst Role builder Args))
      [[Site [host-macros | (if Static (subst builder dynamic Selected) Selected)]]])
  [_ true] Target _ [_ [files | Names]] ->
    (mapcan (read-unit Target) (append Names ["platform/static" "platform/static-threads" "platform/static-io"]))
    where (element? "platform/OS" Names)
  [bundled _] _ _ [_ [input "entry"]] ->
    (append (mapcan (function private-entry) (read-file-unit "embed")) (read-file-unit "library"))
  [embed _] _ _ [_ [input "entry"]] -> (read-file-unit "embed")
  _ Target IdFile [Site [input Part]] ->
    (map (/. F [[(hd Site) (nth 2 Site) [] []] F]) (input.forms Part Target IdFile))
  _ Target _ [_ [files | Names]] ->
    (mapcan (read-unit Target) Names)
  _ _ _ [Site Form] -> (error "~S: invalid runtime declaration ~S" (core.site Site) Form))

\\ Signatures, record fields and layout fields say which words hold Shen
\\ values, for tools/check-values.shen. To the compiler all are words.
(define erase
  [Site [define F Open | Rest]] -> [Site [define F Open | (erase-signature Rest)]] where (= (str Open) "{")
  [Site [defstruct T | Fields]] -> [Site [defstruct T | (map (function erase-field) Fields)]]
  [Site [layout T | Fields]] -> [Site [layout T | (map (function erase-word) Fields)]]
  Form -> Form)

(define holds?
  T -> (element? T [value fixed slots table work raw]))

(define erase-signature
  [Close | Rest] -> [Close | Rest] where (= (str Close) "}")
  [T | Rest] -> [(if (holds? T) usize T) | (erase-signature Rest)]
  Rest -> Rest)

(define erase-field
  [X Colon T] -> [X Colon usize] where (holds? T)
  Field -> Field)

(define erase-word
  [X _ T] -> X where (holds? T)
  Field -> Field)

(define assemble
  Role Static Target IdFile -> (map (function erase) (sources Role Static Target IdFile)))

(define sources
  Role Static Target IdFile ->
    (let Head (cases (= Target "macos-arm64") [macos] (= Target "windows-x86-64") [windows] true [linux jit])
         Services (append (if Static (append Head [raw-linux raw-workers signals]) Head) [args files file-in file-out file-table layout buffer-in
                                file-exact stream branches words decimal region ffi vm-memory])
         Manifest "src/runtime/launcher.shen0"
      [[[Manifest 0 [] []] Services] | (mapcan (block [Role Static] Target IdFile) (core.read-source Manifest))]))

(define build
  "macos-arm64" Forms Flags ->
    (do (core.load-module "arm.shenmod") (core.load-module "macos.shenmod")
        (mac.build-forms Forms Flags))
  "linux-arm64" Forms Flags ->
    (do (core.load-module "arm.shenmod")
        (core.build-forms Forms Flags 183 65536 (/. C Op (machine.arm64 C Op))))
  "windows-x86-64" Forms Flags ->
    (do (core.load-module "windows.shenmod")
        (core.build-forms Forms Flags 34404 4096 (/. C Op (machine.windows-x86-64 C Op))))
  "linux-x86-64" Forms Flags ->
    (do (core.load-module "x86.shenmod")
        (core.build-forms Forms Flags 62 4096 (/. C Op (machine.x86-64 C Op))))
  Target _ _ -> (error "unsupported runtime target ~A" Target))

\\ Switch only the runtime macro. The guest compiler needs no new service.
(define guarded
  [Site [host-macros | Args]] ->
    [Site [host-macros | (subst [if-guarded builder] [if-guarded runner] Args)]]
  Row -> Row)

(define compile-runtime
  Role Static Target IdFile Out Options ->
    (if (and Static (not (element? Target ["linux-arm64" "linux-x86-64"])))
        (error "static runtime requires Linux")
        (let Forms (assemble Role Static Target IdFile)
             Source (if (element? "--guard-pages" Options) (map (function guarded) Forms) Forms)
          (core.write-image Out (build Target Source ["--unsafe" "--smt" "--strip" | Options])))))

\\ save-closed appends an image with its byte count in the last 16 bytes.
(define snapshot
  Path ->
    (let B (shen-jit.read-file Path false)
         N (shen-jit.bytes-length B)
         Size (shen-jit.u32 B (- N 16))
      (if (and (= (shen-jit.u32 B (- N 12)) 0)
               (>= Size 136) (<= Size N)
               (= (shen-jit.u32 B (- N 8)) 1346914899)
               (= (shen-jit.u32 B (- N 4)) 1145980205))
          (shen-jit.copy-bytes (shen-jit.bytes Size) 0 B (- N Size) Size)
          (error "invalid saved program ~A" Path))))

(define library
  Target Forms Snapshot Out ->
    (let _ (core.load-module "shared.shenmod")
         Flags ["--unsafe" "--smt" "--strip" [payload Snapshot]]
         Name (core.basename (reverse (explode Out)) "")
      (core.write-image Out (core.shared-build Target Forms Flags Name))))

\\ What tools/check-values.shen reads: the runtime of a role, as command
\\ below builds it. A library has no main, so it is given one, and what it
\\ exports is called from outside like any function that nothing calls.
(define checked
  Id Target "builder" -> (row Id Target "builder" builder false [])
  Id Target "static" -> (row Id Target "static" builder true [])
  Id Target "runner" -> (row Id Target "runner" runner false [])
  Id Target "static-runner" -> (row Id Target "static-runner" runner true [])
  Id Target "embedded" -> (row Id Target "embedded" embed false (input.forms "library-main" Target Id))
  Id Target "library" -> (row Id Target "library" bundled false (input.forms "library-main" Target Id))
  _ _ Name -> (error "unknown runtime role ~A" Name))

(define row
  Id Target Name Role Static Main ->
    \\ Resolve once while the value annotations are still present.
    (let Forms (append (mapcan (function private-entry) (sources Role Static Target Id))
                        (map (/. F [["library" 0 [] []] F]) Main))
         Sources (core.resolve-source Forms)
      [(cn Target (cn " " Name)) Sources (prepare Target (map (function erase) Sources))]))

(define prepare
  "macos-arm64" Forms -> (do (core.load-module "macos.shenmod") (mac.prepare Forms true))
  "windows-x86-64" Forms -> (do (core.load-module "windows.shenmod") (core.prepare Forms 34404 true))
  "linux-arm64" Forms -> (core.prepare Forms 183 true)
  "linux-x86-64" Forms -> (core.prepare Forms 62 true)
  Target _ -> (error "unsupported runtime target ~A" Target))

(define runtime-options
  Options ["--guard-pages" | Args] -> (runtime-options ["--guard-pages" | Options] Args)
    where (not (element? "--guard-pages" Options))
  Options ["--static" "--runner" T I O] -> (compile-runtime runner true T I O Options)
  Options ["--static" T I O] -> (compile-runtime builder true T I O Options)
  Options ["--runner" T I O] -> (compile-runtime runner false T I O Options)
  Options [T I O] -> (compile-runtime builder false T I O Options)
  _ _ -> (error "expected [--static] [--runner] TARGET ID-FILE OUTPUT"))

(define command
  ["--unsafe" "--smt" "--closed-library" T Id Image Wrappers Out] ->
    (library T (append (assemble bundled false T Id) (core.read-source Wrappers))
             (snapshot Image) Out)
  ["--unsafe" "--smt" "--library" T Id Image Out] ->
    (library T (assemble embed false T Id) (shen-jit.read-file Image false) Out)
  ["--unsafe" "--smt" "--diagnose-traps" | Args] -> (runtime-options ["--diagnose-traps"] Args)
  ["--unsafe" "--smt" | Args] -> (runtime-options [] Args)
  ["--check-values" Target Role Id] ->
    (do (module.load "tools/check-values.shenmod")
        (if ((shen-jit.function check-values.main) (checked Id Target Role)) true
            (error "values held across a collection: see tools/check-values.shen")))
  ["--unsafe" T I O] -> (core.write-image O (build T (assemble builder false T I) ["--unsafe" "--strip"]))
  _ -> (error "usage: runtime.shen --unsafe [--smt [--diagnose-traps] [--guard-pages] [--static] [--runner]] TARGET ID-FILE OUTPUT"))

(command (tl (value *argv*))))
