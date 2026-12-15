(target "track.shen")

\\ Use the kernel's trace formatting and step logic around a call to
\\ the original code, without compiling or installing the user's body.
(override track-function)

(define track-function
  [defun F Args Body] ->
    \\ The kernel decrements the depth on success. Restore the saved
    \\ value on any failure, including step aborts and output errors.
    (let Target (protect TrackTarget)
         Call [Target | Args]
         Trace (insert-tracking-code F (prolog-track Body Args) Call)
         Depth (protect TrackDepth)
         Err (protect TrackError)
         Saved (protect TrackSaved)
         Result (protect TrackResult)
         Guard [let Depth [value *call*]
                [let Saved [shen-jit.track-depth]
                 [let Result [trap-error [let Target [shen-jit.track-body F] Trace]
                              [lambda Err [do [set *call* Depth] [shen-jit.track-exit Saved true Err]]]]
                  [shen-jit.track-exit Saved false Result]]]]
         Code (nth 3 (shen-jit.lower.toplevel [defun shen-jit.track-wrapper Args Guard] []))
      (shen-jit.track F (shen-jit.install Code))))

(override untrack)

(define untrack
  F -> (shen-jit.track F []))
