#!/usr/bin/env bash
# =============================================================================
# tools/ci-scope.sh -- what a CI job must check for a change
#
#   tools/ci-scope.sh --base SHA [--head REV] kind
#   tools/ci-scope.sh --base SHA [--head REV] scripts
#
# A pull request run knows its base commit and a push to main knows the
# previous tip, so the heavy jobs can limit their work to the change:
#
#   kind     prints "docs-only" when the base is known and every changed path
#            is documentation (root *.md, CHANGELOG/, LICENSE*, .gitignore,
#            .github/CODEOWNERS), else "code". Not .gitattributes: the tag
#            archive the installer downloads applies its export-ignore and
#            eol rules, so a change to it changes the installed files. A
#            renamed file counts under its old name and its new one.
#   scripts  prints the tracked *.sh files to shellcheck, NUL-separated for
#            xargs -0: the changed ones (deleted files left out) plus every
#            tracked script whose `. FILE`, `source FILE` line or
#            `# shellcheck source=FILE` directive names a changed script's
#            file name. Prints nothing when no script changed.
#
# The base is unknown when it is empty, not a commit in this clone (a shallow
# checkout, a force-push, the first push of a branch, a scheduled run) or not
# an ancestor of the head. Then kind prints "code" and scripts prints every
# tracked *.sh, the same as a full run. The head defaults to HEAD. Runs from
# the repository root whatever the current directory.
#
# Exit status: 0; 2 on a usage error or outside a git work tree. Needs git;
# bash 3.2 safe.
# =============================================================================

set -u

usage() {
    printf 'usage: tools/ci-scope.sh --base SHA [--head REV] kind|scripts\n' >&2
    exit 2
}

base=""
head="HEAD"
verb=""
while [ $# -gt 0 ]; do
    case "$1" in
        --base) [ $# -ge 2 ] || usage; base="$2"; shift 2 ;;
        --head) [ $# -ge 2 ] || usage; head="$2"; shift 2 ;;
        kind|scripts) [ -z "$verb" ] || usage; verb="$1"; shift ;;
        *) usage ;;
    esac
done
[ -n "$verb" ] || usage

top="$(git rev-parse --show-toplevel 2>/dev/null)" || {
    printf 'tools/ci-scope.sh: not in a git work tree\n' >&2
    exit 2
}
cd "$top" || exit 2

# known -- 0 when base and head are commits here and base is an ancestor of
# head, so `git diff base head` is the change.
known() {
    [ -n "$base" ] || return 1
    git cat-file -e "${base}^{commit}" 2>/dev/null || return 1
    git cat-file -e "${head}^{commit}" 2>/dev/null || return 1
    git merge-base --is-ancestor "$base" "$head" 2>/dev/null
}

# is_doc PATH -- 0 when PATH is documentation only.
is_doc() {
    case "$1" in
        CHANGELOG/*|.github/CODEOWNERS) return 0 ;;
        */*) return 1 ;;
        *.md|LICENSE|LICENSE.*|LICENSE-*|.gitignore) return 0 ;;
    esac
    return 1
}

case "$verb" in
    kind)
        if ! known; then
            printf 'code\n'
            exit 0
        fi
        kind="docs-only"
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            if ! is_doc "$p"; then
                kind="code"
                break
            fi
        done < <(git diff --no-renames --name-only "$base" "$head" --)
        printf '%s\n' "$kind"
        ;;
    scripts)
        if ! known; then
            git ls-files -z -- '*.sh'
            exit 0
        fi
        changed=()
        while IFS= read -r p; do
            case "$p" in
                *.sh) changed+=("$p") ;;
            esac
        done < <(git diff --no-renames --name-only --diff-filter=ACMR "$base" "$head" --)
        [ "${#changed[@]}" -gt 0 ] || exit 0
        # One alternation of the changed file names, dots escaped, for the
        # source lines and directives of the other scripts.
        names=""
        for p in "${changed[@]}"; do
            n="${p##*/}"
            n="${n//./\\.}"
            names="${names:+$names|}$n"
        done
        re="((^|[;&|[:space:]])(source|\\.)[[:space:]]+.*|shellcheck[[:space:]]+source=[^[:space:]]*)($names)([^[:alnum:]_.-]|\$)"
        {
            printf '%s\n' "${changed[@]}"
            git ls-files -z -- '*.sh' | xargs -0 grep -lE -- "$re" 2>/dev/null
        } | sort -u | tr '\n' '\0'
        ;;
esac
exit 0
