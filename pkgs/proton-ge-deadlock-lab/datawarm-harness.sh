#!/usr/bin/env bash
# Native tests of the data warmer (patch 0005). See hosts/horizon/deadlock.md.
#   datawarm-harness.sh replica            fixed-list replica, 63 trials (~10 s)
#   datawarm-harness.sh ab [rounds] [seconds] [KiB per cluster]
#                                          patched codewarm.c, off vs on, interleaved
# Builds into $DATAWARM_DIR (default ~/.cache/deadlock-lab-probe/datawarm).
# Run on an otherwise idle machine; the replay uses CPU 2, the warmers 4-11.
set -euo pipefail
lab=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$lab/../.." && pwd)
work=${DATAWARM_DIR:-$HOME/.cache/deadlock-lab-probe/datawarm}
mkdir -p "$work"
src=$(mktemp -d)
trap 'rm -rf "$src"' EXIT

# codewarm.c exactly as patches 0004 and 0005 leave it, with stub Wine headers
(cd "$src" && git apply --include=dlls/ntdll/unix/codewarm.c "$lab"/patches/0004-*.patch &&
    git apply "$lab"/patches/0005-*.patch)
inc=$src/dlls/ntdll/unix
: > "$inc/config.h"
: > "$inc/ntstatus.h"
cat > "$inc/windef.h" <<'EOF'
typedef int BOOL;
typedef unsigned short WCHAR;
#define TRUE 1
#define FALSE 0
EOF
cat > "$inc/winternl.h" <<'EOF'
typedef struct { unsigned short Length, MaximumLength; WCHAR *Buffer; } UNICODE_STRING;
typedef struct { UNICODE_STRING ImagePathName; } RTL_USER_PROCESS_PARAMETERS;
typedef struct { RTL_USER_PROCESS_PARAMETERS *ProcessParameters; } PEB;
EOF
cat > "$inc/unix_private.h" <<'EOF'
extern PEB *peb;
extern void codewarm_init(void);
EOF
xz -dc "$lab/datawarm-trace.bin.xz" > "$work/trace.bin"
# the system gcc lacks Scrt1.o on NixOS; use the flake's
nix shell --inputs-from "$repo" nixpkgs#gcc --command sh -c "
    gcc -O2 -Wall -Wextra -Wno-unused-parameter -mclflushopt -pthread -I'$inc' \
        -o '$work/harness' '$lab/datawarm-harness.c' &&
    gcc -O3 -march=x86-64-v3 -mclflushopt -pthread -Wall -Wextra \
        -o '$work/replica' '$lab/datawarm-replica.c'"

median() { sort -n | awk '{ v[NR] = $1 } END { if (NR) print v[int((NR + 1) / 2)] }'; }

case ${1:-ab} in
replica)
    "$work/replica" "$work/trace.bin" 3 6 | tee "$work/replica.txt"
    # paired per round: prefetcht1 (1) vs off (0) and vs its decoy (-1)
    awk '{ wall[$1, $2] = $4 } $1 > max { max = $1 }
         END { for (r = 0; r <= max; r++)
                   printf "round %d: off %.2f, decoy %.2f, prefetcht1 %.2f ns per access\n",
                          r, wall[r, 0], wall[r, -1], wall[r, 1] }' "$work/replica.txt"
    ;;
ab)
    rounds=${2:-2} seconds=${3:-40} kib=${4:-3072}
    for r in $(seq "$rounds"); do
        for mode in $(printf 'off\non\n' | shuf); do
            out=$work/ab-$r-$mode.txt
            if [ "$mode" = on ]; then
                WINE_DATA_WARM=bench.exe@4-7:$kib,8-11:$kib WINE_DATA_WARM_LOG=1 \
                    "$work/harness" "$work/trace.bin" "$seconds" > "$out" 2>&1
            else
                "$work/harness" "$work/trace.bin" "$seconds" > "$out" 2>&1
            fi
            printf '%s %-3s %s ns per access after 10 s; %s\n' "$r" "$mode" \
                "$(awk '$1 == "t" && $2 > 10 { print $3 }' "$out" | median)" \
                "$(grep -h 'AnonHugePages' "$out" | tr -s ' ')"
        done
    done
    ;;
*)
    sed -n '2,7p' "$0"
    exit 2
    ;;
esac
