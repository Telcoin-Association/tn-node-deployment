#!/usr/bin/env bash
# =============================================================================
# tools/tests/partner_docs_check_test.sh -- tools/check-partner-docs.sh on
# fixtures and on the tree
#
#   bash tools/tests/partner_docs_check_test.sh
#
# Fixture trees hold docs/partner/<name>/ with <name>.md, metadata.yaml and a
# text file standing in for <name>.pdf; a stand-in pdftotext on PATH prints
# the part of it before a line "--page--" as page 1. Without git: the form of
# version and date (rule 1), the version line on page 1 (rule 2), the note when
# no base is given, a --base that starts with a dash (no commit, never handed
# to git), a ROOT that starts with a dash after --, control characters in a
# metadata value or a document's name (never printed), the default ROOT, usage
# errors and a missing pdftotext or awk (exit 2). With git, on throwaway
# repositories whose commits carry fixed dates, under a TZ that differs from
# every commit's offset: a changed document must raise its version, compared
# as numbers part by part, and be dated the month of its newest non-merge
# commit, by committer or author date in the commit's own time zone (rule 3);
# a change to the metadata and PDF alone, or to the Markdown only through a
# merge commit, has nothing for rule 3 to judge; an empty, missing or unusable
# base runs rules 1 and 2 only, with one note. Neither the user's git
# configuration nor a git work tree above the temp dir reaches the cases. The
# git cases are skipped where git is missing (the bash:3.2 image). Last, the
# tree itself with no base, skipped without pdftotext. bash 3.2 safe.
# =============================================================================

set -u

# shellcheck source=tools/tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SH="${BASH:-bash}"
TOOL="$TN_TEST_REPO/tools/check-partner-docs.sh"
T="$TN_TEST_TMP"
ORIG_PATH="$PATH"
NOTE="check-partner-docs: note: rule 3 (a changed document raised its version and is dated the month it changed) not run:"
ESC="$(printf '\033')"
BEL="$(printf '\007')"

# The user's git configuration is not read (a core.hooksPath with a failing
# pre-commit hook would refuse the fixture commits), and git looks for no
# repository above $T: when the temp dir sits inside a git work tree, $T/plain
# must still be outside one.
GIT_CONFIG_GLOBAL="$T/gitconfig"
GIT_CEILING_DIRECTORIES="$T"
export GIT_CONFIG_GLOBAL GIT_CEILING_DIRECTORIES
: > "$GIT_CONFIG_GLOBAL"

# The stand-in pdftotext takes only the form the tool uses (-q -f 1 -l 1 PDF
# OUT), writes page 1 of the fixture "PDF" to OUT, and fails as pdftotext does
# on a file it cannot open or one whose first line is "%broken".
STUB="$T/stub"
mkdir -p "$STUB"
cat > "$STUB/pdftotext" <<'EOF'
#!/bin/sh
if [ $# -ne 7 ] || [ "$1" != -q ] || [ "$2" != -f ] || [ "$3" != 1 ] \
    || [ "$4" != -l ] || [ "$5" != 1 ]; then
    echo "pdftotext stand-in: unexpected arguments: $*" >&2
    exit 99
fi
[ -r "$6" ] || exit 1
awk 'NR == 1 && $0 == "%broken" { exit 1 } $0 == "--page--" { exit } { print }' "$6" > "$7"
EOF
chmod 0755 "$STUB/pdftotext"
PATH="$STUB:$PATH"
export PATH

# mkdoc DIR NAME VERSION DATE: a partner document in DIR/docs/partner/NAME
# whose PDF prints its version line.
mkdoc() {
    mkdir -p "$1/docs/partner/$2"
    printf '# The %s document\n\n## A section\n\nSome text.\n' "$2" > "$1/docs/partner/$2/$2.md"
    setmeta "$1" "$2" "$3" "$4"
    setpdf "$1" "$2" "Version $3 · $4"
}

# setmeta DIR NAME VERSION DATE: write NAME's metadata.yaml.
setmeta() {
    printf '# Cover metadata.\nsubtitle: A subtitle\nversion: "%s"\ndate: %s\ncontact: devs@telcoin.org\n' \
        "$3" "$4" > "$1/docs/partner/$2/metadata.yaml"
}

# setpdf DIR NAME LINE: NAME's "PDF", whose page 1 prints LINE between white
# space, among other lines; page 2 follows the line "--page--".
setpdf() {
    printf 'The %s document\n \t %s  \nTelcoin Association\n--page--\nContents\n' \
        "$2" "$3" > "$1/docs/partner/$2/$2.pdf"
}

# touch_md DIR NAME: change NAME's Markdown.
touch_md() {
    printf '\nOne more line.\n' >> "$1/docs/partner/$2/$2.md"
}

# run ARGS...: the tool; OUT gets stdout and stderr, RC the status.
run() {
    OUT="$("$SH" "$TOOL" "$@" 2>&1)"
    RC=$?
}

# notes: the number of note lines in OUT.
notes() {
    printf '%s\n' "$OUT" | grep -c ': note: '
}

# run_split ARGS...: the tool; $T/out and $T/err get its stdout and stderr, RC
# the status.
run_split() {
    "$SH" "$TOOL" "$@" > "$T/out" 2> "$T/err"
    RC=$?
}

# ctl_bytes FILE: the number of bytes in FILE in 001-037 or 177, the newline
# (012) left out.
ctl_bytes() {
    echo $(($(LC_ALL=C tr -cd '\001-\011\013-\037\177' < "$1" | wc -c)))
}

# --- rules 1 and 2, no git ------------------------------------------------------
F="$T/plain"
mkdir -p "$F/docs/partner/assets/fonts" "$F/docs/partner/drafts"
printf 'font\n' > "$F/docs/partner/assets/fonts/README"
printf '# Notes\n' > "$F/docs/partner/drafts/drafts.md"
mkdoc "$F" alpha 1.0 "November 2026"
mkdoc "$F" beta 2.1.3 "October 2026"

run "$F"
check_rc "clean tree, no base: exit 0" 0 "$RC"
check "clean tree, no base: one note, then the summary (assets/ and a directory without metadata.yaml are not documents)" \
    "$(printf '%s\n' "$NOTE no --base was given; rules 1 and 2 only" \
        "check-partner-docs: 2 documents pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (alpha beta)")" \
    "$OUT"
ERR="$("$SH" "$TOOL" "$F" 2>&1 >/dev/null)"
check "the note goes to stderr" "$NOTE no --base was given; rules 1 and 2 only" "$ERR"
STD="$("$SH" "$TOOL" "$F" 2>/dev/null)"
check "the summary goes to stdout" \
    "check-partner-docs: 2 documents pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (alpha beta)" "$STD"

mkdir -p "$F/tools"
cp "$TOOL" "$F/tools/check-partner-docs.sh"
OUT="$(cd "$T" && "$SH" "$F/tools/check-partner-docs.sh" 2>&1)"
check_rc "without ROOT: exit 0" 0 "$?"
check_has "without ROOT: the repository the tool lives in, not the current directory" \
    "check-partner-docs: 2 documents pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (alpha beta)" "$OUT"
rm -rf "$F/tools"

setmeta "$F" alpha 1.0 "20 November 2026"
run "$F"
check_rc "date: 20 November 2026: exit 1" 1 "$RC"
check_has "date: 20 November 2026: names the value and the form" \
    "error: alpha: date is \"20 November 2026\", not a month name and a four-digit year: set date to November 2026 in docs/partner/alpha/metadata.yaml" "$OUT"
check_lacks "date: 20 November 2026: rule 2 does not run for that document" "page 1 of alpha.pdf" "$OUT"
check_has "date: 20 November 2026: the summary on a failure" \
    "check-partner-docs: 1 problem in 1 of 2 documents; fix each as its error line says" "$OUT"
check "date: 20 November 2026: one note" "1" "$(notes)"
run --base "" "$F"
check_rc "date: 20 November 2026 with --base \"\": exit 1" 1 "$RC"

setmeta "$F" alpha 1.0 "2026-11"
run "$F"
check_rc "date: 2026-11: exit 1" 1 "$RC"
check_has "date: 2026-11: names the form" \
    "error: alpha: date is \"2026-11\", not a month name and a four-digit year: set date to a month name and a four-digit year, such as November 2026 in docs/partner/alpha/metadata.yaml" "$OUT"
setmeta "$F" alpha 1.0 "november 2026"
run "$F"
check_rc "date: a month name in lower case: exit 1" 1 "$RC"
setmeta "$F" alpha 1.0 ""
run "$F"
check_rc "no date: exit 1" 1 "$RC"
check_has "no date: says so" \
    "error: alpha: docs/partner/alpha/metadata.yaml has no date: add the month the document last changed, such as November 2026" "$OUT"

for v in 1 v1.2 1.2.3.4 1.2-rc1; do
    setmeta "$F" alpha "$v" "November 2026"
    run "$F"
    check_rc "version $v: exit 1" 1 "$RC"
    check_has "version $v: names the value and the form" \
        "error: alpha: version is \"$v\", not of the form 1.2 or 1.2.3 (digits and dots only): fix version in docs/partner/alpha/metadata.yaml" "$OUT"
done
setmeta "$F" alpha "" "November 2026"
run "$F"
check_rc "no version: exit 1" 1 "$RC"
check_has "no version: says so" \
    "error: alpha: docs/partner/alpha/metadata.yaml has no version: add one of the form 1.2 or 1.2.3" "$OUT"
setmeta "$F" alpha 1.0 "November 2026"

setpdf "$F" alpha "Version 0.9 · November 2026"
run "$F"
check_rc "a stale version line on page 1: exit 1" 1 "$RC"
check_has "a stale version line on page 1: says to rebuild" \
    "error: alpha: page 1 of alpha.pdf does not print \"Version 1.0 · November 2026\": rebuild with bash tools/build-partner-pdf.sh alpha" "$OUT"
setpdf "$F" alpha "Version 1.0 · November 2026 (draft)"
run "$F"
check_rc "the version line with more text on it: exit 1" 1 "$RC"
setpdf "$F" alpha "Version 1.0 - November 2026"
run "$F"
check_rc "the version line with another separator: exit 1" 1 "$RC"
printf 'The alpha document\n--page--\nVersion 1.0 · November 2026\n' > "$F/docs/partner/alpha/alpha.pdf"
run "$F"
check_rc "the version line on page 2 only: exit 1" 1 "$RC"
printf '%%broken\nVersion 1.0 · November 2026\n' > "$F/docs/partner/alpha/alpha.pdf"
run "$F"
check_rc "a PDF pdftotext cannot read: exit 1" 1 "$RC"
check_has "a PDF pdftotext cannot read: says to rebuild" \
    "error: alpha: pdftotext cannot read page 1 of alpha.pdf: rebuild with bash tools/build-partner-pdf.sh alpha" "$OUT"
rm -f "$F/docs/partner/alpha/alpha.pdf"
run "$F"
check_rc "no PDF: exit 1" 1 "$RC"
check_has "no PDF: says to build it" \
    "error: alpha: docs/partner/alpha/alpha.pdf is missing: build it with bash tools/build-partner-pdf.sh alpha" "$OUT"
setpdf "$F" alpha "Version 1.0 · November 2026"

setmeta "$F" alpha 1.0 "20 November 2026"
setpdf "$F" beta "Version 2.1.2 · October 2026"
run "$F"
check_rc "two failing documents: exit 1" 1 "$RC"
check "two failing documents: both reported, then the summary" \
    "$(printf '%s\n' "$NOTE no --base was given; rules 1 and 2 only" \
        "error: alpha: date is \"20 November 2026\", not a month name and a four-digit year: set date to November 2026 in docs/partner/alpha/metadata.yaml" \
        "error: beta: page 1 of beta.pdf does not print \"Version 2.1.3 · October 2026\": rebuild with bash tools/build-partner-pdf.sh beta" \
        "check-partner-docs: 2 problems in 2 of 2 documents; fix each as its error line says")" \
    "$OUT"
setmeta "$F" alpha 1.0 "November 2026"
setpdf "$F" beta "Version 2.1.3 · October 2026"
run "$F"
check_rc "the fixture is whole again: exit 0" 0 "$RC"

run --base 0123456789abcdef0123456789abcdef01234567 "$F"
check_rc "a base on a tree with no git history: exit 0" 0 "$RC"
check "a base on a tree with no git history: one note" "1" "$(notes)"

# A --base that starts with a dash is not a commit and never reaches git, which
# would take it as an option (and print its usage for -h).
PASS12="check-partner-docs: 2 documents pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (alpha beta)"
for b in -h --upload-pack=x; do
    run --base "$b" "$F"
    check_rc "--base $b: exit 0" 0 "$RC"
    check "--base $b: one note saying it is not a commit, then rules 1 and 2" \
        "$(printf '%s\n' "$NOTE $b is not a commit; rules 1 and 2 only" "$PASS12")" "$OUT"
    check_lacks "--base $b: no usage text" "usage" "$OUT"
done
setpdf "$F" beta "Version 2.1.2 · October 2026"
run --base -h "$F"
check_rc "--base -h, a stale PDF: rules 1 and 2 still run, exit 1" 1 "$RC"
check_has "--base -h, a stale PDF: the rule 2 error" \
    "error: beta: page 1 of beta.pdf does not print \"Version 2.1.3 · October 2026\": rebuild with bash tools/build-partner-pdf.sh beta" "$OUT"
setpdf "$F" beta "Version 2.1.3 · October 2026"

# A ROOT whose name starts with a dash, given after -- as a relative path.
cp -R "$F" "$T/-dash"
OUT="$(cd "$T" && "$SH" "$TOOL" -- -dash 2>&1)"
RC=$?
check_rc "ROOT -dash after --, relative: exit 0" 0 "$RC"
check "ROOT -dash after --, relative: read like any ROOT" \
    "$(printf '%s\n' "$NOTE no --base was given; rules 1 and 2 only" "$PASS12")" "$OUT"
setpdf "$T/-dash" beta "Version 2.1.2 · October 2026"
OUT="$(cd "$T" && "$SH" "$TOOL" -- -dash 2>&1)"
RC=$?
check_rc "ROOT -dash after --, a stale PDF: exit 1" 1 "$RC"
check_has "ROOT -dash after --, a stale PDF: the rule 2 error" \
    "error: beta: page 1 of beta.pdf does not print \"Version 2.1.3 · October 2026\": rebuild with bash tools/build-partner-pdf.sh beta" "$OUT"

# Control characters in metadata values: an escape sequence and a BEL in
# version and in date. No byte in 001-037 or 177 but the newline is printed.
C="$T/ctl"
mkdoc "$C" alpha 1.0 "November 2026"
printf 'version: "1.0%s[31m%s"\ndate: November 2026%s[31m%s\ncontact: devs@telcoin.org\n' \
    "$ESC" "$BEL" "$ESC" "$BEL" > "$C/docs/partner/alpha/metadata.yaml"
check "control characters: the fixture's metadata.yaml holds 4 of them" "4" \
    "$(ctl_bytes "$C/docs/partner/alpha/metadata.yaml")"
run_split "$C"
check_rc "control characters in version and date: exit 1" 1 "$RC"
check "control characters in version and date: none on stdout" "0" "$(ctl_bytes "$T/out")"
check "control characters in version and date: none on stderr" "0" "$(ctl_bytes "$T/err")"
check_has "control characters in version: the error names the value without them" \
    "error: alpha: version is \"1.0[31m\", not of the form 1.2 or 1.2.3 (digits and dots only): fix version in docs/partner/alpha/metadata.yaml" \
    "$(cat "$T/out")"
check_has "control characters in date: the error names the value without them" \
    "error: alpha: date is \"November 2026[31m\", not a month name and a four-digit year: set date to November 2026 in docs/partner/alpha/metadata.yaml" \
    "$(cat "$T/out")"

# A document directory whose name holds an escape sequence.
E="$T/escname"
EN="e${ESC}[31msc"
if mkdir -p "$E/docs/partner/$EN" 2>/dev/null && [ -d "$E/docs/partner/$EN" ]; then
    mkdoc "$E" "$EN" 1.0 "November 2026"
    run_split "$E"
    check_rc "an escape sequence in a document's name, passing: exit 0" 0 "$RC"
    check "an escape sequence in a document's name, passing: none on stdout" "0" "$(ctl_bytes "$T/out")"
    check "an escape sequence in a document's name, passing: none on stderr" "0" "$(ctl_bytes "$T/err")"
    check "an escape sequence in a document's name, passing: the summary names it without the escape" \
        "check-partner-docs: 1 document pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (e[31msc)" \
        "$(cat "$T/out")"
    setpdf "$E" "$EN" "Version 0.9 · November 2026"
    run_split "$E"
    check_rc "an escape sequence in a document's name, failing: exit 1" 1 "$RC"
    check "an escape sequence in a document's name, failing: none on stdout" "0" "$(ctl_bytes "$T/out")"
    check "an escape sequence in a document's name, failing: none on stderr" "0" "$(ctl_bytes "$T/err")"
    check "an escape sequence in a document's name, failing: the error names it without the escape" \
        "error: e[31msc: page 1 of e[31msc.pdf does not print \"Version 1.0 · November 2026\": rebuild with bash tools/build-partner-pdf.sh e[31msc" \
        "$(cat "$T/out")"
else
    skip "an escape sequence in a document's name" "the file system refuses the name"
fi

# --- cannot run: exit 2 ---------------------------------------------------------
run --bogus "$F"
check_rc "unknown option: exit 2" 2 "$RC"
check_has "unknown option: says which" "check-partner-docs: unknown option --bogus" "$OUT"
run "$F" --base
check_rc "--base without a value: exit 2" 2 "$RC"
check_has "--base without a value: says so" \
    "check-partner-docs: --base needs a value (a commit, or \"\" for none)" "$OUT"
run "$F" "$F"
check_rc "two ROOTs: exit 2" 2 "$RC"
run "$T/nowhere"
check_rc "ROOT not a directory: exit 2" 2 "$RC"
run "$T"
check_rc "ROOT without docs/partner: exit 2" 2 "$RC"
check "ROOT without docs/partner: says so" "check-partner-docs: $T has no docs/partner directory" "$OUT"
mkdir -p "$T/empty/docs/partner/assets"
run "$T/empty"
check_rc "docs/partner with no document: exit 2" 2 "$RC"
run --help
check_rc "--help: exit 0" 0 "$RC"

# A PATH of symlinks to the tools the script needs, less one: trimming PATH
# cannot hide one tool of /usr/bin.
# linkdir DIR TOOL...: DIR holds a symlink to each TOOL found on PATH.
linkdir() {
    local dir="$1" t p
    shift
    mkdir -p "$dir"
    for t in "$@"; do
        p="$(type -P "$t")"
        if [ -n "$p" ]; then ln -s "$p" "$dir/$t"; fi
    done
}
linkdir "$T/bin-nopdf" awk mktemp rm dirname git
OUT="$(PATH="$T/bin-nopdf" "$SH" "$TOOL" "$F" 2>&1)"
check_rc "no pdftotext: exit 2" 2 "$?"
check "no pdftotext: says so" \
    "check-partner-docs: pdftotext is not installed (poppler: apt install poppler-utils, brew install poppler)" "$OUT"
linkdir "$T/bin-noawk" pdftotext mktemp rm dirname git
OUT="$(PATH="$T/bin-noawk" "$SH" "$TOOL" "$F" 2>&1)"
check_rc "no awk: exit 2" 2 "$?"
check "no awk: says so" "check-partner-docs: awk is not installed" "$OUT"

# --- rule 3 and the base, on git fixtures ---------------------------------------
git_cases() {
    # The user's git configuration is not read; the commits' offsets differ
    # from TZ (UTC+9), so a month that came out of TZ would be wrong.
    HOME="$T/home"
    XDG_CONFIG_HOME="$T/home/.config"
    GIT_CONFIG_NOSYSTEM=1
    TZ=JST-9
    export HOME XDG_CONFIG_HOME GIT_CONFIG_NOSYSTEM TZ
    mkdir -p "$HOME"

    local n=0 main side

    # g REPO ARGS...: git in REPO, whatever the user's configuration says.
    g() {
        local r="$1"
        shift
        git -C "$r" -c user.name=fixture -c user.email=fixture@example.invalid \
            -c commit.gpgsign=false -c tag.gpgsign=false "$@"
    }
    # commit REPO COMMITTER-DATE [AUTHOR-DATE]: commit every change in REPO.
    commit() {
        g "$1" add -A
        (
            GIT_COMMITTER_DATE="$2"
            GIT_AUTHOR_DATE="${3:-$2}"
            export GIT_COMMITTER_DATE GIT_AUTHOR_DATE
            g "$1" commit -q -m "change of $2"
        )
    }
    # fresh: a new repository R holding alpha 1.0 and beta 2.1.3, both dated
    # November 2026, committed on 2026-11-10 as BASE.
    fresh() {
        n=$((n + 1))
        R="$T/repo$n"
        mkdir -p "$R/docs/partner/assets/fonts"
        git -c init.defaultBranch=main init -q "$R"
        printf 'font\n' > "$R/docs/partner/assets/fonts/README"
        mkdoc "$R" alpha 1.0 "November 2026"
        mkdoc "$R" beta 2.1.3 "November 2026"
        commit "$R" 2026-11-10T12:00:00+00:00
        BASE="$(g "$R" rev-parse HEAD)"
    }

    fresh
    run --base "$BASE" "$R"
    check_rc "git: clean tree with a base: exit 0" 0 "$RC"
    check "git: clean tree with a base: no note, rule 3 ran" \
        "check-partner-docs: 2 documents pass rules 1 to 3 (version and date, page 1 of the PDF, raised and dated against ${BASE:0:12}) (alpha beta)" "$OUT"
    printf 'readme\n' > "$R/README.md"
    commit "$R" 2027-01-05T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: a change outside the Markdown in a later month: exit 0" 0 "$RC"

    # Markdown changed with no bump.
    fresh
    touch_md "$R" alpha
    commit "$R" 2026-12-03T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: Markdown changed, no bump: exit 1" 1 "$RC"
    check_has "git: Markdown changed, no bump: the version error" \
        "error: alpha: alpha.md changed and version did not rise (1.0, the base has 1.0): raise version in docs/partner/alpha/metadata.yaml" "$OUT"
    check_has "git: Markdown changed, no bump: the date error" \
        "error: alpha: date is November 2026 and the Markdown last changed in December 2026: set date to December 2026 in docs/partner/alpha/metadata.yaml" "$OUT"
    check_lacks "git: Markdown changed, no bump: the other document passes" "error: beta" "$OUT"
    check "git: Markdown changed, no bump: no note" "0" "$(notes)"
    setmeta "$R" alpha 0.9 "December 2026"
    setpdf "$R" alpha "Version 0.9 · December 2026"
    run --base "$BASE" "$R"
    check_rc "git: version lowered: exit 1" 1 "$RC"
    check "git: version lowered: the version error only" \
        "$(printf '%s\n' "error: alpha: alpha.md changed and version did not rise (0.9, the base has 1.0): raise version in docs/partner/alpha/metadata.yaml" \
            "check-partner-docs: 1 problem in 1 of 2 documents; fix each as its error line says")" "$OUT"

    # Version raised, month stale; then the month right and the PDF stale.
    fresh
    touch_md "$R" alpha
    setmeta "$R" alpha 1.1 "November 2026"
    setpdf "$R" alpha "Version 1.1 · November 2026"
    commit "$R" 2026-12-03T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: version raised, month stale: exit 1" 1 "$RC"
    check "git: version raised, month stale: the date error names the month to set" \
        "$(printf '%s\n' "error: alpha: date is November 2026 and the Markdown last changed in December 2026: set date to December 2026 in docs/partner/alpha/metadata.yaml" \
            "check-partner-docs: 1 problem in 1 of 2 documents; fix each as its error line says")" "$OUT"
    setmeta "$R" alpha 1.1 "December 2026"
    commit "$R" 2026-12-04T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: month right, PDF line stale: exit 1" 1 "$RC"
    check "git: month right, PDF line stale: the rebuild error only" \
        "$(printf '%s\n' "error: alpha: page 1 of alpha.pdf does not print \"Version 1.1 · December 2026\": rebuild with bash tools/build-partner-pdf.sh alpha" \
            "check-partner-docs: 1 problem in 1 of 2 documents; fix each as its error line says")" "$OUT"
    setpdf "$R" alpha "Version 1.1 · December 2026"
    commit "$R" 2026-12-04T11:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: version raised, month right, PDF rebuilt: exit 0" 0 "$RC"

    # A new document in the change.
    fresh
    mkdoc "$R" gamma 1.0 "December 2026"
    commit "$R" 2026-12-05T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: a new document: exit 0" 0 "$RC"
    check "git: a new document: passes rule 3" \
        "check-partner-docs: 3 documents pass rules 1 to 3 (version and date, page 1 of the PDF, raised and dated against ${BASE:0:12}) (alpha beta gamma)" "$OUT"

    # The last day of a month: 2026-11-30 23:30 at -06:00 is December in UTC
    # and in TZ, and November where it was committed.
    fresh
    touch_md "$R" alpha
    setmeta "$R" alpha 1.1 "November 2026"
    setpdf "$R" alpha "Version 1.1 · November 2026"
    commit "$R" 2026-11-30T23:30:00-06:00
    run --base "$BASE" "$R"
    check_rc "git: committed on the last day of a month, dated that month: exit 0" 0 "$RC"
    setmeta "$R" alpha 1.1 "December 2026"
    setpdf "$R" alpha "Version 1.1 · December 2026"
    run --base "$BASE" "$R"
    check_rc "git: committed on the last day of a month, dated the next: exit 1" 1 "$RC"
    check_has "git: committed on the last day of a month, dated the next: names the commit's month" \
        "error: alpha: date is December 2026 and the Markdown last changed in November 2026: set date to November 2026 in docs/partner/alpha/metadata.yaml" "$OUT"

    # Author and committer months differ.
    fresh
    touch_md "$R" alpha
    setmeta "$R" alpha 1.1 "November 2026"
    setpdf "$R" alpha "Version 1.1 · November 2026"
    commit "$R" 2026-12-02T10:00:00+00:00 2026-11-20T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: author and committer months differ, dated the author's: exit 0" 0 "$RC"
    setmeta "$R" alpha 1.1 "December 2026"
    setpdf "$R" alpha "Version 1.1 · December 2026"
    run --base "$BASE" "$R"
    check_rc "git: author and committer months differ, dated the committer's: exit 0" 0 "$RC"
    setmeta "$R" alpha 1.1 "October 2026"
    setpdf "$R" alpha "Version 1.1 · October 2026"
    run --base "$BASE" "$R"
    check_rc "git: author and committer months differ, dated a third month: exit 1" 1 "$RC"
    check_has "git: author and committer months differ, dated a third month: names both" \
        "error: alpha: date is October 2026 and the newest change to alpha.md was authored in November 2026 and committed in December 2026: set date to November 2026 or December 2026 in docs/partner/alpha/metadata.yaml" "$OUT"

    # A merge commit newer than the change, in a later month, does not count.
    # Its shape is the merge GitHub makes for a pull request run: the base is
    # its first parent, and both sides changed the Markdown, so the merge
    # differs from each parent there and git log would list it.
    fresh
    main="$(g "$R" symbolic-ref --short HEAD)"
    g "$R" checkout -q -b topic
    touch_md "$R" alpha
    setmeta "$R" alpha 1.1 "November 2026"
    setpdf "$R" alpha "Version 1.1 · November 2026"
    commit "$R" 2026-11-20T10:00:00+00:00
    g "$R" checkout -q "$main"
    printf '# The alpha document, revised\n\n## A section\n\nSome text.\n' > "$R/docs/partner/alpha/alpha.md"
    commit "$R" 2026-11-15T10:00:00+00:00
    BASE="$(g "$R" rev-parse HEAD)"
    (
        GIT_COMMITTER_DATE=2027-01-05T10:00:00+00:00
        GIT_AUTHOR_DATE=2027-01-05T10:00:00+00:00
        export GIT_COMMITTER_DATE GIT_AUTHOR_DATE
        g "$R" merge -q --no-ff -m "merge topic" topic >/dev/null
    )
    check "git: the fixture's HEAD is a merge commit" "3" \
        "$(g "$R" rev-list --parents -n 1 HEAD | awk '{ print NF }')"
    check "git: the merge commit changed the Markdown against both parents" "1 1" \
        "$(g "$R" diff --quiet HEAD^1 HEAD -- docs/partner/alpha/alpha.md; printf '%s ' "$?"
            g "$R" diff --quiet HEAD^2 HEAD -- docs/partner/alpha/alpha.md; printf '%s' "$?")"
    run --base "$BASE" "$R"
    check_rc "git: a merge commit in a later month: exit 0" 0 "$RC"
    setmeta "$R" alpha 1.1 "January 2027"
    setpdf "$R" alpha "Version 1.1 · January 2027"
    run --base "$BASE" "$R"
    check_rc "git: dated the merge commit's month: exit 1" 1 "$RC"
    check_has "git: dated the merge commit's month: names the change's month" \
        "error: alpha: date is January 2027 and the Markdown last changed in November 2026: set date to November 2026 in docs/partner/alpha/metadata.yaml" "$OUT"

    # Rule 3a compares versions as numbers, part by part.
    # bump OLD NEW: a fresh R whose base has alpha at version OLD; the change
    # edits alpha.md and sets version NEW, dated the month it was committed.
    bump() {
        fresh
        setmeta "$R" alpha "$1" "November 2026"
        setpdf "$R" alpha "Version $1 · November 2026"
        commit "$R" 2026-11-11T10:00:00+00:00
        BASE="$(g "$R" rev-parse HEAD)"
        touch_md "$R" alpha
        setmeta "$R" alpha "$2" "December 2026"
        setpdf "$R" alpha "Version $2 · December 2026"
        commit "$R" 2026-12-03T10:00:00+00:00
        run --base "$BASE" "$R"
    }
    bump 1.9 1.10
    check_rc "git: version 1.9 to 1.10 (numbers, not strings): exit 0" 0 "$RC"
    bump 1.10 1.9
    check_rc "git: version 1.10 to 1.9: exit 1" 1 "$RC"
    check "git: version 1.10 to 1.9: the version error only" \
        "$(printf '%s\n' "error: alpha: alpha.md changed and version did not rise (1.9, the base has 1.10): raise version in docs/partner/alpha/metadata.yaml" \
            "check-partner-docs: 1 problem in 1 of 2 documents; fix each as its error line says")" "$OUT"
    bump 1.2 1.2.0
    check_rc "git: version 1.2 to 1.2.0 (equal, not greater): exit 1" 1 "$RC"
    check_has "git: version 1.2 to 1.2.0: the version error" \
        "error: alpha: alpha.md changed and version did not rise (1.2.0, the base has 1.2): raise version in docs/partner/alpha/metadata.yaml" "$OUT"
    bump 1.2 1.2.1
    check_rc "git: version 1.2 to 1.2.1: exit 0" 0 "$RC"
    bump 1.9 2.0
    check_rc "git: version 1.9 to 2.0: exit 0" 0 "$RC"

    # Only metadata.yaml and the PDF changed, the Markdown not: rule 3 does not
    # apply, with the base's version and a month no commit has.
    fresh
    setmeta "$R" alpha 1.0 "January 2027"
    setpdf "$R" alpha "Version 1.0 · January 2027"
    commit "$R" 2026-12-03T10:00:00+00:00
    check "git: metadata-only fixture: the document's directory changed, its Markdown did not" "1 0" \
        "$(g "$R" diff --quiet "$BASE" HEAD -- docs/partner/alpha; printf '%s ' "$?"
            g "$R" diff --quiet "$BASE" HEAD -- docs/partner/alpha/alpha.md; printf '%s' "$?")"
    run --base "$BASE" "$R"
    check_rc "git: only metadata.yaml and the PDF changed, same version, another month: exit 0" 0 "$RC"
    check "git: only metadata.yaml and the PDF changed: rules 1 to 3 pass" \
        "check-partner-docs: 2 documents pass rules 1 to 3 (version and date, page 1 of the PDF, raised and dated against ${BASE:0:12}) (alpha beta)" "$OUT"

    # The Markdown differs from the base only through a merge commit: no
    # non-merge commit after the base touched it, so 3b has nothing to judge.
    fresh
    main="$(g "$R" symbolic-ref --short HEAD)"
    g "$R" checkout -q -b topic
    printf 'topic\n' > "$R/topic.txt"
    commit "$R" 2026-11-20T10:00:00+00:00
    g "$R" checkout -q "$main"
    g "$R" merge -q --no-ff --no-commit topic >/dev/null 2>&1
    touch_md "$R" alpha
    setmeta "$R" alpha 1.1 "March 2027"
    setpdf "$R" alpha "Version 1.1 · March 2027"
    commit "$R" 2027-01-05T10:00:00+00:00
    check "git: merge-only fixture: HEAD is a merge commit" "3" \
        "$(g "$R" rev-list --parents -n 1 HEAD | awk '{ print NF }')"
    check "git: merge-only fixture: the Markdown differs from the base, and no non-merge commit after it touched it" "1|" \
        "$(g "$R" diff --quiet "$BASE" HEAD -- docs/partner/alpha/alpha.md; printf '%s|' "$?"
            g "$R" log --no-merges --format=%H "${BASE}..HEAD" -- docs/partner/alpha/alpha.md)"
    run --base "$BASE" "$R"
    check_rc "git: the Markdown changed only in a merge commit, version raised, dated a month no commit has: exit 0" 0 "$RC"
    check "git: the Markdown changed only in a merge commit: rules 1 to 3 pass" \
        "check-partner-docs: 2 documents pass rules 1 to 3 (version and date, page 1 of the PDF, raised and dated against ${BASE:0:12}) (alpha beta)" "$OUT"

    # Two failing documents.
    fresh
    touch_md "$R" alpha
    touch_md "$R" beta
    commit "$R" 2026-12-03T10:00:00+00:00
    run --base "$BASE" "$R"
    check_rc "git: two documents changed, no bump: exit 1" 1 "$RC"
    check "git: two documents changed, no bump: every failure of both, then the summary" \
        "$(printf '%s\n' \
            "error: alpha: alpha.md changed and version did not rise (1.0, the base has 1.0): raise version in docs/partner/alpha/metadata.yaml" \
            "error: alpha: date is November 2026 and the Markdown last changed in December 2026: set date to December 2026 in docs/partner/alpha/metadata.yaml" \
            "error: beta: beta.md changed and version did not rise (2.1.3, the base has 2.1.3): raise version in docs/partner/beta/metadata.yaml" \
            "error: beta: date is November 2026 and the Markdown last changed in December 2026: set date to December 2026 in docs/partner/beta/metadata.yaml" \
            "check-partner-docs: 4 problems in 2 of 2 documents; fix each as its error line says")" "$OUT"

    # No usable base on that same tree: rules 1 and 2 only, one note, exit 0.
    run --base "" "$R"
    check_rc "git: --base \"\": exit 0" 0 "$RC"
    check "git: --base \"\": one note, rules 1 and 2 only" \
        "$(printf '%s\n' "$NOTE --base is empty; rules 1 and 2 only" \
            "check-partner-docs: 2 documents pass rules 1 and 2 (version and date, page 1 of the PDF); rule 3 not run (alpha beta)")" "$OUT"
    run "$R"
    check_rc "git: no --base: exit 0" 0 "$RC"
    check_has "git: no --base: the note" "$NOTE no --base was given; rules 1 and 2 only" "$OUT"
    check "git: no --base: one note" "1" "$(notes)"
    run --base 0123456789abcdef0123456789abcdef01234567 "$R"
    check_rc "git: a base that is not a commit: exit 0" 0 "$RC"
    check_has "git: a base that is not a commit: the note" \
        "$NOTE 0123456789abcdef0123456789abcdef01234567 is not a commit in this clone; rules 1 and 2 only" "$OUT"
    check "git: a base that is not a commit: one note" "1" "$(notes)"
    run --base -n "$R"
    check_rc "git: a base that looks like an option: exit 0" 0 "$RC"
    check "git: a base that looks like an option: one note" "1" "$(notes)"
    for b in -h --upload-pack=x; do
        run --base "$b" "$R"
        check_rc "git: --base $b: exit 0" 0 "$RC"
        check "git: --base $b: one note saying it is not a commit, then rules 1 and 2" \
            "$(printf '%s\n' "$NOTE $b is not a commit; rules 1 and 2 only" "$PASS12")" "$OUT"
        check_lacks "git: --base $b: no usage text from git" "usage" "$OUT"
    done
    main="$(g "$R" symbolic-ref --short HEAD)"
    g "$R" checkout -q -b side "$BASE"
    printf 'side\n' > "$R/side.txt"
    commit "$R" 2026-12-01T10:00:00+00:00
    side="$(g "$R" rev-parse HEAD)"
    g "$R" checkout -q "$main"
    run --base "$side" "$R"
    check_rc "git: a base that is not an ancestor of HEAD: exit 0" 0 "$RC"
    check_has "git: a base that is not an ancestor of HEAD: the note" \
        "$NOTE $side is not an ancestor of HEAD; rules 1 and 2 only" "$OUT"
    check "git: a base that is not an ancestor of HEAD: one note" "1" "$(notes)"
    mkdir -p "$R/nested"
    cp -R "$R/docs" "$R/nested/docs"
    run --base "$BASE" "$R/nested"
    check_rc "git: ROOT below the top of its work tree: exit 0" 0 "$RC"
    check_has "git: ROOT below the top of its work tree: the note" \
        "$NOTE $R/nested is not the top of its git work tree; rules 1 and 2 only" "$OUT"
    rm -rf "$R/nested"
    g "$R" checkout -q --orphan unborn
    run --base "$BASE" "$R"
    check_rc "git: HEAD not a commit: exit 0" 0 "$RC"
    check_has "git: HEAD not a commit: the note" "$NOTE HEAD is not a commit; rules 1 and 2 only" "$OUT"
    run --base "$BASE" "$F"
    check_rc "git: ROOT not a git work tree: exit 0" 0 "$RC"
    check_has "git: ROOT not a git work tree: the note" "$NOTE $F is not a git work tree; rules 1 and 2 only" "$OUT"
}

if command -v git >/dev/null 2>&1; then
    git_cases
else
    skip "rule 3 and the base on git fixtures" "git is not installed"
fi

# --- the tree ---------------------------------------------------------------------
if [ -n "$(PATH="$ORIG_PATH"; type -P pdftotext)" ]; then
    OUT="$(PATH="$ORIG_PATH" "$SH" "$TOOL" "$TN_TEST_REPO" 2>&1)"
    RC=$?
    case "$RC" in
        0) check_rc "the tree, no base: every partner document passes rules 1 and 2" 0 "$RC" ;;
        *) check "the tree, no base: every partner document passes rules 1 and 2" "0" "$RC: $OUT" ;;
    esac
else
    skip "the tree, no base: every partner document passes rules 1 and 2" "pdftotext is not installed"
fi

finish
