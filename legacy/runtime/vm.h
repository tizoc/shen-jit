/* The VM context: heap, guest stack and roots. */
#ifndef SJ_VM_H
#define SJ_VM_H

/* The release runner has the same primitive table but no bootstrap or image writer. */
#ifndef SJ_RUNNER
#define SJ_RUNNER 0
#endif

#include "value.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Room for need items in an array, each of size bytes, with room for *cap: the array, moved if it
   had to grow, doubling from first until need fits, or NULL, leaving it as it was, without memory.
   What it grows by is not cleared. */
static inline void *grow_to(void *array, size_t *cap, size_t need, size_t size, size_t first)
{
    if (need <= *cap)
        return array;
    size_t c = *cap ? *cap : first;
    while (c < need)
        c *= 2;
    void *grown = realloc(array, c * size);
    if (grown)
        *cap = c;
    return grown;
}

/* Room for one more item in an array of n of them, as grow_to. */
static inline void *grow_array(void *array, size_t *cap, size_t n, size_t size, size_t first)
{
    return grow_to(array, cap, n + 1, size, first);
}

/* Native code embeds addresses in these arrays. The base never moves. */
typedef struct {
    V *base;
    size_t count, committed, limit; /* in slots */
} RootArray;

/* Roots C keeps beyond a call (ffi.c), where they never move: what include/shen.h calls a
   shen_root_box, whose first field is api. next links the free ones. */
enum { FOREIGN_ROOT_CHUNK = 256, C_STACK_BYTES = 8 * 1024 * 1024 };

typedef struct ForeignRoot {
    const struct shen_api *api;
    V value;
    struct ForeignRoot *next;
    struct VM *owner;
} ForeignRoot;

typedef struct Guard {
    V pointer, value;
} Guard;

/* The program space (program.c): one reserved range that collections neither copy nor scan,
   holding every symbol, in fixed slots at its start, and after them the installed definitions
   with what they reach. Nothing in it points into the heap except the names of symbols that
   are not published yet, and nothing in it moves. */
typedef struct Space {
    uint64_t *base;      /* the range: symbols from base, objects from objects, up to end */
    size_t bytes;
    uint64_t *objects, *end;
    uint64_t *symbols_next, *symbols_committed; /* symbol slots used, and committed */
    uint64_t *objects_next, *objects_committed;
    uint64_t free_symbol; /* the first free symbol slot, as its index plus one; 0 for none */
} Space;

/* An open-addressing hash set of symbols, outside the heap: 0 marks an empty entry. */
typedef struct SymbolSlots {
    struct SymbolSlots *previous; /* shared readers may still be probing it */
    size_t cap;
    V slots[];
} SymbolSlots;

typedef struct SymbolTable {
    SymbolSlots *current;
    size_t count;
    bool shared;
} SymbolTable;

struct VM;

/* Called before publication, including identical code. False leaves the old definition installed. */
bool jit_redefine(struct VM *vm, size_t cell, V proc);
/* Called by the builder during collection while forwarding pointers are valid. */
void jit_sweep_native(struct VM *vm);
V jit_track(struct VM *vm, V name, V wrapper);
bool jit_end_tracking(struct VM *vm);

typedef struct { size_t start, len; } ConstRange;

/* The program (docs/design.md, "The builder and isolates"): what every VM running it shares,
   which only the builder changes. A VM is a context of its own: heap, stack, global slots and
   the rest. Of the two root arrays, only constants can point into the builder's heap.
   Function cells hold program code and immediate arities. */
typedef struct Program {
    struct VM *owner;
    Space space;
    SymbolTable published;
    /* Roots: function cells, with the function's arity beside each (two entries per symbol),
       and constant slots. Both grow in place. */
    RootArray cells;
    RootArray consts;
    size_t max_frame; /* largest frame size of any code object */
    /* Each VM has a slot for every global number. Zero means unnumbered.
       Numbers grow only on binding, host reservation or use of a published name. */
    size_t nglobals;           /* one past the highest number in use, at least 1 */
    /* The tags determine ownership. free_consts indexes reusable runs,
       rebuilt in slot order by the owning collector. */
    unsigned char *owned;
    size_t owned_cap;
    ConstRange *free_consts;
    size_t nfree_consts, free_consts_cap;
    /* Process-specific addresses restored when an image loads. */
    void *compile_stub;
    void *foreign_stub;
    struct Jit *jit;
    /* The isolates running it, their channels and the locks they share (isolate.c): NULL until
       the first spawn. */
    struct Isolates *isolates;
    struct AddrMap *origins; /* permanent procedure -> owned file path, shared with workers */
#ifdef __APPLE__
    uint64_t *spare_heap; /* one empty isolate reservation, exchanged atomically */
#endif
} Program;

typedef struct VM {
    /* Fields read by emitted code first, at fixed offsets. */
    uint64_t *hp;      /* allocation cursor */
    uint64_t *hlimit;  /* where the room in the allocation area ends */
    V *fp;             /* frame pointer published at a safepoint */
    V *top;            /* scanned stack top published at a safepoint */
    V *stack_limit;    /* dirty mark: slots at or above it hold fixnum 0 or V_CLEARED */
    V *volatile check_limit; /* frames that would end above it, and loops whose
                          frame is not below it, go through the growth stub:
                          stack_limit, or NULL while an interrupt is pending */
    size_t count;      /* argument count passed through C */
    V args[5];         /* primitive operands, rooted up to nargs_active */

    /* Handler stack: frame offsets and catch addresses, no values. */
    struct Handler *handlers;
    size_t nhandlers, handlers_cap;

    /* Heap. */
    uint64_t *area;     /* where new objects go, from its start after every collection */
    uint64_t *area_from; /* where they start: area, except under stress (vm_collect) */
    uint64_t *space;    /* holds what the last collection kept, up to live_end */
    uint64_t *live_end;
    uint64_t *other;    /* where the next collection copies to */
    size_t space_words; /* what the space holds and the area's room add up to */
#ifdef _WIN32
    size_t committed_words; /* writable prefix of each of the three regions */
    size_t deferred_words;  /* room beyond hlimit waiting for commitment */
#endif
    size_t reserved_words; /* the most it can grow to (heap.c) */
    size_t max_words;   /* SHEN_JIT_MAX_HEAP: semispaces grow no larger; 0 for no limit */
    size_t stress;      /* collect after this many words; 1: before every allocation */
    size_t collections;
    size_t peak_heap_words, large_at_peak; /* occupied just before collection, including spares */
    double gc_seconds, gc_longest; /* time spent collecting, and the longest pause */
    /* Large objects: vectors and strings of LARGE_WORDS words or more, each
       in a block of its own that collections mark in place instead of
       copying. Sorted by address. A dead one's block is kept until the next
       collection, for an object of the same size. */
    struct Large *large;
    size_t nlarge, large_cap;
    size_t large_words; /* in the blocks, spare ones included */
    size_t large_since; /* allocated since the last collection */
    bool copy_large;    /* the next collection copies them into the heap */

    /* Guest stack. */
    V *stack;
    size_t stack_words;
    size_t stack_max_words;

    /* Roots: the program's (see Program), C locals and a few runtime values. Global values are
       in `globals`, at the end. */
    struct Program *program;
    V **croots;
    size_t ncroots, croots_cap;
    ForeignRoot **foreign_roots; /* chunks of FOREIGN_ROOT_CHUNK */
    size_t nforeign_roots;       /* in use or free */
    ForeignRoot *free_foreign_roots;
    ForeignRoot *deleted_foreign_roots; /* deleted from any thread; this VM drains them */
    V exception; /* the exception being raised or handled */
    /* The symbols that are not published, which a collection drops once nothing else needs
       them (objects.c). An entry may be a symbol published since, until the next collection
       rebuilds the table. */
    SymbolTable own;
    V fail;      /* shen.fail!, which fills new absvectors; [] until first used */
    V chars;     /* the 256 one-byte strings; [] until first used */
    /* The strings of C error messages, which are literals, cached by address:
       an absvector of MESSAGE_CACHE strings, [] until first used. */
    V messages;
    const char *message_keys[64];
    /* The backtrace of an error that the program does not catch: an
       absvector of the frame count and the innermost frames' names, or [].
       trace_floor is the REPL's frame, as an offset in the stack (SIZE_MAX
       outside the REPL): handlers of frames at or below it are the REPL's,
       and backtraces stop there. */
    V trace;
    const char **trace_files; /* captured paths for this VM only */
    size_t trace_floor;
    size_t trace_base; /* length of the handler prefix that permits trace capture */
    unsigned nargs_active; /* live prefix of args during primitive dispatch */
    bool saved_entry; /* main called a saved program directly, without the launcher */
    bool seal_user; /* definitions installed now are sealed (shen-jit.seal) */
    /* The executable's file, or NULL when not started from one; and where on
       the stack main keeps *hush* and *argv* as the image had them. For
       shen-jit.save-executable. */
    const char *self;
    size_t launch_base;
    /* Ctrl-C at the REPL: the signal handler sets interrupted to INTERRUPT and clears
       check_limit. */
    volatile int interrupted;
    size_t repl_handlers; /* handlers active when the REPL's is the innermost */
    uintptr_t c_stack_limit; /* nested calls stop before the C stack reaches this; 0: never */
    size_t root_floor; /* shen_unroot may pop only locals above the current procedure's arguments */
    /* The isolate this VM runs (isolate.c), the builder's included once isolates exist, or NULL. */
    struct Isolate *isolate;
    /* Open file streams, held weakly: a collection closes those that nothing
       else reaches. */
    V *files;
    size_t nfiles, files_cap;
    /* Guarded pointers (shen-jit.pointer-guard), held weakly, each with a value held strongly.
       Once nothing else reaches the pointer, a collection puts its value on the list `dead`,
       for Shen to take. */
    Guard *guards;
    size_t nguards, guards_cap;
    V dead;
    /* Where native code inside an inlined body called the C helper now
       running, for backtraces; NULL outside such a call. */
    void *site;
    /* What the last foreign call on this thread left in errno and, on Windows,
       GetLastError: saved at once, since anything after it may overwrite them. */
    int foreign_error, foreign_c_error;

    /* What C written for Shen is given a pointer to (include/shen.h), so that it links against
       nothing: its first word is the table of functions, and ffi.c finds the VM from it. */
    const struct shen_api *api;


    /* Global slots follow the VM at fixed offsets, committed as numbers grow. */
    size_t globals_committed;  /* slots committed, all holding a value or V_CLEARED */
    size_t block_bytes;        /* the reserved block the VM lies in */
    V globals[];
} VM;

enum { INTERRUPT = 1 }; /* vm->interrupted */

typedef struct Handler {
    /* Frame of the trap-error, as an offset in the stack, shifted left by 1;
       bit 0 is set when the handler never reads the exception (quiet), so an
       error raised while it is innermost needs no exception object. */
    size_t fp_offset;
    void *catch_addr;
} Handler;

/* Raising: sets vm->exception and returns V_CLEARED, which native code and C
   callers treat as "an error is propagating". The message is a string
   literal; with a value, ~S in it marks where the value is shown. */
V sj_raise(VM *vm, const char *message);
static inline V made(VM *vm, V v) { return v == V_CLEARED ? sj_raise(vm, "out of memory") : v; }
bool sj_take_interrupt(VM *vm);
V jit_call_nested(VM *vm, V proc, size_t n, const V *args);
V sj_raise_arity(VM *vm, V name, size_t arity, size_t given);
#include "win32.h"
V sj_raise_value(VM *vm, const char *message, V value);
V sj_raise_text(VM *vm, const char *text);
V sj_cn_bytes(uint64_t *p, V a, V b);
V sj_raise_text_value(VM *vm, const char *text, V value);

/* Whole address-space reservations, in bytes. Commit makes a range writable. */
void *reserve_pages(size_t bytes);
bool commit_pages(void *at, size_t bytes);
void release_pages(void *base, size_t bytes);

/* VM lifecycle (heap.c). */
VM *vm_create(size_t semispace_words, size_t stack_words);
void vm_fresh_area(VM *vm);
size_t vm_semispace_for(size_t live_words);

/* OS threads (isolate.c): where nested calls stop on the main thread's C stack and on an
   isolate's; reports for the end of the program; and its end while isolates may be blocked,
   which flushes what was written and leaves without waiting for them. */
void vm_note_main_stack(VM *vm);
void vm_note_thread_stack(VM *vm);
void at_program_exit(VM *vm, void (*report)(VM *));
void program_exit(VM *vm, int status);
void vm_destroy(VM *vm);
static inline V *ra_at(RootArray *ra, size_t i) { return ra->base + i; }
bool ra_extend(RootArray *ra, size_t n); /* append n cleared slots or leave the array unchanged */
bool ra_push(RootArray *ra, V v, size_t *index);
static inline V *cell_function(VM *vm, size_t cell) { return ra_at(&vm->program->cells, 2 * cell); }
/* A name's arity, a fixnum, or V_CLEARED for none: program, as functions are. */
static inline V *cell_arity(VM *vm, size_t cell) { return ra_at(&vm->program->cells, 2 * cell + 1); }

/* program.c */
static inline bool in_program(const VM *vm, const void *at)
{
    return (uintptr_t)at - (uintptr_t)vm->program->space.base < vm->program->space.bytes;
}
static inline bool in_symbols(const VM *vm, const void *at)
{
    const Space *p = &vm->program->space;
    return (uintptr_t)at - (uintptr_t)p->base < (uintptr_t)p->objects - (uintptr_t)p->base;
}
bool program_init(Space *p);
void program_release(Space *p);
uint64_t *program_symbol_slot(VM *vm);
void program_free_symbol(VM *vm, uint64_t *slot);
bool program_reserve(VM *vm, size_t symbol_words, size_t object_words);
/* reused is permanent code accepted by the loader for this closure, or zero. */
V program_promote(VM *vm, V closure, V reused, const char **why);
V program_promote_foreign(VM *vm, V proc, const char **why);
bool program_install(VM *vm, V name, V proc);
bool program_define(VM *vm, V name, V proc);

/* From an address to its copy or offset, in insertion order. Initialize
   with ADDR_MAP_INIT in place: the first slots and entries live in the map.
   A leaf with an inline body and an unpublished name can need nine entries. */
enum { ADDR_MAP_SMALL = 16, ADDR_MAP_INLINE = 12 };
typedef struct { uintptr_t key; V value; } AddrEntry;
typedef struct AddrMap {
    size_t *slots;
    AddrEntry *entries;
    size_t cap, n;
    size_t small_slots[ADDR_MAP_SMALL];
    AddrEntry small_entries[ADDR_MAP_INLINE];
} AddrMap;
#define ADDR_MAP_INIT(m) {.slots = (m).small_slots, .entries = (m).small_entries, .cap = ADDR_MAP_SMALL}

enum { TRACE_FRAMES = 256, TRACE_PATH = 512 };

V addr_map_get(const AddrMap *m, uintptr_t key);
bool addr_map_put(AddrMap *m, uintptr_t key, V value);
void addr_map_free(AddrMap *m);

/* Plan a previously unseen object. Sharing uses the same layout as
   permanent definitions, with its own rules for admissible values. */
bool program_plan_object(AddrMap *offsets, size_t *total, V v);
V program_share(VM *vm, AddrMap *offsets, size_t words, V root);

/* Workers borrow the program. A closed application's main VM owns it too,
   even though shen-jit.builder? is false there. */
static inline bool vm_owns_program(const VM *vm) { return vm->program->owner == vm; }

/* Isolates over one program (docs/design.md, "The builder and isolates"): isolate.c, with their
   contexts made in heap.c and the published names and strings they read in objects.c and program.c. */
#define ISOLATE_HEAP_WORDS ((size_t)1 << 14)
VM *vm_create_context(Program *program, size_t semispace_words, size_t stack_words);
/* First argument of shen-jit.isolate, fixed in src/port/shen-jit.kl and src/port/kernel/repl.shen.
   Spawn takes a worker name in the second argument. closed.c follows that name. */
enum {
    ISOLATE_SPAWN = 0, ISOLATE_CHANNEL = 1, ISOLATE_SENDER = 2, ISOLATE_SEND = 3,
    ISOLATE_RECEIVE = 4, ISOLATE_RECEIVE_ANY = 5, ISOLATE_CLOSE = 6, ISOLATE_GIVE = 7,
    ISOLATE_MONITOR = 8, ISOLATE_KILL = 9, ISOLATE_SELF = 10, ISOLATE_WAIT_ANY = 11,
    ISOLATE_CHECK_KILL = 12, ISOLATE_SHARE = 13, ISOLATE_SINCE = 14, ISOLATE_START = 15
};
V sj_isolate(VM *vm);
extern const char *const isolate_constants[]; /* the globals every isolate starts with, up to NULL */
extern const char *const isolate_tags[];      /* the tags of what it makes, up to NULL */
bool sj_isolate_killed(VM *vm);
bool program_add_global(VM *vm, size_t index);
bool isolates_free(Program *program);
bool isolates_running(Program *program);
/* Installing even anonymous code requires the builder. Only publication
   also requires every worker to have ended. Keep these checks separate
   so the loader can report a sealed name before checking for workers. */
static inline const char *builder_error(VM *vm)
{
    return vm_owns_program(vm) ? NULL : "only the builder can define functions";
}

static inline const char *publication_error(VM *vm)
{
    return isolates_running(vm->program) ? "the program cannot change while other isolates run" : NULL;
}

static inline const char *definition_error(VM *vm)
{
    const char *error = builder_error(vm);
    return error ? error : publication_error(vm);
}

void program_compile_lock(VM *vm);
void program_compile_unlock(VM *vm);
void program_shared_lock(void);
void program_shared_unlock(void);
V published_find(VM *vm, const char *bytes, size_t len);
V program_copy_string(VM *vm, V string);

/* C locals that hold values across an allocation must be registered. */
void vm_root(VM *vm, V *slot);
static inline void vm_unroot(VM *vm, size_t n) { vm->ncroots -= n; }

/* profile.c: SHEN_JIT_PROFILE. */
void profile_report(void);
bool profile_start(void);
bool profile_running(void);
void profile_code(const void *start, size_t size, const char *name, size_t len);

/* heap.c: allocation may collect, so every value a caller still needs must be
   in a root. Returns NULL when the heap cannot grow. */
uint64_t *vm_alloc(VM *vm, size_t words);
enum { LARGE_WORDS = 1 << 15 }; /* 256 KB */
uint64_t *vm_alloc_object(VM *vm, size_t words); /* a vector or string, maybe large */
uint64_t *vm_alloc_fragment(VM *vm, size_t total, size_t large, size_t blocks);
void vm_adopt_large(VM *vm, uint64_t *p, size_t words);
bool vm_collect(VM *vm, size_t need_words);
bool vm_trim_heap(VM *vm);
#ifdef _WIN32
bool vm_commit_heap(VM *vm, size_t words);
bool vm_make_room(VM *vm, size_t words);
#else
#define vm_make_room vm_collect
#endif
bool vm_guard(VM *vm, V pointer, V value);
bool vm_in_heap(const VM *vm, const void *at);
void vm_census(VM *vm, size_t count[T_LIMIT], size_t words[T_LIMIT]);
bool vm_stack_grow(VM *vm, size_t need_words);
bool vm_stack_reserve(VM *vm, size_t need_words);
size_t vm_consts_alloc(VM *vm, size_t n); /* first slot, or SIZE_MAX on failure */
void vm_consts_release(VM *vm, size_t start, size_t n);
/* Untracked slots are roots too. A collection marks the slots of live
   heap code REACHED, then frees those still OWNED. PROGRAM never moves. */
enum ConstantOwner { ROOT_SLOT, OWNED, REACHED, PROGRAM, FREE_SLOT };
void vm_reserve_owners(Program *p, size_t end);
void vm_track_code(Program *p, const V *code, enum ConstantOwner owner);
void vm_find_free_consts(Program *p);
void vm_set_limit(VM *vm, V *mark);

/* objects.c */
V make_pair(VM *vm, V head, V tail);
V make_string(VM *vm, const char *bytes, size_t len);
V make_bytes(VM *vm, const void *bytes, size_t len);
V make_float(VM *vm, double d);
V make_vector(VM *vm, size_t n, V fill);
V make_closure(VM *vm, V code, size_t ncaps, const V *caps);
V make_foreign(VM *vm, V desc, size_t arity);
V make_pointer(VM *vm, uint64_t address, V kind);
V make_code(VM *vm, V name, V bytecode, size_t arity, size_t frame,
            size_t cbase, size_t nconst, size_t ncode, V inline_body);
V make_exception(VM *vm, V message, V value);
V exception_message(VM *vm, V e);
/* Prints the error in vm->exception, with its backtrace, to stderr. */
void sj_report(VM *vm, const char *what);
size_t jit_backtrace(VM *vm, V *names, size_t max, bool *evaluated, const char **files);
size_t sj_trace_text(VM *vm, char *text, size_t size, bool newline_first);
V make_stream(VM *vm, uint64_t flags, void *handle);
bool vm_track_file(VM *vm, V stream);
V intern(VM *vm, const char *bytes, size_t len);
V intern_string(VM *vm, V string);
V symbol_find(VM *vm, const char *bytes, size_t len);
V intern_cstr(VM *vm, const char *s);
size_t symbol_cell(V sym);
V cell_symbol(VM *vm, size_t cell);
bool symbol_sealed(V sym);
void symbol_seal(V sym);
void symbol_unseal(V sym);
void symbol_mark_called(V sym);

/* The builder caches a sealed-call slot in the symbol header. Constant
   indices fit in 32 bits. Adding one maps SIZE_MAX (no slot) to zero.
   Other isolates may read the header to check for a free symbol. */
static inline size_t symbol_sealed_slot(V sym)
{
    return hdr_size(__atomic_load_n(ptr(sym), __ATOMIC_RELAXED)) - 1;
}

void symbol_set_sealed_slot(V sym, size_t slot);

/* The word at SYM_CELL holds the function cell's index in its low CELL_BITS, the global's
   number above that, and flags from bit 56 (objects.c). A published symbol is never dropped, and
   its name is in the program space; a collection marks the others it reaches. */
enum { CELL_BITS = 28, KIND_SHIFT = 56, SEALED_BIT = 58, CALLED_BIT = 59, PUBLISHED_BIT = 60, MARK_BIT = 61 };
#define CELL_MASK ((UINT64_C(1) << CELL_BITS) - 1)
/* Even a fixed field shares its word with the global number, assigned
   concurrently. Only readers of the number need the slot publication. */
static inline uint64_t symbol_bits(V sym) { return __atomic_load_n(&ptr(sym)[SYM_CELL], __ATOMIC_RELAXED); }
static inline bool symbol_published(V sym) { return (symbol_bits(sym) >> PUBLISHED_BIT) & 1; }
/* A number is given once, perhaps by another isolate meanwhile (objects.c). */
static inline size_t symbol_global(V sym)
{
    return (size_t)(__atomic_load_n(&ptr(sym)[SYM_CELL], __ATOMIC_ACQUIRE) >> CELL_BITS & CELL_MASK);
}
/* A lookup leaves an unnumbered symbol alone. global_slot_new reserves
   a number and keeps the symbol for the life of the program, even if
   the slot is unbound. Any VM may do this. */
static inline V *global_slot(VM *vm, V sym)
{
    size_t n = symbol_global(sym);
    return n ? &vm->globals[n] : NULL;
}
static inline V global_value(VM *vm, V sym)
{
    V *slot = global_slot(vm, sym);
    return slot ? *slot : V_CLEARED;
}
V *global_slot_new(VM *vm, V sym);
/* Look up a numbered global, even if unbound, without interning its name. */
static inline V *find_global_slot(VM *vm, const char *name)
{
    V symbol = symbol_find(vm, name, strlen(name));
    return symbol == V_NIL ? NULL : global_slot(vm, symbol);
}
/* Intern and reserve if necessary. May collect. */
static inline V *reserve_global_slot(VM *vm, const char *name)
{
    V sym = intern_cstr(vm, name);
    return sym == V_CLEARED ? NULL : global_slot_new(vm, sym);
}
/* Clear in small batches so a new isolate usually stays in the VM's first page. */
enum { GLOBALS_STEP = 256 };
bool vm_globals_commit(VM *vm, size_t n);
bool program_publish(VM *vm, V sym);
bool program_publish_all(VM *vm);
bool symbol_table_reserve(SymbolTable *t, size_t count);
void symbol_table_put(SymbolTable *t, V sym);
uint64_t hash_bytes(const void *bytes, size_t len);
uint64_t hash_xxh64(const void *bytes, size_t len);

static inline size_t string_length(V s) { return (size_t)hdr_size(ptr(s)[0]); }
static inline char *string_bytes(V s) { return (char *)(ptr(s) + 1); }

/* Whether v is the symbol of this name, by the name and not by interning it, as
   a prover may ask for the time at every inference. */
static inline bool symbol_named(V v, const char *name)
{
    if (!is_symbol(v))
        return false;
    V s = ptr(v)[SYM_NAME];
    size_t n = strlen(name);
    return string_length(s) == n && memcmp(string_bytes(s), name, n) == 0;
}

/* What the byte primitives read and write: a byte buffer, a string, which they only read, or
   the memory a pointer was given a length for. A pointer that has none, or is dead, has length
   0, so that the ordinary bounds check refuses it. A buffer's or string's base lasts until the
   next allocation. */
static inline bool memory_of(V v, char **base, size_t *length)
{
    if (!is_object(v))
        return false;
    if (obj_type(v) == T_BYTES || obj_type(v) == T_STRING) {
        *base = string_bytes(v);
        *length = string_length(v);
        return true;
    }
    if (obj_type(v) == T_POINTER) {
        *base = (char *)(uintptr_t)ptr(v)[POINTER_ADDRESS];
        *length = (size_t)ptr(v)[POINTER_LENGTH];
        return true;
    }
    return false;
}

static inline bool byte_index(V i, size_t width, size_t length)
{
    return is_fix(i) && fixval(i) >= 0 && (uint64_t)fixval(i) + width <= length;
}

/* Whether stores to v are refused: a string, which never changes, a shared buffer, or a pointer
   marked so, by the size in its header. */
static inline bool is_read_only(V v)
{
    return obj_type(v) == T_STRING || hdr_shared(ptr(v)[0]) ||
           (obj_type(v) == T_POINTER && hdr_size(ptr(v)[0]));
}

static inline double float_value(V r)
{
    double d;
    __builtin_memcpy(&d, ptr(r) + FLOAT_VALUE, sizeof d);
    return d;
}

/* ffi.c: C functions called from Shen (docs/ffi.md). */
V h_foreign(VM *vm);
V ffi_primitive(VM *vm, unsigned prim);
bool ffi_loads_libraries(void);
V ffi_name(V f);
V ffi_lookup_name(V f);
V h_foreign_address(VM *vm, V *cell);
const struct shen_api *ffi_api(void);
void ffi_drain_roots(VM *vm);

/* image.c */
/* An image in memory, its pointers as image.c stores them: offsets in the heap, or with one of these
   bits in the program space's symbols or objects. */
#define IMAGE_IN_SYMBOLS (UINT64_C(1) << 62)
#define IMAGE_IN_OBJECTS (UINT64_C(1) << 61)
enum { IMAGE_SYMBOLS, IMAGE_PROGRAM, IMAGE_HEAP, IMAGE_CELLS, IMAGE_CONSTS, IMAGE_GLOBALS, IMAGE_PARTS };
typedef struct {
    V *parts[IMAGE_PARTS];
    size_t words[IMAGE_PARTS];
    size_t free_symbol;
} ImageContents;

/* On-disk sizes for closed reports, with a rebased root and space sizes in words. */
size_t image_root_bytes(V v);
size_t image_symbol_bytes(size_t program, size_t heap);
/* A program's image is of one with an entry point, which nothing replaces as it starts. */
bool image_dump(VM *vm, const char *path);
bool image_append(VM *vm, const char *path, bool program);
uint64_t image_append_contents(const char *path, const ImageContents *image, bool program);
bool image_is_program(const char *path);
bool image_collect(VM *vm);
typedef enum { COPY_BUILDER, COPY_PROGRAM, COPY_CLOSED } RuntimeCopy;
bool image_copy_runtime(const char *from, const char *to, RuntimeCopy mode);
void image_clear_raw(uint64_t *object);
void closed_report(const ImageContents *image, size_t bytes, bool all);
void image_closed(VM *vm, V options, const char *file, ImageContents *image); /* closed.c */
VM *image_load(const char *path, size_t min_semispace_words, size_t stack_words,
               void *compile_stub, void *foreign_stub);

#endif
