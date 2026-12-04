#!/usr/bin/env bash
# shellcheck shell=bash
# =============================================================================
# tools/tests/lib.sh -- shared helpers for the fixture tests in tools/tests/
#
# Every tools/tests/*_test.sh sources this file at its top level, runs its
# checks, and calls finish last. tools/tests/run.sh runs them all under the bash
# that invokes it, so the same tests run under bash 5 and under bash 3.2.
#
#   check NAME EXPECTED ACTUAL       ACTUAL equals EXPECTED (diff on failure)
#   check_has NAME LINE TEXT         TEXT contains LINE as a whole line
#   check_lacks NAME STRING TEXT     STRING appears nowhere in TEXT
#   check_rc NAME EXPECTED ACTUAL    two exit codes are equal
#   skip NAME REASON                 record a check that cannot run here
#   tn_test_timeout_standin DIR      a timeout(1) for the build account (macOS)
#   finish                           print the counts; exit 1 on any failure
#
# check, check_has and check_lacks behave exactly like their namesakes in
# ui/tests/helper_test.sh. Each prints "ok    NAME" or "FAIL  NAME" plus detail
# and returns 0 or 1; a failure never stops the test.
#
# Sourcing lib/common.sh: run this line at the TOP LEVEL of the test, never
# inside a function (bash 3.2 makes a `readonly NAME=(...)` array that runs
# inside a function local to it, so fallback.sh's TN_LEGACY_NAMES would vanish):
#
#   eval "$(tn_test_source_common)"
#
# Set TN_ROOT_PREFIX before that line to point fallback.sh's probes at a fixture
# tree. common.sh turns on `set -e` and assigns SERVICE_USER and SERVICE_GROUP;
# the line turns -e back off (a failing check must not end the test), keeps a
# SERVICE_USER or SERVICE_GROUP the test set before it, and sets SERVICE_NAME to
# "telcoin" when it is unset. Source common.sh once per test: its readonly
# constants refuse a second assignment.
#
# TN_TEST_TMP is a private temp dir, removed on exit by the EXIT trap set here.
# A test that sets its own EXIT trap calls tn_test_cleanup from it.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and these files
# have no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

TN_TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TN_TEST_REPO="$(cd "${TN_TEST_DIR}/../.." && pwd)"

CHECKS=0
FAILS=0
SKIPS=0

# macOS sets TMPDIR with a trailing slash; strip it so no path holds "//".
# On macOS the test tree goes under /tmp, not $TMPDIR, unless TN_TEST_TMPDIR
# names a directory: gpg-agent keeps its sockets inside GNUPGHOME, and a Unix
# socket path is at most 104 bytes there. The throwaway homes the release
# checks make under this tree pass that limit below the 48-byte $TMPDIR, so
# the agent exits at once and each `gpg --import` waits 8 s for it (about 9 s
# per signed tag; 2 min per run of assemble_site_test and source_ref_test).
_tn_test_tmpdir="${TN_TEST_TMPDIR:-${TMPDIR:-/tmp}}"
if [ -z "${TN_TEST_TMPDIR:-}" ] && [ "$(uname -s 2>/dev/null)" = Darwin ]; then
    _tn_test_tmpdir=/tmp
fi
TN_TEST_TMP="$(mktemp -d "${_tn_test_tmpdir%/}/tn_test.XXXXXX")" || {
    echo "tools/tests/lib.sh: mktemp failed" >&2
    exit 1
}

# BSD userland (macOS): the scripts under test call GNU `stat -c FORMAT`,
# `mv -T` and `chmod MODE -- FILE`, which BSD stat, mv and chmod do not take.
# The shims below stand in for them only when the GNU form fails, so a Linux
# run (GNU or busybox) uses the real tools unchanged. They are exported, so a script a test runs with bash sees
# them too. Each finds the real tool on PATH when it is called (type -P), so a
# test's own stand-in earlier on PATH still runs; never `command stat`: bash
# 3.2 under set -e exits on a failing `command` even inside an if or ||.
#
#   stat [-L] -c FORMAT ARGS   runs stat [-L] -f FORMAT ARGS with the GNU
#       directives mapped to BSD ones: %a %Lp, %U %Su, %G %Sg, %s %z, %n %N,
#       %h %l, %y %Sm, %Y %m (%u %g %i are the same). %Lp holds the permission bits
#       only: setuid, setgid and sticky are not shown. Any other call passes
#       through unchanged.
#   mv -T|-fT ... DEST         runs mv without T; refused (rc 1) when DEST is
#       a directory, as GNU -T refuses it; a symlink DEST is replaced, not
#       followed.
#   chmod MODE -- FILE...      runs chmod -- MODE FILE... (BSD chmod stops
#       reading options at MODE, so a -- after it would name a file). Any
#       other call passes through unchanged.
if ! "$(type -P stat)" -c %u / >/dev/null 2>&1; then
    stat() {
        local lflag="" fmt real
        real="$(type -P stat)"
        if [[ "${1:-}" == -L ]]; then
            lflag=-L
            shift
        fi
        case "${1:-}" in
            -c)
                fmt="${2-}"
                shift
                [[ $# -eq 0 ]] || shift
                ;;
            -c?*)
                fmt="${1#-c}"
                shift
                ;;
            *)
                "$real" ${lflag:+"$lflag"} "$@"
                return
                ;;
        esac
        fmt="$(printf '%s' "$fmt" | sed -e 's/%a/%Lp/g' -e 's/%U/%Su/g' -e 's/%G/%Sg/g' \
            -e 's/%s/%z/g' -e 's/%n/%N/g' -e 's/%h/%l/g' -e 's/%y/%Sm/g' -e 's/%Y/%m/g')"
        "$real" ${lflag:+"$lflag"} -f "$fmt" "$@"
    }
    export -f stat
fi
: > "$TN_TEST_TMP/.mv-probe"
if ! "$(type -P mv)" -T "$TN_TEST_TMP/.mv-probe" "$TN_TEST_TMP/.mv-probe2" 2>/dev/null; then
    mv() {
        local a opts=1 tflag="" dest real
        local -a args
        real="$(type -P mv)"
        args=()
        for a in "$@"; do
            if [[ $opts == 1 ]]; then
                case "$a" in
                    --) opts=0 ;;
                    -T) tflag=1; continue ;;
                    -[!-]*T*) tflag=1; a="${a//T/}" ;;
                    -*) ;;
                    *) opts=0 ;;
                esac
            fi
            args+=("$a")
        done
        if [[ ${#args[@]} -eq 0 ]]; then
            "$real"
            return
        fi
        if [[ -n "$tflag" ]]; then
            dest="${args[${#args[@]}-1]}"
            if [[ -d "$dest" && ! -L "$dest" ]]; then
                printf 'mv: cannot overwrite directory %s\n' "$dest" >&2
                return 1
            fi
            if [[ -L "$dest" ]]; then
                rm -f -- "$dest" || return 1
            fi
        fi
        "$real" "${args[@]}"
    }
    export -f mv
fi
rm -f "$TN_TEST_TMP/.mv-probe" "$TN_TEST_TMP/.mv-probe2"
: > "$TN_TEST_TMP/.chmod-probe"
if ! "$(type -P chmod)" 0600 -- "$TN_TEST_TMP/.chmod-probe" 2>/dev/null; then
    chmod() {
        local real
        real="$(type -P chmod)"
        if [[ $# -ge 2 && "$1" != -* && "$2" == -- ]]; then
            "$real" -- "$1" "${@:3}"
            return
        fi
        "$real" "$@"
    }
    export -f chmod
fi
rm -f "$TN_TEST_TMP/.chmod-probe"

tn_test_cleanup() {
    if [[ -n "${TN_TEST_TMP:-}" && -d "$TN_TEST_TMP" ]]; then
        rm -rf "$TN_TEST_TMP"
    fi
}
trap tn_test_cleanup EXIT

# check <name> <expected> <actual>
check() {
    CHECKS=$((CHECKS + 1))
    if [[ "$2" == "$3" ]]; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      expected (<) vs actual (>):\n' "$1"
    printf '%s\n' "$2" > "$TN_TEST_TMP/expected"
    printf '%s\n' "$3" > "$TN_TEST_TMP/actual"
    diff "$TN_TEST_TMP/expected" "$TN_TEST_TMP/actual" | sed 's/^/      /'
    return 1
}

# check_has <name> <line> <text> -- <text> contains <line> as a whole line.
# A here-string, not a pipe: the sourced library sets pipefail, and a printf
# into a grep -q that has already matched fails on the closed pipe.
check_has() {
    CHECKS=$((CHECKS + 1))
    if grep -qxF -- "$2" <<< "$3"; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      missing line: %s\n      in:\n' "$1" "$2"
    printf '%s\n' "$3" | sed 's/^/        /'
    return 1
}

# check_lacks <name> <string> <text> -- <string> appears nowhere in <text>.
check_lacks() {
    CHECKS=$((CHECKS + 1))
    if ! grep -qF -- "$2" <<< "$3"; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      unexpected: %s\n      in:\n' "$1" "$2"
    printf '%s\n' "$3" | sed 's/^/        /'
    return 1
}

# check_rc <name> <expected-rc> <actual-rc>
check_rc() {
    CHECKS=$((CHECKS + 1))
    if [[ "$2" == "$3" ]]; then
        printf 'ok    %s\n' "$1"
        return 0
    fi
    FAILS=$((FAILS + 1))
    printf 'FAIL  %s\n      expected rc %s, got rc %s\n' "$1" "$2" "$3"
    return 1
}

# tn_test_timeout_standin DIR -- the build account runs the node binary under
# timeout(1) with PATH $TN_BUILD_HOME/.cargo/bin:/usr/local/bin:/usr/bin:/bin
# (tn_as_build_user). Where those system directories hold no timeout (macOS),
# write DIR/timeout (the test passes $TN_BUILD_HOME/.cargo/bin): it drops the
# duration and runs the command without a time limit. Elsewhere it does nothing.
tn_test_timeout_standin() {
    if [[ -n "$(PATH=/usr/local/bin:/usr/bin:/bin type -P timeout)" ]]; then
        return 0
    fi
    mkdir -p "$1" || return 1
    printf '#!/bin/sh\nshift\nexec "$@"\n' > "$1/timeout" || return 1
    chmod 0755 "$1/timeout"
}

# skip <name> <reason> -- a check this host cannot run (a missing tool, not root).
skip() {
    SKIPS=$((SKIPS + 1))
    printf 'SKIP  %s (%s)\n' "$1" "$2"
    return 0
}

# finish -- print "<n> checks, <f> failures, <s> skipped" and exit (1 on any failure).
finish() {
    printf '\n%s checks, %s failures, %s skipped\n' "$CHECKS" "$FAILS" "$SKIPS"
    if [[ $FAILS -ne 0 ]]; then
        exit 1
    fi
    exit 0
}

# tn_test_source_common -- print the commands that source lib/common.sh; the
# test runs them with eval at its top level (see the header for why).
tn_test_source_common() {
    printf '%s\n' "tn_test_pre_common; source $(printf '%q' "${TN_TEST_REPO}/lib/common.sh"); tn_test_post_common"
}

# tn_test_pre_common / tn_test_post_common -- the halves around that source line.
tn_test_pre_common() {
    : "${TN_ROOT_PREFIX:=}"
    _TN_TEST_SU_SET="${SERVICE_USER+1}"
    _TN_TEST_SU="${SERVICE_USER-}"
    _TN_TEST_SG_SET="${SERVICE_GROUP+1}"
    _TN_TEST_SG="${SERVICE_GROUP-}"
}
tn_test_post_common() {
    set +e
    # pipefail off too. Tests pipe a cat-based helper, or a printf of a long
    # string, into grep -q, head or an awk that exits on its first match.
    # When the reader exits before the producer's last write, the producer
    # dies with SIGPIPE (status 141) and pipefail reports the pipeline as
    # failed, so a check that passed reads as "no". BusyBox cat (the
    # bash:3.2 image) probes EOF with a second write, so it happens there on
    # most loaded runs. A test pipeline's status is its reader's.
    set +o pipefail
    if [[ -n "$_TN_TEST_SU_SET" ]]; then SERVICE_USER="$_TN_TEST_SU"; fi
    if [[ -n "$_TN_TEST_SG_SET" ]]; then SERVICE_GROUP="$_TN_TEST_SG"; fi
    SERVICE_USER="${SERVICE_USER:-telcoin}"
    SERVICE_GROUP="${SERVICE_GROUP:-telcoin}"
    SERVICE_NAME="${SERVICE_NAME:-telcoin}"
}
