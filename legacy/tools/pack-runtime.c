/* pack-runtime BUILDER RUNNER DELTA. The native files are already stripped.
   Match bytes without interpreting the platform's executable format. */
#include "../runtime/delta.h"

#include <stdio.h>
#include <stdlib.h>

static void fail(const char *what)
{
    fprintf(stderr, "pack-runtime: %s\n", what);
    exit(1);
}

static unsigned char *read_file(const char *path, uint32_t *length)
{
    FILE *f = fopen(path, "rb");
    long n = f && !fseek(f, 0, SEEK_END) ? ftell(f) : -1;
    if (n <= 0 || n > INT32_MAX)
        fail(path);
    unsigned char *bytes = malloc((size_t)n);
    if (!bytes || fseek(f, 0, SEEK_SET) || fread(bytes, 1, n, f) != (size_t)n || fclose(f))
        fail(path);
    *length = (uint32_t)n;
    return bytes;
}

static void number(FILE *f, uint32_t n)
{
    while (n >= 128) {
        fputc(128 | (n & 127), f);
        n >>= 7;
    }
    fputc(n, f);
}

enum { BITS = 20, MATCH = 8 };
static uint32_t heads[1 << BITS];

static uint32_t bucket(const unsigned char *p)
{
    uint64_t word;
    memcpy(&word, p, sizeof word);
    return (word * UINT64_C(11400714819323198485)) >> (64 - BITS);
}

static void encode(FILE *f, const unsigned char *base, uint32_t size,
                   const unsigned char *runner, uint32_t length)
{
    /* One-based links. Bound the search through runs of padding. */
    uint32_t *next = calloc(size, sizeof *next);
    if (!next)
        fail("out of memory");
    for (uint32_t i = 0; i + MATCH <= size; i++) {
        uint32_t k = bucket(base + i);
        next[i] = heads[k];
        heads[k] = i + 1;
    }

    uint32_t start = 0, offset = 0;
    for (uint32_t i = 0; i + MATCH <= length;) {
        uint32_t best = 0, at = 0, tries = 0;
        for (uint32_t link = heads[bucket(runner + i)]; link && tries++ < 64; link = next[link - 1]) {
            uint32_t pos = link - 1, n = 0;
            while (n < length - i && n < size - pos && base[pos + n] == runner[i + n])
                n++;
            if (n > best) {
                best = n;
                at = pos;
            }
        }
        if (best < MATCH) {
            i++;
            continue;
        }
        number(f, i - start);
        fwrite(runner + start, 1, i - start, f);
        number(f, best);
        uint32_t change = at - i - offset;
        number(f, (change << 1) ^ -(change >> 31));
        offset = at - i;
        i += best;
        start = i;
    }
    if (start < length) {
        number(f, length - start);
        fwrite(runner + start, 1, length - start, f);
        number(f, 0);
    }
    free(next);
}

int main(int argc, char **argv)
{
    if (argc != 4)
        fail("expected BUILDER RUNNER DELTA");
    DeltaFooter h;
    memcpy(h.magic, DELTA_MAGIC, sizeof h.magic);
    unsigned char *base = read_file(argv[1], &h.base);
    unsigned char *runner = read_file(argv[2], &h.size);
    FILE *f = fopen(argv[3], "wb");
    if (!f)
        fail(argv[3]);
    encode(f, base, h.base, runner, h.size);
    long length = ftell(f);
    if (length <= 0 || (uint64_t)length >= h.size || h.size > h.base)
        fail("expected delta smaller than runner and runner no larger than builder");
    h.delta = (uint32_t)length;
    h.checksum = delta_checksum(runner, h.size);
    if (fwrite(&h, sizeof h, 1, f) != 1 || ferror(f) || fclose(f))
        fail(argv[3]);

    uint32_t n;
    unsigned char *delta = read_file(argv[3], &n);
    unsigned char *check = malloc(h.size);
    if (!check || n != h.delta + sizeof h || memcmp(delta + h.delta, &h, sizeof h) ||
        !apply_delta(&h, base, delta, check) || memcmp(check, runner, h.size))
        fail("runtime reconstruction failed");
    free(check);
    free(delta);
    free(runner);
    free(base);
    return 0;
}
