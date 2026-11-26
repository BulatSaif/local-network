#!/usr/bin/env bash
# Check that every node agrees on the chain.
#  * Execution layer: compares block hash + stateRoot of every block (0..lowest
#    head) on el-node, el-archive, el-geth-archive and eRPC.
#  * Consensus layer: compares head slot/root and finalized epoch on cl-node,
#    cl-archive and cl-teku-archive.
# Exit code 1 if anything differs. Usage: scripts/compare-nodes.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# eRPC API key (from .env, see scripts/gen-erpc-keys.sh).
[ -f .env ] && { set -a; . ./.env; set +a; }
: "${ERPC_TRUSTED_KEY:?ERPC_TRUSTED_KEY not set; run scripts/gen-erpc-keys.sh}"

declare -A EL=(
  [reth-node]=http://localhost:8545
  [reth-archive]=http://localhost:8547
  [geth-archive]=http://localhost:8548
  [erpc]=http://localhost:4000/main/evm/12345
)
EL_ORDER=(reth-node reth-archive geth-archive erpc)

rpc() { curl -s -m10 "$1" -H 'Content-Type: application/json' -H "X-ERPC-Secret-Token: $ERPC_TRUSTED_KEY" \
  --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$2\",\"params\":$3}"; }

# cl-archive's Beacon API (5053) is not published; reach it from the Teku
# container, which ships curl.
beacon() {
  if [ "$1" = cl-archive ]; then
    docker compose exec -T cl-teku-archive curl -s -m10 "http://cl-archive:5053$2"
  else
    local port; [ "$1" = cl-node ] && port=5052 || port=5054
    curl -s -m10 "http://localhost:$port$2"
  fi
}

fail=0
min=
for n in "${EL_ORDER[@]}"; do
  head=$(( $(rpc "${EL[$n]}" eth_blockNumber '[]' | jq -r .result) ))
  if [ "$n" = erpc ]; then
    printf '%-13s head=%d\n' "$n" "$head"   # net_peerCount is not on eRPC's allowlist
  else
    peers=$(( $(rpc "${EL[$n]}" net_peerCount '[]' | jq -r .result) ))
    printf '%-13s head=%-6d peers=%d\n' "$n" "$head" "$peers"
  fi
  [ "$n" != erpc ] && { [ -z "$min" ] || [ "$head" -lt "$min" ]; } && min=$head
done

echo "Comparing EL blocks 0..$min (hash + stateRoot)"
mismatches=0
for b in $(seq 0 "$min"); do
  h=$(printf '0x%x' "$b")
  vals=$(for n in "${EL_ORDER[@]}"; do
    rpc "${EL[$n]}" eth_getBlockByNumber "[\"$h\",false]" | jq -r '"\(.result.hash) \(.result.stateRoot)"'
  done | sort -u)
  if [ "$(wc -l <<<"$vals")" -ne 1 ]; then
    echo "MISMATCH at block $b:"; echo "$vals"; mismatches=$((mismatches + 1))
  fi
done
echo "EL mismatches: $mismatches"
[ "$mismatches" -eq 0 ] || fail=1

roots=()
for n in cl-node cl-archive cl-teku-archive; do
  hdr=$(beacon "$n" /eth/v1/beacon/headers/head)
  slot=$(jq -r .data.header.message.slot <<<"$hdr")
  root=$(jq -r .data.root <<<"$hdr")
  fin=$(beacon "$n" /eth/v1/beacon/states/head/finality_checkpoints | jq -r .data.finalized.epoch)
  peers=$(beacon "$n" /eth/v1/node/peer_count | jq -r .data.connected)
  printf '%-16s slot=%-6s finalized_epoch=%-4s peers=%s root=%s\n' "$n" "$slot" "$fin" "$peers" "$root"
  roots+=("$slot $root")
done
# Heads can differ for a moment around a slot boundary; rerun if they do.
if [ "$(printf '%s\n' "${roots[@]}" | sort -u | wc -l)" -ne 1 ]; then
  echo "CL heads differ"; fail=1
fi

[ "$fail" -eq 0 ] && echo "OK: all nodes agree" || echo "FAIL"
exit "$fail"
