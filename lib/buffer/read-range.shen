\\ Read-only views share their owner and use byte offsets, including for strings.
(shen.x.namespace buffer
  (use shen-jit)
  (export read-wrap string-view read-slice read-owner read-offset read-end read-length read-string read-u8)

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
)
