\\ Small and sealed, so inlined into the typed code that calls it, which then holds shen-jit.apply.
(define float-applied F Xs -> (shen-jit.apply F Xs))
(declare float-applied [[A --> B] --> [[list A] --> B]])
