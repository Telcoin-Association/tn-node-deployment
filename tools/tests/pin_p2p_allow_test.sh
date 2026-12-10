#!/usr/bin/env bash
# =============================================================================
# tools/tests/pin_p2p_allow_test.sh -- fixture test for tools/pin-p2p-allow.sh
#
#   bash tools/tests/pin_p2p_allow_test.sh
#
# Runs the tool against a synthetic tn-p2p-allow-sync release: a SHA256SUMS
# that names one musl tarball, signed by a throwaway key from
# tools/tests/signing.sh (real gpg where it works, else the fake), read from a
# --release-dir or fetched through a curl stand-in at https://fixture.invalid.
# A gh stand-in answers `gh release view`, `gh run list` and `gh run view` from
# GH_REL, GH_LIST and GH_VIEW. The pin lines live in a copy given as --common,
# so lib/common.sh is never written; the helpers still come from it.
#
# Checks: the usage errors exit 2 and touch nothing; TN_RELEASE_KEYS_DIR is
# refused with the published release URL; a verified release moves the pin and
# changes nothing else in the file, lists the lines that name the old tag,
# prints the commit message and leaves no work directory; the same tag again
# writes nothing; the same tag with another hash is refused; --check accepts
# the hash the signed sums give and refuses another; a signature over other
# content, a signature by a key outside the keys directory, a second name in
# SHA256SUMS and a SHA256SUMS without the x86_64 tarball are refused; a
# release without that tarball is exit 2, and a tarball with other bytes than
# its line or a file the installer does not take is refused; a draft
# release, no run, a run not completed, not success or without a green
# verify-release job are refused, and gh failing is exit 2; --run-url skips
# `gh run list`; online the files come with --proto =https and a missing
# release is exit 2.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================
set -u
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
T="$TN_TEST_TMP"
BIN="$T/bin"
mkdir -p "$BIN" "$T/tmp" "$T/srv" "$T/rel" "$T/keys" "$T/nokeys"
. "$(dirname "${BASH_SOURCE[0]}")/signing.sh"
unset TN_RELEASE_KEYS_DIR
TOOL="${TN_TEST_REPO}/tools/pin-p2p-allow.sh"
REAL_COMMON="${TN_TEST_REPO}/lib/common.sh"
export PPT_SRV="$T/srv" PPT_CURL_LOG="$T/curl.log" PPT_GH_LOG="$T/gh.log"

# --- stand-ins ------------------------------------------------------------------
# curl: serves https://fixture.invalid/<path> from $PPT_SRV and logs
# "<proto> <url> <max-filesize> <max-time>" to $PPT_CURL_LOG. Another host:
# rc 6; a missing file: rc 22.
cat > "$BIN/curl" <<'SH'
#!/bin/sh
out="" url="" proto="" max="" secs=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o|--output) out="$2"; shift ;;
        --url) url="$2"; shift ;;
        --proto) proto="$2"; shift ;;
        --max-filesize) max="$2"; shift ;;
        --max-time) secs="$2"; shift ;;
    esac
    shift
done
printf '%s %s %s %s\n' "$proto" "$url" "$max" "$secs" >> "$PPT_CURL_LOG"
[ "$proto" = "=https" ] || exit 1
case "$url" in
    https://fixture.invalid/*) src="$PPT_SRV/${url#https://fixture.invalid/}" ;;
    *) exit 6 ;;
esac
[ -f "$src" ] || exit 22
cat "$src" > "$out"
SH
chmod 0755 "$BIN/curl"

# gh: logs each call to $PPT_GH_LOG and answers from GH_REL ("draft prerelease
# url"), GH_LIST ("id status conclusion url"), GH_VIEW ("status conclusion url
# verify-release-conclusion job-id"), GH_RUN_META and GH_VERIFY_LOG.
# The value "fail" exits 1.
cat > "$BIN/gh" <<'SH'
#!/bin/sh
echo "gh $*" >> "$PPT_GH_LOG"
case "$1 $2" in
    "release view") v="${GH_REL-false false https://github.example.invalid/release/$3}" ;;
    "run list") v="${GH_LIST-7 completed success https://github.example.invalid/actions/runs/7}" ;;
    "run view")
        if [ "$3" = --repo ]; then
            v="${GH_VERIFY_LOG-}"
        else
            v="${GH_VIEW-completed success https://github.example.invalid/actions/runs/$3 success 4242}"
        fi ;;
    "api repos/"*) v="${GH_RUN_META-.github/workflows/release.yaml release $PPT_TAG}" ;;
    *) exit 1 ;;
esac
[ "$v" != fail ] || exit 1
printf '%s\n' "$v"
SH
chmod 0755 "$BIN/gh"

# --- helpers ----------------------------------------------------------------------
# _h -- the sha256 of stdin in hex.
_h() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum
    else
        shasum -a 256
    fi | awk '{ print $1 }'
}

# says NAME NEEDLE TEXT -- TEXT contains NEEDLE; on failure the diff shows TEXT.
says() {
    case "$3" in
        *"$2"*) check "$1" "$2" "$2" ;;
        *) check "$1" "... $2 ..." "$3" ;;
    esac
}

# var FILE NAME -- the value of the readonly NAME line of FILE.
var() {
    awk -v n="$2" '
        index($0, "readonly " n "=\"") == 1 {
            v = substr($0, length(n) + 12)
            sub(/".*$/, "", v)
            print v
            exit
        }' "$1"
}

# common FILE TAG SUM -- a pin file on lib/common.sh's form holding TAG and SUM.
common() {
    printf '%s\n' '#!/usr/bin/env bash' 'readonly COMMON_VERSION="9.9.9"' \
        '# the pin' "readonly TN_P2P_ALLOW_VERSION=\"$2\"" \
        '# kept as it is' "readonly TN_P2P_ALLOW_TARBALL_SHA256=\"$3\"" \
        'last_line=1' > "$1"
}

# release DIR TAG LINE... -- DIR/TAG/SHA256SUMS holds the LINEs, signed by key rel.
release() {
    local d="$1/$2"
    shift 2
    mkdir -p "$d"
    printf '%s\n' "$@" > "$d/SHA256SUMS"
    sign_file "$d/SHA256SUMS" rel
}

# tarball DIR TAG [EXTRA] -- DIR/TAG/<the x86_64 tarball of TAG> holding the
# binary, LICENSE-APACHE, LICENSE-MIT and NOTICE under its top directory, and
# the file EXTRA too when given. Prints its sha256.
tarball() {
    local top="tn-p2p-allow-sync-$2-x86_64-unknown-linux-musl" w="$T/tarwork" f
    rm -rf "$w"
    mkdir -p "$w/$top" "$1/$2"
    printf 'the binary of %s\n' "$2" > "$w/$top/tn-p2p-allow-sync"
    for f in LICENSE-APACHE LICENSE-MIT NOTICE ${3:+"$3"}; do
        printf '%s\n' "$f" > "$w/$top/$f"
    done
    ( cd "$w" && tar -czf "$1/$2/${top}.tar.gz" "$top" ) || return 1
    rm -rf "$w"
    _h < "$1/$2/${top}.tar.gz"
}

# run ARG... -- the tool under this bash with the stand-ins first on PATH,
# TN_RELEASE_KEYS_DIR=$KEYS and TMPDIR=$T/tmp. Sets RC, OUT (stdout), ERR
# (stderr), GHLOG and CURLLOG (what the stand-ins saw in this run).
KEYS="$T/keys"
run() {
    : > "$T/gh.log"
    : > "$T/curl.log"
    RC=0
    OUT="$(TN_RELEASE_KEYS_DIR="$KEYS" TMPDIR="$T/tmp" "${BASH:-bash}" "$TOOL" "$@" 2>"$T/err")" || RC=$?
    ERR="$(cat "$T/err")"
    GHLOG="$(cat "$T/gh.log")"
    CURLLOG="$(cat "$T/curl.log")"
}

# expect NAME RC NEEDLE... -- the last run exited RC, and its stdout or stderr
# holds each NEEDLE.
expect() {
    local name="$1" want="$2" n i=0
    shift 2
    check_rc "$name: rc $want" "$want" "$RC"
    for n in "$@"; do
        i=$((i + 1))
        says "$name: message ${i} of $#" "$n" "$OUT
$ERR"
    done
}

# gh_calls -- the gh calls of the last run, three words each.
gh_calls() { awk '{ print $2, $3, $4 }' "$T/gh.log"; }

# work_left -- "yes" when a work directory of the tool is left under $T/tmp.
work_left() {
    set -- "$T"/tmp/pin-p2p-allow.*
    if [ -e "$1" ]; then echo yes; else echo no; fi
}

# --- the fixture ------------------------------------------------------------------
newkey rel >/dev/null
newkey other >/dev/null
cp "$T/rel.asc" "$T/keys/rel.asc"
TAG=v9.9.9
export PPT_TAG="$TAG"
TARX="tn-p2p-allow-sync-${TAG}-x86_64-unknown-linux-musl.tar.gz"
SUMX="$(tarball "$T/rel" "$TAG")"
check "fixture: the x86_64 tarball is made" yes "$(if [ "${#SUMX}" -eq 64 ]; then echo yes; else echo no; fi)"
SUMA="$(printf 'aarch64 tarball of %s' "$TAG" | _h)"
release "$T/rel" "$TAG" "${SUMX}  ${TARX}"
OLD_TAG="$(var "$REAL_COMMON" TN_P2P_ALLOW_VERSION)"
OLD_SUM="$(var "$REAL_COMMON" TN_P2P_ALLOW_TARBALL_SHA256)"
BASE="$(var "$REAL_COMMON" TN_P2P_ALLOW_BASE_URL)"
SLUG="${BASE#https://github.com/}"
SLUG="${SLUG%/releases/download}"
REAL_BEFORE="$(_h < "$REAL_COMMON")"
check "fixture: lib/common.sh pins a tag" yes "$(if [ -n "$OLD_TAG" ]; then echo yes; else echo no; fi)"
base_ok=no
case "$BASE" in
    https://github.com/*/*/releases/download) base_ok=yes ;;
esac
check "fixture: lib/common.sh names the GitHub releases of ${SLUG}" yes "$base_ok"
C="$T/common.sh"

# --- usage ------------------------------------------------------------------------
run --help
expect "help" 0 "usage: tools/pin-p2p-allow.sh TAG [--run-url URL | --no-run-check]"
run
expect "no TAG and no --check" 2 "a TAG or --check is needed"
run "$TAG" --check
expect "TAG with --check" 2 "give TAG or --check, not both"
run 9.9.9 --no-run-check
expect "a tag without the v" 2 "TAG 9.9.9 is not vX.Y.Z or vX.Y.Z-rcN"
run "$TAG" --release-dir "$T/rel" --base-url https://fixture.invalid
expect "--release-dir with --base-url" 2 "give --release-dir or --base-url, not both"
run "$TAG" --base-url http://fixture.invalid
expect "an http base URL" 2 "--base-url http://fixture.invalid is not an https:// URL"
run "$TAG" --run-url "https://github.com/${SLUG}/actions/runs/7" --no-run-check
expect "--run-url with --no-run-check" 2 "give --run-url or --no-run-check, not both"
run --check --run-url "https://github.com/${SLUG}/actions/runs/7"
expect "--check with --run-url" 2 "--check never runs gh"
run "$TAG" --run-url "https://github.com/${SLUG}/actions/runs/"
expect "--run-url without a run id" 2 "is not https://github.com/<owner>/<repo>/actions/runs/<id>"
run "$TAG" --no-run-check --common "$T/missing.sh" --release-dir "$T/rel"
expect "--common names a missing file" 2 "${T}/missing.sh is not a readable regular file"
printf 'nothing here\n' > "$T/nopin.sh"
run "$TAG" --no-run-check --common "$T/nopin.sh" --release-dir "$T/rel"
expect "--common without the pin lines" 2 "does not set TN_P2P_ALLOW_VERSION on one readonly line"
run "$TAG" --no-run-check
expect "TN_RELEASE_KEYS_DIR with the published release URL" 2 \
    "TN_RELEASE_KEYS_DIR names other release keys; a release on ${BASE} is checked only against lib/release-keys"
check "usage errors: nothing fetched" "" "$CURLLOG"
# Every URL on the published release's host is refused, whatever its path and
# however the host is spelled: curl reads github.com from three slashes, from a
# %-escape and, through IDN, from a fullwidth letter.
common "$C" "$OLD_TAG" "$OLD_SUM"
LC_SLUG="$(printf '%s' "$SLUG" | tr 'A-Z' 'a-z')"
FW_G="$(printf '\357\275\207')"
for b in "$BASE" "${BASE}//" "https://GitHub.com/${SLUG}/releases/download" \
    "https://github.com/${LC_SLUG}/releases/download" "https://github.com//${SLUG}//releases/download/" \
    "https://www.github.com:443/${SLUG}/releases/download" "https://github.com./${SLUG}/releases/download" \
    "${BASE}/." "https://github.com/${SLUG}/x/../releases/download" \
    "https://u@github.com/${SLUG}/releases/download" "https://github.com/other/repo/releases/download" \
    "https://u:p@GitHub.com:8443/${SLUG}/releases/download" "https:///github.com/${SLUG}/releases/download" \
    "https://git%68ub.com/${SLUG}/releases/download" "https://${FW_G}ithub.com/${SLUG}/releases/download"; do
    run "$TAG" --no-run-check --common "$C" --base-url "$b"
    expect "TN_RELEASE_KEYS_DIR with --base-url ${b}" 2 \
        "TN_RELEASE_KEYS_DIR names other release keys; a release on ${BASE} is checked only against lib/release-keys"
    check "TN_RELEASE_KEYS_DIR with --base-url ${b}: nothing fetched" "" "$CURLLOG"
done
# Another host is fetched under TN_RELEASE_KEYS_DIR, and without the variable a
# URL on the published host gets past the guard to the release keys (where the
# gpg stand-in stops) or to curl.
for b in "https://github.com@fixture.invalid" "https://github.com.fixture.invalid"; do
    run "$TAG" --no-run-check --common "$C" --base-url "$b"
    expect "TN_RELEASE_KEYS_DIR with --base-url ${b}: fetched" 2 \
        "sums: cannot check: could not download ${b}/${TAG}/SHA256SUMS"
done
KEYS=""
b="https://u@github.com/${SLUG}/x/../releases/download"
run "$TAG" --no-run-check --common "$C" --base-url "$b"
expect "no TN_RELEASE_KEYS_DIR, --base-url ${b}: not refused" 2 "sums: cannot check: "
KEYS="$T/keys"
check "TN_RELEASE_KEYS_DIR with the published release: the pin is unchanged" "$OLD_TAG" "$(var "$C" TN_P2P_ALLOW_VERSION)"
check "usage errors: no gh call" "" "$GHLOG"
check "usage errors: no work directory is left" no "$(work_left)"

# --- the move, offline, without gh ---------------------------------------------------
common "$C" "$OLD_TAG" "$OLD_SUM"
run "$TAG" --no-run-check --common "$C" --release-dir "$T/rel"
expect "move: ok" 0 \
    "pin: ${C} holds TN_P2P_ALLOW_VERSION ${OLD_TAG} and TN_P2P_ALLOW_TARBALL_SHA256 ${OLD_SUM}" \
    "release: not checked (--no-run-check)" \
    "sums: ok: SHA256SUMS.asc of tn-p2p-allow-sync ${TAG} verifies against ${T}/keys; ${TARX} is ${SUMX}" \
    "tarball: ok: ${TARX} has that sha256 and holds tn-p2p-allow-sync, LICENSE-APACHE, LICENSE-MIT and NOTICE" \
    "pin: written: TN_P2P_ALLOW_VERSION ${OLD_TAG} -> ${TAG} and TN_P2P_ALLOW_TARBALL_SHA256 ${SUMX} in ${C}; nothing else changed" \
    "bump COMMON_VERSION in ${C} (now 9.9.9)" \
    "leave lib/common.sh.sha256 alone" \
    "chore(lib): pin tn-p2p-allow-sync ${TAG}" \
    "lib/common.sh: TN_P2P_ALLOW_VERSION ${OLD_TAG} -> ${TAG} and TN_P2P_ALLOW_TARBALL_SHA256 to" \
    "SHA256SUMS.asc verifies against
TN_RELEASE_KEYS_DIR ${T}/keys, not lib/release-keys (tools/pin-p2p-allow.sh)." \
    "Release: https://github.com/${SLUG}/releases/tag/${TAG}" \
    "Release workflow: not checked (--no-run-check)" \
    "pin-p2p-allow: ok"
common "$T/want.sh" "$TAG" "$SUMX"
check "move: the file holds the new pin and nothing else changed" "$(cat "$T/want.sh")" "$(cat "$C")"
says "move: README.md lines that name the old tag are listed" "  README.md:" "$OUT"
says "move: OPERATOR.md lines that name the old tag are listed" "  OPERATOR.md:" "$OUT"
check "move: no gh call" "" "$GHLOG"
check "move: nothing fetched" "" "$CURLLOG"
check "move: no work directory is left" no "$(work_left)"
run "$TAG" --no-run-check --common "$C" --release-dir "$T/rel"
expect "move again: nothing written" 0 \
    "pin: ok: ${C} already pins tn-p2p-allow-sync ${TAG} with that hash; nothing written"
check "move again: the file is unchanged" "$(cat "$T/want.sh")" "$(cat "$C")"
common "$C" "$TAG" "$SUMA"
run "$TAG" --no-run-check --common "$C" --release-dir "$T/rel"
expect "move: the tag pinned with another hash is refused" 1 \
    "pin: refused: ${C} already pins ${TAG} with hash ${SUMA}, not ${SUMX}" \
    "pin-p2p-allow: refused; ${C} was not changed"
check "move: the refused file keeps its hash" "$SUMA" "$(var "$C" TN_P2P_ALLOW_TARBALL_SHA256)"
check "move: the real lib/common.sh is untouched" "$REAL_BEFORE" "$(_h < "$REAL_COMMON")"

# --- a write that fails ---------------------------------------------------------------
# A long pin file, so that a write of it can stop part way. FILE must end up
# whole: the old pin when the tool fails, the new one when it succeeds.
pad() {
    awk 'BEGIN { for (i = 1; i <= 1024; i++) printf "# line %d of a long file, so that its write can stop part way\n", i }' >> "$1"
}
common "$T/old.sh" "$OLD_TAG" "$OLD_SUM"
pad "$T/old.sh"
common "$T/new.sh" "$TAG" "$SUMX"
pad "$T/new.sh"
# state FILE -- old, new or partial.
state() {
    case "$(_h < "$1")" in
        "$(_h < "$T/old.sh")") echo old ;;
        "$(_h < "$T/new.sh")") echo new ;;
        *) echo partial ;;
    esac
}
# A cat that stops at 4 KiB, as on a disk that fills while it copies.
mkdir -p "$T/fullbin"
printf '#!/bin/sh\nulimit -f 8\ntrap "" XFSZ\nexec %s "$@"\n' "$(command -v cat)" > "$T/fullbin/cat"
chmod 0755 "$T/fullbin/cat"
cp "$T/old.sh" "$C"
chmod 0640 "$C"
PATH="$T/fullbin:$PATH" run "$TAG" --no-run-check --common "$C" --release-dir "$T/rel"
check "a copy that stops part way: the file is whole" \
    "$(if [ "$RC" -eq 0 ]; then echo new; else echo old; fi)" "$(state "$C")"
check "a copy that stops part way: the file keeps its mode" "-rw-r-----" "$(ls -l "$C" | cut -c1-10)"
# Every write of the tool stops at 32 KiB, as on a disk that fills while the
# new content is written.
cp "$T/old.sh" "$C"
RC=0
ERR=""
OUT="$(ulimit -f 32; trap '' XFSZ
    TN_RELEASE_KEYS_DIR="$KEYS" TMPDIR="$T/tmp" "${BASH:-bash}" "$TOOL" "$TAG" --no-run-check \
        --common "$C" --release-dir "$T/rel" 2>&1)" || RC=$?
expect "a write that stops part way" 2 "pin-p2p-allow: could not write the two pin lines of ${C}"
check "a write that stops part way: the file is as it was" old "$(state "$C")"
set -- "$C".*
check "a write that stops part way: nothing is left beside the file" no "$(if [ -e "$1" ]; then echo yes; else echo no; fi)"
check "a write that stops part way: no work directory is left" no "$(work_left)"

# --- --check ------------------------------------------------------------------------
common "$C" "$TAG" "$SUMX"
run --check --common "$C" --release-dir "$T/rel"
expect "--check: ok" 0 \
    "pin: ok: TN_P2P_ALLOW_TARBALL_SHA256 is the hash the signed SHA256SUMS of tn-p2p-allow-sync ${TAG} gives the x86_64-unknown-linux-musl tarball" \
    "pin-p2p-allow: ok"
check "--check: no gh call" "" "$GHLOG"
check "--check: the file is unchanged" "$(cat "$T/want.sh")" "$(cat "$C")"
common "$C" "$TAG" "$SUMA"
run --check --common "$C" --release-dir "$T/rel"
expect "--check: another hash is refused" 1 \
    "pin: refused: TN_P2P_ALLOW_TARBALL_SHA256 is ${SUMA}, but the signed SHA256SUMS of tn-p2p-allow-sync ${TAG} gives the tarball ${SUMX}"
common "$C" "$TAG" ""
run --check --common "$C" --release-dir "$T/rel"
expect "--check: an empty hash is refused" 1 "pin: refused: TN_P2P_ALLOW_TARBALL_SHA256 is empty"
run --check --release-dir "$T/rel"
expect "--check: reads lib/common.sh by default" 2 \
    "pin: ${REAL_COMMON} holds TN_P2P_ALLOW_VERSION ${OLD_TAG}" \
    "sums: cannot check: ${T}/rel/${OLD_TAG}/SHA256SUMS is not a regular file" \
    "pin-p2p-allow: the check could not run; ${REAL_COMMON} was not changed"
check "--check: no work directory is left" no "$(work_left)"

# --- the signature and the shape --------------------------------------------------------
common "$C" "$OLD_TAG" "$OLD_SUM"
BAD=v9.9.8
release "$T/rel" "$BAD" "${SUMX}  tn-p2p-allow-sync-${BAD}-x86_64-unknown-linux-musl.tar.gz"
printf '%s  %s\n' "$SUMA" "tn-p2p-allow-sync-${BAD}-x86_64-unknown-linux-musl.tar.gz" > "$T/rel/$BAD/SHA256SUMS"
run "$BAD" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a signature over other content is refused" 1 \
    "sums: refused: tn-p2p-allow-sync ${BAD}: SHA256SUMS is not verified: a signature does not match SHA256SUMS (BADSIG)"
UNK=v9.9.7
mkdir -p "$T/rel/$UNK"
printf '%s  %s\n' "$SUMX" "tn-p2p-allow-sync-${UNK}-x86_64-unknown-linux-musl.tar.gz" > "$T/rel/$UNK/SHA256SUMS"
sign_file "$T/rel/$UNK/SHA256SUMS" other
run "$UNK" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a signature by a key outside the keys directory is refused" 1 \
    "SHA256SUMS is not verified: no good signature by a key in ${T}/keys; it is signed only by key" \
    "which is not there"
EXTRA=v9.9.6
release "$T/rel" "$EXTRA" "${SUMX}  tn-p2p-allow-sync-${EXTRA}-x86_64-unknown-linux-musl.tar.gz" "${SUMA}  README.md"
run "$EXTRA" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a second name in SHA256SUMS is refused" 1 \
    "sums: refused: tn-p2p-allow-sync ${EXTRA}: SHA256SUMS names README.md, which is not part of a tn-p2p-allow-sync release"
ARM=v9.9.5
release "$T/rel" "$ARM" "${SUMA}  tn-p2p-allow-sync-${ARM}-aarch64-unknown-linux-musl.tar.gz"
run "$ARM" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a SHA256SUMS without the x86_64 tarball is refused" 1 \
    "sums: refused: tn-p2p-allow-sync ${ARM}: SHA256SUMS does not name tn-p2p-allow-sync-${ARM}-x86_64-unknown-linux-musl.tar.gz, the one tarball the scripts install"
NOTAR=v9.9.3
release "$T/rel" "$NOTAR" "${SUMX}  tn-p2p-allow-sync-${NOTAR}-x86_64-unknown-linux-musl.tar.gz"
run "$NOTAR" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a release without the tarball its SHA256SUMS names" 2 \
    "sums: ok: SHA256SUMS.asc of tn-p2p-allow-sync ${NOTAR} verifies" \
    "tarball: cannot check: ${T}/rel/${NOTAR}/tn-p2p-allow-sync-${NOTAR}-x86_64-unknown-linux-musl.tar.gz is not a regular file" \
    "pin-p2p-allow: the check could not run; ${C} was not changed"
OTHER=v9.9.2
SUMO="$(tarball "$T/rel" "$OTHER")"
release "$T/rel" "$OTHER" "${SUMX}  tn-p2p-allow-sync-${OTHER}-x86_64-unknown-linux-musl.tar.gz"
run "$OTHER" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a tarball with other bytes than its line is refused" 1 \
    "tarball: refused: tn-p2p-allow-sync ${OTHER}: tn-p2p-allow-sync-${OTHER}-x86_64-unknown-linux-musl.tar.gz has the sha256 ${SUMO}, but SHA256SUMS gives it ${SUMX}"
MEMB=v9.9.1
SUMM="$(tarball "$T/rel" "$MEMB" README.md)"
release "$T/rel" "$MEMB" "${SUMM}  tn-p2p-allow-sync-${MEMB}-x86_64-unknown-linux-musl.tar.gz"
run "$MEMB" --no-run-check --common "$C" --release-dir "$T/rel"
expect "a tarball with a file the installer does not take is refused" 1 \
    "tarball: refused: tn-p2p-allow-sync ${MEMB}: tn-p2p-allow-sync-${MEMB}-x86_64-unknown-linux-musl.tar.gz must hold exactly tn-p2p-allow-sync (a regular file), LICENSE-APACHE, LICENSE-MIT and NOTICE under tn-p2p-allow-sync-${MEMB}-x86_64-unknown-linux-musl/"
run v9.9.4 --no-run-check --common "$C" --release-dir "$T/rel"
expect "a release that is not in the directory" 2 \
    "sums: cannot check: ${T}/rel/v9.9.4/SHA256SUMS is not a regular file" \
    "pin-p2p-allow: the check could not run; ${C} was not changed"
KEYS="$T/nokeys"
run "$TAG" --no-run-check --common "$C" --release-dir "$T/rel"
expect "no release key" 2 "sums: cannot check: no release key in ${T}/nokeys (*.asc)"
KEYS="$T/keys"
check "refusals: the pin is unchanged" "$OLD_TAG" "$(var "$C" TN_P2P_ALLOW_VERSION)"
check "refusals: no work directory is left" no "$(work_left)"

# --- gh: the release and its run -------------------------------------------------------
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: a published release with a green run" 0 \
    "release: ok: ${SLUG} ${TAG} is published (https://github.example.invalid/release/${TAG})" \
    "run: ok: release.yaml completed with conclusion success and verify-release green (https://github.example.invalid/actions/runs/7)" \
    "pin: written: TN_P2P_ALLOW_VERSION ${OLD_TAG} -> ${TAG}" \
    "Release: https://github.example.invalid/release/${TAG}" \
    "Release workflow, green: https://github.example.invalid/actions/runs/7"
check "gh: release view, run list and run view, in that order" "release view ${TAG}
run list --repo
run view 7
api repos/${SLUG}/actions/runs/7 --jq" "$(gh_calls)"
says "gh: run list asks for the release event of the tag" \
    " --workflow release.yaml --event release --branch ${TAG} --limit 1 " "$GHLOG"
common "$C" "$OLD_TAG" "$OLD_SUM"
export GH_REL="true false https://github.example.invalid/release/${TAG}"
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: a draft release is refused" 1 "release: refused: ${SLUG} ${TAG} is a draft, not a published release"
check "gh: a draft stops before the run" "release view ${TAG}" "$(gh_calls)"
export GH_REL=fail
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: release view failing is exit 2" 2 "release: cannot check: gh release view ${TAG} --repo ${SLUG} failed"
unset GH_REL
export GH_LIST=""
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: no run of the release event" 1 \
    "run: refused: no release.yaml run of the release event for ${TAG}" \
    "gh workflow run release.yaml --repo ${SLUG} --ref main -f tag=${TAG} -f mode=verify" \
    "bash tools/pin-p2p-allow.sh ${TAG} --run-url https://github.com/${SLUG}/actions/runs/<id>"
export GH_LIST=fail
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: run list failing is exit 2" 2 "run: cannot check: gh run list --repo ${SLUG} --workflow release.yaml --event release --branch ${TAG} failed"
unset GH_LIST
export GH_VIEW="in_progress null https://github.example.invalid/actions/runs/7 null"
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: a run still in progress is refused" 1 \
    "run: refused: run https://github.example.invalid/actions/runs/7 is in_progress, not completed"
export GH_VIEW="completed failure https://github.example.invalid/actions/runs/7 failure"
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: a failed run is refused" 1 \
    "run: refused: run https://github.example.invalid/actions/runs/7 concluded failure, not success"
export GH_VIEW="completed success https://github.example.invalid/actions/runs/7 skipped"
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: a run without a green verify-release job is refused" 1 \
    "run: refused: run https://github.example.invalid/actions/runs/7 has no green verify-release job (skipped)"
export GH_VIEW="completed success https://github.example.invalid/actions/runs/7"
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: a run without the verify-release job is refused" 1 "has no green verify-release job (no such job)"
export GH_VIEW=fail
run "$TAG" --common "$C" --release-dir "$T/rel"
expect "gh: run view failing is exit 2" 2 "run: cannot check: gh run view 7 --repo ${SLUG} failed"
unset GH_VIEW
check "gh: nothing written across the refusals" "$OLD_TAG" "$(var "$C" TN_P2P_ALLOW_VERSION)"
check "gh: nothing fetched for the refusals" "" "$CURLLOG"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "https://github.com/${SLUG}/actions/runs/42"
expect "gh: --run-url names the run" 0 \
    "run: ok: release.yaml completed with conclusion success and verify-release green (https://github.example.invalid/actions/runs/42)" \
    "Release workflow, green: https://github.example.invalid/actions/runs/42"
check "gh: --run-url skips run list" "release view ${TAG}
run view 42
api repos/${SLUG}/actions/runs/42 --jq" "$(gh_calls)"

common "$C" "$OLD_TAG" "$OLD_SUM"
RUN_URL="https://github.com/${SLUG}/actions/runs/42"
export GH_RUN_META=".github/workflows/release.yaml release v9.9.8"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "$RUN_URL"
expect "gh: an earlier successful release is refused" 1 "verified release v9.9.8, expected ${TAG}"
export GH_RUN_META=".github/workflows/other.yaml release ${TAG}"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "$RUN_URL"
expect "gh: the release workflow is required" 1 "did not run release.yaml"
unset GH_RUN_META
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "https://github.com/other/repo/actions/runs/42"
expect "gh: an unrelated run URL is refused" 2 "--run-url must name an Actions run in ${SLUG}"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "https://github.com/other/repo/actions/runs/42/job/4242"
expect "gh: a job of an unrelated run is refused" 2 "--run-url must name an Actions run in ${SLUG}"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "${RUN_URL}/usage"
expect "gh: another page of the run is refused" 2 "--run-url must name an Actions run in ${SLUG}"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "${RUN_URL}/attempts/2"
expect "gh: the URL of an attempt names its run" 0 "verify-release green"
check "gh: an attempt's URL asks gh for the run" "release view ${TAG}
run view 42
api repos/${SLUG}/actions/runs/42 --jq" "$(gh_calls)"
common "$C" "$OLD_TAG" "$OLD_SUM"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "${RUN_URL}/job/4242?pr=7"
expect "gh: the URL of a job names its run" 0 "verify-release green"
common "$C" "$OLD_TAG" "$OLD_SUM"

export GH_RUN_META=".github/workflows/release.yaml workflow_dispatch main"
export GH_VERIFY_LOG=""
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "$RUN_URL"
expect "gh: the dispatch must identify the tag" 1 "does not verify requested tag ${TAG}"
GH_VERIFY_LOG="$(printf 'verify-release\tUNKNOWN STEP\t2026-12-01T20:18:05.7800609Z   RELEASE_TAG: v9.9.8')"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "$RUN_URL"
expect "gh: a dispatch for a different tag is refused" 1 "does not verify requested tag ${TAG}"
check "gh: refusals leave the old pin" "$OLD_TAG" "$(var "$C" TN_P2P_ALLOW_VERSION)"
GH_VERIFY_LOG="$(printf 'verify-release\tUNKNOWN STEP\t2026-12-01T20:18:05.7800609Z   RELEASE_TAG: %s' "$TAG")"
run "$TAG" --common "$C" --release-dir "$T/rel" --run-url "$RUN_URL"
expect "gh: a dispatch for the requested tag is accepted" 0 "verify-release green"
says "gh: the verification log uses the verified job id" "--job 4242 --log" "$GHLOG"
unset GH_RUN_META GH_VERIFY_LOG
check "gh: no work directory is left" no "$(work_left)"

# --- online ------------------------------------------------------------------------------
common "$C" "$OLD_TAG" "$OLD_SUM"
mkdir -p "$T/srv/$TAG"
cp "$T/rel/$TAG/SHA256SUMS" "$T/rel/$TAG/SHA256SUMS.asc" "$T/rel/$TAG/$TARX" "$T/srv/$TAG/"
run "$TAG" --no-run-check --common "$C" --base-url https://fixture.invalid/
expect "online: the pin moves" 0 "pin: written: TN_P2P_ALLOW_VERSION ${OLD_TAG} -> ${TAG}"
check "online: SHA256SUMS, SHA256SUMS.asc and the tarball come over https, within the host's limits" \
    "=https https://fixture.invalid/${TAG}/SHA256SUMS 1048576 60
=https https://fixture.invalid/${TAG}/SHA256SUMS.asc 1048576 60
=https https://fixture.invalid/${TAG}/${TARX} 67108864 600" "$CURLLOG"
check "online: the file holds the new pin and nothing else changed" "$(cat "$T/want.sh")" "$(cat "$C")"
run v9.9.4 --no-run-check --common "$C" --base-url https://fixture.invalid
expect "online: a release that is not there is exit 2" 2 \
    "sums: cannot check: could not download https://fixture.invalid/v9.9.4/SHA256SUMS"
common "$C" "$OLD_TAG" "$OLD_SUM"
mkdir -p "$T/srv/$NOTAR"
cp "$T/rel/$NOTAR/SHA256SUMS" "$T/rel/$NOTAR/SHA256SUMS.asc" "$T/srv/$NOTAR/"
run "$NOTAR" --no-run-check --common "$C" --base-url https://fixture.invalid
expect "online: a release without its tarball is exit 2" 2 \
    "tarball: cannot check: could not download https://fixture.invalid/${NOTAR}/tn-p2p-allow-sync-${NOTAR}-x86_64-unknown-linux-musl.tar.gz"
check "online: the pin is unchanged" "$OLD_TAG" "$(var "$C" TN_P2P_ALLOW_VERSION)"
check "online: no work directory is left" no "$(work_left)"
check "the real lib/common.sh is untouched at the end" "$REAL_BEFORE" "$(_h < "$REAL_COMMON")"

finish
