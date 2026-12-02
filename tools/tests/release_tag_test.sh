#!/usr/bin/env bash
# =============================================================================
# tools/tests/release_tag_test.sh -- tools/check-release-tag.sh against the
# tags of a repository in the temp dir
#
#   bash tools/tests/release_tag_test.sh
#
# Makes a git repository in the temp dir with one commit and one tag of each
# kind: signed by the release key, lightweight, annotated with no signature,
# signed by a key outside the key directory, signed and then changed, and a
# second ref to the tag object of another tag. gpg is real where it can make
# and use a key here, else the fake of tools/tests/signing.sh (git signs and
# verifies through it). HOME and the global git configuration point into the
# temp dir, so the user's git settings play no part. Needs git; without it the
# file is SKIP. No network, nothing outside the temp dir.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

T="$TN_TEST_TMP"
BIN="$T/bin"
TOOL="$TN_TEST_REPO/tools/check-release-tag.sh"
mkdir -p "$BIN" "$T/home"

if ! command -v git >/dev/null 2>&1; then
    skip "check-release-tag.sh" "git absent"
    finish
fi

# shellcheck source=tools/tests/signing.sh
. "$TN_TEST_DIR/signing.sh"
FPR1="$(newkey key1)"
FPR2="$(newkey key2)"

# From here on the user's git configuration is not read.
export HOME="$T/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$T/home/.gitconfig"
: > "$GIT_CONFIG_GLOBAL"

# --- the fixture: one tag of each kind ------------------------------------------
W="$T/repo"
K="$T/keys"
E="$T/nokeys"
mkdir -p "$W/lib/release-keys" "$K" "$E"
cp "$T/key1.asc" "$W/lib/release-keys/key1.asc"
cp "$T/key1.asc" "$K/key1.asc"
gitw() { git -C "$W" -c user.name=test -c user.email=test@example.invalid "$@"; }
gitw init -q
printf 'fixture\n' > "$W/README"
gitw add README
gitw commit -q -m fixture
gitw tag -s -u "${FPR1}!" -m good good
gitw tag light
gitw tag -a -m unsigned unsigned
gitw tag -s -u "${FPR2}!" -m other other
# bad: signed by key1, then the message changes; the header still names bad.
gitw tag -s -u "${FPR1}!" -m bad bad
oid="$(gitw cat-file tag bad | awk '{ if ($0 == "bad") print "tampered"; else print }' | gitw hash-object -t tag -w --stdin)"
gitw update-ref refs/tags/bad "$oid"
# renamed: a second ref to the tag object of good.
gitw update-ref refs/tags/renamed "$(gitw rev-parse refs/tags/good)"

check "fixture: the object type of each tag" "good tag
light commit
unsigned tag
other tag
bad tag
renamed tag" "$(for t in good light unsigned other bad renamed; do printf '%s %s\n' "$t" "$(gitw cat-file -t "refs/tags/$t" 2>&1)"; done)"
check "fixture: bad carries the changed message" "tampered" "$(gitw cat-file tag bad | awk '$0 == "tampered"')"

# run ARGS... -- run the tool from the temp dir; OUT and RC get its output and status.
run() {
    OUT="$(cd "$T" && "$BASH" "$TOOL" "$@" 2>&1)"
    RC=$?
}
P="check-release-tag.sh: "

# --- pass -----------------------------------------------------------------------
run good --git-dir "$W" --keys "$K"
check_rc "good: passes" 0 "$RC"
check "good: names the release key" "good is signed by release key $FPR1" "$OUT"

run good --git-dir "$W" --keys "$K/"
check_rc "good, key directory with a trailing slash: passes" 0 "$RC"

OUT="$(cd "$W" && "$BASH" "$TOOL" good 2>&1)"
RC=$?
check_rc "good, default key directory and repository: passes" 0 "$RC"
check "good, default key directory and repository: names the release key" "good is signed by release key $FPR1" "$OUT"

# --- refused --------------------------------------------------------------------
run light --git-dir "$W" --keys "$K"
check_rc "lightweight tag: refused" 1 "$RC"
check_has "lightweight tag: says why" "${P}light is a lightweight tag (a commit, not a signed tag object)" "$OUT"

run unsigned --git-dir "$W" --keys "$K"
check_rc "unsigned tag: refused" 1 "$RC"
check_has "unsigned tag: says why" "${P}unsigned is an annotated tag with no signature" "$OUT"

run other --git-dir "$W" --keys "$K"
check_rc "tag signed by another key: refused" 1 "$RC"
check_has "tag signed by another key: names the signer" \
    "${P}other carries no good signature by a key of $K/*.asc (signed by key ${FPR2:24})" "$OUT"

run bad --git-dir "$W" --keys "$K"
check_rc "tag changed after signing: refused" 1 "$RC"
check_has "tag changed after signing: BADSIG" "${P}the signature of bad is refused: gpg reports BADSIG ${FPR1:24}" "$OUT"

run renamed --git-dir "$W" --keys "$K"
check_rc "ref to the tag object of another tag: refused" 1 "$RC"
check_has "ref to the tag object of another tag: says why" "${P}the tag object of renamed names the tag good" "$OUT"

run nosuch --git-dir "$W" --keys "$K"
check_rc "no such tag: refused" 1 "$RC"
check_has "no such tag: says why" "${P}no tag nosuch" "$OUT"

# --- no readable key ------------------------------------------------------------
run good --git-dir "$W" --keys "$T/absent"
check_rc "key directory absent: refused" 1 "$RC"
check_has "key directory absent: says why" "${P}no readable key: $T/absent is not a directory" "$OUT"

run good --git-dir "$W" --keys "$E"
check_rc "no .asc file: refused" 1 "$RC"
check_has "no .asc file: says why" "${P}no readable key: $E holds no .asc file" "$OUT"

printf 'not a key\n' > "$E/junk.asc"
run good --git-dir "$W" --keys "$E"
check_rc "no key in the .asc file: refused" 1 "$RC"
check_has "no key in the .asc file: says why" "${P}no readable key in $E/*.asc" "$OUT"

# --- usage ----------------------------------------------------------------------
run
check_rc "no arguments: usage error" 2 "$RC"
check_has "no arguments: says why" "${P}no tag given" "$OUT"

run good --bogus
check_rc "unknown option: usage error" 2 "$RC"
check_has "unknown option: says why" "${P}unknown option: --bogus" "$OUT"

# Stop the gpg agent of the test home (real gpg only).
if [[ $REAL_GPG -eq 1 ]] && command -v gpgconf >/dev/null 2>&1; then
    gpgconf --kill all >/dev/null 2>&1
fi

finish
