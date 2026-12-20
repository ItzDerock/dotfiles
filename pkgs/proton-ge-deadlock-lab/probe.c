/* Standalone Win64 console probe for the GE-Proton-Deadlock-Lab ntdll patches.
 *
 *   probe.exe check       correctness checks, one PASS/FAIL line each; the exit
 *                         code is the number of failed checks
 *   probe.exe bench [ms]  microbenchmarks, one "BENCH <name> <value> <unit>" line
 *                         each; ms is the target run time per benchmark (400)
 *
 * Build: x86_64-w64-mingw32-gcc -O2 -Wall -Wextra -Werror -o probe.exe probe.c -lsynchronization
 */
#define _WIN32_WINNT 0x0602
#include <windows.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define GUARD_MS 5000
#define WAIT_MS  2000   /* any wait this long in a stress loop is a lost wakeup */
#define LINE     64

typedef LONG (WINAPI *delay_fn)( BOOLEAN alertable, LARGE_INTEGER *timeout );
typedef LONG (WINAPI *systime_fn)( LARGE_INTEGER *time );

static LARGE_INTEGER frequency;
static int failures;
static double target_us = 400000;

static double now_us(void)
{
    LARGE_INTEGER t;
    QueryPerformanceCounter( &t );
    return (double)t.QuadPart * 1e6 / (double)frequency.QuadPart;
}

static void __attribute__((format(printf, 3, 4))) result( BOOL ok, const char *name, const char *format, ... )
{
    va_list args;

    printf( "%s %s", ok ? "PASS" : "FAIL", name );
    if (format)
    {
        printf( ": " );
        va_start( args, format );
        vprintf( format, args );
        va_end( args );
    }
    printf( "\n" );
    fflush( stdout );
    if (!ok) failures++;
}

static void bench( const char *name, double value, const char *unit )
{
    printf( "BENCH %s %.1f %s\n", name, value, unit );
    fflush( stdout );
}

static void fatal( const char *what )
{
    printf( "FAIL %s (last error %lu)\n", what, GetLastError() );
    fflush( stdout );
    ExitProcess( 100 );
}

static HANDLE spawn( LPTHREAD_START_ROUTINE proc, void *arg )
{
    HANDLE thread = CreateThread( NULL, 0, proc, arg, 0, NULL );
    if (!thread) fatal( "CreateThread" );
    return thread;
}

/* Threads that did not finish still use our data: stop the whole process. */
static void join( HANDLE *threads, DWORD count, const char *name )
{
    DWORD i;

    if (WaitForMultipleObjects( count, threads, TRUE, 4 * GUARD_MS ) != WAIT_OBJECT_0)
    {
        printf( "FAIL %s: threads did not finish\n", name );
        fflush( stdout );
        ExitProcess( 101 );
    }
    for (i = 0; i < count; i++) CloseHandle( threads[i] );
}

static LONG load( volatile LONG *p ) { return __atomic_load_n( p, __ATOMIC_ACQUIRE ); }
static void store( volatile LONG *p, LONG v ) { __atomic_store_n( p, v, __ATOMIC_RELEASE ); }

/* Waits until *p != old, counting waits that end by timeout. */
static LONG wait_change( volatile LONG *p, LONG old, LONG *timeouts )
{
    LONG cur;

    while ((cur = load( p )) == old)
        if (!WaitOnAddress( p, &old, sizeof(old), WAIT_MS ) && GetLastError() == ERROR_TIMEOUT)
            InterlockedIncrement( timeouts );
    return cur;
}

/* ---------------------------------------------------------------- ping-pong */

struct pingpong
{
    volatile LONG turn;
    LONG rounds;
    LONG timeouts;
} DECLSPEC_ALIGN(LINE);

struct pingpong_arg { struct pingpong *pp; LONG me; };

static void pingpong_rounds( struct pingpong *pp, LONG me )
{
    LONG i;

    for (i = 0; i < pp->rounds; i++)
    {
        while (load( &pp->turn ) != me) wait_change( &pp->turn, !me, &pp->timeouts );
        store( &pp->turn, !me );
        WakeByAddressSingle( (void *)&pp->turn );
    }
}

static DWORD WINAPI pingpong_thread( void *arg )
{
    struct pingpong_arg *a = arg;
    pingpong_rounds( a->pp, a->me );
    return 0;
}

/* Runs `pairs` independent ping-pongs; returns the time per round trip. */
static double run_pingpong( struct pingpong *pp, unsigned int pairs, LONG rounds, LONG *timeouts )
{
    struct pingpong_arg args[16];
    HANDLE threads[16];
    unsigned int i;
    double start;

    for (i = 0; i < pairs; i++)
    {
        pp[i].turn = 0;
        pp[i].rounds = rounds;
        pp[i].timeouts = 0;
    }
    start = now_us();
    for (i = 0; i < 2 * pairs; i++)
    {
        args[i].pp = &pp[i / 2];
        args[i].me = i & 1;
        threads[i] = spawn( pingpong_thread, &args[i] );
    }
    join( threads, 2 * pairs, "ping-pong" );
    *timeouts = 0;
    for (i = 0; i < pairs; i++) *timeouts += pp[i].timeouts;
    return (now_us() - start) * 1000.0 / rounds;
}

/* ---------------------------------------------------------- event ping-pong */

struct evpingpong
{
    HANDLE event[2];
    LONG rounds;
    LONG failed;
} DECLSPEC_ALIGN(LINE);

struct evpingpong_arg { struct evpingpong *pp; LONG me; };

static DWORD WINAPI evpingpong_thread( void *arg )
{
    struct evpingpong_arg *a = arg;
    struct evpingpong *pp = a->pp;
    LONG i;

    for (i = 0; i < pp->rounds; i++)
    {
        if (!a->me)
        {
            SetEvent( pp->event[1] );
            if (WaitForSingleObject( pp->event[0], WAIT_MS ) != WAIT_OBJECT_0) InterlockedIncrement( &pp->failed );
        }
        else
        {
            if (WaitForSingleObject( pp->event[1], WAIT_MS ) != WAIT_OBJECT_0) InterlockedIncrement( &pp->failed );
            SetEvent( pp->event[0] );
        }
    }
    return 0;
}

static double run_evpingpong( unsigned int pairs, LONG rounds, LONG *failed )
{
    struct evpingpong pp[8];
    struct evpingpong_arg args[16];
    HANDLE threads[16];
    unsigned int i;
    double start, ret;

    /* Created back to back, so the handles of different pairs are neighbours. */
    for (i = 0; i < pairs; i++)
    {
        pp[i].event[0] = CreateEventW( NULL, FALSE, FALSE, NULL );
        pp[i].event[1] = CreateEventW( NULL, FALSE, FALSE, NULL );
        if (!pp[i].event[0] || !pp[i].event[1]) fatal( "CreateEventW" );
        pp[i].rounds = rounds;
        pp[i].failed = 0;
    }
    start = now_us();
    for (i = 0; i < 2 * pairs; i++)
    {
        args[i].pp = &pp[i / 2];
        args[i].me = i & 1;
        threads[i] = spawn( evpingpong_thread, &args[i] );
    }
    join( threads, 2 * pairs, "event ping-pong" );
    ret = (now_us() - start) * 1000.0 / rounds;
    *failed = 0;
    for (i = 0; i < pairs; i++)
    {
        *failed += pp[i].failed;
        CloseHandle( pp[i].event[0] );
        CloseHandle( pp[i].event[1] );
    }
    return ret;
}

/* ------------------------------------------------- condition variable ping-pong */

static struct
{
    SRWLOCK lock;
    CONDITION_VARIABLE cv;
    LONG turn;
    LONG rounds;
    LONG timeouts;
} cvpp;

static DWORD WINAPI cvpingpong_thread( void *arg )
{
    LONG me = (LONG)(ULONG_PTR)arg, i;

    for (i = 0; i < cvpp.rounds; i++)
    {
        AcquireSRWLockExclusive( &cvpp.lock );
        while (cvpp.turn != me)
            if (!SleepConditionVariableSRW( &cvpp.cv, &cvpp.lock, WAIT_MS, 0 ) && GetLastError() == ERROR_TIMEOUT)
                InterlockedIncrement( &cvpp.timeouts );
        cvpp.turn = !me;
        ReleaseSRWLockExclusive( &cvpp.lock );
        WakeConditionVariable( &cvpp.cv );
    }
    return 0;
}

static double run_cvpingpong( LONG rounds, LONG *timeouts )
{
    HANDLE threads[2];
    double start;

    InitializeSRWLock( &cvpp.lock );
    InitializeConditionVariable( &cvpp.cv );
    cvpp.turn = 0;
    cvpp.rounds = rounds;
    cvpp.timeouts = 0;
    start = now_us();
    threads[0] = spawn( cvpingpong_thread, (void *)0 );
    threads[1] = spawn( cvpingpong_thread, (void *)1 );
    join( threads, 2, "condition variable ping-pong" );
    *timeouts = cvpp.timeouts;
    return (now_us() - start) * 1000.0 / rounds;
}

/* ------------------------------------------------------------ job dispatch */

/* The pattern of a job system: the main thread publishes a generation and
 * wakes all workers, each worker runs a short job and the last one to finish
 * wakes the main thread. */
#define WORKERS 3

static struct
{
    volatile LONG generation DECLSPEC_ALIGN(LINE);
    volatile LONG pending DECLSPEC_ALIGN(LINE);
    LONG timeouts;
    LONG sink;
} dispatch;

static void job( void )
{
    LONG i, x = 1;
    for (i = 0; i < 200; i++) x = x * 1103515245 + 12345;
    InterlockedAdd( &dispatch.sink, x & 1 );
}

static DWORD WINAPI dispatch_worker( void *arg )
{
    LONG seen = 0;

    (void)arg;
    for (;;)
    {
        seen = wait_change( &dispatch.generation, seen, &dispatch.timeouts );
        if (seen < 0) return 0;
        job();
        if (!InterlockedDecrement( &dispatch.pending )) WakeByAddressSingle( (void *)&dispatch.pending );
    }
}

static double run_dispatch( LONG rounds, LONG *timeouts )
{
    HANDLE threads[WORKERS];
    LONG i, pending;
    double start, ret;

    dispatch.generation = 0;
    dispatch.timeouts = 0;
    for (i = 0; i < WORKERS; i++) threads[i] = spawn( dispatch_worker, NULL );
    start = now_us();
    for (i = 1; i <= rounds; i++)
    {
        store( &dispatch.pending, WORKERS );
        store( &dispatch.generation, i );
        WakeByAddressAll( (void *)&dispatch.generation );
        while ((pending = load( &dispatch.pending ))) wait_change( &dispatch.pending, pending, &dispatch.timeouts );
    }
    ret = (now_us() - start) * 1000.0 / rounds;
    store( &dispatch.generation, -1 );
    WakeByAddressAll( (void *)&dispatch.generation );
    join( threads, WORKERS, "dispatch" );
    *timeouts = dispatch.timeouts;
    return ret;
}

/* The same with SRW locks and condition variables, as std::mutex and
 * std::condition_variable implement it. */
static struct
{
    SRWLOCK lock;
    CONDITION_VARIABLE work, done;
    LONG generation, pending, timeouts;
} cvd;

static DWORD WINAPI cv_dispatch_worker( void *arg )
{
    LONG seen = 0;

    (void)arg;
    for (;;)
    {
        AcquireSRWLockExclusive( &cvd.lock );
        while (cvd.generation == seen)
            if (!SleepConditionVariableSRW( &cvd.work, &cvd.lock, WAIT_MS, 0 ) && GetLastError() == ERROR_TIMEOUT)
                cvd.timeouts++;
        seen = cvd.generation;
        ReleaseSRWLockExclusive( &cvd.lock );
        if (seen < 0) return 0;
        job();
        AcquireSRWLockExclusive( &cvd.lock );
        if (!--cvd.pending) WakeConditionVariable( &cvd.done );
        ReleaseSRWLockExclusive( &cvd.lock );
    }
}

static double run_cv_dispatch( LONG rounds, LONG *timeouts )
{
    HANDLE threads[WORKERS];
    LONG i;
    double start, ret;

    InitializeSRWLock( &cvd.lock );
    InitializeConditionVariable( &cvd.work );
    InitializeConditionVariable( &cvd.done );
    cvd.generation = cvd.pending = cvd.timeouts = 0;
    for (i = 0; i < WORKERS; i++) threads[i] = spawn( cv_dispatch_worker, NULL );
    start = now_us();
    for (i = 1; i <= rounds; i++)
    {
        AcquireSRWLockExclusive( &cvd.lock );
        cvd.pending = WORKERS;
        cvd.generation = i;
        ReleaseSRWLockExclusive( &cvd.lock );
        WakeAllConditionVariable( &cvd.work );
        AcquireSRWLockExclusive( &cvd.lock );
        while (cvd.pending)
            if (!SleepConditionVariableSRW( &cvd.done, &cvd.lock, WAIT_MS, 0 ) && GetLastError() == ERROR_TIMEOUT)
                cvd.timeouts++;
        ReleaseSRWLockExclusive( &cvd.lock );
    }
    ret = (now_us() - start) * 1000.0 / rounds;
    AcquireSRWLockExclusive( &cvd.lock );
    cvd.generation = -1;
    ReleaseSRWLockExclusive( &cvd.lock );
    WakeAllConditionVariable( &cvd.work );
    join( threads, WORKERS, "condition variable dispatch" );
    *timeouts = cvd.timeouts;
    return ret;
}

/* ----------------------------------------------------- bounded queue (check) */

#define QUEUE_SIZE 16
#define PRODUCERS  4
#define CONSUMERS  4
#define ITEMS      50000   /* per producer */

static struct
{
    SRWLOCK lock;
    CONDITION_VARIABLE not_empty, not_full;
    ULONGLONG items[QUEUE_SIZE];
    unsigned int head, count;
    LONG consumed, timeouts;
    ULONGLONG sum;
} queue;

static DWORD WINAPI producer( void *arg )
{
    ULONGLONG id = (ULONG_PTR)arg, i;

    for (i = 0; i < ITEMS; i++)
    {
        AcquireSRWLockExclusive( &queue.lock );
        while (queue.count == QUEUE_SIZE)
            if (!SleepConditionVariableSRW( &queue.not_full, &queue.lock, WAIT_MS, 0 ) && GetLastError() == ERROR_TIMEOUT)
                queue.timeouts++;
        queue.items[(queue.head + queue.count++) % QUEUE_SIZE] = (id << 32) | i;
        ReleaseSRWLockExclusive( &queue.lock );
        WakeConditionVariable( &queue.not_empty );
    }
    return 0;
}

static DWORD WINAPI consumer( void *arg )
{
    (void)arg;
    for (;;)
    {
        AcquireSRWLockExclusive( &queue.lock );
        while (!queue.count && queue.consumed < PRODUCERS * ITEMS)
            if (!SleepConditionVariableSRW( &queue.not_empty, &queue.lock, WAIT_MS, 0 ) && GetLastError() == ERROR_TIMEOUT)
                queue.timeouts++;
        if (queue.consumed == PRODUCERS * ITEMS)
        {
            ReleaseSRWLockExclusive( &queue.lock );
            WakeAllConditionVariable( &queue.not_empty );
            return 0;
        }
        queue.sum += queue.items[queue.head];
        queue.head = (queue.head + 1) % QUEUE_SIZE;
        queue.count--;
        queue.consumed++;
        ReleaseSRWLockExclusive( &queue.lock );
        WakeConditionVariable( &queue.not_full );
    }
}

static void check_queue( void )
{
    HANDLE threads[PRODUCERS + CONSUMERS];
    ULONGLONG expect = 0, id, i;
    unsigned int n;

    InitializeSRWLock( &queue.lock );
    InitializeConditionVariable( &queue.not_empty );
    InitializeConditionVariable( &queue.not_full );
    for (n = 0; n < CONSUMERS; n++) threads[n] = spawn( consumer, NULL );
    for (n = 0; n < PRODUCERS; n++) threads[CONSUMERS + n] = spawn( producer, (void *)(ULONG_PTR)n );
    join( threads, PRODUCERS + CONSUMERS, "bounded queue" );
    for (id = 0; id < PRODUCERS; id++)
        for (i = 0; i < ITEMS; i++) expect += (id << 32) | i;
    result( queue.sum == expect && queue.consumed == PRODUCERS * ITEMS && !queue.timeouts,
            "SRW lock + condition variable bounded queue, 4 producers / 4 consumers",
            "%ld items, %ld lost wakeups", queue.consumed, queue.timeouts );
}

/* -------------------------------------------------------------- SRW locks */

#define SRW_THREADS 4

static struct
{
    SRWLOCK lock;
    LONG ops;
    unsigned int count, mirror;
    LONG torn;
} srw;

static DWORD WINAPI srw_thread( void *arg )
{
    unsigned int id = (ULONG_PTR)arg, last = 0;
    LONG i;

    for (i = 0; i < srw.ops; i++)
    {
        if ((i + id) & 1)
        {
            AcquireSRWLockExclusive( &srw.lock );
            srw.mirror = ++srw.count;
            ReleaseSRWLockExclusive( &srw.lock );
        }
        else
        {
            AcquireSRWLockShared( &srw.lock );
            if (srw.count != srw.mirror || srw.count < last) InterlockedIncrement( &srw.torn );
            last = srw.count;
            ReleaseSRWLockShared( &srw.lock );
        }
    }
    return 0;
}

static DWORD WINAPI srw_exclusive_thread( void *arg )
{
    LONG i;

    (void)arg;
    for (i = 0; i < srw.ops; i++)
    {
        AcquireSRWLockExclusive( &srw.lock );
        srw.mirror = ++srw.count;
        ReleaseSRWLockExclusive( &srw.lock );
    }
    return 0;
}

static double run_srw( LPTHREAD_START_ROUTINE proc, LONG ops )
{
    HANDLE threads[SRW_THREADS];
    unsigned int i;
    double start;

    InitializeSRWLock( &srw.lock );
    srw.ops = ops;
    srw.count = srw.mirror = 0;
    srw.torn = 0;
    start = now_us();
    for (i = 0; i < SRW_THREADS; i++) threads[i] = spawn( proc, (void *)(ULONG_PTR)i );
    join( threads, SRW_THREADS, "SRW lock" );
    return (now_us() - start) * 1000.0 / ((double)ops * SRW_THREADS);
}

/* ------------------------------------------------------------------ checks */

static void check_wait_sizes( void )
{
    ULONGLONG zero = 0, value;
    SIZE_T size;
    BOOL ok = TRUE;

    /* The values differ in the last byte of each width only. */
    for (size = 1; size <= sizeof(zero); size *= 2)
    {
        value = 1ull << (8 * (size - 1));
        if (!WaitOnAddress( &value, &zero, size, 100 )) ok = FALSE;
    }
    result( ok, "WaitOnAddress returns at once for a differing 1/2/4/8-byte value", NULL );
}

static void check_wait_timeout( void )
{
    LONG value = 0, cmp = 0;
    double start = now_us(), ms;
    BOOL ret = WaitOnAddress( &value, &cmp, sizeof(value), 20 );
    DWORD error = GetLastError();

    ms = (now_us() - start) / 1000;
    result( !ret && error == ERROR_TIMEOUT && ms >= 15 && ms < 1000, "WaitOnAddress times out",
            "ret %d, error %lu, %.1f ms", ret, error, ms );
}

static volatile LONG wake_word;
static LONG woken, wake_timeouts;

static DWORD WINAPI wake_waiter( void *arg )
{
    LONG cmp = 0;

    (void)arg;
    if (!WaitOnAddress( &wake_word, &cmp, sizeof(cmp), GUARD_MS )) InterlockedIncrement( &wake_timeouts );
    InterlockedIncrement( &woken );
    return 0;
}

static void check_wake_counts( void )
{
    HANDLE threads[4];
    LONG after_single;
    unsigned int i;

    for (i = 0; i < 4; i++) threads[i] = spawn( wake_waiter, NULL );
    Sleep( 200 );
    WakeByAddressSingle( (void *)&wake_word );
    Sleep( 200 );
    after_single = load( &woken );
    WakeByAddressAll( (void *)&wake_word );
    join( threads, 4, "WakeByAddress" );
    result( after_single == 1 && woken == 4 && !wake_timeouts, "WakeByAddressSingle wakes one waiter, WakeByAddressAll the rest",
            "%ld after single, %ld after all, %ld timeouts", after_single, woken, wake_timeouts );
}

static void check_pingpongs( void )
{
    static struct pingpong pp[8];
    LONG timeouts;

    run_pingpong( pp, 1, 100000, &timeouts );
    result( !timeouts, "WaitOnAddress ping-pong, 100000 round trips", "%ld lost wakeups", timeouts );
    run_pingpong( pp, 8, 20000, &timeouts );
    result( !timeouts, "WaitOnAddress ping-pong, 8 pairs x 20000 round trips", "%ld lost wakeups", timeouts );
}

static void check_event_pingpongs( void )
{
    LONG failed;

    run_evpingpong( 1, 50000, &failed );
    result( !failed, "Auto-reset event ping-pong, 50000 round trips", "%ld failed waits", failed );
    run_evpingpong( 4, 20000, &failed );
    result( !failed, "Auto-reset event ping-pong, 4 pairs x 20000 round trips", "%ld failed waits", failed );
}

static void check_dispatch( void )
{
    LONG timeouts;

    run_dispatch( 20000, &timeouts );
    result( !timeouts, "WaitOnAddress job dispatch to 3 workers, 20000 rounds", "%ld lost wakeups", timeouts );
    run_cv_dispatch( 20000, &timeouts );
    result( !timeouts, "Condition variable job dispatch to 3 workers, 20000 rounds", "%ld lost wakeups", timeouts );
}

static void check_srw( void )
{
    run_srw( srw_thread, 100000 );
    result( !srw.torn && srw.count == SRW_THREADS * 100000 / 2 && srw.mirror == srw.count,
            "SRW lock shared/exclusive mix, 4 threads", "count %u, torn reads %ld", srw.count, srw.torn );
}

static void check_event_reuse( void )
{
    unsigned int i;
    BOOL ok = TRUE;

    /* Closed events are reused by the event pool; each must start fresh. */
    for (i = 0; i < 256; i++)
    {
        BOOL manual = i & 1, initial = (i >> 1) & 1;
        HANDLE event = CreateEventW( NULL, manual, initial, NULL );
        LONG previous;
        HANDLE sem;

        if (!event) fatal( "CreateEventW" );
        ok &= WaitForSingleObject( event, 0 ) == (initial ? WAIT_OBJECT_0 : WAIT_TIMEOUT);
        ok &= SetEvent( event );
        ok &= WaitForSingleObject( event, 0 ) == WAIT_OBJECT_0;
        ok &= WaitForSingleObject( event, 0 ) == (manual ? WAIT_OBJECT_0 : WAIT_TIMEOUT);
        ok &= SetEvent( event );   /* leave it signaled for the next creation to clear */
        ok &= CloseHandle( event );

        sem = CreateSemaphoreW( NULL, initial, 2, NULL );
        if (!sem) fatal( "CreateSemaphoreW" );
        ok &= WaitForSingleObject( sem, 0 ) == (initial ? WAIT_OBJECT_0 : WAIT_TIMEOUT);
        ok &= ReleaseSemaphore( sem, 2, &previous ) && !previous;
        ok &= !ReleaseSemaphore( sem, 1, NULL ) && GetLastError() == ERROR_TOO_MANY_POSTS;
        ok &= WaitForSingleObject( sem, 0 ) == WAIT_OBJECT_0;
        ok &= CloseHandle( sem );
    }
    result( ok, "Reused events and semaphores start with the requested state", NULL );
}

static void check_closed_handles( void )
{
    HANDLE event = CreateEventW( NULL, FALSE, FALSE, NULL ), process = GetCurrentProcess(), copy;
    BOOL closed, again, dup;
    DWORD wait, error, dup_error;

    if (!event) fatal( "CreateEventW" );
    closed = CloseHandle( event );
    wait = WaitForSingleObject( event, 0 );
    error = GetLastError();
    again = CloseHandle( event );
    dup = DuplicateHandle( process, event, process, &copy, 0, FALSE, DUPLICATE_SAME_ACCESS );
    dup_error = GetLastError();
    if (dup) CloseHandle( copy );
    result( closed && wait == WAIT_FAILED && error == ERROR_INVALID_HANDLE && !again && !dup && dup_error == ERROR_INVALID_HANDLE,
            "A closed event handle is invalid", "wait %#lx error %lu, second close %d, duplicate %d error %lu",
            wait, error, again, dup, dup_error );
}

static void check_duplicate( void )
{
    HANDLE process = GetCurrentProcess(), alias, event = CreateEventW( NULL, FALSE, TRUE, NULL );
    BOOL ok;

    if (!event || !DuplicateHandle( process, event, process, &alias, 0, FALSE, DUPLICATE_SAME_ACCESS ))
        fatal( "DuplicateHandle" );
    CloseHandle( event );
    /* The duplicated object must not be handed out again while the alias lives. */
    event = CreateEventW( NULL, FALSE, FALSE, NULL );
    if (!event) fatal( "CreateEventW" );
    ok = WaitForSingleObject( alias, 0 ) == WAIT_OBJECT_0;
    ok &= SetEvent( event );
    ok &= WaitForSingleObject( alias, 2 ) == WAIT_TIMEOUT;
    ok &= WaitForSingleObject( event, 0 ) == WAIT_OBJECT_0;
    CloseHandle( alias );
    CloseHandle( event );
    result( ok, "A duplicated event is not reused while its duplicate is open", NULL );
}

/* kernelbase queries the current flags first unless the mask covers both, so
 * only a full mask reaches NtSetInformationObject() without NtQueryObject(). */
static const DWORD both_flags = HANDLE_FLAG_INHERIT | HANDLE_FLAG_PROTECT_FROM_CLOSE;

static void check_protect_from_close( DWORD mask, const char *name )
{
    HANDLE event = CreateEventW( NULL, TRUE, FALSE, NULL );
    DWORD flags = 0, wait;
    BOOL closed, info;

    if (!event) fatal( "CreateEventW" );
    if (!SetHandleInformation( event, mask, HANDLE_FLAG_PROTECT_FROM_CLOSE )) fatal( "SetHandleInformation" );
    closed = CloseHandle( event );
    info = GetHandleInformation( event, &flags );
    wait = WaitForSingleObject( event, 0 );
    result( !closed && info && (flags & HANDLE_FLAG_PROTECT_FROM_CLOSE) && wait == WAIT_TIMEOUT, name,
            "close %d, flags %#lx (query %d), wait %#lx", closed, flags, info, wait );
    if (info)
    {
        SetHandleInformation( event, both_flags, 0 );
        CloseHandle( event );
    }
}

static void check_inherit_flag( DWORD mask, const char *name )
{
    HANDLE event = CreateEventW( NULL, FALSE, FALSE, NULL ), next;
    DWORD flags = ~0u;
    BOOL info;

    if (!event) fatal( "CreateEventW" );
    if (!SetHandleInformation( event, mask, HANDLE_FLAG_INHERIT )) fatal( "SetHandleInformation" );
    CloseHandle( event );
    next = CreateEventW( NULL, FALSE, FALSE, NULL );
    if (!next) fatal( "CreateEventW" );
    info = GetHandleInformation( next, &flags );
    result( info && !flags, name, "flags %#lx", flags );
    if (info) SetHandleInformation( next, both_flags, 0 );
    CloseHandle( next );
}

static void CALLBACK apc( ULONG_PTR arg )
{
    ++*(LONG *)arg;
}

static void check_delays( void )
{
    delay_fn delay = (delay_fn)(void *)GetProcAddress( GetModuleHandleW( L"ntdll.dll" ), "NtDelayExecution" );
    systime_fn systime = (systime_fn)(void *)GetProcAddress( GetModuleHandleW( L"ntdll.dll" ), "NtQuerySystemTime" );
    LARGE_INTEGER timeout;
    LONG calls = 0, status;
    DWORD ex;
    double start, ms;

    if (!QueueUserAPC( apc, GetCurrentThread(), (ULONG_PTR)&calls )) fatal( "QueueUserAPC" );
    Sleep( 1 );
    result( !calls, "Sleep(1) does not run a queued APC", NULL );
    ex = SleepEx( 100, TRUE );
    result( ex == WAIT_IO_COMPLETION && calls == 1, "SleepEx(100, TRUE) runs a queued APC", "ret %lu calls %ld", ex, calls );
    ex = SleepEx( 1, TRUE );
    result( !ex, "SleepEx(1, TRUE) without APCs", "ret %lu", ex );

    timeout.QuadPart = 0;
    status = delay( FALSE, &timeout );
    result( !status || status == 0x40000024 /* STATUS_NO_YIELD_PERFORMED */, "NtDelayExecution with a zero timeout",
            "status %#lx", status );

    start = now_us();
    Sleep( 3 );
    ms = (now_us() - start) / 1000;
    result( ms >= 2.9 && ms < 100, "Sleep(3) lasts 3 ms", "%.2f ms", ms );

    systime( &timeout );
    timeout.QuadPart += 50000;  /* absolute, 5 ms from now */
    start = now_us();
    status = delay( FALSE, &timeout );
    ms = (now_us() - start) / 1000;
    result( !status && ms >= 4.5 && ms < 100, "NtDelayExecution with an absolute timeout", "status %#lx, %.2f ms", status, ms );
}

static void run_checks( void )
{
    check_wait_sizes();
    check_wait_timeout();
    check_wake_counts();
    check_pingpongs();
    check_event_pingpongs();
    check_dispatch();
    check_queue();
    check_srw();
    check_event_reuse();
    check_closed_handles();
    check_duplicate();
    check_protect_from_close( HANDLE_FLAG_PROTECT_FROM_CLOSE,
                              "CloseHandle refuses a protected handle (SetHandleInformation, one flag)" );
    check_protect_from_close( both_flags, "CloseHandle refuses a protected handle (SetHandleInformation, both flags)" );
    check_inherit_flag( HANDLE_FLAG_INHERIT, "A new event has no flags of a closed inheritable one (one flag)" );
    check_inherit_flag( both_flags, "A new event has no flags of a closed inheritable one (both flags)" );
    check_delays();
    printf( "%d checks failed\n", failures );
}

/* -------------------------------------------------------------- benchmarks */

/* Scales a run of `probe` operations to the target duration. */
static LONG scaled( double probe_ns_per_op, LONG lo, LONG hi )
{
    double n = target_us * 1000.0 / probe_ns_per_op;
    return n < lo ? lo : n > hi ? hi : (LONG)n;
}

static int compare_double( const void *a, const void *b )
{
    double x = *(const double *)a, y = *(const double *)b;
    return x < y ? -1 : x > y;
}

static volatile LONG spin_stop;

static DWORD WINAPI spinner( void *arg )
{
    (void)arg;
    while (!load( &spin_stop )) YieldProcessor();
    return 0;
}

/* Sleep(1) durations, optionally sharing the CPU with a busy thread. */
static void bench_sleep( const char *name, BOOL busy )
{
    enum { COUNT = 300 };
    static double times[COUNT];
    DWORD_PTR old_mask = 0;
    HANDLE thread = NULL;
    double sum = 0;
    unsigned int i;

    if (busy)
    {
        spin_stop = 0;
        thread = spawn( spinner, NULL );
        SetThreadAffinityMask( thread, 2 );
        old_mask = SetThreadAffinityMask( GetCurrentThread(), 2 );
        Sleep( 20 );
    }
    for (i = 0; i < COUNT; i++)
    {
        double start = now_us();
        Sleep( 1 );
        times[i] = now_us() - start;
        sum += times[i];
    }
    if (busy)
    {
        store( &spin_stop, 1 );
        join( &thread, 1, "spinner" );
        SetThreadAffinityMask( GetCurrentThread(), old_mask );
    }
    qsort( times, COUNT, sizeof(times[0]), compare_double );
    printf( "BENCH %s_mean %.1f us\nBENCH %s_p50 %.1f us\nBENCH %s_p99 %.1f us\n",
            name, sum / COUNT, name, times[COUNT / 2], name, times[COUNT * 99 / 100] );
    fflush( stdout );
}

static void run_benchmarks( void )
{
    static struct pingpong pp[8];
    LONG timeouts, n, i;
    double ns, start;

    ns = run_pingpong( pp, 1, 2000, &timeouts );
    bench( "waitonaddress_pingpong", run_pingpong( pp, 1, scaled( ns, 2000, 2000000 ), &timeouts ), "ns/roundtrip" );
    ns = run_pingpong( pp, 4, 2000, &timeouts );
    bench( "waitonaddress_pingpong_4pairs", run_pingpong( pp, 4, scaled( ns, 2000, 2000000 ), &timeouts ), "ns/roundtrip" );
    ns = run_cvpingpong( 2000, &timeouts );
    bench( "condvar_pingpong", run_cvpingpong( scaled( ns, 2000, 2000000 ), &timeouts ), "ns/roundtrip" );
    ns = run_evpingpong( 1, 2000, &timeouts );
    bench( "event_pingpong", run_evpingpong( 1, scaled( ns, 2000, 2000000 ), &timeouts ), "ns/roundtrip" );
    ns = run_evpingpong( 4, 2000, &timeouts );
    bench( "event_pingpong_4pairs", run_evpingpong( 4, scaled( ns, 2000, 2000000 ), &timeouts ), "ns/roundtrip" );
    ns = run_dispatch( 1000, &timeouts );
    bench( "waitonaddress_dispatch_3workers", run_dispatch( scaled( ns, 1000, 1000000 ), &timeouts ), "ns/round" );
    ns = run_cv_dispatch( 1000, &timeouts );
    bench( "condvar_dispatch_3workers", run_cv_dispatch( scaled( ns, 1000, 1000000 ), &timeouts ), "ns/round" );
    ns = run_srw( srw_exclusive_thread, 20000 );
    bench( "srw_exclusive_4threads", run_srw( srw_exclusive_thread, scaled( ns * SRW_THREADS, 20000, 20000000 ) ), "ns/op" );

    for (n = 20000, start = now_us(), i = 0; i < n; i++)
    {
        HANDLE event = CreateEventW( NULL, i & 1, FALSE, NULL );
        if (!event) fatal( "CreateEventW" );
        CloseHandle( event );
    }
    ns = (now_us() - start) * 1000.0 / n;
    for (n = scaled( ns, 20000, 20000000 ), start = now_us(), i = 0; i < n; i++)
    {
        HANDLE event = CreateEventW( NULL, i & 1, FALSE, NULL );
        if (!event) fatal( "CreateEventW" );
        CloseHandle( event );
    }
    bench( "create_close_event", (now_us() - start) * 1000.0 / n, "ns/pair" );

    {
        LONG value = 1, cmp = 0;
        for (n = 2000000, start = now_us(), i = 0; i < n; i++) WaitOnAddress( &value, &cmp, sizeof(value), 0 );
        bench( "waitonaddress_mismatch", (now_us() - start) * 1000.0 / n, "ns/op" );
        for (n = 2000000, start = now_us(), i = 0; i < n; i++) WakeByAddressSingle( &value );
        bench( "wake_without_waiters", (now_us() - start) * 1000.0 / n, "ns/op" );
    }
    for (n = 200000, start = now_us(), i = 0; i < n; i++) Sleep( 0 );
    bench( "sleep0", (now_us() - start) * 1000.0 / n, "ns/op" );
    bench_sleep( "sleep1", FALSE );
    bench_sleep( "sleep1_shared_cpu", TRUE );
}

int main( int argc, char **argv )
{
    QueryPerformanceFrequency( &frequency );
    if (argc >= 2 && !strcmp( argv[1], "check" ))
    {
        run_checks();
        return failures;
    }
    if (argc >= 2 && !strcmp( argv[1], "bench" ))
    {
        if (argc >= 3) target_us = atof( argv[2] ) * 1000;
        run_benchmarks();
        return 0;
    }
    fprintf( stderr, "usage: %s check | bench [ms]\n", argv[0] );
    return 2;
}
