/* Closed programs (docs/modules.md, docs/design.md): what an entry point can reach, found by reading
   installed bytecode and data, and an image of that alone.

   A node is a function cell, the arity beside one, a constant slot or a global slot, by its place in
   consecutive ranges, or an object, numbered as it is met. Zero is none. Nothing here allocates in
   the heap, so addresses hold throughout. Saving ends the process, and so does what cannot be
   closed, so all of this is kept once, for the process.

   A function that is only ever called by its name has its parameters followed into what its callers
   pass, so that a name that isolate.spawn-each or fn is given is known where it is given. What each
   code object does with its parameters, and what calls each, is found by reading them all again
   until nothing new comes of it.

   A closed program can no more compile than an isolate can, and what asks (shen-jit.builder?) is
   told so: what only the builder would do is not followed. */
#include "file.h"
#include "ops.h"

#include <stdlib.h>
#include <string.h>

/* Facts about slots, never heap roots. Keep literal symbols, strings, fixnums and
   Booleans as they are. A pair tag on a symbol records only a known list head.
   Indices 0..63 are parameters, 64..127 are their list heads. */
typedef V Fact;
#define ANY V_CLEARED     /* unknown, but not the property table */
#define TABLE V_FORWARD   /* possibly the property table */
#define PROCEDURE V_NONE  /* a procedure already kept */
enum { PARAMETERS = 64 };

static Fact parameter(size_t i) { return (V)i << 8 | PVAR_TAG; }
static Fact headed(V symbol) { return tagged(ptr(symbol), TAG_PAIR); }

static Fact known(V v)
{
    if (is_symbol(v) || is_fix(v) || is_boolean(v) || is_type(v, T_STRING))
        return v;
    if (is_pair(v) && is_symbol(ptr(v)[0]))
        return headed(ptr(v)[0]);
    return is_proc(v) ? PROCEDURE : ANY;
}

static Fact head(Fact v)
{
    if (is_pair(v))
        return tagged(ptr(v), TAG_SYMBOL);
    return is_pvar(v) && pvar_offset(v) < PARAMETERS ? parameter(pvar_offset(v) + PARAMETERS) : ANY;
}

/* A disagreement loses precision, but never loses a possible property table. */
static void merge_into(Fact *slot, Fact value, bool *progress)
{
    if (*slot == value)
        return;
    Fact merged = *slot == TABLE || value == TABLE ? TABLE : ANY;
    if (merged != *slot) {
        *slot = merged;
        *progress = true;
    }
}

/* How a name is used. */
typedef enum { CALLED, ARITY, READ, WRITTEN, TAG, USES } Use;

typedef struct {
    V value;
    size_t parent;     /* the node that reached it */
    union {
        size_t place;  /* while marking, a code object's in codes, plus one */
        size_t offset; /* then, in its part of the image */
    };
    unsigned char part;
    bool kept, tag;
} Node;

typedef struct {
    size_t node, outer;       /* outer: the place of the code it is nested in, plus one */
    bool made, escapes;       /* something makes its closures; they are called other than by name */
    uint64_t names[2][USES];  /* a bit for each parameter that is used as a name, or whose head is */
    size_t ncaptures;
    Fact *captures;
    uint32_t *words;          /* decoded on the first visit, relocated after marking */
    size_t length, labels;
    bool backward;
} Code;

typedef struct {
    V subject, attribute; /* of any subject, if it is ANY */
} Property;

static VM *vm;
static const char *output; /* removed if the program cannot be closed */
static size_t cells, constants, globals, objects; /* where each range of nodes starts */
static size_t *slots; /* the parent of each slot that is kept, plus one */
static AddrMap numbers = ADDR_MAP_INIT(numbers);
static Node *nodes;
static Code *codes;
static size_t *queue; /* the nodes kept, in order */
static V *tags;       /* the symbols that are first in a vector */
static Property *properties;
static size_t nnodes, ncodes, queued, visited, ntags, nproperties;
static size_t node;   /* whose dependencies are being read */
static V keeps, dispatch, accessors, substitutions; /* accessors: get, put and unput */
static V property_name, property_table;
static size_t property_slot, isolate_slot;
static size_t has_properties, spawns, prints; /* the first to read the property table, start an isolate or print */
static bool hooked[2], changed;

static _Noreturn void end(void)
{
    sj_remove(output);
    exit(1);
}

static void *memory(void *p)
{
    if (!p) {
        fputs("shen-jit: closed build: out of memory\n", stderr);
        end();
    }
    return p;
}

/* Room through index n. Each growing array has one growth site. */
#define GROW(array, n)                                                                              \
    do {                                                                                            \
        static size_t capacity;                                                                     \
        array = memory(grow_array(array, &capacity, n, sizeof *array, 256));                        \
    } while (0)

static V find(const char *name) { return symbol_find(vm, name, strlen(name)); }

static bool take(V *list, V *item)
{
    if (!is_pair(*list))
        return false;
    *item = ptr(*list)[0];
    *list = ptr(*list)[1];
    return true;
}

static V binding(V name) { return is_symbol(name) ? *cell_function(vm, symbol_cell(name)) : V_CLEARED; }

static bool is_closure(V v) { return is_proc(v) && hdr_type(ptr(v)[0]) == T_CLOSURE; }

/* A closed program has these in place of kernel functions, unless it replaces them itself. */
static V substitute(V value)
{
    if (is_proc(value))
        for (V rows = substitutions, row; take(&rows, &row);)
            if (ptr(row)[0] == value)
                return ptr(row)[1];
    return value;
}

/* ---------------------------------------------------------------------------------------------
   Nodes. */

static Node *object(size_t id) { return &nodes[id - objects]; }

static size_t object_id(V value)
{
    value = substitute(value);
    if (!is_ptr(value))
        return 0;
    size_t id = addr_map_get(&numbers, (uintptr_t)ptr(value));
    if (id)
        return id;
    GROW(nodes, nnodes);
    id = objects + nnodes;
    if (!addr_map_put(&numbers, (uintptr_t)ptr(value), id))
        memory(NULL);
    nodes[nnodes++] = (Node){.value = value, .part = is_symbol(value) ? IMAGE_SYMBOLS :
                             in_program(vm, ptr(value)) ? IMAGE_PROGRAM : IMAGE_HEAP};
    return id;
}

static size_t cell_id(V name) { return cells + 2 * symbol_cell(name); }

static size_t global_id(V name)
{
    size_t slot = is_symbol(name) ? symbol_global(name) : 0;
    return slot ? globals + slot : 0;
}

static bool kept(size_t id) { return id && (id < objects ? slots[id] != 0 : object(id)->kept); }

static void keep(size_t id)
{
    if (!id || kept(id))
        return;
    GROW(queue, queued);
    queue[queued++] = id;
    changed = true;
    if (id < objects) {
        slots[id] = node + 1;
    } else {
        object(id)->kept = true;
        object(id)->parent = node;
    }
}

static void keep_value(V value) { keep(object_id(value)); }

static void keep_global(V name)
{
    keep_value(name);
    keep(global_id(name));
}

static void set(bool *flag)
{
    changed = changed || !*flag;
    *flag = true;
}

static void note(size_t *first)
{
    changed = changed || !*first;
    *first = *first ? *first : node;
}

/* A code object's place in codes, plus one. */
static size_t code_place(V code)
{
    size_t id = object_id(code);
    if (!object(id)->place) {
        GROW(codes, ncodes);
        codes[ncodes++] = (Code){.node = id};
        object(id)->place = ncodes;
    }
    return object(id)->place;
}

/* Until the next call of this, which may move it. */
static Code *code_of(V code)
{
    size_t place = code_place(code);
    return &codes[place - 1];
}

/* A value, which anything may call if it is a procedure. */
static void keep_escaping(V value)
{
    value = substitute(value);
    if (is_closure(value))
        set(&code_of(ptr(value)[CLO_CODE])->escapes);
    keep_value(value);
}

/* A name, whose function anything may call. */
static void keep_function(V name)
{
    if (is_symbol(name)) {
        keep(cell_id(name));
        keep_escaping(binding(name));
    }
}

/* ---------------------------------------------------------------------------------------------
   Reading code. */

/* The current source location, also used by --dispatch and diagnostics. */
static size_t reading, root; /* places in codes, which may move as dependencies are followed */
static const uint64_t *code;
typedef struct { V name; size_t end; } Inline;
static size_t ninlined;
static Inline *inlined; /* outermost first */

/* Shared scratch storage. read_code clears reachability for a new body.
   Slot facts at a label are valid only once that label has been reached. */
static Fact *now;          /* the current frame, then one frame per label */
static bool *reached;
static uint32_t *handlers; /* labels of the handlers that may be in place */

typedef struct {
    size_t frame;
    Fact *at_labels;
    size_t nhandlers;
    bool live, again; /* code comes here, a label gained facts */
} Flow;

static const char *const worker_hooks[2][2] = {
    {"shen-jit.*at-end*", "shen-jit.isolate-ending"}, {"shen-jit.*guards-dead*", "shen-jit.run-at-end"}
};
static const char isolate_flag[] = "shen-jit.*isolate*";
static const char not_through_get[] = "*property-vector* other than through get, put and unput";

/* The name of a code object or a global, for a diagnostic, or []. */
static V node_name(size_t id)
{
    if (id >= objects)
        return is_type(object(id)->value, T_CODE) ? ptr(object(id)->value)[CODE_NAME] : V_NIL;
    for (size_t cell = 0; id >= globals && cell < (constants - cells) / 2; cell++) {
        V sym = cell_symbol(vm, cell);
        if (global_id(sym) == id)
            return sym;
    }
    return V_NIL;
}

static void print_name(V name, const char *after)
{
    V text = ptr(name)[SYM_NAME];
    fprintf(stderr, "%.*s%s", (int)string_length(text), string_bytes(text), after);
}

/* Ends the process, as the program cannot be closed, saying what it needs and the way there from its
   entry point: with a name, if that has one, and the caller to declare it for, if that would do. */
static _Noreturn void refuse(const char *why, V name, V caller)
{
    V names[32];
    size_t n = 0;
    for (size_t i = ninlined; i-- && n < 8;)
        names[n++] = inlined[i].name;
    for (size_t id = node; id && n < sizeof names / sizeof names[0];) {
        V through = node_name(id);
        if (is_symbol(through))
            names[n++] = through;
        id = id < objects ? slots[id] - 1 : object(id)->parent;
    }
    fputs("shen-jit: closed build: ", stderr);
    while (n)
        print_name(names[--n], " -> ");
    fprintf(stderr, "requires %s", why);
    if (is_symbol(name))
        print_name(name, "");
    if (is_symbol(caller)) {
        fputs(" (declare it with --dispatch ", stderr);
        print_name(caller, " FUNCTION)");
    }
    fputc('\n', stderr);
    end();
}

/* What --dispatch knows this code by: the functions inlined around here, then its own name and those
   of what it is nested in, from the innermost out. V_NIL after the last. */
static V caller_name(size_t i)
{
    if (i < ninlined)
        return inlined[ninlined - 1 - i].name;
    i -= ninlined;
    for (size_t place = reading + 1; place; place = codes[place - 1].outer) {
        V name = ptr(object(codes[place - 1].node)->value)[CODE_NAME];
        if (is_proc(binding(name)) && i-- == 0)
            return name;
    }
    return V_NIL;
}

/* A name that is computed, for what op does: those that --dispatch declares, if it declares any. */
static void computed(Use use, V op)
{
    if (use == TAG)
        return; /* as docs/modules.md says */
    if (use == READ || use == WRITTEN)
        refuse("a computed global name in ", op, V_NIL);
    bool declared = false;
    V name;
    for (size_t i = 0; (name = caller_name(i)) != V_NIL; i++)
        for (V rows = dispatch, row; take(&rows, &row);)
            if (ptr(row)[0] == name) {
                V target = ptr(ptr(row)[1])[0];
                declared = true;
                if (use == ARITY)
                    keep(cell_id(target) + 1);
                else
                    keep_function(target);
            }
    if (!declared)
        refuse("a computed function name in ", op, caller_name(0));
}

/* What a closed program cannot have: evaluation, and what raises as it was not made before saving. */
static void check_function(V name)
{
    static const char *const evaluators[] = {"eval", "eval-kl", "shen-jit.eval-kl"};
    for (size_t i = 0; i < sizeof evaluators / sizeof evaluators[0]; i++)
        if (symbol_named(name, evaluators[i]))
            refuse("", name, V_NIL);
    if (symbol_named(name, "shen-jit.unprepared"))
        refuse("what was not prepared before it was saved", V_NIL, V_NIL);
}

/* Whether this is shen-jit.call-target, whose names were shen-jit.target's, where they were followed. */
static bool calls_target(void)
{
    V name;
    for (size_t i = 0; (name = caller_name(i)) != V_NIL; i++)
        if (symbol_named(name, "shen-jit.call-target"))
            return true;
    return false;
}

/* A symbol that is first in a vector, which its function prints. */
static void add_tag(V name)
{
    size_t id = object_id(name);
    keep(id);
    if (!object(id)->tag) {
        GROW(tags, ntags);
        tags[ntags++] = name;
        set(&object(id)->tag);
    }
}

static void named(Use use, V name)
{
    switch (use) {
    case CALLED: keep_function(name); break;
    case ARITY: keep(cell_id(name) + 1); break;
    case READ: keep_global(name); break;
    case WRITTEN:
        /* An isolate starts with a table of its own, and says what it is. */
        if ((name == property_name || symbol_named(name, isolate_flag)) &&
            !symbol_named(code[CODE_NAME], "shen-jit.start-isolate"))
            refuse("a change to ", name, V_NIL);
        for (size_t i = 0; i < 2; i++)
            if (symbol_named(name, worker_hooks[i][0]))
                set(&hooked[i]);
        keep_value(name);
        break;
    default: add_tag(name);
    }
}

/* What a slot holds is used as a name, by a primitive or the function op. */
static void use_name(Use use, Fact value, V op)
{
    if (is_symbol(value)) {
        named(use, value);
    } else if (is_pvar(value)) {
        size_t i = pvar_offset(value);
        uint64_t *names = &codes[root].names[i / PARAMETERS][use], bit = UINT64_C(1) << i % PARAMETERS;
        changed = changed || !(*names & bit);
        *names |= bit;
    } else if (value == ANY) {
        computed(use, op);
    } /* else it raises, or is a procedure already */
}

static Fact operand(uint32_t x)
{
    return x & OPERAND_CONST ? known(*ra_at(&vm->program->consts, code[CODE_CBASE] + (x & ~OPERAND_CONST))) : now[x];
}

static void reach(Flow *flow, uint32_t label)
{
    Fact *there = flow->at_labels + label * flow->frame;
    if (!reached[label]) {
        memcpy(there, now, flow->frame * sizeof *there);
        reached[label] = flow->again = true;
        return;
    }
    for (size_t i = 0; i < flow->frame; i++)
        merge_into(&there[i], now[i], &flow->again);
}

/* A slot's new value, which the handlers in place may find there. */
static void put(Flow *flow, size_t slot, Fact value)
{
    now[slot] = value;
    for (size_t i = 0; i < flow->nhandlers; i++)
        merge_into(&flow->at_labels[handlers[i] * flow->frame + slot], value, &flow->again);
}

/* The property table goes only to get, put and unput. */
static void not_table(Fact value)
{
    if (value == TABLE)
        refuse(not_through_get, V_NIL, V_NIL);
}

/* (get X P Table), (put X P V Table) or (unput X P Table): the properties called P are kept, of X or,
   if that is computed, of any subject. */
static bool property_call(V target, const Fact *args, size_t n)
{
    bool accessor = false;
    for (V list = accessors, f; take(&list, &f);)
        accessor = accessor || f == target;
    if (!accessor || n < 3 || args[n - 1] != TABLE)
        return false;
    if (!is_symbol(args[1]) && args[1] != TABLE)
        refuse("a computed property of *property-vector*", V_NIL, V_NIL);
    Property p = {is_symbol(args[0]) ? args[0] : ANY, args[1]};
    for (size_t i = 0; i < nproperties; i++)
        if (properties[i].attribute == p.attribute &&
            (properties[i].subject == p.subject || properties[i].subject == ANY))
            return true;
    GROW(properties, nproperties);
    properties[nproperties++] = p;
    changed = true;
    keep_value(p.attribute);
    keep_value(p.subject);
    return true;
}

/* A call by name of a function, which the node holds. */
static void call(size_t id, V target, const Fact *args, size_t n)
{
    target = substitute(target);
    size_t values = property_call(target, args, n) ? n - 1 : n; /* exclude the table */
    for (size_t i = 0; i < values; i++)
        not_table(args[i]);
    keep(id);
    if (!is_closure(target))
        return;
    /* Copy the summary because use_name may grow codes. */
    Code called = *code_of(ptr(target)[CLO_CODE]);
    V name = ptr(ptr(target)[CLO_CODE])[CODE_NAME];
    for (Use use = 0; use < USES; use++)
        for (size_t i = 0; i < n && i < PARAMETERS; i++) {
            if ((called.names[0][use] >> i) & 1)
                use_name(use, args[i], name);
            if ((called.names[1][use] >> i) & 1 && (args[i] == ANY || is_pair(args[i]) || is_pvar(args[i])))
                use_name(use, head(args[i]), name);
        }
}

/* Of the facts we track for primitive results, all depend on at most the first argument. */
static Fact result(unsigned prim, Fact a)
{
    switch (prim) {
    case P_FUNCTION: return PROCEDURE;
    case P_CONS: return is_symbol(a) ? headed(a) : ANY;
    case P_HD: return head(a);
    case P_VALUE:
        if (a == property_name)
            return TABLE;
        return symbol_named(a, isolate_flag) ? V_TRUE : ANY; /* never the builder */
    case P_INTERN:
        if (is_type(a, T_STRING)) {
            V name = symbol_find(vm, string_bytes(a), string_length(a));
            if (is_symbol(name) && !symbol_named(name, "true") && !symbol_named(name, "false"))
                return name;
        }
    }
    return ANY;
}

/* Only a computed name needs the primitive's name for a diagnostic. */
static void argument_name(unsigned prim, Use use, Fact value)
{
    use_name(use, value, value == ANY ? find(primitive_table[prim].name) : V_NIL);
}

static void follow_primitive(const uint32_t *op, Fact first, Fact value)
{
    _Static_assert(P_COUNT == 149, "review result and follow_primitive for new closed dependencies");
    unsigned prim = op[2];
    const uint32_t *args = op + 4;
    switch (prim) {
    case P_TRACK: case P_TRACK_BODY: case P_TRACK_DEPTH: case P_TRACK_EXIT:
    case P_EVAL_KL: case P_INSTALL: case P_SEALING: case P_FOREIGN: case P_SET_ARITY:
    case P_INLINE_BODY: case P_SAVE_EXECUTABLE: case P_SAVE_CLOSED:
        refuse("", find(primitive_table[prim].name), V_NIL);
    case P_VALUE:
        if (value == TABLE) {
            note(&has_properties);
            keep_value(first);
        } else
            argument_name(prim, READ, first);
        break;
    case P_SET: argument_name(prim, WRITTEN, first); break;
    case P_ARITY: argument_name(prim, ARITY, first); break;
    case P_FUNCTION: case P_APPLY: case P_SEALEDP:
        if (!calls_target())
            argument_name(prim, CALLED, first);
        break;
    case P_ARITYP: /* its function is called by name, if at all */
        if (is_symbol(first))
            keep(cell_id(first));
        else
            argument_name(prim, CALLED, first);
        break;
    case P_INTERN: keep_value(value); break;
    case P_PRINTER: note(&prints); break;
    case P_SET_ADDRESS: {
        Fact index = operand(args[1]);
        if (!is_fix(index) || index == fix(0))
            argument_name(prim, TAG, operand(args[2]));
        break;
    }
    case P_ABSVECTOR3: argument_name(prim, TAG, first); break;
    case P_FILLED_VECTOR: argument_name(prim, TAG, operand(args[1])); break;
    case P_ISOLATE:
        for (size_t i = 0; isolate_tags[i]; i++) {
            V tag = find(isolate_tags[i]);
            if (is_symbol(tag))
                add_tag(tag);
        }
        /* A computed operation may spawn too. */
        if (!is_fix(first) || first == fix(ISOLATE_SPAWN) || first == fix(ISOLATE_START)) {
            note(&spawns);
            argument_name(prim, CALLED, operand(args[1]));
        }
        break;
    }
}

static void follow_call(CallSite site)
{
    if (site.kind == 'n') {
        for (size_t i = site.window + 1; i < site.window + 2 + site.count; i++)
            not_table(now[i]); /* the callee, then the arguments */
        return;
    }
    size_t id = site.kind == 'F' ? constants + site.target : cells + 2 * site.target;
    V target = *call_binding(vm, site);
    if (is_symbol(target)) { /* a sealed call that its first run would bind */
        keep(id);
        id = cell_id(target);
        target = binding(target);
    }
    call(id, target, now + site.window + 2, site.count);
}

/* A closure made by this instruction captures operands. One already in the
   image captures values. Join either directly into the nested code's facts. */
static void captures(Code *c, size_t n, const uint32_t *args, const V *saved)
{
    bool first = !c->made;
    if (first) {
        c->captures = n ? memory(malloc(n * sizeof *c->captures)) : NULL;
        c->ncaptures = n;
        set(&c->made);
    }
    for (size_t i = 0; i < n; i++) {
        Fact value = args ? operand(args[i]) : known(saved[i]);
        if (first)
            c->captures[i] = value;
        else if (i < c->ncaptures)
            merge_into(&c->captures[i], value, &changed);
    }
}

static void read_instruction(Flow *flow, const uint32_t *op, bool follow)
{
    const OpInfo *info = &op_info[op[0]];
    flow->live = info->flow & FLOW_NEXT;
    /* The entire counted list must be safe, even when only its first
       argument contributes to the result. */
    if (follow && counted_operands(op[0]))
        for (uint32_t i = 0; i < op[3]; i++)
            not_table(operand(op[4 + i]));
    switch (op[0]) {
    case OP_CONST: put(flow, op[1], operand(op[2] | OPERAND_CONST)); break;
    case OP_MOVE: put(flow, op[1], now[op[2]]); break;
    case OP_CAPTURE:
        put(flow, op[1], op[2] < codes[reading].ncaptures ? codes[reading].captures[op[2]] : ANY);
        break;
    case OP_CLOSURE:
        if (follow) {
            V nested = *ra_at(&vm->program->consts, code[CODE_CBASE] + code[CODE_NCONST] + op[2]);
            captures(code_of(is_proc(nested) ? ptr(nested)[CLO_CODE] : nested), op[3], op + 4, NULL);
        }
        put(flow, op[1], PROCEDURE);
        break;
    case OP_PRIM: {
        Fact first = op[3] ? operand(op[4]) : ANY;
        Fact value = result(op[2], first);
        if (follow)
            follow_primitive(op, first, value);
        put(flow, op[1], value);
        break;
    }
    case OP_CALL: case OP_TAIL_CALL: case OP_CALL_SEALED: case OP_TAIL_CALL_SEALED:
    case OP_CALL_VALUE: case OP_TAIL_CALL_VALUE: {
        CallSite site = call_at(op);
        if (follow)
            follow_call(site);
        if (flow->live) {
            for (size_t i = site.window; i < flow->frame; i++)
                put(flow, i, ANY);
            put(flow, op[1], ANY);
        }
        break;
    }
    case OP_JUMP_IF_FALSE: {
        Fact test = operand(op[1]);
        if (follow)
            not_table(test);
        if (test != V_TRUE)
            reach(flow, op[2]);
        flow->live = test != V_FALSE;
        break;
    }
    case OP_PUSH_HANDLER:
        reach(flow, op[1]);
        handlers[flow->nhandlers++] = op[1];
        break;
    case OP_INLINE:
        if (follow) {
            V name = cell_symbol(vm, op[1]);
            check_function(name);
            keep_value(name);
        }
        break;
    default:
        for (size_t i = 0; info->roles[i]; i++) {
            uint32_t x = op[1 + i];
            switch (info->roles[i]) {
            case 'd': put(flow, x, ANY); break;
            case 'o':
                if (follow)
                    not_table(operand(x));
                break;
            case 'l': case 'b': reach(flow, x); break;
            case 'f':
                if (follow)
                    keep(cells + 2 * x);
            }
        }
    }
}

/* One pass returns whether a label gained facts. Only the final pass
   follows dependencies, which may change the graph. A handler stays in
   place, as far as this can tell, up to its label. */
static bool read_through(const uint32_t *words, size_t length, bool follow)
{
    size_t frame = code[CODE_FRAME];
    Flow flow = {.frame = frame, .at_labels = now + frame, .live = true};
    ninlined = 0;
    for (size_t i = 0; i < frame; i++)
        now[i] = ANY;
    if (reading == root && !codes[reading].escapes)
        for (size_t i = 0; i < (code[CODE_ARITY] & UINT32_MAX) && i < PARAMETERS; i++)
            now[2 + i] = parameter(i);
    for (size_t i = 0, pc = 0; i < length; i += insn_length(words + i), pc++) {
        const uint32_t *op = words + i;
        while (ninlined && inlined[ninlined - 1].end <= pc)
            ninlined--;
        if (op[0] == OP_LABEL || op[0] == OP_LOOP) {
            size_t others = 0;
            for (size_t h = 0; h < flow.nhandlers; h++)
                if (handlers[h] != op[1])
                    handlers[others++] = handlers[h];
            flow.nhandlers = others;
            if (flow.live)
                reach(&flow, op[1]);
            flow.live = reached[op[1]];
            if (flow.live)
                memcpy(now, flow.at_labels + op[1] * frame, frame * sizeof *now);
        } else if (flow.live) {
            read_instruction(&flow, op, follow);
        }
        if (follow && op[0] == OP_INLINE)
            inlined[ninlined++] = (Inline){cell_symbol(vm, op[1]), pc + 1 + op[2]};
    }
    ninlined = 0;
    return flow.again;
}

/* Decode each kept body once. The tables for reading it are shared across
   bodies. Only backward edges require settling facts before following names.
   Installed code can jump back even without an explicit loop. */
static void prepare_code(Code *c, V bytes)
{
    size_t size = string_length(bytes);
    c->words = memory(malloc((size + 1) * sizeof *c->words));
    c->length = bytecode_unpack((const uint8_t *)string_bytes(bytes), size, c->words);
    CodeShape shape = code_shape(c->words, c->length);
    c->labels = shape.labels;
    GROW(handlers, shape.pushes);
    GROW(inlined, shape.marks);
    GROW(reached, c->labels);
    /* Use reached as the set of labels already passed. read_code clears it. */
    memset(reached, 0, c->labels * sizeof *reached);
    for (size_t i = 0; i < c->length; i += insn_length(c->words + i)) {
        const uint32_t *p = c->words + i;
        const OpInfo *info = &op_info[*p];
        if (*p == OP_LABEL || *p == OP_LOOP)
            reached[p[1]] = true;
        else if ((info->flow & FLOW_JUMP) && reached[p[info->fixed]]) {
            c->backward = true;
            break;
        }
    }
}

/* Keeps what the code at a place in codes depends on. */
static void read_code(size_t place)
{
    reading = root = place;
    while (codes[root].outer)
        root = codes[root].outer - 1;
    Code *c = &codes[place];
    node = c->node;
    code = ptr(object(node)->value);
    size_t frame = code[CODE_FRAME];
    GROW(now, (c->labels + 1) * frame);
    memset(reached, 0, c->labels * sizeof *reached);
    if (c->backward)
        while (read_through(c->words, c->length, false))
            continue;
    read_through(c->words, c->length, true); /* may move codes */
}

/* ---------------------------------------------------------------------------------------------
   Marking. */

/* A code object's constants, and the code nested in it, whose closures are values. */
static void visit_code(V value)
{
    const V *w = ptr(value);
    size_t here = node;
    node = object(node)->parent; /* to be refused as its caller */
    check_function(w[CODE_NAME]);
    node = here;
    size_t place = code_place(value), nested = w[CODE_CBASE] + w[CODE_NCONST];
    prepare_code(&codes[place - 1], w[CODE_BYTECODE]);
    for (size_t i = w[CODE_CBASE]; i < nested + w[CODE_NCODE]; i++) {
        keep(constants + i);
        if (i >= nested) {
            V v = *ra_at(&vm->program->consts, i);
            Code *inner = code_of(is_proc(v) ? ptr(v)[CLO_CODE] : v);
            inner->escapes = true;
            inner->outer = place;
        }
    }
    keep_value(w[CODE_NAME]);
    keep_value(w[CODE_BYTECODE]);
}

static void visit_closure(V value)
{
    const V *w = ptr(value);
    size_t n = hdr_size(w[0]);
    for (size_t i = 0; i < n; i++)
        keep_escaping(w[CLO_CAPS + i]);
    captures(code_of(w[CLO_CODE]), n, NULL, w + CLO_CAPS);
    keep_value(w[CLO_CODE]);
}

/* A plain C function cannot reach Shen. One written for Shen can look names up. */
static void visit_foreign(V value)
{
    V name = ffi_lookup_name(value), names = keeps, k = V_NIL;
    while (k != name)
        if (!take(&names, &k))
            refuse("a C procedure, which may look names up (--keep it, and those): ", name, V_NIL);
}

static void visit_object(V value)
{
    const V *w = ptr(value);
    if (value == property_table)
        refuse(not_through_get, V_NIL, V_NIL);
    size_t first, count;
    obj_values(w[0], &first, &count);
    if (is_type(value, T_CODE)) {
        visit_code(value);
    } else if (is_closure(value)) {
        visit_closure(value);
    } else if (is_type(value, T_POINTER)) {
        keep_value(w[POINTER_KIND]); /* its owner and address are cleared */
    } else {
        if (is_proc(value))
            visit_foreign(value);
        if (is_type(value, T_VECTOR) && count && is_symbol(w[1]))
            add_tag(w[1]);
        for (size_t i = 0; i < count; i++)
            keep_escaping(w[first + i]);
    }
}

static void visit_slot(size_t id)
{
    if (id >= globals) {
        keep_escaping(vm->globals[id - globals]);
    } else if (id >= constants) { /* what sealed calls call, or a code object's own */
        keep_value(*ra_at(&vm->program->consts, id - constants));
    } else {
        size_t slot = id - cells;
        keep_value(cell_symbol(vm, slot / 2));
        keep_value(*ra_at(&vm->program->cells, slot));
        if (!(slot & 1))
            keep(id + 1);
    }
}

static void visit(void)
{
    while (visited < queued) {
        node = queue[visited++];
        if (node < objects)
            visit_slot(node);
        else
            visit_object(object(node)->value);
    }
}

static V option_name(const char *option, V *list)
{
    V name = V_NIL;
    if (take(list, &name) && is_proc(binding(name)))
        return name;
    fprintf(stderr, "shen-jit: closed build: %s ", option);
    if (is_symbol(name))
        print_name(name, ": ");
    fputs("there is no such function\n", stderr);
    end();
}

static void start(void)
{
    const char *const started[] = {"shen-jit.*entry*", "*home-directory*", "*hush*", "*argv*",
                                   "*stinput*", "*stoutput*", "*sterror*"};
    for (size_t i = 0; i < sizeof started / sizeof started[0]; i++)
        keep_global(find(started[i]));
    keep_function(global_value(vm, find(started[0])));
    for (V names = keeps; is_pair(names);)
        keep_function(option_name("--keep", &names));
    for (V rows = dispatch, row; take(&rows, &row);) {
        option_name("--dispatch", &row);
        option_name("--dispatch", &row);
    }
}

/* What isolates need: what starts one, and what ends one that has something to do then. */
static void keep_isolates(void)
{
    node = spawns;
    keep_function(find("shen-jit.start-isolate"));
    for (size_t i = 0; isolate_constants[i]; i++)
        keep_global(find(isolate_constants[i]));
    for (size_t i = 0; i < 2; i++)
        if (hooked[i])
            keep_function(find(worker_hooks[i][1]));
}

/* The functions that print vectors, whose names are first in them. */
static void keep_printers(void)
{
    for (size_t i = 0; i < ntags; i++)
        if (sj_printer(vm, tags[i]) != V_NIL) {
            node = object_id(tags[i]);
            keep_function(tags[i]);
        }
}

/* Whether an entry's attribute is kept: not a function's form, which fn makes again. */
static bool kept_attribute(V entry, V attribute)
{
    for (size_t i = 0; i < nproperties; i++)
        if (is_pair(attribute) && ptr(attribute)[0] == properties[i].attribute &&
            (properties[i].subject == ANY || properties[i].subject == ptr(entry)[0]))
            return !symbol_named(ptr(attribute)[0], "shen.lambda-form");
    return false;
}

/* Whether an entry of the property table is kept, if only as one with no attributes, and how many
   of its attributes are. */
static bool kept_entry(V entry, size_t *attributes)
{
    bool subject = false;
    for (size_t i = 0; i < nproperties; i++)
        subject = subject || properties[i].subject == ptr(entry)[0];
    *attributes = 0;
    for (V list = ptr(entry)[1], attribute; take(&list, &attribute);)
        *attributes += kept_attribute(entry, attribute);
    return subject || *attributes;
}

/* Keeps what the property table's copy holds, and counts it. */
static void keep_properties(size_t *entries, size_t *attributes)
{
    size_t n, found;
    V *buckets = sj_dict_buckets(property_table, &n);
    node = has_properties;
    if (!buckets)
        refuse("*property-vector* to be a dictionary", V_NIL, V_NIL);
    *entries = *attributes = 0;
    for (size_t i = 0; i < n; i++)
        for (V row = buckets[i], entry; take(&row, &entry);)
            if (kept_entry(entry, &found)) {
                ++*entries;
                *attributes += found;
                keep_escaping(ptr(entry)[0]);
                for (V list = ptr(entry)[1], attribute; take(&list, &attribute);)
                    if (kept_attribute(entry, attribute))
                        keep_escaping(attribute);
            }
    keep_value(ptr(property_table)[DICT_TAG]);
}

static void mark(size_t *entries, size_t *attributes)
{
    start();
    do {
        changed = false;
        visit();
        for (size_t i = 0; i < ncodes; i++)
            if (codes[i].made && codes[i].words) {
                read_code(i);
                visit();
            }
        if (spawns)
            keep_isolates();
        if (prints)
            keep_printers();
        if (has_properties)
            keep_properties(entries, attributes);
    } while (changed);
}

/* ---------------------------------------------------------------------------------------------
   The image. Keep the original numbering for marking and reporting. Only the copy going
   into the image uses the dense numbers. Global slots keep their places. */

static uint32_t *new_cell, *new_const;

/* Calls, float calls and inline marks hold absolute indexes. Operands and nested code are relative to
   CODE_CBASE. A branch ruled out while marking can still be compiled, so its discarded
   targets must also name valid slots. */
static void relocate_calls(Code *c)
{
    V bytes = ptr(object(c->node)->value)[CODE_BYTECODE];
    Node *n = object(addr_map_get(&numbers, (uintptr_t)ptr(bytes)));
    if (n->value != bytes)
        return; /* another code object shares this bytecode */
    for (size_t i = 0; i < c->length; i += insn_length(c->words + i)) {
        uint32_t *op = c->words + i;
        const char *roles = op_info[op[0]].roles;
        for (size_t j = 0; roles[j]; j++) {
            uint32_t *x = &op[1 + j];
            if (roles[j] == 'f')
                *x = new_cell[*x];
            else if (roles[j] == 'F')
                *x = new_const[*x];
        }
    }
    /* Indexes only decrease. Keep the builder's bytes intact for the address map. */
    V *copy = memory(calloc(byte_object_words(string_length(bytes)), sizeof *copy));
    size_t size = bytecode_pack(c->words, c->length, (uint8_t *)(copy + 1));
    copy[0] = HEADER(T_BYTES, size) | (ptr(bytes)[0] & SHARED_BIT);
    n->value = tagged(copy, TAG_OBJECT);
}

static void compact_slots(size_t *sizes)
{
    /* Every surviving symbol needs its own cell even if both entries are empty.
       Number them in symbol placement order, starting after cell zero. */
    new_cell = memory(calloc((constants - cells) / 2 + 1, sizeof *new_cell));
    size_t count = 1;
    for (size_t i = 0; i < nnodes; i++)
        if (nodes[i].kept && is_symbol(nodes[i].value))
            new_cell[symbol_cell(nodes[i].value)] = count++;
    sizes[IMAGE_CELLS] = 2 * count;

    /* Keep each code object's contiguous range in order. All discarded sealed
       targets share the first omitted slot, left clear. */
    new_const = memory(calloc(globals - constants + 1, sizeof *new_const));
    size_t empty = SIZE_MAX;
    count = 0;
    for (size_t i = 0; i < globals - constants; i++) {
        if (slots[constants + i])
            new_const[i] = count++;
        else {
            if (empty == SIZE_MAX)
                empty = count++;
            new_const[i] = empty;
        }
    }
    sizes[IMAGE_CONSTS] = count;
    sizes[IMAGE_GLOBALS] = objects - globals;
    for (size_t i = 0; i < ncodes; i++)
        if (codes[i].words) {
            relocate_calls(&codes[i]);
            free(codes[i].words);
        }
}

static V moved(V value)
{
    value = substitute(value);
    if (!is_ptr(value))
        return value;
    size_t id = addr_map_get(&numbers, (uintptr_t)ptr(value));
    if (!kept(id)) {
        fputs("shen-jit: closed build: the image would hold what was not kept\n", stderr);
        end();
    }
    const Node *n = object(id);
    uint64_t location = n->part == IMAGE_SYMBOLS ? IMAGE_IN_SYMBOLS : n->part == IMAGE_PROGRAM ? IMAGE_IN_OBJECTS : 0;
    return location | n->offset * sizeof(V) | tag3(value);
}

static void copy_object(const Node *n, V *out)
{
    memcpy(out, ptr(n->value), object_words(n->value) * sizeof *out);
    if (!is_pair(n->value))
        image_clear_raw(out);
    size_t first, count;
    obj_values(out[0], &first, &count);
    if (is_type(n->value, T_CODE)) {
        out[CODE_CBASE] = out[CODE_NCONST] || out[CODE_NCODE] ? new_const[out[CODE_CBASE]] : 0;
        out[CODE_INLINE] = V_NIL; /* nothing is compiled from source again */
    }
    if (is_symbol(n->value)) {
        out[SYM_CELL] &= ~(CELL_MASK | (UINT64_C(1) << MARK_BIT));
        out[SYM_CELL] |= new_cell[symbol_cell(n->value)];
    }
    for (size_t i = 0; i < count; i++)
        out[first + i] = moved(out[first + i]);
}

/* A value at this place in the heap's part of the image. */
static V placed(const V *heap, const V *at, unsigned tag) { return (V)(at - heap) * sizeof(V) | tag; }

static size_t table_buckets(size_t entries)
{
    size_t n = 8;
    while (n < entries)
        n *= 2;
    return n;
}

/* The property table, of the entries and attributes that are kept. */
static V copy_properties(const V *heap, V *table, size_t entries)
{
    size_t n, size = table_buckets(entries), found;
    V *buckets = table + 1 + DICT_FIELDS, *next = buckets + 1 + size;
    table[0] = HEADER(T_VECTOR, DICT_FIELDS);
    table[DICT_TAG] = moved(ptr(property_table)[DICT_TAG]);
    table[DICT_COUNT] = fix((int64_t)entries);
    table[DICT_BUCKETS] = placed(heap, buckets, TAG_OBJECT);
    buckets[0] = HEADER(T_VECTOR, size);
    for (size_t i = 1; i <= size; i++)
        buckets[i] = V_NIL;
    V *old = sj_dict_buckets(property_table, &n);
    for (size_t i = 0; i < n; i++)
        for (V row = old[i], entry; take(&row, &entry);) {
            if (!kept_entry(entry, &found))
                continue;
            V *bucket = buckets + 1 + (sj_hash(ptr(entry)[0]) & (size - 1));
            next[0] = placed(heap, next + 2, TAG_PAIR); /* a cell of the bucket, and the entry */
            next[1] = *bucket;
            *bucket = placed(heap, next, TAG_PAIR);
            next[2] = moved(ptr(entry)[0]);
            V *last = next + 3;
            next += 4;
            for (V list = ptr(entry)[1], attribute; take(&list, &attribute);)
                if (kept_attribute(entry, attribute)) {
                    *last = placed(heap, next, TAG_PAIR);
                    next[0] = moved(attribute);
                    last = next + 1;
                    next += 2;
                }
            *last = V_NIL;
        }
    return placed(heap, table, TAG_OBJECT);
}

static V slot_value(size_t id)
{
    if (id == isolate_slot)
        return V_TRUE;
    return id >= globals ? vm->globals[id - globals] :
           id >= constants ? *ra_at(&vm->program->consts, id - constants) : *ra_at(&vm->program->cells, id - cells);
}

/* Attribute each byte once, to the first code object or slot above it in the
   reachability tree. Shared data can have other paths to it. The queue is in
   discovery order, so a parent's owner is already known. */
typedef struct { size_t id, bytes; } Retained;

static int by_size(const void *a, const void *b)
{
    const Retained *x = a, *y = b;
    if (x->bytes != y->bytes)
        return x->bytes > y->bytes ? -1 : 1;
    return (x->id > y->id) - (x->id < y->id);
}

/* A retained property belongs to its subject, not to the first reader of
   the property table. Recover the names only when a report was requested. */
static V *property_subjects(void)
{
    V *subjects = memory(malloc((objects + nnodes) * sizeof *subjects));
    for (size_t i = 0; i < objects + nnodes; i++)
        subjects[i] = V_CLEARED; /* a subject can be any value, 0 included */
    if (has_properties) {
        size_t n;
        V *buckets = sj_dict_buckets(property_table, &n);
        for (size_t i = 0; i < n; i++)
            for (V row = buckets[i], entry; take(&row, &entry);)
                for (V list = ptr(entry)[1], a; take(&list, &a);)
                    if (is_pair(a)) {
                        size_t id = addr_map_get(&numbers, (uintptr_t)ptr(a));
                        if (id && object(id)->parent == has_properties)
                            subjects[id] = ptr(entry)[0];
                    }
    }
    return subjects;
}

static const char *kind_of(size_t id, const V *subjects)
{
    if (id >= objects)
        return subjects[id] != V_CLEARED ? "property" : is_type(object(id)->value, T_CODE) ? "code" : "data";
    if (id >= globals)
        return "global";
    if (id >= constants)
        return "constant";
    return (id - cells) % 2 ? "arity" : "function";
}

/* The first edge back to a named owner, omitting intermediate constants and
   the duplicate name of a function's cell. A property has many possible readers. */
static void report_path(size_t id, const V *subjects)
{
    V last = V_NIL;
    for (bool first = true; id; first = false) {
        bool property = subjects[id] != V_CLEARED;
        V name = id < constants ? cell_symbol(vm, (id - cells) / 2) : node_name(id);
        if (property)
            name = ptr(object(id)->value)[0];
        if (first || property || (is_symbol(name) && name != last)) {
            if (!first)
                fputs(property ? " <- property " : " <- ", stderr);
            if (is_symbol(name))
                print_name(name, "");
            else
                fprintf(stderr, "#%zu", id - (id >= objects ? objects : id >= globals ? globals : constants));
            if (property && is_symbol(subjects[id])) {
                fputs(" (", stderr);
                print_name(subjects[id], ")");
            }
            last = name;
        }
        if (property)
            break;
        id = id < objects ? slots[id] - 1 : object(id)->parent;
    }
}

void closed_report(const ImageContents *image, size_t bytes, bool all)
{
    V *subjects = property_subjects();
    size_t *owner = memory(calloc(objects + nnodes, sizeof *owner));
    Retained *rows = memory(calloc(queued + 1, sizeof *rows));
    size_t count = 0, used = 0, table = image->words[IMAGE_HEAP] * sizeof(V);
    size_t symbol = image_symbol_bytes(image->words[IMAGE_PROGRAM], image->words[IMAGE_HEAP]);
    for (size_t i = 0; i < queued; i++) {
        size_t id = queue[i];
        bool slot = id < objects;
        size_t parent = slot ? slots[id] - 1 : object(id)->parent;
        if (slot || subjects[id] != V_CLEARED || is_type(object(id)->value, T_CODE) || !owner[parent]) {
            owner[id] = ++count;
            rows[count].id = id;
        } else {
            owner[id] = owner[parent];
        }
        size_t size;
        if (slot) {
            V v = moved(slot_value(id));
            size = v == V_CLEARED ? 0 : image_root_bytes(v);
        } else {
            const Node *n = object(id);
            size = n->part == IMAGE_SYMBOLS ? symbol : object_words(n->value) * sizeof(V);
            if (n->part == IMAGE_HEAP)
                table -= size;
        }
        rows[owner[id]].bytes += size;
        used += size;
    }
    qsort(rows + 1, count, sizeof *rows, by_size);
    fprintf(stderr, "closed image: %zu bytes\n", bytes);
    fprintf(stderr, "%10zu  headers and slot ranges\n", bytes - used - table);
    fprintf(stderr, "%10zu  property table\n", table);
    for (size_t i = 1; i <= count; i++) {
        if (!all && i > 20) {
            fprintf(stderr, "%10zu  remaining %zu entries\n", used, count - i + 1);
            break;
        }
        fprintf(stderr, "%10zu  %-8s  ", rows[i].bytes, kind_of(rows[i].id, subjects));
        report_path(rows[i].id, subjects);
        fputc('\n', stderr);
        used -= rows[i].bytes;
    }
    free(subjects);
    free(rows);
    free(owner);
}

static void copy_image(ImageContents *image, size_t entries, size_t attributes)
{
    size_t *n = image->words;
    compact_slots(n);
    for (size_t i = 0; i < nnodes; i++)
        if (nodes[i].kept) {
            nodes[i].offset = n[nodes[i].part];
            n[nodes[i].part] += object_words(nodes[i].value);
        }
    size_t table = n[IMAGE_HEAP];
    if (has_properties)
        n[IMAGE_HEAP] += 1 + DICT_FIELDS + 1 + table_buckets(entries) + 4 * entries + 2 * attributes;
    for (size_t part = 0; part < IMAGE_PARTS; part++) {
        image->parts[part] = memory(malloc((n[part] + 1) * sizeof(V)));
        for (size_t i = 0; part >= IMAGE_CELLS && i < n[part]; i++)
            image->parts[part][i] = V_CLEARED;
    }
    for (size_t id = cells; id < objects; id++) {
        if (!slots[id])
            continue;
        V value = moved(slot_value(id));
        if (id < constants) {
            size_t i = id - cells;
            image->parts[IMAGE_CELLS][2 * new_cell[i / 2] + i % 2] = value;
        } else if (id < globals)
            image->parts[IMAGE_CONSTS][new_const[id - constants]] = value;
        else
            image->parts[IMAGE_GLOBALS][id - globals] = value;
    }
    for (size_t i = 0; i < nnodes; i++)
        if (nodes[i].kept)
            copy_object(&nodes[i], image->parts[nodes[i].part] + nodes[i].offset);
    if (has_properties)
        image->parts[IMAGE_GLOBALS][property_slot - globals] =
            copy_properties(image->parts[IMAGE_HEAP], image->parts[IMAGE_HEAP] + table, entries);
}

/* An image of what the program can reach. If it needs what a closed program cannot have, says so,
   removes the file and ends the process. Options are the functions to keep besides, and rows of a
   caller and a function that it calls by a computed name. */
void image_closed(VM *builder, V options, const char *file, ImageContents *image)
{
    vm = builder;
    output = file;
    vm_root(vm, &options);
    if (!image_collect(vm))
        memory(NULL);
    vm_unroot(vm, 1);
    Program *p = vm->program;
    cells = 1;
    constants = cells + p->cells.count;
    globals = constants + p->consts.count;
    objects = globals + p->nglobals;
    slots = memory(calloc(objects, sizeof *slots));
    V kernel = global_value(vm, find("shen-jit.*closed*"));
    accessors = ptr(kernel)[0];
    substitutions = ptr(kernel)[1];
    keeps = ptr(options)[0];
    dispatch = ptr(ptr(options)[1])[0];
    property_name = find("*property-vector*");
    property_slot = global_id(property_name);
    isolate_slot = global_id(find(isolate_flag));
    property_table = vm->globals[property_slot - globals];
    size_t entries = 0, attributes = 0;
    mark(&entries, &attributes);
    copy_image(image, entries, attributes);
}
