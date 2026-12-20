/*
 * Private replica of Deadlock's main-thread L3 misses, used to decide whether
 * a data warmer can help before writing one (results: hosts/horizon/deadlock.md).
 *
 * The trace (datawarm-trace.bin.xz, decompressed) holds anonymized offsets of
 * 115,731 held-out main-thread L3-miss samples, laid out like the game: the
 * 256 hottest 2 MiB regions of the training window first, every other line on
 * its own 4 KiB page. It also holds three hot lists learned from the separate
 * training window: 1, 3 and 6 MiB of 64-byte lines. Format: u32 n, u32 span,
 * u32 offset[n], u32 list1[16384], u32 list3[49152], u32 list6[98304].
 * The memory is private and zero-filled: no game data is involved.
 *
 * Each trial flushes every replayed and listed line, lets two E-core workers
 * (CPUs 4 and 8, one per cluster) start on half of the list each, then times
 * one replay pass on P-core CPU 2. Modes:
 *    0  off
 *    1  prefetcht1 of the list      -1  the same work on a decoy copy
 *    2  prefetcht0 of the list      -2  decoy
 *    3  ordinary loads (reference only: never safe on game memory)  -3  decoy
 * The decoy copy is a second, identical bank: same flushes and E-core work,
 * but on lines the replay never touches.
 *
 * usage: datawarm-replica <trace> [chains 1|3] [list MiB 1|3|6] [huge MiB]
 *   defaults: 3 chains, 6 MiB, 512 MiB on 2 MiB pages (0 keeps 4 KiB pages)
 * Prints one line per trial: round mode cpu-ns wall-ns worker-CPU% cycles
 * L3-miss L3-hit DRAM-reads (per access), walk-cycle fraction, PMU coverage.
 * Needs perf_event_paranoid <= 2 and the cpu_core PMU (type 4 here).
 *
 * build: gcc -O3 -march=x86-64-v3 -mclflushopt -pthread -o datawarm-replica datawarm-replica.c
 */
#define _GNU_SOURCE
#include <assert.h>
#include <immintrin.h>
#include <linux/perf_event.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

#define HUGE (2u << 20)
#ifndef MADV_COLLAPSE
# define MADV_COLLAPSE 25
#endif

static const int sizes[4] = { 0, 16384, 49152, 98304 };
static uint32_t n, span, *steps, *list[4];
static unsigned char *mem;
static int chains = 3, chosen = 3, mode, leader = -1;
static atomic_int done;
static pthread_barrier_t gate;

struct work { int id; uint64_t cpu; } w[2] = { { .id = 0 }, { .id = 1 } };

static uint64_t ns( clockid_t clock )
{
    struct timespec t;

    clock_gettime( clock, &t );
    return 1000000000ull * t.tv_sec + t.tv_nsec;
}

static void pin( int cpu )
{
    cpu_set_t set;

    CPU_ZERO( &set );
    CPU_SET( cpu, &set );
    assert( !sched_setaffinity( 0, sizeof(set), &set ) );
}

static void counter( uint64_t config, uint64_t config1 )
{
    struct perf_event_attr a = { .type = 4, .size = sizeof(a), .config = config, .config1 = config1,
                                 .disabled = leader < 0, .exclude_kernel = 1, .exclude_hv = 1,
                                 .read_format = PERF_FORMAT_GROUP | PERF_FORMAT_TOTAL_TIME_ENABLED |
                                                PERF_FORMAT_TOTAL_TIME_RUNNING };
    int fd = syscall( SYS_perf_event_open, &a, 0, -1, leader, PERF_FLAG_FD_CLOEXEC );

    if (fd < 0) { perror( "perf_event_open" ); exit( 3 ); }
    if (leader < 0) leader = fd;
}

static void *worker( void *arg )
{
    struct work *self = arg;

    pin( self->id ? 8 : 4 );
    for (;;)
    {
        int m, len, off;
        const uint32_t *lines = list[chosen];
        unsigned char *base;
        uint64_t begin;

        pthread_barrier_wait( &gate );
        if ((m = mode) == 10) break;
        len = m ? sizes[chosen] / 2 : 0;
        off = self->id * len;
        base = mem + (m < 0 ? span : 0);
        begin = ns( CLOCK_THREAD_CPUTIME_ID );
        while (len && !atomic_load_explicit( &done, memory_order_relaxed ))
        {
            int i;

            if (abs( m ) == 1) for (i = off; i < off + len; i++) _mm_prefetch( (char *)base + lines[i], _MM_HINT_T1 );
            if (abs( m ) == 2) for (i = off; i < off + len; i++) _mm_prefetch( (char *)base + lines[i], _MM_HINT_T0 );
            if (abs( m ) == 3) for (i = off; i < off + len; i++) (void)*(volatile uint32_t *)(base + lines[i]);
            nanosleep( &(struct timespec){ .tv_nsec = 200000 }, NULL );
        }
        self->cpu = ns( CLOCK_THREAD_CPUTIME_ID ) - begin;
        pthread_barrier_wait( &gate );
    }
    return NULL;
}

static void trial( int round, int m )
{
    uint64_t zero, t, tc, cpu, end, counts[8];
    uint32_t a = 0, b = 0, c = 0, i;

    /* cold start: the same flushes for every mode, decoy bank included */
    for (i = 0; i < n; i++) _mm_clflushopt( mem + steps[i] );
    for (i = 0; i < (uint32_t)sizes[3]; i++)
    {
        _mm_clflushopt( mem + list[3][i] );
        _mm_clflushopt( mem + span + list[3][i] );
    }
    _mm_mfence();
    mode = m;
    atomic_store( &done, 0 );
    zero = ns( CLOCK_MONOTONIC_RAW );
    pthread_barrier_wait( &gate );
    usleep( 3000 );
    ioctl( leader, PERF_EVENT_IOC_RESET, PERF_IOC_FLAG_GROUP );
    ioctl( leader, PERF_EVENT_IOC_ENABLE, PERF_IOC_FLAG_GROUP );
    t = ns( CLOCK_MONOTONIC_RAW );
    tc = ns( CLOCK_THREAD_CPUTIME_ID );
    /* dependent loads at each sampled miss; every word is zero */
    if (chains == 3)
    {
        for (i = 0; i + 2 < n; i += 3)
        {
            a = *(volatile uint32_t *)(mem + steps[i] + a);
            b = *(volatile uint32_t *)(mem + steps[i + 1] + b);
            c = *(volatile uint32_t *)(mem + steps[i + 2] + c);
        }
    }
    else for (i = 0; i < n; i++) a = *(volatile uint32_t *)(mem + steps[i] + a);
    _mm_lfence();
    cpu = ns( CLOCK_THREAD_CPUTIME_ID ) - tc;
    end = ns( CLOCK_MONOTONIC_RAW );
    assert( !(a | b | c) );
    ioctl( leader, PERF_EVENT_IOC_DISABLE, PERF_IOC_FLAG_GROUP );
    assert( read( leader, counts, sizeof(counts) ) == sizeof(counts) && counts[0] == 5 );
    atomic_store( &done, 1 );
    pthread_barrier_wait( &gate );
    printf( "%d %d %.3f %.3f %.3f %.3f %.3f %.3f %.3f %.3f %.4f\n", round, m, (double)cpu / n,
            (double)(end - t) / n, 50.0 * (w[0].cpu + w[1].cpu) / (end - zero), (double)counts[3] / n,
            (double)counts[4] / n, (double)counts[5] / n, (double)counts[6] / n,
            (double)counts[7] / counts[3], (double)counts[2] / counts[1] );
}

int main( int argc, char **argv )
{
    int order[7] = { 0, -1, 1, -2, 2, -3, 3 }, g, j, k;
    size_t huge = 512u << 20, x;
    unsigned char *raw;
    pthread_t thread[2];
    FILE *f;

    if (argc < 2)
    {
        fprintf( stderr, "usage: %s <trace> [chains 1|3] [list MiB 1|3|6] [huge MiB]\n", argv[0] );
        return 2;
    }
    if (argc > 2) chains = atoi( argv[2] );
    if (argc > 3) chosen = atoi( argv[3] ) == 1 ? 1 : atoi( argv[3] ) == 3 ? 2 : 3;
    if (argc > 4) huge = (size_t)atoi( argv[4] ) << 20;
    assert( chains == 1 || chains == 3 );

    pin( 2 );
    counter( 0x3c, 0 );                    /* cycles */
    counter( 0x20d1, 0 );                  /* MEM_LOAD_RETIRED.L3_MISS */
    counter( 0x04d1, 0 );                  /* MEM_LOAD_RETIRED.L3_HIT */
    counter( 0x012a, 0x1E780000001ull );   /* OCR.DEMAND_DATA_RD.DRAM */
    counter( 0x1001012, 0 );               /* page walk active cycles */

    assert( (f = fopen( argv[1], "rb" )) );
    assert( fread( &n, 4, 1, f ) == 1 && fread( &span, 4, 1, f ) == 1 && (chains == 1 || n % 3 == 0) );
    assert( (steps = malloc( 4ull * n )) && fread( steps, 4, n, f ) == n );
    for (k = 1; k <= 3; k++)
        assert( (list[k] = malloc( 4ull * sizes[k] )) && fread( list[k], 4, sizes[k], f ) == (size_t)sizes[k] );
    fclose( f );
    if (huge > span) huge = span & ~(size_t)(HUGE - 1);

    /* two identical banks, the second one for the decoy modes */
    raw = mmap( NULL, 2ull * span + HUGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0 );
    assert( raw != MAP_FAILED );
    mem = (unsigned char *)(((uintptr_t)raw + HUGE - 1) & ~(uintptr_t)(HUGE - 1));
    assert( !madvise( mem, 2ull * span, MADV_NOHUGEPAGE ) );
    for (k = 0; k < 2 && huge; k++) assert( !madvise( mem + (size_t)span * k, huge, MADV_HUGEPAGE ) );
    for (x = 0; x < 2ull * span; x += 4096) mem[x] = 0;
    /* fault-time huge pages can fall short on fragmented memory; retry harder */
    for (k = 0; k < 2 && huge; k++) madvise( mem + (size_t)span * k, huge, MADV_COLLAPSE );
    if ((f = fopen( "/proc/self/smaps_rollup", "r" )))
    {
        char line[240];

        while (fgets( line, sizeof(line), f ))
            if (!strncmp( line, "AnonHugePages:", 14 )) fprintf( stderr, "replica %s", line );
        fclose( f );
    }

    assert( !pthread_barrier_init( &gate, NULL, 3 ) );
    for (k = 0; k < 2; k++) assert( !pthread_create( &thread[k], NULL, worker, &w[k] ) );
    srand( 127 );
    trial( -1, 0 );  /* warm-up, not reported by the driver */
    for (g = 0; g < 9; g++)
    {
        for (j = 6; j > 0; j--)
        {
            int tmp;

            k = rand() % (j + 1);
            tmp = order[j];
            order[j] = order[k];
            order[k] = tmp;
        }
        for (j = 0; j < 7; j++) trial( g, order[j] );
    }
    mode = 10;
    pthread_barrier_wait( &gate );
    for (k = 0; k < 2; k++) pthread_join( thread[k], NULL );
    return 0;
}
