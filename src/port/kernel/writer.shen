(target "writer.shen")

\\ Write an entire byte string at once, preserving character streams.
(override pr)

(define pr
  S _ -> S where (value *hush*)
  S Stream -> (write-string S Stream) where (char-stream? Stream)
  S Stream -> (do (shen-jit.write-bytes S 0 (shen-jit.bytes-length S) Stream) S)
              where (and (string? S) (not (= S "")))
  S _ -> S)

\\ Scan for directives by offset, copying literal runs as a unit.
(override insert-h)

(define insert-h
  _ "" Prefix -> Prefix
  Arg S Prefix -> (shen-jit.insert-at Arg S Prefix 0 (shen-jit.bytes-length S)) where (string? S)
  _ _ _ -> (simple-error "implementation error in shen.insert-h"))

(override proc-nl)

(define proc-nl
  S -> (shen-jit.newlines S 0 (shen-jit.bytes-length S) [] 0 0) where (string? S)
  _ -> (simple-error "implementation error in shen.proc-nl"))
