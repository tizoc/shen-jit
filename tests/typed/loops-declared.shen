\\ What tests/typed/loops.shen calls before it defines it.
(declare loop-outer [fixnum --> fixnum])

\\ An untyped function that a loop of tests/typed.shen calls on its way to an error.
(declare typed.disturb [fixnum --> string])
(define typed.disturb N -> (thaw (value typed.disturbance)))
(set typed.disturbance (freeze ""))
