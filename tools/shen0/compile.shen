(shen.x.namespace shen0
  (use module)
  (externals [*argv*])

\\ Resolve the core beside this script, even from another working directory.
\\ On Windows its path can have either separator.
(define prefix
  [] File -> File
  [Char | Rest] File -> (prefix Rest (cn Char File)))

(define core-path
  [] -> "compiler.shenmod"
  [C | Parent] -> (prefix Parent "/compiler.shenmod") where (element? C ["/" "c#92;"])
  [_ | Rest] -> (core-path Rest))

(module.load (core-path (reverse (explode (hd (value *argv*)))))))

(shen.x.namespace shen0
  (use shen0.machine => machine)
  (use shen0.mac => mac)
  (externals [*argv*])

(define build
  Source Dest Options Write ->
    (write-image Dest
      (trap-error (Write (read-input Source (element? "--program" Options)))
        (/. E (error "~A: ~A" Source (error-to-string E))))))

(define command
  [Flag | Rest] Options ->
    (command Rest [Flag | Options])
    where (option? Flag Options)
  ["linux-arm64" Source Dest] Options ->
    (do (load-module "arm.shenmod")
        (build Source Dest Options (/. Forms (build-forms Forms Options 183 65536 (/. C Op (machine.arm64 C Op))))))
  ["windows-x86-64" Source Dest] Options ->
    (do (load-module "windows.shenmod")
        (build Source Dest Options (/. Forms (build-forms Forms Options 34404 4096 (/. C Op (machine.windows-x86-64 C Op))))))
  ["linux-x86-64" Source Dest] Options ->
    (do (load-module "x86.shenmod")
        (build Source Dest Options (/. Forms (build-forms Forms Options 62 4096 (/. C Op (machine.x86-64 C Op))))))
  ["macos-arm64" Source Dest] Options ->
    (do (load-module "arm.shenmod") (load-module "macos.shenmod")
        (build Source Dest Options (/. Forms (mac.build-forms Forms Options))))
  [Target Source _] _ -> (error "~A: unsupported target ~A" Source Target)
  _ _ -> (error "usage: shen-jit script tools/shen0/compile.shen [--smt] [--program] [--unsafe] [--report] [--keep-unused] [--strip] [--diagnose-traps] TARGET SOURCE OUTPUT"))

(command (tl (value *argv*)) []))
