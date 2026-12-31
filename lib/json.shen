\\ Complete UTF-8 JSON over byte views. Module json.
\\ Numbers decode to lossless [number Token] values; native numbers can also be encoded.

(shen.x.namespace json
  (use bytes)
  (use option)
  (use result)
  (import result ok)
  (use buffer)
  (use grammar)
  (use io)
  (use shen-jit)
  (import struct defstruct)
  (externals [? at byte-limit defgrammar depth-limit object require read-span text])
  (shadow <e> array read value)
  (export from-string from-number from-array from-null empty-object array decode decode-read encode integer json.number => number
    json.string => string option parse read stringify value object null)

(define scan-fail
  I What -> (error "json: byte ~A: ~A" I What))

(define scan-byte
  Data I End -> (if (< I End) (shen-jit.u8 Data I) (scan-fail I "unexpected end")))

(define scan-continuation?
  B -> (and (>= B 128) (<= B 191)))

(define scan-utf8-width
  Data I End ->
    (let B (scan-byte Data I End)
      (cond ((< B 128) 1)
            ((and (>= B 194) (<= B 223)
                  (scan-continuation? (scan-byte Data (+ I 1) End))) 2)
            ((and (>= B 224) (<= B 239)
                  (let C (scan-byte Data (+ I 1) End)
                    (and (scan-continuation? C)
                         (or (not (= B 224)) (>= C 160))
                         (or (not (= B 237)) (< C 160))))
                  (scan-continuation? (scan-byte Data (+ I 2) End))) 3)
            ((and (>= B 240) (<= B 244)
                  (let C (scan-byte Data (+ I 1) End)
                    (and (scan-continuation? C)
                         (or (not (= B 240)) (>= C 144))
                         (or (not (= B 244)) (< C 144))))
                  (scan-continuation? (scan-byte Data (+ I 2) End))
                  (scan-continuation? (scan-byte Data (+ I 3) End))) 4)
            (true (scan-fail I "invalid UTF-8")))))

\\ Only <escaped> reaches this decoder. <escape> already required four hex digits
\\ after each u. Letters in either case have low nibbles 1..6, for values 10..15.
(define scan-hex
  B -> (if (< B 65) (- B 48) (+ 9 (shen-jit.bit-and B 15))))

(define scan-hex4
  Data I ->
    (+ (* 4096 (scan-hex (shen-jit.u8 Data I)))
       (+ (* 256 (scan-hex (shen-jit.u8 Data (+ I 1))))
          (+ (* 16 (scan-hex (shen-jit.u8 Data (+ I 2))))
             (scan-hex (shen-jit.u8 Data (+ I 3)))))))

\\ A JSON scalar always uses UTF-8, including scalars below 256.
(define scan-scalar
  Out K N ->
    (cond ((< N 128) (do (shen-jit.u8! Out K N) (+ K 1)))
          ((< N 2048)
            (do (shen-jit.u8! Out K (+ 192 (shen-jit.shift-right N 6)))
                (shen-jit.u8! Out (+ K 1) (+ 128 (shen-jit.bit-and N 63))) (+ K 2)))
          ((< N 65536)
            (do (shen-jit.u8! Out K (+ 224 (shen-jit.shift-right N 12)))
                (shen-jit.u8! Out (+ K 1) (+ 128 (shen-jit.bit-and (shen-jit.shift-right N 6) 63)))
                (shen-jit.u8! Out (+ K 2) (+ 128 (shen-jit.bit-and N 63))) (+ K 3)))
          (true
            (do (shen-jit.u8! Out K (+ 240 (shen-jit.shift-right N 18)))
                (shen-jit.u8! Out (+ K 1) (+ 128 (shen-jit.bit-and (shen-jit.shift-right N 12) 63)))
                (shen-jit.u8! Out (+ K 2) (+ 128 (shen-jit.bit-and (shen-jit.shift-right N 6) 63)))
                (shen-jit.u8! Out (+ K 3) (+ 128 (shen-jit.bit-and N 63))) (+ K 4)))))

(define scan-unicode
  Data I Stop Out K Shift ->
    (let N (scan-hex4 Data (+ I 2))
      (cond ((and (>= N 55296) (<= N 56319))
              (if (and (< (+ I 7) Stop) (= (shen-jit.u8 Data (+ I 6)) 92)
                       (= (shen-jit.u8 Data (+ I 7)) 117))
                  (let Low (scan-hex4 Data (+ I 8))
                    (if (and (>= Low 56320) (<= Low 57343))
                        (scan-decode Data (+ I 12) Stop Out
                          (scan-scalar Out K (+ 65536 (+ (* (- N 55296) 1024) (- Low 56320)))) Shift)
                        (scan-fail (+ I Shift) "invalid low surrogate")))
                  (scan-fail (+ I Shift) "missing low surrogate")))
            ((and (>= N 56320) (<= N 57343)) (scan-fail (+ I Shift) "unpaired low surrogate"))
            (true (scan-decode Data (+ I 6) Stop Out (scan-scalar Out K N) Shift)))))

(define scan-decode
  _ I I _ K _ -> K
  Data I Stop Out K Shift ->
    (let B (shen-jit.u8 Data I)
      (if (= B 92)
          (let E (shen-jit.u8 Data (+ I 1))
            (if (= E 117)
                (scan-unicode Data I Stop Out K Shift)
                (let Byte (cond ((or (= E 34) (= E 47) (= E 92)) E)
                                 ((= E 98) 8) ((= E 102) 12) ((= E 110) 10)
                                 ((= E 114) 13) ((= E 116) 9)
                                 (true (scan-fail (+ I Shift) "invalid escape")))
                  (do (shen-jit.u8! Out K Byte)
                      (scan-decode Data (+ I 2) Stop Out (+ K 1) Shift)))))
          \\ The grammar has checked the text, so what runs to the next escape is copied as it is.
          (let Run (- (bytes.find Data I Stop 92) I)
            (do (shen-jit.copy-bytes Out K Data I Run)
                (scan-decode Data (+ I Run) Stop Out (+ K Run) Shift))))))

\\ V is the span the grammar made, and At its position, which errors count from: read from a
\\ reader, the span is a copy, and At is its position in the stream.
(define unescape
  V At -> (let Start (buffer.view.start V) Stop (buffer.view.end V) Out (shen-jit.bytes (- Stop Start))
            (shen-jit.bytes->string Out 0
              (scan-decode (buffer.view.owner V) Start Stop Out 0 (- At Start)))))

\\ The keys an object has had so far, to refuse one twice: a list of up to 8, as comparing a few keys
\\ costs less than making a dictionary and hashing each key into it, then a dictionary of up to 256, then
\\ a tree, which hashes nothing. Whoever writes the JSON picks its keys, and can pick ones that all hash
\\ alike, for a time quadratic in how many the dictionary takes.
(define key-set
  -> (vector-> (vector 1) 1 []))

(define new-key?
  Seen Key -> (new-key-in? Seen Key (<-vector Seen 1) 0))

(define new-key-in?
  _ Key [Key | _] _ -> false
  Seen Key [_ | Keys] N -> (new-key-in? Seen Key Keys (+ N 1))
  Seen Key [] N -> (do (vector-> Seen 1 [Key | (<-vector Seen 1)]) true) where (< N 8)
  Seen Key [] _ -> (let Dict (keys-dict (<-vector Seen 1) (shen.dict 32))
                        _ (vector-> Seen 1 Dict)
                     (new-key-in? Seen Key Dict 0))
  Seen Key Dict _ -> (new-key-hashed? Seen Key Dict) where (shen.dict? Dict)
  Seen Key _ _ -> (plant Seen Key))

(define new-key-hashed?
  Seen Key Dict -> (let Keys (shen.dict-keys Dict)
                        _ (vector-> Seen 1 (hd Keys))
                     (do (plant-keys Seen (tl Keys)) (plant Seen Key)))
      where (= (shen.dict-count Dict) 256)
  _ Key Dict -> (if (trap-error (shen.<-dict Dict Key) (/. E false))
                    false
                    (do (shen.dict-> Dict Key true) true)))

(define keys-dict
  [] Dict -> Dict
  [Key | Keys] Dict -> (do (shen.dict-> Dict Key true) (keys-dict Keys Dict)))

(define plant-keys
  _ [] -> true
  Seen [Key | Keys] -> (do (plant Seen Key) (plant-keys Seen Keys)))

\\ A crit-bit tree. A leaf is a key. The keys below a branch share the bytes before its index, and differ
\\ there in its bit: those with it clear are on its left. An index never falls on the way down, nor does a
\\ bit come twice for one, so no choice of keys makes a path longer than the bits of a key.
(defstruct branch
  index
  bit
  (mutable left)
  (mutable right))

\\ A key's byte, or 0 past its end, which no byte gives.
(define digit
  Key I -> (if (< I (shen-jit.bytes-length Key)) (+ 256 (shen-jit.u8 Key I)) 0))

(define left?
  Key Branch -> (= (shen-jit.bit-and (digit Key (branch.index Branch)) (branch.bit Branch)) 0))

(define down
  Key Branch -> (if (left? Key Branch) (branch.left Branch) (branch.right Branch)))

\\ The leaf that Key leads to shares the longest start with it of all the keys.
(define nearest
  _ Leaf -> Leaf where (string? Leaf)
  Key Branch -> (nearest Key (down Key Branch)))

\\ False, and no change, if the tree has Key.
(define plant
  Seen Key -> (let Leaf (nearest Key (<-vector Seen 1))
                (if (= Key Leaf) false (plant-at Seen Key Leaf (parting Key Leaf 0)))))

(define parting
  A B I -> (if (= (digit A I) (digit B I)) (parting A B (+ I 1)) I))

(define plant-at
  Seen Key Leaf I -> (let Digit (digit Key I)
                          Bit (low-bit (shen-jit.bit-xor Digit (digit Leaf I)))
                          Left? (= (shen-jit.bit-and Digit Bit) 0)
                       (graft Seen Key I Bit Left? [] (<-vector Seen 1))))

(define low-bit
  X -> (shen-jit.bit-and X (- 0 X)))

\\ Key's branch goes above the first one with a later index, or above a leaf.
(define graft
  Seen Key I Bit Left? Above X ->
    (if (or (string? X) (> (branch.index X) I))
        (let Branch (if Left? (branch.make I Bit Key X) (branch.make I Bit X Key))
          (do (cases (empty? Above) (vector-> Seen 1 Branch)
                     (left? Key Above) (branch.left-> Above Branch)
                     true (branch.right-> Above Branch))
              true))
        (graft Seen Key I Bit Left? X (down Key X))))

(defgrammar <ws-byte> B where (or (= B 32) (= B 10) (= B 13) (= B 9));)
(defgrammar <ws> (* <ws-byte>);)

(defgrammar <digit> B where (and (>= B 48) (<= B 57));)
(defgrammar <nonzero> B where (and (>= B 49) (<= B 57));)
(defgrammar <e> B where (or (= B 69) (= B 101));)
(defgrammar <sign> B where (or (= B 43) (= B 45));)
(defgrammar <int> 48; <nonzero> (* <digit>);)
(defgrammar <fraction> 46 (require (+ <digit>) "expected digits");)
(defgrammar <exponent> <e> (? <sign>) (require (+ <digit>) "expected digits");)
(defgrammar <integer> 45 (require <int> "expected integer"); <int>;)
(defgrammar <number> <integer> (? <fraction>) (? <exponent>);)

\\ A string's bytes are its text unless it has escapes, which the decoder above turns into bytes.
(defgrammar <plain> B where (and (>= B 32) (< B 128) (not (= B 34)) (not (= B 92)));)
(defgrammar <tail> B where (scan-continuation? B);)
\\ Each byte is checked before any byte after it is read, so that the closing quote ends a string
\\ read from a reader without waiting for more input, also after a lead byte.
(defgrammar <utf8> B (where (and (>= B 194) (<= B 244))) (<sequence> B);)
(defgrammar (<sequence> B)
  (where (<= B 223)) <tail>;
  C (where (and (>= B 224) (<= B 239) (scan-continuation? C)
                (or (not (= B 224)) (>= C 160)) (or (not (= B 237)) (< C 160)))) <tail>;
  C (where (and (>= B 240) (scan-continuation? C)
                (or (not (= B 240)) (>= C 144)) (or (not (= B 244)) (< C 144)))) <tail> <tail>;)
(defgrammar <char> (+ <plain>); <utf8>;)
(defgrammar <raw> (* <char>);)
(defgrammar <hex> B where (or (and (>= B 48) (<= B 57)) (and (>= B 65) (<= B 70)) (and (>= B 97) (<= B 102)));)
(defgrammar <escape>
  117 (require <hex> <hex> <hex> <hex> "invalid Unicode escape");
  B where (or (= B 34) (= B 47) (= B 92) (= B 98) (= B 102) (= B 110) (= B 114) (= B 116));)
(defgrammar <part> <char>; 92 (require <escape> "invalid escape");)
(defgrammar <escaped> (* <part>);)
(defgrammar <string>
  34 (text <raw>) 34 := <raw>;
  34 (at P) (read-span <escaped>) (require 34 "unterminated string") := (unescape <escaped> P);)

\\ Depth counts the containers around a value; a container at the limit is refused.
(defgrammar (<value> Depth Limit)
  <string> := <string>;
  "n" (require "ull" "invalid literal") := null;
  "t" (require "rue" "invalid literal") := true;
  "f" (require "alse" "invalid literal") := false;
  "[" (require (where (< Depth Limit)) "nesting limit") <ws> (<elements> (+ Depth 1) Limit)
    := <elements>;
  "{" (require (where (< Depth Limit)) "nesting limit") <ws> (<members> (+ Depth 1) Limit (key-set))
    := [object | <members>];
  (text <number>) := [number <number>];)

(defgrammar (<elements> Depth Limit)
  "]" := [];
  (require (<value> Depth Limit) "expected value") <ws> (<more> Depth Limit)
    := [<value> | <more>];)

(defgrammar (<more> Depth Limit)
  "]" := [];
  "," <ws> (require (<value> Depth Limit) "expected value") <ws> (<more> Depth Limit)
    := [<value> | <more>];
  (require (where false) "expected comma or closing bracket") := [];)

(defgrammar (<members> Depth Limit Seen)
  "}" := [];
  (require (<member> Depth Limit Seen) "expected object key") <ws> (<more-members> Depth Limit Seen)
    := [<member> | <more-members>];)

(defgrammar (<more-members> Depth Limit Seen)
  "}" := [];
  "," <ws> (require (<member> Depth Limit Seen) "expected object key") <ws>
    (<more-members> Depth Limit Seen) := [<member> | <more-members>];
  (require (where false) "expected comma or closing brace") := [];)

(defgrammar (<member> Depth Limit Seen)
  <string> (require (where (new-key? Seen <string>)) "duplicate object key")
  <ws> (require ":" "expected colon") <ws> (require (<value> Depth Limit) "expected value")
    := [<string> <value>];)

(defgrammar (<document> Limit)
  <ws> (require (<value> 0 Limit) "expected value") <ws> := <value>;)

(defgrammar <token> (text <number>) := [number <number>];)

\\ From a reader: the whitespace before a value, and the value; what follows stays unread, as
\\ reading on would wait for the next value. Whitespace and then the end is the end.
(defgrammar (<next> Limit)
  <ws> <end> := end;
  <ws> (require (<value> 0 Limit) "expected value") := <value>;)

(define read
  R Options -> (read-result (grammar.read (<next> (snd (options Options))) R (function scan-fail))))

(define read-result
  (:ok [end]) -> (ok [])
  Result -> Result)

\\ The complete string and checked views give the grammar the same absolute byte
\\ range. The string needs no descriptor, and a slice keeps its original offsets.
(define decode-range
  Data Start End Limits ->
    (if (> (- End Start) (fst Limits))
        (error "json: input exceeds byte limit")
        (grammar.parse-range (<document> (snd Limits)) Data Start End
          (/. At Message (syntax Data End At Message)))))

\\ At the end of the input, whatever was expected, the input ended. A string that stopped short
\\ did so at a control byte or at bytes that are not UTF-8.
(define syntax
  _ End At _ -> (scan-fail At "unexpected end") where (>= At End)
  Data _ At "unterminated string" ->
    (scan-fail At (if (< (shen-jit.u8 Data At) 32) "unescaped control byte" "invalid UTF-8"))
  _ _ At Message -> (scan-fail At Message))

(define options
  Options -> (configure Options 1048576 128 []))

(define configure
  [] Bytes Depth _ -> (@p Bytes Depth)
  [[Name Value] | Rest] Bytes Depth Seen ->
    (let _ (if (element? Name Seen) (error "json: duplicate option") true)
         N (buffer.index Value)
      (cases (= Name byte-limit) (configure Rest N Depth [Name | Seen])
             (= Name depth-limit)
               (if (<= N 256) (configure Rest Bytes N [Name | Seen])
                   (error "json: depth limit must be 0..256"))
             true (error "json: unknown option")))
  _ _ _ _ -> (error "json: options must be [Name Number] pairs"))

(define decode
  View Options -> (decode-read (buffer.read-only (buffer.check View)) Options))

(define decode-read
  View Options ->
    (let Limits (options Options) V (buffer.read-check View)
      (decode-range (buffer.view.owner V) (buffer.view.start V) (buffer.view.end V) Limits)))

(define decode-source
  Data Options -> (decode-range Data 0 (shen-jit.bytes-length Data) (options Options)))

(declare decode-source [buffer.source --> [[list option] --> value]])

\\ A string value, or an array's values; any other value raises.
(define json.string
  S -> S where (string? S)
  _ -> (error "json: not a string"))

(define array
  [number | _] -> (error "json: not an array")
  [object | _] -> (error "json: not an array")
  Values -> Values where (or (= Values []) (cons? Values))
  _ -> (error "json: not an array"))

\\ A token is checked where it is, and an integer's digits read there.
(define json.number
  Token -> (grammar.parse-range <token> Token 0 (shen-jit.bytes-length Token)
             (/. At Message (error "json: invalid number token"))))

(define integer
  [number Token] ->
    (let _ (json.number Token)
         Negative (= (shen-jit.u8 Token 0) 45)
         Value (integer-digits Token (if Negative 1 0) (shen-jit.bytes-length Token) 0 (if Negative 2 1))
      (if Negative Value (- 0 Value)))
  N -> (shen-jit.bit-or N 0) where (number? N)
  _ -> (error "json: expected an integer"))

(define integer-digits
  _ At At N _ -> N
  B At End N Last ->
    (let Digit (- (shen-jit.u8 B At) 48)
      (if (and (>= Digit 0) (<= Digit 9)
               (>= N -230584300921369395)
               (or (> N -230584300921369395) (<= Digit Last)))
          (integer-digits B (+ At 1) End (- (* N 10) Digit) Last)
          (error "json: number is not a decimal integer in the fixnum range"))))

(define put-text
  Out Text -> (buffer.append-string! Out Text 0 (shen-jit.bytes-length Text)))

(define hex-digit
  N -> (pos "0123456789abcdef" N))

(define escape
  34 -> "c#92;c#34;"
  92 -> "c#92;c#92;"
  8 -> "c#92;b"
  9 -> "c#92;t"
  10 -> "c#92;n"
  12 -> "c#92;f"
  13 -> "c#92;r"
  N -> (cn "c#92;u00" (cn (hex-digit (shen-jit.shift-right N 4))
                          (hex-digit (shen-jit.bit-and N 15)))))

\\ A string's bytes are read where they are, and appended a run at a time, an ASCII byte stepped over
\\ without asking how wide it is: copying each string first took a sixth of encoding.
(define emit-string
  Out Text ->
    (let _ (buffer.append-byte! Out 34)
      (emit-string-run Out Text 0 0 (shen-jit.bytes-length Text) "c#34;")))

\\ After a key, its closing quote, the colon and a string value's opening quote go out together.
(define emit-member
  Out Key Value _ _ ->
    (let _ (emit-string-run Out Key 0 0 (shen-jit.bytes-length Key) "c#34;:c#34;")
      (emit-string-run Out Value 0 0 (shen-jit.bytes-length Value) "c#34;"))
      where (string? Value)
  Out Key Value Depth Limit ->
    (do (emit-string-run Out Key 0 0 (shen-jit.bytes-length Key) "c#34;:") (emit Out Value Depth Limit)))

\\ The bytes that go out as they are run up to one to escape, or past ASCII, whose sequence is
\\ checked before it is stepped over.
(define emit-string-run
  Out Text Start At End Close ->
    (let Stop (bytes.span Text At End (bytes.class [[32 33] [35 91] [93 127]]))
      (cases (= Stop End)
               (do (buffer.append-string! Out Text Start End) (put-text Out Close))
             (< (shen-jit.u8 Text Stop) 128)
               (do (buffer.append-string! Out Text Start Stop)
                   (put-text Out (escape (shen-jit.u8 Text Stop)))
                   (emit-string-run Out Text (+ Stop 1) (+ Stop 1) End Close))
             true (emit-string-run Out Text Start (+ Stop (scan-utf8-width Text Stop End)) End Close))))

(define container-depth
  Depth Limit -> (if (< Depth Limit) (+ Depth 1) (error "json: nesting limit")))

(define emit
  Out null _ _ -> (put-text Out "null")
  Out true _ _ -> (put-text Out "true")
  Out false _ _ -> (put-text Out "false")
  Out Text _ _ -> (emit-string Out Text) where (string? Text)
  Out N _ _ -> (emit-number Out (str N)) where (number? N)
  Out [number Token] _ _ -> (emit-number Out Token)
  Out [object | Members] Depth Limit ->
    (let Next (container-depth Depth Limit)
         _ (buffer.append-byte! Out 123)
      (emit-members Out Members Next Limit (key-set) false))
  Out Values Depth Limit ->
    (let Next (container-depth Depth Limit)
         _ (buffer.append-byte! Out 91)
      (emit-elements Out Values Next Limit false)) where (or (empty? Values) (cons? Values))
  _ _ _ _ -> (error "json: not a JSON value"))

(define emit-number
  Out Token -> (do (json.number Token) (put-text Out Token)))

(define emit-elements
  Out [] _ _ _ -> (buffer.append-byte! Out 93)
  Out [Value | Rest] Depth Limit Comma ->
    (do (if Comma (buffer.append-byte! Out 44) Out)
        (emit Out Value Depth Limit)
        (emit-elements Out Rest Depth Limit true))
  _ _ _ _ _ -> (error "json: array must be a proper list"))

(define emit-members
  Out [] _ _ _ _ -> (buffer.append-byte! Out 125)
  Out [[Key Value] | Rest] Depth Limit Seen Comma ->
    (let _ (if (string? Key) true (error "json: object keys must be strings"))
         _ (if (new-key? Seen Key) true (error "json: duplicate object key"))
      (do (put-text Out (if Comma ",c#34;" "c#34;"))
          (emit-member Out Key Value Depth Limit)
          (emit-members Out Rest Depth Limit Seen true)))
  _ _ _ _ _ _ -> (error "json: object members must be [Key Value] pairs"))

(define encode
  Value Options ->
    (let Limits (options Options)
         Out (buffer.builder (fst Limits))
         _ (emit Out Value 0 (snd Limits))
      (buffer.finish Out)))

\\ Strings, numbers, Booleans and arrays widen when a JSON value is expected.
\\ Accessors such as json.string and json.array check the value's shape.
(datatype t
  S : string;
  ___________________________
  S : (- value);

  N : number;
  ___________________________
  N : (- value);

  ___________________________
  null : (- value);

  B : boolean;
  ___________________________
  B : (- value);

  Token : string;
  ===========================
  [number Token] : value;

  Values : (list value);
  ___________________________
  Values : (- value);

  Key : string; Value : value;
  ===========================
  [Key Value] : member;

  \\ [object] also has a list type. Introduce it only when the caller expects JSON.
  ___________________________
  [object] : (- value);

  if (not (empty? Members))
  Members : (list member);
  ___________________________
  [object | Members] : value;

  Members : (list member) >> Goal;
  ___________________________
  [object | Members] : value >> Goal;

  N : fixnum;
  ___________________________
  [byte-limit N] : option;

  N : number;
  ___________________________
  [depth-limit N] : option;)

(declare decode-read [buffer.read-view --> [[list option] --> value]])
(declare decode [buffer.view --> [[list option] --> value]])
(declare read [io.reader --> [[list option] --> [result.t [io.error * [option.t value]]]]])
(declare json.number [string --> value])
(declare json.string [value --> string])
(declare array [value --> [list value]])
(declare integer [value --> number])
(declare encode [value --> [[list option] --> buffer.view]])

)
