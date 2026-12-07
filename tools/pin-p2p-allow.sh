#!/usr/bin/env bash
# =============================================================================
# tools/pin-p2p-allow.sh -- move the tn-p2p-allow-sync pin of lib/common.sh to
# a verified release, or check the pin it holds
#
#   bash tools/pin-p2p-allow.sh TAG [--run-url URL | --no-run-check] [OPTIONS]
#   bash tools/pin-p2p-allow.sh --check [OPTIONS]
#   OPTIONS: [--common FILE] [--release-dir DIR | --base-url URL]
#
# lib/common.sh pins the tn-p2p-allow-sync release every host installs:
# TN_P2P_ALLOW_VERSION names the tag and TN_P2P_ALLOW_TARBALL_SHA256 the sha256
# of its x86_64-unknown-linux-musl tarball, from the release's signed
# SHA256SUMS. The pin moves only in a chore commit of a scripts release. This
# tool moves it after it has checked the release files the way a host checks
# them before an install, with the same functions of lib/common.sh. It does
# not run the binary: the --version check a host makes as the build account,
# and the install itself, happen on the host only. In this order:
#   1. gh: release TAG of Telcoin-Association/tn-p2p-allow-sync is published
#      (not a draft), and its release workflow run (the run of the "release"
#      event for TAG) completed with conclusion success and a green
#      verify-release job. A release published with GITHUB_TOKEN starts no
#      such run: the tool prints the dispatch and accepts its green run URL
#      when the verification job log identifies TAG. --no-run-check skips this step;
#      the commit message then says the run was not checked.
#   2. SHA256SUMS and SHA256SUMS.asc of TAG are downloaded over https, and the
#      signature is verified against lib/release-keys by _tn_release_keyring
#      and _tn_release_sig_ok of lib/common.sh, the verdict a host gives it.
#   3. SHA256SUMS must have the shape the installer takes, one tarball line
#      and nothing else (_tn_release_sums_shape), and that tarball must be
#      the x86_64 one.
#   4. That tarball is downloaded the same way, within the limits a host sets
#      on it (64 MiB, 600 s), and must have the sha256 of its line and hold
#      exactly tn-p2p-allow-sync (a regular file), LICENSE-APACHE, LICENSE-MIT
#      and NOTICE under its top directory (tn_release_extract_binary, the
#      host's member check). A release without it cannot be checked (exit 2).
#   5. The two readonly lines of lib/common.sh are rewritten with TAG and the
#      hash of that line; nothing else in the file changes. A pin that already
#      holds both values is left as it is; TAG pinned with another hash is
#      refused, since a release's tarball does not change under its tag. The
#      new content is written to a file beside lib/common.sh and renamed over
#      it, so a write that fails or is interrupted leaves the file as it was.
#   6. The lines of README.md, OPERATOR.md and CHANGELOG.md that name the old
#      tag are listed, with the COMMON_VERSION bump the chore commit carries,
#      and the commit message is printed, with the release and run URLs.
#      lib/common.sh.sha256 is left alone: the chore(release) commit refreshes
#      the sidecars (tools/gen-checksums.sh).
#
# --check runs steps 2 and 3 for the pin lib/common.sh holds and refuses when
# TN_P2P_ALLOW_TARBALL_SHA256 is not the hash the signed SHA256SUMS gives the
# tarball. It never runs gh and writes nothing.
#
# Two sources. Online, the default, downloads <URL>/<tag>/<file> with curl; URL
# is --base-url, else TN_P2P_ALLOW_BASE_URL of lib/common.sh (the
# tn-p2p-allow-sync GitHub releases). Offline, --release-dir DIR reads
# DIR/<tag>/<file>, regular files, and needs no network and no curl.
# --common FILE reads and writes the pin lines of FILE instead of those of
# lib/common.sh; the helpers always come from the lib/common.sh beside this
# tool.
#
# Environment:
#   TN_RELEASE_KEYS_DIR  release keys to verify against instead of
#                        lib/release-keys (the test hook of lib/common.sh).
#                        Without --release-dir, refused for every URL on the
#                        host of TN_P2P_ALLOW_BASE_URL, whatever the path and
#                        however the host is spelled (letter case, a user
#                        part, a port, www., a trailing dot), and for a host
#                        written with a %-escape or a non-ASCII letter, so a
#                        published release is never judged against other
#                        keys. The commit message names the directory when it
#                        is set.
#   TMPDIR               where the work directory is made (default /tmp)
#
# Exit status:
#   0  the pin was written, already held TAG's values, or (--check) holds the
#      hash its signed release gives the tarball
#   1  refused: a draft release, no green run, a signature, the shape of
#      SHA256SUMS, the tarball's bytes or members, TAG pinned with another
#      hash, or (--check) the pin; a "...: refused: ..." line on stdout says
#      why. Nothing is written.
#   2  the tool cannot run: a usage error; a missing tool, library function or
#      variable; TN_RELEASE_KEYS_DIR with the published host; no readable
#      release key; a release file that could not be downloaded or read; gh
#      failing; FILE without the two pin lines, or FILE or its directory not
#      writable. 2 wins over 1.
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -uo pipefail

PPA_TOOL_NAME="tn-p2p-allow-sync"
# The one target the scripts install (_tn_p2p_allow_triple of lib/common.sh).
PPA_TRIPLE="x86_64-unknown-linux-musl"
PPA_WORKFLOW="release.yaml"
PPA_VERIFY_JOB="verify-release"
# The limits lib/common.sh sets on a release's SHA256SUMS.
PPA_SUMS_MAX=1048576
PPA_SECS=60
# The limits _tn_p2p_allow_install_from of lib/common.sh sets on the tarball.
PPA_TAR_MAX=67108864
PPA_TAR_SECS=600

PPA_WORK=""
PPA_NEW=""
PPA_SUM=""
PPA_RUN_LINE=""
PPA_RELEASE_URL=""

usage() {
    cat <<'EOF'
usage: tools/pin-p2p-allow.sh TAG [--run-url URL | --no-run-check] [--common FILE] [--release-dir DIR | --base-url URL]
       tools/pin-p2p-allow.sh --check [--common FILE] [--release-dir DIR | --base-url URL]

Moves the tn-p2p-allow-sync pin of lib/common.sh (TN_P2P_ALLOW_VERSION,
TN_P2P_ALLOW_TARBALL_SHA256) to release TAG once gh shows it published with a
green release workflow run, its SHA256SUMS.asc verifies against
lib/release-keys and its x86_64 tarball has the hash and the files a host
takes, then prints the chore commit message. --check verifies the
pin lib/common.sh holds and writes nothing. Exit 0 done or ok, 1 refused, 2
the tool cannot run.
EOF
}

# cannot MSG -- the tool cannot run.
cannot() {
    printf 'pin-p2p-allow: %s\n' "$*" >&2
    exit 2
}

# _ppa_cleanup -- the EXIT trap: remove a new pin file that was not renamed
# into place, stop any gpg-agent of the keyring and remove the work directory.
_ppa_cleanup() {
    if [ -n "$PPA_NEW" ]; then
        rm -f -- "$PPA_NEW"
    fi
    if [ -z "$PPA_WORK" ] || [ ! -d "$PPA_WORK" ]; then
        return 0
    fi
    _tn_release_cleanup "${PPA_WORK}/rel"
    rm -rf -- "$PPA_WORK"
}

# TERM, INT and HUP end the run through exit, so the EXIT trap runs: bash 3.2
# skips the EXIT trap of a shell that a signal kills by default when its parent
# shell has one.
trap _ppa_cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT
trap 'exit 129' HUP

# Arguments first, so --help and a usage error need no library.
PPA_TAG=""
PPA_FILE=""
PPA_DIR=""
PPA_BASE=""
PPA_RUN_URL=""
PPA_RUN_ID=""
opt_check=0
opt_file=0
opt_dir=0
opt_base=0
opt_run=0
opt_norun=0
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --check)
            [ "$opt_check" -eq 0 ] || cannot "give --check once"
            opt_check=1
            ;;
        --common)
            [ $# -ge 2 ] || cannot "--common needs a FILE"
            [ "$opt_file" -eq 0 ] || cannot "give --common once"
            PPA_FILE="$2"
            opt_file=1
            shift
            ;;
        --release-dir)
            [ $# -ge 2 ] || cannot "--release-dir needs a DIR"
            [ "$opt_dir" -eq 0 ] || cannot "give --release-dir once"
            PPA_DIR="$2"
            opt_dir=1
            shift
            ;;
        --base-url)
            [ $# -ge 2 ] || cannot "--base-url needs a URL"
            [ "$opt_base" -eq 0 ] || cannot "give --base-url once"
            PPA_BASE="$2"
            opt_base=1
            shift
            ;;
        --run-url)
            [ $# -ge 2 ] || cannot "--run-url needs a URL"
            [ "$opt_run" -eq 0 ] || cannot "give --run-url once"
            PPA_RUN_URL="$2"
            opt_run=1
            shift
            ;;
        --no-run-check)
            opt_norun=1
            ;;
        -*) printf 'pin-p2p-allow: unknown option %s\n' "$1" >&2; usage >&2; exit 2 ;;
        *)
            [ -z "$PPA_TAG" ] || cannot "give one TAG"
            PPA_TAG="$1"
            ;;
    esac
    shift
done

if [ "$opt_check" -eq 1 ] && [ -n "$PPA_TAG" ]; then
    cannot "give TAG or --check, not both"
fi
if [ "$opt_check" -eq 0 ] && [ -z "$PPA_TAG" ]; then
    printf 'pin-p2p-allow: a TAG or --check is needed\n' >&2
    usage >&2
    exit 2
fi
if [ "$opt_check" -eq 1 ] && { [ "$opt_run" -eq 1 ] || [ "$opt_norun" -eq 1 ]; }; then
    cannot "--check never runs gh; --run-url and --no-run-check go with a TAG"
fi
if [ "$opt_run" -eq 1 ] && [ "$opt_norun" -eq 1 ]; then
    cannot "give --run-url or --no-run-check, not both"
fi
# The tag grammar of _tn_p2p_allow_install.
ppa_tag_re='^v[0-9]+[.][0-9]+[.][0-9]+(-rc[0-9]+)?$'
if [ -n "$PPA_TAG" ] && [[ ! "$PPA_TAG" =~ $ppa_tag_re ]]; then
    cannot "TAG ${PPA_TAG} is not vX.Y.Z or vX.Y.Z-rcN"
fi
if [ "$opt_dir" -eq 1 ] && [ "$opt_base" -eq 1 ]; then
    cannot "give --release-dir or --base-url, not both"
fi
if [ "$opt_base" -eq 1 ]; then
    case "$PPA_BASE" in
        https://?*) PPA_BASE="${PPA_BASE%/}" ;;
        *) cannot "--base-url ${PPA_BASE} is not an https:// URL" ;;
    esac
fi
if [ "$opt_dir" -eq 1 ] && [ ! -d "$PPA_DIR" ]; then
    cannot "${PPA_DIR} is not a directory"
fi
if [ "$opt_run" -eq 1 ]; then
    case "$PPA_RUN_URL" in
        https://*/actions/runs/?*) ;;
        *) cannot "--run-url ${PPA_RUN_URL} is not https://github.com/<owner>/<repo>/actions/runs/<id>" ;;
    esac
    PPA_RUN_ID="${PPA_RUN_URL##*/actions/runs/}"
    PPA_RUN_ID="${PPA_RUN_ID%%/*}"
    PPA_RUN_ID="${PPA_RUN_ID%%\?*}"
    if [[ ! "$PPA_RUN_ID" =~ ^[0-9]+$ ]]; then
        cannot "--run-url ${PPA_RUN_URL} does not end in a run id"
    fi
fi

PPA_REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" \
    || cannot "could not find the repository this tool is in"
if [ "$opt_file" -eq 0 ]; then
    PPA_FILE="${PPA_REPO}/lib/common.sh"
fi
if [ ! -f "$PPA_FILE" ] || [ -L "$PPA_FILE" ] || [ ! -r "$PPA_FILE" ]; then
    cannot "${PPA_FILE} is not a readable regular file"
fi

# The signature verdict and the sums shape are the ones lib/common.sh gives
# every release, so a change to those rules applies here unedited. Sourced at
# the top level (bash 3.2 keeps a readonly array assigned inside a function
# local to it); it turns on -e, which goes back off because every failure
# below is reported.
# shellcheck source=lib/common.sh
source "${PPA_REPO}/lib/common.sh" || cannot "could not load ${PPA_REPO}/lib/common.sh"
set +e
for f in _tn_release_keyring _tn_release_sig_ok _tn_release_get _tn_release_cleanup \
    _tn_release_sum _tn_release_sums_shape _tn_release_keys_dir tn_release_extract_binary; do
    declare -F "$f" >/dev/null 2>&1 \
        || cannot "lib/common.sh lacks ${f}; this tool runs only with the lib/common.sh beside it"
done
[ -n "${TN_P2P_ALLOW_BASE_URL:-}" ] \
    || cannot "lib/common.sh lacks TN_P2P_ALLOW_BASE_URL; this tool runs only with the lib/common.sh beside it"
case "$TN_P2P_ALLOW_BASE_URL" in
    https://github.com/*/*/releases/download) ;;
    *) cannot "TN_P2P_ALLOW_BASE_URL ${TN_P2P_ALLOW_BASE_URL} is not https://github.com/<owner>/<repo>/releases/download; gh cannot name the repository" ;;
esac
PPA_SLUG="${TN_P2P_ALLOW_BASE_URL#https://github.com/}"
PPA_SLUG="${PPA_SLUG%/releases/download}"
if [ "$opt_run" -eq 1 ]; then
    # The run's page, or the page of one of its attempts or jobs as a browser
    # shows it; gh reads the run, its latest attempt, either way.
    ppa_run_page="https://github.com/${PPA_SLUG}/actions/runs/${PPA_RUN_ID}"
    ppa_run_given="${PPA_RUN_URL%%\?*}"
    ppa_run_rest_re='^(/(attempts|job)/[0-9]+)?$'
    if [ "${ppa_run_given:0:${#ppa_run_page}}" != "$ppa_run_page" ] \
        || [[ ! "${ppa_run_given:${#ppa_run_page}}" =~ $ppa_run_rest_re ]]; then
        cannot "--run-url must name an Actions run in ${PPA_SLUG}"
    fi
fi

if [ "$opt_dir" -eq 0 ] && [ "$opt_base" -eq 0 ]; then
    PPA_BASE="${TN_P2P_ALLOW_BASE_URL%/}"
fi
# _ppa_url_host URL -- the host of an https URL as the guard below compares
# it: what follows "https:" and its slashes up to the first "/", "?" or "#",
# without a user part (up to the last "@") or a port, lower case, without
# trailing dots or a leading "www.". rc 1 when URL is more than one line, or
# that host is empty or holds anything but letters, digits, "." and "-": curl
# turns a %-escape back into a letter, and IDN a non-ASCII letter, so such a
# host may be any host.
_ppa_url_host() {
    printf '%s\n' "$1" | LC_ALL=C awk 'NR > 1 { exit 1 } {
        h = tolower($0)
        sub(/^https:\/*/, "", h)
        i = match(h, /[\/?#]/)
        if (i > 0) h = substr(h, 1, i - 1)
        sub(/^.*@/, "", h)
        sub(/:[0-9]*$/, "", h)
        sub(/\.+$/, "", h)
        sub(/^www\./, "", h)
        if (h == "" || h ~ /[^-a-z0-9.]/) exit 1
        print h
    }'
}
# Every URL on the published release's host is refused, whatever its path,
# so a release there is never judged against other keys.
if [ -n "${TN_RELEASE_KEYS_DIR:-}" ] && [ "$opt_dir" -eq 0 ]; then
    ppa_host="$(_ppa_url_host "$PPA_BASE")" || ppa_host=""
    if [ -z "$ppa_host" ] || [ "$ppa_host" = "$(_ppa_url_host "$TN_P2P_ALLOW_BASE_URL")" ]; then
        cannot "TN_RELEASE_KEYS_DIR names other release keys; a release on ${TN_P2P_ALLOW_BASE_URL} is checked only against lib/release-keys (unset it, or give --release-dir)"
    fi
fi

# _ppa_var NAME -- the value of the one `NAME="..."` line of PPA_FILE, with or
# without `readonly `. rc 1 when the file has no such line, or more than one.
_ppa_var() {
    awk -v n="$1" '
        {
            l = $0
            if (index(l, "readonly ") == 1) l = substr(l, 10)
        }
        index(l, n "=\"") == 1 {
            v = substr(l, length(n) + 3)
            sub(/".*$/, "", v)
            vals[c++] = v
        }
        END { if (c != 1) exit 1; print vals[0] }' "$PPA_FILE"
}

cur_tag="$(_ppa_var TN_P2P_ALLOW_VERSION)" \
    || cannot "${PPA_FILE} does not set TN_P2P_ALLOW_VERSION on one readonly line"
cur_sum="$(_ppa_var TN_P2P_ALLOW_TARBALL_SHA256)" \
    || cannot "${PPA_FILE} does not set TN_P2P_ALLOW_TARBALL_SHA256 on one readonly line"
cur_ver="$(_ppa_var COMMON_VERSION)" || cur_ver=""

for t in gpg gpgv; do
    command -v "$t" >/dev/null 2>&1 || cannot "${t} is not installed; a release cannot be verified without it"
done
if [ "$opt_check" -eq 0 ] && ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    cannot "sha256sum (or shasum) is not installed; the tarball cannot be checked without it"
fi
if [ "$opt_dir" -eq 0 ]; then
    command -v curl >/dev/null 2>&1 || cannot "curl is not installed; a release cannot be fetched without it"
fi
if [ "$opt_check" -eq 0 ] && [ "$opt_norun" -eq 0 ]; then
    command -v gh >/dev/null 2>&1 \
        || cannot "gh is not installed; the release and its run cannot be checked without it (--no-run-check skips that step)"
fi
# macOS sets TMPDIR with a trailing slash; strip it so no path holds "//".
ppa_tmp="${TMPDIR:-/tmp}"
PPA_WORK="$(mktemp -d "${ppa_tmp%/}/pin-p2p-allow.XXXXXX")" \
    || cannot "could not make a work directory under ${ppa_tmp%/}"

# _ppa_run_check TAG -- step 1: TAG is published and its release workflow run
# is green. Prints the "release:" and "run:" lines on stdout; sets
# PPA_RELEASE_URL and PPA_RUN_LINE for the commit message. rc 0, 1 refused,
# 2 gh failed.
_ppa_run_check() {
    local tag="$1" out draft pre url id status concl runurl jobs job_id path event ref trace
    if ! out="$(gh release view "$tag" --repo "$PPA_SLUG" --json isDraft,isPrerelease,url \
        --jq '"\(.isDraft) \(.isPrerelease) \(.url)"' 2>/dev/null)"; then
        printf 'release: cannot check: gh release view %s --repo %s failed (no such release, no network, or gh is not logged in)\n' \
            "$tag" "$PPA_SLUG"
        return 2
    fi
    read -r draft pre url <<< "$out"
    if [ "$draft" != "false" ]; then
        printf 'release: refused: %s %s is a draft, not a published release\n' "$PPA_SLUG" "$tag"
        return 1
    fi
    if [ "$pre" = "true" ]; then
        printf 'release: note: %s %s is marked a pre-release\n' "$PPA_SLUG" "$tag"
    fi
    printf 'release: ok: %s %s is published (%s)\n' "$PPA_SLUG" "$tag" "$url"
    PPA_RELEASE_URL="$url"

    if [ "$opt_run" -eq 1 ]; then
        id="$PPA_RUN_ID"
    else
        if ! out="$(gh run list --repo "$PPA_SLUG" --workflow "$PPA_WORKFLOW" --event release --branch "$tag" \
            --limit 1 --json databaseId,status,conclusion,url \
            --jq '.[] | "\(.databaseId) \(.status) \(.conclusion) \(.url)"' 2>/dev/null)"; then
            printf 'run: cannot check: gh run list --repo %s --workflow %s --event release --branch %s failed\n' \
                "$PPA_SLUG" "$PPA_WORKFLOW" "$tag"
            return 2
        fi
        if [ -z "$out" ]; then
            printf 'run: refused: no %s run of the release event for %s (a release published with GITHUB_TOKEN starts none). Run the post-publish check, wait for it, then give its URL:\n' \
                "$PPA_WORKFLOW" "$tag"
            printf '  gh workflow run %s --repo %s --ref main -f tag=%s -f mode=verify\n' "$PPA_WORKFLOW" "$PPA_SLUG" "$tag"
            printf '  gh run list --repo %s --workflow %s --event workflow_dispatch --limit 1\n' "$PPA_SLUG" "$PPA_WORKFLOW"
            printf '  gh run watch <id> --repo %s --exit-status\n' "$PPA_SLUG"
            printf '  bash tools/pin-p2p-allow.sh %s --run-url https://github.com/%s/actions/runs/<id>\n' "$tag" "$PPA_SLUG"
            return 1
        fi
        read -r id status concl runurl <<< "$out"
    fi
    if ! out="$(gh run view "$id" --repo "$PPA_SLUG" --json status,conclusion,url,jobs \
        --jq '"\(.status) \(.conclusion) \(.url) " + ([.jobs[] | select(.name == "'"$PPA_VERIFY_JOB"'") | .conclusion] | join(",")) + " " + ([.jobs[] | select(.name == "'"$PPA_VERIFY_JOB"'") | .databaseId | tostring] | join(","))' \
        2>/dev/null)"; then
        printf 'run: cannot check: gh run view %s --repo %s failed\n' "$id" "$PPA_SLUG"
        return 2
    fi
    read -r status concl runurl jobs job_id <<< "$out"
    if [ "$status" != "completed" ]; then
        printf 'run: refused: run %s is %s, not completed; wait for it (gh run watch %s --repo %s --exit-status)\n' \
            "$runurl" "$status" "$id" "$PPA_SLUG"
        return 1
    fi
    if [ "$concl" != "success" ]; then
        printf 'run: refused: run %s concluded %s, not success\n' "$runurl" "$concl"
        return 1
    fi
    if [ "${jobs:-}" != "success" ]; then
        printf 'run: refused: run %s has no green %s job (%s); a validate run or a tag build is not the post-publish check\n' \
            "$runurl" "$PPA_VERIFY_JOB" "${jobs:-no such job}"
        return 1
    fi
    if ! out="$(gh api "repos/${PPA_SLUG}/actions/runs/${id}" \
        --jq '"\(.path) \(.event) \(.head_branch)"' 2>/dev/null)"; then
        printf 'run: cannot check: could not read run metadata for %s\n' "$runurl"
        return 2
    fi
    read -r path event ref <<< "$out"
    if [ "$path" != ".github/workflows/${PPA_WORKFLOW}" ]; then
        printf 'run: refused: %s did not run %s\n' "$runurl" "$PPA_WORKFLOW"
        return 1
    fi
    case "$event" in
        release)
            if [ "$ref" != "$tag" ]; then
                printf 'run: refused: %s verified release %s, expected %s\n' "$runurl" "$ref" "$tag"
                return 1
            fi
            ;;
        workflow_dispatch)
            if [ "$opt_run" -ne 1 ] || [ "$ref" != main ] || [[ ! "$job_id" =~ ^[0-9]+$ ]]; then
                printf 'run: refused: %s must be an explicit verify dispatch from main\n' "$runurl"
                return 1
            fi
            if ! trace="$(gh run view --repo "$PPA_SLUG" --job "$job_id" --log 2>/dev/null)"; then
                printf 'run: cannot check: could not read %s job log for %s\n' "$PPA_VERIFY_JOB" "$runurl"
                return 2
            fi
            # The workflow sets RELEASE_TAG from the dispatch input. The
            # runner logs that environment value even if the step name is absent.
            if ! printf '%s\n' "$trace" | LC_ALL=C awk -F '\t' -v tag="$tag" -v job="$PPA_VERIFY_JOB" '
                $1 == job && $3 ~ /^[0-9][^ ]*Z +RELEASE_TAG: +/ {
                    value = $3
                    sub(/^[0-9][^ ]*Z +RELEASE_TAG: +/, "", value)
                    sub(/[[:space:]]+$/, "", value)
                    seen = 1
                    if (value != tag) mismatch = 1
                }
                END { exit (!seen || mismatch) }'; then
                printf 'run: refused: %s does not verify requested tag %s\n' "$runurl" "$tag"
                return 1
            fi
            ;;
        *)
            printf 'run: refused: %s is neither a release run nor a verify dispatch\n' "$runurl"
            return 1
            ;;
    esac
    printf 'run: ok: %s completed with conclusion success and %s green (%s)\n' "$PPA_WORKFLOW" "$PPA_VERIFY_JOB" "$runurl"
    PPA_RUN_LINE="Release workflow, green: ${runurl}"
    return 0
}

# _ppa_get TAG NAME OUT [MAX SECS] -- release TAG's file NAME into OUT: from
# DIR/TAG/NAME offline, else downloaded from <URL>/TAG/NAME (at most MAX bytes
# in SECS seconds, default PPA_SUMS_MAX and PPA_SECS). rc 2 when the file cannot
# be had, with the reason on stdout.
_ppa_get() {
    local tag="$1" name="$2" out="$3" max="${4:-$PPA_SUMS_MAX}" secs="${5:-$PPA_SECS}" src
    if [ "$opt_dir" -eq 1 ]; then
        src="${PPA_DIR}/${tag}/${name}"
        if [ ! -f "$src" ] || [ -L "$src" ]; then
            printf '%s is not a regular file\n' "$src"
            return 2
        fi
        if ! cp -- "$src" "$out" 2>/dev/null; then
            printf 'could not read %s\n' "$src"
            return 2
        fi
        return 0
    fi
    if ! _tn_release_get "${PPA_BASE}/${tag}/${name}" "$out" "$max" "$secs"; then
        printf 'could not download %s/%s/%s (the release may not exist, or the download failed)\n' \
            "$PPA_BASE" "$tag" "$name"
        return 2
    fi
    return 0
}

# _ppa_sig_why VERDICT -- the reason for a refusing _tn_release_sig_ok line,
# worded as _tn_release_open words it.
_ppa_sig_why() {
    local ids=""
    case "$1" in
        *" "*) ids="${1#* }" ;;
    esac
    case "${1%% *}" in
        BADSIG) printf 'a signature does not match SHA256SUMS (BADSIG)\n' ;;
        EXPKEYSIG) printf 'a signature was made by an expired key (EXPKEYSIG)\n' ;;
        REVKEYSIG) printf 'a signature was made by a revoked key (REVKEYSIG)\n' ;;
        EXPSIG) printf 'a signature has expired (EXPSIG)\n' ;;
        ERRSIG) printf 'a signature could not be checked (ERRSIG)\n' ;;
        *)
            if [ -n "$ids" ]; then
                printf 'no good signature by a key in %s; it is signed only by key %s, which is not there\n' \
                    "$(_tn_release_keys_dir)" "$ids"
            else
                printf 'no good signature by a key in %s\n' "$(_tn_release_keys_dir)"
            fi
            ;;
    esac
}

# _ppa_verify TAG -- steps 2 and 3: TAG's SHA256SUMS.asc verifies against the
# release keys, and SHA256SUMS names one tarball, the x86_64 one. Prints the
# "sums:" lines on stdout; sets PPA_SUM to the tarball's hash. rc 0, 1
# refused, 2 the check cannot run.
_ppa_verify() {
    local tag="$1" d keys why v sigrc ids tar
    d="${PPA_WORK}/rel"
    keys="$(_tn_release_keys_dir)"
    _tn_release_keyring "$d"
    case $? in
        0) ;;
        1) printf 'sums: cannot check: no release key in %s (*.asc)\n' "$keys"; return 2 ;;
        *) printf 'sums: cannot check: could not read the release keys in %s\n' "$keys"; return 2 ;;
    esac
    if ! why="$(_ppa_get "$tag" SHA256SUMS "${d}/SHA256SUMS")" \
        || ! why="$(_ppa_get "$tag" SHA256SUMS.asc "${d}/SHA256SUMS.asc")"; then
        printf 'sums: cannot check: %s\n' "$why"
        return 2
    fi
    v="$(_tn_release_sig_ok "$d")"
    sigrc=$?
    if [ "$sigrc" -ne 0 ]; then
        printf 'sums: refused: %s %s: SHA256SUMS is not verified: %s\n' \
            "$PPA_TOOL_NAME" "$tag" "$(_ppa_sig_why "$v")"
        return 1
    fi
    ids=""
    case "$v" in
        *" "*) ids="${v#* }" ;;
    esac
    if [ -n "$ids" ]; then
        printf 'sums: note: SHA256SUMS.asc of %s also carries a signature by key %s, which is not in %s; it was not checked\n' \
            "$tag" "$ids" "$keys"
    fi
    if ! why="$(_tn_release_sums_shape "${d}/SHA256SUMS" "${PPA_TOOL_NAME}-${tag}-" \
        "-unknown-linux-musl.tar.gz" "$PPA_TOOL_NAME" "the tarball")"; then
        printf 'sums: refused: %s %s: %s\n' "$PPA_TOOL_NAME" "$tag" "$why"
        return 1
    fi
    tar="${PPA_TOOL_NAME}-${tag}-${PPA_TRIPLE}.tar.gz"
    PPA_SUM="$(_tn_release_sum "${d}/SHA256SUMS" "$tar")"
    if [ -z "$PPA_SUM" ]; then
        printf 'sums: refused: %s %s: SHA256SUMS does not name %s, the one tarball the scripts install\n' \
            "$PPA_TOOL_NAME" "$tag" "$tar"
        return 1
    fi
    printf 'sums: ok: SHA256SUMS.asc of %s %s verifies against %s; %s is %s\n' \
        "$PPA_TOOL_NAME" "$tag" "$keys" "$tar" "$PPA_SUM"
    return 0
}

# _ppa_sha256 FILE -- FILE's sha256 in hex: sha256sum, or shasum on macOS.
_ppa_sha256() {
    local h
    if command -v sha256sum >/dev/null 2>&1; then
        h="$(sha256sum < "$1")" || return 1
    else
        h="$(shasum -a 256 < "$1")" || return 1
    fi
    printf '%s\n' "${h%% *}"
}

# _ppa_tarball TAG -- step 4: the x86_64 tarball, fetched like the sums but
# within the limits a host sets on it, has the sha256 PPA_SUM, and holds what
# tn_release_extract_binary of lib/common.sh, the host's member check, takes
# from it. Prints the "tarball:" line on stdout. rc 0, 1 refused, 2 the check
# cannot run.
_ppa_tarball() {
    local tag="$1" d="${PPA_WORK}/rel" tar top why got
    tar="${PPA_TOOL_NAME}-${tag}-${PPA_TRIPLE}.tar.gz"
    top="${tar%.tar.gz}"
    if ! why="$(_ppa_get "$tag" "$tar" "${d}/${tar}" "$PPA_TAR_MAX" "$PPA_TAR_SECS")"; then
        printf 'tarball: cannot check: %s\n' "$why"
        return 2
    fi
    got="$(_ppa_sha256 "${d}/${tar}")" || got=""
    if [ "$got" != "$PPA_SUM" ]; then
        printf 'tarball: refused: %s %s: %s has the sha256 %s, but SHA256SUMS gives it %s\n' \
            "$PPA_TOOL_NAME" "$tag" "$tar" "${got:-(none)}" "$PPA_SUM"
        return 1
    fi
    tn_release_extract_binary "${d}/${tar}" "${d}/${PPA_TOOL_NAME}" "$PPA_TOOL_NAME" >/dev/null 2>&1
    case $? in
        0) ;;
        1)
            printf 'tarball: refused: %s %s: %s must hold exactly %s (a regular file), LICENSE-APACHE, LICENSE-MIT and NOTICE under %s/\n' \
                "$PPA_TOOL_NAME" "$tag" "$tar" "$PPA_TOOL_NAME" "$top"
            return 1
            ;;
        *)
            printf 'tarball: cannot check: tar could not list or extract %s\n' "$tar"
            return 2
            ;;
    esac
    printf 'tarball: ok: %s has that sha256 and holds %s, LICENSE-APACHE, LICENSE-MIT and NOTICE (the binary is not run)\n' \
        "$tar" "$PPA_TOOL_NAME"
    return 0
}

# _ppa_write TAG SUM -- rewrite the two pin lines of PPA_FILE, nothing else, and
# read them back. The new content goes into a new file beside PPA_FILE, made
# with PPA_FILE's mode (cp -p), which is then renamed over it: a write that
# fails or is interrupted leaves PPA_FILE as it was. rc 2 when the file could
# not be written.
_ppa_write() {
    if ! PPA_NEW="$(mktemp "${PPA_FILE}.new.XXXXXX" 2>/dev/null)"; then
        PPA_NEW=""
        return 2
    fi
    if ! cp -p -- "$PPA_FILE" "$PPA_NEW" 2>/dev/null \
        || ! awk -v tagline="readonly TN_P2P_ALLOW_VERSION=\"$1\"" \
            -v sumline="readonly TN_P2P_ALLOW_TARBALL_SHA256=\"$2\"" '
            index($0, "readonly TN_P2P_ALLOW_VERSION=\"") == 1 { print tagline; next }
            index($0, "readonly TN_P2P_ALLOW_TARBALL_SHA256=\"") == 1 { print sumline; next }
            { print }' "$PPA_FILE" > "$PPA_NEW" \
        || ! mv -f -- "$PPA_NEW" "$PPA_FILE"; then
        rm -f -- "$PPA_NEW"
        PPA_NEW=""
        return 2
    fi
    PPA_NEW=""
    [ "$(_ppa_var TN_P2P_ALLOW_VERSION)" = "$1" ] || return 2
    [ "$(_ppa_var TN_P2P_ALLOW_TARBALL_SHA256)" = "$2" ] || return 2
    return 0
}

# _ppa_mentions OLD -- the lines of README.md, OPERATOR.md and CHANGELOG.md in
# the repository that name OLD, as "  file:line: text" (text cut at 120).
_ppa_mentions() {
    local old="$1" f
    shift
    for f in README.md OPERATOR.md CHANGELOG.md; do
        if [ -f "${PPA_REPO}/${f}" ]; then
            set -- "$@" "${PPA_REPO}/${f}"
        fi
    done
    [ $# -gt 0 ] || return 0
    awk -v old="$old" -v root="${PPA_REPO}/" '
        index($0, old) {
            f = FILENAME
            if (index(f, root) == 1) f = substr(f, length(root) + 1)
            printf "  %s:%d: %s\n", f, FNR, substr($0, 1, 120)
        }' "$@"
}

# _ppa_done RC -- the summary on stderr, then exit RC.
_ppa_done() {
    case "$1" in
        0) printf 'pin-p2p-allow: ok\n' >&2 ;;
        1) printf 'pin-p2p-allow: refused; %s was not changed\n' "$PPA_FILE" >&2 ;;
        *) printf 'pin-p2p-allow: the check could not run; %s was not changed\n' "$PPA_FILE" >&2 ;;
    esac
    exit "$1"
}

printf 'pin: %s holds TN_P2P_ALLOW_VERSION %s and TN_P2P_ALLOW_TARBALL_SHA256 %s\n' \
    "$PPA_FILE" "$cur_tag" "${cur_sum:-(empty)}"

if [ "$opt_check" -eq 1 ]; then
    if [[ ! "$cur_tag" =~ $ppa_tag_re ]]; then
        printf 'pin: refused: TN_P2P_ALLOW_VERSION %s is not vX.Y.Z or vX.Y.Z-rcN\n' "$cur_tag"
        _ppa_done 1
    fi
    if [ -z "$cur_sum" ]; then
        printf 'pin: refused: TN_P2P_ALLOW_TARBALL_SHA256 is empty; hosts refuse the install without it\n'
        _ppa_done 1
    fi
    _ppa_verify "$cur_tag"
    rc=$?
    [ "$rc" -eq 0 ] || _ppa_done "$rc"
    if [ "$cur_sum" != "$PPA_SUM" ]; then
        printf 'pin: refused: TN_P2P_ALLOW_TARBALL_SHA256 is %s, but the signed SHA256SUMS of %s %s gives the tarball %s\n' \
            "$cur_sum" "$PPA_TOOL_NAME" "$cur_tag" "$PPA_SUM"
        _ppa_done 1
    fi
    printf 'pin: ok: TN_P2P_ALLOW_TARBALL_SHA256 is the hash the signed SHA256SUMS of %s %s gives the %s tarball\n' \
        "$PPA_TOOL_NAME" "$cur_tag" "$PPA_TRIPLE"
    _ppa_done 0
fi

if [ "$opt_norun" -eq 1 ]; then
    printf 'release: not checked (--no-run-check)\nrun: not checked (--no-run-check)\n'
    PPA_RELEASE_URL="https://github.com/${PPA_SLUG}/releases/tag/${PPA_TAG}"
    PPA_RUN_LINE="Release workflow: not checked (--no-run-check)"
else
    _ppa_run_check "$PPA_TAG"
    rc=$?
    [ "$rc" -eq 0 ] || _ppa_done "$rc"
fi
_ppa_verify "$PPA_TAG"
rc=$?
[ "$rc" -eq 0 ] || _ppa_done "$rc"
_ppa_tarball "$PPA_TAG"
rc=$?
[ "$rc" -eq 0 ] || _ppa_done "$rc"

if [ "$cur_tag" = "$PPA_TAG" ]; then
    if [ "$cur_sum" = "$PPA_SUM" ]; then
        printf 'pin: ok: %s already pins %s %s with that hash; nothing written\n' "$PPA_FILE" "$PPA_TOOL_NAME" "$PPA_TAG"
        _ppa_done 0
    fi
    printf 'pin: refused: %s already pins %s with hash %s, not %s; a release'"'"'s tarball does not change under its tag, so check the release before moving the pin\n' \
        "$PPA_FILE" "$PPA_TAG" "${cur_sum:-(empty)}" "$PPA_SUM"
    _ppa_done 1
fi
_ppa_write "$PPA_TAG" "$PPA_SUM" || cannot "could not write the two pin lines of ${PPA_FILE}"
printf 'pin: written: TN_P2P_ALLOW_VERSION %s -> %s and TN_P2P_ALLOW_TARBALL_SHA256 %s in %s; nothing else changed\n' \
    "$cur_tag" "$PPA_TAG" "$PPA_SUM" "$PPA_FILE"

printf '\nBefore the commit:\n'
if [ -n "$cur_ver" ]; then
    printf '  - bump COMMON_VERSION in %s (now %s)\n' "$PPA_FILE" "$cur_ver"
fi
printf '  - update the docs that name %s (changelog entries that record history stay):\n' "$cur_tag"
mentions="$(_ppa_mentions "$cur_tag")"
if [ -n "$mentions" ]; then
    printf '%s\n' "$mentions"
else
    printf '  (none in README.md, OPERATOR.md or CHANGELOG.md)\n'
fi
printf '  - record the move in the README changelog and the pending note under CHANGELOG/\n'
printf '  - leave lib/common.sh.sha256 alone: the chore(release) commit refreshes the sidecars (bash tools/gen-checksums.sh)\n'
printf '\nCommit message:\n\n'
printf 'chore(lib): pin %s %s\n\n' "$PPA_TOOL_NAME" "$PPA_TAG"
printf 'lib/common.sh: TN_P2P_ALLOW_VERSION %s -> %s and TN_P2P_ALLOW_TARBALL_SHA256 to\n' "$cur_tag" "$PPA_TAG"
printf '%s, the hash the signed SHA256SUMS of the\n' "$PPA_SUM"
printf 'release gives its %s tarball. SHA256SUMS.asc verifies against\n' "$PPA_TRIPLE"
if [ -n "${TN_RELEASE_KEYS_DIR:-}" ]; then
    printf 'TN_RELEASE_KEYS_DIR %s, not lib/release-keys (tools/pin-p2p-allow.sh).\n\n' "$(_tn_release_keys_dir)"
else
    printf 'lib/release-keys (tools/pin-p2p-allow.sh).\n\n'
fi
printf 'Release: %s\n' "$PPA_RELEASE_URL"
printf '%s\n' "$PPA_RUN_LINE"
_ppa_done 0
