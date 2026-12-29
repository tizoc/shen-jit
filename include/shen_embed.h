#ifndef SHEN_EMBED_H
#define SHEN_EMBED_H

#include "shen.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Version 1 has one live instance per loaded library. Serialize all
   access on its owner thread, the one that opened it, including close.
   Open measures that thread's stack: allow at least 1 MiB.
   Shen writes its files without C's stream lock, so no other thread may
   call fflush(NULL) or exit while Shen code runs.
   Install signal handlers with SA_RESTART, or a signal can make pr and
   write-byte raise an error and lose output. */
#define SHEN_EMBED_VERSION 1
typedef struct shen_runtime shen_runtime;
typedef struct {
    uintptr_t size;
    const void *image;
    size_t image_size;
    size_t max_heap_words;
    const char *module_path;
    uintptr_t flags;
} shen_config;

#define SHEN_ALLOW_FOREIGN 1

enum shen_status {
    SHEN_OK, SHEN_INCOMPATIBLE, SHEN_BUSY, SHEN_NO_MEMORY,
    SHEN_BAD_IMAGE, SHEN_INVALID
};

/* Resolve this single symbol if loading the library dynamically. */
typedef struct {
    uintptr_t (*open)(uintptr_t, uintptr_t);
    uintptr_t (*close)(uintptr_t);
    uintptr_t (*enter)(uintptr_t);
    uintptr_t (*leave)(uintptr_t);
    uintptr_t (*eval)(uintptr_t, uintptr_t);
    uintptr_t (*load)(uintptr_t, uintptr_t);
} shen_embed_api;
typedef uintptr_t (*shen_api_getter)(uintptr_t, uintptr_t, uintptr_t);
uintptr_t shen_get_api(uintptr_t version, uintptr_t size, uintptr_t out);

static inline int shen_open(const shen_embed_api *api, const shen_config *config, shen_runtime **out)
{
    const shen_config defaults = { sizeof(shen_config), NULL, 0, 0, NULL, 0 };
    if (!out) return SHEN_INVALID;
    *out = NULL;
    return (int)api->open((uintptr_t)(config ? config : &defaults), (uintptr_t)out);
}

static inline int shen_close(const shen_embed_api *api, shen_runtime *rt)
{
    return (int)api->close((uintptr_t)rt);
}

static inline shen_vm *shen_enter(const shen_embed_api *api, shen_runtime *rt)
{
    return (shen_vm *)api->enter((uintptr_t)rt);
}

static inline void shen_leave(const shen_embed_api *api, shen_vm *vm)
{
    api->leave((uintptr_t)vm);
}

static inline shen_value shen_eval(const shen_embed_api *api, shen_vm *vm, const char *source)
{
    return api->eval((uintptr_t)vm, (uintptr_t)source);
}

static inline shen_value shen_load(const shen_embed_api *api, shen_vm *vm, const char *path)
{
    return api->load((uintptr_t)vm, (uintptr_t)path);
}

#ifdef __cplusplus
}
#endif
#endif
