#include "shen_embed.h"
#include <assert.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef __linux__
#include <sys/resource.h>
#endif
#ifndef _WIN32
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#endif

static void handler(int sig) { (void)sig; }

static shen_embed_api api;

/* Recursion through C must raise before it reaches the end of this
   thread's stack, however much the host used before opening. */
static void nested(void)
{
    shen_runtime *rt;
    shen_config cfg = {sizeof cfg, NULL, 0, 1048576, "lib", SHEN_ALLOW_FOREIGN};
    assert(shen_open(&api, &cfg, &rt) == SHEN_OK);
    shen_vm *vm = shen_enter(&api, rt);
    assert(vm && shen_eval(&api, vm, "(module.load \"lib/ffi.shenmod\")") != SHEN_ERROR);
    assert(shen_load(&api, vm, "tests/shen0/runtime/embed-nested.shen") != SHEN_ERROR);
    for (int i = 0; i < 2; i++) {
        assert(shen_eval(&api, vm, "(embedded.down 100)") == shen_make_fixnum(100));
        assert(shen_eval(&api, vm, "(embedded.down 100000000)") == SHEN_ERROR);
        size_t n;
        const char *p = shen_string_bytes(vm, shen_exception_message(vm), &n);
        assert(n == 14 && !memcmp(p, "stack overflow", n));
    }
    shen_leave(&api, vm);
    assert(shen_close(&api, rt) == SHEN_OK);
}

/* read-byte must not share a C stream with a host's fflush(NULL). */
static atomic_int reading = 1;

static void *flusher(void *unused)
{
    while (atomic_load_explicit(&reading, memory_order_relaxed)) fflush(NULL);
    return unused;
}

static void flushed(const char *base)
{
    char path[1024], source[1100];
    assert(snprintf(path, sizeof path, "%s.bytes", base) < (int)sizeof path);
    FILE *f = fopen(path, "wb");
    assert(f);
    for (int i = 0; i < 1000000; i++) assert(putc(i % 251, f) != EOF);
    assert(!fclose(f));
    shen_runtime *rt;
    shen_config cfg = {sizeof cfg, NULL, 0, 1048576, "lib", 0};
    assert(shen_open(&api, &cfg, &rt) == SHEN_OK);
    shen_vm *vm = shen_enter(&api, rt);
    assert(vm && shen_load(&api, vm, "tests/shen0/runtime/embed.shen") != SHEN_ERROR);
    snprintf(source, sizeof source, "(embedded.in-order (open \"%s\" in) 0)", path);
    pthread_t id;
    assert(!pthread_create(&id, NULL, flusher, NULL));
    for (int i = 0; i < 3; i++) assert(shen_eval(&api, vm, source) == shen_make_fixnum(1000000));
    atomic_store_explicit(&reading, 0, memory_order_relaxed);
    assert(!pthread_join(id, NULL));
    shen_leave(&api, vm);
    assert(shen_close(&api, rt) == SHEN_OK && !remove(path));
}

#ifndef _WIN32
/* A host's signal ends the wait for a pipe, but not read-byte. */
static void *signaller(void *given)
{
    void **reader = given;
    struct timespec pause = {0, 20000000};
    int fd = open(reader[0], O_WRONLY);
    assert(fd >= 0);
    for (int i = 0; i < 5; i++) {
        nanosleep(&pause, NULL);
        assert(!pthread_kill(*(pthread_t *)reader[1], SIGUSR1));
    }
    nanosleep(&pause, NULL);
    assert(write(fd, "A", 1) == 1 && !close(fd));
    return NULL;
}

static void signalled(const char *base)
{
    char path[1024], source[1100];
    assert(snprintf(path, sizeof path, "%s.pipe", base) < (int)sizeof path);
    remove(path);
    assert(!mkfifo(path, 0600));
    struct sigaction ours = {0}, old;
    ours.sa_handler = handler;
    assert(!sigaction(SIGUSR1, &ours, &old));
    shen_runtime *rt;
    assert(shen_open(&api, NULL, &rt) == SHEN_OK);
    shen_vm *vm = shen_enter(&api, rt);
    snprintf(source, sizeof source, "(read-byte (open \"%s\" in))", path);
    pthread_t id, self = pthread_self();
    void *reader[2] = {path, &self};
    assert(!pthread_create(&id, NULL, signaller, reader));
    assert(shen_eval(&api, vm, source) == shen_make_fixnum('A'));
    assert(!pthread_join(id, NULL));
    shen_leave(&api, vm);
    assert(shen_close(&api, rt) == SHEN_OK && !remove(path) && !sigaction(SIGUSR1, &old, NULL));
}
#endif

static void use_stack(size_t bytes)
{
    volatile char page[4096];
    page[0] = 1;
    if (bytes < sizeof page) nested();
    else use_stack(bytes - sizeof page);
    page[1] = page[0];
}

static void *thread(void *used)
{
    use_stack((size_t)used);
    return NULL;
}

static void nested_on_thread(size_t stack, size_t used)
{
    pthread_t id;
    pthread_attr_t attr;
    assert(!pthread_attr_init(&attr) && !pthread_attr_setstacksize(&attr, stack));
    assert(!pthread_create(&id, &attr, thread, (void *)used));
    assert(!pthread_join(id, NULL) && !pthread_attr_destroy(&attr));
}

#ifndef _WIN32
/* The environment's GC stress applies here too, and finds a value held
   across an allocation without a root. */
static void stressed(void)
{
    shen_runtime *rt;
    int status;
    pid_t child = fork();
    assert(child >= 0);
    if (!child) {
        assert(freopen("/dev/null", "w", stderr));
        setenv("SHEN_JIT_GC_STRESS", "none", 1);
        if (shen_open(&api, NULL, &rt) != SHEN_INVALID) _exit(1);
        setenv("SHEN_JIT_GC_STRESS", "1", 1);
        if (shen_open(&api, NULL, &rt) != SHEN_OK) _exit(2);
        shen_vm *vm = shen_enter(&api, rt);
        shen_value stale = shen_make_string(vm, "abc", 3);
        shen_make_string(vm, "def", 3);
        shen_cons(vm, stale, SHEN_NIL);
        _exit(3);
    }
    assert(waitpid(child, &status, 0) == child);
    assert(WIFEXITED(status) && WEXITSTATUS(status) == 70);
}

/* The REPL returns to the host at the end of input. */
static void repl(void)
{
    shen_runtime *rt;
    assert(freopen("/dev/null", "r", stdin));
    assert(shen_open(&api, NULL, &rt) == SHEN_OK);
    shen_vm *vm = shen_enter(&api, rt);
    for (int i = 0; i < 2; i++) {
        assert(shen_eval(&api, vm, "(shen.repl)") == SHEN_ERROR);
        size_t n;
        const char *p = shen_string_bytes(vm, shen_exception_message(vm), &n);
        assert(n == 7 && !memcmp(p, "exit: 0", n));
    }
    assert(shen_eval(&api, vm, "(+ 40 2)") == shen_make_fixnum(42));
    shen_leave(&api, vm);
    assert(shen_close(&api, rt) == SHEN_OK);
}
#endif

int main(int argc, char **argv)
{
    shen_runtime *rt, *other;
    shen_config cfg = {sizeof cfg, "bad", 3, 0, NULL, 0};
    assert(argc == 3);
    signal(SIGINT, handler);
    assert(shen_get_api(0, sizeof api, (uintptr_t)&api) == SHEN_INCOMPATIBLE);
    assert(shen_get_api(1, sizeof api - 1, (uintptr_t)&api) == SHEN_INCOMPATIBLE);
    assert(shen_get_api(SHEN_EMBED_VERSION, sizeof api, (uintptr_t)&api) == SHEN_OK);
    assert(shen_open(&api, &cfg, &rt) == SHEN_BAD_IMAGE && !rt);
    cfg.image_size = 0;
    assert(shen_open(&api, &cfg, &rt) == SHEN_INVALID);
    cfg.image = NULL;
    cfg.flags = 2;
    assert(shen_open(&api, &cfg, &rt) == SHEN_INVALID && !rt);
    cfg.flags = 0;
#ifdef __linux__
    /* Fail partway through reservation, then reopen under a real VA cap. */
    struct rlimit saved, cap;
    assert(!getrlimit(RLIMIT_AS, &saved));
    cap = saved;
    if (saved.rlim_cur >= (UINT64_C(8) << 30)) {
        cap.rlim_cur = UINT64_C(64) << 20;
        assert(!setrlimit(RLIMIT_AS, &cap));
        assert(shen_open(&api, &cfg, &rt) == SHEN_NO_MEMORY && !rt);
        cap.rlim_cur = UINT64_C(8) << 30;
        assert(!setrlimit(RLIMIT_AS, &cap));
    }
#endif
    assert(shen_open(&api, &cfg, &rt) == SHEN_OK);
    shen_vm *session = shen_enter(&api, rt);
    assert(session && shen_eval(&api, session, "(+ 1 2)") == shen_make_fixnum(3));
    shen_leave(&api, session);
    assert(shen_close(&api, rt) == SHEN_OK);
#ifdef __linux__
    assert(!setrlimit(RLIMIT_AS, &saved));
#endif
    nested();
    nested_on_thread(1 << 20, 0);
    nested_on_thread(8 << 20, 6 << 20);
#ifndef _WIN32
    use_stack(6 << 20);
#endif
    cfg.max_heap_words = 1;
    assert(shen_open(&api, &cfg, &rt) == SHEN_NO_MEMORY && !rt);
    cfg.max_heap_words = 1048576;
    FILE *f = fopen(argv[1], "rb");
    assert(f && !fseek(f, 0, SEEK_END));
    cfg.image_size = ftell(f);
    rewind(f);
    void *image = malloc(cfg.image_size);
    assert(image && fread(image, 1, cfg.image_size, f) == cfg.image_size);
    fclose(f);
    cfg.image = image;
    cfg.module_path = &"Xlib"[1];

    clock_t start = clock();
    for (int i = 0; i < 12; i++) {
        cfg.flags = i == 3 ? SHEN_ALLOW_FOREIGN : 0;
        assert(shen_open(&api, i & 1 ? &cfg : NULL, &rt) == SHEN_OK);
        assert(shen_open(&api, NULL, &other) == SHEN_BUSY);
        shen_vm *vm = shen_enter(&api, rt);
        assert(vm && !shen_enter(&api, rt));
        assert(shen_close(&api, rt) == SHEN_BUSY);
        assert(shen_eval(&api, vm, "(+ 40 2)") == shen_make_fixnum(42));
        if (i == 1 || i == 3) {
            /* The second function compiles to a direct float-call1. */
            const char *names[] = {"foreign-cos", "saved-foreign"};
            for (int j = 0; j < 2; j++) {
                shen_value arg = shen_make_fixnum(0);
                shen_value fn = shen_function(vm, names[j]);
                assert(fn != SHEN_NONE);
                shen_value x = shen_call(vm, fn, 1, &arg);
                if (!(cfg.flags & SHEN_ALLOW_FOREIGN)) assert(x == SHEN_ERROR);
                else assert(shen_is_float(vm, x));
            }
        }
        if (i == 1) {
            assert(shen_eval(&api, vm, "(absvector 2000000)") == SHEN_ERROR);
            assert(shen_eval(&api, vm, "(+ 20 22)") == shen_make_fixnum(42));
        }
        if (i == 0) {
            assert(shen_load(&api, vm, argv[2]) != SHEN_ERROR);
            shen_root_box *root = shen_root_new(vm, shen_make_string(vm, "abc", 3));
            assert(root);
            /* Force the directory and its backing blocks to grow while
               an earlier root and its address remain live. */
            shen_root_box **many = calloc(9000, sizeof *many);
            assert(many);
            for (int j = 0; j < 9000; ++j) {
                many[j] = shen_root_new(vm, shen_make_fixnum(j));
                assert(many[j]);
            }
            shen_leave(&api, vm);
            vm = shen_enter(&api, rt);
            assert(shen_eval(&api, vm, "(shen-jit.collect)") != SHEN_ERROR);
            size_t n;
            const char *p = shen_string_bytes(vm, shen_root_get(root), &n);
            assert(n == 3 && !memcmp(p, "abc", n));
            for (int j = 0; j < 9000; ++j) {
                assert(shen_root_get(many[j]) == shen_make_fixnum(j));
                shen_root_delete(many[j]);
            }
            free(many);
            shen_root_delete(root);
            assert(shen_eval(&api, vm, "(simple-error \"oops\")") == SHEN_ERROR);
            assert(shen_is_string(vm, shen_exception_message(vm)));
            assert(shen_eval(&api, vm, "(shen-jit.exit 7)") == SHEN_ERROR);
            assert(shen_eval(&api, vm, "(embedded.increment 41)") == shen_make_fixnum(42));
            shen_value arg = shen_make_fixnum(41);
            shen_root_box *fn = shen_root_new(vm, shen_function(vm, "embedded.increment"));
            clock_t before = clock();
            for (int j = 0; j < 100000; j++)
                assert(shen_call(vm, shen_root_get(fn), 1, &arg) == shen_make_fixnum(42));
            printf("call %.0f ns\n", (clock() - before) * 1e4 / CLOCKS_PER_SEC);
            shen_root_delete(fn);
            start = clock();
        }
        shen_leave(&api, vm);
        assert(shen_close(&api, rt) == SHEN_OK);
        assert(!shen_enter(&api, rt));
    }
    printf("open, eval and close %.2f ms\n", (clock() - start) * 1000.0 / (11 * CLOCKS_PER_SEC));
    assert(signal(SIGINT, SIG_DFL) == handler);
    free(image);
    flushed(argv[1]);
#ifndef _WIN32
    signalled(argv[1]);
    stressed();
    repl();
#endif
    return 0;
}
