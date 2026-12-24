(shen.x.namespace shen0.runtime-input
  (use shen-jit)
  (externals [bytes constant ffi.open ffi.symbol foreign.dl foreign.error-slot i32 image.build
              io.libc launch.run-main main outgoing.apple outgoing.sysv outgoing.windows foreign.wide win.wide objects.string stage.file stage.files
              stage.os stage.version usize usize.of-halves value])
  (export forms)

\\ The build supplies a 16-digit hexadecimal ID. Pack the ASCII bytes
\\ into the first two header words. The other two words are padding.
(define hex?
  [] -> true
  [X | Rest] -> (let N (string->n X)
                  (and (or (and (>= N 48) (<= N 57))
                           (and (>= N 97) (<= N 102)))
                       (hex? Rest))))

(define little-endian
  [A B C D | Rest] -> [(+ A (* 256 (+ B (* 256 (+ C (* 256 D)))))) | (little-endian Rest)]
  [] -> [])

(define identity
  Path ->
    (let S (explode (read-file-as-string Path))
      (if (and (= 16 (length S)) (hex? S))
          (let Parts (little-endian (map (function string->n) S))
            [define image.build { usize --> usize }
              0 -> [usize.of-halves (nth 2 Parts) (hd Parts)]
              1 -> [usize.of-halves (nth 4 Parts) (nth 3 Parts)]
              (intern "_") -> 0])
          (error "expected 16 lowercase hex digits in ~A" Path))))

(define platform
  Target IdFile ->
    (let Mac (= Target "macos-arm64")
         Win (= Target "windows-x86-64")
         Lib (cases Win "ucrtbase.dllc#0;" Mac "/usr/lib/libSystem.B.dylibc#0;" true "libc.so.6c#0;")
         Dl (cases Win "kernel32.dllc#0;" Mac Lib true "libdl.so.2c#0;")
         Errno (cases Win "_errnoc#0;" Mac "__errorc#0;" true "__errno_locationc#0;")
         H (intern "H")
      [[define io.libc { usize --> usize } (intern "_") -> [ffi.open [bytes Lib]]]
       [constant outgoing.apple (if Mac 1 0)]
       [constant outgoing.sysv (if (or Win (= Target "linux-x86-64")) 1 0)]
       [constant outgoing.windows (if Win 1 0)]
       [define foreign.wide { usize --> usize --> usize --> usize } H (intern "P") (intern "N") ->
         (if Win [win.wide H (intern "P") (intern "N")] H)]
       [define foreign.dl { usize --> usize } (intern "_") -> [ffi.open [bytes Dl]]]
       [define foreign.error-slot { usize --> usize } H -> [ffi.symbol H [bytes Errno]]]
       (identity IdFile)]))

\\ Use the same ordered and sealed file list as the recovery launcher.
(define suffix
  Text [] -> Text
  [X | Text] [X | Key] -> (suffix Text Key)
  _ _ -> [])

(define after
  [] Key -> (error "missing ~A in stage0.h" Key)
  Text Key -> (let Tail (suffix Text Key)
                (if (= Tail []) (after (tl Text) Key) Tail)))

(define field
  [] _ -> (error "unterminated stage0.h field")
  [Stop | _] Stop -> ""
  ["," | Rest] Stop -> (cn " " (field Rest Stop))
  [X | Rest] Stop -> (cn X (field Rest Stop)))

(define stage-files
  [] _ _ -> []
  [Name | Rest] VM N ->
    [[stage.file VM [bytes (cn "/" (cn Name ".sbc"))] (> N 0)] | (stage-files Rest VM (- N 1))]
    where (string? Name)
  _ _ _ -> (error "expected file names in stage0.h"))

(define release-name
  [] S -> S
  [X | Rest] S -> (release-name Rest (cn S X))
    where (let N (string->n X)
            (or (and (>= N 48) (<= N 57)) (and (>= N 65) (<= N 90))
                (and (>= N 97) (<= N 122)) (= X ".") (= X "-")))
  [X | Rest] S -> (release-name Rest S) where (element? X ["c#10;" "c#13;"])
  _ _ -> (error "invalid runtime VERSION"))

(define stage
  Target ->
    (let Header (explode (read-file-as-string "src/lowerer/stage0.h"))
         List (after Header (explode "stage0_files[] = {"))
         Count (after Header (explode "SEALED_FILES = "))
         Names (read-from-string-unprocessed (field List "}"))
         N (hd (read-from-string-unprocessed (field Count "}")))
         Version (release-name (explode (read-file-as-string "VERSION")) "")
         OS (cases (= Target "windows-x86-64") "Windows" (= Target "macos-arm64") "macOS" true "Linux")
         VM (intern "VM")
      (if (and (shen-jit.fixnum? N) (> N 0) (< N (length Names)))
          [[define stage.version { usize --> value } VM -> [objects.string VM [bytes Version]]]
           [define stage.os { usize --> value } VM -> [objects.string VM [bytes OS]]]
           [define stage.files { usize --> boolean } VM -> [and | (stage-files Names VM N)]]]
          (error "invalid SEALED_FILES in stage0.h"))))

(define main-form
  "macos-arm64" Body -> [define main { i32 --> i32 } (intern "N") -> Body]
  _ Body -> [define main { i32 --> usize --> i32 } (intern "N") (intern "_") -> Body])

(define forms
  "platform" Target IdFile -> (platform Target IdFile)
  "entry" Target _ -> [(main-form Target [launch.run-main (intern "N")])]
  \\ A library has no main, which tools/check-values.shen needs to read one.
  "library-main" Target _ -> [(main-form Target 0)]
  "stage" Target _ -> (stage Target)
  Part _ _ -> (error "unknown runtime input ~S" Part)))
