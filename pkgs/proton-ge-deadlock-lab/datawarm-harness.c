/*
 * Native harness for the Lab data warmer (patches 0004 and 0005).
 *
 * Runs the unix-side codewarm.c outside Wine. The main thread replays
 * anonymized offsets of real main-thread L3 misses through private, zeroed
 * memory laid out like the game's: the 256 hottest 2 MiB regions first, on
 * huge pages, and every other line on 4 KiB pages. The sampler, the page size
 * checks and the warmers therefore see a game-like address stream. Each pass
 * flushes the replayed lines first, standing in for the game's own traffic,
 * which evicts them between uses.
 *
 * The sampler learns from the same accesses it is measured on, so this tests
 * the mechanism and its overheads, not the in-game gain: see
 * datawarm-replica.c for the held-out estimate.
 *
 * Trace (datawarm-trace.bin.xz, decompressed): u32 n, u32 span, u32 offset[n],
 * then three fixed hot lists that only datawarm-replica.c reads. Offsets are
 * anonymized and the memory is zero-filled: no game data is involved.
 *
 * datawarm-harness.sh builds this against the patched codewarm.c and runs it.
 * usage: datawarm-harness <trace> <seconds> [huge MiB, default 512] [pause µs, default 3000]
 * Prints "t <second> <median ns per access> <passes>" once per second; set
 * WINE_DATA_WARM=bench.exe@<clusters> to enable the warmer. Without a pause,
 * the main thread never sleeps, so passes per second include the sampling
 * cost that otherwise lands in the pause.
 */
#define _GNU_SOURCE
#include "codewarm.c"

#include <immintrin.h>

#ifndef MADV_COLLAPSE
# define MADV_COLLAPSE 25
#endif

PEB *peb;

static double now_ns(void)
{
    struct timespec t;

    clock_gettime( CLOCK_MONOTONIC_RAW, &t );
    return t.tv_sec * 1e9 + t.tv_nsec;
}

static int by_value( const void *a, const void *b )
{
    double x = *(const double *)a, y = *(const double *)b;
    return (x > y) - (x < y);
}

/* three independent dependent-load chains, as the main thread keeps about
 * 2.7 L3 misses in flight; every word is zero, so each load feeds the next */
static uint32_t chase( const unsigned char *mem, const uint32_t *offset, uint32_t n )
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

int main( int argc, char **argv )
{
    static WCHAR exe[] = { 'b','e','n','c','h','.','e','x','e' };
    static RTL_USER_PROCESS_PARAMETERS params;
    static PEB fake;
    uint32_t n, span, i, *offset;
    unsigned char *raw, *mem;
    size_t huge = (size_t)(argc > 3 ? atoi( argv[3] ) : 512) << 20, k;
    int seconds, second = 0, passes = 0, pause = argc > 4 ? atoi( argv[4] ) : 3000;
    double next, *pass;
    char line[256];
    cpu_set_t pcore;
    FILE *f;

    if (argc < 3 || (seconds = atoi( argv[2] )) <= 0)
    {
        fprintf( stderr, "usage: %s <trace> <seconds> [huge MiB] [pause us]\n", argv[0] );
        return 2;
    }
    /* the sampler watches a P-core event, so keep the main thread on a P-core */
    CPU_ZERO( &pcore );
    CPU_SET( 2, &pcore );
    if (sched_setaffinity( 0, sizeof(pcore), &pcore )) return 1;

    params.ImagePathName.Buffer = exe;
    params.ImagePathName.Length = sizeof(exe);
    fake.ProcessParameters = &params;
    peb = &fake;
    codewarm_init();

    if (!(f = fopen( argv[1], "rb" )) || fread( &n, 4, 1, f ) != 1 || fread( &span, 4, 1, f ) != 1) return 1;
    if (!(offset = malloc( n * sizeof(*offset) )) || fread( offset, sizeof(*offset), n, f ) != n) return 1;
    fclose( f );
    for (i = 0; i < n; i++) if (offset[i] > span - sizeof(uint32_t)) return 1;
    if (huge > span) huge = span & ~(size_t)(DW_HUGE - 1);

    raw = mmap( NULL, (size_t)span + DW_HUGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0 );
    if (raw == MAP_FAILED) return 1;
    mem = (unsigned char *)(((uintptr_t)raw + DW_HUGE - 1) & ~(uintptr_t)(DW_HUGE - 1));
    if (madvise( mem, span, MADV_NOHUGEPAGE ) || (huge && madvise( mem, huge, MADV_HUGEPAGE ))) return 1;
    for (k = 0; k < span; k += 4096) mem[k] = 0;
    /* fault-time huge pages can fall short on fragmented memory; retry harder */
    if (huge) madvise( mem, huge, MADV_COLLAPSE );
    if ((f = fopen( "/proc/self/smaps_rollup", "r" )))
    {
        while (fgets( line, sizeof(line), f ))
            if (!strncmp( line, "AnonHugePages:", 14 )) fprintf( stderr, "harness: %s", line );
        fclose( f );
    }

    if (!(pass = malloc( 100000 * sizeof(*pass) ))) return 1;
    next = now_ns() + 1e9;
    while (second < seconds)
    {
        double t0, t1;

        for (i = 0; i < n; i++) _mm_clflushopt( mem + offset[i] );
        _mm_mfence();
        if (pause) usleep( pause );
        t0 = now_ns();
        if (chase( mem, offset, n )) return 1;
        t1 = now_ns();
        if (passes < 100000) pass[passes++] = (t1 - t0) / n;
        if (t1 >= next)
        {
            qsort( pass, passes, sizeof(*pass), by_value );
            printf( "t %d %.3f %d\n", ++second, pass[passes / 2], passes );
            fflush( stdout );
            passes = 0;
            next += 1e9;
        }
    }
    return 0;
}
