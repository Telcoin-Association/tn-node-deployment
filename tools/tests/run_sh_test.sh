#!/usr/bin/env bash
# =============================================================================
# tools/tests/run_sh_test.sh -- the fixture runner tools/tests/run.sh
#
#   bash tools/tests/run_sh_test.sh
#
# Runs run.sh on small test files written under TN_TEST_TMP and checks: the
# exit status and summary for passing and failing files, the ::error:: lines
# for failing files under GitHub Actions (ten at most), that a file's lines
# print as one block when files run side by side, largest file first, the
# TN_TEST_SHARD slices, that a file marked "# run.sh: alone" runs after the
# others and with no other file, closed standard input, the rc 2 refusals, that
# the lock holds under a mkdir that exits 0 in two processes at once (uutils),
# and that the runner leaves no tn_run.* directory behind. bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

RUN="$TN_TEST_REPO/tools/tests/run.sh"
# The annotation cases set GITHUB_ACTIONS themselves; every other case runs
# without it, also inside a GitHub job.
unset GITHUB_ACTIONS
T="$TN_TEST_TMP"
D="$T/t"
mkdir -p "$D"

# Each file prints five lines, 0.1 s apart, then exits with the given status;
# a file that exits 0 ends with the summary line of lib.sh's finish first.
# big_test.sh carries a long comment so it sorts first by size.
mk() {
    local name="$1" tag="$2" rc="$3" pad="${4:-}"
    {
        printf '#!/usr/bin/env bash\n%s\n' "$pad"
        printf 'for i in 1 2 3 4 5; do printf "%%s%%s\\n" "%s" "$i"; sleep 0.1; done\n' "$tag"
        [ "$rc" != 0 ] || printf 'echo "5 checks, 0 failures, 0 skipped"\n'
        printf 'exit %s\n' "$rc"
    } > "$D/$name"
}
mk a_test.sh a 0
mk b_test.sh b 0 "# a little longer than a_test.sh"
mk big_test.sh big 0 "# $(printf '%0400d' 0)"
mk fail_test.sh f 3
printf '#!/usr/bin/env bash\nread -r line; printf "read rc=%%s\\n" "$?"\necho "0 checks, 0 failures, 0 skipped"\n' > "$D/stdin_test.sh"

# block FILE TEXT -- the lines TEXT holds between FILE's header and exit lines.
block() {
    printf '%s\n' "$2" | awk -v f="$1" '
        index($0, "== " f " (bash ") == 1 { s = 1; next }
        index($0, "== " f ": exit ") == 1 { s = 0 }
        s { out = out $0 " " }
        END { sub(/ $/, "", out); print out }'
}
# headers TEXT -- the file names of the header lines, in print order.
headers() {
    printf '%s\n' "$1" | awk '/^== .* \(bash / { sub(/^== /, ""); sub(/ \(bash .*$/, ""); out = out $0 " " } END { sub(/ $/, "", out); print out }'
}
# has_prefix PREFIX TEXT -- 1 when a line of TEXT starts with PREFIX, else 0.
has_prefix() {
    printf '%s\n' "$2" | awk -v p="$1" 'index($0, p) == 1 { n++ } END { print n + 0 }'
}
tn_run_dirs() {
    ls -d "${TMPDIR:-/tmp}"/tn_run.* 2>/dev/null | wc -l | tr -d ' '
}

before="$(tn_run_dirs)"

# --- two passing files side by side ---------------------------------------
rc=0
OUT="$(TN_TEST_JOBS=2 "$BASH" "$RUN" "$D/a_test.sh" "$D/b_test.sh" 2>&1)" || rc=$?
check_rc "two passing files: rc 0" 0 "$rc"
check_has "two passing files: start line" "run.sh: 2 test file(s), 2 at a time (bash $BASH_VERSION)" "$OUT"
check "two passing files: a's lines form one block" "a1 a2 a3 a4 a5 5 checks, 0 failures, 0 skipped" "$(block "$D/a_test.sh" "$OUT")"
check "two passing files: b's lines form one block" "b1 b2 b3 b4 b5 5 checks, 0 failures, 0 skipped" "$(block "$D/b_test.sh" "$OUT")"
check "two passing files: a's exit line" 1 "$(has_prefix "== $D/a_test.sh: exit 0 (" "$OUT")"
check "two passing files: b's exit line" 1 "$(has_prefix "== $D/b_test.sh: exit 0 (" "$OUT")"
check_has "two passing files: summary line a" "$(printf '%-36s exit 0' "$D/a_test.sh")" "$OUT"
check_has "two passing files: summary line b" "$(printf '%-36s exit 0' "$D/b_test.sh")" "$OUT"
check_has "two passing files: final line" "2 test file(s), 0 failed (bash $BASH_VERSION)" "$OUT"

# --- a failing file -----------------------------------------------------------
rc=0
OUT="$(TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/a_test.sh" "$D/fail_test.sh" 2>&1)" || rc=$?
check_rc "failing file: rc 1" 1 "$rc"
check "failing file: its exit line" 1 "$(has_prefix "== $D/fail_test.sh: exit 3 (" "$OUT")"
check_has "failing file: summary line" "$(printf '%-36s exit 3' "$D/fail_test.sh")" "$OUT"
check_has "failing file: final line" "2 test file(s), 1 failed (bash $BASH_VERSION)" "$OUT"

# --- a file that exits 0 without its summary line, and the sums ---------------
printf '#!/usr/bin/env bash\necho "nothing checked"\nexit 0\n' > "$D/silent_test.sh"
printf '#!/usr/bin/env bash\nprintf "\\n3 checks, 1 failures, 2 skipped\\n"\nexit 1\n' > "$D/three_test.sh"
rc=0
OUT="$(TN_TEST_JOBS=2 "$BASH" "$RUN" "$D/a_test.sh" "$D/silent_test.sh" "$D/three_test.sh" 2>&1)" || rc=$?
check_rc "silent file: rc 1" 1 "$rc"
check "silent file: its exit line says so" 1 "$(has_prefix "== $D/silent_test.sh: exit 0, no summary line (" "$OUT")"
check_has "silent file: named in the summary" "$(printf '%-36s exit 0, no summary line' "$D/silent_test.sh")" "$OUT"
check "silent file: the sums of the summary lines, then the final line" \
    "all files: 8 checks, 1 failures, 2 skipped
3 test file(s), 2 failed (bash $BASH_VERSION)" "$(printf '%s\n' "$OUT" | sed -n '/^all files: /,$p')"
rc=0
OUT="$(GITHUB_ACTIONS=true TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/silent_test.sh" 2>&1)" || rc=$?
check "silent file: its ::error:: line" \
    "1|::error title=fixture test failed::$D/silent_test.sh: exit 0, no summary line%0Ano FAIL line; the last line: nothing checked" \
    "$rc|$(printf '%s\n' "$OUT" | grep '^::error')"
rm -f "$D/silent_test.sh" "$D/three_test.sh"

# --- ::error:: lines under GitHub Actions ---------------------------------------
cat > "$D/fails_test.sh" <<'EOF'
#!/usr/bin/env bash
printf 'ok    one\nFAIL  two at 100%%\n      expected (<) vs actual (>):\nFAIL  three\n'
exit 1
EOF
{
    printf '#!/usr/bin/env bash\n'
    for k in 1 2 3 4 5 6 7 8 9 10 11 12; do printf 'echo "FAIL  m%s"\n' "$k"; done
    printf 'exit 1\n'
} > "$D/many_test.sh"
for k in 01 02 03 04 05 06 07 08 09 10 11 12; do
    printf '#!/usr/bin/env bash\necho "FAIL  c%s"\nexit 1\n' "$k" > "$D/c${k}_test.sh"
done
# errors TEXT -- the lines of TEXT that start with ::error.
errors() {
    printf '%s\n' "$1" | grep '^::error' || true
}
A='::error title=fixture test failed::'
rc=0
OUT="$(GITHUB_ACTIONS=true TN_TEST_JOBS=2 "$BASH" "$RUN" "$D/a_test.sh" "$D/fails_test.sh" "$D/fail_test.sh" "$D/many_test.sh" 2>&1)" || rc=$?
check_rc "annotations: the runner's rc" 1 "$rc"
check "annotations: one line per failing file, in the given order, after the final line" \
    "4 test file(s), 3 failed (bash $BASH_VERSION)
${A}$D/fails_test.sh: exit 1%0AFAIL  two at 100%25%0AFAIL  three
${A}$D/fail_test.sh: exit 3%0Ano FAIL line; the last line: f5
${A}$D/many_test.sh: exit 1%0AFAIL  m1%0AFAIL  m2%0AFAIL  m3%0AFAIL  m4%0AFAIL  m5%0AFAIL  m6%0AFAIL  m7%0AFAIL  m8%0AFAIL  m9%0AFAIL  m10%0Aand 2 more FAIL lines" \
    "$(printf '%s\n' "$OUT" | sed -n '/^4 test file(s), /,$p')"
rc=0
OUT="$(GITHUB_ACTIONS=true TN_TEST_JOBS=2 "$BASH" "$RUN" "$D/a_test.sh" "$D/b_test.sh" 2>&1)" || rc=$?
check "annotations: a green run has none, rc 0" "0|" "$rc|$(errors "$OUT")"
rc=0
OUT="$(TN_TEST_JOBS=2 "$BASH" "$RUN" "$D/a_test.sh" "$D/fails_test.sh" 2>&1)" || rc=$?
check "annotations: none outside GitHub Actions, rc 1" "1|" "$rc|$(errors "$OUT")"
rc=0
OUT="$(GITHUB_ACTIONS=true TN_TEST_JOBS=4 "$BASH" "$RUN" "$D"/c??_test.sh 2>&1)" || rc=$?
check_rc "annotations, 12 failing files: rc 1" 1 "$rc"
check "annotations, 12 failing files: ten lines, the tenth names the last three" \
    "10|${A}$D/c09_test.sh: exit 1%0AFAIL  c09|${A}3 more failing files: $D/c10_test.sh (exit 1) $D/c11_test.sh (exit 1) $D/c12_test.sh (exit 1)" \
    "$(errors "$OUT" | wc -l | tr -d ' ')|$(errors "$OUT" | sed -n 9p)|$(errors "$OUT" | sed -n 10p)"
OUT="$(GITHUB_ACTIONS=true TN_TEST_JOBS=4 "$BASH" "$RUN" "$D"/c0?_test.sh "$D/c10_test.sh" 2>&1)" || rc=$?
check "annotations, 10 failing files: one line each" "10|${A}$D/c10_test.sh: exit 1%0AFAIL  c10" \
    "$(errors "$OUT" | wc -l | tr -d ' ')|$(errors "$OUT" | sed -n 10p)"
rm -f "$D/fails_test.sh" "$D/many_test.sh" "$D"/c??_test.sh

# --- largest first, summary in the given order --------------------------------
rc=0
OUT="$(TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/a_test.sh" "$D/big_test.sh" 2>&1)" || rc=$?
check_rc "largest first: rc 0" 0 "$rc"
check "largest first: big runs before a" "$D/big_test.sh $D/a_test.sh" "$(headers "$OUT")"
check "largest first: summary keeps the given order" "a_test.sh big_test.sh" \
    "$(printf '%s\n' "$OUT" | awk -v d="$D/" 'index($0, d) == 1 && / exit [0-9]+$/ { sub(d, ""); sub(/ .*$/, ""); out = out $0 " " } END { sub(/ $/, "", out); print out }')"

# --- shards ---------------------------------------------------------------------
rc=0
OUT="$(TN_TEST_SHARD=1/2 TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/a_test.sh" "$D/b_test.sh" "$D/big_test.sh" 2>&1)" || rc=$?
check_rc "shard 1/2: rc 0" 0 "$rc"
check "shard 1/2: the first and third by size" "$D/big_test.sh $D/a_test.sh" "$(headers "$OUT")"
check_has "shard 1/2: final line counts the slice" "2 test file(s), 0 failed (bash $BASH_VERSION)" "$OUT"
OUT="$(TN_TEST_SHARD=2/2 TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/a_test.sh" "$D/b_test.sh" "$D/big_test.sh" 2>&1)" || rc=$?
check "shard 2/2: the second by size only" "$D/b_test.sh" "$(headers "$OUT")"
check_lacks "shard 2/2: no summary line for big" "big_test.sh " "$OUT"
rc=0
OUT="$(TN_TEST_SHARD=3/3 "$BASH" "$RUN" "$D/a_test.sh" "$D/b_test.sh" 2>&1)" || rc=$?
check_rc "shard with no file: rc 1" 1 "$rc"
check_has "shard with no file: message" "run.sh: shard 3/3 holds no test file" "$OUT"

# --- files marked to run alone ------------------------------------------------------
# Each file appends "+<tag>" to $RS_EV when it starts and "-<tag>" when it ends,
# 0.4 s later. s1, s2 and s3 carry the marker line and are the largest, so
# without it they would start first and side by side; s3 fails. ov lists, for
# each marked tag, the tags that ran at the same time as it, then "max <n>":
# the most files that ran at once.
mkev() {
    local name="$1" tag="$2" mark="$3" pad="$4"
    {
        printf '#!/usr/bin/env bash\n# fixture %s\n' "$tag"
        [ -z "$mark" ] || printf '%s\n' "$mark"
        printf '%s\n' "$pad"
        printf 'echo "+%s" >> "$RS_EV"\nsleep 0.4\necho "-%s" >> "$RS_EV"\n' "$tag" "$tag"
        if [ "$tag" = s3 ]; then
            printf 'echo "FAIL  s3 broke"\necho "2 checks, 1 failures, 1 skipped"\nexit 1\n'
        else
            printf 'echo "1 checks, 0 failures, 0 skipped"\nexit 0\n'
        fi
    } > "$D/$name"
}
mkev p1_test.sh p1 "" ""
mkev p2_test.sh p2 "" "#"
mkev p3_test.sh p3 "" "##"
mkev s1_test.sh s1 "# run.sh: alone" "# $(printf '%0300d' 0)"
mkev s2_test.sh s2 "# run.sh: alone (it uses /opt/telcoin)" "# $(printf '%0200d' 0)"
mkev s3_test.sh s3 "# run.sh: alone" "# $(printf '%0100d' 0)"
ov() {
    awk -v m="s1 s2 s3" '
        /^\+/ { t = substr($0, 2); for (u in run) { ov[t] = ov[t] " " u; ov[u] = ov[u] " " t }
                run[t] = 1; n++; if (n > max) max = n; next }
        /^-/  { delete run[substr($0, 2)]; n--; next }
        END   { k = split(m, a, " "); for (j = 1; j <= k; j++) printf "%s:%s ", a[j], ov[a[j]]; print "max " max + 0 }' "$1"
}
rm -f "$T/ev"
rc=0
OUT="$(GITHUB_ACTIONS=true RS_EV="$T/ev" TN_TEST_JOBS=3 "$BASH" "$RUN" "$D/p1_test.sh" "$D/s1_test.sh" \
    "$D/p2_test.sh" "$D/s2_test.sh" "$D/p3_test.sh" "$D/s3_test.sh" 2>&1)" || rc=$?
check "alone: no marked file runs at the same time as another file" "s1: s2: s3:" \
    "$(ov "$T/ev" | sed 's/ max .*$//')"
check "alone: the unmarked files still run side by side" 1 \
    "$(ov "$T/ev" | awk '{ print ($NF >= 2) ? 1 : 0 }')"
check "alone: the marked files start last, in the order of the run" "+s1 +s2 +s3" \
    "$(grep '^+' "$T/ev" | tail -n 3 | tr '\n' ' ' | sed 's/ $//')"
check "alone: the start lines" "run.sh: 6 test file(s), 3 at a time (bash $BASH_VERSION)
run.sh: 3 of them run alone, one at a time, after the others" "$(printf '%s\n' "$OUT" | sed -n 1,2p)"
check_rc "alone: rc 1 for the failing marked file" 1 "$rc"
check "alone: the failing marked file's exit line" 1 "$(has_prefix "== $D/s3_test.sh: exit 1 (" "$OUT")"
check "alone: the summary keeps the given order" "p1 s1 p2 s2 p3 s3" \
    "$(printf '%s\n' "$OUT" | awk -v d="$D/" 'index($0, d) == 1 && / exit [0-9]+$/ { sub(d, ""); sub(/_test\.sh .*$/, ""); out = out $0 " " } END { sub(/ $/, "", out); print out }')"
check_has "alone: the failing marked file in the summary" "$(printf '%-36s exit 1' "$D/s3_test.sh")" "$OUT"
check "alone: the sums, the final line and the ::error:: line" \
    "all files: 7 checks, 1 failures, 1 skipped
6 test file(s), 1 failed (bash $BASH_VERSION)
${A}$D/s3_test.sh: exit 1%0AFAIL  s3 broke" "$(printf '%s\n' "$OUT" | sed -n '/^all files: /,$p')"
rc=0
OUT="$(RS_EV="$T/ev" TN_TEST_SHARD=1/2 TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/p1_test.sh" "$D/p2_test.sh" \
    "$D/p3_test.sh" "$D/s1_test.sh" 2>&1)" || rc=$?
check "alone, shard 1/2: its marked file after its other one" "$D/p2_test.sh $D/s1_test.sh" "$(headers "$OUT")"
OUT="$(RS_EV="$T/ev" TN_TEST_SHARD=2/2 TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/p1_test.sh" "$D/p2_test.sh" \
    "$D/p3_test.sh" "$D/s1_test.sh" 2>&1)" || rc=$?
check "alone, shard 2/2: the slice is the same" "$D/p3_test.sh $D/p1_test.sh" "$(headers "$OUT")"
check_rc "alone, shards: rc 0" 0 "$rc"
OUT="$(RS_EV="$T/ev" TN_TEST_JOBS=2 "$BASH" "$RUN" "$D/s1_test.sh" "$D/s2_test.sh" 2>&1)" || rc=$?
check "alone, only marked files: rc 0, both run" "0|$D/s1_test.sh $D/s2_test.sh" "$rc|$(headers "$OUT")"
{
    printf '#!/usr/bin/env bash\n'
    for k in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39; do
        printf '# line %s\n' "$k"
    done
    printf '# run.sh: alone\necho "1 checks, 0 failures, 0 skipped"\n'
} > "$D/late_test.sh"
OUT="$(RS_EV="$T/ev" TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/p1_test.sh" "$D/late_test.sh" 2>&1)"
check "alone: a marker past line 40 does not count" "$D/late_test.sh $D/p1_test.sh" "$(headers "$OUT")"
rm -f "$D"/p?_test.sh "$D"/s?_test.sh "$D/late_test.sh" "$T/ev"

# --- standard input is closed ------------------------------------------------------
OUT="$(printf 'typed\n' | TN_TEST_JOBS=1 "$BASH" "$RUN" "$D/stdin_test.sh" 2>&1)"
check_has "stdin closed: read gets EOF" "read rc=1" "$OUT"

# --- refusals ----------------------------------------------------------------------
rc=0; OUT="$("$BASH" "$RUN" "$D/none_test.sh" 2>&1)" || rc=$?
check_rc "missing file: rc 2" 2 "$rc"
check_has "missing file: message" "run.sh: no such test file: $D/none_test.sh" "$OUT"
for bad in 0/2 3/2 1/2/3 x/2 2 ""; do
    rc=0; OUT="$(TN_TEST_SHARD="$bad" "$BASH" "$RUN" "$D/a_test.sh" 2>&1)" || rc=$?
    if [ -z "$bad" ]; then
        check_rc "empty TN_TEST_SHARD runs everything: rc 0" 0 "$rc"
    else
        check_rc "TN_TEST_SHARD=$bad: rc 2" 2 "$rc"
        check_has "TN_TEST_SHARD=$bad: message" "run.sh: TN_TEST_SHARD must be i/n with 1 <= i <= n, not \"$bad\"" "$OUT"
    fi
done
for bad in 0 x 01 -1; do
    rc=0; OUT="$(TN_TEST_JOBS="$bad" "$BASH" "$RUN" "$D/a_test.sh" 2>&1)" || rc=$?
    check_rc "TN_TEST_JOBS=$bad: rc 2" 2 "$rc"
    check_has "TN_TEST_JOBS=$bad: message" "run.sh: TN_TEST_JOBS must be a whole number above 0, not \"$bad\"" "$OUT"
done

# --- the lock holds where mkdir says yes to two -------------------------------------
# uutils mkdir 0.10.0 (Ubuntu 26.04) exits 0 in both of two processes that create
# one directory at the same moment. The stand-in answers the same way: a call
# with one operand and no option runs the real mkdir and exits 0 whenever the
# directory exists afterwards; any other call is the real mkdir. So that the
# moment is not left to chance, the first such call to succeed returns only once
# a second one has succeeded too; every worker takes the lock first thing, so a
# second call comes (the wait ends after 100 polls all the same, so a lone call
# cannot hang the test). Two workers then hold a mkdir lock at once, and one of
# their rmdirs finds the directory gone.
mkdir -p "$T/bin" "$T/mk"
cat > "$T/bin/mkdir" <<'EOF'
#!/bin/sh
if [ $# -ne 1 ]; then exec "$RS_MKDIR" "$@"; fi
case "$1" in -*) exec "$RS_MKDIR" "$@" ;; esac
"$RS_MKDIR" "$1" 2>/dev/null || [ -d "$1" ] || exit 1
echo ok >> "$RS_MK/ok"
if ( set -C; : > "$RS_MK/first" ) 2>/dev/null; then
    n=0
    until [ "$(wc -l < "$RS_MK/ok")" -ge 2 ] || [ "$n" -ge 100 ]; do
        sleep 0.05 2>/dev/null || sleep 1
        n=$((n + 1))
    done
fi
exit 0
EOF
chmod 0755 "$T/bin/mkdir"
for k in 1 2 3 4 5 6 7 8; do
    printf '#!/usr/bin/env bash\necho q%s\necho "1 checks, 0 failures, 0 skipped"\n' "$k" > "$D/q${k}_test.sh"
done
want="$(printf '%s\n' "$D"/q*_test.sh | sort)"
real_mkdir="$(type -P mkdir)"
rc=0
OUT="$(RS_MKDIR="$real_mkdir" RS_MK="$T/mk" PATH="$T/bin:$PATH" TN_TEST_JOBS=4 \
    "$BASH" "$RUN" "$D"/q*_test.sh 2> "$T/mk.err")" || rc=$?
check_rc "mkdir says yes to two: rc 0" 0 "$rc"
check "mkdir says yes to two: nothing on standard error" "" "$(cat "$T/mk.err")"
check "mkdir says yes to two: each file's header once" "$want" \
    "$(printf '%s\n' "$OUT" | awk '/^== .* \(bash / { sub(/^== /, ""); sub(/ \(bash .*$/, ""); print }' | sort)"
check "mkdir says yes to two: each file's exit line once" "$want" \
    "$(printf '%s\n' "$OUT" | awk '/^== .*: exit 0 \(/ { sub(/^== /, ""); sub(/: exit 0 \(.*$/, ""); print }' | sort)"
check_has "mkdir says yes to two: final line" "8 test file(s), 0 failed (bash $BASH_VERSION)" "$OUT"

# --- more workers than files, and the temp directory ---------------------------------
rc=0
OUT="$(TN_TEST_JOBS=8 "$BASH" "$RUN" "$D/a_test.sh" 2>&1)" || rc=$?
check_rc "8 workers, 1 file: rc 0" 0 "$rc"
check_has "8 workers, 1 file: final line" "1 test file(s), 0 failed (bash $BASH_VERSION)" "$OUT"
check "no tn_run.* directory left behind" "$before" "$(tn_run_dirs)"

finish
