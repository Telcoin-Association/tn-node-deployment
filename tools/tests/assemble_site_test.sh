#!/usr/bin/env bash
# =============================================================================
# tools/tests/assemble_site_test.sh -- fixture test for tools/assemble-site.sh
#
# Builds a git repository in the temp dir with four signed script releases:
#   scripts-v1.0.0  serial 1, key1, on main  (carried forward)
#   scripts-v1.1.0  serial 2, key2, on main  (left out: key2 is not a release key)
#   scripts-v1.2.0  serial 3, key1, on side  (left out: not on origin/main)
#   scripts-v2.0.0  serial 4, key1, on main  (the release that is published)
# and runs the tool in it. A curl shim serves the live site from files in
# $T/stub and logs every URL. Signing as in tools/tests/signing.sh (real gpg,
# or a fake gpg where GnuPG is absent).
# No network, no root, nothing outside the temp dir.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
BIN="$T/bin"
W="$T/repo"
STUB="$T/stub"
CURL_LOG="$T/curl.log"
LIVE="https://site.example"
mkdir -p "$BIN" "$T/home" "$T/tmp" "$STUB"

if ! command -v git >/dev/null 2>&1; then
    skip "assemble-site.sh" "git is not installed"
    finish
fi

# Git reads no config of the user or the host.
: > "$T/gitconfig"
export HOME="$T/home" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$T/gitconfig"
export PATH="$BIN:$PATH" STUB CURL_LOG

# shellcheck source=tools/tests/signing.sh
. "$TN_TEST_DIR/signing.sh"
FPR1="$(newkey key1)"
FPR2="$(newkey key2)"

# --- curl shim -------------------------------------------------------------------
# STUB/NAME.code holds the HTTP code for the URL .../NAME, STUB/NAME.body the
# body. An empty code file: curl cannot reach the host.
cat > "$BIN/curl" <<'EOF'
#!/bin/sh
case " $* " in
    *" --proto =https --tlsv1.2 "*) how="https-only" ;;
    *) how="loose" ;;
esac
out="" url=""
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out="$2"; shift ;;
        *) url="$1" ;;
    esac
    shift
done
echo "$how $url" >> "$CURL_LOG"
name="${url##*/}"
if [ ! -s "$STUB/$name.code" ]; then
    echo "curl: (6) Could not resolve host" >&2
    exit 6
fi
cp "$STUB/$name.body" "$out"
cat "$STUB/$name.code"
EOF
chmod 0755 "$BIN/curl"

# --- helpers ---------------------------------------------------------------------

sha() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1"
    else
        shasum -a 256 "$1"
    fi | awk '{print $1}'
}

g() {
    git -C "$W" "$@"
}

# manifest TAG SERIAL [DATE]: a manifest for W/install.sh.
manifest() {
    printf 'format=1\nrelease=%s\nserial=%s\nmin_updater=2.2.2\ndate=%s\nexpires=2099-12-31T00:00:00Z\nsha256  %s  install.sh\n' \
        "$1" "$2" "${3:-2026-11-30T00:00:00Z}" "$(sha "$W/install.sh")"
}

# release VER SERIAL KEYFPR: commit release VER and tag it, signed by KEYFPR.
release() {
    local tag="scripts-v$1"
    printf '#!/bin/sh\nreadonly TN_SCRIPTS_TAG="%s"\necho "release %s"\n' "$tag" "$1" > "$W/install.sh"
    manifest "$tag" "$2" > "$W/MANIFEST"
    printf 'placeholder signature for %s\n' "$tag" > "$W/MANIFEST.asc"
    g add -A && g commit -q -m "release $tag" && g tag -s -u "$3!" -m "$tag" "$tag"
}

# stub NAME [CODE] [BODYFILE]: the answer of the live site for NAME (empty body
# without BODYFILE). No CODE: curl fails.
stub() {
    printf '%s' "${2:-}" > "$STUB/$1.code"
    if [[ $# -ge 3 ]]; then
        cp "$3" "$STUB/$1.body"
    else
        : > "$STUB/$1.body"
    fi
}

# run_tool ARGS...: run the tool in W. RES holds stdout and stderr, RC the status.
run_tool() {
    RES="$(cd "$W" && TMPDIR="$T/tmp" "$BASH" tools/assemble-site.sh "$@" 2>&1)"
    RC=$?
}

# site ARGS...: run_tool with a new --out dir, SITE.
N=0
site() {
    N=$((N + 1))
    SITE="$T/site$N"
    : > "$CURL_LOG"
    run_tool --out "$SITE" "$@"
}

# present NAME DIR PATH...: every PATH exists under DIR.
present() {
    local name="$1" dir="$2" p lost=""
    shift 2
    for p in "$@"; do
        [[ -e "$dir/$p" ]] || lost="$lost $p"
    done
    check "$name" "" "$lost"
}

# missing NAME DIR PATH...: no PATH exists under DIR.
missing() {
    local name="$1" dir="$2" p found=""
    shift 2
    for p in "$@"; do
        [[ ! -e "$dir/$p" ]] || found="$found $p"
    done
    check "$name" "" "$found"
}

# empty NAME DIR: DIR is absent or empty.
empty() {
    check "$1" "" "$(ls -A "$2" 2>/dev/null)"
}

# same NAME FILE1 FILE2: the two files are byte-identical.
same() {
    cmp -s "$2" "$3"
    check_rc "$1" 0 "$?"
}

# count PREFIX: the number of lines of RES that start with PREFIX.
count() {
    awk -v p="$1" 'index($0, p) == 1 {n++} END {print n + 0}' <<< "$RES"
}

# --- fixture repository ------------------------------------------------------------
mkdir -p "$W/tools" "$W/lib/release-keys"
cp "$TN_TEST_REPO/tools/assemble-site.sh" "$TN_TEST_REPO/tools/check-release-tag.sh" "$W/tools/"
cp "$T/key1.asc" "$W/lib/release-keys/"
git init -q "$W" \
    && g symbolic-ref HEAD refs/heads/main \
    && g config user.name "Fixture" \
    && g config user.email "fixture@example.invalid"
check_rc "fixture: git init" 0 "$?"
release 1.0.0 1 "$FPR1"
check_rc "fixture: scripts-v1.0.0" 0 "$?"
cp "$W/MANIFEST" "$T/MANIFEST-1.0.0"
release 1.1.0 2 "$FPR2"
check_rc "fixture: scripts-v1.1.0" 0 "$?"
g checkout -q -b side && release 1.2.0 3 "$FPR1"
check_rc "fixture: scripts-v1.2.0 on side" 0 "$?"
g checkout -q main && release 2.0.0 4 "$FPR1" && g update-ref refs/remotes/origin/main main
check_rc "fixture: scripts-v2.0.0 and origin/main" 0 "$?"

# --- no --live -----------------------------------------------------------------------
site --tag scripts-v2.0.0
check_rc "no live: rc 0" 0 "$RC"
present "no live: site files" "$SITE" CNAME index.html install.sh MANIFEST MANIFEST.asc \
    scripts-v2.0.0/install.sh scripts-v2.0.0/MANIFEST scripts-v2.0.0/MANIFEST.asc
check "no live: CNAME" "install.telcoin.network" "$(cat "$SITE/CNAME")"
same "no live: index.html is install.sh" "$W/install.sh" "$SITE/index.html"
same "no live: install.sh" "$W/install.sh" "$SITE/install.sh"
same "no live: MANIFEST" "$W/MANIFEST" "$SITE/MANIFEST"
same "no live: scripts-v2.0.0/MANIFEST.asc" "$W/MANIFEST.asc" "$SITE/scripts-v2.0.0/MANIFEST.asc"
for f in install.sh MANIFEST MANIFEST.asc; do
    g show "scripts-v1.0.0:$f" > "$T/want"
    same "no live: scripts-v1.0.0/$f from the tag" "$T/want" "$SITE/scripts-v1.0.0/$f"
done
check_has "no live: 1.0.0 carried" "carried forward: scripts-v1.0.0 (serial 1)" "$RES"
check "no live: 1.1.0 left out by signature" "1" "$(count "WARN: scripts-v1.1.0 left out: signature: ")"
check_has "no live: 1.2.0 left out, not on main" \
    "WARN: scripts-v1.2.0 left out: on main: its commit is not an ancestor of origin/main" "$RES"
check "no live: two WARN lines" "2" "$(count "WARN: ")"
missing "no live: no copies of 1.1.0 or 1.2.0" "$SITE" scripts-v1.1.0 scripts-v1.2.0
check_has "no live: summary tag" "  tag:              scripts-v2.0.0" "$RES"
check_has "no live: summary serial" "  serial:           4" "$RES"
check_has "no live: summary live serial" "  live serial:      none" "$RES"
check_has "no live: summary copies" "  versioned copies: scripts-v1.0.0 scripts-v2.0.0" "$RES"
check "no live: no curl call" "" "$(cat "$CURL_LOG")"

# --- live MANIFEST ---------------------------------------------------------------------
stub install.sh
stub MANIFEST 200 "$T/MANIFEST-1.0.0"
site --tag scripts-v2.0.0 --live "$LIVE/"
check_rc "live older: rc 0" 0 "$RC"
check_has "live older: live line" "live: $LIVE/MANIFEST names scripts-v1.0.0 (serial 1)" "$RES"
check_has "live older: fresh line" "fresh: scripts-v2.0.0 (serial 4) is newer than scripts-v1.0.0 (serial 1)" "$RES"
check_has "live older: summary" "  live serial:      1 (scripts-v1.0.0)" "$RES"
check "live older: one https-only fetch" "https-only $LIVE/MANIFEST" "$(cat "$CURL_LOG")"
present "live older: site written" "$SITE" index.html scripts-v1.0.0/install.sh

stub MANIFEST 200 "$W/MANIFEST"
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "re-run: rc 0" 0 "$RC"
check_has "re-run: fresh line" \
    "fresh: scripts-v2.0.0 (serial 4) has the manifest the site serves for scripts-v2.0.0 (serial 4): a re-run" "$RES"

manifest scripts-v2.0.0 4 2026-12-01T00:00:00Z > "$T/MANIFEST-other"
stub MANIFEST 200 "$T/MANIFEST-other"
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "same serial, other manifest: rc 1" 1 "$RC"
check_has "same serial, other manifest: reason" \
    "assemble-site.sh: scripts-v2.0.0 (serial 4) reuses serial 4 with a different manifest than scripts-v2.0.0 (serial 4), which the site serves" "$RES"
empty "same serial, other manifest: no site" "$SITE"

manifest scripts-v3.0.0 9 > "$T/MANIFEST-3.0.0"
stub MANIFEST 200 "$T/MANIFEST-3.0.0"
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "live newer: rc 1" 1 "$RC"
check_has "live newer: reason" \
    "assemble-site.sh: scripts-v2.0.0 (serial 4) is older than the release the site serves: scripts-v3.0.0 (serial 9)" "$RES"
empty "live newer: no site" "$SITE"

# --- live install.sh only ---------------------------------------------------------------
g show scripts-v1.0.0:install.sh > "$T/install-1.0.0.sh"
stub MANIFEST 404
stub install.sh 200 "$T/install-1.0.0.sh"
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "live installer: rc 0" 0 "$RC"
check_has "live installer: live line" \
    "live: $LIVE/install.sh names scripts-v1.0.0; its MANIFEST here has serial 1" "$RES"
check_has "live installer: summary" "  live serial:      1 (scripts-v1.0.0)" "$RES"
check "live installer: both fetches https-only" \
    "https-only $LIVE/MANIFEST
https-only $LIVE/install.sh" "$(cat "$CURL_LOG")"

printf '#!/bin/sh\nreadonly TN_SCRIPTS_TAG="scripts-v9.9.9"\n' > "$T/install-9.9.9.sh"
stub install.sh 200 "$T/install-9.9.9.sh"
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "unknown live tag: rc 1" 1 "$RC"
check_has "unknown live tag: reason" \
    "assemble-site.sh: the site serves scripts-v9.9.9, a tag that is unknown here; restore that tag in this repository before publishing" "$RES"
empty "unknown live tag: no site" "$SITE"

stub install.sh 404
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "no live record: rc 0" 0 "$RC"
check_has "no live record: line" "no live record: $LIVE serves no MANIFEST and no install.sh" "$RES"
check_has "no live record: summary" "  live serial:      none" "$RES"

# --- live site errors -------------------------------------------------------------------
stub install.sh
stub MANIFEST 500
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "HTTP 500: rc 1" 1 "$RC"
check_has "HTTP 500: reason" "assemble-site.sh: $LIVE/MANIFEST answered HTTP 500; the freshness check cannot run" "$RES"
empty "HTTP 500: no site" "$SITE"

stub MANIFEST
site --tag scripts-v2.0.0 --live "$LIVE"
check_rc "curl failure: rc 1" 1 "$RC"
check_has "curl failure: reason" "assemble-site.sh: curl could not fetch $LIVE/MANIFEST" "$RES"
empty "curl failure: no site" "$SITE"

# --- --main, wrong tag, non-empty --out, usage --------------------------------------------
site --tag scripts-v2.0.0 --main side
check_rc "main side: rc 0" 0 "$RC"
check_has "main side: 1.2.0 carried" "carried forward: scripts-v1.2.0 (serial 3)" "$RES"
check_lacks "main side: no WARN for 1.2.0" "WARN: scripts-v1.2.0" "$RES"
present "main side: 1.2.0 copy" "$SITE" scripts-v1.2.0/install.sh scripts-v1.2.0/MANIFEST scripts-v1.2.0/MANIFEST.asc
check_has "main side: summary copies" \
    "  versioned copies: scripts-v1.0.0 scripts-v1.2.0 scripts-v2.0.0" "$RES"

site --tag scripts-v1.0.0
check_rc "wrong tag: rc 1" 1 "$RC"
check_has "wrong tag: reason" "assemble-site.sh: MANIFEST names release scripts-v2.0.0, not scripts-v1.0.0" "$RES"
empty "wrong tag: no site" "$SITE"

mkdir -p "$T/full"
printf 'keep\n' > "$T/full/keep"
run_tool --tag scripts-v2.0.0 --out "$T/full"
check_rc "non-empty out: rc 1" 1 "$RC"
check_has "non-empty out: reason" "assemble-site.sh: $T/full is not empty" "$RES"
check "non-empty out: untouched" "keep" "$(ls -A "$T/full")"

run_tool
check_rc "no args: rc 2" 2 "$RC"
check_has "no args: reason" "assemble-site.sh: --tag is required" "$RES"

site --tag v2.0.0
check_rc "bad tag: rc 2" 2 "$RC"
check_has "bad tag: reason" "assemble-site.sh: the tag must look like scripts-vX.Y.Z: v2.0.0" "$RES"

check "the tool leaves no temp files" "" "$(ls -A "$T/tmp")"

finish
