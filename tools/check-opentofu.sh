#!/usr/bin/env bash
# =============================================================================
# tools/check-opentofu.sh -- the static checks of opentofu/, every tool run
# from a Docker image pinned by digest
#
#   bash tools/check-opentofu.sh [--only fmt|validate|test|terragrunt|tflint|checkov]...
#                                   [--root DIR]...
#
# For each OpenTofu root that exists among opentofu/modules/host-plan,
# opentofu/aws, opentofu/gcp and opentofu/azure, in that order:
#   fmt       tofu fmt -check -recursive -diff
#   validate  tofu init -backend=false (-lockfile=readonly when the root
#             has a .terraform.lock.hcl), then tofu validate
#   test      the same init, then tofu test
# then over opentofu/terragrunt/ (skipped when it does not exist, and when
# --root names something else):
#   terragrunt  terragrunt hcl fmt --check
# then over opentofu/ as a whole (or over each --root given):
#   tflint    tflint --init and tflint --recursive, with opentofu/.tflint.hcl,
#             which pins the aws, google and azurerm rulesets
#   checkov   checkov with opentofu/.checkov.yaml
# --only picks one of these (repeat it for more); --root DIR, relative to the
# repository root, checks DIR instead of the default roots (repeat it too).
#
# Nothing here needs cloud credentials, and none can reach a container: no
# host environment is passed in except GITHUB_TOKEN to tflint (it lifts the
# GitHub rate limit on the ruleset download), and no home directory is
# mounted. Only init and tflint --init get a network, to fetch providers and
# rulesets; fmt, validate, test and checkov run with --network none, so a
# test that reached a real provider instead of a mock fails. Nothing runs plan
# or apply outside tofu test.
#
# Containers run as the calling user, so the .terraform/ directories they leave
# in each root belong to you (.gitignore keeps them out of git). Providers and
# rulesets are cached in ${XDG_CACHE_HOME:-~/.cache}/tn-check-opentofu;
# TN_TOFU_CACHE_DIR names another directory.
#
# Exit status:
#   0  every check passed
#   1  a check failed; each failure is named in the summary on stderr
#   2  the checks cannot run: a usage error, no docker or a Docker daemon that
#      does not answer, a --root that is not a directory of the repository
#
# Maintainer tooling: update-scripts.sh does not track tools/ and this file has
# no .sha256 sidecar. bash 3.2 safe.
# =============================================================================

set -uo pipefail

readonly TOFU_IMAGE="ghcr.io/opentofu/opentofu:1.13.11@sha256:5223c0208298aa2af371ed072cb2401b60823c5508e56060d0b89d60c19a691f"
# Terragrunt has no maintained official image, so the check runs Gruntwork's
# release binary, verified against the release's SHA256SUMS, inside TOFU_IMAGE
# (the binary is static). Bump the version and both sums together.
readonly TG_VERSION="1.2.3"
readonly TG_SHA256_AMD64="f55f5943f7a5976b1a3675bbbe540cf81bbba3e415c18e980203f0fd664dae6b"
readonly TG_SHA256_ARM64="ac27de1383e298a91a4268b5f300852a9ef96bf2b07b4603b5784fd790b9dc05"
readonly TFLINT_IMAGE="ghcr.io/terraform-linters/tflint:v0.66.0@sha256:65b9944a9274c4989492c1d79998c2801664bf8a55fddb4bd3a9e6d73a006ddc"
readonly CHECKOV_IMAGE="bridgecrew/checkov:3.4.11@sha256:68da9ede242807850ab346b533dc1e4d2b00e15a9e6b4b595654d39c7f2e2566"

readonly DEFAULT_ROOTS="opentofu/modules/host-plan opentofu/aws opentofu/gcp opentofu/azure"
readonly ALL_STEPS="fmt validate test terragrunt tflint checkov"

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ONLY=""
ROOTS=""
FAILED=""

usage() {
    cat <<'EOF'
usage: tools/check-opentofu.sh [--only fmt|validate|test|terragrunt|tflint|checkov]... [--root DIR]...
EOF
}

say() { printf '==> %s\n' "$*" >&2; }

fail() {
    FAILED="${FAILED}${FAILED:+
}  $*"
    printf 'FAILED: %s\n' "$*" >&2
}

want() {
    [[ -z "$ONLY" ]] && return 0
    case " $ONLY " in *" $1 "*) return 0 ;; esac
    return 1
}

# run_tofu NET DIR ARGS... -- tofu in DIR (relative to the repository root),
# with the network NET (none, or bridge for init).
run_tofu() {
    local net="$1" dir="$2"
    shift 2
    docker run --rm --network "$net" -u "$(id -u):$(id -g)" \
        -e HOME=/tmp -e TF_IN_AUTOMATION=1 -e TF_INPUT=0 \
        -e TF_PLUGIN_CACHE_DIR=/cache/opentofu-plugins \
        -v "${REPO}:/w" -v "${CACHE}:/cache" -w "/w/${dir}" \
        "$TOFU_IMAGE" "$@"
}

# tofu_init DIR -- init without a backend, holding a root that has a lock file to
# it. Once per root (validate and test share it): a failure is named once and
# the root's later steps are skipped.
INIT_OK=""
INIT_BAD=""
tofu_init() {
    local dir="$1" lock=""
    case " $INIT_OK " in *" $dir "*) return 0 ;; esac
    case " $INIT_BAD " in *" $dir "*) return 1 ;; esac
    [[ -f "${REPO}/${dir}/.terraform.lock.hcl" ]] && lock="-lockfile=readonly"
    say "tofu init ${dir}"
    # shellcheck disable=SC2086  # lock is one word or none
    if run_tofu bridge "$dir" init -backend=false -no-color $lock; then
        INIT_OK="${INIT_OK} ${dir}"
        return 0
    fi
    INIT_BAD="${INIT_BAD} ${dir}"
    fail "tofu init ${dir}"
    return 1
}

check_root() {
    local dir="$1"
    case "$dir" in opentofu/terragrunt|opentofu/terragrunt/*) return 0 ;; esac
    if want fmt; then
        say "tofu fmt ${dir}"
        run_tofu none "$dir" fmt -check -recursive -diff -no-color || fail "tofu fmt ${dir}"
    fi
    if want validate && tofu_init "$dir"; then
        say "tofu validate ${dir}"
        run_tofu none "$dir" validate -no-color || fail "tofu validate ${dir}"
    fi
    if want test && tofu_init "$dir"; then
        say "tofu test ${dir}"
        run_tofu none "$dir" test -no-color || fail "tofu test ${dir}"
    fi
}

# run_terragrunt_fmt DIR -- terragrunt hcl fmt --check over DIR. It needs no
# network and no provider: it only reads the .hcl files.
run_terragrunt_fmt() {
    local dir="$1" arch want bin
    say "terragrunt hcl fmt --check ${dir}"
    arch="$(docker version --format '{{.Server.Arch}}' 2>/dev/null)"
    case "$arch" in
        amd64) want="$TG_SHA256_AMD64" ;;
        arm64) want="$TG_SHA256_ARM64" ;;
        *) fail "terragrunt hcl fmt ${dir}: no pinned Terragrunt binary for Docker architecture '${arch}'"; return ;;
    esac
    bin="${CACHE}/terragrunt-${TG_VERSION}-linux-${arch}"
    if [[ ! -x "$bin" ]]; then
        curl -fsSL -o "${bin}.tmp" \
            "https://github.com/gruntwork-io/terragrunt/releases/download/v${TG_VERSION}/terragrunt_linux_${arch}" \
            || { fail "terragrunt hcl fmt ${dir}: download of Terragrunt ${TG_VERSION} failed"; return; }
        if [[ "$( (sha256sum "${bin}.tmp" 2>/dev/null || shasum -a 256 "${bin}.tmp") | cut -d' ' -f1)" != "$want" ]]; then
            rm -f "${bin}.tmp"
            fail "terragrunt hcl fmt ${dir}: Terragrunt ${TG_VERSION} does not match its pinned SHA256"
            return
        fi
        chmod 0755 "${bin}.tmp" && mv "${bin}.tmp" "$bin"
    fi
    docker run --rm --network none -u "$(id -u):$(id -g)" \
        -e HOME=/tmp -e TG_NON_INTERACTIVE=true \
        -v "${bin}:/usr/local/bin/terragrunt:ro" \
        -v "${REPO}:/w" -w "/w/${dir}" --entrypoint /usr/local/bin/terragrunt \
        "$TOFU_IMAGE" hcl fmt --check --no-color \
        || fail "terragrunt hcl fmt ${dir}"
}

run_tflint() {
    local dir="$1" tok=()
    [[ -n "${GITHUB_TOKEN:-}" ]] && tok=(-e GITHUB_TOKEN)
    say "tflint ${dir}"
    # The plugins are cached; --init only downloads what the cache lacks.
    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
        -e TFLINT_PLUGIN_DIR=/cache/tflint-plugins ${tok[@]+"${tok[@]}"} \
        -v "${REPO}:/w" -v "${CACHE}:/cache" -w "/w/${dir}" \
        "$TFLINT_IMAGE" --init --config=/w/opentofu/.tflint.hcl \
        || { fail "tflint --init ${dir}"; return; }
    docker run --rm --network none -u "$(id -u):$(id -g)" -e HOME=/tmp \
        -e TFLINT_PLUGIN_DIR=/cache/tflint-plugins \
        -v "${REPO}:/w" -v "${CACHE}:/cache" -w "/w/${dir}" \
        "$TFLINT_IMAGE" --recursive --config=/w/opentofu/.tflint.hcl --no-color \
        || fail "tflint ${dir}"
}

run_checkov() {
    local dir="$1"
    say "checkov ${dir}"
    docker run --rm --network none -u "$(id -u):$(id -g)" -e HOME=/tmp \
        -v "${REPO}:/w" -w /w --entrypoint checkov \
        "$CHECKOV_IMAGE" --config-file /w/opentofu/.checkov.yaml -d "/w/${dir}" \
        || fail "checkov ${dir}"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --only)
            [[ $# -ge 2 ]] || { usage >&2; exit 2; }
            case " $ALL_STEPS " in
                *" $2 "*) ONLY="${ONLY} $2" ;;
                *) printf 'check-opentofu: --only takes one of: %s (not %s)\n' "$ALL_STEPS" "$2" >&2; exit 2 ;;
            esac
            shift 2 ;;
        --only=*)
            set -- --only "${1#*=}" "${@:2}" ;;
        --root)
            [[ $# -ge 2 ]] || { usage >&2; exit 2; }
            ROOTS="${ROOTS} ${2%/}"
            shift 2 ;;
        --root=*)
            set -- --root "${1#*=}" "${@:2}" ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'check-opentofu: unknown argument %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

if ! command -v docker >/dev/null 2>&1; then
    printf 'check-opentofu: docker is required: every tool runs from a pinned image.\n' >&2
    exit 2
fi
# A daemon that does not answer would fail every step below as if each check
# had failed.
if ! docker info >/dev/null 2>&1; then
    printf 'check-opentofu: the Docker daemon does not answer (docker info failed). Start it, or point DOCKER_HOST at one, and run this again. Nothing was checked.\n' >&2
    exit 2
fi

for d in $ROOTS; do
    case "$d" in
        /*|*..*) printf 'check-opentofu: --root %s must be a path inside the repository, relative to its root.\n' "$d" >&2; exit 2 ;;
    esac
    if [[ ! -d "${REPO}/${d}" ]]; then
        printf 'check-opentofu: --root %s is not a directory.\n' "$d" >&2
        exit 2
    fi
done

CACHE="${TN_TOFU_CACHE_DIR:-${XDG_CACHE_HOME:-${HOME}/.cache}/tn-check-opentofu}"
mkdir -p "${CACHE}/opentofu-plugins" "${CACHE}/tflint-plugins" || {
    printf 'check-opentofu: cannot create the cache directory %s.\n' "$CACHE" >&2
    exit 2
}

tofu_roots="$ROOTS"
if [[ -z "$tofu_roots" ]]; then
    for d in $DEFAULT_ROOTS; do
        [[ -d "${REPO}/${d}" ]] && tofu_roots="${tofu_roots} ${d}"
    done
fi

for d in $tofu_roots; do
    check_root "$d"
done

# The Terragrunt layer has no providers or tests to run: its .hcl files are
# only format-checked. A --root outside it leaves this step out.
tg_dirs=""
if [[ -z "$ROOTS" ]]; then
    [[ -d "${REPO}/opentofu/terragrunt" ]] && tg_dirs="opentofu/terragrunt"
else
    for d in $ROOTS; do
        case "$d" in opentofu/terragrunt|opentofu/terragrunt/*) tg_dirs="${tg_dirs} ${d}" ;; esac
    done
fi
for d in $tg_dirs; do
    want terragrunt && run_terragrunt_fmt "$d"
done

# The linters read every root at once unless the run names its roots.
lint_dirs="${ROOTS:-opentofu}"
for d in $lint_dirs; do
    want tflint && run_tflint "$d"
    want checkov && run_checkov "$d"
done

if [[ -n "$FAILED" ]]; then
    printf '\ncheck-opentofu: failed:\n%s\n' "$FAILED" >&2
    exit 1
fi
say "all checks passed"
exit 0
