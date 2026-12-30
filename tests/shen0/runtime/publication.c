/* Drive the real Shen/0 writer through a callback while another thread
   executes previously published code. The operation IDs are test-local. */
#include <stdint.h>
typedef uintptr_t Word;
enum { Start, Enter, Finish, Resolve, Size, Close, Free, Label, Pad,
       Address, Return, Aligned, Imm, Bind, Patch, Branch, Wide, Gap, Equal,
       FloatMove, FloatArg, FloatSub };
typedef Word (*Writer)(Word, Word, Word, Word, Word);
static Writer writer;
static Word context;
#define sj_emit(op,c,a,b,d,e) writer(context,op,c,a,b)
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <stdatomic.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

static void permissions(Word address)
{
#ifdef __APPLE__
    /* MAP_JIT toggles per-thread protection. Execute after every publish. */
    (void)address;
    assert(pthread_jit_write_protect_supported_np());
#elif defined(_WIN32)
    MEMORY_BASIC_INFORMATION page;
    assert(VirtualQuery((void *)address, &page, sizeof page) == sizeof page);
    assert(page.State == MEM_COMMIT && page.Protect == PAGE_EXECUTE_READ);
#else
    FILE *maps = fopen("/proc/self/maps", "r");
    assert(maps);
    char line[512], mode[5];
    unsigned long start, end;
    while (fgets(line, sizeof line, maps)) {
        if (sscanf(line, "%lx-%lx %4s", &start, &end, mode) == 3 &&
            start <= address && address < end) {
            assert(strcmp(mode, "r-xs") == 0);
            /* Generated code lies by the program, whose callback this is. */
            Word program = (Word)writer;
            assert((address > program ? address - program : program - address) >> 32 == 0);
            fclose(maps);
            return;
        }
    }
    assert(0 && "missing generated code");
#endif
}

#define EMIT(op, a, b) sj_emit(op, c, a, b, 0, 0)
enum { Result = 4 };
typedef Word (*Entry)(Word);

static Word constant(unsigned value)
{
    Word c = sj_emit(Enter, 0, 0, 0, 0, 0);
    assert(c && EMIT(Imm, Result, value) && EMIT(Return, Result, 0));
    Word base = EMIT(Finish, 0, 0);
    assert(base);
    EMIT(Close, 0, 0);
    return base;
}

/* A float register is copied whole. MOVSD between registers keeps the upper
   half, and so waits for whatever last wrote the one it writes. */
static void copies(void)
{
#if defined(__x86_64__) || defined(_M_X64)
    for (unsigned op = FloatMove; op <= FloatSub; ++op) {
        Word c = sj_emit(Enter, 0, 0, 0, 0, 0);
        assert(c);
        Word start = EMIT(Size, 0, 0);
        assert(EMIT(op, op == FloatArg ? 0 : 5 << 3 | 1, 4 << 3 | 1));
        Word end = EMIT(Size, 0, 0);
        assert(end > start && EMIT(Return, Result, 0));
        Word base = EMIT(Finish, 0, 0);
        assert(base);
        const unsigned char *code = (const unsigned char *)base;
        unsigned whole = 0;
        for (Word k = start; k + 2 < end; ++k)
            if (code[k] == 0x0F && code[k + 2] >= 0xC0) {
                assert(code[k + 1] != 0x10 && code[k + 1] != 0x11);
                whole += code[k + 1] == 0x28;
            }
        assert(whole);
        EMIT(Close, 0, 0);
        EMIT(Free, base, 0);
    }
#endif
}

static atomic_uint calls;
static atomic_bool done;

static void *execute(void *body)
{
    while (!atomic_load(&done)) {
        assert(((Entry)body)(0) == 1);
        atomic_fetch_add(&calls, 1);
    }
    return NULL;
}

Word exercise(Word h, Writer callback)
{
    context = h;
    writer = callback;
    copies();
    for (unsigned n = 0; n < 100; ++n) {
        Word c = sj_emit(Enter, 0, 0, 0, 0, 0);
        assert(c);
        Word guard = EMIT(Label, 0, 0);
        assert(guard && EMIT(Pad, 0, 0));
        Word jump = EMIT(Address, Result, 0);
        assert(jump && EMIT(Return, Result, 0));
        Word label = EMIT(Aligned, 0, 0);
        assert(label && !EMIT(Resolve, label, 0));
        assert(EMIT(Imm, Result, n));
        assert(EMIT(Return, Result, 0));
        assert(!EMIT(Finish, 0, 0)); /* dangling address */
        assert(EMIT(Bind, jump, label));
        Word base = EMIT(Finish, 0, 0);
        assert(base && !EMIT(Finish, 0, 0));
        Word at = EMIT(Resolve, guard, 0);
        Word inner = EMIT(Resolve, label, 0);
        assert(inner > base && inner < base + EMIT(Size, 0, 0));
        assert(!(inner & 3));
        EMIT(Close, 0, 0);
        permissions(base);
        assert(((Entry)base)(0) == inner);
        assert(sj_emit(Patch, base, at, inner, 0, 0));
        permissions(base);
        assert(((Entry)base)(0) == n);
        assert(!sj_emit(Patch, base, at, inner, 0, 0));
        sj_emit(Free, 0, base, 0, 0, 0);

        c = sj_emit(Start, 0, 0, 0, 0, 0);
        assert(c && EMIT(Branch, 0, 0));
        assert(!EMIT(Finish, 0, 0));
        EMIT(Close, 0, 0);
    }
    /* Put the address and a taken conditional beyond ARM imm19 reach. */
    Word c = sj_emit(Enter, 0, 0, 0, 0, 0);
    assert(c && EMIT(Wide, 1, 0));
    Word address = EMIT(Address, Result, 0);
    Word branch = EMIT(Equal, Result, Result);
    assert(address && branch && EMIT(Gap, 0, 0));
    Word distant = EMIT(Label, 0, 0);
    assert(EMIT(Return, Result, 0));
    assert(EMIT(Bind, address, distant) && EMIT(Bind, branch, distant));
    Word large = EMIT(Finish, 0, 0);
    assert(large && ((Entry)large)(0) == EMIT(Resolve, distant, 0));
    sj_emit(Free, 0, large, 0, 0, 0);
    EMIT(Wide, 0, 0);
    /* Execute a survivor while other allocations in its chunk are
       reclaimed and reissued, including code spanning several chunks. */
    enum { Count = 20000 };
    static Word entries[Count];
    entries[1] = constant(1);
    pthread_t reader;
    assert(pthread_create(&reader, NULL, execute, (void *)entries[1]) == 0);
    while (!atomic_load(&calls))
        sched_yield();
    /* Run each new block at once: the processor may have fetched ahead
       into it before it was written. */
    for (unsigned i = 0; i < Count; ++i)
        if (i != 1) {
            entries[i] = constant(i);
            assert(((Entry)entries[i])(0) == i);
        }
    for (unsigned i = 0; i < Count; i += 2)
        sj_emit(Free, 0, entries[i], 0, 0, 0);
    for (unsigned i = 0; i < Count; i += 2) {
        Word fresh = constant(i);
        assert(((Entry)fresh)(0) == i);
        sj_emit(Free, 0, fresh, 0, 0, 0);
    }
    atomic_store(&done, 1);
    assert(pthread_join(reader, NULL) == 0);
    assert(atomic_load(&calls) > 1);
    for (unsigned i = Count; i; i -= 2) {
        Word entry = entries[i - 1];
        if (i % 1024 == 0 || i == 2)
            permissions(entry);
        assert(((Entry)entry)(0) == i - 1);
        sj_emit(Free, 0, entry, 0, 0, 0);
    }
    puts("Native publication, patching and concurrent recycling passed");
    return 0;
}
