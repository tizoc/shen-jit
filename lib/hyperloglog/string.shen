(shen.x.namespace hyperloglog
  (use buffer)

(define hash-string
  {buffer.storage --> string --> buffer.storage}
  Out Text -> (let S (buffer.string-source Text)
                (buffer.source-xxh64 Out S 0 (buffer.source-length S) 1)))
)
