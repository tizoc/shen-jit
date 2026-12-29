(shen.x.namespace shen0.syntax
  (externals [storage.program-lock storage.unlock storage.publish #storage.space.roots #value.vm.cleared
              pages.write wrap+ usize build handle encoder.op ffi.callback fn shl shr low usize.of-halves])
  (export standalone builder runner dynamic on-true on-false write lock roots bind-value emitter callbacks rex modrm
          packed-name)

\\ Select the release role before checking and pruning the call graph.
(define builder [_ Full _] -> Full)
(define runner [_ _ Closed] -> Closed)
(define standalone [_ _ Normal] -> Normal)
(define dynamic [_ _ Linked] -> Linked)

\\ These are hosted Shen functions. The two conditional forms are
\\ for discarded effects, where the unused arm returns integer zero.
(define on-true [_ Test Action] -> [if Test Action 0])
(define on-false [_ Test Action] -> [if Test 0 Action])

\\ Require stable variables in cleanup expressions. The generated
\\ binding scopes only over cleanup, never over the caller's body.
(define result-name
  [H | T] R -> (result-name T (result-name H R))
  R R -> (intern (cn (str R) "X"))
  _ R -> R)

(define scope
  Before Body After ->
    (let R (result-name After (intern "ScopedResult"))
      [let (intern "_") Before R Body [do After R]]))

(define write
  [_ H Body] -> (scope [pages.write H 1] Body [pages.write H 0]) where (variable? H))

(define lock
  [_ VM Body] -> (scope [storage.program-lock VM] Body [storage.unlock VM 0]) where (variable? VM)
  [_ VM Shared Body] ->
    (scope [if Shared [storage.program-lock VM] 0] Body [if Shared [storage.unlock VM 0] 0])
    where (and (variable? VM) (variable? Shared)))

\\ Publish only after the caller has initialized the slots.
(define roots
  [_ VM I N Body] ->
    (scope [storage.publish VM #storage.space.roots [wrap+ I N]]
           Body
           [storage.publish VM #storage.space.roots I])
    where (and (variable? VM) (variable? I)))

\\ Bind each value in turn. The first cleared one, which means that an
\\ error was raised, is the result, and the rest does not run.
(define bind-value
  [_ X V Body] -> [let X V [if [= X #value.vm.cleared] X Body]] where (variable? X)
  [L X V | More] -> (bind-value [L X V [L | More]]))

\\ Every direct emitter has a build handle followed by up to three
\\ machine words. Keep the operand names and order visible at each site.
(define emitter
  [_ Name Op | Args] ->
    (let E (intern "E")
         Types (mapcan (/. X [usize -->]) Args)
         Padding (cases (= Args []) [0 0 0] (= (length Args) 1) [0 0]
                        (= (length Args) 2) [0] true [])
         Call [encoder.op E Op | (append Args Padding)]
      [define Name (intern "{") [handle build] -->
       | (append Types [usize (intern "}") E] Args [-> Call])]))

(define callbacks
  [_ T | Fields] -> [do | (map (callback T) Fields)] where (variable? T))

(define callback
  T [Name Value] -> [(intern (cn "table." (cn (str Name) "->"))) T Value]
  T Name -> (callback T [Name [ffi.callback [fn Name]]]))

\\ R and M supply the same register bits in both x86 instruction paths.
(define rex [_ W R M] -> [wrap+ W [shl [shr R 3] 2] [shr M 3]])
(define modrm
  [_ R M] -> [wrap+ [shl [low R] 3] [low M]]
  [_ Mode R M] -> [wrap+ Mode [shl [low R] 3] [low M]])

\\ What objects.short-name makes of a symbol with this name: the length
\\ in the lowest byte, then the name's bytes upwards.
(define packed-name
  [_ Name] ->
    (let Codes (map (/. C (string->n C)) (explode Name))
      (packed (append [(length Codes) | Codes] [0 0 0 0 0 0 0])))
    where (and (string? Name) (not (= Name "")) (<= (length (explode Name)) 7))
  _ -> (error "expected (packed-name String) of one to seven bytes"))

(define packed
  [A B C D | High] -> [usize.of-halves (little-endian High 4) (little-endian [A B C D] 4)])

(define little-endian
  _ 0 -> 0
  [B | Bytes] N -> (+ B (* 256 (little-endian Bytes (- N 1))))))
