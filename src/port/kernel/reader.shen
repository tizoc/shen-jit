(target "reader.shen")

\\ Read the whole file once and skip a leading shebang before parsing.
(override read-file-as-bytelist)

(define read-file-as-bytelist
  File -> (shen-jit.read-file File true))

(override read-file-as-string)

(define read-file-as-string
  File -> (shen-jit.read-file File false))

(override read-file)

(define read-file
  File -> (let S (read-file-as-string File)
               N (shen-jit.bytes-length S)
               Start (if (and (>= N 2) (= (shen-jit.u8 S 0) 35) (= (shen-jit.u8 S 1) 33))
                         (shen-jit.skip-line S 2 N)
                         0)
               Forms (trap-error (shen-jit.read-source S Start N (absvector 1))
                                 (/. E (reader-error (value *residue*))))
            (process-sexprs Forms)))

\\ Parse by byte offset. Keep the kernel's str->bytes error for non-strings.
(override read-from-string)

(define read-from-string
  S -> (process-sexprs (shen-jit.read-source S 0 (shen-jit.bytes-length S) (absvector 1)))
       where (string? S)
  _ -> (f-error str->bytes))

(override read-from-string-unprocessed)

(define read-from-string-unprocessed
  S -> (shen-jit.read-source S 0 (shen-jit.bytes-length S) (absvector 1)) where (string? S)
  _ -> (f-error str->bytes))

(override str->bytes)

(define str->bytes
  S -> (shen-jit.buffer->list S (- (shen-jit.bytes-length S) 1) 0 []) where (string? S)
  _ -> (f-error str->bytes))

\\ The fallback grammar consumes whole runs of bytes at a time.
(override <shortnatters>)

(define <shortnatters>
  Bytes -> (comb (shen-jit.to-return Bytes) skip))

(override <whitespaces>)

(define <whitespaces>
  [B | Rest] -> (comb (shen-jit.skip-whitespace Rest) skip) where (shen.whitespace? B)
  _ -> (parse-failure))

(override <digits>)

(define <digits>
  Bytes -> (shen-jit.digits Bytes) where (and (cons? Bytes) (shen.digit? (hd Bytes)))
  _ -> (parse-failure))

(override <alphanums>)

(define <alphanums>
  Bytes -> (shen-jit.symbol-run Bytes Bytes 0))

(override <sym>)

(define <sym>
  Bytes -> (shen-jit.symbol-run Bytes (tl Bytes) 1) where (and (cons? Bytes) (shen.alpha? (hd Bytes)))
  _ -> (parse-failure))

(override <strcontents>)

(define <strcontents>
  Bytes -> (shen-jit.string-contents Bytes (shen-jit.bytes 32) 0))

\\ Try strings, numbers and symbols in order. Most symbols cannot
\\ start a number, so avoid entering the number grammar for those.
(override <atom>)

(define <atom>
  Bytes -> (let String (<str> Bytes)
             (if (parse-failure? String)
                 (let Number (if (and (cons? Bytes) (shen-jit.number-start? (hd Bytes)))
                                 (<number> Bytes)
                                 (parse-failure))
                   (if (parse-failure? Number)
                       (let Sym (<sym> Bytes)
                         (if (parse-failure? Sym)
                             Sym
                             (comb (in-> Sym) (shen-jit.symbol-value (<-out Sym)))))
                       Number))
                 String)))

\\ Test punctuation by byte range without constructing a list per byte.
(override misc?)

(define misc?
  X -> (and (number? X)
            (or (= X 33) (and (>= X 35) (<= X 39))
                (and (>= X 42) (<= X 43)) (and (>= X 45) (<= X 47))
                (and (>= X 60) (<= X 64)) (and (>= X 95) (<= X 96)) (= X 126))))

\\ Pass the grammar result through without rebuilding it.
(override <s-exprs1>)

(define <s-exprs1>
  Bytes -> (<s-exprs> Bytes))

(override <s-exprs2>)

(define <s-exprs2>
  Bytes -> (<s-exprs> Bytes))

(target "yacc.shen")

\\ Keep the common grammar accessors small enough to inline.
(override <-out)

(define <-out
  X -> (hd (tl X)))

(override hds=?)

(define hds=?
  X B -> (and (cons? X) (= (hd X) B)))
