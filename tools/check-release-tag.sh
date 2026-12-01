#!/usr/bin/env bash
# =============================================================================
# tools/check-release-tag.sh -- check that a script release tag is signed by a
# release key
#
#   bash tools/check-release-tag.sh TAG [--keys DIR] [--git-dir DIR]
#
# Runs `git verify-tag --raw TAG` with a keyring made from DIR/*.asc (default
# lib/release-keys, under the current directory) and judges the gpg status
# lines the way tn_sig_verdict in tools/release-scripts.sh judges a manifest
# signature:
#   - GOODSIG followed by VALIDSIG counts once for the primary key fingerprint
#     that ends the VALIDSIG line, and only when that fingerprint is a primary
#     key of DIR/*.asc;
#   - BADSIG, EXPKEYSIG, REVKEYSIG or EXPSIG refuses;
#   - ERRSIG with code 9, or NO_PUBKEY, is a signature by a key that is not in
#     DIR: it counts for nothing; any other ERRSIG refuses.
# One good signature by a release key passes. The verdict comes from the status
# lines, never from the exit status of git.
#
# Before gpg runs, TAG must be an annotated tag object that carries a
# signature and names TAG in its tag header (a ref that points at the tag
# object of another release is refused). The keyring is built in a private
# GNUPGHOME (mode 700) that the EXIT trap removes: the keyring of the user
# plays no part. --git-dir DIR runs git with -C DIR. Needs git and gpg.
#
# Exit status: 0 TAG carries a good signature by a release key (one line on
# stdout names the key); 1 it does not, with a one-line reason on stderr (no
# such tag, a lightweight tag, an unsigned tag, a signature by a key outside
# DIR, a refused signature, no readable key); 2 usage error.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -u
set -o pipefail

readonly PROG="check-release-tag.sh"

TAG=""
KEYS="lib/release-keys"
REPO_DIR="."
GNUPG_TMP=""
FPRS=""
OTHERS=""

usage() {
    printf 'Usage: bash tools/check-release-tag.sh TAG [--keys DIR] [--git-dir DIR]\n'
}

usage_error() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    usage >&2
    exit 2
}

fail() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    exit 1
}

# cleanup -- stop any gpg daemon of the private home, then remove it.
cleanup() {
    if [[ -n "$GNUPG_TMP" && -d "$GNUPG_TMP" ]]; then
        if command -v gpgconf >/dev/null 2>&1; then
            GNUPGHOME="$GNUPG_TMP" gpgconf --kill all >/dev/null 2>&1
        fi
        rm -rf "$GNUPG_TMP"
    fi
}
trap cleanup EXIT

_git() {
    git -C "$REPO_DIR" "$@"
}

# key_fprs FILE -- the primary fingerprints of the keys in FILE, one per line.
# show-only reads the file and imports nothing.
key_fprs() {
    gpg --batch --no-tty --quiet --with-colons --import-options show-only \
        --import < "$1" 2>/dev/null \
        | awk -F: '$1 == "pub" { want = 1; next } $1 == "fpr" && want { print $10; want = 0 }'
}

# add_other ID -- note a signer outside the keyring by its long key id.
add_other() {
    local id="$1"
    if [[ ${#id} -gt 16 ]]; then
        id="${id:$((${#id} - 16))}"
    fi
    case " ${OTHERS} " in
        *" ${id} "*) ;;
        *) OTHERS="${OTHERS:+${OTHERS} }${id}" ;;
    esac
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --keys)
            [[ $# -ge 2 && -n "$2" ]] || usage_error "--keys needs a directory"
            KEYS="$2"
            shift 2
            ;;
        --git-dir)
            [[ $# -ge 2 && -n "$2" ]] || usage_error "--git-dir needs a directory"
            REPO_DIR="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            usage_error "unknown option: $1"
            ;;
        *)
            [[ -z "$TAG" ]] || usage_error "more than one tag given"
            TAG="$1"
            shift
            ;;
    esac
done
[[ -n "$TAG" ]] || usage_error "no tag given"
[[ "$KEYS" == / ]] || KEYS="${KEYS%/}"

command -v git >/dev/null 2>&1 || fail "git is not installed"
command -v gpg >/dev/null 2>&1 || fail "gpg is not installed (the signature check needs it)"
_git rev-parse --git-dir >/dev/null 2>&1 || fail "${REPO_DIR} is not a git repository"

# The tag itself: a signed tag object that names TAG.
git check-ref-format "refs/tags/${TAG}" || fail "${TAG} is not a valid tag name"
_git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null || fail "no tag ${TAG}"
otype="$(_git cat-file -t "refs/tags/${TAG}")" || fail "could not read tag ${TAG}"
[[ "$otype" == tag ]] || fail "${TAG} is a lightweight tag (a ${otype}, not a signed tag object)"
obj="$(_git cat-file tag "refs/tags/${TAG}")" || fail "could not read tag ${TAG}"
name="$(awk '/^$/ { exit } $1 == "tag" { sub(/^tag /, ""); print; exit }' <<< "$obj")"
[[ "$name" == "$TAG" ]] || fail "the tag object of ${TAG} names the tag ${name:-(none)}"
if ! awk '$0 == "-----BEGIN PGP SIGNATURE-----" || $0 == "-----BEGIN SSH SIGNATURE-----" \
    || $0 == "-----BEGIN SIGNED MESSAGE-----" { found = 1 } END { exit found ? 0 : 1 }' <<< "$obj"; then
    fail "${TAG} is an annotated tag with no signature"
fi

# The keyring: the keys of DIR/*.asc in a private home.
[[ -d "$KEYS" ]] || fail "no readable key: ${KEYS} is not a directory"
tmp="${TMPDIR:-/tmp}"
GNUPG_TMP="$(mktemp -d "${tmp%/}/tn-tag-keys.XXXXXX")" || fail "could not create a temp directory"
chmod 700 "$GNUPG_TMP" || fail "could not protect ${GNUPG_TMP}"
export GNUPGHOME="$GNUPG_TMP"
nfiles=0
for f in "$KEYS"/*.asc; do
    [[ -f "$f" ]] || continue
    nfiles=$((nfiles + 1))
    while IFS= read -r p; do
        if [[ "$p" =~ ^[0-9A-F]{40}$ ]]; then
            FPRS="${FPRS:+${FPRS} }${p}"
        fi
    done < <(key_fprs "$f")
    # The exit status is not checked: gpg can fail here on a warning (no agent)
    # after the key is in. A key that did not go in cannot verify the tag, so
    # the verdict below fails closed.
    gpg --batch --no-tty --quiet --import < "$f" >/dev/null 2>&1
done
[[ $nfiles -gt 0 ]] || fail "no readable key: ${KEYS} holds no .asc file"
[[ -n "$FPRS" ]] || fail "no readable key in ${KEYS}/*.asc"

# The verdict, from the status lines that git verify-tag --raw writes to stderr.
raw="$(_git verify-tag --raw "refs/tags/${TAG}" 2>&1 >/dev/null)"
good=0
bad=""
ok=""
while read -r t kw rest; do
    [[ "$t" == "[GNUPG:]" ]] || continue
    case "$kw" in
        BADSIG|EXPKEYSIG|REVKEYSIG|EXPSIG)
            read -r id x <<< "$rest"
            [[ -n "$bad" ]] || bad="${kw} ${id}"
            ;;
        NO_PUBKEY|ERRSIG)
            # ERRSIG <keyid> <pkalgo> <hashalgo> <class> <time> <code> [<fpr>]
            read -r id x x x x code x <<< "$rest"
            if [[ "$kw" == NO_PUBKEY ]]; then
                code=9
            fi
            if [[ "$code" != 9 || ! "$id" =~ ^[0-9A-F]{16,40}$ ]]; then
                [[ -n "$bad" ]] || bad="ERRSIG ${id} ${code}"
            else
                add_other "$id"
            fi
            ;;
        GOODSIG)
            good=1
            ;;
        VALIDSIG)
            fpr="${rest##* }"
            if [[ $good -eq 1 && "$fpr" =~ ^[0-9A-F]{40}$ ]]; then
                case " ${FPRS} " in
                    *" ${fpr} "*) ok="${ok:-${fpr}}" ;;
                    *) add_other "$fpr" ;;
                esac
            fi
            good=0
            ;;
    esac
done <<< "$raw"

if [[ -n "$bad" ]]; then
    fail "the signature of ${TAG} is refused: gpg reports ${bad}"
fi
if [[ -z "$ok" ]]; then
    case "$OTHERS" in
        "") fail "${TAG} carries no good signature by a key of ${KEYS}/*.asc" ;;
        *" "*) fail "${TAG} carries no good signature by a key of ${KEYS}/*.asc (signed by keys ${OTHERS})" ;;
        *) fail "${TAG} carries no good signature by a key of ${KEYS}/*.asc (signed by key ${OTHERS})" ;;
    esac
fi
printf '%s is signed by release key %s\n' "$TAG" "$ok"
exit 0
