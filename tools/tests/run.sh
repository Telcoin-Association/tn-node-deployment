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
# order given, then the sums of the files' own summary lines. TN_TEST_SHARD=i/n
# runs only the i-th of n round-robin slices of the ordered list (i counts from
# 1), for a job matrix.
#
# A file with the line "# run.sh: alone" (more text may follow after a space)
# among its first 40 lines runs alone: it starts only when every other file
# has finished, and the marked files then run one at a time, in the order of
# the run (a shard runs its own marked files after its own others). A test
# needs the mark when it creates, changes or removes something outside its own
# temporary directory that another test file also uses: as root in a
# container, several tests work on the real /opt/telcoin, /etc/telcoin,
# /run/telcoin and service accounts instead of a fixture root, and two of them
# side by side collide or skip a case.
#
# A file passes when it exits 0 and its output holds the line that finish in
# lib.sh prints ("<n> checks, <f> failures, <s> skipped"); a file that exits 0
# without it ran no check to the end and fails as "exit 0, no summary line".
#
# Exit status: 0 when every file passes, 1 when any fails or no test file was
# found (or the shard holds none), 2 when a named file does not exist or
# TN_TEST_JOBS or TN_TEST_SHARD is malformed. Under GitHub Actions
# (GITHUB_ACTIONS=true) each failing file also gets an ::error:: line after
# the summary, ten lines at most.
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

# --- the files that run alone, after the others ------------------------------
# alone FILE -- 0 when one of FILE's first 40 lines is the marker line.
alone() {
    local line n=0
    while [ "$n" -lt 40 ] && IFS= read -r line; do
        case "$line" in
            '# run.sh: alone' | '# run.sh: alone '*) return 0 ;;
        esac
        n=$((n + 1))
    done < "$1"
    return 1
}
free=()
solo=()
for f in "${ordered[@]}"; do
    if alone "$f"; then
        solo+=("$f")
    else
        free+=("$f")
    fi
done
# ${a[@]+"${a[@]}"}: bash 3.2 under set -u calls an empty "${a[@]}" unbound.
ordered=(${free[@]+"${free[@]}"} ${solo[@]+"${solo[@]}"})
total="${#ordered[@]}"
nfree="${#free[@]}"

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

# The summary line finish prints in lib.sh.
sumre='^([0-9]+) checks, ([0-9]+) failures, ([0-9]+) skipped$'

# run_one INDEX -- run ordered[INDEX] with its output in a log, record its exit
# status ("0, no summary line" for an exit 0 without the summary line) and the
# numbers of its last summary line, then print the log whole between its
# header and exit lines.
run_one() {
    local i="$1" f name rc start line sum=""
    f="${ordered[$i]}"
    name="${f#"$dir"/}"
    start=$SECONDS
    "$sh" "$f" > "$logdir/$i.log" 2>&1 < /dev/null
    rc=$?
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ $line =~ $sumre ]]; then
            sum="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
        fi
    done < "$logdir/$i.log"
    [ "$rc" != 0 ] || [ -n "$sum" ] || rc="0, no summary line"
    printf '%s\n' "$sum" > "$logdir/$i.sum"
    printf '%s\n' "$rc" > "$logdir/$i.rc"
    take_lock
    printf '\n== %s (bash %s)\n' "$name" "$BASH_VERSION"
    cat "$logdir/$i.log"
    printf '== %s: exit %s (%ss)\n' "$name" "$rc" "$((SECONDS - start))"
    drop_lock
}

# worker -- take the next index off the queue and run it, until none of the
# files that do not run alone is left.
worker() {
    local i
    while :; do
        take_lock
        i="$(cat "$logdir/next")"
        printf '%s\n' "$((i + 1))" > "$logdir/next"
        drop_lock
        [ "$i" -lt "$nfree" ] || return 0
        run_one "$i"
    done
}

printf 'run.sh: %s test file(s), %s at a time (bash %s)\n' "$total" "$jobs" "$BASH_VERSION"
[ "${#solo[@]}" -eq 0 ] || printf 'run.sh: %s of them run alone, one at a time, after the others\n' "${#solo[@]}"
n=0
while [ "$n" -lt "$jobs" ]; do
    worker &
    n=$((n + 1))
done
wait
i="$nfree"
while [ "$i" -lt "$total" ]; do
    run_one "$i"
    i=$((i + 1))
done

# esc TEXT -- TEXT with the escapes the message of a workflow command needs.
esc() {
    local s="$1" p='%'
    s="${s//$p/%25}"
    s="${s//$'\r'/%0D}"
    s="${s//$'\n'/%0A}"
    printf '%s' "$s"
}

# annotate INDEX RC -- one ::error:: line for the failing file ordered[INDEX]:
# its name and exit status, then its first ten FAIL lines, or its last line
# when it printed no FAIL line.
annotate() {
    local i="$1" rc="$2" line last="" msg="" n=0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "FAIL  "*)
                n=$((n + 1))
                [ "$n" -le 10 ] && msg="$msg"$'\n'"$line"
                ;;
        esac
        [ -n "$line" ] && last="$line"
    done 2>/dev/null < "$logdir/$i.log"
    if [ "$n" -gt 10 ]; then
        msg="$msg"$'\n'"and $((n - 10)) more FAIL lines"
    elif [ "$n" -eq 0 ]; then
        msg=$'\n'"no FAIL line; the last line: ${last:-none}"
    fi
    printf '::error title=fixture test failed::%s\n' "$(esc "${ordered[$i]#"$dir"/}: exit $rc$msg")"
}

# --- the summary, in the order the files were given ---------------------------------
failed=0
fail_ix=()
fail_rc=()
n_checks=0
n_fails=0
n_skips=0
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
    if [ "$rc" != 0 ]; then
        failed=$((failed + 1))
        fail_ix+=("$i")
        fail_rc+=("$rc")
    fi
    read -r c fl s 2>/dev/null < "$logdir/$i.sum" || c=""
    if [ -n "$c" ]; then
        n_checks=$((n_checks + c))
        n_fails=$((n_fails + fl))
        n_skips=$((n_skips + s))
    fi
done
printf 'all files: %s checks, %s failures, %s skipped\n' "$n_checks" "$n_fails" "$n_skips"
printf '%s test file(s), %s failed (bash %s)\n' "$total" "$failed" "$BASH_VERSION"

# Under GitHub Actions (GITHUB_ACTIONS=true; the docker jobs pass it in) each
# failing file also gets an ::error:: line, which the run's summary page shows
# without the log. GitHub shows ten error annotations per step, so there are
# ten lines at most: past ten failing files, the first nine get one each and
# the tenth names the others.
if [ "${GITHUB_ACTIONS:-}" = true ] && [ "$failed" -gt 0 ]; then
    k=0
    rest=""
    while [ "$k" -lt "$failed" ]; do
        if [ "$failed" -le 10 ] || [ "$k" -lt 9 ]; then
            annotate "${fail_ix[$k]}" "${fail_rc[$k]}"
        else
            rest="$rest ${ordered[${fail_ix[$k]}]#"$dir"/} (exit ${fail_rc[$k]})"
        fi
        k=$((k + 1))
    done
    [ -z "$rest" ] || printf '::error title=fixture test failed::%s\n' "$(esc "$((failed - 9)) more failing files:$rest")"
fi
[ "$failed" -eq 0 ] || exit 1
exit 0
