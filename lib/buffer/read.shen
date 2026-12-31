(shen.x.namespace buffer
  (use shen-jit)
  (use word)
  (externals [word.t])
  (export read-u16-le read-u16-be read-u32-le read-u32-be read-s32-le read-s32-be read-f64-le read-word-le)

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
