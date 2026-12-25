(shen.x.namespace shen0
  (use shen-jit)
  (externals [handle base array u8 i64 word.t ref usize read-field write-field err float i32 u32 main make ok pre.bind pre.discard pre.failure pre.get
              pre.invoke pre.ok? pre.put pre.success result.t usize.inc])
  (export scalar? field-width)

(define scalar?
  T -> (element? T [float boolean | (integers)]))

(define member
  T K -> (intern (cn (str T) (cn "." (str K)))))

(define valid-key?
  T K -> (and (name? K) (not (= K make)) (not (= "%" (pos (str K) 0)))
              (not (element? (member T K) [pre.get pre.put pre.invoke pre.bind usize.inc pre.discard pre.ok? pre.success pre.failure result.t]))
              (= [] (assoc (member T K) (value *ops*)))))

(define record-name?
  T -> (and (name? T) (not (scalar? T)) (not (element? T [number string symbol main]))))

\\ A record lives only in memory, so its one type is [ref T]. Fields
\\ keep byte offsets. An array of one still requires an index.
(define record-fields
  _ [] _ At A _ -> [(align At A)]
  T [[K : U] | Rest] Seen At A Vs ->
    (let Shape (field-shape U Vs) E (hd Shape) N (nth 2 Shape)
         Width (field-width E)
         Offset (align At Width)
         Next (+ Offset (* Width (if (= N []) 1 N)))
         _ (if (> Next 4096) (error "record ~A exceeds 4096 bytes" T) skip)
         Tail (record-fields T Rest [K | Seen] Next (if (> Width A) Width A) Vs)
      [(hd Tail) [K Offset E N] | (tl Tail)])
    where (and (valid-key? T K) (not (element? K Seen)))
  T _ _ _ _ _ -> (error "invalid or duplicate field in ~A" T))

(define field-width
  [handle _] -> 8
  u8 -> 1
  T -> 4 where (element? T [i32 u32])
  T -> 8 where (element? T [i64 usize word.t])
  T -> (error "expected a field type or fixed array, got ~S" T))

(define field-shape
  [array E N] _ -> [E N] where (and (symbol? E) (shen-jit.fixnum? N) (> N 0) (<= N 4096))
  [handle T] Vs -> [[handle T] []] where (cons? (assoc [handle T] Vs))
  E _ -> [E []] where (symbol? E)
  U _ -> (error "expected a field type or fixed array, got ~S" U))

(define record-type
  T Fields Vs -> [[ref T] | (record-fields T Fields [] 0 1 Vs)]
    where (and (record-name? T) (cons? Fields))
  T _ _ -> (error "invalid record ~S" T))

(define field-api
  T [K At E N] ->
    (let Get (member T K)
         Set (intern (cn (str Get) "->"))
         Read (if (= N []) E [usize --> E])
         Write (if (= N []) [E --> E] [usize --> [E --> E]])
      [[Get [read-field At E N] [[ref T] --> Read]]
       [Set [write-field At E N] [[ref T] --> Write]]]))

(define word-api
  _ [] -> []
  T [[K I E] | Rest] ->
    (let Get (member T K)
         Set (intern (cn (str Get) "->"))
         Address (intern (cn (str Get) "-address"))
      [[Get [word-get T I] [[handle T] --> E]]
       [Set [word-set T I] [[handle T] --> [E --> i32]]]
       [Address [word-address T I] [[handle T] --> usize]] | (word-api T Rest)])
    where (and (valid-key? T K) (not (= K base)))
  T _ -> (error "invalid word field in ~A" T))

(define api
  [[handle T] | Fields] ->
    [[(member T make) as-word [usize --> [handle T]]]
     [(member T base) as-word [[handle T] --> usize]] | (word-api T Fields)]
  [[ref T] _ | Fields] -> (mapcan (/. Field (field-api T Field)) Fields))

(define fresh-parameter
  Source -> (let X (gensym (protect Param))
              (if (> (occurrences X Source) 0) (fresh-parameter Source) X)))

(define match-field
  [: ok P] [result.t [_ * A]] X ->
    [[true boolean [pre.ok? X]] [P A [pre.success X]]]
  [: err P] [result.t [E * _]] X ->
    [[false boolean [pre.ok? X]] [P E [pre.failure X]]]
  P T X -> [[P T X]] where (not (cons? P))
  P T _ -> (error "invalid ~A pattern ~S" T P))

(define row
  [] Rest Acc -> [(reverse Acc) Rest]
  [[X T] | Params] [P | Rest] Acc ->
    (row Params Rest (append (reverse (match-field P T X)) Acc))
  _ _ _ -> (error "missing pattern"))

(define test
  T X Y -> [= X Y] where (element? T [boolean | (integers)])
  T _ _ -> (error "no pattern equality for ~A" T))

(define tests
  [] Env Tests -> [(reverse Tests) Env]
  [[P _ _] | Rest] Env Tests -> (tests Rest Env Tests) where (= P (intern "_"))
  [[P T X] | Rest] Env Tests ->
    (tests Rest [[P T X] | Env] Tests) where (and (variable? P) (= [] (assoc P Env)))
  [[P T X] | Rest] Env Tests ->
    (let Old (assoc P Env)
      (if (= T (hd (tl Old)))
          (tests Rest Env [(test T X (hd (tl (tl Old)))) | Tests])
          (error "different types for repeated variable ~A" P))) where (variable? P)
  [[P T X] | Rest] Env Tests ->
    (tests Rest Env [(test T X P) | Tests])
    where (or (and (= T boolean) (element? P [true false]))
              (and (element? T (integers)) (fits? T P)))
  [P | _] _ _ -> (error "unsupported literal pattern ~S" P))

(define bindings
  [] E -> E
  [[P _ X] | Rest] E -> [let P X (bindings Rest E)])

(define conjunction
  [A] -> A
  [A | Rest] -> [if A (conjunction Rest) false])

(define complete?
  [[= X true]] [[= X false]] -> true
  [[= X false]] [[= X true]] -> true
  _ _ -> false)

(define rules
  Params Forms Prior Trace ->
    (let Row (row Params Forms [])
         Test (tests (hd Row) [] [])
      (pattern-rule Params (hd (tl Row)) Prior (hd Test) (hd (tl Test)) Trace)))

(define pattern-rule
  Params [Arrow E where Guard | Rest] _ Tests Env Trace ->
    (let Conditions (append Tests [(guard Guard Env Trace)])
      [if (conjunction Conditions) (bindings Env E)
          (rules Params Rest [] Trace)])
    where (and (= Arrow (intern "->")) (cons? Rest))
  Params [Arrow E | Rest] Prior Tests Env Trace ->
    (let Body (bindings Env E)
      (cases (or (= Tests []) (complete? Prior Tests))
             (if (= Rest []) Body (error "clause after exhaustive match"))
             (= Rest []) (error "non-exhaustive match, supply a final case")
             true [if (conjunction Tests) Body (rules Params Rest Tests Trace)]))
    where (= Arrow (intern "->"))
  _ _ _ _ _ _ -> (error "expected an ordinary clause and a final unguarded case"))

(define params
  [T --> More] Form -> [[(fresh-parameter Form) T] | (params More Form)]
  _ _ -> [])

(define head-form
  [} | _] -> [}]
  [X | Rest] -> [X | (head-form Rest)])

(define simple?
  [T --> More] [X | Rest] Seen ->
    (and (variable? X) (not (element? X Seen)) (simple? More Rest [X | Seen]))
  _ [Arrow _] _ -> (= Arrow (intern "->"))
  _ _ _ -> false)

\\ Retain the original definition in the collector. Abstract and concrete
\\ checks share this expansion.
(define normal
  [--> i32] Form _ -> Form
  Sig [define F { | Rest] Trace ->
    (let Body (clause Sig Rest)
         Form [define F { | Rest]
      (if (simple? Sig Body [])
          Form
          (let Params (params Sig Form)
               Expr (rules Params Body [] Trace)
            (append (head-form Form) (map (function hd) Params) [(intern "->") Expr]))))
  _ Form _ -> (error "expected typed definition ~S" Form)))
