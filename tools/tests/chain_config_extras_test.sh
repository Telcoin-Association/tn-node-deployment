#!/usr/bin/env bash
# =============================================================================
# tools/tests/chain_config_extras_test.sh -- the optional files of a network's
# pinned chain-config set (TN_CHAIN_CONFIG_EXTRAS): bootstrap_servers.yaml,
# trusted_nodes.yaml and committee_peers.yaml at the network's chain-config tag,
# each part of the set while the network pins it (this repository's #105). So:
#
#   the pins     the two testnet constants ship empty and the two mainnet ones
#                are one sha256 each, of the file at mainnet's tag v1.0.0;
#                tn_trusted_nodes_pin and tn_committee_peers_pin print their
#                constant on testnet and mainnet and are rc 1 elsewhere, as
#                tn_bootstrap_servers_pin;
#                tn_chain_config_extra_pin dispatches to the three;
#   the set      _tn_chain_configs_files lists genesis.yaml, committee.yaml and
#                parameters.yaml, then each pinned extra in set order, for
#                every combination of pins;
#   the check    tn_chain_config_extra_check refuses a missing, symlinked or
#                changed file and passes a matching or unpinned one, for each
#                extra; tn_chain_config_extras_check reports every failure;
#                tn_bootstrap_servers_check gives what it gave before;
#   the fetch    tn_chain_configs_from_tag refuses a tag that carries an extra
#                with no pin, with the text, after one ls-tree over all the
#                unpinned extras; with all three pinned it reads and installs
#                six files and lists none; a pin with a tag that lacks the file
#                fails (rc 2), a changed file is refused;
#   the skip     with all six in place no git runs (tn_chain_configs_from_tag,
#                ensure_chain_configs_available); a changed or missing pinned
#                extra in the destination is fetched again; a symlinked
#                committee_peers.yaml there is refused before any git.
#
# The pins are tn_bootstrap_servers_pin, tn_trusted_nodes_pin and
# tn_committee_peers_pin, replaced after the cases of the real ones (empty on
# testnet, set on mainnet) by functions that print BS_PIN, TN_PIN and CP_PIN on
# testnet and BS_PIN_MAINNET, TN_PIN_MAINNET and CP_PIN_MAINNET on mainnet. git
# is the stand-in of bootstrap_servers_test.sh: it records argv, serves the
# files of BS_BLOBS as the tag's chain-configs/testnet, and its ls-tree prints
# every path after -- whose name BS_BLOBS holds. The root writers write as this
# account.
#
#   bash tools/tests/chain_config_extras_test.sh
#
# Maintainer tooling: not tracked by update-scripts.sh, no .sha256 sidecar.
# bash 3.2 safe.
# =============================================================================
# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
FX="$TN_TEST_DIR/genesis.d/testnet"
umask 022
mkdir -p "$T/bin" "$T/stg" "$T/rec" "$T/pfx" "$T/src/.git" "$T/in" "$T/chk"
chmod 0700 "$T/stg"
TN_ROOT_PREFIX="$T/pfx"
eval "$(tn_test_source_common)"
# shellcheck disable=SC2034  # read by tn_staging_dir
TN_RELEASE_STAGING_DIR="$T/stg"
unset GIT_DIR GIT_WORK_TREE CONFIG_DIR TN_GENESIS_DIR
REC="$T/rec"
TAG="$TESTNET_CHAIN_CONFIGS_TAG"
D="$(tn_chain_configs_dir testnet)"
EXTRAS="bootstrap_servers.yaml trusted_nodes.yaml committee_peers.yaml"
has() { case "$1" in *"$2"*) echo yes ;; *) echo no ;; esac; }

# ---- the stand-ins --------------------------------------------------------------------
# git: argv to git.argv; fetch and rev-parse succeed; cat-file blob REF:PATH prints
# BS_BLOBS/<name> for chain-configs/testnet/<name>, or fails as git does; ls-tree
# prints every path after -- whose name BS_BLOBS holds, in the order given.
cat > "$T/bin/git" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$BS_REC/git.argv"
if [ "$1" = -C ]; then shift 2; fi
case "$1" in
    cat-file)
        p="${3#*:}"
        case "$p" in chain-configs/testnet/*) ;; *) exit 128 ;; esac
        if [ -f "$BS_BLOBS/${p##*/}" ]; then cat "$BS_BLOBS/${p##*/}"; exit 0; fi
        printf "fatal: path '%s' does not exist in '%s'\n" "$p" "${3%%:*}" >&2
        exit 128
        ;;
    ls-tree)
        paths=0
        for a in "$@"; do
            if [ "$paths" = 1 ] && [ -f "$BS_BLOBS/${a##*/}" ]; then printf '%s\n' "$a"; fi
            if [ "$a" = -- ]; then paths=1; fi
        done
        ;;
esac
exit 0
EOF
chmod 0755 "$T/bin/git"
PATH="$T/bin:$PATH"
BS_REC="$REC"
BS_BLOBS="$T/blobs"
export BS_REC BS_BLOBS
tn_write_root_file() { printf '%s %s\n' "$1" "$2" >> "$REC/rootw"; cat > "$1" && chmod "$2" "$1"; }
_tn_root_layout_dir() { mkdir -p -- "$1" && chmod "$3" "$1"; }
confirm() { printf 'asked\n' >> "$REC/confirm"; return 1; }

# The three extras as the tag publishes them (a comment header, a document marker,
# then the map), and a changed copy of each.
cat > "$T/in/bootstrap_servers.yaml" <<'YAML'
# Bootstrap servers for the test network.
---
ServerBLSkey1:
  primary:
    network_address: /ip4/198.51.100.31/udp/49590/quic-v1/p2p/12D3KooWServer1P
    network_key: 4XTTMserver1p
  workers:
    - network_address: /ip4/198.51.100.31/udp/49594/quic-v1/p2p/12D3KooWServer1W
      network_key: 4XTTMserver1w
YAML
cat > "$T/in/trusted_nodes.yaml" <<'YAML'
# Trusted nodes for the test network.
---
TrustedBLSkey1:
  primary:
    network_address: /ip4/198.51.100.51/udp/49590/quic-v1/p2p/12D3KooWTrusted1P
    network_key: 4XTTMtrusted1p
    rpc: ~
  workers:
    - network_address: /ip4/198.51.100.51/udp/49594/quic-v1/p2p/12D3KooWTrusted1W
      network_key: 4XTTMtrusted1w
      rpc: ~
YAML
cat > "$T/in/committee_peers.yaml" <<'YAML'
# The genesis validators of the test network.
---
ValidatorBLSkey1:
  primary:
    network_address: /ip4/198.51.100.71/udp/49590/quic-v1/p2p/12D3KooWValidator1P
    network_key: 4XTTMvalidator1p
  workers:
    - network_address: /ip4/198.51.100.71/udp/49594/quic-v1/p2p/12D3KooWValidator1W
      network_key: 4XTTMvalidator1w
YAML
mkdir -p "$T/other"
for f in $EXTRAS; do
    sed 's/198\.51\.100\./198.51.101./' "$T/in/$f" > "$T/other/$f"
done
chmod 0644 "$T/in"/*.yaml "$T/other"/*.yaml
sha() { local s; s="$(sha256sum < "$1")"; printf '%s\n' "${s%% *}"; }
BS_SHA="$(sha "$T/in/bootstrap_servers.yaml")"
TN_SHA="$(sha "$T/in/trusted_nodes.yaml")"
CP_SHA="$(sha "$T/in/committee_peers.yaml")"

blobs() {  # blobs [EXTRA...] -- the tag holds the three fixture files and these extras
    local f
    rm -rf "$BS_BLOBS"
    mkdir -p "$BS_BLOBS"
    cp "$FX"/*.yaml "$BS_BLOBS/"
    for f in "$@"; do cp "$T/in/$f" "$BS_BLOBS/$f"; done
}
reset() { rm -rf "${T:?}/pfx" "$REC"; mkdir -p "$T/pfx" "$REC"; }
verbs() { awk '{ i = 1; if ($1 == "-C") i = 3; s = s (NR > 1 ? " " : "") $i } END { print s }' "$REC/git.argv" 2>/dev/null; }
# the paths of the one ls-tree call that follows the reads (the argument list after --)
listed() { sed -n 's/^.* ls-tree --name-only [^ ]* -- //p' "$REC/git.argv" 2>/dev/null | tr '\n' '|' | sed 's/|$//'; }
listing() { ls -A "$1" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
set_of() { _tn_chain_configs_files "$1" | tr '\n' ' ' | sed 's/ $//'; }
pf() { printf '%s|%s\n' "$1" "$2" >> "$REC/pf"; }
# ft [NETWORK] -- tn_chain_configs_from_tag on $T/src in a subshell: FT_RC, FT_OUT
# (stdout, stderr and the progress lines).
ft() {
    local rc=0
    : > "$REC/git.argv"; : > "$REC/pf"
    ( tn_chain_configs_from_tag "$T/src" "${1:-testnet}" pf; printf 'returned %s\n' "$?" ) > "$T/out" 2>&1 || rc=$?
    FT_RC="$(sed -n 's/^returned //p' "$T/out")"
    [[ -n "$FT_RC" ]] || FT_RC="exit $rc"
    FT_OUT="$(grep -v '^returned ' "$T/out"; cat "$REC/pf" 2>/dev/null)"
}
# ck CMD... -- run a check in this shell: CK_RC and CK_OUT (its progress lines).
ck() {
    : > "$REC/pf"
    CK_RC=0
    "$@" || CK_RC=$?
    CK_OUT="$(cat "$REC/pf")"
}

# ---- the pins as shipped ---------------------------------------------------------------
for v in TESTNET_TRUSTED_NODES_SHA256 TESTNET_COMMITTEE_PEERS_SHA256; do
    check "pins: ${v} ships empty" "" "${!v}"
done
for v in MAINNET_TRUSTED_NODES_SHA256 MAINNET_COMMITTEE_PEERS_SHA256; do
    val="${!v}"
    check "pins: ${v} is one sha256 (v1.0.0)" yes \
        "$([[ ${#val} == 64 && "$val" != *[!0-9a-f]* ]] && echo yes || echo no)"
done
check "pins: the optional files, in set order" "$EXTRAS" "$TN_CHAIN_CONFIG_EXTRAS"
for fn in tn_trusted_nodes_pin tn_committee_peers_pin; do
    rc=0; out="$("$fn" testnet)" || rc=$?
    check "pins: ${fn} testnet, nothing pinned (rc 0)" "0 " "$rc $out"
    case "$fn" in
        tn_trusted_nodes_pin) val="$MAINNET_TRUSTED_NODES_SHA256" ;;
        *) val="$MAINNET_COMMITTEE_PEERS_SHA256" ;;
    esac
    rc=0; out="$("$fn" mainnet)" || rc=$?
    check "pins: ${fn} mainnet prints its v1.0.0 pin (rc 0)" "0 ${val}" "$rc $out"
    for n in devnet garbage ""; do
        rc=0; out="$("$fn" "$n")" || rc=$?
        check "pins: ${fn} '${n}' is never read (rc 1)" "1 " "$rc $out"
    done
done
# The two functions as lib/common.sh defines them, in a fresh bash where each of
# the four constants holds a value that names it.
{
    printf '%s\n' TESTNET_TRUSTED_NODES_SHA256=testnet-trusted MAINNET_TRUSTED_NODES_SHA256=mainnet-trusted \
        TESTNET_COMMITTEE_PEERS_SHA256=testnet-peers MAINNET_COMMITTEE_PEERS_SHA256=mainnet-peers
    declare -f tn_trusted_nodes_pin tn_committee_peers_pin
    # shellcheck disable=SC2016  # expanded by the bash that runs the file
    printf '%s\n' 'rc=0; out="$("$1" "$2")" || rc=$?; printf "%s %s\n" "$rc" "$out"'
} > "$T/pins.sh"
pinfn() { "$BASH" "$T/pins.sh" "$@"; }
check "pins: tn_trusted_nodes_pin prints the testnet pin" "0 testnet-trusted" "$(pinfn tn_trusted_nodes_pin testnet)"
check "pins: tn_trusted_nodes_pin prints the mainnet pin" "0 mainnet-trusted" "$(pinfn tn_trusted_nodes_pin mainnet)"
check "pins: tn_trusted_nodes_pin devnet, with pins set: rc 1" "1 " "$(pinfn tn_trusted_nodes_pin devnet)"
check "pins: tn_committee_peers_pin prints the testnet pin" "0 testnet-peers" "$(pinfn tn_committee_peers_pin testnet)"
check "pins: tn_committee_peers_pin prints the mainnet pin" "0 mainnet-peers" "$(pinfn tn_committee_peers_pin mainnet)"
check "pins: tn_committee_peers_pin devnet, with pins set: rc 1" "1 " "$(pinfn tn_committee_peers_pin devnet)"
for f in $EXTRAS; do
    rc=0; out="$(tn_chain_config_extra_pin testnet "$f")" || rc=$?
    check "pins: tn_chain_config_extra_pin testnet ${f}, nothing pinned (rc 0)" "0 " "$rc $out"
    rc=0; out="$(tn_chain_config_extra_pin devnet "$f")" || rc=$?
    check "pins: tn_chain_config_extra_pin devnet ${f} (rc 1)" "1 " "$rc $out"
done
for f in genesis.yaml committee.yaml parameters.yaml other.yaml ""; do
    rc=0; out="$(tn_chain_config_extra_pin testnet "$f")" || rc=$?
    check "pins: tn_chain_config_extra_pin, '${f}' is no optional file (rc 1)" "1 " "$rc $out"
done
check "files: testnet, nothing pinned: the three" "genesis.yaml committee.yaml parameters.yaml" "$(set_of testnet)"
check "files: mainnet, pinned at v1.0.0: six" \
    "genesis.yaml committee.yaml parameters.yaml bootstrap_servers.yaml trusted_nodes.yaml committee_peers.yaml" "$(set_of mainnet)"
check "unpinned: testnet, nothing pinned: all three, in set order" "$EXTRAS" \
    "$(_tn_chain_configs_unpinned_extras testnet | tr '\n' ' ' | sed 's/ $//')"
for f in $EXTRAS; do printf 'not the file\n' > "$T/chk/$f"; done
ck tn_chain_config_extras_check "$T/chk" testnet pf
check "check: nothing pinned, nothing to check" "0|" "$CK_RC|$CK_OUT"

# ---- the fetch as shipped: no pin -----------------------------------------------------
reset; blobs
ft
check "fetch, no pins, a tag without the extras: rc 0, reads three, one ls-tree" \
    "0|fetch rev-parse cat-file cat-file cat-file ls-tree" "$FT_RC|$(verbs)"
check "fetch: one ls-tree for all unpinned extras, in set order" \
    "chain-configs/testnet/bootstrap_servers.yaml chain-configs/testnet/trusted_nodes.yaml chain-configs/testnet/committee_peers.yaml" \
    "$(listed)"
check "fetch, no pins: the three installed, nothing else" "committee.yaml genesis.yaml parameters.yaml" "$(listing "$D")"
for f in trusted_nodes.yaml committee_peers.yaml; do
    reset; blobs "$f"
    ft
    check "fetch: a tag that carries ${f} with no pin is refused (rc 1)" 1 "$FT_RC"
    check_has "fetch: a tag that carries ${f} with no pin: the text" \
        "warn|${TAG} carries chain-configs/testnet/${f}, but these scripts pin no sha256 for it; nothing was installed." "$FT_OUT"
    check "fetch: a tag that carries ${f} with no pin: nothing installed, staging empty" "|" "$(listing "$D")|$(listing "$T/stg")"
done
reset; blobs trusted_nodes.yaml committee_peers.yaml
ft
check "fetch: a tag that carries both with no pins: refused once, after one listing" "1|1|ls-tree" \
    "$FT_RC|$(printf '%s\n' "$FT_OUT" | grep -c ' carries chain-configs/')|$(verbs | awk '{ print $NF }')"

# ---- from here on the pins are BS_PIN, TN_PIN and CP_PIN ------------------------------------
pin_of() {  # pin_of NETWORK TESTNET-PIN MAINNET-PIN -- the shape of the real pin functions
    case "$1" in
        testnet) [[ -z "$2" ]] || printf '%s\n' "$2" ;;
        mainnet) [[ -z "$3" ]] || printf '%s\n' "$3" ;;
        *) return 1 ;;
    esac
    return 0
}
BS_PIN=""; TN_PIN=""; CP_PIN=""; BS_PIN_MAINNET=""; TN_PIN_MAINNET=""; CP_PIN_MAINNET=""
tn_bootstrap_servers_pin() { pin_of "${1:-}" "$BS_PIN" "$BS_PIN_MAINNET"; }
tn_trusted_nodes_pin() { pin_of "${1:-}" "$TN_PIN" "$TN_PIN_MAINNET"; }
tn_committee_peers_pin() { pin_of "${1:-}" "$CP_PIN" "$CP_PIN_MAINNET"; }
pins() {  # pins BS TN CP -- testnet's pins, each "" or the fixture's sha256 for "x"
    BS_PIN="${1:+$BS_SHA}"; TN_PIN="${2:+$TN_SHA}"; CP_PIN="${3:+$CP_SHA}"
}

# ---- the set, for each combination of pins ------------------------------------------------
for bs in "" x; do
    for tn in "" x; do
        for cp in "" x; do
            pins "$bs" "$tn" "$cp"
            name="${bs:+ bootstrap_servers}${tn:+ trusted_nodes}${cp:+ committee_peers}"
            check "files: testnet pins${name:- nothing}: the set in order" \
                "genesis.yaml committee.yaml parameters.yaml${bs:+ bootstrap_servers.yaml}${tn:+ trusted_nodes.yaml}${cp:+ committee_peers.yaml}" \
                "$(set_of testnet)"
            # (no case inside $( ): bash 3.2 misparses its patterns there)
            want=""
            [[ -n "$bs" ]] || want="${want} bootstrap_servers.yaml"
            [[ -n "$tn" ]] || want="${want} trusted_nodes.yaml"
            [[ -n "$cp" ]] || want="${want} committee_peers.yaml"
            check "unpinned: testnet pins${name:- nothing}: the rest in set order" "${want# }" \
                "$(_tn_chain_configs_unpinned_extras testnet | tr '\n' ' ' | sed 's/ $//')"
        done
    done
done
pins x x x
check "files: mainnet follows its own pins, not testnet's" "genesis.yaml committee.yaml parameters.yaml" "$(set_of mainnet)"
TN_PIN_MAINNET="$TN_SHA"
check "files: mainnet with a trusted_nodes.yaml pin only" "genesis.yaml committee.yaml parameters.yaml trusted_nodes.yaml" "$(set_of mainnet)"
check "pins: tn_chain_config_extra_pin follows the replaced functions" "${BS_SHA} ${TN_SHA} ${CP_SHA} ${TN_SHA}" \
    "$(tn_chain_config_extra_pin testnet bootstrap_servers.yaml) $(tn_chain_config_extra_pin testnet trusted_nodes.yaml) $(tn_chain_config_extra_pin testnet committee_peers.yaml) $(tn_chain_config_extra_pin mainnet trusted_nodes.yaml)"
TN_PIN_MAINNET=""
check "files: devnet never has an extra" "genesis.yaml committee.yaml parameters.yaml" "$(set_of devnet)"
check "unpinned: devnet, whose pins are never read: all three" "$EXTRAS" \
    "$(_tn_chain_configs_unpinned_extras devnet | tr '\n' ' ' | sed 's/ $//')"

# ---- the check, for each extra ------------------------------------------------------------
pins x x x
for f in $EXTRAS; do
    want="$(tn_chain_config_extra_pin testnet "$f")"
    other="$(sha "$T/other/$f")"
    rm -rf "${T:?}/chk"; mkdir -p "$T/chk"
    ck tn_chain_config_extra_check "$T/chk" testnet "$f" pf
    check "check: ${f} missing: refused, named" "1|warn|${T}/chk/${f} is missing or not a regular file." "$CK_RC|$CK_OUT"
    ln -s "$T/in/$f" "$T/chk/$f"
    ck tn_chain_config_extra_check "$T/chk" testnet "$f" pf
    check "check: ${f} a symlink to the right file: refused" "1|warn|${T}/chk/${f} is missing or not a regular file." "$CK_RC|$CK_OUT"
    rm -f "$T/chk/$f"; cp "$T/other/$f" "$T/chk/$f"
    ck tn_chain_config_extra_check "$T/chk" testnet "$f" pf
    check "check: ${f} changed: refused with both hashes" "1|warn|${T}/chk/${f}: sha256 ${other}, expected ${want} (testnet)." "$CK_RC|$CK_OUT"
    ck tn_chain_config_extra_check "$T/chk" testnet "$f" pf "chain-configs/testnet/" " at ${TAG}"
    check "check: ${f} changed, named by prefix and suffix" \
        "1|warn|chain-configs/testnet/${f} at ${TAG}: sha256 ${other}, expected ${want} (testnet)." "$CK_RC|$CK_OUT"
    cp "$T/in/$f" "$T/chk/$f"
    ck tn_chain_config_extra_check "$T/chk" testnet "$f" pf
    check "check: ${f} matching: rc 0, nothing said" "0|" "$CK_RC|$CK_OUT"
    cp "$T/other/$f" "$T/chk/$f"
    ck tn_chain_config_extra_check "$T/chk" devnet "$f" pf
    check "check: ${f} on devnet, never pinned: rc 0" "0|" "$CK_RC|$CK_OUT"
    case "$f" in
        bootstrap_servers.yaml) pins "" x x ;;
        trusted_nodes.yaml) pins x "" x ;;
        committee_peers.yaml) pins x x "" ;;
    esac
    ck tn_chain_config_extra_check "$T/chk" testnet "$f" pf
    check "check: ${f} unpinned: a changed file passes" "0|" "$CK_RC|$CK_OUT"
    pins x x x
done
# Every extra checked, each failure reported.
rm -rf "${T:?}/chk"; mkdir -p "$T/chk"
cp "$T/in/bootstrap_servers.yaml" "$T/chk/"
cp "$T/other/committee_peers.yaml" "$T/chk/"
ck tn_chain_config_extras_check "$T/chk" testnet pf
check "check: all three, two bad: rc 1, both reported" "1|warn|${T}/chk/trusted_nodes.yaml is missing or not a regular file.
warn|${T}/chk/committee_peers.yaml: sha256 $(sha "$T/other/committee_peers.yaml"), expected ${CP_SHA} (testnet)." "$CK_RC|$CK_OUT"
cp "$T/in/trusted_nodes.yaml" "$T/in/committee_peers.yaml" "$T/chk/"
ck tn_chain_config_extras_check "$T/chk" testnet pf
check "check: all three matching: rc 0" "0|" "$CK_RC|$CK_OUT"
# tn_bootstrap_servers_check: the bootstrap_servers.yaml case, its arguments unchanged.
cp "$T/other/bootstrap_servers.yaml" "$T/chk/"
ck tn_bootstrap_servers_check "$T/chk" testnet pf
check "check: tn_bootstrap_servers_check is unchanged: a changed file" \
    "1|warn|${T}/chk/bootstrap_servers.yaml: sha256 $(sha "$T/other/bootstrap_servers.yaml"), expected ${BS_SHA} (testnet)." "$CK_RC|$CK_OUT"
ck tn_bootstrap_servers_check "$T/chk" testnet pf "chain-configs/testnet/" " at ${TAG}"
check "check: tn_bootstrap_servers_check is unchanged: the prefix and suffix" \
    "1|warn|chain-configs/testnet/bootstrap_servers.yaml at ${TAG}: sha256 $(sha "$T/other/bootstrap_servers.yaml"), expected ${BS_SHA} (testnet)." "$CK_RC|$CK_OUT"
rm -f "$T/chk/bootstrap_servers.yaml"
ck tn_bootstrap_servers_check "$T/chk" testnet pf
check "check: tn_bootstrap_servers_check is unchanged: a missing file" \
    "1|warn|${T}/chk/bootstrap_servers.yaml is missing or not a regular file." "$CK_RC|$CK_OUT"
cp "$T/in/bootstrap_servers.yaml" "$T/chk/"
ck tn_bootstrap_servers_check "$T/chk" testnet pf
check "check: tn_bootstrap_servers_check is unchanged: a matching file" "0|" "$CK_RC|$CK_OUT"
ck tn_bootstrap_servers_check "$T/chk/none" mainnet pf
check "check: tn_bootstrap_servers_check is unchanged: nothing pinned" "0|" "$CK_RC|$CK_OUT"

# ---- the fetch with pins ---------------------------------------------------------------------
pins x x x
reset; blobs $EXTRAS
ft
check "fetch: all pinned: six files read and installed, no ls-tree" \
    "0|fetch rev-parse cat-file cat-file cat-file cat-file cat-file cat-file" "$FT_RC|$(verbs)"
check "fetch: all pinned: the six in the destination" \
    "bootstrap_servers.yaml committee.yaml committee_peers.yaml genesis.yaml parameters.yaml trusted_nodes.yaml" "$(listing "$D")"
for f in $EXTRAS; do
    check "fetch: all pinned: ${f} installed byte for byte, root 0644" "yes ${D}/${f} 0644" \
        "$(cmp -s "$T/in/$f" "$D/$f" && echo yes || echo no) $(grep -F "/${f} " "$REC/rootw")"
done
check_has "fetch: all pinned: installed" "log|Installed the testnet chain configs from ${TAG} into ${D}." "$FT_OUT"
ft
check "skip: all six in place runs no git" "0||yes" \
    "$FT_RC|$(verbs)|$(has "$FT_OUT" "log|The pinned testnet chain configs are already in ${D}.")"
cp "$T/other/trusted_nodes.yaml" "$D/trusted_nodes.yaml"
ft
check "skip: a changed trusted_nodes.yaml fetches again" \
    "0|fetch rev-parse cat-file cat-file cat-file cat-file cat-file cat-file|yes" \
    "$FT_RC|$(verbs)|$(cmp -s "$T/in/trusted_nodes.yaml" "$D/trusted_nodes.yaml" && echo yes || echo no)"
rm -f "$D/committee_peers.yaml"
ft
check "skip: a missing committee_peers.yaml fetches again" \
    "0|fetch rev-parse cat-file cat-file cat-file cat-file cat-file cat-file|yes" \
    "$FT_RC|$(verbs)|$(cmp -s "$T/in/committee_peers.yaml" "$D/committee_peers.yaml" && echo yes || echo no)"
chmod 0600 "$D/trusted_nodes.yaml"
ft
check "skip: the right trusted_nodes.yaml with another mode: reinstalled 0644 with no git" "0||644" \
    "$FT_RC|$(verbs)|$(stat -c '%a' "$D/trusted_nodes.yaml")"
# One extra pinned, the others not: the pinned one is read, the others listed once.
pins "" x ""
reset; blobs trusted_nodes.yaml
ft
check "fetch: trusted_nodes.yaml pinned: four read, the two others listed once" \
    "0|fetch rev-parse cat-file cat-file cat-file cat-file ls-tree|chain-configs/testnet/bootstrap_servers.yaml chain-configs/testnet/committee_peers.yaml" \
    "$FT_RC|$(verbs)|$(listed)"
check "fetch: trusted_nodes.yaml pinned: four installed" \
    "committee.yaml genesis.yaml parameters.yaml trusted_nodes.yaml" "$(listing "$D")"
pins x x ""
reset; blobs bootstrap_servers.yaml trusted_nodes.yaml committee_peers.yaml
ft
check "fetch: committee_peers.yaml unpinned among pinned ones: refused (rc 1), listed alone" \
    "1|chain-configs/testnet/committee_peers.yaml" "$FT_RC|$(listed)"
check_has "fetch: committee_peers.yaml unpinned among pinned ones: the text" \
    "warn|${TAG} carries chain-configs/testnet/committee_peers.yaml, but these scripts pin no sha256 for it; nothing was installed." "$FT_OUT"
check "fetch: committee_peers.yaml unpinned among pinned ones: nothing installed" "" "$(listing "$D")"
# A pin and a tag without the file.
for f in trusted_nodes.yaml committee_peers.yaml; do
    pins x x x
    reset
    case "$f" in
        trusted_nodes.yaml) blobs bootstrap_servers.yaml committee_peers.yaml ;;
        committee_peers.yaml) blobs bootstrap_servers.yaml trusted_nodes.yaml ;;
    esac
    ft
    check "fetch: a ${f} pin and a tag without the file: rc 2, named" "2 yes" \
        "$FT_RC $(has "$FT_OUT" "warn|${TAG} has no chain-configs/testnet/${f}.")"
    check "fetch: a ${f} pin and a tag without the file: nothing installed, staging empty" "|" "$(listing "$D")|$(listing "$T/stg")"
done
# A changed file at the tag.
pins x x x
reset; blobs $EXTRAS; cp "$T/other/committee_peers.yaml" "$BS_BLOBS/committee_peers.yaml"
ft
check "fetch: a changed committee_peers.yaml at the tag: refused (rc 1)" 1 "$FT_RC"
check_has "fetch: changed: named by tag, with both hashes" \
    "warn|chain-configs/testnet/committee_peers.yaml at ${TAG}: sha256 $(sha "$T/other/committee_peers.yaml"), expected ${CP_SHA} (testnet)." "$FT_OUT"
check_has "fetch: changed: nothing installed" "warn|The testnet chain configs at ${TAG} do not match the pins; nothing was installed." "$FT_OUT"
check "fetch: changed: the destination is untouched" "" "$(listing "$D")"
# The destination's entries are checked before any git.
reset; blobs $EXTRAS
mkdir -p "$D"; ln -s "$T/in/committee_peers.yaml" "$D/committee_peers.yaml"
ft
check "dest: a symlinked committee_peers.yaml is refused before any git (rc 2)" "2|" "$FT_RC|$(verbs)"
check_has "dest: the symlink named" \
    "warn|${D}/committee_peers.yaml is a symlink or not a regular file; nothing was installed. Remove it and run again." "$FT_OUT"
check "dest: the symlink and its target are untouched" "yes ${CP_SHA}" \
    "$([[ -L "$D/committee_peers.yaml" ]] && echo yes || echo no) $(sha "$T/in/committee_peers.yaml")"

# ---- ensure_chain_configs_available: the same set decides whether to clone ---------------
# No checkout at TN_SOURCE_DIR (under the prefix): with every pinned file in place
# nothing is asked and no git runs; with a pinned extra missing, the clone is
# offered (declined here, which ensure reports as rc 0).
en() {
    local rc=0
    : > "$REC/git.argv"; : > "$REC/confirm"
    ( ensure_chain_configs_available testnet pf; printf 'returned %s\n' "$?" ) > "$T/out" 2>&1 || rc=$?
    EN_RC="$(sed -n 's/^returned //p' "$T/out")"
    [[ -n "$EN_RC" ]] || EN_RC="exit $rc"
}
pins x x x
reset; blobs $EXTRAS
ft
en
check "skip: ensure, all six in place, no checkout: rc 0, nothing asked, no git" "0||" \
    "$EN_RC|$(cat "$REC/confirm")|$(verbs)"
rm -f "$D/trusted_nodes.yaml"
en
check "ensure: a pinned trusted_nodes.yaml missing, no checkout: the clone is offered" "0|asked|" \
    "$EN_RC|$(cat "$REC/confirm")|$(verbs)"

finish
