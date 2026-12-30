(shen.x.namespace shen0
  (externals [usize sys.win-WideCharToMultiByte sys.win-configure-args sys.win-argc sys.win-argv sys.win-args-alloc sys.win-args-free
              sys.win-virtualalloc sys.win-virtualfree sys.win-loadlibraryw
              sys.win-getprocaddress sys.win-freelibrary sys.win-multibytetowidechar
              sys.win-queryperformancecounter sys.win-queryperformancefrequency sys.win-getsystemtimepreciseasfiletime
              sys.win-getmodulefilenamew sys.win-getenvironmentvariablew sys.win-movefileexw
              sys.win-getstdhandle sys.win-readfile sys.win-getlasterror
              sys.win-setconsolectrlhandler sys.win-getcurrentthreadid sys.win-openthread
              sys.win-cancelsynchronousio sys.win-closehandle
              sys.win-wopen sys.win-close sys.win-read
              sys.win-write sys.win-wfopen sys.win-wremove
              sys.win-wchmod
              sys.win-wmktemp-s sys.win-setmode sys.win-acrt-iob-func])

(set *windows*
  [[sys.win-WideCharToMultiByte [usize --> [usize --> [usize --> [usize --> [usize --> [usize --> usize]]]]]] "WideCharToMultiByte"]
   [sys.win-configure-args [usize --> usize] ["ucrtbase.dll" "_configure_wide_argv"]]
   [sys.win-argc [usize --> usize] ["ucrtbase.dll" "__p___argc"]]
   [sys.win-argv [usize --> usize] ["ucrtbase.dll" "__p___wargv"]]
   [sys.win-args-alloc [usize --> [usize --> usize]] "LocalAlloc"]
   [sys.win-args-free [usize --> usize] "LocalFree"]
   [sys.win-virtualalloc [usize --> [usize --> [usize --> [usize --> usize]]]] "VirtualAlloc"]
   [sys.win-virtualfree [usize --> [usize --> [usize --> usize]]] "VirtualFree"]
   [sys.win-loadlibraryw [usize --> usize] "LoadLibraryW"]
   [sys.win-getprocaddress [usize --> [usize --> usize]] "GetProcAddress"]
   [sys.win-freelibrary [usize --> usize] "FreeLibrary"]
   [sys.win-multibytetowidechar [usize --> [usize --> [usize --> [usize --> [usize --> [usize --> usize]]]]]] "MultiByteToWideChar"]
   [sys.win-queryperformancecounter [usize --> usize] "QueryPerformanceCounter"]
   [sys.win-queryperformancefrequency [usize --> usize] "QueryPerformanceFrequency"]
   [sys.win-getsystemtimepreciseasfiletime [usize --> usize] "GetSystemTimePreciseAsFileTime"]
   [sys.win-getmodulefilenamew [usize --> [usize --> [usize --> usize]]] "GetModuleFileNameW"]
   [sys.win-getenvironmentvariablew [usize --> [usize --> [usize --> usize]]] "GetEnvironmentVariableW"]
   [sys.win-movefileexw [usize --> [usize --> [usize --> usize]]] "MoveFileExW"]
   [sys.win-getstdhandle [usize --> usize] "GetStdHandle"]
   [sys.win-readfile [usize --> [usize --> [usize --> [usize --> [usize --> usize]]]]] "ReadFile"]
   [sys.win-getlasterror [usize --> usize] "GetLastError"]
   [sys.win-setconsolectrlhandler [usize --> [usize --> usize]] "SetConsoleCtrlHandler"]
   [sys.win-getcurrentthreadid [usize --> usize] "GetCurrentThreadId"]
   [sys.win-openthread [usize --> [usize --> [usize --> usize]]] "OpenThread"]
   [sys.win-cancelsynchronousio [usize --> usize] "CancelSynchronousIo"]
   [sys.win-closehandle [usize --> usize] "CloseHandle"]
   [sys.win-wopen [usize --> [usize --> [usize --> usize]]] ["ucrtbase.dll" "_wopen"]]
   [sys.win-close [usize --> usize] ["ucrtbase.dll" "_close"]]
   [sys.win-read [usize --> [usize --> [usize --> usize]]] ["ucrtbase.dll" "_read"]]
   [sys.win-write [usize --> [usize --> [usize --> usize]]] ["ucrtbase.dll" "_write"]]
   [sys.win-wfopen [usize --> [usize --> usize]] ["ucrtbase.dll" "_wfopen"]]
   [sys.win-wremove [usize --> usize] ["ucrtbase.dll" "_wremove"]]
   [sys.win-wchmod [usize --> [usize --> usize]] ["ucrtbase.dll" "_wchmod"]]
   [sys.win-wmktemp-s [usize --> [usize --> usize]] ["ucrtbase.dll" "_wmktemp_s"]]
   [sys.win-setmode [usize --> [usize --> usize]] ["ucrtbase.dll" "_setmode"]]
   [sys.win-acrt-iob-func [usize --> usize] ["ucrtbase.dll" "__acrt_iob_func"]]]))
