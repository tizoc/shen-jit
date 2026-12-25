(shen.x.namespace shen0
  (use shen-jit)
  (externals [handle base ... array u8 i64 word.t ref usize read-field write-field construct err first float i32 main make ok pre.bind pre.discard pre.failure pre.get
              pre.invoke pre.ok? pre.put pre.success result.t second usize.inc])
  (export scalar? field-width)

\\ A value declaration supplies a nominal type and its private operations.
\\ Keep the layout small enough for two machine words.
(define scalar?
  T -> (element? T [float boolean | (integers)]))

(define member
  T K -> (intern (cn (str T) (cn "." (str K)))))

(define valid-key?
  T K -> (and (name? K) (not (= K make)) (not (= "%" (pos (str K) 0)))
              (not (element? (member T K) [pre.get pre.put pre.invoke pre.bind usize.inc pre.discard pre.ok? pre.success pre.failure result.t]))
              (= [] (assoc (member T K) (value *ops*)))))

(define members
  _ [] _ -> []
  T [[K : U] | More] Seen ->
    [[K U (member T K)] | (members T More [K | Seen])]
    where (and (valid-key? T K) (not (element? K Seen)) (scalar? U))
  T _ _ -> (error "expected distinct immutable scalar fields in ~A" T))

(define record-name?
  T -> (and (name? T) (not (scalar? T)) (not (element? T [number string symbol main]))))

(define value-type
  T Fields -> [T | (members T Fields [])]
    where (and (record-name? T) (element? (length Fields) [1 2]))
  T _ -> (error "expected one or two fields in value record ~A" T))

\\ A mutable declaration has a distinct key [ref T]. Fields keep
\\ byte offsets. An array of one still requires an index.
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
  i32 -> 4
  T -> 8 where (element? T [i64 usize word.t])
  T -> (error "expected mutable field type or fixed array, got ~S" T))

(define field-shape
  [array E N] _ -> [E N] where (and (symbol? E) (shen-jit.fixnum? N) (> N 0) (<= N 4096))
  [handle T] Vs -> [[handle T] []] where (cons? (assoc [handle T] Vs))
  E _ -> [E []] where (symbol? E)
  U _ -> (error "expected mutable field type or fixed array, got ~S" U))

(define record-type
  T Fields Vs -> [[ref T] | (record-fields T Fields [] 0 1 Vs)]
    where (and (record-name? T) (cons? Fields))
  T _ _ -> (error "invalid mutable record ~S" T))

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
  T [[K I] | Rest] ->
    (let Get (member T K)
         Set (intern (cn (str Get) "->"))
         Address (intern (cn (str Get) "-address"))
      [[Get [word-get T I] [[handle T] --> usize]]
       [Set [word-set T I] [[handle T] --> [usize --> i32]]]
       [Address [word-address T I] [[handle T] --> usize]] | (word-api T Rest)])
    where (and (valid-key? T K) (not (= K base)))
  T _ -> (error "invalid word field in ~A" T))

(define api
  [[handle T] | Fields] ->
    [[(member T make) as-word [usize --> [handle T]]]
     [(member T base) as-word [[handle T] --> usize]] | (word-api T Fields)]
  [[ref T] _ | Fields] -> (mapcan (/. Field (field-api T Field)) Fields)
  [T [_ A F]] -> [[(member T make) construct [A --> T]] [F first [T --> A]]]
  [T [_ A F] [_ B G]] ->
    [[(member T make) construct [A --> [B --> T]]] [F first [T --> A]] [G second [T --> B]]])

(define field
  K Fields -> (let Field (assoc K Fields)
                (if (= Field []) (error "unknown field ~A" K) Field)))

(define labels
  [] _ _ -> []
  [K Arrow V | Rest] Fields Seen ->
    [[K V] | (labels Rest Fields [K | Seen])]
    where (and (= Arrow (intern "<-")) (not (= [] (assoc K Fields))) (not (element? K Seen)))
  Labels _ _ -> (error "invalid field labels ~S" Labels))

\\ Evaluate labelled constructors in written order, even if reversed.
(define make-value
  T [[K _ _]] [[K E]] _ -> [(member T make) E]
  T [[K _ _] [L _ _]] [[K E] [L D]] _ -> [(member T make) E D]
  T [[K _ _] [L U _]] [[L D] [K E]] Trace ->
    (let X (fresh-parameter [D E])
         Initial (if (element? U (integers))
                     (rewrite Trace (trace.expression Trace) (freeze [type D U]))
                     D)
      [let X Initial [(member T make) E X]])
  T _ _ _ -> (error "missing fields in ~A constructor" T))

(define fresh-parameter
  Source -> (let X (gensym (protect Param))
              (if (> (occurrences X Source) 0) (fresh-parameter Source) X)))

(define expand
  E Vs Trace -> (rewrite Trace E (freeze (expand-list E Vs Trace))) where (cons? E)
  E _ _ -> E)

(define expand-list
  [: T | Labels] Vs Trace ->
    (let Fields (tl (field T Vs))
      (make-value T Fields (labels (map (/. X (expand X Vs Trace)) Labels) Fields []) Trace))
  E Vs Trace -> (map (/. X (expand X Vs Trace)) E))

\\ Flatten a record pattern into scalar projections. Omitted fields need ...
(define project-fields
  [] [] _ _ -> []
  [] _ _ true -> []
  [[K P] | Rest] Fields X Partial ->
    (let Field (field K Fields)
      [[P (hd (tl Field)) [(hd (tl (tl Field))) X]]
       | (project-fields Rest (remove Field Fields) X Partial)])
  _ _ _ _ -> (error "incomplete record pattern"))

(define match-field
  [: ok P] [result.t [_ * A]] X _ ->
    [[true boolean [pre.ok? X]] [P A [pre.success X]]]
  [: err P] [result.t [E * _]] X _ ->
    [[false boolean [pre.ok? X]] [P E [pre.failure X]]]
  [: T | Labels] T X Vs ->
    (let Fields (tl (field T Vs))
         Rev (reverse Labels)
         Partial (and (cons? Rev) (= ... (hd Rev)))
         Parts (labels (if Partial (reverse (tl Rev)) Labels) Fields [])
      (project-fields Parts Fields X Partial))
  P T X _ -> [[P T X]] where (not (cons? P))
  P T _ _ -> (error "invalid ~A pattern ~S" T P))

(define row
  [] Rest _ Acc -> [(reverse Acc) Rest]
  [[X T] | Params] [P | Rest] Vs Acc ->
    (row Params Rest Vs (append (reverse (match-field P T X Vs)) Acc))
  _ _ _ _ -> (error "missing pattern"))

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
  Params Forms Vs Prior Trace ->
    (let Row (row Params Forms Vs [])
         Test (tests (hd Row) [] [])
      (pattern-rule Params (hd (tl Row)) Vs Prior (hd Test) (hd (tl Test)) Trace)))

(define pattern-rule
  Params [Arrow E where Guard | Rest] Vs _ Tests Env Trace ->
    (let Conditions (append Tests [(guard Guard Env Trace)])
      [if (conjunction Conditions) (bindings Env (expand E Vs Trace))
          (rules Params Rest Vs [] Trace)])
    where (and (= Arrow (intern "->")) (cons? Rest))
  Params [Arrow E | Rest] Vs Prior Tests Env Trace ->
    (let Body (bindings Env (expand E Vs Trace))
      (cases (or (= Tests []) (complete? Prior Tests))
             (if (= Rest []) Body (error "clause after exhaustive match"))
             (= Rest []) (error "non-exhaustive match, supply a final case")
             true [if (conjunction Tests) Body (rules Params Rest Vs Tests Trace)]))
    where (= Arrow (intern "->"))
  _ _ _ _ _ _ _ -> (error "expected an ordinary clause and a final unguarded case"))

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
\\ checks share this expansion without installing a hosted defstruct.
(define normal
  [--> i32] Form Vs Trace -> (if (= Vs []) Form (expand Form Vs Trace))
  Sig [define F { | Rest] Vs Trace ->
    (let Body (clause Sig Rest)
         Form [define F { | Rest]
      (if (simple? Sig Body [])
          (if (= Vs []) Form (expand Form Vs Trace))
          (let Params (params Sig Form)
               Expr (rules Params Body Vs [] Trace)
            (append (head-form Form) (map (function hd) Params) [(intern "->") Expr]))))
  _ Form _ _ -> (error "expected typed definition ~S" Form)))
