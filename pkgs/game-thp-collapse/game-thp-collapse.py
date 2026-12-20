"""Collapse Steam games' heap memory into 2 MiB transparent huge pages.

THP is enabled system-wide, but on a long-running, fragmented system most game
memory faults in as 4 KiB pages (defrag=defer+madvise skips compaction for
non-madvised memory) and khugepaged merges it far too slowly. This daemon finds
processes in Steam app scopes and asks the kernel to collapse their populated,
not-yet-huge memory with process_madvise(MADV_COLLAPSE). Game memory contents
are never read or written.

Chunks are only collapsed when at least --min-present of their 4 KiB pages are
already populated, so sparse reservations do not grow into full huge pages.
With --hot-first, prioritize chunks with sampled main-thread load TLB misses.
"""

import argparse
from collections import Counter
import ctypes
import errno
import fcntl
from itertools import islice
import mmap
import os
import signal
import struct
import time

HUGE = 2 << 20
PAGE = 4096
MADV_COLLAPSE = 25
SYS_PIDFD_OPEN = 434
SYS_PROCESS_MADVISE = 440
# PAGEMAP_SCAN (Linux 6.7+): _IOWR('f', 16, struct pm_scan_arg) with a 96-byte argument.
PAGEMAP_SCAN = 0xC0606610
PAGE_IS_PRESENT = 1 << 3
PAGE_IS_HUGE = 1 << 6
REGION = struct.Struct("QQQ")

# Panther Lake P-core MEM_INST_RETIRED.STLB_MISS_LOADS (PEBS).
SYS_PERF_EVENT_OPEN = 298
STLB_MISS_LOADS = 0x11D0
HOT_CHUNKS = 64

libc = ctypes.CDLL(None, use_errno=True)


class IoVec(ctypes.Structure):
    _fields_ = [("base", ctypes.c_void_p), ("len", ctypes.c_size_t)]


def read(path):
    with open(path) as f:
        return f.read()


def steam_game_pids(min_anon_kb):
    """Processes in a Steam app scope with at least min_anon_kb of anonymous memory."""
    found = []
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        try:
            cgroup = read(f"/proc/{name}/cgroup").strip()
            if "/app-steam-app" not in cgroup or not cgroup.endswith(".scope"):
                continue
            for line in read(f"/proc/{name}/smaps_rollup").splitlines():
                if line.startswith("Anonymous:"):
                    if int(line.split()[1]) >= min_anon_kb:
                        found.append(int(name))
                    break
        except OSError:
            continue
    return found


def collapsible_vmas(pid):
    """THP-eligible private writable anonymous VMAs with memory not yet in huge pages."""
    vmas, cur = [], None
    with open(f"/proc/{pid}/smaps") as f:
        for line in f:
            head = line.split(None, 1)[0]
            if "-" in head and not head.endswith(":"):
                lo, hi = (int(v, 16) for v in head.split("-"))
                cur = {"lo": lo, "hi": hi, "perm": line.split()[1]}
                vmas.append(cur)
            elif cur is not None:
                key, _, val = line.partition(":")
                if key in ("Anonymous", "AnonHugePages", "THPeligible"):
                    cur[key] = int(val.split()[0])
    out = []
    for v in vmas:
        gap_kb = v.get("Anonymous", 0) - v.get("AnonHugePages", 0)
        if v.get("THPeligible") == 1 and v["perm"].startswith("rw") and v["perm"].endswith("p") and gap_kb * 1024 >= HUGE:
            out.append((gap_kb, v["lo"], v["hi"]))
    out.sort(reverse=True)
    return out


def small_page_counts(pagemap_fd, lo, hi):
    """Populated 4 KiB (non-huge) pages per 2 MiB-aligned chunk start, via PAGEMAP_SCAN."""
    counts = {}
    vec_len = 512
    vec = ctypes.create_string_buffer(REGION.size * vec_len)
    start = lo
    while start < hi:
        arg = struct.pack(
            "12Q", 96, 0, start, hi, 0, ctypes.addressof(vec), vec_len, 0,
            0, PAGE_IS_PRESENT, 0, PAGE_IS_PRESENT | PAGE_IS_HUGE,
        )
        buf = ctypes.create_string_buffer(arg, 96)
        n = fcntl.ioctl(pagemap_fd, PAGEMAP_SCAN, buf, True)
        walk_end = struct.unpack_from("Q", buf, 32)[0]
        for i in range(n):
            r_lo, r_hi, cats = REGION.unpack_from(vec, i * REGION.size)
            if cats & PAGE_IS_HUGE:
                continue
            addr = r_lo
            while addr < r_hi:
                chunk = addr & ~(HUGE - 1)
                step = min(r_hi, chunk + HUGE) - addr
                counts[chunk] = counts.get(chunk, 0) + step // PAGE
                addr += step
        if walk_end <= start:
            break
        start = walk_end
    return counts


def core_pmu():
    """Raw event IDs are model-specific; never substitute the E-core or generic PMU."""
    path = "/sys/bus/event_source/devices/cpu_core"
    try:
        if os.uname().machine == "x86_64" and read(f"{path}/caps/pmu_name").strip() == "pantherlake_hybrid":
            return int(read(f"{path}/type"))
    except (OSError, ValueError):
        pass
    return None


def chunk_heat(ring):
    """Count sampled 4 KiB load misses by aligned 2 MiB virtual address."""
    heat = Counter()
    # One disabled snapshot of a writable, non-overwriting perf ring. With
    # data_tail left at zero, records cannot wrap even if the buffer fills.
    end = PAGE + struct.unpack_from("Q", ring, 1024)[0]  # perf_event_mmap_page.data_head
    pos = PAGE
    while pos + 8 <= end <= len(ring):
        kind, _, size = struct.unpack_from("IHH", ring, pos)
        if size < 8 or pos + size > end:
            break
        if kind == 9 and size == 24:  # PERF_RECORD_SAMPLE: ADDR, DATA_PAGE_SIZE
            addr, page_size = struct.unpack_from("QQ", ring, pos + 8)
            if addr and page_size == PAGE:
                heat[addr & ~(HUGE - 1)] += 1
        pos += size
    return heat


def sample_heat(pid, pmu):
    # perf_event_attr v0: disabled, user space only, precise_ip=2. No
    # inheritance: pid is the process leader, not the daemon's current CPU.
    flags = 1 | (1 << 5) | (1 << 6) | (2 << 15)
    sample_type = (1 << 3) | (1 << 22)  # ADDR | DATA_PAGE_SIZE
    attr = struct.pack("II5Q16x", pmu, 64, STLB_MISS_LOADS, 1361, sample_type, 0, flags)
    fd = libc.syscall(SYS_PERF_EVENT_OPEN, attr, pid, -1, -1, 8)  # PERF_FLAG_FD_CLOEXEC
    if fd < 0:
        err = ctypes.get_errno()
        raise OSError(err, f"perf_event_open: {os.strerror(err)}")
    try:
        with mmap.mmap(fd, PAGE + 256 * 1024) as ring:
            fcntl.ioctl(fd, 0x2400, 0)  # PERF_EVENT_IOC_ENABLE
            time.sleep(2)
            fcntl.ioctl(fd, 0x2401, 0)  # PERF_EVENT_IOC_DISABLE
            return chunk_heat(ring)
    finally:
        os.close(fd)


def eligible_chunks(pid, pagemap, min_present, failed):
    """Keep the original gap-then-density order for ties and unsampled passes."""
    for _, lo, hi in collapsible_vmas(pid):
        first = (lo + HUGE - 1) & ~(HUGE - 1)
        last = hi & ~(HUGE - 1)
        if first >= last:
            continue
        counts = small_page_counts(pagemap, first, last)
        for chunk in sorted(counts, key=counts.get, reverse=True):
            if counts[chunk] >= min_present and chunk not in failed:
                yield chunk


def select_chunks(chunks, heat, budget):
    # Rank across VMAs, not just within the largest gap. Samples are hints:
    # only a match in the fresh pagemap scan justifies a smaller pass.
    if heat:
        chunks = sorted(chunks, key=lambda addr: heat.get(addr, 0), reverse=True)
        if chunks and chunks[0] in heat:
            budget = min(budget, HOT_CHUNKS)
    return islice(chunks, budget)


def collapse_pid(pid, budget_chunks, min_present, dry_run, failed, pmu):
    attempted, ok, hot, errors = 0, 0, 0, {}
    heat = {}
    pidfd = -1
    pagemap = os.open(f"/proc/{pid}/pagemap", os.O_RDONLY)
    try:
        if not dry_run:
            pidfd = libc.syscall(SYS_PIDFD_OPEN, pid, 0)
            if pidfd < 0:
                raise OSError(ctypes.get_errno(), "pidfd_open")
        if pmu is not None:
            try:
                heat = sample_heat(pid, pmu)
            except OSError as e:
                print(f"pid {pid}: TLB sampling unavailable: {e}", flush=True)
        chunks = eligible_chunks(pid, pagemap, min_present, failed)
        for chunk in select_chunks(chunks, heat, budget_chunks):
            attempted += 1
            hot += chunk in heat
            if dry_run:
                ok += 1
                continue
            iov = IoVec(chunk, HUGE)
            if libc.syscall(SYS_PROCESS_MADVISE, pidfd, ctypes.byref(iov), 1, MADV_COLLAPSE, 0) == HUGE:
                ok += 1
                continue
            err = ctypes.get_errno()
            name = errno.errorcode.get(err, str(err))
            errors[name] = errors.get(name, 0) + 1
            if err == errno.ESRCH:
                break
            if err == errno.EINVAL:
                failed.add(chunk)
    finally:
        os.close(pagemap)
        if pidfd >= 0:
            os.close(pidfd)
    return attempted, ok, errors, hot


def compact():
    try:
        with open("/proc/sys/vm/compact_memory", "w") as f:
            f.write("1")
    except OSError as e:
        print(f"compaction failed: {e}", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--interval", type=float, default=30, help="seconds between passes")
    ap.add_argument("--budget-mb", type=int, default=1024, help="max memory to collapse per pass")
    ap.add_argument("--min-anon-mb", type=int, default=256, help="ignore processes with less anonymous memory")
    ap.add_argument("--min-present", type=int, default=256, help="min populated 4 KiB pages (of 512) per chunk")
    ap.add_argument("--hot-first", action="store_true", help="sample P-core load TLB misses for 2 s; cap matched passes at 128 MiB per process")
    ap.add_argument("--dry-run", action="store_true", help="report what would be collapsed; change nothing")
    ap.add_argument("--once", action="store_true", help="run a single pass and exit")
    args = ap.parse_args()

    signal.signal(signal.SIGTERM, lambda *_: exit(0))
    budget = max(1, (args.budget_mb << 20) // HUGE)
    pmu = core_pmu() if args.hot_first else None
    if args.hot_first and pmu is None:
        print("Panther Lake P-core PMU unavailable; using gap order", flush=True)
    failed = {}
    if not args.dry_run:
        compact()
    while True:
        started = time.monotonic()
        live = set(steam_game_pids(args.min_anon_mb << 10))
        for pid in list(failed):
            if pid not in live:
                del failed[pid]
        remaining = budget
        for pid in sorted(live):
            try:
                attempted, ok, errors, hot = collapse_pid(pid, remaining, args.min_present, args.dry_run, failed.setdefault(pid, set()), pmu)
            except OSError as e:
                print(f"pid {pid}: {e}", flush=True)
                continue
            remaining -= attempted
            if attempted:
                verb = "would collapse" if args.dry_run else "collapsed"
                policy = f"hot-first ({hot} sampled)" if hot else "gap order"
                print(f"pid {pid}: {verb} {ok}/{attempted} chunks ({ok * 2} MiB) in {time.monotonic() - started:.2f}s, "
                      f"{policy}, errors {errors or 'none'}", flush=True)
            if remaining <= 0:
                break
        if args.once:
            return
        time.sleep(max(1.0, args.interval - (time.monotonic() - started)))


if __name__ == "__main__":
    main()
