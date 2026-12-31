# Grammars over bytes

[lib/grammar.shen](../lib/grammar.shen) adds `defgrammar`, Shen-YACC's notation for parsers that read
[byte views](buffers.md) instead of lists. Each definition compiles to an ordinary function over a buffer, a
position and an end, which reads bytes with the same inline primitives a scanner written by hand would use, and
allocates nothing but the values its rules build. Load its module, `grammar`, before the
grammars, which must be in a file read after it, and can be [typed](#types):

```shen
(defgrammar <letter> B where (and (>= B 97) (<= B 122));)
(defgrammar <name> (+ <letter>);)
(defgrammar <space> (* 32);)
(defgrammar <names>
  (text <name>) <space> "," <space> <names> := [<name> | <names>];
  (text <name>) := [<name>];)
(defgrammar <list>
  "[" <space> (require <names> <space> "]" "expected names, then ]") := <names>;)
```

```sh
shen-jit eval -m grammar -l names.shen \
  -e '(grammar.parse <list> (buffer.from-string "[ab, cd ]") (/. At Message [error At Message]))' \
  -e '(grammar.parse <list> (buffer.from-string "[ab,]") (/. At Message [error At Message]))'
```

The first gives `["ab" "cd"]`, and the second `[error 1 "expected names, then ]"]`.

## Rules

A definition names a rule, which must be a symbol in angle brackets, perhaps after a prefix, as
`http.<token>` is. Its alternatives end with `;`, and each is a sequence of items, then perhaps `:=`
and a value, then perhaps `where` and a guard:

```shen
(defgrammar <digit> B := (- B 48) where (and (>= B 48) (<= B 57));)
```

| Item | Matches |
| --- | --- |
| `13`, a number from 0 to 255 | That byte |
| `"HTTP/"`, a string | Its bytes in order, as UTF-8 |
| `B`, a variable | Any byte, bound to B for what follows |
| `_` | Any byte |
| `<rule>` | That rule |
| `(<rule> Arguments...)` | That rule, given arguments for its parameters |
| `<e>` | Nothing: an empty alternative |
| `<end>` | Nothing, at the end of the input |
| `(* Item)`, `(+ Item)` | Item as many times as it matches, or at least once |
| `(? Item)` | Item, or nothing |
| `(text <rule>)`, `(span <rule>)` | The rule, whose name then stands for the string, or the view, of the bytes it matched |
| `(read-span <rule>)` | The matched bytes as a `buffer.read-view` |
| `(require Items... Message)` | The items, or the parse stops with Message |
| `(where Guard)` | Nothing, when Guard is true |
| `(at P)` | Nothing, binding P to the position, so that a guard can bound a length; [read from a reader](#reading-as-input-arrives), its position in the stream |
| `(u16-be N)`, `(u32-be N)` | Two or four bytes, bound to N as an unsigned big-endian number |
| `(skip N)` | N bytes of anything, N an expression, such as a length read before them; nothing if N is negative |

Alternatives are tried in order, and the first that matches wins: a later failure never comes back to
try the next one. `(*` and `(+` take as many as they can, and never give any back, so `(* <letter>) <letter>`
never matches. They take one item each: to repeat a sequence, give it a rule of its own. A repetition
runs as a loop, in constant stack, however long the input, and stops at an item that matches nothing.

A rule can take parameters, named after it in parentheses. They can be used in guards, values, messages and the
arguments of other calls, so a grammar can carry a limit or a byte it found. An item cannot bind a parameter's
name again:

```shen
(defgrammar (<list> Depth)
  "[" (require (where (< Depth 64)) "nesting too deep") (* (<list> (+ Depth 1))) "]";)
(defgrammar (<not> Q) B where (not (= B Q));)
(defgrammar <quoted> Q (* (<not> Q)) Q2 := Q where (= Q Q2);)
```

The rule's value is named by its name, as for any other, and an entry point gives the first arguments, as in
`(grammar.match? (<list> 0) View)`.

## Values

A rule with `:=` has a value, which its caller names by the rule's name, and a variable in the syntax
names the byte it matched:

```shen
(defgrammar <digits> (+ <digit>);)
(defgrammar <decimal> (text <digits>) "." <digit> := [<digits> <digit>];)
```

`<decimal>` gives `["12" 3]` for `12.3`.

A rule matched twice in one alternative is named for the later match, and a match inside a repetition,
the first of a `(+` included, does not replace a value named before it. A rule without `:=` has no value:
naming it is refused when the grammar is defined, and so is naming a rule matched only inside a
repetition. Repetitions build no lists: a list is a recursive rule, as `<names>` is above.

Values cost what they build and nothing more. Rules pass positions, not values, so matching allocates
nothing, and a rule's value is read only where its caller names it. `(text <rule>)` copies the bytes into
a string, and `(span <rule>)` makes a writable view, once the alternative has matched, unless a
later item in it names them: an alternative that fails after a capture does not build it.

On a writable input view, both kinds of span share its storage. On a
[read-only view](buffers.md#reading-strings-without-copying), `read-span` shares the input
and `span` copies just the matched bytes so that the result can be written. On a reader
both copy the capture because the reader reuses its window.

## Errors

A rule that does not match lets its caller try another alternative. `(require Items... Message)` instead
says that once the parse gets there, the items must match: if they don't, the parse stops, and reports
Message and the position where the items began. Alternatives do not retry a failed require, and
repetitions do not swallow one. The message is an expression, which can name what was matched before the
require, though not what it requires:

```shen
(defgrammar <setting>
  (text <name>) "=" (require (text <digits>) (make-string "~A wants digits" <name>)) := [<name> <digits>];)
```

For `port=x`, this reports `"port wants digits"` at position 5. `(where Guard)` puts a check on values
inside a require, as in `(require <digit> (where (<= <digit> 1)) "unsupported version")`.

A guard after `where`, at the end of an alternative, is tested once all of the alternative has matched, and
when it fails, the next alternative reads the same input again. In a rule that matches the rest of a list by
matching itself, each level can then double the work of refusing bad input. Test what decides an alternative
with a `(where Guard)` item as soon as what it needs is read, or make the rest of the alternative a `require`
once it is known.

A grammar parses a complete span: it does not tell input that ended early from input that is wrong. A
caller that reads in pieces collects one unit first, such as a line or a frame, and parses that. A require
that fails because the span ended reports the span's end as its position.

## Running a grammar

| Function | What it does |
| --- | --- |
| `(grammar.parse <rule> View Fail)` | The rule's value, if it matches the whole view. Otherwise `(Fail Position Message)`. The rule can be `(<rule> Arguments...)` |
| `(grammar.match? <rule> View)` | Whether the rule matches the whole view |
| `(grammar.parse-read <rule> View Fail)` | Parse a `buffer.read-view`, such as `(buffer.string-view Text)` |
| `(grammar.match-read? <rule> View)` | Whether the rule matches the whole read-only view |
| `(grammar.parse-range <rule> Storage Start End Fail)` | The same as `grammar.parse`, over bytes from Start to End in a buffer's storage, for a library that has already checked them |

The message given to Fail is a require's, `"no match"` when no alternative matched and nothing was
required, or `"trailing input"` at the first byte the rule left. Positions count from the start of the
view's owner, as `buffer.offset` does. With the rule named in the call, as above, the call to it is
direct; a rule passed as a value is called through `fn`, which costs a little more. Fail can raise an
error of the caller's own, or return a value, which `grammar.parse` then returns.

A definition becomes `(define <rule> Buffer At End State -> ...)`, which returns the position after its
match, or -1 when it does not match, and -2 when a require failed. A repetition becomes a function of
its own, `<rule>/1` and so on, which loops by calling itself. A file is read whole before any of it runs,
so `defgrammar` records each rule's arity as it is read, so that rules can call each other in any order,
and a rule's loops compile at their first call, when the functions defined before it exist. Isolates
cannot compile: `(grammar.finish)`, in the builder, compiles the loops of every rule defined so far and
prepares the read variants of the rules that `grammar.read` names, so call it before spawning isolates that
parse, as `http.listen` does, and before saving an image, which then carries them. `shen-jit build` calls it before
it saves a program. Calling it again covers what was defined since, and typed code can call it, as its type is
`(--> boolean)`; in an isolate, and in a [closed program](modules.md#closed-builds), it does nothing. In an isolate, a
loop or variant never made is refused, saying to call it. Until one is made, what stands for it is not sealed, and it
is sealed if sealing is on when it is made.
A byte class, a rule that is only `B where Guard`, is not called by the rules read after it: they test the
byte in place, so that `(+ <tchar>)` is one loop with no call per byte, and a loop over a class is called only
if its first byte matches. When a loop compiles, it evaluates each class's guard for all 256 bytes and tests a
table from then on, so a class's guard must depend only on its byte; one that raises for some byte, or calls a
function defined after the rule, stays a test. A loop over a class and nothing else, such as `(+ <tchar>)`, is
then one call of [`bytes.span`](bytes.md), native code that takes the whole run, about twice as fast as the
loop; read from a reader, it takes what has arrived and goes on as more does. Other small rules that do not name themselves are compiled in place too, up to three
deep. So define a grammar's parts before the rules that use them; a rule redefined later is not seen where an
earlier definition was compiled in place. A rule's alternatives read their input in turn, each failing straight
to the next. A rule compiled in place hands its end and its value to what follows it, which is copied into each
of its alternatives while the copies stay small, so that nothing goes through the parse's state. A rule that
ends in a match of itself, giving that match's value, with
no guard, and has after that alternative only ones that match the end or nothing, runs as a loop, as a
repetition does: an accumulator such as `(<sum> Acc) <item> (<sum> (+ Acc <item>)) := <sum>; <end> := Acc;`
takes no stack however long its input.

## Reading as input arrives

`(grammar.read <rule> Reader Fail)` parses one value from an [I/O reader](io.md) as its bytes arrive. It does
not need the value framed first, and it never parses again from the start: a rule
that reaches the end of what has arrived waits for the reader to fill more, under the reader's own deadline,
and goes on where it was.

| Result | When |
| --- | --- |
| `(:result.ok [Value])` | The rule matched; its bytes are consumed, and what follows stays in the reader |
| `(:result.ok [])` | The input ended before a value began |
| `(:result.err Error)` | The reader failed or timed out, even after the rule had matched what came before; nothing is consumed, so a later read can try again |
| `(Fail Position Message)` | A syntax error, at its position in the stream; `"input ended"` if the input ended inside a value |

The parse reads in place, in the reader's buffer, and consumes nothing until the value is complete, so a
value can be no larger than the reader's capacity: a larger one fails with `"input exceeds the limit"`. The
limit counts every byte the parse looks at, so a value whose end only the byte after it shows, as a number's
does, needs room for that byte too.
`(grammar.read-within <rule> Reader Limit Fail)` sets a smaller limit, which counts what the reader already holds. Views made by `span` own their bytes
here, as the reader's buffer is reused. The rule matches a prefix of the input, so a rule that should stop
only at the end says so with `<end>`.

The first `grammar.read` of a rule compiles a second version of it, and of the rules it calls, whose bounds
checks wait for input; parsing a complete view is unchanged by it. A rule defined again has its version
compiled again at its next read, though not where an earlier definition was compiled in place. `(grammar.prepare <rule>)` compiles them
ahead, outside any deadline, as a server does when it starts listening. A task blocks while its parse
waits, as it does for any read, so each connection reads in a task of its own.

## Types

A rule can have a signature after its name, as a `defcc` rule can: `{==> Value}` gives the type of its
value, and `{T1 --> T2 ==> Value}` the types of its parameters too, with spaces around the arrows, as in
any signature. Each alternative of a typed rule has `:=`, and names only typed rules' values. Loaded under
`(tc +)`, each alternative is checked: its value has the rule's type, its guards are booleans, its messages
are strings, and the arguments it gives a typed rule have the types of its parameters. In an alternative,
a byte variable, `(at P)` and a binary field are fixnums ([Numbers by kind](numbers.md)), compared and
computed with `fx<`, `fx+` and the rest, `(text <rule>)` is a string, `(span <rule>)` a `buffer.view`, and a
typed rule named in a value has its value's type:

```shen
(defgrammar <digit> {==> fixnum} B := (fx- B 48) where (and (fx>= B 48) (fx<= B 57));)
(defgrammar (<number> Acc) {fixnum ==> fixnum}
  <digit> (<number> (fx+ (fx* 10 Acc) <digit>)) := <number>;
  <digit> := (fx+ (fx* 10 Acc) <digit>);)
(defgrammar <numbers> {==> (list fixnum)}
  (<number> 0) "," <numbers> := [<number> | <numbers>];
  (<number> 0) := [<number>];)

(define numbers
  {string --> (list fixnum)}
  Text -> (grammar.parse <numbers> (buffer.from-string Text) (/. At Message (error "~A at ~A" Message At))))
```

```sh
shen-jit eval -m grammar -e '(tc +)' -l numbers.shen -e '(numbers "1,22,333")'
```

This gives `[1 22 333]`. Rules without a value need no signature, and typed rules can
match them. The alternatives are checked as the clauses of a function, `<rule>.types`, so an error names
the alternative, as in `type error in rule 2 of <numbers>.types`. A file is read whole before it is
checked, so the arguments a typed rule gives a rule defined after it are checked too, and that rule must
then be typed; a rule defined before it need not be. A typed rule is compiled after the form defining it,
but its variables are checked as it is defined, as a definition's are.

In typed code, `grammar.parse`, `grammar.match?`, `grammar.read` and `grammar.read-within` of a typed
rule call functions that the signature declares: `<rule>.parse`, of type `T1 --> ... --> buffer.view -->
(fixnum --> string --> Value) --> Value`, `<rule>.match?`, of type `T1 --> ... --> buffer.view -->
boolean`, and `<rule>.read`, of type `T1 --> ... --> io.reader --> fixnum --> (fixnum --> string -->
(io.result (option.t Value))) --> (io.result (option.t Value))`, whose fixnum is the limit.
The failure callback returns the same result type or raises. A rule whose value is an empty list
produces `(:result.ok [[]])`. Clean EOF produces `(:result.ok [])`. See [optional values](option.md). `grammar.parse-range` is not typed. The loader would not accept a rule's own function, which has no
type, so under `(tc +)` each rule is compiled as a repetition is. Under `(tc -)` a
signature changes nothing in how a rule runs.

In a [typed program](modules.md#typed-programs), or wherever `(optimise +)` holds as the rules load, a typed
rule whose alternatives typechecked compiles as the program's own definitions do, with its types: its positions
and the bytes it reads stay in machine registers, its repetitions are loops there, and the typed rules they match
are compiled into them. A rule that holds code that did not typecheck compiles as before: an untyped rule's guard
compiled in place, an argument given to an untyped rule that is not a variable or a constant, or a class's guard
that stays a test. A rule compiles at its first call, which in a running program is not sealed, so that its
repetitions call themselves; `(grammar.finish)`, called as the typed source loads, compiles every rule sealed, in
the order they were defined, so that a rule defined after those it matches can take them in.

Code that parses again and again without allocating, as a server does for each packet, has two more entry
points, which take a `grammar.state`, made once with `(grammar.state)` and kept, and a range of a view, from
offset A to offset E in it:

| Function | Type | What it does |
| --- | --- | --- |
| `<rule>.parse-at` | `T1 --> ... --> grammar.state --> buffer.view --> fixnum --> fixnum --> (fixnum --> string --> Value) --> Value` | Parses the whole range, as `<rule>.parse` parses a view |
| `<rule>.end-at` | `T1 --> ... --> grammar.state --> buffer.view --> fixnum --> fixnum --> fixnum` | Matches a prefix of the range, and gives the offset in the view where the match ends, -1 if it does not match, or -2 if a require failed |

They allocate nothing but the values the rules build, where `<rule>.parse` makes a state and its caller a view
of the range. A range outside the view raises. `(grammar.finish)` has a type, so a typed library can make its
rules' loops as it loads.

## Compared with defcc

`defgrammar` keeps `defcc`'s notation where the meaning is the same: alternatives ended by `;`, `:=`,
`where`, `<e>`, variables, `_`, and a rule named in a value standing for its value. It reads bytes, not
lists, so a number or a string is a terminal, and patterns in brackets are not. Its signatures type values
and parameters, where `defcc`'s type the input too, as it is always bytes here. It has no `<!>`, and adds
parameters, repetition, captures, requires, binary fields and reading from a reader as input arrives.
