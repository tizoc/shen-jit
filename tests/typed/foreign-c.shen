\\ C functions for foreign.shen: two of doubles, one of doubles that C lacks, and two that are not.
(shen-jit.library foreign-libm ["libm.so.6" "libm.dylib" "ucrtbase.dll"])
(define-foreign foreign-cos foreign-libm "cos" (double) --> double)
(define-foreign foreign-pow foreign-libm "pow" (double double) --> double)
(define-foreign foreign-missing foreign-libm "no_such_function" (double) --> double)
(define-foreign foreign-labs foreign-libm "llabs" (int64) --> int64)
(define-foreign foreign-rounding foreign-libm "fegetround" () --> int32)
