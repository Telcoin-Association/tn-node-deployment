#!/usr/bin/env bash
# =============================================================================
# tools/check-partner-docs.sh -- each partner document carries a version, a
# date and a PDF that tn-partner-site accepts
#
#   bash tools/check-partner-docs.sh [--base REV] [ROOT]
#
# tn-partner-site publishes docs/partner from main: its Publish workflow reads
# this repository each time it runs, and refuses the run when a document's
# metadata or PDF fails one of its gates. This tool runs those checks here, so
# a document the site would refuse is caught before it merges. A document is a
# directory docs/partner/<name>/ that holds both <name>.md and metadata.yaml
# (assets/ holds neither and is passed over), taken in sorted order:
#
#   rule 1  version in metadata.yaml looks like 1.2 or 1.2.3, and date is an
#           English month name and a four-digit year (November 2026). The two
#           patterns are VERSION_RE and DATE_RE of build-site.sh in
#           tn-partner-site (its gate 3). build-partner-pdf.sh only checks that
#           the keys exist, so date: 20 November 2026 builds here and is
#           refused there.
#   rule 2  page 1 of <name>.pdf prints the line "Version <version> · <date>",
#           read as the site's gate 4 reads it: pdftotext -q -f 1 -l 1, each
#           line trimmed of white space, then compared byte for byte. It
#           catches a PDF not rebuilt after a metadata change. It runs only
#           when rule 1 passed for the document, since the PDF cannot be
#           expected to match a malformed value; a missing or unreadable PDF
#           fails it.
#   rule 3  only with a usable base: for each document whose <name>.md differs
#           between REV and HEAD,
#           a. version is greater than version in REV's metadata.yaml. A
#              document with no Markdown or no version at REV is new in the
#              change and passes.
#           b. date is the month of the newest commit after REV that touched
#              <name>.md, merge commits left out, by its committer date or by
#              its author date, each in the commit's own time zone. Either
#              month passes, so a rebase alone forces no rebuild, and the merge
#              commit GitHub makes for a pull request run (dated when CI runs)
#              does not count. With no such commit there is nothing to judge.
#
# Rule 3 runs only with a base, that is on pull requests. On main a squash
# merge is dated when it merges, so the same rule there would fail a document
# written on the last day of a month and merged on the first of the next. The
# base is usable when git is installed, ROOT is the top of a git work tree, REV
# and HEAD are commits in it and REV is an ancestor of HEAD (the known() test
# of tools/ci-scope.sh). With no --base, an empty one (what CI passes on a
# push, a tag and the nightly run) or one that is not usable, one note on
# stderr says why rule 3 did not run, and rules 1 and 2 still run; they need no
# git. Rules 1 and 2 read the work tree. Rule 3 compares REV with HEAD and
# reads the version and date it judges from the work tree.
#
# ROOT is the top of a tn-node-deployment work tree; without it, the
# repository this tool lives in. Everything runs in the C locale, so the
# patterns take ASCII digits only, the page-1 match compares bytes and git
# prints English month names. A document's name and its metadata values come
# from the change under review and end up in a CI log, so control characters
# are dropped from every line that prints them.
#
# Exit status:
#   0  every document passes; one line on stdout says how many and whether
#      rule 3 ran
#   1  a check failed; one "error: <name>: ..." line on stdout per failure, for
#      every failure of every document, each naming the fix, then a summary on
#      stderr
#   2  the check cannot run: a usage error (an unknown option, --base without
#      a value, more than one ROOT, a ROOT with no docs/partner or no document
#      in it), or awk or pdftotext is missing
#
# Needs awk and pdftotext (poppler); git only for rule 3. Maintainer tooling:
# update-scripts.sh does not track tools/ and this file has no .sha256 sidecar.
# bash 3.2 safe.
# =============================================================================

set -u

LC_ALL=C
export LC_ALL

readonly ME="check-partner-docs"

# VERSION_RE and DATE_RE are those of build-site.sh in tn-partner-site (gate
# 3). Change them only together with that file.
readonly VERSION_RE='^[0-9]+\.[0-9]+(\.[0-9]+)?$'
readonly DATE_RE='^(January|February|March|April|May|June|July|August|September|October|November|December) [0-9]{4}$'

# Used only to suggest a fix for a malformed date.
readonly MONTH_RE='(January|February|March|April|May|June|July|August|September|October|November|December)'
readonly YEAR_RE='(^|[^0-9])([0-9]{4})([^0-9]|$)'

usage() {
    cat <<'EOF'
usage: tools/check-partner-docs.sh [--base REV] [ROOT]

Checks each partner document in ROOT/docs/partner: version and date have the
form tn-partner-site accepts, page 1 of the PDF prints them, and, with a base,
a document whose Markdown changed raised its version and is dated the month it
last changed. Exit 0 when every document passes, 1 when a check fails, 2 when
the check cannot run.
EOF
}

cannot() {
    printf '%s: %s\n' "$ME" "$*" >&2
    exit 2
}

# _meta and _version_ge are copies of the helpers of the same name in
# tools/build-partner-pdf.sh, which runs its build when sourced and so cannot
# be sourced here (build-site.sh in tn-partner-site copies _meta the same way).
#
# _meta FILE KEY: print the scalar value of top-level KEY in a flat YAML file,
# without quotes or a trailing comment; print nothing when KEY is absent.
_meta() {
    awk -v k="$2" 'index($0, k ":") == 1 {
        v = substr($0, length(k) + 2); sub(/[[:space:]]+#.*$/, "", v)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        if (v ~ /^".*"$/ || v ~ /^'\''.*'\''$/) v = substr(v, 2, length(v) - 2)
        print v; exit }' "$1"
}

# _version_ge A B: succeed if dotted version A >= B (missing parts count as 0).
_version_ge() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        na = split(a, x, "."); nb = split(b, y, ".")
        n = (na > nb) ? na : nb
        for (i = 1; i <= n; i++) {
            xi = (i <= na) ? x[i] + 0 : 0
            yi = (i <= nb) ? y[i] + 0 : 0
            if (xi > yi) exit 0
            if (xi < yi) exit 1
        }
        exit 0
    }'
}

# date_fix VALUE: the fix for a malformed date, taken from VALUE when it names
# a month and a four-digit year ("20 November 2026" gives November 2026).
date_fix() {
    local m="" y=""
    if [[ $1 =~ $MONTH_RE ]]; then m="${BASH_REMATCH[1]}"; fi
    if [[ $1 =~ $YEAR_RE ]]; then y="${BASH_REMATCH[2]}"; fi
    if [ -n "$m" ] && [ -n "$y" ]; then
        printf 'set date to %s %s' "$m" "$y"
    else
        printf 'set date to a month name and a four-digit year, such as November 2026'
    fi
}

# last_month FORMAT: the month and year (%B %Y) of the newest non-merge commit
# after the base that touched the document's Markdown, by the date FORMAT
# names (%cd committer, %ad author), in the commit's own time zone. Nothing
# when no such commit exists.
last_month() {
    git -c log.showSignature=false -c log.follow=false log -1 --no-merges \
        --date=format:'%B %Y' --format="$1" "${base_sha}..HEAD" -- "$md" 2>/dev/null
}

# printable: copy standard input without its control characters.
printable() {
    tr -d '\001-\037\177'
}

# plural N WORD: "1 WORD" or "N WORDs".
plural() {
    if [ "$1" -eq 1 ]; then printf '%s %s' "$1" "$2"; else printf '%s %ss' "$1" "$2"; fi
}

# --- arguments ----------------------------------------------------------------
root=""
base=""
base_given=0
while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --base)
            if [ $# -lt 2 ]; then
                printf '%s: --base needs a value (a commit, or "" for none)\n' "$ME" >&2
                usage >&2
                exit 2
            fi
            base="$2"
            base_given=1
            shift
            ;;
        --) shift; break ;;
        -*) printf '%s: unknown option %s\n' "$ME" "$1" >&2; usage >&2; exit 2 ;;
        *)
            [ -z "$root" ] || cannot "give one ROOT, not ${root} and $1"
            root="$1"
            ;;
    esac
    shift
done
if [ $# -gt 0 ]; then
    [ -z "$root" ] && [ $# -eq 1 ] || cannot "give one ROOT"
    root="$1"
fi
if [ -z "$root" ]; then
    root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)" || exit 2
fi
[ -d "$root" ] || cannot "${root} is not a directory"
cd -- "$root" || exit 2
[ -d docs/partner ] || cannot "${root} has no docs/partner directory"

command -v awk >/dev/null 2>&1 || cannot "awk is not installed"
command -v pdftotext >/dev/null 2>&1 \
    || cannot "pdftotext is not installed (poppler: apt install poppler-utils, brew install poppler)"

docs=()
for d in docs/partner/*/; do
    n="${d%/}"
    n="${n##*/}"
    if [ -f "docs/partner/$n/$n.md" ] && [ -f "docs/partner/$n/metadata.yaml" ]; then
        docs+=("$n")
    fi
done
[ "${#docs[@]}" -gt 0 ] \
    || cannot "${root}/docs/partner holds no document (a directory with <name>.md and metadata.yaml)"

tmp="${TMPDIR:-/tmp}"
work="$(mktemp -d "${tmp%/}/check-partner-docs.XXXXXX")" || cannot "mktemp failed"
trap 'rm -rf "$work"' EXIT

# --- is there a usable base for rule 3? ---------------------------------------
base_sha=""
why=""
if [ "$base_given" -eq 0 ]; then
    why="no --base was given"
elif [ -z "$base" ]; then
    why="--base is empty"
elif [ "${base#-}" != "$base" ]; then
    why="${base} is not a commit"
elif ! command -v git >/dev/null 2>&1; then
    why="git is not installed"
elif [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" != "true" ]; then
    why="${root} is not a git work tree"
elif [ -n "$(git rev-parse --show-prefix 2>/dev/null)" ]; then
    why="${root} is not the top of its git work tree"
elif ! git cat-file -e "${base}^{commit}" 2>/dev/null; then
    why="${base} is not a commit in this clone"
elif ! git cat-file -e "HEAD^{commit}" 2>/dev/null; then
    why="HEAD is not a commit"
else
    base_sha="$(git rev-parse --verify -q "${base}^{commit}")"
    if [ -z "$base_sha" ] || ! git merge-base --is-ancestor "$base_sha" HEAD 2>/dev/null; then
        base_sha=""
        why="${base} is not an ancestor of HEAD"
    fi
fi
if [ -z "$base_sha" ]; then
    printf '%s: note: rule 3 (a changed document raised its version and is dated the month it changed) not run: %s; rules 1 and 2 only\n' \
        "$ME" "$why" >&2
fi

# --- the documents ------------------------------------------------------------
failures=0
failed_docs=0
doc=""
doc_failed=0
fail() {
    printf 'error: %s: %s' "$doc" "$*" | printable
    printf '\n'
    failures=$((failures + 1))
    doc_failed=1
}

for doc in "${docs[@]}"; do
    dir="docs/partner/$doc"
    md="$dir/$doc.md"
    yaml="$dir/metadata.yaml"
    pdf="$dir/$doc.pdf"
    doc_failed=0
    version="$(_meta "$yaml" version)"
    date="$(_meta "$yaml" date)"

    # Rule 1: the form of version and date (the site's gate 3).
    v_ok=0
    d_ok=0
    if [ -z "$version" ]; then
        fail "$yaml has no version: add one of the form 1.2 or 1.2.3"
    elif [[ $version =~ $VERSION_RE ]]; then
        v_ok=1
    else
        fail "version is \"$version\", not of the form 1.2 or 1.2.3 (digits and dots only): fix version in $yaml"
    fi
    if [ -z "$date" ]; then
        fail "$yaml has no date: add the month the document last changed, such as November 2026"
    elif [[ $date =~ $DATE_RE ]]; then
        d_ok=1
    else
        fail "date is \"$date\", not a month name and a four-digit year: $(date_fix "$date") in $yaml"
    fi

    # Rule 2: page 1 of the PDF prints them (the site's gate 4).
    if [ "$v_ok" -eq 1 ] && [ "$d_ok" -eq 1 ]; then
        want="Version $version · $date"
        rebuild="rebuild with bash tools/build-partner-pdf.sh $doc"
        rm -f "$work/page1.txt"
        if [ ! -f "$pdf" ]; then
            fail "$pdf is missing: build it with bash tools/build-partner-pdf.sh $doc"
        elif ! pdftotext -q -f 1 -l 1 "$pdf" "$work/page1.txt" 2>/dev/null; then
            fail "pdftotext cannot read page 1 of $doc.pdf: $rebuild"
        elif ! WANT="$want" awk '
                { gsub(/^[[:space:]]+|[[:space:]]+$/, "") }
                $0 == ENVIRON["WANT"] { found = 1; exit }
                END { exit !found }' "$work/page1.txt" 2>/dev/null; then
            fail "page 1 of $doc.pdf does not print \"$want\": $rebuild"
        fi
    fi

    # Rule 3: a changed document raised its version and is dated the month of
    # its newest change.
    if [ -n "$base_sha" ] \
        && ! git diff --quiet --no-ext-diff --no-textconv "$base_sha" HEAD -- "$md" 2>/dev/null; then
        if [ "$v_ok" -eq 1 ]; then
            base_version=""
            if git cat-file -e "${base_sha}:${md}" 2>/dev/null \
                && git cat-file blob "${base_sha}:${yaml}" > "$work/base.yaml" 2>/dev/null; then
                base_version="$(_meta "$work/base.yaml" version)"
            fi
            if [ -n "$base_version" ] && _version_ge "$base_version" "$version"; then
                fail "$doc.md changed and version did not rise ($version, the base has $base_version): raise version in $yaml"
            fi
        fi
        if [ "$d_ok" -eq 1 ]; then
            committed="$(last_month %cd)"
            authored="$(last_month %ad)"
            if [ -n "$committed$authored" ] && [ "$date" != "$committed" ] && [ "$date" != "$authored" ]; then
                if [ "$committed" = "$authored" ]; then
                    fail "date is $date and the Markdown last changed in $committed: set date to $committed in $yaml"
                else
                    fail "date is $date and the newest change to $doc.md was authored in $authored and committed in $committed: set date to $authored or $committed in $yaml"
                fi
            fi
        fi
    fi

    if [ "$doc_failed" -eq 1 ]; then
        failed_docs=$((failed_docs + 1))
    fi
done

total="${#docs[@]}"
if [ "$failures" -gt 0 ]; then
    printf '%s: %s in %s of %s; fix each as its error line says\n' \
        "$ME" "$(plural "$failures" problem)" "$failed_docs" "$(plural "$total" document)" >&2
    exit 1
fi
names="$(printf '%s ' "${docs[@]}")"
names="${names% }"
if [ -n "$base_sha" ]; then
    printf '%s: %s pass rules 1 to 3 (version and date, page 1 of the PDF, raised and dated against %s) (%s)' \
        "$ME" "$(plural "$total" document)" "${base_sha:0:12}" "$names" | printable
else
    printf '%s: %s pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (%s)' \
        "$ME" "$(plural "$total" document)" "$names" | printable
fi
printf '\n'
