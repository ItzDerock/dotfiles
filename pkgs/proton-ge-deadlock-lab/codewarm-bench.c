/* Synthetic main thread for testing WINE_CODE_WARM (patch 0004) end to end:
 * F small functions at random places in a 120 MiB code region, each starting
 * with a dependent load from a 256 MiB pointer chase (one RAM miss per call,
 * which also keeps flushing the L3), called in a fixed order every frame on
 * the main thread, pinned to CPU 2. See hosts/horizon/deadlock.md.
 *
 * Run: codewarm-bench.exe [functions] [lines per function] [frames] [reps] [block]
 * Prints the median frame time of each block of frames, then of the last third.
 */
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define LINE 64
#define REGION (120u << 20)
#define DATA_ENTRIES (32u << 20)

static uint64_t rng = 0x2545f4914f6cdd1dull;
static uint64_t rnd(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng; }

static int cmp(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

static double median(const double *v, int n)
{
    double *t = malloc(sizeof(double) * n), m;
    memcpy(t, v, sizeof(double) * n);
    qsort(t, n, sizeof(double), cmp);
    m = t[n / 2];
    free(t);
    return m;
}

static inline uint64_t run_frame(void *driver, uint64_t *data, uint64_t idx)
{
    __asm__ volatile("call *%[d]"
                     : "+a"(idx) : [d] "r"(driver), "D"(data)
                     : "rcx", "rdx", "rsi", "r10", "r11", "memory", "cc");
    return idx;
}

int main(int argc, char **argv)
{
    unsigned nfunc = argc > 1 ? atoi(argv[1]) : 28000;
    unsigned lpf = argc > 2 ? atoi(argv[2]) : 4;
    int frames = argc > 3 ? atoi(argv[3]) : 3000;
    unsigned reps = argc > 4 ? atoi(argv[4]) : 4;
    int block = argc > 5 ? atoi(argv[5]) : 400;
    unsigned fsize = lpf * LINE, slots = REGION / fsize;
    LARGE_INTEGER freq, t0, t1;

    SetThreadAffinityMask(GetCurrentThread(), 1 << 2);
    QueryPerformanceFrequency(&freq);

    uint8_t *code = VirtualAlloc(NULL, REGION + (size_t)nfunc * 5 + 4096, MEM_RESERVE | MEM_COMMIT,
                                 PAGE_EXECUTE_READWRITE);
    uint64_t *data = VirtualAlloc(NULL, (size_t)DATA_ENTRIES * 8, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE);
    if (!code || !data) { printf("VirtualAlloc failed\n"); return 1; }
    memset(code, 0xcc, REGION);

    unsigned *slot = malloc(sizeof(unsigned) * slots);
    for (unsigned i = 0; i < slots; i++) slot[i] = i;
    for (unsigned i = 0; i < nfunc; i++)
    {
        unsigned j = i + rnd() % (slots - i), t = slot[i];
        slot[i] = slot[j];
        slot[j] = t;
    }
    uint8_t *drv = code + REGION, *d = drv;
    for (unsigned i = 0; i < nfunc; i++)
    {
        uint8_t *f = code + (size_t)slot[i] * fsize, *p = f, *end = f + fsize, *top;
        static const uint8_t load[] = { 0x48, 0x8b, 0x04, 0xc7 };   /* mov rax, [rdi+rax*8] */
        static const uint8_t adds[3][3] = { { 0x83, 0xc2, 0x01 }, { 0x83, 0xc1, 0x01 }, { 0x83, 0xc6, 0x01 } };
        memcpy(p, load, 4);
        p += 4;
        p[0] = 0x41; p[1] = 0xbb; memcpy(p + 2, &reps, 4); p += 6;   /* mov r11d, reps */
        top = p;
        for (int k = 0; p + 3 <= end - 10; k = (k + 1) % 3) { memcpy(p, adds[k], 3); p += 3; }
        while (p < end - 10) *p++ = 0x90;
        p[0] = 0x41; p[1] = 0xff; p[2] = 0xcb; p += 3;                /* dec r11d */
        int32_t rel = (int32_t)(top - (p + 6));
        p[0] = 0x0f; p[1] = 0x85; memcpy(p + 2, &rel, 4); p += 6;    /* jnz top */
        *p = 0xc3;
        rel = (int32_t)(f - (d + 5));
        *d++ = 0xe8;                                                  /* call f */
        memcpy(d, &rel, 4);
        d += 4;
    }
    *d = 0xc3;
    FlushInstructionCache(GetCurrentProcess(), code, REGION + (size_t)nfunc * 5 + 1);

    for (uint64_t i = 0; i < DATA_ENTRIES; i++) data[i] = i;
    for (uint64_t i = DATA_ENTRIES - 1; i > 0; i--)
    {
        uint64_t j = rnd() % i, t = data[i];
        data[i] = data[j];
        data[j] = t;
    }

    double *ft = malloc(sizeof(double) * frames);
    uint64_t idx = 0;
    for (int f = 0; f < frames; f++)
    {
        QueryPerformanceCounter(&t0);
        idx = run_frame(drv, data, idx);
        QueryPerformanceCounter(&t1);
        ft[f] = (double)(t1.QuadPart - t0.QuadPart) * 1e3 / freq.QuadPart;
    }

    printf("block medians (ms):");
    for (int s = 0; s + block <= frames; s += block) printf(" %.2f", median(ft + s, block));
    printf("\nlast third median %.3f ms  [idx %llu]\n", median(ft + frames - frames / 3, frames / 3),
           (unsigned long long)idx);
    return 0;
}
