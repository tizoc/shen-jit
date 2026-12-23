(shen.x.namespace shen0.proof
  (import shen0 bits put? signed?)
  (use shen-jit)
  (use smt)
  (externals [add array-view binary checked-add checked-mul checked-sub eq ge gt i i8 i16 i32 i64
              l le literal local lt mul n overflow pair shadow size sub u8 u16 u32 u64 usize wide widen])
  (export safe?)

\\ Pass --smt to compile.shen or macos.shen for additional bounds and
\\ overflow proofs during lowering. Source admission and access order
\\ stay fixed. Scope is one body, with at most 24 enclosing guards and
\\ bindings and a solver budget of 256 per query. No byte contents are
\\ assumed. Treat unsigned inputs and view lengths as unbounded natural
\\ numbers. Only a checked refutation of the exact counterexample
\\ permits elision.
(define valid?
  Query Result -> (and (smt.unsat? Result) (smt.check-proof Query (smt.proof Result))))

(define prove?
  Budget Facts Goal ->
    (let Query (append Facts [[not Goal]])
      (valid? Query (smt.check-within Budget Query))))

\\ Names refer to immutable values. Give each lexical binding a distinct
\\ identity even when its initializer is a call or a mutable read.
(define local-id
  X Env -> (let Row (assoc X Env)
             (if (= Row []) (cn "arg." (str X)) (nth 2 Row))))

(define view-length
  [local pair X] Env -> (local-id X Env)
  [array-view _ N] _ -> N
  [Op B _ _] Env -> (view-length B Env) where (put? Op)
  _ _ -> [])

(define atom
  T [local T X] Env -> (local-id X Env)
  usize [size B] Env -> (view-length B Env)
  T [literal N] _ -> (if (and (signed? T) (>= N 2147483648)) (- N 4294967296) N)
  T [wide 0 K] _ -> K where (or (not (signed? T)) (< K 2147483648))
  T [wide 4294967295 K] _ -> (- K 4294967296) where (and (signed? T) (>= K 2147483648))
  _ _ _ -> [])

(define type-bounds
  T X Facts -> (if (signed? T) Facts [[<= 0 X] | Facts]) where (= (bits T) 64)
  T X Facts ->
    (let Limit (shen-jit.shift-left 1 (- (bits T) (if (signed? T) 1 0)))
         Lo (if (signed? T) (- 0 Limit) 0)
         Hi (- Limit 1)
      [[<= Lo X] [<= X Hi] | Facts]))

(define expr-bounds
  T [Op A B] Facts -> (expr-bounds T B (expr-bounds T A Facts))
  T X Facts -> (if (number? X) Facts (type-bounds T X Facts)))

\\ Wrapping arithmetic need not equal its integer expression outside
\\ the exact interval, so leave the fresh word unconstrained there.
\\ Checked operations trap before their result is used, so they stay exact.
(define operator
  add -> +
  sub -> -
  mul -> *
  checked-add -> +
  checked-sub -> -
  checked-mul -> *
  lt -> <
  le -> <=
  gt -> >
  ge -> >=
  eq -> =)

(define exact-expr
  T [binary T Op A B] Env ->
    (let X (exact-expr T A Env)
         Y (exact-expr T B Env)
      (if (or (= X []) (= Y []) (and (= Op checked-mul) (not (or (number? X) (number? Y)))))
          []
          [(operator Op) X Y]))
    where (element? Op [checked-add checked-sub checked-mul])
  T E Env -> (atom T E Env))

(define term
  T [binary T Op A B] Env ->
    (let X (atom T A Env)
         Y (atom T B Env)
      (if (or (= X []) (= Y []) (and (element? Op [mul checked-mul]) (not (or (number? X) (number? Y)))))
          []
          [(element? Op [checked-add checked-sub checked-mul]) (operator Op) X Y]))
    where (element? Op [add sub mul checked-add checked-sub checked-mul])
  T E Env -> (let X (atom T E Env) (if (= X []) [] [true X])))

(define term-value
  T [] Name Facts -> [Name (type-bounds T Name Facts)]
  T [true Atom] _ Facts -> [Atom (expr-bounds T Atom Facts)]
  T [Exact Op A B] Name Facts ->
    (let Expr [Op A B]
         Base (type-bounds T Name (expr-bounds T Expr Facts))
      (cases Exact [Name [[= Name Expr] | Base]]
             (and (= (bits T) 64) (signed? T)) [Name Base]
             (= (bits T) 64)
               [Name [[or [< Expr 0] [> Expr 4294967295] [= Name Expr]] | Base]]
             true
               (let Limit (shen-jit.shift-left 1 (- (bits T) (if (signed? T) 1 0)))
                    Lo (if (signed? T) (- 0 Limit) 0)
                    Hi (- Limit 1)
                 [Name [[or [< Expr Lo] [> Expr Hi] [= Name Expr]] | Base]]))))

(define guard
  T Truth [binary T Op A B] Env Facts ->
    (let X (atom T A Env)
         Y (atom T B Env)
         Test [(operator Op) X Y]
      (if (or (= X []) (= Y []))
          Facts
          [(if Truth Test [not Test]) | (expr-bounds T Y (expr-bounds T X Facts))]))
    where (element? Op [lt le gt ge eq])
  _ _ _ _ Facts -> Facts)

\\ Decode outermost first. A let initializer still sees the old name.
(define path
  _ [] Env Facts -> [Env Facts]
  T [[shadow X T V] | More] Env Facts ->
    (let Val (term-value T (term T V Env) (cn "let." (str (length Env))) Facts)
      (path T More [[X (hd Val)] | Env] (nth 2 Val)))
  usize [[shadow X pair V] | More] Env Facts ->
    (let Len (view-length V Env)
      (path usize More [[X (if (= Len []) (cn "let." (str (length Env))) Len)] | Env] Facts))
  T [[shadow X | _] | More] Env Facts ->
    (path T More [[X (cn "let." (str (length Env)))] | Env] Facts)
  T [[Truth Test] | More] Env Facts ->
    (path T More Env (guard T Truth Test Env Facts))
    where (boolean? Truth)
  T [_ | More] Env Facts -> (path T More Env Facts))

(define index?
  Budget Limit Index [Env Facts] ->
    (let L (atom usize Limit Env)
         T (term usize Index Env)
      (if (or (= L []) (= T []))
          false
          (let Value (term-value usize T "index" Facts)
               I (hd Value)
            (prove? Budget (expr-bounds usize L (nth 2 Value)) [< I L])))))

(define overflow-goal
  T checked-sub Expr -> [<= 0 Expr] where (and (= (bits T) 64) (not (signed? T)))
  T _ Expr ->
    (if (signed? T)
        [and [<= -2305843009213693951 Expr] [<= Expr 2305843009213693951]]
        [and [<= 0 Expr] [<= Expr 2305843009213693951]])
    where (= (bits T) 64)
  T _ Expr ->
    (let Limit (shen-jit.shift-left 1 (- (bits T) (if (signed? T) 1 0)))
         Lo (if (signed? T) (- 0 Limit) 0)
         Hi (- Limit 1)
      [and [<= Lo Expr] [<= Expr Hi]]))

(define overflow?
  Budget T Op A B [Env Facts] ->
    (let X (exact-expr T A Env)
         Y (exact-expr T B Env)
      (if (or (= X []) (= Y []) (and (= Op checked-mul) (not (or (number? X) (number? Y)))))
          false
          (prove? Budget (expr-bounds T Y (expr-bounds T X Facts))
                  (overflow-goal T Op [(operator Op) X Y])))))

\\ widen-loop matches the complete byte loop. On its success path I < L
\\ makes the subtraction exact. The end fits in L, itself a machine word.
(define check
  Budget widen _ _ ->
    (prove? Budget [[<= 0 i] [< i l] [< 0 n] [<= n [- l i]]]
                  [and [<= [+ i n] l] [< [- [+ i n] 1] l]])
  Budget [overflow T Op] [A B] Path ->
    (if (> (length Path) 24)
        false
        (overflow? Budget T Op A B (path T (reverse Path) [] [])))
  Budget Limit Index Path ->
    (if (> (length Path) 24)
        false
        (index? Budget Limit Index (path usize (reverse Path) [] []))))

(define safe?
  Limit Index Path -> (check 256 Limit Index Path)))
