/* Runtime tests: collector, stack invariants, symbols and the image
   round trip over every object family; and the file stream sweep. */
#include "../runtime/delta.h"
#include "../runtime/reader.h"
#include "../runtime/ops.h"

#include <stdarg.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <io.h>
#endif

static int failures;
#define CHECK(cond)                                                              \
    do {                                                                         \
        if (!(cond)) {                                                           \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                          \
        }                                                                        \
    } while (0)

/* A canonical rendering of a value graph, used to compare it before and after
   collections and images. Shared and cyclic structure is rendered by depth. */
typedef struct {
    char *text;
    size_t len, cap;
} Buf;

static void put(Buf *b, const char *fmt, ...)
{
    va_list ap;
    va_start(ap, fmt);
    char tmp[512];
    int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    if (b->len + (size_t)n + 1 > b->cap) {
        b->cap = 2 * (b->len + (size_t)n + 1);
        b->text = realloc(b->text, b->cap);
    }
    memcpy(b->text + b->len, tmp, (size_t)n + 1);
    b->len += (size_t)n;
}

static void describe(Buf *b, V v, int depth)
{
    if (depth > 12) {
        put(b, "...");
        return;
    }
    if (is_fix(v)) {
        put(b, "%lld", (long long)fixval(v));
        return;
    }
    if (v == V_NIL) { put(b, "[]"); return; }
    if (v == V_TRUE) { put(b, "true"); return; }
    if (v == V_FALSE) { put(b, "false"); return; }
    if (v == V_CLEARED) { put(b, "<cleared>"); return; }
    if (is_pair(v)) {
        put(b, "(");
        describe(b, ptr(v)[0], depth + 1);
        put(b, " . ");
        describe(b, ptr(v)[1], depth + 1);
        put(b, ")");
        return;
    }
    uint64_t *o = ptr(v);
    switch (hdr_type(o[0])) {
    case T_STRING: put(b, "\"%.*s\"", (int)string_length(v), string_bytes(v)); break;
    case T_BYTES:
        put(b, "#bytes[");
        for (size_t i = 0; i < string_length(v); i++)
            put(b, "%02x", (unsigned char)string_bytes(v)[i]);
        put(b, "]");
        break;
    case T_SYMBOL:
        put(b, "%.*s/%llx/%llu", (int)string_length(o[SYM_NAME]), string_bytes(o[SYM_NAME]),
            (unsigned long long)o[SYM_HASH], (unsigned long long)o[SYM_CELL]);
        break;
    case T_FLOAT: put(b, "%.17g", float_value(v)); break;
    case T_VECTOR:
        put(b, "#(");
        for (size_t i = 0; i < hdr_size(o[0]); i++) {
            describe(b, o[1 + i], depth + 1);
            put(b, " ");
        }
        put(b, ")");
        break;
    case T_CLOSURE:
        put(b, "<closure ");
        describe(b, o[CLO_CODE], depth + 1);
        for (size_t i = 0; i < hdr_size(o[0]); i++) {
            put(b, " ");
            describe(b, o[CLO_CAPS + i], depth + 1);
        }
        put(b, ">");
        break;
    case T_FOREIGN:
        put(b, "<foreign %llu ", (unsigned long long)hdr_size(o[0]));
        describe(b, o[FOREIGN_DESC], depth + 1);
        put(b, ">");
        break;
    case T_POINTER:
        put(b, "<pointer ");
        describe(b, o[POINTER_KIND], depth + 1);
        put(b, ">");
        break;
    case T_CODE:
        put(b, "<code %llu %llu %llu %llu %llu ", (unsigned long long)o[CODE_ARITY],
            (unsigned long long)o[CODE_FRAME], (unsigned long long)o[CODE_CBASE],
            (unsigned long long)o[CODE_NCONST], (unsigned long long)o[CODE_NCODE]);
        describe(b, o[CODE_NAME], depth + 1);
        put(b, " ");
        describe(b, o[CODE_BYTECODE], depth + 1);
        put(b, ">");
        break;
    case T_EXCEPTION:
        put(b, "<exception ");
        describe(b, o[EXC_MESSAGE], depth + 1);
        put(b, ">");
        break;
    case T_STREAM: put(b, "<stream %llu>", (unsigned long long)(o[STREAM_FLAGS] & STREAM_KIND_MASK)); break;
    default: put(b, "<bad object>"); break;
    }
}

static char *render(V v)
{
    Buf b = {0};
    describe(&b, v, 0);
    return b.text;
}

/* Guest stack slots serve as rooted temporaries, as they do for emitted code. */
static V *slots(VM *vm, size_t n)
{
    vm_stack_reserve(vm, n); /* frames write only below the dirty mark */
    vm->top = vm->stack + n;
    return vm->stack;
}

/* A copied spine can end at a pair already reached from another root,
   a back edge, or an object other than a pair. */
static void test_list_tails(void)
{
    VM *vm = vm_create(4096, 1024);
    V *s = slots(vm, 5);
    s[1] = make_pair(vm, fix(2), V_NIL);
    s[0] = make_pair(vm, fix(1), s[1]);
    ptr(s[1])[1] = s[0];
    s[2] = make_pair(vm, fix(3), s[1]);
    s[4] = make_string(vm, "tail", 4);
    s[3] = make_pair(vm, fix(4), s[4]);
    s[3] = make_pair(vm, fix(5), s[3]);
    for (int i = 0; i < 3; i++) {
        CHECK(vm_collect(vm, 0));
        CHECK(ptr(s[0])[1] == s[1]);
        CHECK(ptr(s[1])[1] == s[0]);
        CHECK(ptr(s[2])[1] == s[1]);
        CHECK(ptr(ptr(s[3])[1])[1] == s[4]);
    }
    vm_destroy(vm);
}

#ifdef _WIN32
static void test_heap_prefix(void)
{
    const size_t words = 1 << 22;
    VM *vm = vm_create(words, 64);
    vm->max_words = words;
    size_t first = vm->committed_words;
    CHECK(first && first < words);
    CHECK(vm->space_words == words && vm->hlimit == vm->area + first);
    V *s = slots(vm, 2);
    s[0] = make_bytes(vm, NULL, (LARGE_WORDS - 1) * sizeof(V));
    s[1] = V_NIL;
    for (size_t i = 0; i <= first / 2; i++)
        s[1] = make_pair(vm, fix(i), s[1]);
    CHECK(vm->collections == 0 && vm->committed_words > first && vm->committed_words < words);
    CHECK((size_t)(vm->hlimit - vm->area) + vm->deferred_words == words - LARGE_WORDS);
    CHECK(vm_collect(vm, 0));
    CHECK(ptr(s[1])[0] == fix(first / 2));
    CHECK((size_t)(vm->live_end - vm->space) + (size_t)(vm->hlimit - vm->area) <= vm->committed_words);
    CHECK((size_t)(vm->hlimit - vm->area) + vm->deferred_words == words / 10 * 9 - first - 2 - LARGE_WORDS);
    vm_destroy(vm);

    /* Growing the logical heap leaves the next allocation to extend it. */
    vm = vm_create(first, 64);
    s = slots(vm, 1);
    s[0] = V_NIL;
    for (size_t i = 0; i < first / 2; i++)
        s[0] = make_pair(vm, fix(i), s[0]);
    CHECK(vm_collect(vm, 0));
    CHECK(vm->space_words > first && vm->committed_words == first);
    CHECK(vm->hlimit == vm->area && vm->deferred_words == vm->space_words - first);
    s[0] = make_pair(vm, fix(42), s[0]);
    CHECK(vm->collections == 1 && vm->committed_words == 2 * first);
    CHECK(vm_collect(vm, 0));
    CHECK(ptr(ptr(s[0])[1])[0] == fix(first / 2 - 1));
    vm_destroy(vm);

    /* Both copying a large block into an image and reading that image
       back can require more pages than the initial prefix. */
    static char stub;
    vm = vm_create(words, 64);
    vm->program->compile_stub = vm->program->foreign_stub = &stub;
    size_t k;
    V bytes = make_bytes(vm, NULL, first * sizeof(V));
    ptr(bytes)[first] = 42;
    CHECK(ra_push(&vm->program->consts, bytes, &k));
    CHECK(image_dump(vm, "test-prefix.img"));
    vm_destroy(vm);
    VM *loaded = image_load("test-prefix.img", words, 64, &stub, &stub);
    CHECK(loaded != NULL);
    if (loaded) {
        CHECK(loaded->committed_words > first);
        CHECK(vm_collect(loaded, 0));
        CHECK(ptr(*ra_at(&loaded->program->consts, k))[first] == 42);
        vm_destroy(loaded);
    }
    remove("test-prefix.img");
}
#endif

#ifdef __APPLE__
static void test_isolate_reservation(void)
{
    VM *owner = vm_create(4096, 64);
    Program *p = owner->program;
    VM *first = vm_create_context(p, ISOLATE_HEAP_WORDS, 64);
    VM *second = vm_create_context(p, ISOLATE_HEAP_WORDS, 64);
    memset(first->area, 0xff, ISOLATE_HEAP_WORDS * sizeof(V));
    uint64_t *base = first->space;
    vm_destroy(first);
    vm_destroy(second);
    CHECK(p->spare_heap == base);
    VM *next = vm_create_context(p, ISOLATE_HEAP_WORDS, 64);
    CHECK(next->space == base && !p->spare_heap);
    for (size_t i = 0; i < ISOLATE_HEAP_WORDS; i++)
        CHECK(next->area[i] == 0);
    CHECK(vm_collect(next, 0));
    vm_destroy(next);
    CHECK(!p->spare_heap);
    vm_destroy(vm_create_context(p, ISOLATE_HEAP_WORDS, 64));
    CHECK(p->spare_heap && vm_trim_heap(owner) && !p->spare_heap);
    vm_destroy(owner);
}
#endif

/* Both copying spaces change roles between trims. Keep a partial page
   live, drop a large spare, then refill the area past the old prefix. */
static void test_trim_heap(void)
{
    const size_t words = 1 << 22, count = (1 << 17) + 1;
    VM *vm = vm_create(words, 64);
    vm->max_words = words;
    V *s = slots(vm, 2);
    s[0] = make_bytes(vm, NULL, LARGE_WORDS * sizeof(V));
    ptr(s[0])[LARGE_WORDS] = 42;
    size_t large = vm->large_words;
    for (int round = 0; round < 3; round++) {
        s[1] = V_NIL;
        for (size_t i = 0; i < count; i++)
            s[1] = make_pair(vm, fix(i), s[1]);
        CHECK(make_bytes(vm, NULL, LARGE_WORDS * sizeof(V)) != V_CLEARED);
        CHECK(vm->large_words == 2 * large);
        if (round == 1)
            CHECK(vm_collect(vm, 0)); /* trim with the other copying space active */
        CHECK(vm_trim_heap(vm));
        CHECK(vm->space_words == words && vm->large_words == large);
        CHECK(ptr(s[0])[LARGE_WORDS] == 42);
        for (size_t i = count; i; i--) {
            CHECK(is_pair(s[1]) && ptr(s[1])[0] == fix(i - 1));
            s[1] = ptr(s[1])[1];
        }
        CHECK(s[1] == V_NIL);
        CHECK(vm_trim_heap(vm));
#ifdef _WIN32
        CHECK(vm->committed_words == (1 << 17));
        CHECK((size_t)(vm->hlimit - vm->area) + vm->deferred_words == words / 10 * 9 - large);
#endif
    }
    vm_destroy(vm);
}

/* A permanent run can end at a root, a live code object or a free tail.
   Reusing that tail must leave the earlier slots at stable addresses. */
static void test_constant_tail(void)
{
    VM *vm = vm_create(1024, 64);
    V *s = slots(vm, 1);
    CHECK(vm_consts_alloc(vm, 19) == 0);
    V code = make_code(vm, V_NIL, V_NIL, 0, 2, 0, 16, 0, V_NIL);
    vm_track_code(vm->program, ptr(code), PROGRAM);
    CHECK(vm->program->owned[15] == PROGRAM);
    V *root = ra_at(&vm->program->consts, 16);
    *root = make_pair(vm, fix(42), V_NIL);
    s[0] = make_code(vm, V_NIL, V_NIL, 0, 2, 17, 1, 0, V_NIL);
    vm_track_code(vm->program, ptr(s[0]), OWNED);
    CHECK(vm->program->owned[17] == OWNED);
    code = make_code(vm, V_NIL, V_NIL, 0, 2, 18, 1, 0, V_NIL);
    vm_track_code(vm->program, ptr(code), OWNED);
    CHECK(vm->program->owned[18] == OWNED);
    CHECK(vm_collect(vm, 0));
    CHECK(vm->program->consts.count == 18);
    CHECK(vm_consts_alloc(vm, 2) == 18);
    vm_consts_release(vm, 18, 2);
    s[0] = V_NIL;
    CHECK(vm_collect(vm, 0));
    CHECK(vm->program->consts.count == 17 && !vm->program->nfree_consts);
    CHECK(ra_at(&vm->program->consts, 16) == root && ptr(*root)[0] == fix(42));
    /* Sealed calls append directly, including into a previously free tail. */
    size_t slot;
    CHECK(ra_push(&vm->program->consts, make_pair(vm, fix(7), V_NIL), &slot) && slot == 17);
    CHECK(vm_collect(vm, 0));
    CHECK(vm->program->consts.count == 18 && ptr(*ra_at(&vm->program->consts, slot))[0] == fix(7));
    vm_destroy(vm);
}

/* Native code can keep addresses across growth. A failed extension
   must leave those addresses, the contents and the next index intact. */
static void test_root_growth(void)
{
    VM *vm = vm_create(1024, 64);
    RootArray *a = &vm->program->consts;
    size_t slot;
    CHECK(ra_push(a, fix(7), &slot) && slot == 0);
    V *first = ra_at(a, slot);
    size_t before = a->committed;
    CHECK(ra_extend(a, before));
    CHECK(a->committed > before && a->count == before + 1);
    CHECK(ra_at(a, 0) == first && *first == fix(7));
    CHECK(*ra_at(a, before - 1) == V_CLEARED && *ra_at(a, before) == V_CLEARED);
    CHECK(!ra_extend(a, SIZE_MAX));
    CHECK(!ra_extend(a, a->limit - a->count + 1));
    CHECK(ra_push(a, fix(8), &slot) && slot == before + 1);
    CHECK(*first == fix(7) && *ra_at(a, slot) == fix(8));
    vm_destroy(vm);
}

/* Holes on either side of dead code form one run. Cleared slots still
   being filled by the loader must survive a GC, including after reuse. */
static void test_constant_holes(void)
{
    VM *vm = vm_create(1024, 64);
    Program *p = vm->program;
    CHECK(vm_consts_alloc(vm, 7) == 0);
    V code = make_code(vm, V_NIL, V_NIL, 0, 2, 2, 1, 2, V_NIL);
    vm_track_code(p, ptr(code), OWNED);
    *ra_at(&p->consts, 3) = fix(42);
    vm_consts_release(vm, 5, 1);
    vm_consts_release(vm, 1, 1);
    CHECK(vm_collect(vm, 0));
    CHECK(p->consts.count == 7 && p->nfree_consts == 1);
    CHECK(vm_consts_alloc(vm, 4) == 1);
    CHECK(*ra_at(&p->consts, 3) == V_CLEARED);
    CHECK(vm_collect(vm, 0));
    CHECK(vm_consts_alloc(vm, 1) == 5);
    CHECK(vm_consts_alloc(vm, 1) == 7);
    vm_destroy(vm);
}

static void test_long_list(void)
{
    VM *vm = vm_create(4096, 1024);
    V *s = slots(vm, 1);
    s[0] = V_NIL;
    for (int i = 0; i < 100000; i++)
        s[0] = make_pair(vm, fix(i), s[0]);
    long long sum = 0, n = 0;
    for (V l = s[0]; is_pair(l); l = ptr(l)[1], n++)
        sum += fixval(ptr(l)[0]);
    CHECK(n == 100000);
    CHECK(sum == 4999950000LL);
    CHECK(vm->collections > 0);
    vm_destroy(vm);
}

/* Each buffer occupies exactly one large block, header included. Aliases
   count once. A pending allocation or a live vector needs ordinary room. */
static void test_large_growth(void)
{
    const size_t block = LARGE_WORDS, len = (block - 1) * sizeof(V);
    VM *vm = vm_create(3 * block, 64);
    V *s = slots(vm, 4);
    s[0] = make_string(vm, NULL, len);
    s[1] = s[2] = make_bytes(vm, NULL, len);
    CHECK(make_bytes(vm, NULL, len) != V_CLEARED); /* becomes a spare */
    CHECK(vm_collect(vm, 0));
    CHECK(vm->large_words == 3 * block);
    CHECK(vm->peak_heap_words == 3 * block && vm->large_at_peak == 3 * block);
    CHECK(vm->space_words == 3 * block); /* no shrinking */
    CHECK(s[1] == s[2]);
    CHECK(vm_collect(vm, block / 8));
    CHECK(vm->space_words == vm_semispace_for(3 * block / 8) + 2 * (6 * block / 8) + 5 * block / 4);
    CHECK(vm_collect(vm, block / 4));
    CHECK(vm->space_words == vm_semispace_for(3 * block / 4) + 2 * (6 * block / 4));
    CHECK(vm_collect(vm, block / 2));
    CHECK(vm->space_words == vm_semispace_for(3 * block / 2) + 2 * block);

    /* The vector holds the only reference to a movable pair. */
    s[3] = make_vector(vm, block - 1, make_pair(vm, fix(42), V_NIL));
    CHECK(vm_collect(vm, 0));
    CHECK(vm->space_words == vm_semispace_for(3 * block + 2));
    CHECK(ptr(ptr(s[3])[block - 1])[0] == fix(42));

    /* The first large vector reaches another during its scan. Only the
       second keeps the pair alive, and the back edge must not queue twice. */
    s[0] = make_vector(vm, block - 1, V_NIL);
    ptr(s[0])[1] = s[3];
    ptr(s[3])[1] = s[0];
    s[3] = V_NIL;
    for (int i = 0; i < 2; i++) {
        V other = ptr(s[0])[1];
        V pair = ptr(other)[block - 1];
        CHECK(vm_collect(vm, 0));
        CHECK(ptr(s[0])[1] == other && ptr(other)[1] == s[0]);
        CHECK(ptr(other)[block - 1] != pair);
        CHECK(ptr(ptr(other)[block - 1])[0] == fix(42));
    }
    vm_destroy(vm);
}

/* A buffer occupying three quarters of the limit must leave room for
   small allocations and the error reserve. It still counts in full. */
static void test_large_limit(void)
{
    const size_t block = LARGE_WORDS;
    VM *vm = vm_create(block, 64);
    vm->max_words = 4 * block;
    V *s = slots(vm, 1);
    s[0] = make_bytes(vm, NULL, (3 * block - 1) * sizeof(V));
    CHECK(s[0] != V_CLEARED);
    CHECK(vm_collect(vm, 2));
    CHECK(make_bytes(vm, NULL, (block - 1) * sizeof(V)) == V_CLEARED);
    CHECK(make_pair(vm, fix(1), V_NIL) != V_CLEARED);
    s[0] = V_NIL;
    CHECK(make_bytes(vm, NULL, (block - 1) * sizeof(V)) != V_CLEARED);
    vm_destroy(vm);
}

/* With one word left below the reserve, a refused large object, or an error
   raised for another reason, still makes its exception, within the limit. */
static void test_error_reserve(void)
{
    const size_t block = LARGE_WORDS;
    for (int i = 0; i < 4; i++) {
        VM *vm = vm_create(block, 64);
        vm->max_words = 10 * block;
        V *s = slots(vm, 1);
        CHECK(vm_collect(vm, 0));
        size_t small = (size_t)(vm->live_end - vm->space);
        size_t fill = vm->max_words / 10 * 9 - small - 1;
        s[0] = make_bytes(vm, NULL, (fill - 1) * sizeof(V));
        CHECK(s[0] != V_CLEARED);
        CHECK(vm_collect(vm, 0) && vm->hlimit - vm->hp == 1);
        vm->stress = i & 1;
        if (i & 2) {
            CHECK(make_bytes(vm, NULL, (block - 1) * sizeof(V)) == V_CLEARED);
            CHECK((size_t)(vm->hlimit - vm->area) <= vm->max_words - small - fill);
        }
        CHECK(sj_raise(vm, "out of memory") == V_CLEARED);
        CHECK(is_ptr(vm->exception) && obj_type(vm->exception) == T_EXCEPTION);
        CHECK(vm->stress == (size_t)(i & 1));
        s[0] = V_NIL;
        CHECK(make_bytes(vm, NULL, (block - 1) * sizeof(V)) != V_CLEARED);
        vm_destroy(vm);
    }
}

/* A fragment whose copied and adopted parts fit separately but not
   together must fail before transferring any block. */
static void test_fragment_room(void)
{
    VM *vm = vm_create(LARGE_WORDS, 64);
    vm->max_words = 2 * LARGE_WORDS;
    CHECK(!vm_alloc_fragment(vm, 2 * LARGE_WORDS, LARGE_WORDS, 1));
    CHECK(vm->nlarge == 0 && vm->hp == vm->area_from);

    V *s = slots(vm, 1);
    vm->stress = 1;
    uint64_t *block = calloc(LARGE_WORDS, sizeof(V));
    block[0] = HEADER(T_BYTES, (LARGE_WORDS - 1) * sizeof(V));
    uint64_t *pair = vm_alloc_fragment(vm, LARGE_WORDS + 2, LARGE_WORDS, 1);
    CHECK(pair && vm->stress == 1);
    vm_adopt_large(vm, block, LARGE_WORDS);
    pair[0] = pair[1] = tagged(block, TAG_OBJECT);
    s[0] = tagged(pair, TAG_PAIR);
    CHECK(vm_collect(vm, 0));
    CHECK(vm->large_words == LARGE_WORDS && ptr(ptr(s[0])[0]) == block);
    vm_destroy(vm);
}

/* Buffers holding half the limit leave the area what the limit leaves
   them, less the reserve, not a tenth of a semispace sized for them. */
static void test_large_room(void)
{
    const size_t block = LARGE_WORDS;
    VM *vm = vm_create(block, 64);
    vm->max_words = 40 * block;
    V *s = slots(vm, 1);
    s[0] = make_bytes(vm, NULL, (20 * block - 1) * sizeof(V));
    CHECK(s[0] != V_CLEARED);
    CHECK(vm_collect(vm, 0));
    size_t live = (size_t)(vm->live_end - vm->space) + vm->large_words;
    size_t room = (size_t)(vm->hlimit - vm->area);
#ifdef _WIN32
    room += vm->deferred_words;
#endif
    size_t space = vm->space_words - (size_t)(vm->live_end - vm->space);
    size_t limit = vm->max_words / 10 * 9 - live;
    CHECK(vm->space_words * 2 > vm->max_words);
    CHECK(room == (space < limit ? space : limit));
    vm_destroy(vm);
}

/* Check the fixture independently of the collector's walk. The vector
   holds a direct example of each type, including a headerless pair. */
static void check_world(V world)
{
    bool seen[T_LIMIT] = {false};
    for (size_t i = 1; i <= hdr_size(ptr(world)[0]); i++) {
        V v = ptr(world)[i];
        if (is_ptr(v)) {
            unsigned type = is_pair(v) ? 0 : obj_type(v);
            CHECK(type < T_LIMIT);
            if (type < T_LIMIT)
                seen[type] = true;
        }
    }
    for (size_t i = 0; i < T_LIMIT; i++)
        CHECK(seen[i]);
    CHECK(ptr(ptr(world)[5])[CODE_INLINE] == ptr(world)[1]);
    CHECK(ptr(ptr(world)[8])[EXC_VALUE] == ptr(world)[1]);
}

/* One value of every family, with sharing and a cycle. */
static V build_world(VM *vm, V *s)
{
    s[0] = make_vector(vm, 13, V_NIL);
    s[1] = make_pair(vm, fix(1), V_NIL);
    s[2] = make_float(vm, 3.25); /* first: argument order is unspecified, and s[1] must be read after
                                   the allocation that may move it (gcc on x86-64 read it before) */
    ptr(s[0])[13] = s[2];
    s[1] = make_pair(vm, s[2], s[1]);
    ptr(s[0])[1] = s[1];
    s[2] = make_string(vm, "hello, world", 12);
    ptr(s[0])[2] = s[2];
    s[3] = make_bytes(vm, "\x01\x02\x03\xff", 4);
    ptr(s[0])[3] = s[3];
    s[4] = intern_cstr(vm, "world-symbol");
    ptr(s[0])[4] = s[4];
    s[5] = make_code(vm, s[4], s[3], 2, 9, 0, 3, 1, s[1]);
    ptr(s[0])[5] = s[5];
    s[6] = make_closure(vm, s[5], 2, &s[1]); /* captures s[1] and s[2] */
    ptr(s[0])[6] = s[6];
    /* Read the vector address only after each allocation that can move it. */
    s[7] = make_foreign(vm, s[2], 1);
    ptr(s[0])[7] = s[7];
    s[7] = make_pointer(vm, 0x1234, s[4]);
    ptr(s[0])[12] = s[7];
    s[7] = make_string(vm, "boom", 4);
    s[7] = make_exception(vm, s[7], s[1]);
    ptr(s[0])[8] = s[7];
    s[7] = make_stream(vm, STREAM_STDOUT | STREAM_OUTPUT | STREAM_OPEN, stdout);
    ptr(s[0])[9] = s[7];
    s[7] = make_stream(vm, STREAM_FILE | STREAM_OPEN, (void *)0x1234);
    ptr(s[0])[10] = s[7];
    ptr(s[0])[11] = s[0]; /* a cycle */
    return s[0];
}

static void test_world_under_stress(void)
{
    VM *vm = vm_create(256, 1024);
    vm->stress = true;
    V *s = slots(vm, 8);
    build_world(vm, s);
    char *before = render(s[0]);
    for (int i = 0; i < 5; i++)
        vm_collect(vm, 0);
    char *after = render(s[0]);
    CHECK(strcmp(before, after) == 0);
    check_world(s[0]);
    CHECK(ptr(s[0])[11] == s[0]); /* the cycle survives as one object */
    CHECK(ptr(ptr(s[0])[6])[CLO_CAPS] == ptr(s[0])[1]); /* sharing survives */
    free(before);
    free(after);
    vm_destroy(vm);
}

/* Under stress a stale pointer fails at once: a new object never lands on the
   overwritten words it points to, and they no longer count as the heap. */
static void test_stale_under_stress(void)
{
    VM *vm = vm_create(1024, 64);
    vm->stress = 1;
    uint64_t *a = vm_alloc(vm, 2);
    a[0] = fix(1);
    a[1] = V_NIL;
    CHECK(vm_in_heap(vm, a));
    uint64_t *b = vm_alloc(vm, 2); /* collects, and nothing reaches a */
    CHECK(b != a);
    CHECK(a[0] == UINT64_C(0xDEADDEADDEADDEAD));
    CHECK(!vm_in_heap(vm, a));
    CHECK(vm_in_heap(vm, b));
    vm_destroy(vm);

    /* The second flip puts the poisoned range beyond the new live end. */
    vm = vm_create(1 << 18, 64);
    V *s = slots(vm, 1);
    s[0] = V_NIL;
    for (int i = 0; i < 100000; i++)
        s[0] = make_pair(vm, fix(i), s[0]);
    CHECK(vm_collect(vm, 0));
    uint64_t *tail = vm->live_end - 1;
    s[0] = V_NIL;
    vm->stress = 1;
    CHECK(vm_collect(vm, 0));
    CHECK(vm_trim_heap(vm));
    CHECK(*tail == UINT64_C(0xDEADDEADDEADDEAD));
    vm_destroy(vm);
}

/* A large caller calls a small callee that collects; the caller then resumes
   with its larger extent and collects again. */
static void test_clear_above_top(void)
{
    VM *vm = vm_create(1024, 64);
    vm->program->max_frame = 10; /* the caller's frame size */
    V *s = slots(vm, 10);
    for (int i = 0; i < 10; i++)
        s[i] = make_pair(vm, fix(i), V_NIL);
    vm->top = vm->stack + 5; /* the callee's extent */
    vm_collect(vm, 0);
    for (int i = 5; i < 64; i++)
        CHECK(vm->stack[i] == V_CLEARED);
    vm->top = vm->stack + 10; /* the caller resumes */
    vm_collect(vm, 0);        /* would abort on a stale pointer */
    for (int i = 0; i < 5; i++)
        CHECK(is_pair(vm->stack[i]) && fixval(ptr(vm->stack[i])[0]) == i);
    vm_destroy(vm);
}

static void test_stack_growth(void)
{
    VM *vm = vm_create(1024, 64);
    V *s = slots(vm, 40);
    /* A frame starts with its return address, after a word that gives no caller's window. */
    static const uint64_t call[2] = {0};
    V expected[40];
    for (int i = 0; i < 40; i++)
        s[i] = expected[i] = i == 30 ? (V)(uintptr_t)(call + 1) : fix(i);
    vm->fp = vm->stack + 30;
    CHECK(vm_stack_grow(vm, 200));
    CHECK(vm->stack_words >= 200);
    CHECK(vm->fp == vm->stack + 30);
    for (int i = 0; i < 40; i++)
        CHECK(vm->stack[i] == expected[i]);
    for (size_t i = 40; i < vm->stack_words; i++)
        CHECK(vm->stack[i] == fix(0));
    CHECK(vm->stack == s);
    CHECK(vm_stack_reserve(vm, 1 << 21));
    vm->stack[(1 << 21) - 1] = fix(42);
    vm->program->max_frame = 70000;
    CHECK(vm_trim_heap(vm));
    CHECK(vm->stack == s && vm->fp == s + 30 && vm->top == s + 40);
    CHECK(vm->stack_words == (1 << 17) && vm->stack_limit == s + 70030);
    CHECK(vm_stack_reserve(vm, 1 << 21));
    CHECK(vm->stack[(1 << 21) - 1] == fix(0));
    CHECK(s[39] == fix(39));
    vm_destroy(vm);

    vm = vm_create(1024, 96);
    vm->stack_max_words = 256;
    CHECK(vm_stack_grow(vm, 250));
    CHECK(vm->stack_words == 256);
    CHECK(!vm_stack_grow(vm, 257));
    vm_destroy(vm);
}

/* Interning a fresh host name collects here. A second host initialisation
   must preserve the home directory and replace the streams. */
static void test_host_globals(void)
{
    VM *vm = vm_create(1024, 64);
    vm->stress = 1;
    CHECK(sj_set_host_global(vm, "*home-directory*", make_string(vm, "home/", 5)));
    CHECK(sj_init_host(vm));
    vm_collect(vm, 0);
    CHECK(sj_init_host(vm));
    CHECK(!sj_set_host_global(vm, "*home-directory*", V_CLEARED));
    V home = global_value(vm, intern_cstr(vm, "*home-directory*"));
    CHECK(is_type(home, T_STRING) && string_length(home) == 5 && !memcmp(string_bytes(home), "home/", 5));
    CHECK(is_type(global_value(vm, intern_cstr(vm, "*stinput*")), T_STREAM));
    CHECK(global_value(vm, intern_cstr(vm, "shen-jit.*isolate*")) == V_FALSE);
    vm_destroy(vm);
}

static void test_symbols(void)
{
    VM *vm = vm_create(1024, 64);
    V *s = slots(vm, 1);
    s[0] = intern_cstr(vm, "abc");
    uint64_t hash = ptr(s[0])[SYM_HASH];
    CHECK(intern_cstr(vm, "abc") == s[0]);
    char name[32];
    for (int i = 0; i < 20000; i++) {
        snprintf(name, sizeof name, "sym-%d", i);
        intern_cstr(vm, name);
    }
    /* The table is weak: a collection keeps a symbol that something else
       reaches, has a value or function, or that code calls by name. */
    V valued = intern_cstr(vm, "valued");
    *global_slot_new(vm, valued) = fix(7);
    symbol_mark_called(intern_cstr(vm, "called"));
    vm_collect(vm, 0);
    CHECK(vm->program->published.count + vm->own.count == 3);
    CHECK(vm->program->space.free_symbol != 0);
    CHECK(intern_cstr(vm, "abc") == s[0]);
    CHECK(ptr(s[0])[SYM_HASH] == hash);
    CHECK(global_value(vm, intern_cstr(vm, "valued")) == fix(7));
    size_t cell = symbol_cell(intern_cstr(vm, "called"));
    vm_collect(vm, 0);
    CHECK(symbol_cell(intern_cstr(vm, "called")) == cell);
    s[0] = intern_cstr(vm, "sym-1");
    CHECK(symbol_cell(s[0]) != symbol_cell(intern_cstr(vm, "sym-2")));
    vm_destroy(vm);
}

/* Symbols and cells lose the same dead suffix. Interior holes survive a dump and reload. */
static void test_symbol_cells_trimmed(void)
{
    VM *vm = vm_create(1 << 20, 1024);
    V *s = slots(vm, 1);
    s[0] = intern_cstr(vm, "kept");
    vm_collect(vm, 0);
    size_t base = vm->program->cells.count;
    char name[32];
    for (int i = 0; i < 5000; i++) {
        snprintf(name, sizeof name, "dies-%d", i);
        intern_cstr(vm, name);
    }
    CHECK(vm->program->cells.count == base + 2 * 5000);
    vm_collect(vm, 0);
    CHECK(vm->program->cells.count == base);
    CHECK(!vm->program->space.free_symbol);
    CHECK(intern_cstr(vm, "kept") == s[0]);
    for (int i = 0; i < 5000; i++) {
        snprintf(name, sizeof name, "dies-%d", i);
        intern_cstr(vm, name);
    }
    V high = intern_cstr(vm, "high");
    size_t cell = symbol_cell(high);
    CHECK(2 * cell >= base + 2 * 5000);
    *global_slot_new(vm, high) = fix(7);
    *cell_arity(vm, cell) = fix(2);
    intern_cstr(vm, "suffix");
    vm_collect(vm, 0);
    CHECK(vm->program->cells.count == 2 * (cell + 1));
    CHECK(cell_symbol(vm, cell) == high);
    CHECK(cell_symbol(vm, 0) == V_NIL);
    CHECK(cell_symbol(vm, cell - 1) == V_NIL);
    *global_slot_new(vm, s[0]) = fix(1);
    vm->top = vm->stack;
    CHECK(image_dump(vm, "test-symbol.img"));
    vm_destroy(vm);

    static char stub;
    vm = image_load("test-symbol.img", 1 << 20, 1024, &stub, &stub);
    remove("test-symbol.img");
    CHECK(vm != NULL);
    if (!vm)
        return;
    for (int i = 0; i < 5000; i++) {
        snprintf(name, sizeof name, "reuse-%d", i);
        V sym = intern_cstr(vm, name);
        size_t n = symbol_cell(sym);
        CHECK(n > 1 && n < cell);
        CHECK(cell_symbol(vm, n) == sym);
        CHECK(*cell_function(vm, n) == V_CLEARED && *cell_arity(vm, n) == V_CLEARED);
        CHECK(global_value(vm, sym) == V_CLEARED);
    }
    CHECK(!vm->program->space.free_symbol);
    CHECK(symbol_cell(intern_cstr(vm, "next")) == cell + 1);
    CHECK(cell_symbol(vm, cell) == intern_cstr(vm, "high"));
    CHECK(global_value(vm, cell_symbol(vm, cell)) == fix(7));
    CHECK(*cell_arity(vm, cell) == fix(2));
    vm_destroy(vm);
}

/* A collection while a symbol is being made leaves its cell its own. The names exist already, as
   an allocation between the two symbols would repair the array, and there are no free cells. */
static void test_symbol_cell_while_collecting(void)
{
    VM *vm = vm_create(1 << 20, 1024);
    V *s = slots(vm, 2);
    s[0] = make_string(vm, "stress-a", 8);
    s[1] = make_string(vm, "stress-b", 8);
    vm_collect(vm, 0);
    CHECK(!vm->program->space.free_symbol);
    vm->stress = 1;
    V a = intern_string(vm, s[0]);
    *global_slot_new(vm, a) = fix(1);
    V b = intern_string(vm, s[1]);
    *global_slot_new(vm, b) = fix(2);
    CHECK(symbol_cell(a) != symbol_cell(b));
    CHECK(symbol_global(a) != symbol_global(b));
    CHECK(global_value(vm, a) == fix(1));
    vm_destroy(vm);
}

static void test_symbol_publication(void)
{
    VM *vm = vm_create(1024, 64);
    Program *p = vm->program;
    CHECK(!find_global_slot(vm, "discarded") && symbol_find(vm, "discarded", 9) == V_NIL);
    V discarded = intern_cstr(vm, "discarded");
    CHECK(!find_global_slot(vm, "discarded"));
    CHECK(global_slot(vm, discarded) == NULL);
    V reserved = intern_cstr(vm, "reserved");
    V *slot = global_slot_new(vm, reserved);
    CHECK(slot && *slot == V_CLEARED);
    CHECK(find_global_slot(vm, "reserved") == slot);
    V kept = intern_cstr(vm, "kept");
    *global_slot_new(vm, kept) = fix(42);
    CHECK(program_publish(vm, kept));
    V *after = p->space.objects_next;
    CHECK(program_publish(vm, kept) && p->space.objects_next == after && p->published.count == 1);
    vm_collect(vm, 0);
    CHECK(symbol_find(vm, "discarded", 9) == V_NIL);
    CHECK(symbol_find(vm, "reserved", 8) == reserved && global_slot(vm, reserved) == slot);
    CHECK(*find_global_slot(vm, "kept") == fix(42));
    V next = intern_cstr(vm, "next");
    *global_slot_new(vm, next) = fix(17);
    CHECK(global_slot(vm, next) != slot && *slot == V_CLEARED);

    /* No room for the next name. The builder can still collect and retry. */
    V *end = p->space.end;
    p->space.end = after;
    CHECK(!program_publish_all(vm) && !p->published.shared);
    CHECK(!symbol_published(next) && !published_find(vm, "next", 4));
    CHECK(!in_program(vm, ptr(ptr(next)[SYM_NAME])));
    p->space.end = end;
    vm_collect(vm, 0);
    CHECK(program_publish_all(vm) && p->published.shared && !vm->own.current);
    CHECK(published_find(vm, "next", 4) == next && in_program(vm, ptr(ptr(next)[SYM_NAME])));
    CHECK(global_value(vm, next) == fix(17) && global_value(vm, kept) == fix(42));

    /* A reader paused after loading the table can still finish after two resizes.
       The first published symbol, kept, occupies its initial bucket. */
    SymbolSlots *old = p->published.current;
    CHECK(symbol_table_reserve(&p->published, old->cap));
    CHECK(symbol_table_reserve(&p->published, p->published.current->cap));
    CHECK(old->slots[hash_bytes("kept", 4) & (old->cap - 1)] == kept);
    CHECK(published_find(vm, "kept", 4) == kept && published_find(vm, "missing", 7) == 0);
    vm_destroy(vm);
}

static bool same_file(const char *a, const char *b)
{
    FILE *fa = fopen(a, "rb"), *fb = fopen(b, "rb");
    bool same = fa && fb;
    while (same) {
        int ca = fgetc(fa), cb = fgetc(fb);
        if (ca != cb)
            same = false;
        if (ca == EOF || cb == EOF)
            break;
    }
    if (fa)
        fclose(fa);
    if (fb)
        fclose(fb);
    return same;
}

static void test_runner_delta(void)
{
    /* Copy from byte 4, go back to byte 1, then finish with a literal. */
    const unsigned char base[] = "abcdefghijklmnop";
    const unsigned char delta[] = {0, 4, 8, 1, '!', 3, 15, 1, '?', 0};
    unsigned char out[9];
    DeltaFooter h = {sizeof base - 1, sizeof delta, sizeof out,
                     delta_checksum((const unsigned char *)"efgh!bcd?", 9), {0}};
    CHECK(apply_delta(&h, base, delta, out));
    CHECK(!memcmp(out, "efgh!bcd?", sizeof out));
    for (unsigned n = 0; n < sizeof delta; n++) {
        h.delta = n;
        CHECK(!apply_delta(&h, base, delta, out));
    }
    h.delta = sizeof delta;
    h.checksum++;
    CHECK(!apply_delta(&h, base, delta, out));
    h.checksum--;
    const unsigned char bad[][sizeof delta] = {
        {128, 128, 128, 128, 16}, /* overflowing integer */
        {10},                     /* literal beyond input and output */
        {0, 10, 0},               /* copy beyond output */
        {0, 9, 16},               /* copy beyond source */
        {0, 1, 1},                /* negative source position */
        {0, 0, 1}                 /* trailing data */
    };
    for (size_t i = 0; i < sizeof bad / sizeof bad[0]; i++)
        CHECK(!apply_delta(&h, base, bad[i], out));
}

static void test_image_round_trip(void)
{
    static char stub, compile, foreign;
    VM *vm = vm_create(1024, 64);
    vm->program->compile_stub = vm->program->foreign_stub = &stub;
    V *s = slots(vm, 8);
    build_world(vm, s);
    ptr(ptr(s[0])[12])[POINTER_OWNER] = s[4];
    ptr(ptr(s[0])[12])[POINTER_LENGTH] = 42;
    size_t k;
    CHECK(ra_push(&vm->program->consts, s[0], &k) && k == 0);
    *global_slot_new(vm, s[4]) = s[0];
    *cell_arity(vm, symbol_cell(s[4])) = fix(2); /* a function cell holds only program code */
    /* The free list links of unreferenced symbols must survive packing. */
    intern_cstr(vm, "discard-one");
    intern_cstr(vm, "discard-two");
    symbol_mark_called(intern_cstr(vm, "after-holes"));
    char *before = render(s[0]);
    vm->top = vm->stack; /* nothing on the stack at a dump */
    CHECK(image_dump(vm, "test.img"));
    /* Only the saved copy loses its process-local state. */
    V pointer = ptr(*ra_at(&vm->program->consts, k))[12];
    CHECK(ptr(pointer)[POINTER_ADDRESS] == 0x1234 && ptr(pointer)[POINTER_LENGTH] == 42);
    CHECK(ptr(pointer)[POINTER_OWNER] == ptr(pointer)[POINTER_KIND]);
    vm_destroy(vm);

    VM *loaded = image_load("test.img", 1024, 64, &compile, &foreign);
    CHECK(loaded != NULL);
    if (!loaded)
        return;
    V world = *ra_at(&loaded->program->consts, 0);
    check_world(world);
    char *after = render(world);
    CHECK(strcmp(before, after) == 0);
    V sym = intern_cstr(loaded, "world-symbol");
    CHECK(sym == ptr(world)[4]);
    CHECK(global_value(loaded, sym) == world);
    CHECK(*cell_arity(loaded, symbol_cell(sym)) == fix(2));
    CHECK(ptr(ptr(world)[6])[PROC_ENTRY] == (uint64_t)(uintptr_t)&compile);
    CHECK(ptr(ptr(world)[5])[CODE_NATIVE] == 0);
    CHECK(ptr(ptr(world)[7])[PROC_ENTRY] == (uint64_t)(uintptr_t)&foreign);
    CHECK(ptr(ptr(world)[7])[FOREIGN_ADDRESS] == 0);
    CHECK(hdr_size(ptr(ptr(world)[7])[0]) == 1);
    CHECK(ptr(ptr(world)[12])[POINTER_ADDRESS] == 0); /* it loads dead */
    CHECK(ptr(ptr(world)[12])[POINTER_LENGTH] == 0);
    CHECK(ptr(ptr(world)[12])[POINTER_OWNER] == V_NIL);
    CHECK(ptr(ptr(world)[12])[POINTER_KIND] == sym);
    CHECK(ptr(ptr(world)[9])[STREAM_HANDLE] == (uint64_t)(uintptr_t)stdout);
    CHECK(ptr(ptr(world)[9])[STREAM_FLAGS] & STREAM_OPEN);
    CHECK(ptr(ptr(world)[10])[STREAM_HANDLE] == 0);
    CHECK(!(ptr(ptr(world)[10])[STREAM_FLAGS] & STREAM_OPEN));
    CHECK(image_dump(loaded, "test2.img"));
    CHECK(same_file("test.img", "test2.img"));
    Space *space = &loaded->program->space;
    uint64_t *top = space->symbols_next;
    CHECK(space->free_symbol != 0);
    V a = intern_cstr(loaded, "reuse-one");
    V b = intern_cstr(loaded, "reuse-two");
    CHECK(a != b && space->symbols_next == top);
    free(before);
    free(after);
    vm_destroy(loaded);
}

/* A saved range can cross a page boundary and include short gaps. */
static void test_image_ranges(void)
{
    static char stub;
    enum { BOUNDARY = 65536 / sizeof(V), CONSTS = BOUNDARY + 4 };
    V cells[] = {V_CLEARED, V_CLEARED}, globals[] = {V_CLEARED, V_CLEARED, fix(42)};
    V *constants = malloc(CONSTS * sizeof *constants);
    CHECK(constants != NULL);
    if (!constants)
        return;
    for (size_t i = 0; i < CONSTS; i++)
        constants[i] = V_CLEARED;
    CHECK(image_symbol_bytes(0, 0) == 20);
    CHECK(image_symbol_bytes(1u << 27, 0) == 20);
    CHECK(image_symbol_bytes(0, (1u << 27) + 1) == 24);
    CHECK(image_root_bytes(fix((1 << 28) - 1)) == 4);
    CHECK(image_root_bytes(fix(1 << 28)) == 12);
    CHECK(image_root_bytes(IMAGE_IN_OBJECTS | TAG_OBJECT) == 4);
    CHECK(image_root_bytes(IMAGE_IN_SYMBOLS | (1u << 30) | TAG_SYMBOL) == 12);
    constants[5] = fix(5);
    constants[6] = fix((1 << 28) - 1);
    constants[7] = fix(1 << 28);
    constants[8] = fix(FIX_MAX);
    constants[9] = fix(FIX_MIN);
    for (size_t i = 12; i < 400; i++)
        constants[i] = fix(-(int64_t)i); /* crosses the writer's buffer */
    constants[BOUNDARY - 1] = fix(7);
    constants[BOUNDARY] = fix(-1);
    constants[BOUNDARY + 1] = V_NIL;
    ImageContents contents = {.parts = {[IMAGE_CELLS] = cells, [IMAGE_CONSTS] = constants, [IMAGE_GLOBALS] = globals},
                              .words = {[IMAGE_CELLS] = 2, [IMAGE_CONSTS] = CONSTS, [IMAGE_GLOBALS] = 3}};
    remove("test-ranges.img");
    CHECK(image_append_contents("test-ranges.img", &contents, true));
    CHECK(image_is_program("test-ranges.img") && !image_is_program("test.img"));
    VM *loaded = image_load("test-ranges.img", 1024, 64, &stub, &stub);
    CHECK(loaded != NULL);
    if (loaded) {
        CHECK(loaded->program->cells.count == 2 && loaded->program->consts.count == CONSTS);
        for (size_t i = 0; i < CONSTS; i++)
            CHECK(*ra_at(&loaded->program->consts, i) == constants[i]);
        for (size_t i = 0; i < 3; i++)
            CHECK(loaded->globals[i] == globals[i]);
    }
    vm_destroy(loaded);
    free(constants);

    /* Replace the final range (one global, then the terminator) without
       changing the length. No read can borrow words from the trailer. */
    static const uint32_t bad[][5] = {
        {2, 1, 0x3fffffff, 0, 0}, /* escape consumes the terminator */
        {2, 1, 0x40000001, 0, 0}, /* reference into the empty heap */
        {2, 1, 0, 0, 1},          /* range without a value */
        {2, 2, 0, 0, 0},          /* beyond the global array */
    };
    for (size_t i = 0; i < sizeof bad / sizeof *bad; i++) {
        FILE *image = fopen("test-ranges.img", "r+b");
        CHECK(image != NULL);
        if (!image)
            return;
        CHECK(fseek(image, 0, SEEK_END) == 0 && ftell(image) < (long)(BOUNDARY * sizeof(V) / 2));
        CHECK(fseek(image, -16 - (long)sizeof bad[i], SEEK_END) == 0);
        CHECK(fwrite(bad[i], sizeof bad[i], 1, image) == 1);
        CHECK(fclose(image) == 0);
        CHECK(image_load("test-ranges.img", 1024, 64, &stub, &stub) == NULL);
    }
    remove("test-ranges.img");
}

static const char sample_stage0[] =
    "[defun add1 [code add1 1 5 [1] [[const 3 0] [prim 4 + 2 3] [return 4]] []]]\n"
    "[defun twice [code twice 1 6 [] [[move 5 2] [call-sealed 5 3 add1 1]\n"
    "                                 [tail-call 3 add1 1]] []]]\n"
    "[defun mk [code mk 1 4 [] [[closure 3 0 2] [return 3]]\n"
    "  [[code lambda 1 4 [] [[capture 3 0] [prim 3 + 3 2] [return 3]] []]]]]\n"
    "[defun k [code k 0 3 [\"\\\"hi\" 1.5 sym true [] -7] [[const 2 0] [return 2]] []]]\n";

/* These properties let the loader, JIT and closed builder read the same rows. */
static void test_op_info(void)
{
    for (unsigned op = 0; op < OP_COUNT; op++) {
        const OpInfo *info = &op_info[op];
        const char *roles = info->roles;
        CHECK(info->fixed < sizeof info->roles);
        CHECK(roles[sizeof info->roles - 1] == 0);
        if (info->fixed >= sizeof info->roles || roles[sizeof info->roles - 1])
            continue;
        CHECK(strlen(roles) == info->fixed);
        CHECK(strspn(roles, "dsoakcipnfFuLlhbrwWvV") == strlen(roles));
        CHECK(!strchr(roles, 'd') || strrchr(roles, 'd') == roles);
        const char *target = strpbrk(roles, "lb");
        CHECK(!!target == !!(info->flow & FLOW_JUMP));
        if (target)
            CHECK(target == roles + info->fixed - 1);
        bool stops = op == OP_JUMP || op == OP_AGAIN || op == OP_RETURN ||
                     op == OP_TAIL_CALL || op == OP_TAIL_CALL_SEALED || op == OP_TAIL_CALL_VALUE;
        CHECK(!!(info->flow & FLOW_NEXT) == !stops);
    }
    /* A missing designator leaves a hole. Primitive roots must fit in args. */
    for (unsigned i = 0; i < P_COUNT; i++) {
        CHECK(primitive_table[i].name && *primitive_table[i].name);
        CHECK(primitive_table[i].arity <= sizeof ((VM *)0)->args / sizeof(V));
    }
    /* Absolute references are renumbered when closing a program. */
    CHECK(!strcmp(op_info[OP_INLINE].roles, "fu"));
    CHECK(!strcmp(op_info[OP_CALL].roles, "dafn"));
    CHECK(!strcmp(op_info[OP_CALL_SEALED].roles, "daFn"));
    CHECK(!strcmp(op_info[OP_TAIL_CALL].roles, "afn"));
    CHECK(!strcmp(op_info[OP_TAIL_CALL_SEALED].roles, "aFn"));
    CHECK(!strcmp(op_info[OP_FLOAT_CALL1].roles, "rfr"));
    CHECK(!strcmp(op_info[OP_FLOAT_CALL2].roles, "rfrr"));
    CHECK(!strcmp(op_info[OP_FLOAT_CALL3].roles, "rfrrr"));
}

/* Refusing a graph or running out of permanent space after planning must leave
   even the nested code's slots in the heap, including across an image. */
static void test_promotion(void)
{
    static char stub;
    VM *vm = vm_create(1024, 64);
    vm->program->compile_stub = vm->program->foreign_stub = &stub;
    const char text[] = "[code outer 0 3 [0 1] [[closure 2 0] [return 2]] "
                        "[[code inner 0 2 [\"keep\"] [[return [const 0]]] []]]]";
    Reader r = {vm, text, text + strlen(text), NULL, false};
    V *s = slots(vm, 3);
    s[0] = s[1] = s[2] = V_NIL;
    size_t gap = vm_consts_alloc(vm, 2);
    CHECK(gap != SIZE_MAX);
    s[0] = sj_install(vm, reader_read(&r));
    CHECK(is_proc(s[0]));
    vm_consts_release(vm, gap, 2);
    s[1] = V_NIL;
    for (int i = 0; i < 2000; i++)
        s[1] = make_pair(vm, fix(i), s[1]);
    s[2] = make_vector(vm, 1, V_NIL);
    Program *p = vm->program;
    V code = ptr(s[0])[CLO_CODE];
    size_t start = ptr(code)[CODE_CBASE];
    V nested = *ra_at(&p->consts, start + 2);
    size_t inner = ptr(ptr(nested)[CLO_CODE])[CODE_CBASE];
    *ra_at(&p->consts, start) = s[1];
    *ra_at(&p->consts, start + 1) = s[2];
    const char *why = NULL;
    V *before = p->space.objects_next;
    CHECK(program_promote(vm, s[0], 0, &why) == V_CLEARED);
    CHECK(!symbol_published(ptr(code)[CODE_NAME]) && p->space.objects_next == before);
    /* A byte buffer is still invalid as a constant, even if also reached as bytecode. */
    *ra_at(&p->consts, start + 1) = ptr(code)[CODE_BYTECODE];
    CHECK(program_promote(vm, s[0], 0, &why) == V_CLEARED);
    *ra_at(&p->consts, start + 1) = ptr(s[1])[1];
    CHECK(program_publish(vm, ptr(code)[CODE_NAME]));
    CHECK(program_publish(vm, ptr(ptr(nested)[CLO_CODE])[CODE_NAME]));
    before = p->space.objects_next;
    V *end = p->space.end;
    p->space.end = before + 100;
    CHECK(program_promote(vm, s[0], 0, &why) == V_CLEARED && !strcmp(why, "out of memory"));
    p->space.end = end;
    CHECK(p->space.objects_next == before && p->owned[inner] == OWNED);
    CHECK(*ra_at(&p->consts, start) == s[1] && *ra_at(&p->consts, start + 2) == nested);
    *global_slot_new(vm, ptr(code)[CODE_NAME]) = s[0];
    vm->top = vm->stack;
    CHECK(image_dump(vm, "test-promotion.img"));
    vm_destroy(vm);

    vm = image_load("test-promotion.img", 1024, 64, &stub, &stub);
    remove("test-promotion.img");
    CHECK(vm != NULL);
    if (!vm)
        return;
    CHECK(vm_consts_alloc(vm, 2) == gap);
    CHECK(vm_collect(vm, 0));
    p = vm->program;
    CHECK(p->owned[inner] == OWNED);
    CHECK(!memcmp(string_bytes(*ra_at(&p->consts, inner)), "keep", 4));
    V f = global_value(vm, intern_cstr(vm, "outer"));
    CHECK(program_promote(vm, f, 0, &why) != V_CLEARED);
    CHECK(p->owned[inner] == PROGRAM && p->owned[start] == PROGRAM);
    V list = *ra_at(&p->consts, start);
    CHECK(in_program(vm, ptr(list)) && ptr(list)[1] == *ra_at(&p->consts, start + 1));
    vm_destroy(vm);
}

/* Growth changes the probe positions, but the promotion queue is the
   map's insertion order, including for keys that differ only in tag. */
static void test_address_map(void)
{
    AddrMap map = ADDR_MAP_INIT(map);
    for (size_t i = 1; i <= 512; i++) {
        CHECK(!addr_map_get(&map, i));
        CHECK(addr_map_put(&map, i, fix(i)));
    }
    CHECK(map.n == 512);
    for (size_t i = 1; i <= map.n; i++) {
        CHECK(map.entries[i - 1].key == i);
        CHECK(addr_map_get(&map, i) == fix(i));
    }
    addr_map_free(&map);
}

static void test_sealed_slots(void)
{
    static char stub;
    VM *vm = vm_create(256, 64);
    vm->program->compile_stub = vm->program->foreign_stub = &stub;
    vm->stress = true;
    LoadStats stats = {0};
    const char *error = NULL;
    const char target[] = "[defun g [code g 0 2 [] [[return 1]] []]]";
    const char caller[] = "[defun f [code f 0 5 [] [[call-sealed 2 3 g 0] [return 2]] []]]";
    CHECK(load_stage0(vm, target, sizeof target - 1, &stats, &error));
    V g = intern_cstr(vm, "g");
    V first = *cell_function(vm, symbol_cell(g));
    CHECK(load_stage0(vm, caller, sizeof caller - 1, &stats, &error));
    CHECK(load_stage0(vm, caller, sizeof caller - 1, &stats, &error));
    CHECK(symbol_sealed_slot(g) == 0 && vm->program->consts.count == 1);

    /* Replacing the definition leaves the first callers bound. */
    CHECK(load_stage0(vm, target, sizeof target - 1, &stats, &error));
    V second = *cell_function(vm, symbol_cell(g));
    CHECK(second != first && symbol_sealed_slot(g) == SIZE_MAX);
    CHECK(load_stage0(vm, caller, sizeof caller - 1, &stats, &error));
    CHECK(symbol_sealed_slot(g) == 1 && *ra_at(&vm->program->consts, 0) == first);
    CHECK(*ra_at(&vm->program->consts, 1) == second);

    /* The slot survives an image round trip, the cache does not. */
    CHECK(image_dump(vm, "test-sealed.img"));
    vm_destroy(vm);
    vm = image_load("test-sealed.img", 1024, 64, &stub, &stub);
    remove("test-sealed.img");
    CHECK(vm != NULL);
    if (!vm)
        return;
    g = intern_cstr(vm, "g");
    CHECK(symbol_sealed_slot(g) == SIZE_MAX);
    CHECK(*ra_at(&vm->program->consts, 1) == *cell_function(vm, symbol_cell(g)));
    CHECK(load_stage0(vm, caller, sizeof caller - 1, &stats, &error));
    CHECK(symbol_sealed_slot(g) == 2);
    symbol_unseal(g);
    CHECK(symbol_sealed_slot(g) == SIZE_MAX);
    vm_destroy(vm);
}

static void test_loader(void)
{
    VM *vm = vm_create(256, 64);
    vm->stress = true;
    LoadStats stats = {0};
    const char *error = NULL;
    CHECK(load_stage0(vm, sample_stage0, sizeof sample_stage0 - 1, &stats, &error));
    if (error)
        fprintf(stderr, "load error: %s\n", error);
    CHECK(stats.defuns == 4 && stats.codes == 5 && stats.instructions == 13);
    V add1 = *cell_function(vm, symbol_cell(intern_cstr(vm, "add1")));
    CHECK(is_proc(add1) && obj_type(add1) == T_CLOSURE);
    V add1_code = ptr(add1)[CLO_CODE];
    CHECK(ptr(add1_code)[CODE_ARITY] == 1 && ptr(add1_code)[CODE_FRAME] == 5);
    /* The sealed call's slot holds add1's stage 0 closure. */
    bool bound = false;
    for (size_t i = 0; i < vm->program->consts.count; i++)
        bound |= *ra_at(&vm->program->consts, i) == add1;
    CHECK(bound);
    V k = ptr(*cell_function(vm, symbol_cell(intern_cstr(vm, "k"))))[CLO_CODE];
    V hi = *ra_at(&vm->program->consts, ptr(k)[CODE_CBASE]);
    CHECK(string_length(hi) == 3 && memcmp(string_bytes(hi), "\"hi", 3) == 0);
    CHECK(float_value(*ra_at(&vm->program->consts, ptr(k)[CODE_CBASE] + 1)) == 1.5);
    CHECK(*ra_at(&vm->program->consts, ptr(k)[CODE_CBASE] + 3) == V_TRUE);
    CHECK(*ra_at(&vm->program->consts, ptr(k)[CODE_CBASE] + 4) == V_NIL);
    CHECK(*ra_at(&vm->program->consts, ptr(k)[CODE_CBASE] + 5) == fix(-7));

    /* A capture on either side of an empty use keeps the code. Only
       the third slot gets a prebuilt closure. The last is unused. */
    const char mixed[] =
        "[defun mixed [code mixed 1 4 [] [[closure 3 0] [closure 3 0 2]"
        " [closure 3 1 2] [closure 3 1] [closure 3 2] [closure 3 2] [return 3]]"
        " [[code a 0 2 [] [[return 1]] []] [code b 0 2 [] [[return 1]] []]"
        " [code c 0 2 [] [[return 1]] []] [code d 0 2 [] [[return 1]] []]]]]";
    CHECK(load_stage0(vm, mixed, sizeof mixed - 1, &stats, &error));
    V proc = *cell_function(vm, symbol_cell(intern_cstr(vm, "mixed")));
    size_t start = ptr(ptr(proc)[CLO_CODE])[CODE_CBASE];
    for (size_t i = 0; i < 4; i++) {
        V item = *ra_at(&vm->program->consts, start + i);
        CHECK(i == 2 ? is_proc(item) : is_type(item, T_CODE));
    }

    /* Both tagged float accesses keep their symbolic operand order. */
    const char floats[] =
        "[defun floats [code floats 2 4 [0] [[float-load 63 2 3]"
        " [float-store 2 [const 0] 63] [return 2]] []]]";
    CHECK(load_stage0(vm, floats, sizeof floats - 1, &stats, &error));
    V fn = *cell_function(vm, symbol_cell(intern_cstr(vm, "floats")));
    V packed = ptr(ptr(fn)[CLO_CODE])[CODE_BYTECODE];
    const uint32_t expected[] = {OP_FLOAT_LOAD, 63, 2, 3, OP_FLOAT_STORE, 2, OPERAND_CONST, 63, OP_RETURN, 2};
    uint32_t words[32];
    CHECK(string_length(packed) <= 32 &&
          bytecode_unpack((const uint8_t *)string_bytes(packed), string_length(packed), words) == 10 &&
          !memcmp(words, expected, sizeof expected));

    /* Two forward calls in the same load share one new binding. */
    const char forward[] =
        "[defun caller [code caller 0 5 [] [[call-sealed 2 3 later 0]"
        " [call-sealed 2 3 later 0] [return 2]] []]]"
        "[defun later [code later 0 2 [] [[return 1]] []]]";
    size_t before = vm->program->consts.count;
    CHECK(load_stage0(vm, forward, sizeof forward - 1, &stats, &error));
    CHECK(vm->program->consts.count == before + 1);
    CHECK(*ra_at(&vm->program->consts, before) == *cell_function(vm, symbol_cell(intern_cstr(vm, "later"))));

    static const char *const bad[] = {
        "[defun f [code f 0 3 [] [[frobnicate 2]] []]]",
        "[defun f [code f 1 3 [] [[float-load 64 2 2] [return 2]] []]]",
        "[defun f [code f 1 3 [] [[float-store 2 2 64] [return 2]] []]]",
        "[defun f [code f 1 3 [] [[float-store 2 [const 0] 0] [return 2]] []]]",
        "[defun f [code f 1 3 [] [[float-load 0 2 3] [return 2]] []]]",
        "[defun f [code f 1 3 [] [[float-store 2 2 0 2] [return 2]] []]]",
        "[defun f [code f 0 3 [] [[move 3 2]] []]]",
        "[defun f [code f 0 4 [] [[prim 2 + 2] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[prim 2 raise-cond 2] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[prim 2 shen-jit.field 2] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[prim 2 move 2 3] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[prim 2 0] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[+ 2 2 3] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[call 2 2 g 1]] []]]",
        "[defun f [code f 0 4 [] [[call-sealed 2 0 undefined-g 0]] []]]",
        "[defun f [code f 0 4 [] [[const 2 0]] []]]",
        "[defun f [code f 0 4 [] [[return 2]] []]",
        "[defun f [code f 0 4 [] [[jump 3] [label 0] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[label 0] [label 0] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[move 2 2]] []]]",
        "[defun f [code f 0 4 [] [[push-handler 9] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[word-unless< 0 1 9] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[jump-unless-entry 2 1 9] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[label 0] [again 0]] []]]",
        "[defun f [code f 0 4 [] [[again 0] [loop 0] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[label 0] [again 0]] []]]",
        "[defun f [code f 0 4 [] [[loop 1] [label 1] [return 2]] []]]",
        "[defun f [code f 0 4 [] [[again 9999999]] []]]",
        "[defun f [code f 0 4 [] [[label 0] [jump-if-false 2 0]] []]]",
        "[defun f [code f 0 4 [] [[return [const 0]]] []]]",
        "[defun f [code f 0 4 [a] [[return [const 1]]] []]]",
    };
    for (size_t i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        error = NULL;
        CHECK(!load_stage0(vm, bad[i], strlen(bad[i]), &stats, &error) && error);
    }
    vm_destroy(vm);
}

/* A collection closes a file stream that nothing reaches and keeps one that
   is rooted. */
static void test_file_sweep(void)
{
    VM *vm = vm_create(1024, 1024);
    FILE *dropped = tmpfile(), *kept = tmpfile();
    V a = make_stream(vm, STREAM_FILE | STREAM_OPEN, dropped);
    CHECK(vm_track_file(vm, a));
    V b = make_stream(vm, STREAM_FILE | STREAM_OPEN, kept);
    CHECK(vm_track_file(vm, b));
    vm_root(vm, &b);
    vm_collect(vm, 0);
    CHECK(vm->nfiles == 1 && vm->files[0] == b);
    CHECK(fputc('x', kept) == 'x');
    vm_unroot(vm, 1);
    vm_collect(vm, 0);
    CHECK(vm->nfiles == 0);
    vm_destroy(vm);
}

static FILE *read_error_file(const char *path)
{
#ifdef _WIN32
    /* Wine's msvcrt can reject a read on a write-only stream without
       setting ferror. Make the stream readable and fail at the descriptor. */
    FILE *f = fopen(path, "w+b");
    if (!f) return NULL;
    FILE *out = fopen(path, "ab");
    bool ok = out && _dup2(_fileno(out), _fileno(f)) == 0;
    if (out) fclose(out);
    if (!ok) {
        fclose(f);
        remove(path);
        return NULL;
    }
    return f;
#else
    return fopen(path, "wb");
#endif
}

/* A failed stdio read must not look like EOF. */
static void test_file_read_error(void)
{
    VM *vm = vm_create(1024, 1024);
    const char *path = "runtime-read-error.tmp";
    FILE *f = read_error_file(path);
    CHECK(f);
    if (!f) {
        vm_destroy(vm);
        return;
    }
    vm->args[0] = make_stream(vm, STREAM_FILE | STREAM_OPEN, f);
    CHECK(sj_primitive(vm, P_READ_BYTE) == V_CLEARED);
    CHECK(ferror(f));
    if (is_object(vm->exception) && obj_type(vm->exception) == T_EXCEPTION) {
        V message = ptr(vm->exception)[EXC_MESSAGE];
        CHECK(string_length(message) > 11 && memcmp(string_bytes(message), "read-byte: ", 11) == 0);
    } else {
        CHECK(false);
    }
    /* Wine can report the previous read error again on close. */
    clearerr(f);
    CHECK(sj_primitive(vm, P_CLOSE) == V_NIL);
    CHECK(remove(path) == 0);
    vm_destroy(vm);
}

int main(void)
{
    test_file_read_error();
    test_file_sweep();
    test_op_info();
    test_address_map();
    test_sealed_slots();
    test_loader();
    test_promotion();
    test_list_tails();
#ifdef _WIN32
    test_heap_prefix();
#endif
    test_trim_heap();
#ifdef __APPLE__
    test_isolate_reservation();
#endif
    test_constant_tail();
    test_root_growth();
    test_constant_holes();
    test_long_list();
    test_large_growth();
    test_large_limit();
    test_error_reserve();
    test_fragment_room();
    test_large_room();
    test_world_under_stress();
    test_stale_under_stress();
    test_clear_above_top();
    test_stack_growth();
    test_host_globals();
    test_symbols();
    test_symbol_cells_trimmed();
    test_symbol_cell_while_collecting();
    test_symbol_publication();
    test_runner_delta();
    test_image_round_trip();
    test_image_ranges();
    if (failures) {
        fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    puts("runtime tests passed");
    return 0;
}
