#!/usr/bin/env bash
# =============================================================================
# tools/tests/ci_scope_test.sh -- tools/ci-scope.sh on a fixture git repo
#
#   bash tools/tests/ci_scope_test.sh
#
# Builds a small repo under TN_TEST_TMP (docs, three scripts, a lib, a test
# with its lib) and checks the kind and scripts verbs over documentation-only,
# text, script, lib, deletion and rename commits, the --head range end, unknown and
# non-ancestor bases, and the usage errors. Skips where git is absent (the
# bash:3.2 image). bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCOPE="$TN_TEST_REPO/tools/ci-scope.sh"
T="$TN_TEST_TMP"

if ! command -v git > /dev/null 2>&1; then
    skip "ci-scope" "git absent"
    finish
fi

R="$T/repo"
mkdir -p "$R/lib" "$R/CHANGELOG" "$R/tools/tests" "$R/.github"
g() {
    git -C "$R" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"
}
g init -q
printf '# r\n' > "$R/README.md"
printf '# c\n' > "$R/CHANGELOG/v1.md"
printf 'x\n' > "$R/LICENSE"
printf 'x\n' > "$R/.gitignore"
printf 'x\n' > "$R/.github/CODEOWNERS"
printf 'y\n' > "$R/notes.txt"
printf '#!/usr/bin/env bash\nf() { :; }\n' > "$R/lib/common.sh"
printf '#!/usr/bin/env bash\n. "$(dirname "$0")/lib/common.sh"\n' > "$R/a.sh"
printf '#!/usr/bin/env bash\n# shellcheck source=lib/common.sh\nsource "${LIB}/common.sh"\n' > "$R/b.sh"
printf '#!/usr/bin/env bash\necho c\n' > "$R/c.sh"
printf '#!/usr/bin/env bash\n: lib\n' > "$R/tools/tests/lib.sh"
printf '#!/usr/bin/env bash\n. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"\n' > "$R/tools/tests/x_test.sh"
g add -A
g commit -q -m base
base="$(g rev-parse HEAD)"
main="$(g symbolic-ref --short HEAD)"

# scope ARGS -- ci-scope run from inside the fixture (a subdirectory, to show
# it finds the root itself).
scope() {
    (cd "$R/lib" && "$BASH" "$SCOPE" "$@")
}
# scripts ARGS -- the scripts verb, NULs shown as spaces.
scripts() {
    scope "$@" scripts | tr '\0' ' '
}

# --- documentation only ------------------------------------------------------
printf 'more\n' >> "$R/README.md"
printf 'more\n' >> "$R/CHANGELOG/v1.md"
printf 'z\n' >> "$R/LICENSE"
printf 'z\n' >> "$R/.gitignore"
printf 'z\n' >> "$R/.github/CODEOWNERS"
g add -A
g commit -q -m docs
after_docs="$(g rev-parse HEAD)"
check "docs-only commit: kind docs-only" docs-only "$(scope --base "$base" kind)"
check "docs-only commit: no scripts" "" "$(scripts --base "$base")"

# --- .gitattributes: the tag archive applies it ---------------------------------
printf 'lib/common.sh export-ignore\n' > "$R/.gitattributes"
g add -A
g commit -q -m attrs
check ".gitattributes changed: kind code" code "$(scope --base "$after_docs" kind)"
check ".gitattributes changed: no scripts" "" "$(scripts --base "$after_docs")"

# --- a text file outside the doc set ------------------------------------------
printf 'z\n' >> "$R/notes.txt"
g add -A
g commit -q -m notes
check "text file outside the doc set: kind code" code "$(scope --base "$base" kind)"
check "text file outside the doc set: still no scripts" "" "$(scripts --base "$base")"

# --- a script, then a lib, then a test lib ------------------------------------
printf 'echo d\n' >> "$R/c.sh"
g add -A
g commit -q -m c
after_c="$(g rev-parse HEAD)"
check "c.sh changed: kind code" code "$(scope --base "$base" kind)"
check "c.sh changed: scripts c.sh" "c.sh " "$(scripts --base "$base")"

printf 'g() { :; }\n' >> "$R/lib/common.sh"
g add -A
g commit -q -m lib
after_lib="$(g rev-parse HEAD)"
check "lib/common.sh changed: itself and the two scripts that source it" \
    "a.sh b.sh lib/common.sh " "$(scripts --base "$after_c")"
check "range from the first base adds c.sh" "a.sh b.sh c.sh lib/common.sh " "$(scripts --base "$base")"

printf ': more\n' >> "$R/tools/tests/lib.sh"
g add -A
g commit -q -m tlib
after_tlib="$(g rev-parse HEAD)"
check "tools/tests/lib.sh changed: itself and the test that sources it" \
    "tools/tests/lib.sh tools/tests/x_test.sh " "$(scripts --base "$after_lib")"

# --- a deleted script ----------------------------------------------------------
g rm -q c.sh
g commit -q -m rm
check "deleted script: kind code" code "$(scope --base "$after_tlib" kind)"
check "deleted script: not listed" "" "$(scripts --base "$after_tlib")"

# --- --head ends the range ------------------------------------------------------
check "--head names the end of the range" "c.sh " "$(scripts --base "$base" --head "$after_c")"
check "--head at the base: docs-only" docs-only "$(scope --base "$base" --head "$base" kind)"

# --- unknown bases: a full run -------------------------------------------------
all="a.sh b.sh lib/common.sh tools/tests/lib.sh tools/tests/x_test.sh "
zero=0000000000000000000000000000000000000000
check "empty base: kind code" code "$(scope --base "" kind)"
check "empty base: every script" "$all" "$(scripts --base "")"
check "unknown sha: kind code" code "$(scope --base "$zero" kind)"
check "unknown sha: every script" "$all" "$(scripts --base "$zero")"
check "no --base: every script" "$all" "$(scripts)"

g checkout -q -b side "$base"
printf 's\n' > "$R/side.md"
g add -A
g commit -q -m side
side="$(g rev-parse HEAD)"
g checkout -q "$main"
check "base on a side branch: kind code" code "$(scope --base "$side" kind)"
check "base on a side branch: every script" "$all" "$(scripts --base "$side")"

# --- renames, with rename and copy detection on in the repository --------------
# A script renamed to a root *.md leaves the scripts; a doc renamed to a doc does
# not; a script renamed to a script is listed under its new name.
g checkout -q -b renamed "$main"
before_mv="$(g rev-parse HEAD)"
g mv a.sh a.md
g commit -q -m "a.sh to a.md"
mv_sh="$(g rev-parse HEAD)"
g mv README.md GUIDE.md
g commit -q -m "README.md to GUIDE.md"
mv_doc="$(g rev-parse HEAD)"
g mv b.sh d.sh
g commit -q -m "b.sh to d.sh"
mv_script="$(g rev-parse HEAD)"
g checkout -q "$main"
for mode in true copies; do
    g config diff.renames "$mode"
    check "diff.renames=${mode}: a.sh renamed to a.md: kind code" code \
        "$(scope --base "$before_mv" --head "$mv_sh" kind)"
    check "diff.renames=${mode}: README.md renamed to GUIDE.md: kind docs-only" docs-only \
        "$(scope --base "$mv_sh" --head "$mv_doc" kind)"
    check "diff.renames=${mode}: b.sh renamed to d.sh: scripts d.sh" "d.sh " \
        "$(scripts --base "$mv_doc" --head "$mv_script")"
done
g config --unset diff.renames

# --- usage -------------------------------------------------------------------------
rc=0; scope --base "$base" > /dev/null 2>&1 || rc=$?
check_rc "no verb: rc 2" 2 "$rc"
rc=0; scope --base "$base" nope > /dev/null 2>&1 || rc=$?
check_rc "unknown verb: rc 2" 2 "$rc"
rc=0; scope --base > /dev/null 2>&1 || rc=$?
check_rc "--base without a value: rc 2" 2 "$rc"
rc=0; scope kind scripts > /dev/null 2>&1 || rc=$?
check_rc "two verbs: rc 2" 2 "$rc"
rc=0; (cd "$T" && "$BASH" "$SCOPE" kind) > /dev/null 2>&1 || rc=$?
check_rc "outside a work tree: rc 2" 2 "$rc"

finish
