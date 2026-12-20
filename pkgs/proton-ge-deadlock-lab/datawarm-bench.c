/* Win64 replay of anonymized Deadlock main-thread L3 misses for testing
 * WINE_DATA_WARM (patch 0005) end to end inside Wine. It is the Windows build
 * of datawarm-harness.c's workload: the trace's offsets are chased through
 * zero-filled VirtualAlloc memory on the main thread, pinned to CPU 2, after
 * flushing every replayed line. See hosts/horizon/deadlock.md.
 *
 * Fault-time transparent huge pages are all this process gets: Windows code
 * cannot madvise, and the warmer ignores lines on 4 KiB pages. Under THP
 * "always" the whole allocation can be huge, unlike the game's mixed layout.
 * Check AnonHugePages in /proc/<pid>/smaps_rollup of the "datawarm-bench."
 * process from outside: inside Wine, the wineserver opens files, so
 * /proc/self would be the server.
 *
 * Run: datawarm-bench.exe <trace> [seconds]
 * Prints "t <second> <median ns per access> <passes>" once per second.
 */
#include <windows.h>
#include <immintrin.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#define HUGE (2u << 20)

static int cmp(const void *a, const void *b)
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

/* three dependent-load chains; every word is zero, so each load feeds the next */
static uint32_t chase(const unsigned char *mem, const uint32_t *offset, uint32_t n)
{
    uint32_t a = 0, b = 0, c = 0, i;

    for (i = 0; i + 2 < n; i += 3)
    {
        a = *(volatile const uint32_t *)(mem + offset[i] + a);
        b = *(volatile const uint32_t *)(mem + offset[i + 1] + b);
        c = *(volatile const uint32_t *)(mem + offset[i + 2] + c);
    }
    return a | b | c;
}

int main(int argc, char **argv)
{
    int seconds = argc > 2 ? atoi(argv[2]) : 30, second = 0, passes = 0;
    uint32_t n, span, i, *offset;
    unsigned char *mem;
    LARGE_INTEGER freq, now, next;
    double *pass;
    size_t k;
    FILE *f;

    if (argc < 2 || seconds <= 0)
    {
        printf("usage: datawarm-bench.exe <trace> [seconds]\n");
        return 2;
    }
    SetThreadAffinityMask(GetCurrentThread(), 1 << 2);
    QueryPerformanceFrequency(&freq);

    if (!(f = fopen(argv[1], "rb")) || fread(&n, 4, 1, f) != 1 || fread(&span, 4, 1, f) != 1)
    {
        printf("cannot read %s\n", argv[1]);
        return 1;
    }
    if (!(offset = malloc((size_t)n * sizeof(*offset))) || fread(offset, sizeof(*offset), n, f) != n) return 1;
    fclose(f);
    for (i = 0; i < n; i++) if (offset[i] > span - sizeof(uint32_t)) return 1;

    if (!(mem = VirtualAlloc(NULL, (size_t)span + HUGE, MEM_RESERVE | MEM_COMMIT, PAGE_READWRITE)))
    {
        printf("VirtualAlloc failed\n");
        return 1;
    }
    mem = (unsigned char *)(((uintptr_t)mem + HUGE - 1) & ~(uintptr_t)(HUGE - 1));
    for (k = 0; k < span; k += 4096) mem[k] = 0;

    if (!(pass = malloc(100000 * sizeof(*pass)))) return 1;
    QueryPerformanceCounter(&next);
    next.QuadPart += freq.QuadPart;
    while (second < seconds)
    {
        LARGE_INTEGER t0, t1;

        for (i = 0; i < n; i++) _mm_clflushopt(mem + offset[i]);
        _mm_mfence();
        Sleep(3);
        QueryPerformanceCounter(&t0);
        if (chase(mem, offset, n)) return 1;
        QueryPerformanceCounter(&t1);
        if (passes < 100000) pass[passes++] = (t1.QuadPart - t0.QuadPart) * 1e9 / freq.QuadPart / n;
        now = t1;
        if (now.QuadPart >= next.QuadPart)
        {
            qsort(pass, passes, sizeof(*pass), cmp);
            printf("t %d %.3f %d\n", ++second, pass[passes / 2], passes);
            fflush(stdout);
            passes = 0;
            next.QuadPart += freq.QuadPart;
        }
    }
    return 0;
}
