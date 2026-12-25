"""Dictionary probes, flat fields and nested terms against the production JIT."""


def cases():
    yield """(let V (absvector 1) _ (address-> V 0 1)
                  E (trap-error (hd V) (/. X X))
                  _ (address-> V 0 2) _ (shen-jit.collect)
                  First (error-to-string E) _ (address-> V 0 3)
               [First (error-to-string E)])"""
    yield "(shen-jit.append [] [x])"
    yield "(let X (shen-jit.append [a b c] [d e]) _ (shen-jit.collect) X)"
    yield "(shen-jit.append [x] y)"
    yield "(trap-error (shen-jit.append [a b | c] []) (/. E (error-to-string E)))"
    for n in (0, 1, 5, 32, 8192):
        yield f"""(let A (shen-jit.filled-vector {n} x)
                       B (shen-jit.filled-vector {n} x)
                       V (= A B) _ (shen-jit.collect)
                    [V (= A B) (if (= A B) yes no)])"""
    yield """(let A (shen-jit.filled-vector 1024 x) B (shen-jit.filled-vector 1024 x)
                  _ (address-> A 1023 [1]) _ (address-> B 1023 [(shen-jit.float 1)])
                  V (= A B) _ (address-> B 1023 [0])
               [V (= A B)])"""
    yield """(let E (trap-error (<-address (absvector 1) (cn "bad" " index")) (/. X X))
                  _ (shen-jit.collect)
               [(error-to-string E) (error-to-string E)])"""
    yield """(define probe-index I -> (trap-error (<-address (absvector 1) I) (/. E E)))"""
    yield """(let _ (probe-index 3) E (probe-index (cn "bad" " index"))
                  _ (shen-jit.collect) (error-to-string E))"""
    yield '(define m32-slot S -> (trap-error (value S) (/. E missing)))'
    yield '(define m32-put X -> (set m32-key X))'
    yield '(define m32-get X -> (trap-error (value m32-key) (/. E missing)))'
    yield '[(m32-slot m32-key) (m32-get 0)]'
    yield '(do (m32-put [a b]) (shen-jit.collect) [(m32-slot m32-key) (m32-get 0)])'
    yield '(do (m32-put [c]) [(m32-slot 2) (m32-get 0)])'
    yield '(trap-error (trap-error (simple-error "inner") (/. E (simple-error "outer"))) (/. E (error-to-string E)))'
    yield '(trap-error (simple-error 3) (/. E ignored))'
    yield '(trap-error (simple-error 3) (/. E (error-to-string E)))'
    yield '(define captured-error M -> (trap-error (simple-error M) (/. E E)))'
    yield '(let E (captured-error (cn "computed" " text")) _ (shen-jit.collect) (error-to-string E))'
    yield '(define symbol-text X -> (str X))'
    yield '[ (symbol-text a) (symbol-text 1) (symbol-text "b") ]'
    for key, probe in [('a', 'a'), ('1', '(shen-jit.float 1)'), ('1.5', '1.5'),
                       ('"abc"', '(cn "a" "bc")'), ('[1 a]', '[(shen-jit.float 1) a]'),
                       ('(@v a 1 <>)', '(@v a (shen-jit.float 1) <>)')]:
        yield f"""(let D (shen.dict 1) K {key} P {probe}
                       _ (shen.dict-> D K 41)
                       _ (shen.dict-> D P 42)
                       _ (shen-jit.collect)
                       V (shen.<-dict D K)
                       _ (shen.dict-rm D P)
                    [V (shen.dict-count D)])"""
    for a, b in (("a", "b"), ("0", "(shen-jit.float 0)"), ("[1]", "[]"),
                 ('(cn "a" "b")', '"ab"'), ('"a"', '"b"'),
                 ("(@v a b <>)", "(isolate.share (@v a b <>))")):
        yield f"""(let A {a} B {b}
                    [(= (@v 0 A 1 <>) (@v 0 B 1 <>))
                     (= [1 2 3 | A] [1 2 3 | B])
                     (= [A B | 1] [B A | 2])])"""
    yield "(define hash-prefix 0 X -> X  N X -> (hash-prefix (- N 1) [N | X]))"
    for n in (0, 1, 253, 254, 255, 256):
        for tail in ("[]", "a", "[[x] 1]", '["x" "abcd" "abcdefgh" [1] 2]'):
            yield f"(shen-jit.hash (hash-prefix {n} {tail}) 999983)"
    for length in (*range(10), 17):
        key = '"' + "abcdefghijklmnopq"[:length] + '"'
        yield f"(shen-jit.hash {key} 999983)"
        yield f"""(let S (cn {key} (n->string 0))
                       B (shen-jit.bytes {length})
                       V (shen-jit.filled-vector 3 S)
                    (shen-jit.hash [V [{key} S] B | S] 999983))"""
        yield f"""(let D (shen.dict 4) K {key} Q (cn "" K)
                       _ (shen.dict-> D K 0)
                       _ (shen.dict-> D Q [1 2])
                       _ (shen-jit.collect)
                    [(shen.<-dict D K) (shen.dict-count D)])"""
    # Insert and update at the same site across several bucket doublings.
    yield """(define fill-buckets
               D 0 -> D
               D N -> (do (shen.dict-> D [bucket "key" N] [N])
                           (fill-buckets D (- N 1))))"""
    yield """(let D (fill-buckets (shen.dict 1) 80)
                  _ (shen-jit.collect) _ (fill-buckets D 80)
                  _ (shen.dict-> D key 42) _ (shen-jit.collect)
               [(shen.dict-count D) (shen.<-dict D key) (shen.<-dict D [bucket "key" 37])])"""
    # Same padded payload word, different lengths. Alternate probes
    # across a collection, including an update.
    yield """(let D (shen.dict 16) A "x" B (cn A (n->string 0))
                  _ (shen.dict-> D A 1) _ (shen.dict-> D B 2)
                  _ (shen-jit.collect) _ (shen.dict-> D A 3)
               [(shen.<-dict D B) (shen.<-dict D A)
                (shen-jit.hash B 999983) (shen-jit.hash A 999983)])"""
    # Warm the short hash, move both strings and use a distinct copy.
    # A one-bucket table forces header, tag and payload collisions.
    for key in ('"a"', '"abcd"', '"abcdefgh"', '(cn "a" (n->string 0))'):
        yield f"""(let D (shen.dict 1) K {key} _ (shen.dict-> D K 41)
                       Q (cn "" K) _ (shen-jit.dict-find D Q) _ (shen-jit.collect)
                    [(shen-jit.same? Q K) (shen.<-dict D Q)])"""
    for other in ('"a"', '"ac"', '123', 'a', '[a]', '(absvector 0)'):
        yield f"""(let D (absvector 3) _ (address-> D 1 2)
                       X [[{other} | 1] ["ab" | 2]] _ (address-> D 2 (shen-jit.filled-vector 1 X))
                       K (cn "a" "b") _ (shen-jit.dict-find D K)
                    (shen.<-dict D K))"""
    # Cycle through short keys at one probe site, then repeat with moved
    # keys. Some keys collide in the hash cache or the bucket array.
    yield """(define rotate-put
               _ [] -> done
               D [K | Rest] -> (do (shen.dict-> D K (cn K "!")) (rotate-put D Rest)))"""
    yield """(let Keys (map (/. X (cn "key-" (str X))) [1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16])
                  D (shen.dict 100) _ (rotate-put D Keys)
                  _ (shen-jit.collect) _ (rotate-put D Keys)
               [(shen.dict-count D) (map (/. K (shen.<-dict D K)) Keys)])"""
    yield """(let K (isolate.share "shared") X (isolate.share [[K | 1]])
                  D (absvector 3) _ (address-> D 1 1) _ (address-> D 2 (shen-jit.filled-vector 1 X))
                  _ (shen-jit.dict-find D K)
               [(trap-error (shen-jit.dict-put D K 2) (/. E blocked))
                (shen-jit.dict-find D K)])"""
    # Comparing equal short strings uses the register that held the
    # entry address. The write check must still protect that entry.
    yield """(let K (isolate.share (cn "abc" "def")) X (isolate.share [[K | 1]])
                  Q (isolate.share (cn "abcd" "ef"))
                  D (absvector 3) _ (address-> D 1 1) _ (address-> D 2 (shen-jit.filled-vector 1 X))
                  _ (shen-jit.dict-find D Q)
               [(shen-jit.same? Q K) (trap-error (shen-jit.dict-put D Q 2) (/. E blocked))
                (shen.<-dict D K)])"""
    # A mutable dictionary may contain an entry in permanent storage.
    yield """(let X (isolate.share [[a | 1]])
                  D (absvector 3) _ (address-> D 1 1) _ (address-> D 2 (shen-jit.filled-vector 1 X))
               [(trap-error (shen-jit.dict-put D a 2) (/. E blocked))
                (shen-jit.dict-find D a)])"""
    # Growth would relink a shared cell or a private cell with a
    # shared entry. Reject either before changing the table.
    for chain in ('(isolate.share [[a | 1]])', '[(isolate.share [a | 1])]'):
        yield f"""(let X {chain}
                       D (absvector 3) _ (address-> D 1 1) _ (address-> D 2 (shen-jit.filled-vector 1 X))
                    [(trap-error (shen-jit.dict-put D b 2) (/. E blocked))
                     (shen.dict-count D) (shen-jit.dict-find D a) (shen-jit.dict-find D b)])"""
    # Zero hashes to the first bucket. Growth must validate the other
    # bucket too, before installing the new key.
    for bad in ('broken', '[broken]'):
        yield f"""(let B (shen-jit.filled-vector 2 []) _ (address-> B 1 {bad})
                       D (shen-jit.absvector3 dictionary 2 B)
                    [(trap-error (shen-jit.dict-put D 0 2) (/. E blocked))
                     (shen.dict-count D) (shen-jit.dict-find D 0)])"""
    # A match deeper in the same bucket still updates the old entry.
    yield """(let D (absvector 3) _ (address-> D 1 2)
                  _ (address-> D 2 (shen-jit.filled-vector 1 [[b | 1] [a | 2]]))
                  _ (shen-jit.dict-put D a 3)
               [(shen-jit.dict-find D a) (shen-jit.dict-find D b)])"""
    for bucket in ("a", "[a]", "[[b | 1] | bad]"):
        yield f"""(let D (@v shen.dictionary 1 (shen-jit.filled-vector 1 {bucket}) <>)
                    (trap-error (shen-jit.dict-find D a) (/. E bad)))"""


def check(guest, host, evaluate):
    lines = list(cases())
    expected = evaluate(host, lines).splitlines()
    actual = evaluate(guest, lines).splitlines()
    assert len(expected) == len(actual) == len(lines), (expected, actual)
    for expr, want, got in zip(lines, expected, actual):
        assert want == got, (expr, want, got)
    print(len(lines), "dictionary and term comparisons matched")
