\\ These one-way conversions change only the static type. The runtime already checks each
\\ read against the string, bytes or sized pointer. Only the destination of a copy is writable.
(shen.x.namespace buffer
  (use shen-jit)
  (export source string-source storage-source source-length source-u8 source-u16 source-u32
          source-s32 source-s64 source-f32 source-f64 source-string source-copy! source-xxh64)

(define string-source S -> S)
(define storage-source B -> B)
(declare string-source [string --> source])
(declare storage-source [storage --> source])

(define source-length B -> (shen-jit.bytes-length B))
(define source-u8 B I -> (shen-jit.u8 B I))
(define source-u16 B I -> (shen-jit.u16 B I))
(define source-u32 B I -> (shen-jit.u32 B I))
(define source-s32 B I -> (shen-jit.s32 B I))
(define source-s64 B I -> (shen-jit.s64 B I))
(define source-f32 B I -> (shen-jit.f32 B I))
(define source-f64 B I -> (shen-jit.f64 B I))
(define source-string B I N -> (shen-jit.bytes->string B I N))
(define source-copy! D J B I N -> (shen-jit.copy-bytes D J B I N))
(define source-xxh64 D B I N Count -> (shen-jit.xxh64 D B I N Count))

(declare source-length [source --> fixnum])
(map (/. F (declare F [source --> [fixnum --> fixnum]]))
     [source-u8 source-u16 source-u32 source-s32 source-s64])
(declare source-f32 [source --> [fixnum --> float]])
(declare source-f64 [source --> [fixnum --> float]])
(declare source-string [source --> [fixnum --> [fixnum --> string]]])
(declare source-copy! [storage --> [fixnum --> [source --> [fixnum --> [fixnum --> storage]]]]])
(declare source-xxh64 [storage --> [source --> [fixnum --> [fixnum --> [fixnum --> storage]]]]])
)
