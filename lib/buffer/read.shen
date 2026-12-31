\\ Read-only views share their owner and use byte offsets, including for strings.
(shen.x.namespace buffer
  (use shen-jit)
  (use word)
  (externals [word.t])
  (export read-wrap string-view read-slice read-owner read-offset read-end read-length read-string
          read-u8 read-u16-le read-u16-be read-u32-le read-u32-be read-s32-le read-s32-be read-f64-le read-word-le)

(define read-wrap
  {source --> read-view}
  B -> (read-check (read-make B 0 (source-length B))))

(define string-view
  {string --> read-view}
  S -> (let B (string-source S) (read-make B 0 (source-length B))))

(define read-slice
  {read-view --> fixnum --> fixnum --> read-view}
  V Start Count ->
    (let Checked (read-check V)
         Begin (read-start Checked)
         I (range (fx- (read-stop Checked) Begin) Start Count)
         At (fx+ Begin I)
      (read-make (read-base Checked) At (fx+ At Count))))

(define read-owner
  {read-view --> source}
  V -> (read-base (read-check V)))

(define read-offset
  {read-view --> fixnum}
  V -> (read-start (read-check V)))

(define read-end
  {read-view --> fixnum}
  V -> (read-stop (read-check V)))

(define read-length
  {read-view --> fixnum}
  V -> (let Checked (read-check V) (fx- (read-stop Checked) (read-start Checked))))

(define read-string
  {read-view --> string}
  V -> (let Checked (read-check V) Start (read-start Checked)
         (source-string (read-base Checked) Start (fx- (read-stop Checked) Start))))

(define read-u8
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
              Start (read-start Checked)
              Length (fx- (read-stop Checked) Start)
           (if (below? I Length)
               (source-u8 (read-base Checked) (fx+ Start I))
               (outside I 1 Length))))

(define read-field-offset
  {read-view --> fixnum --> fixnum --> fixnum}
  Checked I Width ->
    (let Start (read-start Checked)
         Length (fx- (read-stop Checked) Start)
      (if (and (fx<= Width Length) (below? I (fx- Length (fx- Width 1))))
          (fx+ Start I)
          (outside I Width Length))))

(define read-u16-be
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
           (swap16 (source-u16 (read-base Checked) (read-field-offset Checked I 2)))))

(define read-u32-be
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
           (shen-jit.bswap32 (source-u32 (read-base Checked) (read-field-offset Checked I 4)))))

(define read-u16-le
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
           (source-u16 (read-base Checked) (read-field-offset Checked I 2))))

(define read-u32-le
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
           (source-u32 (read-base Checked) (read-field-offset Checked I 4))))

(define read-s32-le
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
           (source-s32 (read-base Checked) (read-field-offset Checked I 4))))

(define read-s32-be
  {read-view --> fixnum --> fixnum}
  V I -> (let Checked (read-check V)
           (fx- (shen-jit.bit-xor (shen-jit.bswap32 (source-u32 (read-base Checked) (read-field-offset Checked I 4)))
                                  2147483648)
                2147483648)))

(define read-word-le
  {read-view --> fixnum --> word.t}
  V I -> (let Checked (read-check V)
           (word.read-le (read-base Checked) (read-field-offset Checked I 8))))

(define read-f64-le
  {read-view --> fixnum --> float}
  V I -> (let Checked (read-check V)
           (source-f64 (read-base Checked) (read-field-offset Checked I 8))))

)
