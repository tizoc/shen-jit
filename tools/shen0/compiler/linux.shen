(shen.x.namespace shen0
  (use shen-jit)
  (externals [address c-import arena arena-seal args array-view atomic blocks branches bulk buffer buffer-in file-exact callbacks chunks clone decimal
              elf-writer encoder encoder-memory fetch file-in file-out file-scope file-table files first
              fn-i32 functions hashes i32 i64 image image-buffer indirect install intern-output
              io jit kernel kernel-arg layout linux windows machine macho-writer vm-memory main pair paths pool region
              pool-base process safe save-word second signals skip slice span stdio store sys
              ffi ffi.callback raw-workers raw-linux sys.kernel sys.thread sys.set-thread sys.ccall sys.dlopen sys.dlsym sys.dlclose
              sys.increment sys.store-release sys.acquire sys.address sys.arena sys.aux sys.barrier sys.base sys.boot
              sys.capacity sys.cache-info sys.clean sys.clock sys.clone sys.close sys.code sys.copy-words sys.exchange
              sys.execve sys.fchmod sys.fill-words sys.fork sys.futex sys.install sys.interrupt sys.invalidate
              sys.invoke sys.limit sys.mask sys.mmap sys.mprotect sys.munmap sys.openat
              sys.origin sys.pc sys.pool sys.publish sys.quit sys.read sys.release sys.restorer
              sys.load-byte sys.save-byte sys.load16 sys.save16 sys.load32 sys.save32 sys.sqrt-bits read-field write-field seq literal sys.sample sys.save sys.sigaction sys.slot sys.span sys.start sys.timer
              sys.unlinkat sys.wait4 sys.word sys.word-address sys.word-span sys.write target u8 unsafe usize words worker workers])
  (export worker-bans kernel-args library prepare portable-services file-services service-order)

\\ The body audit permits ffi.callback only with the explicit unsafe service.
\\ All other operations here are private to compiler-owned modules.
\\ The last two columns are Linux ARM64 and x86-64 syscall numbers.
(set *linux*
  [[sys.install [[i32 --> i32] --> i32]]
   [ffi.callback [A --> usize]]
   [sys.thread [usize --> usize]]
   [sys.set-thread [usize --> usize]]
   [sys.kernel [usize --> [usize --> [usize --> [usize --> [usize --> [usize --> [usize --> usize]]]]]]]]
   [sys.ccall [usize --> [usize --> [usize --> [usize --> [usize --> [usize --> [usize --> usize]]]]]]]]
   [sys.dlopen [usize --> [i32 --> usize]] "dlopen"]
   [sys.dlsym [usize --> [usize --> usize]] "dlsym"]
   [sys.dlclose [usize --> i32] "dlclose"]
   [sys.word-address [[slice usize] --> usize]]
   [sys.copy-words [usize --> [usize --> [usize --> i32]]]]
   [sys.fill-words [usize --> [usize --> [usize --> i32]]]]
   [sys.sqrt-bits [usize --> usize]]
   [sys.load16 [usize --> usize]]
   [sys.save16 [usize --> [usize --> i32]]]
   [sys.load32 [usize --> usize]]
   [sys.save32 [usize --> [usize --> i32]]]
   [sys.load-byte [usize --> usize]]
   [sys.save-byte [usize --> [usize --> i32]]]
   [sys.word [usize --> usize]]
   [sys.clone [usize --> [usize --> [usize --> i64]]]]
   [sys.increment [usize --> usize]]
   [sys.store-release [usize --> [usize --> i32]]]
   [sys.acquire [usize --> i32]]
   [sys.release [usize --> [i32 --> i32]]]
   [sys.exchange [usize --> [i32 --> i32]]]
   [sys.futex [usize --> [i32 --> [i32 --> [usize --> [usize --> [usize --> i64]]]]]] 98 202]
   [sys.mask [i32 --> [usize --> [usize --> [usize --> i64]]]] 135 14]
   [sys.clock [i32 --> [usize --> i64]] 113 228]
   [sys.pc [usize --> usize]]
   [sys.code [i32 --> usize]]
   [sys.sigaction [i32 --> [usize --> [usize --> [usize --> i64]]]] 134 13]
   [sys.timer [i32 --> [usize --> [usize --> i64]]] 103 38]
   [sys.address [[slice u8] --> usize]]
   [sys.openat [i64 --> [usize --> [usize --> [usize --> i64]]]] 56 257]
   [sys.write [i64 --> [usize --> [usize --> i64]]] 64 1]
   [sys.read [i64 --> [usize --> [usize --> i64]]] 63 0]
   [sys.close [i64 --> i64] 57 3]
   [sys.fchmod [i64 --> [usize --> i64]] 52 91]
   [sys.unlinkat [i64 --> [usize --> [usize --> i64]]] 35 263]
   [sys.fork [usize --> [usize --> [usize --> [usize --> [usize --> i64]]]]] 220 56]
   [sys.execve [usize --> [usize --> [usize --> i64]]] 221 59]
   [sys.wait4 [i64 --> [usize --> [usize --> [usize --> i64]]]] 260 61]
   [sys.quit [i32 --> i64] 94 231]
   [sys.arena [usize --> [usize --> [arena u8]]]]
   [sys.origin [[arena u8] --> usize]]
   [sys.limit [[arena u8] --> usize]]
   [sys.pool [usize --> [usize --> [pool u8]]]]
   [sys.base [[pool u8] --> usize]]
   [sys.capacity [[pool u8] --> usize]]
   [sys.save [usize --> [usize --> i32]]]
   [sys.word-span [usize --> [usize --> [span usize]]]]
   [sys.span [usize --> [usize --> [span u8]]]]
   [sys.invoke [usize --> i32]]
   [sys.cache-info [usize --> usize]]
   [sys.clean [usize --> i32]]
   [sys.invalidate [usize --> i32]]
   [sys.barrier [usize --> i32]]
   [sys.publish [usize --> i32]]
   [sys.mmap [usize --> [usize --> [usize --> [usize --> [i64 --> [usize --> i64]]]]]] 222 9]
   [sys.mprotect [usize --> [usize --> [usize --> i64]]] 226 10]
   [sys.munmap [usize --> [usize --> i64]] 215 11]])

\\ A C entry has no closure environment or hidden aggregate slots.
(define c-signature?
  usize 0 -> true
  [usize --> Sig] N -> (c-signature? Sig (- N 1)) where (> N 0)
  _ _ -> false)

(define service
  [sys.install _] [F] Env Ctx -> [i32 [install formal]]
    where (and (program.abstract (checker.program Ctx))
               (= (known-function F Env) [formal i32 i32]))
  [ffi.callback _] [F] Env Ctx -> [usize [address formal 1]]
    where (and (program.abstract (checker.program Ctx))
               (= (known-function F Env) [formal usize usize]))
  [ffi.callback _] [Arg] Env Ctx ->
    (let F (known-function Arg Env)
         D (unrestricted (assoc F (checker.definitions Ctx)))
      (if (and (cons? D) (> (nth 2 D) 0) (<= (nth 2 D) 6) (c-signature? (nth 3 D) (nth 2 D)))
          [usize [address F (nth 2 D)]]
          (error "C callback requires one to six usize arguments and a usize result")))
  [Op Sig] Args Env Ctx -> [usize [bulk Op (arguments Sig Args Env Ctx)]]
    where (element? Op [sys.ccall sys.kernel])
  [_ Sig Name] Args Env Ctx -> [(result Sig) [bulk [c-import Name] (arguments Sig Args Env Ctx)]]
  [sys.install _] [F] Env Ctx ->
    (let Program (checker.program Ctx)
         Target (known-function F Env)
      (if (element? Target (program.callbacks Program))
          [i32 [install (offset sys.slot target fn-i32 (program.slots Program)) Target]]
          (error "expected a static i32 callback")))
  [sys.code _] [I] _ _ ->
    [usize [address (nth (+ I 1) [sys.aux sys.interrupt sys.sample sys.restorer])]]
    where (element? I [0 1 2 3])
  [sys.clone Sig] Args Env Ctx ->
    [i64 [clone (arguments Sig Args Env Ctx)]]
  [Op _] [P V] Env Ctx ->
    [i32 [atomic Op (need usize P Env Ctx) (need i32 V Env Ctx)]]
    where (element? Op [sys.release sys.exchange])
  [Op [T --> usize]] [B] Env Ctx -> [usize [first (need T B Env Ctx)]]
    where (element? Op [sys.address sys.word-address])
  [Op Sig] Args Env Ctx -> [i32 [bulk Op (arguments Sig Args Env Ctx)]]
    where (element? Op [sys.copy-words sys.fill-words])
  [Op Sig] [A N] Env Ctx ->
    [(result Sig) [pair (need usize A Env Ctx) (need usize N Env Ctx)]]
    where (element? Op [sys.span sys.word-span sys.pool sys.arena])
  [Op [T --> usize]] [P] Env Ctx ->
    [usize [(if (element? Op [sys.base sys.origin]) first second) (need T P Env Ctx)]]
    where (element? Op [sys.base sys.capacity sys.origin sys.limit])
  [sys.store-release _] [A X] Env Ctx ->
    [i32 [seq [atomic sys.store-release (need usize A Env Ctx) (need usize X Env Ctx)] [literal 0]]]
  [sys.save16 _] [A X] Env Ctx ->
    [i32 [seq [atomic sys.save16 (need usize A Env Ctx) (need usize X Env Ctx)] [literal 0]]]
  [sys.load32 _] [A] Env Ctx ->
    [usize [read-field [0 i32] (need usize A Env Ctx)]]
  [sys.save32 _] [A X] Env Ctx ->
    [i32 [seq [write-field [0 i32] (need usize A Env Ctx) (need usize X Env Ctx)] [literal 0]]]
  [sys.load-byte _] [A] Env Ctx ->
    [usize [read-field [0 u8] (need usize A Env Ctx)]]
  [sys.save-byte _] [A X] Env Ctx ->
    [i32 [seq [write-field [0 u8] (need usize A Env Ctx) (need usize X Env Ctx)] [literal 0]]]
  [sys.save _] [A X] Env Ctx ->
    [i32 [save-word (need usize A Env Ctx) (need usize X Env Ctx)]]
  [Op [usize --> R]] [A] Env Ctx -> [R [machine Op (need usize A Env Ctx)]]
    where (scalar? R)
  [_ Sig Arm X86] Args Env Ctx ->
    [(result Sig) [kernel Arm X86 (arguments Sig Args Env Ctx)]]
  _ _ _ _ -> (error "invalid Linux primitive arguments"))

\\ Preserve service order, including standalone hosted encoders. Parse a
\\ file once even when several requested namespaces share it.
(define library
  Requests ->
    (let Files (shen.dict 16)
         Groups (mapcan (/. R (service-groups R Files)) Requests)
         Public (shen.dict 128)
         _ (map (/. G (service-exports G Public)) Groups)
      (modules.resolve-groups Groups (/. F (service-name Public F)))))

(define service-groups
  [File Name] Files ->
    (let Groups (service-groups File Files)
         Namespace (intern Name)
         Selected (mapcan (/. G (if (= (nth 2 G) Namespace) [G] [])) Groups)
      (if (= Selected []) (error "missing namespace ~S in ~S" Name File) Selected))
  File Files ->
    (let Cached (modules.get Files File)
      (if (cons? Cached) Cached
          (let Path (sibling (cn "lib/" (cn File ".shen0")))
               Groups (modules.groups (service-source Path))
            (do (shen.dict-> Files File Groups) Groups)))))

\\ The service header imports the checked exports by their short names.
\\ Private helpers keep their reserved sys.* prefix. This link step only
\\ runs on compiler-owned forms, never on application namespaces.
(define service-exports
  [_ M Exports _ _] Public ->
    (map (/. F (shen.dict-> Public (member M F) F)) Exports))

(define service-name
  Public F -> (let Name (modules.get Public F) (if (= Name []) F Name)))

\\ Both platforms inject these files. macOS uses the order of public
\\ rows as its root order. Linux uses the order of explicit requests.
(define portable-services
  Arm ->
    [[io internal [] ["io" "sys.io"]]
     [stdio internal [io] ["io" "sys.output"]]
     [stream safe [stdio] ["io" "sys.stream"]]
     [layout safe []]
     [vm-memory unsafe [region] ["memory" "sys.vm-memory"]]
     [ffi unsafe [paths] ["memory" "sys.ffi"]]
     [image internal [] "image"]
     [image-buffer safe [] ["memory" "sys.image-scope"]]
     [elf-writer safe [image] "write-elf"]
     [macho-writer safe [image] "write-macho"]
     [branches safe [] "branch"]
     [encoder safe [branches] (if Arm "encode-arm" "encode-x86")]
     [encoder-memory safe [encoder] (if Arm "memory-arm" "memory-x86")]
     [arena safe [] ["arena" "sys.arena"]]
     [region safe [] ["memory" "sys.region"]]
     [decimal safe [] ["decimal" "sys.decimal"]]
     [words safe [] ["memory" "sys.words"]]
     [buffer safe [arena] ["arena" "sys.buffer"]]
     [arena-seal safe [buffer] ["arena" "sys.arena-seal"]]
     [buffer-in safe [io buffer] ["arena" "sys.buffer-input"]]
     [file-exact safe [buffer-in] ["files" "sys.file-exact"]]
     [intern safe [arena] ["intern" "sys.intern"]]
     [intern-output safe [intern io] ["intern" "sys.intern-output"]]])

(define file-services
  Scope ->
    [[file-in safe [Scope] ["files" "sys.file-input"]]
     [file-out safe [Scope] ["files" "sys.file-output"]]
     [file-table safe [Scope] (if (= Scope file-scope) ["linux-files" "sys.fd-table"] ["macos-files" "sys.fd-table"]) ["files" "sys.file-table"]]
     [chunks safe [io] ["files" "sys.file-chunks"]]])

\\ The JIT target helpers and linux-code call each other, so load
\\ them as one unit. Internal rows grant no user-selectable service.
(define windows-row
  [ffi Kind Deps | Files] -> [ffi Kind Deps | (append Files [["windows" "sys.win-vm"]])]
  Row -> Row)

(define services
  34404 ->
    (append (map (function windows-row) (portable-services false))
            (file-services file-scope)
            [[paths internal [io] ["io" "sys.path"]]
             [input safe [stdio] ["io" "sys.input"]]
             [args safe []]
             [file-scope internal [paths] ["linux-files" "sys.fd-open"] ["files" "sys.file-scope"]]
             [files safe [paths] ["linux-files" "sys.fd-files"]]])
  Machine ->
    (let Arm (= Machine 183)
      (append (portable-services Arm)
              (file-services file-scope)
              [[pool-base internal [] ["linux-workers" "sys.pool"]]
               [hashes safe [] ["intern" "sys.hashes"]]
               [paths internal [io] ["io" "sys.path"]]
               [input safe [stdio] ["io" "sys.input"]]
               [args safe [] ["io" "sys.arguments"] ["linux" "sys.args"]]
               [file-scope internal [paths] ["linux-files" "sys.fd-open"] ["files" "sys.file-scope"]]
               [files safe [paths] ["linux-files" "sys.fd-files"]]
               [process unsafe [paths] ["linux-files" "sys.fd-process"]]
               [callbacks unsafe [] ["linux" "sys.callbacks"]]
               [signals unsafe [] ["linux" "sys.signals"]]
               [raw-linux unsafe [args signals] ["linux" "sys.kernel"]]
               [raw-workers unsafe [raw-linux] ["linux-workers" "sys.raw-workers"]]
               [workers safe [] ["linux-workers" "sys.workers"]]
               [pool unsafe [pool-base] ["linux-workers" "sys.tickets"]]
               [blocks safe [pool-base] ["linux-workers" "sys.blocks"]]
               [jit unsafe [encoder] (if Arm ["linux-code" "sys.arm"] ["linux-code" "sys.x86"]) ["linux-code" "sys.code"]]]))
    where (element? Machine [183 62])
  Machine -> (error "unsupported Linux machine ~A" Machine))

\\ Check each explicit request before sharing a prerequisite. The
\\ original request list also controls the worker isolation check.
(define request
  [Name safe | _] _ -> Name
  [Name unsafe | _] true -> Name
  [Name unsafe | _] false -> (error "Linux service ~A requires --unsafe" Name)
  [Name internal | _] _ -> (error "internal Linux dependency ~A cannot be requested directly" Name))

(define service-row
  Name Rows ->
    (let Row (assoc Name Rows)
      (if (= Row [])
          (error "unknown Linux service ~A" Name)
          Row)))

(define service-order
  Roots Rows ->
    (let Order (reverse (order Roots Rows [] [] []))
      (mapcan (/. Name (service-files (assoc Name Rows) Roots)) Order)))

\\ A future dependency must not silently import a privileged API,
\\ even when another request already needed --unsafe.
(define service-files
  [Name unsafe _ | _] Roots -> (error "Linux service ~A must be requested explicitly" Name)
    where (not (element? Name Roots))
  [_ _ _ | Files] _ -> Files)

(define module-site
  [Path N Start End Reader] Index ->
    (at-node [Path N Start End Reader] (nth (+ Index 3) (source-tree.node Reader)))
  Site _ -> (site Site))

(define request-at
  Name Site Rows AllowUnsafe Index ->
    (trap-error (request (service-row Name Rows) AllowUnsafe)
      (/. E (error "~S: ~A" (module-site Site Index) (error-to-string E)))))

(define requests
  [] _ _ _ _ -> []
  [Name | Rest] Site Rows AllowUnsafe Index ->
    [(request-at Name Site Rows AllowUnsafe Index)
     | (requests Rest Site Rows AllowUnsafe (+ Index 1))])

(define libraries
  Modules Machine AllowUnsafe Site ->
    (let Rows (services Machine)
         Roots (requests Modules Site Rows AllowUnsafe 1)
      (service-order Roots Rows)))

\\ The child receives a copied scalar. Follow every call, including in
\\ arguments and tests, with exact specialization keys. No shared slots,
\\ indirect calls, private operations or nested workers on this path.
(define worker-bans
  -> [sys fetch store array-view install indirect])

(define worker-call
  [call F] -> [F]
  [Op | _] -> (error "worker reaches forbidden effect ~A" Op)
    where (element? Op (worker-bans))
  _ -> [])

(define isolated
  [] _ _ -> true
  [Key | Rest] Bodies Seen -> (isolated Rest Bodies Seen) where (element? Key Seen)
  [Key | Rest] Bodies Seen ->
    (let Definition (assoc Key Bodies)
         Calls (trap-error (mapcan (function worker-call) (body-events (nth 3 Definition)))
                 (/. E (error "in ~S: ~A" Key (error-to-string E))))
      (isolated (append Calls Rest) Bodies [Key | Seen])))

(define worker-check
  [functions Bodies _] Modules [Declarations | _] ->
    (let Worker (assoc worker Declarations)
      (if (and (cons? Worker) (= (nth 3 Worker) [i32 --> i32]))
          (trap-error (isolated [worker] Bodies [])
            (/. E (error "~S: ~A" (site (nth 4 Worker)) (error-to-string E))))
          (error "expected worker {i32 --> i32}")))
    where (element? workers Modules)
  _ _ _ -> skip)

\\ Select the entry from the resolved libraries. A service may need argv transitively.
(define boot
  Names ->
    (let Boot (library [["linux" "sys.boot"]])
      (if (element? ["linux" "sys.args"] Names)
          (subst sys.start sys.boot Boot)
          Boot)))

\\ Analysis also needs the original declarations. Both clients receive
\\ the same checked bodies, including the Linux worker restrictions.
(define windows-op
  [Op Sig] -> [[Op Sig]]
  _ -> [])

(define windows-check
  Site Modules Forms AllowUnsafe ->
    (windows-services (/. Ignored (prepare-services Site Modules Forms 34404 AllowUnsafe))))

(define windows-services
  Check ->
    (let Old (value *linux*)
         _ (set *linux* (append (value *windows*) (mapcan (function windows-op) Old)))
         Result (trap-error (Check 0)
                    (/. E (do (set *linux* Old) (simple-error (error-to-string E)))))
         _ (set *linux* Old)
      Result))

(define prepare
  [[Site [windows | Modules]] | Forms] 34404 AllowUnsafe ->
    (windows-check Site Modules Forms AllowUnsafe)
  [[_ [linux | _]] | _] 34404 _ -> (error "expected Windows services")
  [[Site [linux | Modules]] | Forms] Machine AllowUnsafe ->
    (prepare-services Site Modules Forms Machine AllowUnsafe)
  Forms _ _ -> (prepare-plain Forms))

(define prepare-services
  Site Modules Forms Machine AllowUnsafe ->
    (let Source (source-profile Forms)
         _ (map (function public-form) Source)
         Names (libraries Modules Machine AllowUnsafe Site)
         Prepared (prepare-layout Source Modules)
         Services (if (= Machine 34404)
                      (library [["windows" "sys.win"] ["io" "sys.arguments"] ["windows" "sys.win-args"] | Names])
                      (append (boot Names) (library Names)))
         Library (append Services (hd Prepared))
         Typed (typed (append Library (nth 2 Prepared)))
         Declarations (hd Typed)
         Main (assoc main Declarations)
      (if (and (cons? Main) (= (nth 2 Main) 2))
          (let Checked (check-library Typed Library Modules)
               _ (worker-check Checked Modules Typed)
            [[linux | (tl Checked)] Declarations Library])
          (if (= Machine 34404) (error "Windows main expects argc and page size")
              (error "Linux main expects argc and page size")))))

\\ Marshal from private aligned argument slots, last argument first.
(define kernel-args
  _ 0 -> skip
  C N -> (do (emit C [kernel-arg (- N 1)]) (kernel-args C (- N 1)))))
