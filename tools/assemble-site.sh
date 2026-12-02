#!/usr/bin/env bash
# =============================================================================
# tools/assemble-site.sh -- assemble the install.telcoin.network site for a
# signed script release, behind a freshness gate
#
#   bash tools/assemble-site.sh --tag TAG --out DIR [--live URL] [--main REF]
#
# Runs in the repository root of the tagged tree (the current directory). The
# publish-installer workflow runs it there after the tag signature and the
# manifest are checked.
#   1 manifest  MANIFEST must exist, name release TAG and hold a serial= that
#               is a positive integer. install.sh and MANIFEST.asc must exist.
#   2 fresh     with --live URL, find the release the site serves now. GET
#               URL/MANIFEST; 200: its serial= line. 404: GET URL/install.sh;
#               200: the tag of its TN_SCRIPTS_TAG line and the serial= of the
#               MANIFEST of that tag in this repository (a tag that is not here
#               fails: restore it before publishing). 404 on both: no live
#               record. Any other answer, or a curl failure, fails.
#               A serial higher than the live one passes. An equal serial passes
#               only when MANIFEST is byte-identical to the live manifest (a
#               re-run of the same release). A lower serial fails.
#   3 assemble  DIR (new or empty) gets index.html and install.sh (copies of
#               install.sh), MANIFEST, MANIFEST.asc, CNAME
#               (install.telcoin.network) and TAG/install.sh, TAG/MANIFEST,
#               TAG/MANIFEST.asc.
#   4 carry     every other scripts-v* tag, in version order, adds <tag>/
#               with install.sh, MANIFEST and MANIFEST.asc from its tree when
#               all hold: its commit is an ancestor of REF (default
#               origin/main); tools/check-release-tag.sh passes for it (with
#               the keys of this tree, so a tag signed by a retired key is left
#               out); its MANIFEST names it with a serial lower than this one;
#               the sha256 of its install.sh equals its MANIFEST row. A tag that
#               fails a check is left out with one WARN line and never fails
#               the run.
#   5 summary   the tag, the serial, the live serial (or none) and the
#               versioned copies.
#
# Exit status: 0 the site is in DIR; 1 a check refused or a step failed; 2
# usage error.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -u
set -o pipefail

readonly PROG="assemble-site.sh"
readonly TAG_RE='^scripts-v[0-9]+\.[0-9]+\.[0-9]+$'
readonly SERIAL_RE='^[1-9][0-9]*$'
readonly SITE_DOMAIN="install.telcoin.network"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAG=""
OUT=""
LIVE=""
MAIN="origin/main"
TMP=""
SERIAL=""
LIVE_SERIAL=""
LIVE_TAG=""
LIVE_MANIFEST=""
COPIES=""

usage() {
    printf 'Usage: bash tools/assemble-site.sh --tag TAG --out DIR [--live URL] [--main REF]\n'
}

usage_error() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    usage >&2
    exit 2
}

die() {
    printf '%s: %s\n' "$PROG" "$1" >&2
    exit 1
}

warn() {
    printf 'WARN: %s\n' "$1" >&2
}

cleanup() {
    if [[ -n "$TMP" && -d "$TMP" ]]; then
        rm -rf "$TMP"
    fi
}
trap cleanup EXIT

# header FILE KEY: the value of KEY=... in FILE; rc 1 when absent or repeated.
header() {
    local n
    n="$(awk -F= -v k="$2" '$1 == k {c++} END {print c + 0}' "$1")"
    [[ "$n" == "1" ]] || return 1
    awk -F= -v k="$2" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "$1"
}

# installer_tag FILE: the tag of the readonly TN_SCRIPTS_TAG="..." line.
installer_tag() {
    awk 'index($0, "readonly TN_SCRIPTS_TAG=\"") == 1 {
        s = substr($0, 26)
        i = index(s, "\"")
        if (i > 0) { print substr(s, 1, i - 1); exit }
    }' "$1"
}

_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1"
    else
        shasum -a 256 "$1"
    fi | awk '{print $1}'
}

# serial_cmp A B: lt, eq or gt. Both are positive integers without leading
# zeros, so the longer one is larger and equal lengths compare as text.
serial_cmp() {
    if [[ ${#1} -lt ${#2} ]]; then
        echo lt
    elif [[ ${#1} -gt ${#2} ]]; then
        echo gt
    elif [[ "$1" == "$2" ]]; then
        echo eq
    elif [[ "$1" < "$2" ]]; then
        echo lt
    else
        echo gt
    fi
}

# fetch URL FILE: GET URL into FILE and print the HTTP code; rc 1 when curl fails.
fetch() {
    local code
    if ! code="$(curl --proto '=https' --tlsv1.2 -sS --max-time 120 -o "$2" -w '%{http_code}' "$1")"; then
        return 1
    fi
    printf '%s\n' "$code"
}

# live_serial_of FILE WHERE: the serial= of the manifest FILE; dies when malformed.
live_serial_of() {
    local s
    s="$(header "$1" serial)" || die "${2} has no single serial= line"
    [[ "$s" =~ $SERIAL_RE ]] || die "the serial of ${2} is not a positive integer: ${s}"
    printf '%s\n' "$s"
}

# find_live: set LIVE_TAG, LIVE_SERIAL and LIVE_MANIFEST from the live site.
find_live() {
    local code
    code="$(fetch "${LIVE}/MANIFEST" "$TMP/live-MANIFEST")" || die "curl could not fetch ${LIVE}/MANIFEST"
    case "$code" in
        200)
            LIVE_MANIFEST="$TMP/live-MANIFEST"
            LIVE_SERIAL="$(live_serial_of "$LIVE_MANIFEST" "${LIVE}/MANIFEST")" || exit 1
            LIVE_TAG="$(header "$LIVE_MANIFEST" release)" || LIVE_TAG="(no release= line)"
            printf 'live: %s/MANIFEST names %s (serial %s)\n' "$LIVE" "$LIVE_TAG" "$LIVE_SERIAL"
            ;;
        404)
            code="$(fetch "${LIVE}/install.sh" "$TMP/live-install.sh")" || die "curl could not fetch ${LIVE}/install.sh"
            case "$code" in
                200)
                    LIVE_TAG="$(installer_tag "$TMP/live-install.sh")"
                    [[ "$LIVE_TAG" =~ $TAG_RE ]] \
                        || die "${LIVE}/install.sh names no tag of the form scripts-vX.Y.Z: ${LIVE_TAG:-(none)}"
                    git rev-parse -q --verify "refs/tags/${LIVE_TAG}" >/dev/null \
                        || die "the site serves ${LIVE_TAG}, a tag that is unknown here; restore that tag in this repository before publishing"
                    git show "refs/tags/${LIVE_TAG}:MANIFEST" > "$TMP/live-tag-MANIFEST" 2>/dev/null \
                        || die "tag ${LIVE_TAG}, which the site serves, has no MANIFEST"
                    LIVE_MANIFEST="$TMP/live-tag-MANIFEST"
                    LIVE_SERIAL="$(live_serial_of "$LIVE_MANIFEST" "the MANIFEST of ${LIVE_TAG}")" || exit 1
                    printf 'live: %s/install.sh names %s; its MANIFEST here has serial %s\n' \
                        "$LIVE" "$LIVE_TAG" "$LIVE_SERIAL"
                    ;;
                404)
                    printf 'no live record: %s serves no MANIFEST and no install.sh\n' "$LIVE"
                    ;;
                *)
                    die "${LIVE}/install.sh answered HTTP ${code}; the freshness check cannot run"
                    ;;
            esac
            ;;
        *)
            die "${LIVE}/MANIFEST answered HTTP ${code}; the freshness check cannot run"
            ;;
    esac
}

# check_fresh: compare SERIAL with LIVE_SERIAL; dies on a refusal.
check_fresh() {
    case "$(serial_cmp "$SERIAL" "$LIVE_SERIAL")" in
        gt)
            printf 'fresh: %s (serial %s) is newer than %s (serial %s)\n' "$TAG" "$SERIAL" "$LIVE_TAG" "$LIVE_SERIAL"
            ;;
        eq)
            cmp -s MANIFEST "$LIVE_MANIFEST" \
                || die "${TAG} (serial ${SERIAL}) reuses serial ${LIVE_SERIAL} with a different manifest than ${LIVE_TAG} (serial ${LIVE_SERIAL}), which the site serves"
            printf 'fresh: %s (serial %s) has the manifest the site serves for %s (serial %s): a re-run\n' \
                "$TAG" "$SERIAL" "$LIVE_TAG" "$LIVE_SERIAL"
            ;;
        *)
            die "${TAG} (serial ${SERIAL}) is older than the release the site serves: ${LIVE_TAG} (serial ${LIVE_SERIAL})"
            ;;
    esac
}

# carry_one TAG: copy the files of an older release into OUT/TAG when every
# check passes; otherwise print one WARN line and return 1.
carry_one() {
    local t="$1" d msg rel s row sum
    if [[ ! "$t" =~ $TAG_RE ]]; then
        warn "${t} left out: name: not of the form scripts-vX.Y.Z"
        return 1
    fi
    if ! git merge-base --is-ancestor "refs/tags/${t}^{commit}" "$MAIN" 2>/dev/null; then
        warn "${t} left out: on main: its commit is not an ancestor of ${MAIN}"
        return 1
    fi
    if ! msg="$(bash "$SCRIPT_DIR/check-release-tag.sh" "$t" 2>&1 >/dev/null)"; then
        msg="${msg%%$'\n'*}"
        warn "${t} left out: signature: ${msg#check-release-tag.sh: }"
        return 1
    fi
    d="$TMP/carry/${t}"
    mkdir -p "$d" || die "could not create ${d}"
    if ! git show "refs/tags/${t}:MANIFEST" > "$d/MANIFEST" 2>/dev/null; then
        warn "${t} left out: manifest: the tag has no MANIFEST"
        return 1
    fi
    rel="$(header "$d/MANIFEST" release)"
    if [[ "$rel" != "$t" ]]; then
        warn "${t} left out: manifest: its MANIFEST names release ${rel:-(none)}"
        return 1
    fi
    s="$(header "$d/MANIFEST" serial)"
    if [[ ! "$s" =~ $SERIAL_RE ]]; then
        warn "${t} left out: serial: its MANIFEST has no positive serial"
        return 1
    fi
    if [[ "$(serial_cmp "$s" "$SERIAL")" != lt ]]; then
        warn "${t} left out: serial: serial ${s} is not lower than ${SERIAL}"
        return 1
    fi
    if ! git show "refs/tags/${t}:install.sh" > "$d/install.sh" 2>/dev/null \
        || ! git show "refs/tags/${t}:MANIFEST.asc" > "$d/MANIFEST.asc" 2>/dev/null; then
        warn "${t} left out: files: the tag lacks install.sh or MANIFEST.asc"
        return 1
    fi
    row="$(awk '$1 == "sha256" && $3 == "install.sh" && NF == 3 { n++; h = $2 } END { if (n == 1) print h }' "$d/MANIFEST")"
    sum="$(_sha256 "$d/install.sh")"
    if [[ -z "$row" || "$sum" != "$row" ]]; then
        warn "${t} left out: sha256: install.sh does not match its MANIFEST row"
        return 1
    fi
    mkdir -p "${OUT}/${t}" || die "could not create ${OUT}/${t}"
    cp "$d/install.sh" "$d/MANIFEST" "$d/MANIFEST.asc" "${OUT}/${t}/" || die "could not write ${OUT}/${t}"
    COPIES="${COPIES:+${COPIES} }${t}"
    printf 'carried forward: %s (serial %s)\n' "$t" "$s"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --tag|--out|--live|--main)
            [[ $# -ge 2 && -n "$2" ]] || usage_error "$1 needs a value"
            case "$1" in
                --tag) TAG="$2" ;;
                --out) OUT="$2" ;;
                --live) LIVE="$2" ;;
                --main) MAIN="$2" ;;
            esac
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage_error "unknown argument: $1"
            ;;
    esac
done
[[ -n "$TAG" ]] || usage_error "--tag is required"
[[ -n "$OUT" ]] || usage_error "--out is required"
[[ "$TAG" =~ $TAG_RE ]] || usage_error "the tag must look like scripts-vX.Y.Z: ${TAG}"
while [[ "$LIVE" == */ ]]; do
    LIVE="${LIVE%/}"
done

ROOT="$(pwd)"
git rev-parse --git-dir >/dev/null 2>&1 || die "${ROOT} is not a git repository"

# 1 manifest
[[ -f MANIFEST ]] || die "no MANIFEST in ${ROOT}"
release="$(header MANIFEST release)" || die "MANIFEST has no single release= line"
[[ "$release" == "$TAG" ]] || die "MANIFEST names release ${release}, not ${TAG}"
SERIAL="$(header MANIFEST serial)" || die "MANIFEST has no single serial= line"
[[ "$SERIAL" =~ $SERIAL_RE ]] || die "the serial of MANIFEST is not a positive integer: ${SERIAL}"
[[ -f install.sh ]] || die "no install.sh in ${ROOT}"
[[ -f MANIFEST.asc ]] || die "no MANIFEST.asc in ${ROOT}"

tmp="${TMPDIR:-/tmp}"
TMP="$(mktemp -d "${tmp%/}/tn-site.XXXXXX")" || die "could not create a temp directory"

# 2 fresh
if [[ -n "$LIVE" ]]; then
    find_live
    if [[ -n "$LIVE_SERIAL" ]]; then
        check_fresh
    fi
fi

# 3 assemble
if [[ -e "$OUT" ]]; then
    [[ -d "$OUT" ]] || die "${OUT} exists and is not a directory"
    [[ -z "$(ls -A "$OUT")" ]] || die "${OUT} is not empty"
fi
mkdir -p "${OUT}/${TAG}" || die "could not create ${OUT}/${TAG}"
cp install.sh "${OUT}/index.html" \
    && cp install.sh "${OUT}/install.sh" \
    && cp MANIFEST "${OUT}/MANIFEST" \
    && cp MANIFEST.asc "${OUT}/MANIFEST.asc" \
    && cp install.sh MANIFEST MANIFEST.asc "${OUT}/${TAG}/" \
    && printf '%s\n' "$SITE_DOMAIN" > "${OUT}/CNAME" \
    || die "could not write the site into ${OUT}"

# 4 carry
others="$(git tag -l 'scripts-v*' --sort=version:refname)" || die "git tag -l failed"
if [[ -n "$others" && "$others" != "$TAG" ]]; then
    git rev-parse -q --verify "${MAIN}^{commit}" >/dev/null || die "--main ${MAIN} names no commit"
fi
while IFS= read -r t; do
    if [[ -n "$t" && "$t" != "$TAG" ]]; then
        carry_one "$t"
    fi
done <<< "$others"

# 5 summary
printf '\nsite assembled in %s\n' "$OUT"
printf '  tag:              %s\n' "$TAG"
printf '  serial:           %s\n' "$SERIAL"
if [[ -n "$LIVE_SERIAL" ]]; then
    printf '  live serial:      %s (%s)\n' "$LIVE_SERIAL" "$LIVE_TAG"
else
    printf '  live serial:      none\n'
fi
printf '  versioned copies: %s\n' "${COPIES:+${COPIES} }${TAG}"
exit 0
