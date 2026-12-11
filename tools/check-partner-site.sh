#!/usr/bin/env bash
# =============================================================================
# tools/check-partner-site.sh -- the partner site serves this revision's
# docs/partner
#
#   bash tools/check-partner-site.sh [--wait] [--rev REV] [ROOT]
#
# https://run.telcoin.network is built by tn-partner-site from docs/partner on
# main of this repository. Its build writes source.txt, which names the commit
# it read (source_commit), that commit's docs/partner tree (source_tree) and
# when it ran (built_at). The site is current for REV (default HEAD) when its
# source_tree is REV's docs/partner tree, git rev-parse REV:docs/partner in
# ROOT. The tree, never the commit: a merge that changes nothing under
# docs/partner moves main and leaves the served files as they are, so a site
# built from an older commit with the same tree is current. ROOT is the top of
# a tn-node-deployment work tree; without it, the repository this tool lives
# in.
#
# The answer is data from the network and ends up in a CI log, so nothing of it
# is printed raw: source_tree and source_commit must be 40 or 64 lowercase hex
# characters and built_at a UTC time such as 2026-12-09T15:51:54Z. A
# source_commit or built_at of another form prints as ?, and a missing or
# malformed source_tree counts as a failed fetch.
#
# One fetch, without --wait. With --wait, one fetch every TN_SITE_POLL_SECONDS
# until the site is current, at most TN_SITE_POLL_TRIES of them; a failed fetch
# counts as a try and the polling goes on. Progress goes to stderr, one line
# per try. .github/workflows/publish-partner-site.yml runs it with --wait after
# it starts the site's Publish workflow.
#
# Environment:
#   TN_SITE_URL           the site, https:// only (default
#                         https://run.telcoin.network)
#   TN_SITE_POLL_SECONDS  seconds between two tries with --wait, a whole
#                         number 0 or more (default 20)
#   TN_SITE_POLL_TRIES    tries with --wait, a whole number 1 or more (default
#                         60: 20 minutes, the CDN's 10-minute cache lifetime
#                         plus a deploy; up to 40 when every fetch takes its
#                         full 20 s)
#
# Exit status:
#   0  current; one line on stdout:
#        current: tree <tree>, built <built_at> from <commit>
#   1  not current (with --wait: still not current after the last try); one
#      line on stdout:
#        not current: the site serves <tree>, <REV> has <tree>
#   2  usage error, or the check cannot run: git is missing, ROOT is not a git
#      work tree, REV:docs/partner is not a tree; without --wait also a failed
#      fetch or a source.txt that names no source_tree. One message on stderr.
#
# Needs git, curl and awk. Maintainer tooling: update-scripts.sh does not track
# tools/ and this file has no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -u

readonly HEX_RE='^([0123456789abcdef]{40}|[0123456789abcdef]{64})$'
readonly TIME_RE='^[0123456789]{4}-[0123456789]{2}-[0123456789]{2}T[0123456789]{2}:[0123456789]{2}:[0123456789]{2}Z$'

usage() {
    cat <<'EOF'
usage: tools/check-partner-site.sh [--wait] [--rev REV] [ROOT]

Checks that https://run.telcoin.network (TN_SITE_URL) serves the docs/partner
tree of REV (default HEAD) in ROOT, as source_tree in its source.txt names it.
--wait polls every TN_SITE_POLL_SECONDS (20) at most TN_SITE_POLL_TRIES (60)
times. Exit 0 when current, 1 when not, 2 when the check cannot run.
EOF
}

cannot() {
    printf 'check-partner-site: %s\n' "$*" >&2
    exit 2
}

bad_usage() {
    printf 'check-partner-site: %s\n' "$*" >&2
    usage >&2
    exit 2
}

wait_mode=0
rev=""
rev_set=0
root=""
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --wait) wait_mode=1 ;;
        --rev)
            [ $# -ge 2 ] || bad_usage "--rev needs a value"
            rev="$2"
            rev_set=1
            shift
            ;;
        --rev=*) rev="${1#--rev=}"; rev_set=1 ;;
        --) shift; break ;;
        -*) bad_usage "unknown option $1" ;;
        *)
            [ -z "$root" ] || bad_usage "give one ROOT, not ${root} and $1"
            root="$1"
            ;;
    esac
    shift
done
if [ $# -gt 0 ]; then
    [ -z "$root" ] && [ $# -eq 1 ] || bad_usage "give one ROOT"
    root="$1"
fi
if [ "$rev_set" -eq 1 ]; then
    case "$rev" in
        '') bad_usage "--rev needs a value" ;;
        -*) bad_usage "--rev takes a revision, not ${rev}" ;;
    esac
else
    rev=HEAD
fi

site_url="${TN_SITE_URL:-https://run.telcoin.network}"
case "$site_url" in
    https://?*) site_url="${site_url%/}" ;;
    *) bad_usage "TN_SITE_URL must start with https://" ;;
esac
poll_seconds="${TN_SITE_POLL_SECONDS:-20}"
case "$poll_seconds" in
    ''|*[!0123456789]*) bad_usage "TN_SITE_POLL_SECONDS must be a whole number, 0 or more" ;;
esac
poll_tries="${TN_SITE_POLL_TRIES:-60}"
case "$poll_tries" in
    ''|*[!0123456789]*) bad_usage "TN_SITE_POLL_TRIES must be a whole number, 1 or more" ;;
esac
[ "$poll_seconds" -ge 0 ] 2>/dev/null \
    || bad_usage "TN_SITE_POLL_SECONDS must be a whole number, 0 or more"
[ "$poll_tries" -ge 1 ] 2>/dev/null \
    || bad_usage "TN_SITE_POLL_TRIES must be a whole number, 1 or more"

if [ -z "$root" ]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
fi
[ -d "$root" ] || cannot "${root} is not a directory"
command -v git >/dev/null 2>&1 || cannot "git is not installed"
command -v curl >/dev/null 2>&1 || cannot "curl is not installed"
[ "$(git -C "$root" rev-parse --is-inside-work-tree 2>/dev/null)" = "true" ] \
    || cannot "${root} is not a git work tree"

# The wanted tree: REV's docs/partner, read before any fetch.
want="$(git -C "$root" rev-parse --verify --quiet "${rev}:docs/partner" 2>/dev/null)" \
    && [ "$(git -C "$root" cat-file -t "$want" 2>/dev/null)" = "tree" ] \
    || cannot "cannot read the docs/partner tree of ${rev} in ${root}"

answer="$(mktemp "${TMPDIR:-/tmp}/check-partner-site.XXXXXX")" \
    || cannot "mktemp failed"
trap 'rm -f "$answer"' EXIT

# printable TEXT -- the last line of TEXT, every byte outside printable ASCII
# dropped.
printable() {
    printf '%s\n' "$1" | tail -n 1 | LC_ALL=C tr -cd ' -~'
}

# field KEY -- the value of the first "KEY: value" line of the answer.
field() {
    LC_ALL=C awk -v k="$1: " '
        index($0, k) == 1 { v = substr($0, length(k) + 1); sub(/\r$/, "", v); print v; exit }
    ' "$answer"
}

# fetch -- read source.txt once. Sets site_tree, site_commit and site_built,
# or fetch_err. Returns 0, or 1 when the fetch failed or the answer names no
# source_tree.
fetch() {
    local url err rc
    site_tree=""
    site_commit="?"
    site_built="?"
    fetch_err=""
    # A new query string on every fetch: the CDN in front of the site keeps
    # source.txt for max-age=600, and a cached copy names the tree of an older
    # build. ?t= makes each fetch a URL it has not cached.
    # -q first: no ~/.curlrc, which could turn certificate checks off. The
    # answer is a few hundred bytes; --max-filesize refuses a body that
    # declares more than 64 KiB.
    url="${site_url}/source.txt?t=$(date +%s)"
    err="$(curl -q --proto '=https' --tlsv1.2 -fsS -m 20 --max-filesize 65536 "$url" 2>&1 >"$answer")"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        err="$(printable "$err")"
        fetch_err="could not fetch ${site_url}/source.txt (curl exit ${rc})"
        [ -z "$err" ] || fetch_err="${fetch_err}: ${err}"
        return 1
    fi
    site_tree="$(field source_tree)"
    if ! [[ $site_tree =~ $HEX_RE ]]; then
        site_tree=""
        fetch_err="${site_url}/source.txt names no source_tree"
        return 1
    fi
    site_commit="$(field source_commit)"
    [[ $site_commit =~ $HEX_RE ]] || site_commit="?"
    site_built="$(field built_at)"
    [[ $site_built =~ $TIME_RE ]] || site_built="?"
    return 0
}

current() {
    printf 'current: tree %s, built %s from %s\n' "$site_tree" "$site_built" "$site_commit"
    exit 0
}

not_current() {
    printf 'not current: the site serves %s, %s has %s\n' "${site_tree:-?}" "$rev" "$want"
    exit 1
}

if [ "$wait_mode" -eq 0 ]; then
    fetch || cannot "$fetch_err"
    [ "$site_tree" = "$want" ] && current
    not_current
fi

printf 'check-partner-site: waiting for %s to serve the docs/partner tree of %s, %s (%s tries, %s s apart)\n' \
    "$site_url" "$rev" "$want" "$poll_tries" "$poll_seconds" >&2
i=0
while :; do
    i=$((i + 1))
    if fetch; then
        printf 'check-partner-site: try %s/%s: the site serves %s, built %s\n' \
            "$i" "$poll_tries" "$site_tree" "$site_built" >&2
        [ "$site_tree" = "$want" ] && current
    else
        printf 'check-partner-site: try %s/%s: %s\n' "$i" "$poll_tries" "$fetch_err" >&2
    fi
    [ "$i" -lt "$poll_tries" ] || break
    sleep "$poll_seconds"
done
[ -z "$fetch_err" ] \
    || printf 'check-partner-site: the site could not be read on the last try\n' >&2
not_current
