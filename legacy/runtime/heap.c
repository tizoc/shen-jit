/* Memory: the VM context, root arrays, the guest stack and the semispace
   copying collector (docs/design.md, "Collection"). */
#define _DEFAULT_SOURCE /* clock_gettime and MAP_ANON under -std=c11 with glibc */
#include "vm.h"

#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <sys/mman.h>
#endif
#include <time.h>

static void fatal(const char *message)
{
    fprintf(stderr, "shen-jit: %s\n", message);
    abort();
}

/* A large object's block (vm.h). */
typedef struct Large {
    uint64_t *object;
    size_t words;
    struct Large *next; /* pending scan, while the array cannot move */
    bool reached, spare;
} Large;

static void fill_cleared(V *from, V *to)
{
    for (V *p = from; p < to; p++)
        *p = V_CLEARED;
}

/* Reserve and release whole mappings. Trimming part of a mapping has
   separate rules on each platform. */
void *reserve_pages(size_t bytes)
{
#ifdef _WIN32
    return win_reserve(bytes);
#else
    void *p = mmap(NULL, bytes, PROT_NONE, MAP_PRIVATE | MAP_ANON, -1, 0);
    return p == MAP_FAILED ? NULL : p;
#endif
}

bool commit_pages(void *at, size_t bytes)
{
#ifdef _WIN32
    return win_commit(at, bytes);
#else
    return mprotect(at, bytes, PROT_READ | PROT_WRITE) == 0;
#endif
}

void release_pages(void *base, size_t bytes)
{
#ifdef _WIN32
    win_release(base);
#else
    munmap(base, bytes);
#endif
}

/* The heap is three regions in one block of reserved address space, which takes
   no memory until it is committed and used. So growing commits more of each, and
   nothing moves. A process limited in address space reserves less, and one that
   starts with larger semispaces reserves that. On macOS each process's start
   takes longer with the size: 1.8 ms at 1 TiB each, 0.1 at this. Each starts a
   little past the last one's reservation, so that their addresses differ in their
   low bits: with those equal, collections took up to half as long again on a
   Ryzen 5 5600X.

   New objects always go in the area, and what a collection keeps goes back and
   forth between the two spaces. So the memory written to is the same each time,
   and stays in the cache, where two semispaces taking turns would be twice as
   much. The area lies between the spaces, so that one range holds what a
   collection may move, and not where it copies to: the collector need not know. */
#define RESERVED_WORDS ((size_t)1 << 33) /* 64 GiB for each region */
/* An isolate's (isolate.c): reserving and releasing the builder's took about 200 us of each
   spawn, and this about 30 (measured on macOS, 2026-11-12). */
#define ISOLATE_RESERVED_WORDS ((size_t)1 << 30) /* 8 GiB */
#define STAGGER_WORDS (((size_t)33 << 17) + (1 << 13)) /* 33 MiB and 64 KiB, so whole pages */
#define HEAP_BYTES(words) ((3 * (words) + 2 * STAGGER_WORDS) * sizeof(uint64_t))

static uint64_t *reserve_heap(size_t min_words, size_t most_words, size_t *words)
{
    for (*words = min_words > most_words ? min_words : most_words; *words >= min_words; *words /= 2) {
        void *p = reserve_pages(HEAP_BYTES(*words));
        if (p) {
#ifdef MADV_HUGEPAGE
            /* Touching fresh small pages costs about as much as allocating
               on them. Without this, Linux may not give huge pages at all. */
            madvise(p, HEAP_BYTES(*words), MADV_HUGEPAGE);
#endif
            return p;
        }
    }
    return NULL;
}

static bool commit_regions(uint64_t *space, uint64_t *area, uint64_t *other, size_t words)
{
    size_t bytes = words * sizeof(V);
    return commit_pages(space, bytes) && commit_pages(area, bytes) && commit_pages(other, bytes);
}

#ifdef _WIN32
/* Always back enough of both copying spaces to evacuate the entire area
   plus the survivors. No collection has to acquire memory to start. */
bool vm_commit_heap(VM *vm, size_t words)
{
    if (words <= vm->committed_words)
        return true;
    if (!win_grow_heap(vm->space, vm->area, vm->other, vm->committed_words * sizeof(V), words * sizeof(V)))
        return false;
    vm->committed_words = words;
    return true;
}

/* Extend all three prefixes together without moving the collection
   threshold. Double to bound the number of trips through VirtualAlloc. */
static bool extend_area(VM *vm, size_t words)
{
    size_t room = (size_t)(vm->hlimit - vm->hp);
    if (words <= room || words - room > vm->deferred_words)
        return false;
    size_t added = vm->committed_words;
    if (added > vm->space_words - vm->committed_words)
        added = vm->space_words - vm->committed_words;
    if (added < words - room)
        added = words - room;
    if (!vm_commit_heap(vm, vm->committed_words + added))
        return false;
    if (added > vm->deferred_words)
        added = vm->deferred_words;
    vm->hlimit += added;
    vm->deferred_words -= added;
    return true;
}
#endif

/* On Windows extend_area backs the new room only as allocations need it.
   Image copies still request their full destination through vm_commit_heap. */
static void grow_heap(VM *vm, size_t words)
{
#ifndef _WIN32
    if (!commit_regions(vm->space, vm->area, vm->other, words))
        return;
#endif
    vm->space_words = words;
    vm_fresh_area(vm);
}

static void area_limit(VM *vm, size_t room)
{
#ifdef _WIN32
    size_t backed = vm->committed_words - (size_t)(vm->live_end - vm->space);
    vm->deferred_words = room > backed ? room - backed : 0;
    room -= vm->deferred_words;
#endif
    vm->hlimit = vm->area + room;
}

/* Allow four words for new allocations per word copied or scanned. */
size_t vm_semispace_for(size_t live_words) { return live_words * 5; }

/* Empties the area, whose room is what the space's contents leave of a semispace. */
void vm_fresh_area(VM *vm)
{
    vm->hp = vm->area_from = vm->area;
    area_limit(vm, vm->space_words - (size_t)(vm->live_end - vm->space));
}

/* Once a collection has left too little room below the reserve, give the empty
   area the rest of SHEN_JIT_MAX_HEAP, so that the error can be made. live
   counts the live words, large objects included but not spares. */
static void open_reserve(VM *vm, size_t live)
{
    vm_fresh_area(vm);
    if (!vm->max_words)
        return;
    size_t room = vm->space_words - (size_t)(vm->live_end - vm->space);
    size_t left = vm->max_words > live ? vm->max_words - live : 0;
    if (left < room)
        area_limit(vm, left);
}

/* The VM, its global slots and its guest stack share one reservation.
   Each grows into fresh pages without moving addresses held by the JIT. */
#define MAX_STACK_WORDS ((size_t)1 << 27) /* 1 GiB */
#define MAX_GLOBALS ((size_t)1 << 24)

static size_t page_round(size_t bytes) { return (bytes + 65535) & ~(size_t)65535; }

bool vm_globals_commit(VM *vm, size_t n)
{
    if (n <= vm->globals_committed)
        return true;
    if (n > MAX_GLOBALS)
        return false;
    size_t want = (n + GLOBALS_STEP - 1) / GLOBALS_STEP * GLOBALS_STEP;
    if (want > MAX_GLOBALS)
        want = MAX_GLOBALS;
    size_t from = page_round(offsetof(VM, globals) + vm->globals_committed * sizeof(V));
    size_t to = page_round(offsetof(VM, globals) + want * sizeof(V));
    if (to > from && !commit_pages((char *)vm + from, to - from))
        return false;
    fill_cleared(vm->globals + vm->globals_committed, vm->globals + want);
    vm->globals_committed = want;
    return true;
}

static VM *vm_block(void)
{
    size_t offset = page_round(offsetof(VM, globals) + MAX_GLOBALS * sizeof(V));
    size_t bytes = offset + MAX_STACK_WORDS * sizeof(V);
    VM *vm = reserve_pages(bytes);
    if (!vm)
        return NULL;
    if (!commit_pages(vm, page_round(offsetof(VM, globals)))) {
        release_pages(vm, bytes);
        return NULL;
    }
    memset(vm, 0, offsetof(VM, globals)); /* fresh pages are zero; this says so */
    vm->block_bytes = bytes;
    vm->stack = (V *)((char *)vm + offset);
    vm->stack_max_words = MAX_STACK_WORDS;
    return vm;
}

/* Fresh pages scan as fixnum zero. Commit only new pages, leaving
   any partial page at the end of the old prefix intact. */
bool vm_stack_grow(VM *vm, size_t need_words)
{
    size_t want = vm->stack_words ? vm->stack_words : need_words;
    if (!want || need_words > vm->stack_max_words)
        return false;
    while (want < need_words)
        want *= 2;
    if (want > vm->stack_max_words)
        want = vm->stack_max_words;
    size_t from = page_round(vm->stack_words * sizeof(V));
    size_t to = page_round(want * sizeof(V));
    if (to > from && !commit_pages((char *)vm->stack + from, to - from))
        return false;
    vm->stack_words = want;
    return true;
}

#ifdef __APPLE__
/* Reserving and releasing 24 GiB costs tens of microseconds on macOS.
   A worker that never collected has written only to the allocation area.
   Clear that entire prefix before publishing the mapping. No VM, global,
   stack, large block or thread is reused. */
static bool keep_isolate_heap(VM *vm)
{
    if (vm->collections || vm->space_words != ISOLATE_HEAP_WORDS ||
        vm->reserved_words != ISOLATE_RESERVED_WORDS || vm_owns_program(vm) ||
        __atomic_load_n(&vm->program->spare_heap, __ATOMIC_RELAXED))
        return false;
    memset(vm->area, 0, vm->space_words * sizeof(V));
    uint64_t *empty = NULL;
    return __atomic_compare_exchange_n(&vm->program->spare_heap, &empty, vm->space, false,
                                       __ATOMIC_RELEASE, __ATOMIC_RELAXED);
}

static void release_spare_heap(Program *p)
{
    uint64_t *base = __atomic_exchange_n(&p->spare_heap, NULL, __ATOMIC_ACQUIRE);
    if (base)
        release_pages(base, HEAP_BYTES(ISOLATE_RESERVED_WORDS));
}
#endif

/* The heap and stack of a new VM, whose program is set. */
static VM *vm_heap(VM *vm, size_t semispace_words, size_t stack_words, size_t reserved_words)
{
    if (!vm->space)
        vm->space = reserve_heap(semispace_words, reserved_words, &vm->reserved_words);
    vm->area = vm->space ? vm->space + vm->reserved_words + STAGGER_WORDS : NULL;
    vm->other = vm->space ? vm->area + vm->reserved_words + STAGGER_WORDS : NULL;
    size_t initial = semispace_words;
#ifdef _WIN32
    if (initial > (1 << 17))
        initial = 1 << 17; /* 1 MiB per region until the program needs more */
#endif
    /* An isolate numbering a global meanwhile commits this one's slot too, under the isolates' lock
       (program_add_global), once this context is listed. */
    if (!vm->space || !vm_stack_grow(vm, stack_words) ||
        !vm_globals_commit(vm, __atomic_load_n(&vm->program->nglobals, __ATOMIC_ACQUIRE)) ||
        !commit_regions(vm->space, vm->area, vm->other, initial)) {
        vm_destroy(vm);
        return NULL;
    }
#ifdef _WIN32
    vm->committed_words = initial;
#endif
    vm->space_words = semispace_words;
    vm->live_end = vm->space;
    vm_fresh_area(vm);
    vm->fp = vm->top = vm->stack;
    vm_set_limit(vm, vm->stack);
    vm->exception = V_NIL;
    vm->api = ffi_api();
    vm->fail = V_NIL;
    vm->chars = V_NIL;
    vm->messages = V_NIL;
    vm->trace = V_NIL;
    vm->dead = V_NIL;
    vm->trace_floor = SIZE_MAX;
    return vm;
}

/* Reserve stable addresses for native code. Commit pages only as slots
   are added. On a constrained host try successively smaller ranges. */
static bool ra_init(RootArray *ra, size_t bytes)
{
    for (; bytes >= 65536; bytes /= 2) {
        if ((ra->base = reserve_pages(bytes))) {
            ra->limit = bytes / sizeof(V);
            return true;
        }
    }
    return false;
}

VM *vm_create(size_t semispace_words, size_t stack_words)
{
    VM *vm = vm_block();
    if (!vm)
        return NULL;
    /* A VM made here owns a program of its own, as the builder does. */
    if (!(vm->program = calloc(1, sizeof *vm->program))) {
        vm_destroy(vm);
        return NULL;
    }
    vm->program->owner = vm;
    vm->program->nglobals = 1;
    if (!program_init(&vm->program->space)) {
        vm_destroy(vm);
        return NULL;
    }
    if (!vm_heap(vm, semispace_words, stack_words, RESERVED_WORDS))
        return NULL;
    /* Reserve roots last. One GiB covers every symbol and cell zero.
       Constants use 32-bit slot indices. */
    if (!ra_init(&vm->program->cells, (size_t)1 << 30) ||
        !ra_init(&vm->program->consts, (size_t)32 << 30)) {
        vm_destroy(vm);
        return NULL;
    }
    return vm;
}

/* A context of a program another VM owns: an isolate's (isolate.c). It may not define. */
VM *vm_create_context(Program *program, size_t semispace_words, size_t stack_words)
{
    VM *vm = vm_block();
    if (!vm)
        return NULL;
    vm->program = program;
#ifdef __APPLE__
    if (semispace_words == ISOLATE_HEAP_WORDS) {
        vm->space = __atomic_exchange_n(&program->spare_heap, NULL, __ATOMIC_ACQUIRE);
        vm->reserved_words = ISOLATE_RESERVED_WORDS;
    }
#endif
    return vm_heap(vm, semispace_words, stack_words, ISOLATE_RESERVED_WORDS);
}

static void ra_free(RootArray *ra)
{
    if (ra->base)
        release_pages(ra->base, ra->limit * sizeof(V));
}

void vm_destroy(VM *vm)
{
    if (!vm)
        return;
    ffi_drain_roots(vm);
#ifdef __APPLE__
    if (vm->space && keep_isolate_heap(vm))
        vm->space = NULL;
#endif
    if (vm->space)
        release_pages(vm->space < vm->other ? vm->space : vm->other, HEAP_BYTES(vm->reserved_words));
    free(vm->own.current);
    for (size_t i = 0; i < vm->nlarge; i++)
        free(vm->large[i].object);
    free(vm->large);
    free(vm->handlers);
    free(vm->croots);
    for (size_t i = 0; i * FOREIGN_ROOT_CHUNK < vm->nforeign_roots; i++)
        free(vm->foreign_roots[i]);
    free(vm->foreign_roots);
    free(vm->trace_files);
    free(vm->files);
    free(vm->guards);
    Program *p = vm->program;
    if (p && p->owner == vm && isolates_free(p)) { /* or isolates still run it, an embedder's mistake */
#ifdef __APPLE__
        release_spare_heap(p);
#endif
        if (p->origins) {
            AddrMap *files = p->origins;
            for (size_t i = 0; i < files->n; i++)
                free((void *)files->entries[i].value);
            addr_map_free(files);
            free(p->origins);
        }
        program_release(&p->space);
        while (p->published.current) {
            SymbolSlots *a = p->published.current;
            p->published.current = a->previous;
            free(a);
        }
        ra_free(&p->cells);
        ra_free(&p->consts);
        free(p->owned);
        free(p->free_consts);
        free(p);
    }
    release_pages(vm, vm->block_bytes);
}

bool ra_extend(RootArray *ra, size_t n)
{
    if (n > ra->limit - ra->count)
        return false;
    size_t end = ra->count + n;
    if (end > ra->committed) {
        size_t to = page_round(end * sizeof(V)) / sizeof(V);
        if (!commit_pages(ra->base + ra->committed, (to - ra->committed) * sizeof(V)))
            return false;
        ra->committed = to;
    }
    fill_cleared(ra->base + ra->count, ra->base + end);
    ra->count = end;
    return true;
}

bool ra_push(RootArray *ra, V v, size_t *index)
{
    if (!ra_extend(ra, 1))
        return false;
    *index = ra->count - 1;
    *ra_at(ra, *index) = v;
    return true;
}

/* Weak lists: values that a collection drops when nothing else reaches
   them. */
static bool weak_push(V **list, size_t *n, size_t *cap, V v)
{
    V *l = grow_array(*list, cap, *n, sizeof *l, 16);
    if (!l)
        return false;
    *list = l;
    (*list)[(*n)++] = v;
    return true;
}

bool vm_track_file(VM *vm, V stream) { return weak_push(&vm->files, &vm->nfiles, &vm->files_cap, stream); }

bool vm_guard(VM *vm, V pointer, V value)
{
    Guard *guards = grow_array(vm->guards, &vm->guards_cap, vm->nguards, sizeof *guards, 16);
    if (!guards)
        return false;
    vm->guards = guards;
    vm->guards[vm->nguards++] = (Guard){pointer, value};
    return true;
}

/* Constant slots. A code object owns the range [cbase, cbase + nconst +
   ncode) of vm->program->consts: the collector copies those slots when it scans the
   code object, and once the code object is dead, clears them and reuses
   them. Its native code still holds their addresses, but cannot run again: a
   running function keeps its closure in its frame. Other slots are roots:
   sealed-call slots, which a load shares, and the ranges of code still being
   loaded. */

/* Missing ownership metadata leaves slots rooted. Grow before a range
   is used, so promotion never allocates while transferring ownership. */
void vm_reserve_owners(Program *p, size_t end)
{
    size_t had = p->owned_cap;
    unsigned char *owned = grow_to(p->owned, &p->owned_cap, end, 1, 4096);
    if (owned) {
        memset(owned + had, ROOT_SLOT, p->owned_cap - had);
        p->owned = owned;
    }
}

/* Released runs are immediately reusable. The collector rebuilds the
   index in slot order, so even adjacent releases need no sorting. */
static void free_range(Program *p, size_t start, size_t len)
{
    memset(p->owned + start, FREE_SLOT, len);
    void *ranges = grow_array(p->free_consts, &p->free_consts_cap,
                              p->nfree_consts, sizeof *p->free_consts, 256);
    if (!ranges)
        return; /* still free, retry at the next collection */
    p->free_consts = ranges;
    p->free_consts[p->nfree_consts++] = (ConstRange){start, len};
}

static size_t tracked_slots(const Program *p)
{
    return p->owned_cap < p->consts.count ? p->owned_cap : p->consts.count;
}

/* The loader may collect before filling all n slots. Even the cleared
   ones are roots until the range goes to its code or is released. */
size_t vm_consts_alloc(VM *vm, size_t n)
{
    Program *p = vm->program;
    for (size_t i = 0; n && i < p->nfree_consts; i++) {
        ConstRange *r = &p->free_consts[i];
        if (r->len < n)
            continue;
        size_t start = r->start;
        r->start += n;
        r->len -= n;
        if (!r->len)
            *r = p->free_consts[--p->nfree_consts];
        memset(p->owned + start, ROOT_SLOT, n);
        return start;
    }
    size_t start = p->consts.count;
    if (!ra_extend(&p->consts, n))
        return SIZE_MAX;
    if (p->consts.count > p->owned_cap)
        vm_reserve_owners(p, p->consts.count);
    return start;
}

/* An abandoned load or a pair of tracking roots. */
void vm_consts_release(VM *vm, size_t start, size_t n)
{
    Program *p = vm->program;
    for (size_t i = 0; i < n; i++)
        *ra_at(&p->consts, start + i) = V_CLEARED;
    if (n && start + n <= p->owned_cap)
        free_range(p, start, n);
}

/* Called at construction, promotion and image restoration. Never allocates. */
void vm_track_code(Program *p, const V *code, enum ConstantOwner owner)
{
    /* Only the program's main VM adds code. Anonymous code can raise this bound
       while workers collect, but their installed frames already fit. */
    if (code[CODE_FRAME] > __atomic_load_n(&p->max_frame, __ATOMIC_RELAXED))
        __atomic_store_n(&p->max_frame, code[CODE_FRAME], __ATOMIC_RELAXED);
    size_t base = code[CODE_CBASE], n = code[CODE_NCONST] + code[CODE_NCODE];
    size_t end = tracked_slots(p);
    if (n && base < end && n <= end - base)
        memset(p->owned + base, owner, n);
}

/* A run of permanent constants needs neither tracing nor sweeping.
   Read eight ownership bytes at once, even at an unaligned offset. */
static size_t skip_permanent(const Program *p, size_t i, size_t end)
{
    uint64_t tags;
    while (end - i >= sizeof tags) {
        memcpy(&tags, p->owned + i, sizeof tags);
        if (tags != PROGRAM * UINT64_C(0x0101010101010101))
            break;
        i += sizeof tags;
    }
    return i;
}

/* A cleared root means a hole only in an image, once all code has
   claimed its slots. During a load it could be a construction root. */
static bool free_slot(Program *p, size_t i, bool image)
{
    if (image)
        return p->owned[i] == ROOT_SLOT && *ra_at(&p->consts, i) == V_CLEARED;
    return p->owned[i] == OWNED || p->owned[i] == FREE_SLOT;
}

/* After GC, unmarked code joins the holes already free. Keep the
   pages for reuse, but drop a free suffix from scans and images. */
static void sweep_code(Program *p, bool image)
{
    size_t n = tracked_slots(p);
    p->nfree_consts = 0;
    for (size_t i = 0; i < n;) {
        i = skip_permanent(p, i, n);
        if (i == n)
            break;
        if (!free_slot(p, i, image)) {
            if (p->owned[i] == REACHED)
                p->owned[i] = OWNED;
            i++;
            continue;
        }
        size_t start = i;
        do {
            if (p->owned[i] == OWNED)
                *ra_at(&p->consts, i) = V_CLEARED;
            i++;
        } while (i < n && free_slot(p, i, image));
        if (i == p->consts.count && !image) {
            memset(p->owned + start, ROOT_SLOT, i - start);
            p->consts.count = start;
        } else
            free_range(p, start, i - start);
    }
}

void vm_find_free_consts(Program *p) { sweep_code(p, true); }

/* Whether an address is in the heap's used part or in a live large object. */
bool vm_in_heap(const VM *vm, const void *at)
{
    const uint64_t *p = at;
    if ((p >= vm->space && p < vm->live_end) || (p >= vm->area_from && p < vm->hp))
        return true;
    size_t lo = 0, hi = vm->nlarge; /* the first large object after p */
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (vm->large[mid].object <= p)
            lo = mid + 1;
        else
            hi = mid;
    }
    return lo > 0 && !vm->large[lo - 1].spare && p < vm->large[lo - 1].object + vm->large[lo - 1].words;
}

void vm_root(VM *vm, V *slot)
{
    V **roots = grow_array(vm->croots, &vm->croots_cap, vm->ncroots, sizeof *roots, 64);
    if (!roots)
        fatal("cannot grow the C root stack");
    vm->croots = roots;
    vm->croots[vm->ncroots++] = slot;
}

/* Collection. */

typedef struct {
    uint64_t *from;
    size_t from_words;
    uint64_t *next; /* to-space allocation cursor */
    VM *vm;
    Large *pending;
} Copy;

/* A pointer outside from-space is to a large object, which stays where it
   is. Mark each once. Only vectors can contain pointers to follow. */
static V reach_large(Copy *c, V v)
{
    VM *vm = c->vm;
    uint64_t *p = ptr(v);
    size_t lo = 0, hi = vm->nlarge;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (vm->large[mid].object < p)
            lo = mid + 1;
        else
            hi = mid;
    }
    if (lo == vm->nlarge || vm->large[lo].object != p || vm->large[lo].spare)
        fatal("collector found a pointer outside the heap");
    Large *l = &vm->large[lo];
    if (!l->reached) {
        l->reached = true;
        if (hdr_type(p[0]) == T_VECTOR) {
            l->next = c->pending;
            c->pending = l;
        }
    }
    return v;
}

/* What is in the program space stays where it is, and is not scanned: nothing there points
   into the heap. A symbol that is not published is marked, so that the sweep keeps it. */
static V reach_program(VM *vm, V v)
{
    uint64_t *p = ptr(v);
    /* First spawn publishes every name. Once shared, the flags word
       may change concurrently and no symbol needs marking. */
    if (!vm->program->isolates && vm_owns_program(vm) && in_symbols(vm, p) && !symbol_published(v))
        p[SYM_CELL] |= UINT64_C(1) << MARK_BIT;
    return v;
}

static V copy_value(Copy *c, V v)
{
    if (!is_ptr(v))
        return v;
    uint64_t *p = ptr(v);
    if (p < c->from || p >= c->from + c->from_words) {
        if (in_program(c->vm, p))
            return reach_program(c->vm, v);
        if (!c->vm->copy_large)
            return reach_large(c, v);
    }
    if (p[0] == V_FORWARD)
        return p[1];
    return forward_object(v, &c->next, c->from, c->from_words * sizeof(V), INSIDE_RANGE);
}

static void copy_slot(Copy *c, V *slot) { *slot = copy_value(c, *slot); }

/* Scan to-space linearly. A word at an object boundary is either a header or
   the head of a pair (docs/semantics.md, section 2). Many slots hold no pointer
   (fixnums, booleans, []), so they are tested before the call. A slot that
   holds the same pointer as the object's last one gets the same copy without
   the call: absvector fills every slot with the symbol shen.fail!, and a
   Prolog vector has a million of them. */
static void scan_values(Copy *c, uint64_t *s, uint64_t w)
{
    size_t first, count;
    obj_values(w, &first, &count);
    V last = 0, moved = 0;
    for (size_t i = 0; i < count; i++) {
        V v = s[first + i];
        if (v == last)
            s[first + i] = moved;
        else if (is_ptr(v))
            s[first + i] = moved = copy_value(c, last = v);
    }
}

static void scan(Copy *c, uint64_t *s)
{
    while (s < c->next) {
        uint64_t w = *s;
        if (is_header(w)) {
            scan_values(c, s, w);
            /* A code object's constant slots go with it, when it owns them. */
            if (hdr_type(w) == T_CODE && s[CODE_CBASE] < c->vm->program->owned_cap &&
                c->vm->program->owned[s[CODE_CBASE]] == OWNED)
                for (size_t i = 0; i < s[CODE_NCONST] + s[CODE_NCODE]; i++) {
                    V *slot = ra_at(&c->vm->program->consts, s[CODE_CBASE] + i);
                    c->vm->program->owned[s[CODE_CBASE] + i] = REACHED;
                    if (is_ptr(*slot))
                        copy_slot(c, slot);
                }
            s += obj_words(w);
        } else {
            if (is_ptr(s[0]))
                copy_slot(c, &s[0]);
            /* Only an already linked tail can point to the next pair in
               to-space. Shared tails, cycles and dotted ends still need forwarding. */
            if (is_ptr(s[1]) && s[1] != tagged(s + 2, TAG_PAIR))
                copy_slot(c, &s[1]);
            s += 2;
        }
    }
}

/* Scan to-space from s, and the large objects reached, until neither has
   anything left to scan. */
static void drain(Copy *c, uint64_t *s)
{
    for (;;) {
        scan(c, s);
        s = c->next;
        if (!c->pending)
            return;
        Large *l = c->pending;
        c->pending = l->next;
        l->next = NULL;
        uint64_t *o = l->object;
        scan_values(c, o, o[0]);
    }
}

/* Only live blocks influence growth. Strings and byte buffers have no pointers to scan. */
typedef struct {
    size_t words, raw_words;
} LargeLive;

/* Dead large objects become spares, and the spares from the last collection
   go back to the system. */
static LargeLive sweep_large(VM *vm)
{
    LargeLive live = {0};
    size_t kept = 0;
    vm->large_words = 0;
    for (size_t i = 0; i < vm->nlarge; i++) {
        Large l = vm->large[i];
        if (l.spare) {
            free(l.object);
            continue;
        }
        if (l.reached) {
            live.words += l.words;
            unsigned type = hdr_type(l.object[0]);
            if (type == T_STRING || type == T_BYTES)
                live.raw_words += l.words;
        }
        l.spare = !l.reached;
        l.reached = false;
        vm->large[kept++] = l;
        vm->large_words += l.words;
    }
    vm->nlarge = kept;
    vm->large_since = 0;
    return live;
}

static void free_spares(VM *vm)
{
    size_t kept = 0;
    for (size_t i = 0; i < vm->nlarge; i++)
        if (vm->large[i].spare) {
            free(vm->large[i].object);
            vm->large_words -= vm->large[i].words;
        } else {
            vm->large[kept++] = vm->large[i];
        }
    vm->nlarge = kept;
}

/* Numbering a global keeps its name. Compiling a reference alone
   can only number a published symbol. */
static bool keep_symbol(VM *vm, V sym)
{
    size_t cell = symbol_cell(sym);
    return (ptr(sym)[SYM_CELL] & (UINT64_C(1) << MARK_BIT | UINT64_C(1) << CALLED_BIT)) ||
           symbol_global(sym) || *cell_function(vm, cell) != V_CLEARED || *cell_arity(vm, cell) != V_CLEARED;
}

/* Drop the unused suffix of both arrays after a burst of temporary
   symbols. Interior holes keep their numbers for reuse. */
static void trim_symbols(Program *program, size_t live)
{
    Space *p = &program->space;
    V *end = p->symbols_next;
    while (end > p->base && !end[-SYM_WORDS])
        end -= SYM_WORDS;
    if (end == p->symbols_next)
        return;
    p->symbols_next = end;
    size_t n = (size_t)(end - p->base) / SYM_WORDS;
    program->cells.count = 2 * (n + 1);
    if (live == n) { /* No holes below the cut. Discard the whole list at once. */
        p->free_symbol = 0;
        return;
    }
    uint64_t *link = &p->free_symbol;
    while (*link) {
        V *slot = p->base + (*link - 1) * SYM_WORDS;
        if (*link > n)
            *link = slot[1];
        else
            link = slot + 1;
    }
}

/* The table of symbols that are not published is weak (objects.c): after everything else is
   copied, a new table gets the surviving symbols with their names. The others give back
   their cells and symbol slots.
   Symbols published since the last collection leave the table. */
static void sweep_symbols(VM *vm, Copy *c)
{
    SymbolSlots *old = vm->own.current;
    size_t cap = old ? old->cap : 0;
    Program *program = vm->program;
    size_t live = 0;
    for (size_t i = 0; i < cap; i++) {
        V s = old->slots[i];
        if (s && !symbol_published(s) && keep_symbol(vm, s)) {
            ptr(s)[SYM_CELL] |= UINT64_C(1) << MARK_BIT;
            live++;
        }
    }
    SymbolTable t = {0};
    bool rebuild = symbol_table_reserve(&t, live);
    uint64_t *mark = c->next;
    for (size_t i = 0; i < cap; i++) {
        V s = old->slots[i];
        if (!s || symbol_published(s))
            continue;
        uint64_t *p = ptr(s);
        if (rebuild && !((p[SYM_CELL] >> MARK_BIT) & 1)) {
            program_free_symbol(vm, p);
            continue;
        }
        p[SYM_CELL] &= ~(UINT64_C(1) << MARK_BIT);
        copy_slot(c, &p[SYM_NAME]);
        if (rebuild)
            symbol_table_put(&t, s);
    }
    drain(c, mark);
    if (!rebuild) /* Keep the old table, with every name forwarded. */
        return;
    trim_symbols(program, t.count + program->published.count);
    free(old);
    vm->own = t;
}


/* Slots above the published top are dead by the call-window invariants.
   Slots at or above the dirty mark hold fixnum 0 or V_CLEARED. After
   clearing up to the mark, we can lower it to FP + max_frame. Every
   suspended frame starts at or below FP, so none extends beyond that,
   and resumed callers write below it. Returns the new mark. */
static V *clear_above_top(const VM *vm, V *stack, size_t words, V *fp, V *top, V *limit)
{
    if (limit > top)
        fill_cleared(top, limit);
    V *mark = fp + __atomic_load_n(&vm->program->max_frame, __ATOMIC_RELAXED);
    if (mark > stack + words)
        mark = stack + words;
    return mark > top ? mark : top;
}

/* Clear what suspended callers never read again, or a recursion keeps alive every value its frames
   once held. The word before each return address gives the caller's window and dead slots
   (return_label in jit.c). The adapter's has no window, and older frames stay as they are. */
static void clear_frames(VM *vm)
{
    for (V *fp = vm->fp; fp > vm->stack;) {
        uint64_t call;
        memcpy(&call, (const char *)(uintptr_t)fp[0] - sizeof call, sizeof call);
        if (!(call & UINT16_MAX))
            break;
        fp -= call & UINT16_MAX;
        V *slot = fp + 2;
        for (uint64_t dead = call >> 16; dead; dead >>= 1, slot++)
            if (dead & 1)
                *slot = V_CLEARED;
    }
}

static LargeLive collect_into(VM *vm, uint64_t *to)
{
    clear_frames(vm);
    uint64_t *from = vm->space < vm->area ? vm->space : vm->area;
    uint64_t *from_end = vm->space < vm->area ? vm->hp : vm->live_end;
    Copy c = {from, (size_t)(from_end - from), to, vm, NULL};
    for (V *p = vm->stack; p < vm->top; p++)
        copy_slot(&c, p);
    /* Function cells hold only what is in the program space (program_promote), and the constant
       slots of top-level code may point into its owner's heap alone, so only its collections
       scan them; another context's heap holds no code (Program). */
    bool owner = vm_owns_program(vm);
    for (size_t n = 1, top = __atomic_load_n(&vm->program->nglobals, __ATOMIC_ACQUIRE); n < top; n++)
        copy_slot(&c, &vm->globals[n]);
    ffi_drain_roots(vm);
    for (size_t i = 0; i < vm->nforeign_roots; i++)
        copy_slot(&c, &vm->foreign_roots[i / FOREIGN_ROOT_CHUNK][i % FOREIGN_ROOT_CHUNK].value);
    /* A slot of shared code may be bound by an isolate meanwhile (jit.c, resolving a call), so it is
       written only if what it holds moved, which a value of the program space never does. */
    size_t tracked = owner ? tracked_slots(vm->program) : 0;
    for (size_t i = 0; owner && i < vm->program->consts.count; i++) {
        if (i < tracked)
            i = skip_permanent(vm->program, i, tracked);
        if (i == vm->program->consts.count)
            break;
        if (i >= tracked || vm->program->owned[i] == ROOT_SLOT) {
            V *slot = ra_at(&vm->program->consts, i);
            V v = __atomic_load_n(slot, __ATOMIC_RELAXED), moved_to = copy_value(&c, v);
            if (moved_to != v)
                *slot = moved_to;
        }
    }
    for (size_t i = 0; i < vm->ncroots; i++)
        copy_slot(&c, vm->croots[i]);
    for (size_t i = 0; i < vm->nargs_active; i++)
        copy_slot(&c, &vm->args[i]);
    copy_slot(&c, &vm->exception);
    copy_slot(&c, &vm->fail);
    copy_slot(&c, &vm->chars);
    copy_slot(&c, &vm->messages);
    copy_slot(&c, &vm->trace);
    copy_slot(&c, &vm->dead);
    /* A guard's value counts as reached whether or not its pointer is, so what one pointer's
       value uses stays alive until that value has been taken. */
    for (size_t i = 0; i < vm->nguards; i++)
        copy_slot(&c, &vm->guards[i].value);
    drain(&c, to);
    /* The values of pointers that nothing reached go on the list. Each pair fits in the space
       its pointer, which is not copied, leaves in to-space, and holds only what is copied. */
    size_t guarded = 0;
    for (size_t i = 0; i < vm->nguards; i++) {
        uint64_t *o = ptr(vm->guards[i].pointer);
        if (o[0] == V_FORWARD) {
            vm->guards[guarded].pointer = o[1];
            vm->guards[guarded++].value = vm->guards[i].value;
        } else {
            uint64_t *pair = c.next;
            c.next += 2;
            pair[0] = vm->guards[i].value;
            pair[1] = vm->dead;
            vm->dead = tagged(pair, TAG_PAIR);
        }
    }
    vm->nguards = guarded;
    if (owner && !vm->program->isolates) /* once isolates exist, every symbol stays (objects.c) */
        sweep_symbols(vm, &c);
    LargeLive large = sweep_large(vm);
    if (owner)
        sweep_code(vm->program, false);

    /* Sweep the file streams: keep those that were copied and are still
       open, and close those that nothing reached. */
    size_t kept = 0;
    for (size_t i = 0; i < vm->nfiles; i++) {
        uint64_t *o = ptr(vm->files[i]);
        if (o[0] != V_FORWARD) {
            if (o[STREAM_FLAGS] & STREAM_OPEN)
                fclose((FILE *)(uintptr_t)o[STREAM_HANDLE]);
        } else if (ptr(o[1])[STREAM_FLAGS] & STREAM_OPEN) {
            vm->files[kept++] = o[1];
        }
    }
    vm->nfiles = kept;
    if (owner && vm->program->jit)
        jit_sweep_native(vm);

    vm->space = to;
    vm->live_end = c.next;
    vm->collections++;
    vm_set_limit(vm, clear_above_top(vm, vm->stack, vm->stack_words, vm->fp, vm->top, vm->stack_limit));
    return large;
}

static double seconds(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
}

static bool collect(VM *vm, size_t need_words, uint64_t *fresh)
{
    double start = seconds();
    uint64_t *old = vm->space, *old_end = vm->live_end, *area_from = vm->area_from, *area_end = vm->hp;
    size_t held = (size_t)(old_end - old) + (size_t)(area_end - area_from) + vm->large_words;
    if (held > vm->peak_heap_words) {
        vm->peak_heap_words = held;
        vm->large_at_peak = vm->large_words;
    }
    LargeLive large = collect_into(vm, fresh ? fresh : vm->other);
    vm->other = old;
#ifdef __APPLE__
    if (fresh) {
        vm->area = fresh + vm->reserved_words + STAGGER_WORDS;
        vm->other = vm->area + vm->reserved_words + STAGGER_WORDS;
    }
#endif
    vm_fresh_area(vm);
    /* Under stress nothing is left to read where objects were, so that a stale pointer
       fails at once instead of finding what it pointed to still there. Not an address
       on any target, and tagged as a procedure if it is ever read as a value. */
    if (vm->stress) {
        for (uint64_t *p = old; p < old_end; p++)
            *p = UINT64_C(0xDEADDEADDEADDEAD);
        for (uint64_t *p = area_from; p < area_end; p++)
            *p = UINT64_C(0xDEADDEADDEADDEAD);
    }

    /* Large strings and buffers need no copying. Allow two words per
       word beyond twice the rest, then five quarters beyond eight times
       the rest. Even an all-buffer heap leaves room for the error reserve.
       Pending allocations and live vectors get the full growth factor. */
    size_t live = (size_t)(vm->live_end - vm->space) + large.words;
    size_t other = live + need_words - large.raw_words;
    size_t excess = large.raw_words > 2 * other ? large.raw_words - 2 * other : 0;
    size_t want = vm_semispace_for(live + need_words - excess) + 2 * excess;
    if (large.raw_words > 8 * other)
        want -= (large.raw_words - 8 * other) * 3 / 4;
    size_t limit = vm->max_words && vm->max_words < vm->reserved_words ? vm->max_words : vm->reserved_words;
    if (want > limit)
        want = limit;
    if (want > vm->space_words)
        grow_heap(vm, want);
    /* At SHEN_JIT_MAX_HEAP, the last tenth of the heap is a reserve: an
       allocation that does not fit below it fails, and raising the "out of
       memory" error may then use it. Without it, a heap full of live data
       would leave no room for the error. Large objects count, as in
       past_limit, though they take no room in the semispace. */
    if (vm->max_words) {
        size_t usable = vm->max_words / 10 * 9, space = vm->space_words - (size_t)(vm->live_end - vm->space);
        if (usable - (live < usable ? live : usable) < space)
            area_limit(vm, live < usable ? usable - live : 0);
    }
#ifdef _WIN32
    extend_area(vm, need_words);
    if (vm->stress)
        vm->deferred_words = 0; /* the next slow path must collect */
#endif
    /* Under stress, new objects go past the words just overwritten for as long as
       they fit, or they would land on what a stale pointer points to and hide it.
       And leave room for this request or vm->stress words, so inline allocation in
       native code also collects. */
    size_t room = need_words > vm->stress ? need_words : vm->stress;
    if (vm->stress) {
        if (room <= (size_t)(vm->hlimit - vm->area) &&
            (size_t)(area_end - vm->area) <= (size_t)(vm->hlimit - vm->area) - room)
            vm->hp = vm->area_from = area_end;
        if ((size_t)(vm->hlimit - vm->hp) >= room)
            vm->hlimit = vm->hp + room;
    }
    double pause = seconds() - start;
    vm->gc_seconds += pause;
    if (pause > vm->gc_longest)
        vm->gc_longest = pause;
    if ((size_t)(vm->hlimit - vm->hp) < need_words) {
        open_reserve(vm, live);
        return false;
    }
    return true;
}

bool vm_collect(VM *vm, size_t need_words)
{
    return collect(vm, need_words, NULL);
}

/* Round the start up, including when the reservation is only page
   aligned. Leave the address range in place for the next burst. */
static bool discard_tail(uint64_t *base, size_t keep, size_t words)
{
    uintptr_t from = page_round((uintptr_t)(base + keep));
    uintptr_t end = (uintptr_t)(base + words);
    if (from >= end)
        return true;
#ifdef _WIN32
    return win_decommit((void *)from, end - from);
#elif defined(__APPLE__)
    /* MADV_DONTNEED on macOS leaves the pages resident. */
    return mmap((void *)from, end - from, PROT_READ | PROT_WRITE,
                MAP_PRIVATE | MAP_ANON | MAP_FIXED, -1, 0) != MAP_FAILED;
#else
    return madvise((void *)from, end - from, MADV_DONTNEED) == 0;
#endif
}

#define STACK_MARGIN 1024

/* The post-collection dirty mark covers suspended frames. Leave room
   for unchecked leaf calls, and keep the main stack's initial 512 KiB. */
static bool trim_stack(VM *vm)
{
    size_t mark = (size_t)(vm->stack_limit - vm->stack);
    size_t want = vm->stack_words;
    while (want / 2 >= (1 << 16) && want / 2 >= mark + STACK_MARGIN)
        want /= 2;
    if (want == vm->stack_words)
        return true;
    if (!discard_tail(vm->stack, want, vm->stack_words)) {
#ifdef __APPLE__
        /* A failed fixed mapping may have removed part of the tail: give
           up all of it, holes included, so that vm_destroy unmaps the rest. */
        uintptr_t from = page_round((uintptr_t)(vm->stack + want)), end = (uintptr_t)vm + vm->block_bytes;
        if (from < end && munmap((void *)from, end - from) == 0)
            vm->block_bytes = from - (uintptr_t)vm;
        vm->stack_words = vm->stack_max_words = want;
#endif
        return false;
    }
    vm->stack_words = want;
    return true;
}

bool vm_trim_heap(VM *vm)
{
    /* Even the new to-space can hold poison from the previous collection. */
    uint64_t *fresh = NULL;
#ifdef __APPLE__
    if (vm_owns_program(vm))
        release_spare_heap(vm->program);
    /* MADV_DONTNEED leaves pages resident. Collect into a fresh reservation
       so a failed mapping cannot punch a hole in any of the three regions. */
    uint64_t *base = vm->space < vm->other ? vm->space : vm->other;
    size_t reserved, remaining = HEAP_BYTES(vm->reserved_words);
    size_t bytes = vm->reserved_words * sizeof(V);
    if (!vm->stress)
        fresh = reserve_heap(vm->reserved_words, vm->reserved_words, &reserved);
    if (fresh) {
        uint64_t *area = fresh + reserved + STAGGER_WORDS;
        uint64_t *other = area + reserved + STAGGER_WORDS;
        if (!commit_regions(fresh, area, other, vm->space_words)) {
            release_pages(fresh, HEAP_BYTES(reserved));
            fresh = NULL;
        } else if (page_round(bytes) == bytes && munmap(vm->other, bytes) == 0) {
            /* The unused copying space lies at one end of the old mapping.
               Release it before faulting in pages for the survivors; if
               that fails, it goes with the rest. */
            if (base == vm->other)
                base += vm->reserved_words;
            remaining -= bytes;
        }
    }
#endif
    collect(vm, 0, fresh);
    free_spares(vm);
    bool ok = trim_stack(vm);
    if (vm->stress)
        return ok;
#ifdef __APPLE__
    if (!fresh || munmap(base, remaining) != 0)
        return false;
    return ok;
#else
    size_t live = (size_t)(vm->live_end - vm->space);
    size_t words = vm->space_words;
    size_t keep = 0;
#ifdef _WIN32
    /* Lower all three limits before decommitting, so partial failure
       is safe. Keep at least the initial 1 MiB when available. */
    words = vm->committed_words;
    keep = live;
    if (keep < (1 << 17))
        keep = 1 << 17;
    keep = page_round(keep * sizeof(V)) / sizeof(V);
    if (keep >= words)
        return ok;
    vm->committed_words = keep;
    area_limit(vm, (size_t)(vm->hlimit - vm->area) + vm->deferred_words);
    live = keep;
#endif
    ok &= discard_tail(vm->other, keep, words);
    ok &= discard_tail(vm->area, keep, words);
    ok &= discard_tail(vm->space, live, words);
    return ok;
#endif
}

#ifdef _WIN32
/* A short writable prefix is not a collection threshold. If extending
   it fails, collect normally and try to satisfy the request with less. */
bool vm_make_room(VM *vm, size_t words)
{
    if (!vm->stress && extend_area(vm, words))
        return true;
    return vm_collect(vm, words);
}
#endif

uint64_t *vm_alloc(VM *vm, size_t words)
{
    if ((size_t)(vm->hlimit - vm->hp) < words ||
        (vm->stress && (size_t)(vm->hlimit - vm->hp) > vm->stress)) {
        if (!vm_make_room(vm, words))
            return NULL;
    }
    uint64_t *p = vm->hp;
    vm->hp += words;
    return p;
}

/* Whether this would take what the heap holds past SHEN_JIT_MAX_HEAP, less its reserve. What
   it holds and not what it has room for: semispaces never shrink, so one grown to the limit
   would refuse every large object from then on, with nothing live. */
static bool past_limit(VM *vm, size_t words)
{
    size_t held = (size_t)(vm->live_end - vm->space) + (size_t)(vm->hp - vm->area_from) + vm->large_words;
    return held + words > vm->max_words / 10 * 9;
}

/* With room in the list, kept in address order. */
static void large_insert(VM *vm, uint64_t *p, size_t words)
{
    size_t i = vm->nlarge++;
    for (; i > 0 && vm->large[i - 1].object > p; i--)
        vm->large[i] = vm->large[i - 1];
    vm->large[i] = (Large){.object = p, .words = words};
    vm->large_words += words;
}

/* Check the whole request against the limit and reserve n large block
   entries. For messages, words includes the portion to be copied. */
static bool large_room(VM *vm, size_t words, size_t n)
{
    if (vm->large_since + words > vm->space_words || vm->stress)
        vm_collect(vm, 0);
    if (vm->max_words && past_limit(vm, words)) {
        free_spares(vm);
        if (past_limit(vm, words)) {
            vm_collect(vm, 0);
            free_spares(vm);
            if (past_limit(vm, words)) {
                /* Needing no small words, that collection kept the reserve closed. */
                open_reserve(vm, (size_t)(vm->live_end - vm->space) + vm->large_words);
                return false;
            }
        }
    }
    Large *more = grow_to(vm->large, &vm->large_cap, vm->nlarge + n, sizeof *more, 16);
    if (!more)
        return false;
    vm->large = more;
    return true;
}

/* A large object: a spare block of the same size if there is one, or a new
   one. Large allocations count toward the next collection, which frees the
   dead ones, and toward SHEN_JIT_MAX_HEAP. */
static uint64_t *alloc_large(VM *vm, size_t words)
{
    if (!large_room(vm, words, 1))
        return NULL;
    vm->large_since += words;
    for (size_t i = 0; i < vm->nlarge; i++)
        if (vm->large[i].spare && vm->large[i].words == words) {
            vm->large[i].spare = false;
            return vm->large[i].object;
        }
    uint64_t *p = malloc(words * sizeof(uint64_t));
    if (!p)
        return NULL;
    large_insert(vm, p, words);
    return p;
}

/* Reserve the whole incoming message against the limit, then allocate
   its copied part. Collections here can only shorten the large block list.
   From here through adoption and copying the caller cannot collect. */
uint64_t *vm_alloc_fragment(VM *vm, size_t total, size_t large, size_t blocks)
{
    if (blocks && !large_room(vm, total, blocks))
        return NULL;
    return vm_alloc(vm, total - large);
}

static void charge_large(VM *vm, size_t words)
{
#ifdef _WIN32
    size_t deferred = words < vm->deferred_words ? words : vm->deferred_words;
    vm->deferred_words -= deferred;
    words -= deferred;
#endif
    size_t room = (size_t)(vm->hlimit - vm->hp);
    vm->hlimit -= words < room ? words : room;
}

/* A block malloc'd elsewhere, holding one object, becomes a large object of this heap: a message's,
   which its fragment kept alone (isolate.c), taken rather than copied. */
void vm_adopt_large(VM *vm, uint64_t *p, size_t words)
{
    vm->large_since += words;
    large_insert(vm, p, words);
    if (vm->max_words)
        charge_large(vm, words);
}

uint64_t *vm_alloc_object(VM *vm, size_t words)
{
    if (words < LARGE_WORDS)
        return vm_alloc(vm, words);
    uint64_t *p = alloc_large(vm, words);
    /* At SHEN_JIT_MAX_HEAP, the area's room is what the limit left at the last collection, and
       a large object takes its words from it: the limit is on small and large objects together. */
    if (p && vm->max_words)
        charge_large(vm, words);
    return p;
}

/* The live heap by object type, for SHEN_JIT_STATS: count[0] and words[0] are
   pairs, count[T] and words[T] objects of type T, after a collection. */
void vm_census(VM *vm, size_t count[T_LIMIT], size_t words[T_LIMIT])
{
    vm_collect(vm, 0);
    for (size_t i = 0; i < vm->nlarge; i++)
        if (!vm->large[i].spare) {
            count[hdr_type(vm->large[i].object[0])]++;
            words[hdr_type(vm->large[i].object[0])] += vm->large[i].words;
        }
    for (uint64_t *s = vm->space; s < vm->live_end;) {
        unsigned t = is_header(*s) ? hdr_type(*s) : 0;
        size_t n = t ? obj_words(*s) : 2;
        count[t]++;
        words[t] += n;
        s += n;
    }
}

/* Makes the first need_words slots usable by frames: grows the stack if it
   must, and raises the dirty mark, with a margin so that deepening recursion
   reaches the growth stub only now and then. Slots above the mark hold
   fixnum 0 or V_CLEARED, so raising it needs no clearing. */
bool vm_stack_reserve(VM *vm, size_t need_words)
{
    if (need_words > vm->stack_words && !vm_stack_grow(vm, need_words))
        return false;
    size_t mark = need_words + STACK_MARGIN;
    if (mark > vm->stack_words)
        mark = vm->stack_words;
    if (vm->stack + mark > vm->stack_limit)
        vm_set_limit(vm, vm->stack + mark);
    return true;
}

/* Sets the dirty mark, and the limit compiled code checks, which stays NULL
   while an interrupt is pending. The signal handler sets interrupted before
   clearing check_limit, so testing it after the store loses no interrupt. */
void vm_set_limit(VM *vm, V *mark)
{
    vm->stack_limit = mark;
    vm->check_limit = mark;
    if (vm->interrupted)
        vm->check_limit = NULL;
}
