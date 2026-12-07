#!/usr/bin/env bash
# =============================================================================
# tools/tests/trusted_merge_test.sh -- the library half of the default trusted
# nodes of a closed install (this repository's #105 and #106). So:
#
#   the merge      tn_trusted_nodes_merge writes the operator's entries, then
#                  the published trusted nodes, then the bootstrap servers, each
#                  key once and this node's own key never; a default entry is
#                  trimmed to the workers this node runs or left out when it
#                  lacks one; sources that give one key two network keys, one
#                  network key two keys, or another key one of this node's
#                  network keys are refused, naming both files; with nothing
#                  added or left out the map is a byte copy of the operator's;
#   the authority  tn_genesis_authority finds a key under authorities of a
#                  genesis committee.yaml, read past a byte order mark;
#   the count      tn_privileged_peers_check counts the genesis validators
#                  besides this node and the trusted nodes, each key once, and
#                  is rc 0, 1 or 2 against TN_PRIVILEGED_PEERS_SIZED and
#                  TN_PRIVILEGED_PEERS_MAX, with the texts.
#
# The maps are the files telcoin-network publishes for mainnet, in
# tools/tests/trusted.d/mainnet/ (its README says where they come from), and
# variants of them made here with sed and awk. node-info.yaml is written here
# for each node: an observer (a key in no file), a genesis validator (the keys
# of one entry of committee_peers.yaml), a node with two workers.
#
#   bash tools/tests/trusted_merge_test.sh
#   docker run --rm -v "$PWD:/w:ro" -w /w bash:3.2 bash tools/tests/trusted_merge_test.sh
#
# Maintainer tooling: not tracked by update-scripts.sh, no .sha256 sidecar.
# bash 3.2 safe.
# =============================================================================
# shellcheck source=tools/tests/lib.sh
. "$(cd "$(dirname "$0")" && pwd)/lib.sh"
T="$TN_TEST_TMP"
FX="$TN_TEST_DIR/trusted.d/mainnet"
umask 022
mkdir -p "$T/pfx" "$T/in" "$T/out"
TN_ROOT_PREFIX="$T/pfx"
eval "$(tn_test_source_common)"
CP="$FX/committee_peers.yaml"
BS="$FX/bootstrap_servers.yaml"
TR="$FX/trusted_nodes.yaml"
CM="$FX/committee.yaml"

# keys FILE -- the top-level keys of the map FILE, in file order
keys() { sed -n 's/^\([1-9A-HJ-NP-Za-km-z][1-9A-HJ-NP-Za-km-z]*\):$/\1/p' "$1"; }
# nth FILE N -- the Nth top-level key of FILE
nth() { keys "$1" | sed -n "${2}p"; }
# pick FILE PATH -- the value at PATH (KEY.primary.network_key, say) in FILE
pick() { _tn_ni_pick "$(_tn_node_info_flat "$1")" "$2"; }
# ni DIR KEY PRIMARY_NK WORKER_NK... -- DIR/node-info.yaml of a node with BLS key
# KEY, its workers a list as keytool writes them, and DIR/genesis/committee.yaml
ni() {
    local d="$1" k="$2" p="$3" w i=0
    shift 3
    mkdir -p "$d/genesis"
    cp "$CM" "$d/genesis/committee.yaml"
    {
        printf 'name: node\nbls_public_key: %s\np2p_info:\n  primary:\n' "$k"
        printf '    network_address: /ip4/192.0.2.1/udp/49590/quic-v1\n    network_key: %s\n  workers:\n' "$p"
        for w in "$@"; do
            printf '    - network_address: /ip4/192.0.2.1/udp/%s/quic-v1\n      network_key: %s\n' "$((49594 + i))" "$w"
            i=$((i + 1))
        done
    } > "$d/node-info.yaml"
}

V1="$(nth "$CP" 1)"
V2="$(nth "$CP" 2)"
S1="$(nth "$BS" 1)"
H1="$(nth "$TR" 1)"
# a key in no published file, of a published key's length
OBS="obsrv${V1:5}"
check "fixtures: 10 validators, 10 servers, 7 trusted nodes, 10 authorities" "10 10 7 10" \
    "$(keys "$CP" | wc -l | tr -d ' ') $(keys "$BS" | wc -l | tr -d ' ') $(keys "$TR" | wc -l | tr -d ' ') $(sed -n 's/^  \([^ ].*\):$/\1/p' "$CM" | wc -l | tr -d ' ')"
check "fixtures: committee.yaml lists the keys of committee_peers.yaml" \
    "$(keys "$CP")" "$(sed -n 's/^  \([^ ].*\):$/\1/p' "$CM")"

# ---- the flattener reads past a byte order mark ---------------------------------
ni "$T/dd-obs" "$OBS" 4XTTMobsP 4XTTMobsW0
{ printf '\357\273\277'; cat "$T/dd-obs/node-info.yaml"; } > "$T/in/ni-bom.yaml"
{ printf '\357\273\277'; awk '{ printf "%s\r\n", $0 }' "$T/dd-obs/node-info.yaml"; } > "$T/in/ni-bomcrlf.yaml"
check "flat: a byte order mark is not part of the first key" "node" "$(tn_node_info_field "$T/in/ni-bom.yaml" name)"
check "flat: a byte order mark and CRLF line ends" "node $OBS" \
    "$(tn_node_info_field "$T/in/ni-bomcrlf.yaml" name) $(tn_node_info_field "$T/in/ni-bomcrlf.yaml" bls_public_key)"
check "flat: the same paths with and without the mark" "$(_tn_node_info_flat "$T/dd-obs/node-info.yaml")" \
    "$(_tn_node_info_flat "$T/in/ni-bomcrlf.yaml")"
printf 'name: x\n\357\273\277bls_public_key: y\n' > "$T/in/ni-bom-line2.yaml"
# Byte for byte, whatever the platform's awk and locale: the key of the second line
# still starts with the three bytes of the mark, and no key is bls_public_key alone.
FLAT2="$(_tn_node_info_flat "$T/in/ni-bom-line2.yaml")"
TAB="$(printf '\t')"
check "flat: a mark on another line is left in its key" "1 0" \
    "$(printf '%s\n' "$FLAT2" | LC_ALL=C grep -c "^$(printf '\357\273\277')bls_public_key${TAB}y\$") $(printf '%s\n' "$FLAT2" | LC_ALL=C grep -c "^bls_public_key${TAB}")"

# ---- tn_genesis_authority -------------------------------------------------------
auth() { local rc=0; tn_genesis_authority "$@" > "$T/auth.out" 2>&1 || rc=$?; printf '%s|%s' "$rc" "$(cat "$T/auth.out")"; }
check "authority: a genesis validator: rc 0, nothing printed" "0|" "$(auth "$CM" "$V1")"
check "authority: the last validator listed" "0|" "$(auth "$CM" "$(nth "$CP" 10)")"
check "authority: a bootstrap server is not one: rc 1" "1|" "$(auth "$CM" "$S1")"
check "authority: a trusted node is not one: rc 1" "1|" "$(auth "$CM" "$H1")"
check "authority: an empty key is not one: rc 1" "1|" "$(auth "$CM" "")"
check "authority: a field under a validator is not one: rc 1" "1|" "$(auth "$CM" protocol_key)"
check "authority: a key one level too deep is not one" "1|" \
    "$(printf 'authorities:\n  %s:\n    %s: 1\n' "$V2" "$V1" > "$T/in/deep.yaml"; auth "$T/in/deep.yaml" "$V1")"
printf 'epoch: 0\nnum_workers: 1\n' > "$T/in/noauth.yaml"
check "authority: no authorities entry: rc 4" "4|" "$(auth "$T/in/noauth.yaml" "$V1")"
printf 'authorities: {}\nepoch: 0\n' > "$T/in/emptyauth.yaml"
check "authority: authorities empty: rc 4" "4|" "$(auth "$T/in/emptyauth.yaml" "$V1")"
check "authority: a file that is not there: rc 3" "3|" "$(auth "$T/in/missing.yaml" "$V1")"
check "authority: a directory: rc 3" "3|" "$(auth "$T/in" "$V1")"
check "authority: no file named: rc 3" "3|" "$(auth "" "$V1")"
sed 's/^    protocol_key/\tprotocol_key/' "$CM" > "$T/in/tab.yaml"
check "authority: a tab in the indentation: rc 3" "3|" "$(auth "$T/in/tab.yaml" "$V1")"
{ printf '\357\273\277'; sed -n '/^authorities:/,$p' "$CM"; } > "$T/in/cm-bom.yaml"
check "authority: a byte order mark before authorities: rc 0" "0|" "$(auth "$T/in/cm-bom.yaml" "$V1")"
{ printf '\357\273\277'; sed -n '/^authorities:/,$p' "$CM" | awk '{ printf "%s\r\n", $0 }'; } > "$T/in/cm-bomcrlf.yaml"
check "authority: a byte order mark and CRLF line ends: rc 0, and rc 1 for a server" "0|1|" \
    "$(auth "$T/in/cm-bomcrlf.yaml" "$V1")$(auth "$T/in/cm-bomcrlf.yaml" "$S1")"
sed "s/^  ${V1}:\$/  \"${V1}\":/" "$CM" > "$T/in/cm-quoted.yaml"
check "authority: a quoted key" "0|" "$(auth "$T/in/cm-quoted.yaml" "$V1")"

# ---- tn_trusted_nodes_merge ------------------------------------------------------
# the operator's map: two hubs, as the shapes table of the admission tests writes
# them (keys K1 and K2, network keys of their own)
# shellcheck source=tools/tests/trusted_shapes.sh
. "$TN_TEST_DIR/trusted_shapes.sh"
K1=pDmpE29YEhr93MPVPCGkWx3BsCcow4oExmxv5viJz2GTjsaXwc3YwKxE1CFdVuTVSudsFDutFSVmtgF98Abs56JZPfGQs6GzbqXDFkGA1eZx2edkwfP2Q6eRLo8coLhvTNj
K2=rZdhyVGJAtz7kyFtFARWVVcw5DB3o9E4GvPN6zuKfUhUBGFRvEK2PgEV44CJt9wu9GMyssFQBFXRknrenuhJixo9KCADrZzHdtcvAwAYDmcLc7Ugh9epGc5LRZC5TK2hnYA
for name in well crlf bom; do
    shape_map "$name" "$K1" "$K2" > "$T/in/ops-${name}.yaml"
done
OPS="$T/in/ops-well.yaml"
DEST="$T/out/map.yaml"
PROG="$T/progress"
# progress KIND MESSAGE -- the progress-fn: one "KIND|MESSAGE" line in PROG
progress() { printf '%s|%s\n' "$1" "$2" >> "$PROG"; }
# merge DATA_DIR LOCAL TRUSTED SERVERS PEERS -- the merge into DEST; sets RC, OUT
# (stdout), ERR (stderr) and MSG (the progress lines)
merge() {
    : > "$PROG"
    : > "$DEST"
    RC=0
    OUT="$(tn_trusted_nodes_merge "$DEST" "$@" progress 2> "$T/merge.err")" || RC=$?
    ERR="$(cat "$T/merge.err")"
    MSG="$(cat "$PROG")"
}
# expect FILE... -- the entries of each published FILE as the merge writes them:
# no comment, no "---", no rpc: ~, a list of workers as worker ids
expect() {
    awk '/^#/ || /^---$/ { next } /^ *rpc: ~$/ { next }
        /^    - network_address:/ { print "    0:"; sub(/^    - /, "      ") } { print }' "$@"
}
# entry FILE KEY -- the lines of the entry KEY of FILE, as published
entry() { awk -v k="${2}:" '$0 == k { on = 1; print; next } on && /^[^ ]/ { exit } on { print }' "$1"; }
# short KEY -- KEY as the messages shorten it
short() { printf '%s…' "${1:0:16}"; }
# has TEXT PART -- yes when TEXT contains PART (a function, so no case pattern
# sits inside a command substitution, which bash 3.2 misreads)
has() { case "$1" in *"$2"*) echo yes ;; *) echo no ;; esac; }

echo "== the operator's map alone"
merge "$T/dd-obs" "$OPS" none none none
check "alone: rc 0, counts 2 0 0, nothing said" "0|2 0 0||" "$RC|$OUT|$MSG|$ERR"
check "alone: a byte copy of the operator's map" yes "$(cmp -s "$OPS" "$DEST" && echo yes)"
# the crlf shape holds one hub, the bom shape two
for name in crlf:1 bom:2; do
    merge "$T/dd-obs" "$T/in/ops-${name%:*}.yaml" none none none
    check "alone, ${name%:*}: rc 0, counts ${name#*:} 0 0, a byte copy" "0|${name#*:} 0 0|yes" \
        "$RC|$OUT|$(cmp -s "$T/in/ops-${name%:*}.yaml" "$DEST" && echo yes)"
done
merge "$T/dd-obs" "$OPS" none none "$CP"
check "alone, with the committee peers map to compare: still a byte copy, counts 2 0 0" "0|2 0 0|yes" \
    "$RC|$OUT|$(cmp -s "$OPS" "$DEST" && echo yes)"
merge "$T/dd-obs" none none none none
check "every source none: rc 0, an empty map, counts 0 0 0" "0|0 0 0|0" "$RC|$OUT|$(wc -c < "$DEST" | tr -d ' ')"
merge "$T/dd-obs" none none none "$CP"
check "only the committee peers map: an empty map, counts 0 0 0" "0|0 0 0|0" "$RC|$OUT|$(wc -c < "$DEST" | tr -d ' ')"

echo "== the defaults"
merge "$T/dd-obs" none "$TR" "$BS" none
check "defaults only: rc 0, counts 0 7 10, nothing said" "0|0 7 10|" "$RC|$OUT|$MSG"
check "defaults only: 17 entries, the trusted nodes then the servers, in file order" \
    "$(keys "$TR"; keys "$BS")" "$(keys "$DEST")"
check "defaults only: each entry as published, without rpc: ~, the servers' workers by id" \
    "$(expect "$TR" "$BS")" "$(cat "$DEST")"
check "defaults only: the map passes the shape and address check for one worker" "0|" \
    "$(rc=0; o="$(tn_trusted_nodes_shape_ok "$DEST" 1)" || rc=$?; printf '%s|%s' "$rc" "$o")"
merge "$T/dd-obs" "$OPS" "$TR" "$BS" "$CP"
check "operator and defaults: rc 0, counts 2 7 10" "0|2 7 10" "$RC|$OUT"
check "operator and defaults: 19 entries, the operator's first" "$(keys "$OPS"; keys "$TR"; keys "$BS")" "$(keys "$DEST")"
check "operator and defaults: the operator's entries as written, then the published" \
    "$(cat "$OPS"; expect "$TR" "$BS")" "$(cat "$DEST")"
keys "$CP" > "$T/cp.keys"
check "operator and defaults: no committee peer is written" "" "$(keys "$DEST" | grep -xF -f "$T/cp.keys")"
merge "$T/dd-obs" "$T/in/ops-crlf.yaml" "$TR" none none
check "operator CRLF and defaults: the operator's entry without the carriage returns" \
    "0|1 7 0|$(tr -d '\r' < "$T/in/ops-crlf.yaml"; expect "$TR")" "$RC|$OUT|$(cat "$DEST")"
merge "$T/dd-obs" "$T/in/ops-bom.yaml" none "$BS" none
check "operator BOM and defaults: the operator's entries without the mark" \
    "0|2 0 10|$(tail -c +4 "$T/in/ops-bom.yaml"; expect "$BS")" "$RC|$OUT|$(cat "$DEST")"
grep -v 'rpc: ~' "$TR" > "$T/in/tr-norpc.yaml"
grep -v 'rpc: ~' "$BS" > "$T/in/bs-norpc.yaml"
merge "$T/dd-obs" none "$T/in/tr-norpc.yaml" "$T/in/bs-norpc.yaml" none
check "without rpc: the same text as with rpc: ~" "0|$(expect "$TR" "$BS")" "$RC|$(cat "$DEST")"
# an rpc that is not null is kept: a block (http and ws) and a flow map
awk -v k="${H1}:" '$0 == k { on = 1 } on && /^[^ ]/ && $0 != k { on = 0 }
    on && /^      rpc: ~$/ { print "      rpc:"; print "        http: https://rpc.example.org:8545/"; print "        ws: ~"; next }
    on && /^    rpc: ~$/ { print "    rpc: {http: \"https://p.example.org/\"}"; next } { print }' "$TR" > "$T/in/tr-rpc.yaml"
merge "$T/dd-obs" none "$T/in/tr-rpc.yaml" none none
check "an rpc that is not null: written, a null ws left out" \
    "0|$(entry "$TR" "$H1" | awk '/^    rpc: ~$/ { print "    rpc: {http: \"https://p.example.org/\"}"; next }
        /^      rpc: ~$/ { print "      rpc:"; print "        http: https://rpc.example.org:8545/"; next } { print }')" \
    "$RC|$(entry "$DEST" "$H1")"
# a plain rpc whose quotes keep " #" in the value: the rewritten entry quotes it too
awk -v k="${H1}:" '$0 == k { on = 1 } on && /^[^ ]/ && $0 != k { on = 0 }
    on && /^    rpc: ~$/ { print "    rpc: \"http://y # z\""; next } { print }' "$TR" > "$T/in/tr-rpc-hash.yaml"
merge "$T/dd-obs" none "$T/in/tr-rpc-hash.yaml" none none
check "a plain rpc with \" #\" inside its quotes: written quoted, read back whole" \
    "0|http://y # z" "$RC|$(pick "$DEST" "${H1}.primary.rpc")"

echo "== this node's own key"
H1P="$(pick "$TR" "${H1}.primary.network_key")"
H1W="$(pick "$TR" "${H1}.workers.0.network_key")"
ni "$T/dd-h1" "$H1" "$H1P" "$H1W"
merge "$T/dd-h1" none "$TR" "$BS" none
check "own key in trusted_nodes.yaml: left out, counts 0 6 10, the info line" \
    "0|0 6 10|log|Trusted nodes: $(short "$H1") left out of ${TR}: it is this node's own key." "$RC|$OUT|$MSG"
check "own key in trusted_nodes.yaml: the other 16 entries" "$(keys "$TR" | sed 1d; keys "$BS")" "$(keys "$DEST")"
S1P="$(pick "$BS" "${S1}.primary.network_key")"
S1W="$(pick "$BS" "${S1}.workers.0.network_key")"
ni "$T/dd-s1" "$S1" "$S1P" "$S1W"
merge "$T/dd-s1" none "$TR" "$BS" none
check "own key in bootstrap_servers.yaml: left out, counts 0 7 9, the info line" \
    "0|0 7 9|log|Trusted nodes: $(short "$S1") left out of ${BS}: it is this node's own key." "$RC|$OUT|$MSG"
{ cat "$OPS"; entry "$TR" "$H1"; } > "$T/in/ops-own.yaml"
merge "$T/dd-h1" "$T/in/ops-own.yaml" none none none
check "own key in the operator's map: left out, no longer a byte copy, the info line" \
    "0|2 0 0|$(cat "$OPS")|log|Trusted nodes: $(short "$H1") left out of ${T}/in/ops-own.yaml: it is this node's own key." \
    "$RC|$OUT|$(cat "$DEST")|$MSG"
V1P="$(pick "$CP" "${V1}.primary.network_key")"
V1W="$(pick "$CP" "${V1}.workers.0.network_key")"
ni "$T/dd-v1" "$V1" "$V1P" "$V1W"
merge "$T/dd-v1" none "$TR" "$BS" "$CP"
check "a genesis validator with the committee peers map: 17 entries, nothing said of its own entry there" \
    "0|0 7 10|" "$RC|$OUT|$MSG"

echo "== duplicates"
entry "$BS" "$S1" | sed 's|/ip4/136.92.7.10/|/ip4/203.0.113.50/|' > "$T/in/ops-s1.yaml"
merge "$T/dd-obs" "$T/in/ops-s1.yaml" "$TR" "$BS" none
check "an operator entry for a server, same keys: rc 0, counts 1 7 9" "0|1 7 9" "$RC|$OUT"
check "an operator entry for a server, same keys: the operator's addresses, once, first" \
    "$S1 1 2 0" \
    "$(keys "$DEST" | head -n 1) $(keys "$DEST" | grep -cxF "$S1") $(grep -c '/ip4/203.0.113.50/' "$DEST") $(grep -c '/ip4/136.92.7.10/' "$DEST")"
sed "s|^    network_key: ${S1P}\$|    network_key: 4XTTMoperatorsown|" "$T/in/ops-s1.yaml" > "$T/in/ops-s1-nk.yaml"
merge "$T/dd-obs" "$T/in/ops-s1-nk.yaml" "$TR" "$BS" none
check "an operator entry for a server with another primary network_key: refused, naming the key, both files and the swarm" \
    "1|Trusted nodes: $(short "$S1") has network key 4XTTMoperatorsow… for its primary in ${T}/in/ops-s1-nk.yaml and $(short "$S1P") in ${BS}; the node refuses to start with both. Correct or remove the entry in ${T}/in/ops-s1-nk.yaml.|" \
    "$RC|$OUT|$MSG"
{ cat "$TR"; entry "$BS" "$S1"; } > "$T/in/tr-s1.yaml"
merge "$T/dd-obs" none "$T/in/tr-s1.yaml" "$BS" none
check "a server also in trusted_nodes.yaml, same keys: kept once, counts 0 8 9" "0|0 8 9|1" \
    "$RC|$OUT|$(keys "$DEST" | grep -cxF "$S1")"
{ cat "$TR"; entry "$BS" "$S1" | sed "s|^      network_key: ${S1W}\$|      network_key: 4XTTMtrustedsown|"; } > "$T/in/tr-s1-nk.yaml"
merge "$T/dd-obs" none "$T/in/tr-s1-nk.yaml" "$BS" none
# two published files that contradict each other: neither can be corrected by the
# operator, so the refusal says so and names the way through
PUB_END="Both files are published with the network's chain configs, so neither can be corrected here; set the trusted nodes to none to install without the published nodes, and report it."
check "a server also in trusted_nodes.yaml with another worker network_key: refused, naming worker 0, both files published" \
    "1|Trusted nodes: $(short "$S1") has network key 4XTTMtrustedsown… for its worker 0 in ${T}/in/tr-s1-nk.yaml and $(short "$S1W") in ${BS}; the node refuses to start with both. ${PUB_END}" \
    "$RC|$OUT"
check "a refusal writes nothing to DEST" 0 "$(wc -c < "$DEST" | tr -d ' ')"
entry "$CP" "$V2" > "$T/in/ops-v2.yaml"
merge "$T/dd-obs" "$T/in/ops-v2.yaml" "$TR" "$BS" "$CP"
check "an operator entry for a genesis validator, same keys: rc 0, counts 1 7 10" "0|1 7 10" "$RC|$OUT"
V2P="$(pick "$CP" "${V2}.primary.network_key")"
sed "s|^    network_key: ${V2P}\$|    network_key: 4XTTMstalevalidat|" "$T/in/ops-v2.yaml" > "$T/in/ops-v2-nk.yaml"
merge "$T/dd-obs" "$T/in/ops-v2-nk.yaml" "$TR" "$BS" "$CP"
check "an operator entry for a genesis validator with another network_key: refused against the committee peers map" \
    "1|Trusted nodes: $(short "$V2") has network key 4XTTMstalevalida… for its primary in ${T}/in/ops-v2-nk.yaml and $(short "$V2P") in ${CP}; the node refuses to start with both. Correct or remove the entry in ${T}/in/ops-v2-nk.yaml." \
    "$RC|$OUT"
merge "$T/dd-obs" "$T/in/ops-v2-nk.yaml" "$TR" "$BS" none
check "the same entry with no committee peers map to compare: written" "0|1 7 10" "$RC|$OUT"
{ cat "$TR"; cat "$T/in/ops-v2-nk.yaml"; } > "$T/in/tr-v2-nk.yaml"
merge "$T/dd-obs" none "$T/in/tr-v2-nk.yaml" "$BS" "$CP"
check "trusted_nodes.yaml naming a genesis validator with another network_key: refused against the committee peers map, both files published" \
    "1|Trusted nodes: $(short "$V2") has network key 4XTTMstalevalida… for its primary in ${T}/in/tr-v2-nk.yaml and $(short "$V2P") in ${CP}; the node refuses to start with both. ${PUB_END}" \
    "$RC|$OUT"

echo "== network keys"
shape_map well "$K1" "$K2" | sed "3,4s|^    network_key: .*|    network_key: ${S1P}|" > "$T/in/ops-steal.yaml"
merge "$T/dd-obs" "$T/in/ops-steal.yaml" none "$BS" none
check "one network key under two keys: refused, naming both keys and files" \
    "1|Trusted nodes: network key $(short "$S1P") is the primary network key of $(short "$K1") in ${T}/in/ops-steal.yaml and the primary network key of $(short "$S1") in ${BS}; the node refuses to start with both. Correct or remove the entry in ${T}/in/ops-steal.yaml." \
    "$RC|$OUT"
{ cat "$TR"; cat "$T/in/ops-steal.yaml"; } > "$T/in/tr-steal.yaml"
merge "$T/dd-obs" none "$T/in/tr-steal.yaml" "$BS" none
check "one network key under a key of trusted_nodes.yaml and a bootstrap server: refused, both files published" \
    "1|Trusted nodes: network key $(short "$S1P") is the primary network key of $(short "$K1") in ${T}/in/tr-steal.yaml and the primary network key of $(short "$S1") in ${BS}; the node refuses to start with both. ${PUB_END}" \
    "$RC|$OUT"
shape_map well "$K1" "$K2" | sed "8s|^      network_key: .*|      network_key: ${S1P}|" > "$T/in/ops-steal-w.yaml"
merge "$T/dd-obs" "$T/in/ops-steal-w.yaml" none "$BS" none
check "one network key in two swarms of two keys: refused too" \
    "1|Trusted nodes: network key $(short "$S1P") is the worker 0 network key of $(short "$K1") in ${T}/in/ops-steal-w.yaml and the primary network key of $(short "$S1") in ${BS}; the node refuses to start with both. Correct or remove the entry in ${T}/in/ops-steal-w.yaml." \
    "$RC|$OUT"
shape_map well "$K1" "$K2" | sed "8s|^      network_key: .*|      network_key: 4XTTMobsW0|" > "$T/in/ops-mine.yaml"
merge "$T/dd-obs" "$T/in/ops-mine.yaml" "$TR" "$BS" none
check "another key with this node's worker network key: refused" \
    "1|Trusted nodes: $(short "$K1") has network key 4XTTMobsW0… for its worker 0 in ${T}/in/ops-mine.yaml, which is one of this node's own network keys (${T}/dd-obs/node-info.yaml); the node refuses to start with it. Correct or remove the entry in ${T}/in/ops-mine.yaml." \
    "$RC|$OUT"
shape_map well "$K1" "$K2" | sed "3,4s|^    network_key: .*|    network_key: 4XTTMobsW0|" > "$T/in/ops-mine-p.yaml"
merge "$T/dd-obs" "$T/in/ops-mine-p.yaml" none none none
check "this node's worker network key as another key's primary: refused, in any swarm" "1|yes" \
    "$RC|$(has "$OUT" "for its primary in ${T}/in/ops-mine-p.yaml, which is one of this node's own network keys")"
sed "s|^    network_key: ${V1P}\$|    network_key: 4XTTMobsP|" "$CP" > "$T/in/cp-mine.yaml"
merge "$T/dd-obs" none "$TR" "$BS" "$T/in/cp-mine.yaml"
check "the committee peers map is not compared with this node's own keys, as the node does not" "0|0 7 10" "$RC|$OUT"

echo "== workers"
# H1 with a second worker; S1 with a second list item
awk -v k="${H1}:" '{ print } $0 == k { on = 1; next } on && /^[^ ]/ { on = 0 }
    on && /^      rpc: ~$/ && !done { print "    1:"; print "      network_address: /ip4/184.193.114.55/udp/49595/quic-v1"; print "      network_key: 4XTTMhubone"; done = 1 }' \
    "$TR" > "$T/in/tr-two.yaml"
awk -v k="${S1}:" '{ print } $0 == k { on = 1; next } on && /^[^ ]/ { on = 0 }
    on && /^      rpc: ~$/ && !done { print "    - network_address: /ip4/136.92.7.10/udp/49595/quic-v1"; print "      network_key: 4XTTMserverone"; done = 1 }' \
    "$BS" > "$T/in/bs-two.yaml"
merge "$T/dd-obs" none "$T/in/tr-two.yaml" "$T/in/bs-two.yaml" none
check "two-worker default entries on a one-worker node: trimmed to worker 0, counts 0 7 10" \
    "0|0 7 10|$(expect "$TR" "$BS")" "$RC|$OUT|$(cat "$DEST")"
check "two-worker default entries on a one-worker node: one info line each" \
    "log|Trusted nodes: $(short "$H1") of ${T}/in/tr-two.yaml runs 2 workers and this node runs 1, so its entry keeps worker 0 alone.
log|Trusted nodes: $(short "$S1") of ${T}/in/bs-two.yaml runs 2 workers and this node runs 1, so its entry keeps worker 0 alone." "$MSG"
ni "$T/dd-two" "$OBS" 4XTTMobsP 4XTTMobsW0 4XTTMobsW1
check "the two-worker node: tn_local_worker_count" 2 "$(tn_local_worker_count "$T/dd-two")"
merge "$T/dd-two" none "$T/in/tr-two.yaml" "$T/in/bs-two.yaml" none
check "one-worker default entries on a two-worker node: left out, the two-worker ones kept, counts 0 1 1" \
    "0|0 1 1|$H1 $S1" "$RC|$OUT|$(keys "$DEST" | tr '\n' ' ' | sed 's/ $//')"
check "one-worker default entries on a two-worker node: a warning each, naming the entry, its file and both counts" \
    "15|warn|Trusted nodes: $(short "$(nth "$TR" 2)") of ${T}/in/tr-two.yaml runs 1 worker(s) and this node runs 2; the node refuses a trusted entry without every worker id it runs, so this entry is left out." \
    "$(grep -c '^warn|' <<< "$MSG")|$(sed -n 1p <<< "$MSG")"
check "two-worker entries on a two-worker node: workers 0 and 1, the list item as worker 1" "0|yes|yes" \
    "$(rc=0; tn_trusted_nodes_shape_ok "$DEST" 2 >/dev/null || rc=$?; echo "$rc")|$(grep -qx '    1:' "$DEST" && echo yes)|$(grep -c 'network_key: 4XTTMserverone' "$DEST" | grep -qx 1 && echo yes)"
merge "$T/dd-two" none "$TR" "$BS" none
check "a two-worker node and the published one-worker entries: every one left out, an empty map" "0|0 0 0|0|17" \
    "$RC|$OUT|$(wc -c < "$DEST" | tr -d ' ')|$(grep -c '^warn|' <<< "$MSG")"
# The operator's entry is not trimmed to the workers this node runs, alone or with the
# defaults: one with a worker the node does not run (its worker count changed since
# the map was installed) is written as the operator wrote it, so the shape check
# refuses the merged map as it refuses the byte copy, and the node never gets a map
# with that worker silently dropped
{ _shape_hub "$K1" 20; _shape_worker 1; } > "$T/in/ops-w1.yaml"
# shape1 FILE -- "rc|reason" of the shape check of FILE for a one-worker node
shape1() { local rc=0 o; o="$(tn_trusted_nodes_shape_ok "$1" 1)" || rc=$?; printf '%s|%s' "$rc" "$o"; }
W1_REFUSED="1|line 9: worker 1 of ${K1:0:16}... is not one this node runs: it runs 1 worker, so each entry holds worker 0 alone (the node stops at start on any other worker id)"
merge "$T/dd-obs" "$T/in/ops-w1.yaml" none none none
check "an operator entry with workers 0 and 1 on a one-worker node, alone: a byte copy, refused by the shape check" \
    "0|1 0 0|yes|${W1_REFUSED}" "$RC|$OUT|$(cmp -s "$T/in/ops-w1.yaml" "$DEST" && echo yes)|$(shape1 "$DEST")"
merge "$T/dd-obs" "$T/in/ops-w1.yaml" "$TR" none none
check "the same entry with the defaults: counts 1 7 0, nothing said, worker 1 written as the operator wrote it" \
    "0|1 7 0||$(cat "$T/in/ops-w1.yaml"; expect "$TR")" "$RC|$OUT|$MSG|$(cat "$DEST")"
check "the same entry with the defaults: the merged map refused by the shape check as the byte copy is" \
    "$W1_REFUSED" "$(shape1 "$DEST")"

echo "== what is not merged"
merge "$T/dd-obs" none "$T/dd-obs/node-info.yaml" none none
check "a source that is not a map keyed by BLS public key: rc 1" \
    "1|Trusted nodes: ${T}/dd-obs/node-info.yaml is not a map keyed by BLS public key (name… is not one), so the trusted nodes map was not merged." "$RC|$OUT"
shape_map flow-json "$K1" "$K2" > "$T/in/flow.yaml"
merge "$T/dd-obs" "$T/in/flow.yaml" none none none
check "a flow-style map: rc 1, not merged" "1|yes" \
    "$RC|$(has "$OUT" "Trusted nodes: ${T}/in/flow.yaml is not a map keyed by BLS public key (")"
shape_map tab-indent "$K1" "$K2" > "$T/in/tab-map.yaml"
merge "$T/dd-obs" "$T/in/tab-map.yaml" none none none
check "a tab in the indentation: rc 1" \
    "1|Trusted nodes: ${T}/in/tab-map.yaml is indented with a tab, which YAML forbids, so the trusted nodes map was not merged." "$RC|$OUT"
merge "$T/dd-obs" none "$T/in/missing.yaml" "$BS" none
check "an unreadable source: rc 4, named" \
    "4|Trusted nodes: cannot read ${T}/in/missing.yaml, so the trusted nodes map was not merged." "$RC|$OUT"
merge "$T/dd-obs" none none none "$T/in"
check "a directory as a source: rc 4" "4" "$RC"
merge "$T/dd-obs" none in/trusted_nodes.yaml none none
check "a relative path: rc 4" \
    "4|Trusted nodes: 'in/trusted_nodes.yaml' is neither an absolute path nor none, so the trusted nodes map was not merged." "$RC|$OUT"
mkdir -p "$T/dd-none"
merge "$T/dd-none" none "$TR" "$BS" none
check "no node-info.yaml: rc 4, the text" \
    "4|cannot read this node's BLS key from ${T}/dd-none/node-info.yaml, so the trusted nodes map was not merged" "$RC|$OUT"
printf 'name: node\np2p_info: {}\n' > "$T/dd-none/node-info.yaml"
merge "$T/dd-none" none "$TR" "$BS" none
check "a node-info.yaml without bls_public_key: rc 4, the text" \
    "4|cannot read this node's BLS key from ${T}/dd-none/node-info.yaml, so the trusted nodes map was not merged" "$RC|$OUT"
RC=0
OUT="$(tn_trusted_nodes_merge "$T/no-such-dir/map.yaml" "$T/dd-obs" none "$TR" none none 2>&1)" || RC=$?
check "DEST cannot be written: rc 4, named" \
    "4|Trusted nodes: cannot write ${T}/no-such-dir/map.yaml, so the trusted nodes map was not merged." "$RC|$OUT"
RC=0
OUT="$(tn_trusted_nodes_merge "$DEST" "$T/dd-obs" none none 2>&1)" || RC=$?
check "too few arguments: rc 4" "4" "$RC"
RC=0
tn_trusted_nodes_merge "$DEST" "$T/dd-h1" none "$TR" none none > "$T/noprog.out" 2> "$T/noprog.err" || RC=$?
check "no progress-fn: the info line on stderr, the counts alone on stdout" \
    "0|0 6 0|Trusted nodes: $(short "$H1") left out of ${TR}: it is this node's own key." \
    "$RC|$(cat "$T/noprog.out")|$(cat "$T/noprog.err")"
# say KIND MESSAGE -- a progress-fn that prints on stdout, as setup_progress does
say() { printf '%s|%s\n' "$1" "$2"; }
RC=0
OUT="$(tn_trusted_nodes_merge "$DEST" "$T/dd-h1" none "$TR" none none say 2> "$T/say.err")" || RC=$?
check "a progress-fn that prints on stdout: its line on stderr, the counts alone captured" \
    "0|0 6 0|log|Trusted nodes: $(short "$H1") left out of ${TR}: it is this node's own key." \
    "$RC|$OUT|$(cat "$T/say.err")"

# ---- tn_privileged_peers_check ---------------------------------------------------
echo "== the privileged peers"
check "privileged: the two thresholds, readonly" "25 64 yes yes" \
    "$TN_PRIVILEGED_PEERS_SIZED $TN_PRIVILEGED_PEERS_MAX $(declare -p TN_PRIVILEGED_PEERS_SIZED | grep -q '^declare -r' && echo yes) $(declare -p TN_PRIVILEGED_PEERS_MAX | grep -q '^declare -r' && echo yes)"
# priv DATA_DIR MAP -- "<rc>|<stdout and stderr>" of the count
priv() { local rc=0 o; o="$(tn_privileged_peers_check "$@" 2>&1)" || rc=$?; printf '%s|%s' "$rc" "$o"; }
# sized P V T D / over P V T D -- the two texts
sized() {
    printf '%s privileged peers on each swarm: %s genesis validators besides this node and %s trusted nodes (%s of them validators too). The node reserves 50 connections per swarm for privileged peers, sized for 25 at two connections each; past that they also use the connections public peers share, up to 128 in all. Every entry is kept.' "$@"
}
over() {
    printf '%s privileged peers on each swarm: %s genesis validators besides this node and %s trusted nodes (%s of them validators too). At two connections each that is more than the 128 connections a swarm holds, so the node cannot keep all of them connected at once. Every entry is kept; consider removing some of your own trusted nodes.' "$@"
}
# hubs N -- a map of N hubs with keys of their own
hubs() {
    local i=1
    while [[ $i -le $1 ]]; do
        printf 'hub%03d%s:\n  primary:\n    network_key: 4XTTMhub%03d\n' "$i" "${V1:6}" "$i"
        i=$((i + 1))
    done
}
merge "$T/dd-v1" none "$TR" "$BS" none
cp "$DEST" "$T/in/merged.yaml"
check "privileged: the merged map of a genesis validator holds 17 entries" 17 "$(keys "$T/in/merged.yaml" | wc -l | tr -d ' ')"
check "privileged: 9 validators and 17 trusted: rc 1 with the first text" "1|$(sized 26 9 17 0)" \
    "$(priv "$T/dd-v1" "$T/in/merged.yaml")"
check "privileged: 9 and 7: rc 0, nothing printed" "0|" "$(priv "$T/dd-v1" "$TR")"
hubs 60 > "$T/in/hubs60.yaml"
check "privileged: 9 and 60: rc 2 with the second text" "2|$(over 69 9 60 0)" "$(priv "$T/dd-v1" "$T/in/hubs60.yaml")"
{ cat "$T/in/merged.yaml"; entry "$CP" "$V2"; } > "$T/in/merged-v2.yaml"
check "privileged: a trusted key that is a validator counts once" "1|$(sized 26 9 18 1)" \
    "$(priv "$T/dd-v1" "$T/in/merged-v2.yaml")"
{ cat "$T/in/merged.yaml"; entry "$CP" "$V1"; } > "$T/in/merged-own.yaml"
check "privileged: this node's own key in the map does not count" "1|$(sized 26 9 17 0)" \
    "$(priv "$T/dd-v1" "$T/in/merged-own.yaml")"
check "privileged: MAP none: the validators alone, rc 0" "0|" "$(priv "$T/dd-v1" none)"
: > "$T/in/empty.yaml"
check "privileged: an empty map: rc 0" "0|" "$(priv "$T/dd-v1" "$T/in/empty.yaml")"
check "privileged: a node outside the committee, 10 and 17: rc 1" "1|$(sized 27 10 17 0)" \
    "$(priv "$T/dd-obs" "$T/in/merged.yaml")"
check "privileged: a node outside the committee, MAP none: rc 0" "0|" "$(priv "$T/dd-obs" none)"
# the edges of the two thresholds: <hubs>:<rc>:<P>
for n in 16:0:25 17:1:26 55:1:64 56:2:65; do
    hubs "${n%%:*}" > "$T/in/hubs.yaml"
    p="${n##*:}"
    rc="${n#*:}"
    rc="${rc%:*}"
    want="${rc}|"
    if [[ "$rc" == 1 ]]; then want="${rc}|$(sized "$p" 9 "${n%%:*}" 0)"; fi
    if [[ "$rc" == 2 ]]; then want="${rc}|$(over "$p" 9 "${n%%:*}" 0)"; fi
    check "privileged: 9 and ${n%%:*}, ${p} in all: rc ${rc}" "$want" "$(priv "$T/dd-v1" "$T/in/hubs.yaml")"
done
{ printf '\357\273\277'; cat "$T/in/merged.yaml"; } > "$T/in/merged-bom.yaml"
check "privileged: a map with a byte order mark counts the same" "1|$(sized 26 9 17 0)" \
    "$(priv "$T/dd-v1" "$T/in/merged-bom.yaml")"
mkdir -p "$T/dd-empty"
check "privileged: no node-info.yaml: rc 4" \
    "4|cannot count the privileged peers: cannot read this node's BLS key from ${T}/dd-empty/node-info.yaml" \
    "$(priv "$T/dd-empty" none)"
ni "$T/dd-nocm" "$V1" "$V1P" "$V1W"
rm -f "$T/dd-nocm/genesis/committee.yaml"
check "privileged: no genesis committee.yaml: rc 4" \
    "4|cannot count the privileged peers: cannot read ${T}/dd-nocm/genesis/committee.yaml" "$(priv "$T/dd-nocm" none)"
cp "$T/in/noauth.yaml" "$T/dd-nocm/genesis/committee.yaml"
check "privileged: a committee file with no validator: rc 4" \
    "4|cannot count the privileged peers: ${T}/dd-nocm/genesis/committee.yaml names no validator under authorities" \
    "$(priv "$T/dd-nocm" none)"
check "privileged: a map that cannot be read: rc 4" \
    "4|cannot count the privileged peers: cannot read ${T}/in/missing.yaml" "$(priv "$T/dd-v1" "$T/in/missing.yaml")"
check "privileged: no MAP argument: rc 4" "4" "$(priv "$T/dd-v1" | cut -d'|' -f1)"

finish
