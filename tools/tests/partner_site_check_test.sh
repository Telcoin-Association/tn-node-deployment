#!/usr/bin/env bash
# =============================================================================
# tools/tests/partner_site_check_test.sh -- tools/check-partner-site.sh on a
# fixture repository and a stand-in curl
#
#   bash tools/tests/partner_site_check_test.sh
#
# A throwaway git repository holds four commits: one with no docs/partner, two
# that change docs/partner (two trees) and one that changes only a file outside
# it, so HEAD has the second tree under a newer commit. A stand-in curl first on
# PATH serves a fixture source.txt chosen by SITE_ANSWERS (one name per call,
# the last repeated; "fail" fails with exit 22), logs each call's arguments as
# one line (the log is the call counter) and never touches the network.
#
# The tool reports current and not current, compares the tree and not the
# commit, honours --rev, polls with --wait (turning current, running out, over
# failed fetches), refuses a failed fetch and a source.txt that names no
# source_tree or a malformed one without --wait, reads a source.txt with CRLF
# line endings and takes the first of two source_tree lines, never prints a raw
# line of the answer, calls curl with -q first, then --proto =https --tlsv1.2
# -fsS -m 20 --max-filesize 65536 and a ?t= URL, and refuses usage errors and
# an unknown REV before any fetch. Neither the user's git configuration nor a
# git work tree above the temp dir reaches the fixture cases. The cases that
# need git skip where it is missing (the bash:3.2 image); the usage errors run
# everywhere. bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SH="${BASH:-bash}"
TOOL="$TN_TEST_REPO/tools/check-partner-site.sh"
T="$TN_TEST_TMP"
BIN="$T/bin"
A="$T/answers"
LOG="$T/curl.log"
mkdir -p "$BIN" "$A" "$T/plain"
unset TN_SITE_URL TN_SITE_POLL_SECONDS TN_SITE_POLL_TRIES SITE_ANSWERS
ESC="$(printf '\033')"

# The stand-in curl: call n serves the n-th name of SITE_ANSWERS (the last name
# for every later call) from $A, or fails as curl -f fails on an HTTP error.
cat > "$BIN/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$LOG"
n=\$((\$(wc -l < "$LOG")))
i=1
pick=""
for a in \${SITE_ANSWERS:-}; do
    pick="\$a"
    [ "\$i" -lt "\$n" ] || break
    i=\$((i + 1))
done
case "\$pick" in
    fail)
        echo "curl: (22) The requested URL returned error: 404" >&2
        exit 22 ;;
    failesc)
        printf 'curl: (6) Could not resolve host: \033[31mevil\033[0m\n' >&2
        exit 6 ;;
    '') exit 7 ;;
esac
cat "$A/\$pick"
EOF
# The stand-in sleep logs how long it was asked to wait and returns at once.
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\n' "$T/sleep.log" > "$BIN/sleep"
chmod +x "$BIN/curl" "$BIN/sleep"

# run [NAME=VALUE...] [--] ARG... -- the tool with the stand-in curl first on
# PATH, TN_SITE_POLL_SECONDS=0 unless a NAME=VALUE overrides it, and ARG...;
# OUT, ERR and RC get its stdout, stderr and status, CALLS the curl calls and
# SLEEPS the sleeps, one line each.
run() {
    local envs
    envs=()
    while [ $# -gt 0 ]; do
        case "$1" in
            [A-Z]*=*) envs+=("$1"); shift ;;
            --) shift; break ;;
            *) break ;;
        esac
    done
    : > "$LOG"
    : > "$T/sleep.log"
    OUT="$(env PATH="$BIN:$PATH" TN_SITE_POLL_SECONDS=0 ${envs[@]+"${envs[@]}"} \
        "$SH" "$TOOL" "$@" 2>"$T/err" </dev/null)"
    RC=$?
    ERR="$(cat "$T/err")"
    CALLS=$(($(wc -l < "$LOG")))
    SLEEPS="$(cat "$T/sleep.log")"
}

# --- usage errors: no repository needed, no fetch -------------------------------
run TN_SITE_URL=http://run.telcoin.network "$T/plain"
check_rc "TN_SITE_URL over http: exit 2" 2 "$RC"
check "TN_SITE_URL over http: no fetch" 0 "$CALLS"
check_has "TN_SITE_URL over http: says why" "check-partner-site: TN_SITE_URL must start with https://" "$ERR"
run TN_SITE_URL=https:// "$T/plain"
check_rc "TN_SITE_URL with no host: exit 2" 2 "$RC"
for v in x -1 1.5 " 3"; do
    run "TN_SITE_POLL_SECONDS=$v" --wait "$T/plain"
    check_rc "TN_SITE_POLL_SECONDS='$v': exit 2" 2 "$RC"
done
check_has "TN_SITE_POLL_SECONDS: says why" \
    "check-partner-site: TN_SITE_POLL_SECONDS must be a whole number, 0 or more" "$ERR"
for v in 0 00 x -2; do
    run "TN_SITE_POLL_TRIES=$v" --wait "$T/plain"
    check_rc "TN_SITE_POLL_TRIES='$v': exit 2" 2 "$RC"
done
check_has "TN_SITE_POLL_TRIES: says why" \
    "check-partner-site: TN_SITE_POLL_TRIES must be a whole number, 1 or more" "$ERR"
check "bad TN_SITE_POLL_*: no fetch" 0 "$CALLS"
run --bogus "$T/plain"
check_rc "unknown option: exit 2" 2 "$RC"
check_has "unknown option: says which" "check-partner-site: unknown option --bogus" "$ERR"
run "$T/plain" --rev
check_rc "--rev without a value: exit 2" 2 "$RC"
check_has "--rev without a value: says so" "check-partner-site: --rev needs a value" "$ERR"
run --rev= "$T/plain"
check_rc "--rev= empty: exit 2" 2 "$RC"
run --rev -x "$T/plain"
check_rc "--rev followed by an option: exit 2" 2 "$RC"
run "$T/plain" "$T/plain"
check_rc "two ROOTs: exit 2" 2 "$RC"
run "$T/missing"
check_rc "ROOT not a directory: exit 2" 2 "$RC"
check "usage errors: no fetch" 0 "$CALLS"
run --help
check_rc "--help: exit 0" 0 "$RC"
check_has "--help: the usage line" "usage: tools/check-partner-site.sh [--wait] [--rev REV] [ROOT]" "$OUT"

if ! command -v git >/dev/null 2>&1; then
    run "$T/plain"
    check_rc "git missing: exit 2" 2 "$RC"
    check "git missing: says so, no fetch" "check-partner-site: git is not installed 0" "$ERR $CALLS"
    skip "check-partner-site against a fixture repository" "git is not installed"
    finish
fi

# --- the fixture repository ----------------------------------------------------
# From here on the user's git configuration is not read, and git looks for no
# repository above $T: when the temp dir sits inside a git work tree, $T/plain
# must still be outside one.
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$T/gitconfig"
: > "$GIT_CONFIG_GLOBAL"
export GIT_CEILING_DIRECTORIES="$T"
R="$T/repo"
g() {
    git -C "$R" -c user.name=fixture -c user.email=fixture@example.invalid \
        -c commit.gpgsign=false "$@"
}
git -c init.defaultBranch=main init -q "$R"
printf 'readme\n' > "$R/README.md"
g add -A && g commit -q -m "no partner docs"
C0="$(g rev-parse HEAD)"
mkdir -p "$R/docs/partner/guide"
printf 'guide 1.0\n' > "$R/docs/partner/guide/guide.md"
g add -A && g commit -q -m "guide 1.0"
C1="$(g rev-parse HEAD)"
TREE1="$(g rev-parse HEAD:docs/partner)"
printf 'guide 1.1\n' > "$R/docs/partner/guide/guide.md"
g commit -q -a -m "guide 1.1"
C2="$(g rev-parse HEAD)"
TREE2="$(g rev-parse HEAD:docs/partner)"
printf 'readme, again\n' > "$R/README.md"
g commit -q -a -m "outside docs/partner"
C3="$(g rev-parse HEAD)"
check "fixture: two trees, HEAD keeps the second under a newer commit" \
    "different different $TREE2" \
    "$([ "$TREE1" != "$TREE2" ] && echo different) $([ "$C2" != "$C3" ] && echo different) $(g rev-parse HEAD:docs/partner)"

BUILT="2026-12-09T15:51:54Z"
# answer NAME TREE COMMIT BUILT -- $A/NAME, a source.txt as build-site.sh writes it.
answer() {
    {
        printf 'source_repo: Telcoin-Association/tn-node-deployment\n'
        printf 'source_commit: %s\n' "$3"
        printf 'source_tree: %s\n' "$2"
        printf 'site_commit: 0123456789abcdef0123456789abcdef01234567\n'
        printf 'built_at: %s\n' "$4"
        printf '\n'
        printf '%064d  mno-node-guide.pdf\n' 0
    } > "$A/$1"
}
answer new "$TREE2" "$C2" "$BUILT"
answer old "$TREE1" "$C1" "$BUILT"
grep -v '^source_tree:' "$A/new" > "$A/notree"
answer upper "$(printf '%s' "$TREE2" | tr abcdef ABCDEF)" "$C2" "$BUILT"
answer short "${TREE2%?}" "$C2" "$BUILT"
answer trailing "$TREE2 x" "$C2" "$BUILT"
answer esctree "${TREE2}${ESC}[2J" "$C2" "$BUILT"
answer sha256 "$(printf '%064d' 7)" "$C2" "$BUILT"
answer hostile "$TREE2" "\$(touch $T/pwned)${ESC}]0;owned" "${BUILT}${ESC}[2J"
printf '%s]0;raw title\007\n' "$ESC" >> "$A/hostile"
printf 'built_at: %s\n' "$BUILT" > "$A/hostile2"
# shellcheck disable=SC2016 # the backticks are the hostile text, not an expansion
printf 'source_commit: `id`\nsource_tree: %s\n' "$TREE2" >> "$A/hostile2"
# CRLF line endings on every line of an answer that names the wanted tree.
awk '{ printf "%s\r\n", $0 }' "$A/new" > "$A/crlf"
CR="$(printf '\r')"
# Two source_tree lines: the first names another tree, or the wanted one.
{ cat "$A/old"; printf 'source_tree: %s\n' "$TREE2"; } > "$A/dupold"
{ cat "$A/new"; printf 'source_tree: %s\n' "$TREE1"; } > "$A/dupnew"
URL="https://run.telcoin.network/source.txt"

# --- one fetch ------------------------------------------------------------------
run SITE_ANSWERS=new "$R"
check_rc "current: exit 0" 0 "$RC"
check "current: one line naming tree, build time and commit (the tree, not the commit, decides)" \
    "current: tree $TREE2, built $BUILT from $C2" "$OUT"
check "current: one fetch, nothing on stderr" "1 " "$CALLS $ERR"

run SITE_ANSWERS=old "$R"
check_rc "not current: exit 1" 1 "$RC"
check "not current: names both trees" "not current: the site serves $TREE1, HEAD has $TREE2" "$OUT"
check "not current: one fetch" 1 "$CALLS"

run SITE_ANSWERS=old --rev "$C1" "$R"
check_rc "--rev the first commit, site serves its tree: exit 0" 0 "$RC"
check "--rev the first commit: current" "current: tree $TREE1, built $BUILT from $C1" "$OUT"
run SITE_ANSWERS=new "--rev=$C1" "$R"
check_rc "--rev=REV, site serves a newer tree: exit 1" 1 "$RC"
check "--rev=REV: names REV" "not current: the site serves $TREE2, $C1 has $TREE1" "$OUT"
run SITE_ANSWERS=new --rev "$C3" "$R"
check "--rev a commit that changed nothing under docs/partner: current" \
    "0 current: tree $TREE2, built $BUILT from $C2" "$RC $OUT"

run SITE_ANSWERS=sha256 "$R"
check "a 64-character source_tree is read: not current, named" \
    "1 not current: the site serves $(printf '%064d' 7), HEAD has $TREE2" "$RC $OUT"

check "CRLF fixture: every one of its 7 lines ends in CR" "7" \
    "$(($(tr -cd '\r' < "$A/crlf" | wc -c)))"
run SITE_ANSWERS=crlf "$R"
check_rc "source.txt with CRLF line endings, naming the wanted tree: exit 0" 0 "$RC"
check "source.txt with CRLF line endings: current, tree, build time and commit read" \
    "current: tree $TREE2, built $BUILT from $C2" "$OUT"
check_lacks "source.txt with CRLF line endings: no CR printed" "$CR" "$OUT$ERR"

run SITE_ANSWERS=dupold "$R"
check "two source_tree lines, the first another tree: the first counts, not current" \
    "1 not current: the site serves $TREE1, HEAD has $TREE2" "$RC $OUT"
run SITE_ANSWERS=dupnew "$R"
check "two source_tree lines, the first the wanted tree: the first counts, current" \
    "0 current: tree $TREE2, built $BUILT from $C2" "$RC $OUT"

# --- the curl call --------------------------------------------------------------
run SITE_ANSWERS=new TN_SITE_URL=https://site.example.invalid/ "$R"
check_rc "TN_SITE_URL: exit 0" 0 "$RC"
check "TN_SITE_URL: one fetch with -q --proto =https --tlsv1.2 -fsS -m 20 --max-filesize 65536 and a ?t= URL under it" "1" \
    "$(grep -cE '^-q --proto =https --tlsv1\.2 -fsS -m 20 --max-filesize 65536 https://site\.example\.invalid/source\.txt\?t=[0-9]+$' "$LOG")"
check "the curl call: -q is the first argument, so no ~/.curlrc is read" "-q" \
    "$(awk 'NR == 1 { print $1 }' "$LOG")"
check "the curl call: --max-filesize 65536" "1" "$(grep -c -e ' --max-filesize 65536 ' "$LOG")"
run SITE_ANSWERS=new "$R"
check "default site: https://run.telcoin.network/source.txt?t=<digits>" "1" \
    "$(grep -cE '^-q --proto =https --tlsv1\.2 -fsS -m 20 --max-filesize 65536 https://run\.telcoin\.network/source\.txt\?t=[0-9]+$' "$LOG")"

# --- a failed fetch or a bad answer without --wait: exit 2 ---------------------
run SITE_ANSWERS=fail "$R"
check_rc "failed fetch: exit 2" 2 "$RC"
check "failed fetch: one message naming curl's error, nothing on stdout" \
    "check-partner-site: could not fetch $URL (curl exit 22): curl: (22) The requested URL returned error: 404|" \
    "$ERR|$OUT"
run SITE_ANSWERS=failesc "$R"
check_rc "failed fetch, control characters in curl's error: exit 2" 2 "$RC"
check "failed fetch, control characters in curl's error: dropped" \
    "check-partner-site: could not fetch $URL (curl exit 6): curl: (6) Could not resolve host: [31mevil[0m" "$ERR"
check_lacks "failed fetch: no escape character printed" "$ESC" "$ERR"

for a in notree upper short trailing esctree; do
    run "SITE_ANSWERS=$a" "$R"
    check "source.txt with source_tree '$a': exit 2, names no source_tree" \
        "2 check-partner-site: $URL names no source_tree|" "$RC $ERR|$OUT"
done
check_lacks "malformed source_tree: no escape character printed" "$ESC" "$ERR$OUT"

# --- an answer that is not data -------------------------------------------------
run SITE_ANSWERS=hostile "$R"
check_rc "hostile source_commit and built_at: still read the tree, exit 0" 0 "$RC"
check "hostile source_commit and built_at: printed as ?" "current: tree $TREE2, built ? from ?" "$OUT"
check_lacks "hostile: no escape character printed" "$ESC" "$OUT$ERR"
check_lacks "hostile: no shell text printed" "touch" "$OUT$ERR"
check_lacks "hostile: no raw line printed" "raw title" "$OUT$ERR"
check "hostile: nothing ran" "no" "$([ -e "$T/pwned" ] && echo yes || echo no)"
run SITE_ANSWERS=hostile2 "$R"
check "backticks in source_commit: printed as ?" "0 current: tree $TREE2, built $BUILT from ?" "$RC $OUT"

# --- --wait ---------------------------------------------------------------------
run "SITE_ANSWERS=old old new" --wait "$R"
check_rc "--wait, current on the third poll: exit 0" 0 "$RC"
check "--wait, current on the third poll: three fetches" 3 "$CALLS"
check "--wait, current on the third poll: the result line" "current: tree $TREE2, built $BUILT from $C2" "$OUT"
check_has "--wait: progress on stderr" "check-partner-site: try 2/60: the site serves $TREE1, built $BUILT" "$ERR"
check_has "--wait: the try that turned current" "check-partner-site: try 3/60: the site serves $TREE2, built $BUILT" "$ERR"

run SITE_ANSWERS=old TN_SITE_POLL_TRIES=2 TN_SITE_POLL_SECONDS=0 --wait "$R"
check_rc "--wait runs out: exit 1" 1 "$RC"
check "--wait runs out: exactly two fetches" 2 "$CALLS"
check "--wait runs out: the not current line" "not current: the site serves $TREE1, HEAD has $TREE2" "$OUT"

run "SITE_ANSWERS=fail fail new" --wait "$R"
check_rc "--wait over failed fetches, then current: exit 0" 0 "$RC"
check "--wait over failed fetches: three fetches" 3 "$CALLS"
check "--wait over failed fetches: the result line" "current: tree $TREE2, built $BUILT from $C2" "$OUT"
check_has "--wait over failed fetches: the failure counted as a try" \
    "check-partner-site: try 2/60: could not fetch $URL (curl exit 22): curl: (22) The requested URL returned error: 404" "$ERR"

run "SITE_ANSWERS=notree new" --wait "$R"
check "--wait over a source.txt with no source_tree, then current" "0 2" "$RC $CALLS"
check_has "--wait over no source_tree: counted as a try" \
    "check-partner-site: try 1/60: $URL names no source_tree" "$ERR"

run "SITE_ANSWERS=old fail" TN_SITE_POLL_TRIES=2 --wait "$R"
check_rc "--wait runs out on a failed fetch: exit 1" 1 "$RC"
check "--wait runs out on a failed fetch: two fetches" 2 "$CALLS"
check "--wait runs out on a failed fetch: the site's tree unknown" \
    "not current: the site serves ?, HEAD has $TREE2" "$OUT"
check_has "--wait runs out on a failed fetch: says the site could not be read" \
    "check-partner-site: the site could not be read on the last try" "$ERR"

run SITE_ANSWERS=new TN_SITE_POLL_TRIES=1 --wait "$R"
check "--wait, current on the first try: one fetch, no sleep" "0 1 " "$RC $CALLS $SLEEPS"
run SITE_ANSWERS=old TN_SITE_POLL_TRIES=3 TN_SITE_POLL_SECONDS=7 --wait "$R"
check "--wait: TN_SITE_POLL_SECONDS between tries, no sleep after the last" \
    "1 3 $(printf '7\n7')" "$RC $CALLS $SLEEPS"
run SITE_ANSWERS=old TN_SITE_POLL_SECONDS= --wait "$R"
check "--wait defaults: 60 tries, 59 sleeps of 20 s" "1 60 59 20" \
    "$RC $CALLS $(($(printf '%s\n' "$SLEEPS" | wc -l))) $(printf '%s\n' "$SLEEPS" | sort -u)"

# --- the wanted tree cannot be read: exit 2, no fetch ---------------------------
run SITE_ANSWERS=new --rev nosuchrev "$R"
check_rc "unknown REV: exit 2" 2 "$RC"
check "unknown REV: says so, no fetch" \
    "check-partner-site: cannot read the docs/partner tree of nosuchrev in $R 0" "$ERR $CALLS"
run SITE_ANSWERS=new --rev "$C0" --wait "$R"
check "REV without docs/partner: exit 2, no fetch" "2 0" "$RC $CALLS"
run SITE_ANSWERS=new "$T/plain"
check_rc "ROOT not a git work tree: exit 2" 2 "$RC"
check "ROOT not a git work tree: says so, no fetch" \
    "check-partner-site: $T/plain is not a git work tree 0" "$ERR $CALLS"

# --- without ROOT: the repository the tool lives in -----------------------------
EXPECT="$(cd "$T" && env PATH="$BIN:$PATH" SITE_ANSWERS=new "$SH" "$TOOL" "$TN_TEST_REPO" 2>&1; echo "rc=$?")"
GOT="$(cd "$R" && env PATH="$BIN:$PATH" SITE_ANSWERS=new "$SH" "$TOOL" 2>&1; echo "rc=$?")"
check "without ROOT: the repository the tool lives in, not the current directory" "$EXPECT" "$GOT"

finish
