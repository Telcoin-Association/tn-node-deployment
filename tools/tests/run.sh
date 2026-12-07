#!/usr/bin/env bash
# =============================================================================
# tools/tests/run.sh -- run the fixture tests under the bash that runs this file
#
#   bash tools/tests/run.sh                         # every tools/tests/*_test.sh
#   bash tools/tests/run.sh tools/tests/x_test.sh   # only the named files
#   docker run --rm -v "$PWD:/w" -w /w bash:3.2 bash tools/tests/run.sh
#
# Each test file runs as its own process under this bash ($BASH), with its
# standard input closed, so one test cannot leak state into the next. The files
# run TN_TEST_JOBS at a time (default: the number of processors), largest file
# first so the long ones do not end the run alone. A file's output goes to a
# log while it runs and is printed whole when it exits, between a line
# "== <file> (bash ...)" and a line "== <file>: exit <rc> (<seconds>s)", so the
# lines of two files never mix. The summary at the end lists the files in the
# order given. TN_TEST_SHARD=i/n runs only the i-th of n round-robin slices of
# the ordered list (i counts from 1), for a job matrix.
#
# Exit status: 0 when every file exits 0, 1 when any fails or no test file was
# found (or the shard holds none), 2 when a named file does not exist or
# TN_TEST_JOBS or TN_TEST_SHARD is malformed.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe; needs only rm, cat, sort, cut, wc, sleep
# and mktemp (BusyBox is enough).
# =============================================================================

set -u

dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
sh="${BASH:-bash}"

files=()
if [ $# -gt 0 ]; then
    for f in "$@"; do
        if [ ! -f "$f" ]; then
            printf 'run.sh: no such test file: %s\n' "$f" >&2
            exit 2
        fi
        files+=("$f")
    done
else
    for f in "$dir"/*_test.sh; do
        [ -f "$f" ] && files+=("$f")
    done
fi

if [ "${#files[@]}" -eq 0 ]; then
    printf 'run.sh: no test files found in %s\n' "$dir" >&2
    exit 1
fi

# --- how many files at a time --------------------------------------------------
jobs="${TN_TEST_JOBS:-}"
if [ -z "$jobs" ]; then
    jobs="$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null)"
    case "$jobs" in
        ''|*[!0-9]*|0*) jobs=2 ;;
    esac
fi
case "$jobs" in
    ''|*[!0-9]*|0*)
        printf 'run.sh: TN_TEST_JOBS must be a whole number above 0, not "%s"\n' "$jobs" >&2
        exit 2
        ;;
esac

# --- largest file first, then the shard ------------------------------------------
# One line per file: its byte count, a space, its path. sort -rn orders by the
# count; cut drops the count and that one space (a path may hold a space).
ordered=()
while IFS= read -r f; do
    [ -n "$f" ] && ordered+=("$f")
done < <(
    for f in "${files[@]}"; do
        printf '%s %s\n' "$(( $(wc -c < "$f") ))" "$f"
    done | sort -rn | cut -d' ' -f2-
)

shard="${TN_TEST_SHARD:-}"
if [ -n "$shard" ]; then
    si=""
    sn=""
    case "$shard" in
        [1-9]*/[1-9]*)
            si="${shard%%/*}"
            sn="${shard#*/}"
            ;;
    esac
    case "$si$sn" in
        ''|*[!0-9]*) si="" ;;
    esac
    if [ -z "$si" ] || [ "$si" -gt "$sn" ]; then
        printf 'run.sh: TN_TEST_SHARD must be i/n with 1 <= i <= n, not "%s"\n' "$shard" >&2
        exit 2
    fi
    picked=()
    k=0
    for f in "${ordered[@]}"; do
        [ $((k % sn)) -eq $((si - 1)) ] && picked+=("$f")
        k=$((k + 1))
    done
    if [ "${#picked[@]}" -eq 0 ]; then
        printf 'run.sh: shard %s holds no test file\n' "$shard" >&2
        exit 1
    fi
    ordered=("${picked[@]}")
fi
total="${#ordered[@]}"

# --- the pool ----------------------------------------------------------------
# $logdir/next holds the index of the next file to start. Workers take it under
# a lock, run the file with its output in $logdir/<index>.log, write the exit
# status to $logdir/<index>.rc, then print the log under the same lock so two
# files never interleave on the terminal. The lock is the file $logdir/lock,
# which the shell itself creates with noclobber set: bash opens it with O_EXCL,
# so one worker wins however many try at once. It must not rest on a tool's exit
# status: uutils mkdir 0.10.0 (Ubuntu 26.04) exits 0 in both of two processes
# that create one directory at the same moment.
logdir="$(mktemp -d "${TMPDIR:-/tmp}/tn_run.XXXXXX")" || {
    printf 'run.sh: mktemp failed\n' >&2
    exit 1
}
trap 'rm -rf "$logdir"' EXIT
printf '0\n' > "$logdir/next"
lock="$logdir/lock"

take_lock() {
    until ( set -o noclobber; : > "$lock" ) 2>/dev/null; do
        sleep 0.2 2>/dev/null || sleep 1
    done
}
drop_lock() {
    rm "$lock"
}

# run_one INDEX -- run ordered[INDEX] with its output in a log, record its exit
# status, then print the log whole between its header and exit lines.
run_one() {
    local i="$1" f name rc start
    f="${ordered[$i]}"
    name="${f#"$dir"/}"
    start=$SECONDS
    "$sh" "$f" > "$logdir/$i.log" 2>&1 < /dev/null
    rc=$?
    printf '%s\n' "$rc" > "$logdir/$i.rc"
    take_lock
    printf '\n== %s (bash %s)\n' "$name" "$BASH_VERSION"
    cat "$logdir/$i.log"
    printf '== %s: exit %s (%ss)\n' "$name" "$rc" "$((SECONDS - start))"
    drop_lock
}

# worker -- take the next index off the queue and run it, until none is left.
worker() {
    local i
    while :; do
        take_lock
        i="$(cat "$logdir/next")"
        printf '%s\n' "$((i + 1))" > "$logdir/next"
        drop_lock
        [ "$i" -lt "$total" ] || return 0
        run_one "$i"
    done
}

printf 'run.sh: %s test file(s), %s at a time (bash %s)\n' "$total" "$jobs" "$BASH_VERSION"
n=0
while [ "$n" -lt "$jobs" ]; do
    worker &
    n=$((n + 1))
done
wait

# --- the summary, in the order the files were given ---------------------------------
failed=0
printf '\n'
for f in "${files[@]}"; do
    i=0
    rc=""
    for g in "${ordered[@]}"; do
        if [ "$g" = "$f" ]; then
            rc="$(cat "$logdir/$i.rc" 2>/dev/null)"
            [ -n "$rc" ] || rc="?"
            break
        fi
        i=$((i + 1))
    done
    [ -n "$rc" ] || continue
    name="${f#"$dir"/}"
    printf '%-36s exit %s\n' "$name" "$rc"
    [ "$rc" = 0 ] || failed=$((failed + 1))
done
printf '%s test file(s), %s failed (bash %s)\n' "$total" "$failed" "$BASH_VERSION"
[ "$failed" -eq 0 ] || exit 1
exit 0
