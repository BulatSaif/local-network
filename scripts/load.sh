#!/usr/bin/env bash
# Deploy scripts/load/Load.sol and send heavy transactions so the benchmark has
# heavy blocks to query. Uses the Foundry Docker image (no local install).
# Usage: scripts/load.sh [TX_COUNT=40] [SLOTS_PER_TX=200]
# Waits until all transactions are mined, then prints the scripts/bench.py
# command for the contract and the block with the most load transactions.
set -euo pipefail
cd "$(dirname "$0")/load"

TXS=${1:-40}
SLOTS=${2:-200}
RPC=http://localhost:8545
# First account of the network's dev mnemonic ("test test ... junk"), funded at genesis.
PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
ADDR=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
IMG=ghcr.io/foundry-rs/foundry:stable
TIMEOUT=${LOAD_TIMEOUT:-180}   # seconds to wait for the transactions to be mined

rpc() { curl -s -m10 "$RPC" -H 'Content-Type: application/json' \
  --data "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\",\"params\":$2}" | jq -r "${3:-.result}"; }

# forge downloads solc on first use; behind a TLS-intercepting proxy, set
# HTTPS_PROXY and SSL_CERT_FILE and they are passed through.
foundry() { docker run --rm --network host -u "$(id -u):$(id -g)" -e HOME=/tmp \
  ${HTTPS_PROXY:+-e HTTPS_PROXY=$HTTPS_PROXY -e NO_PROXY=localhost,127.0.0.1} \
  ${SSL_CERT_FILE:+-v $SSL_CERT_FILE:/ca.crt:ro -e SSL_CERT_FILE=/ca.crt} \
  -v "$PWD:/w" -w /w --entrypoint "$1" "$IMG" "${@:2}"; }

contract=$(foundry forge create Load.sol:Load --broadcast --rpc-url "$RPC" \
  --private-key "$PK" --contracts . 2>&1 | awk '/Deployed to:/ {print $3}')
[ -n "$contract" ] || { echo "deploy failed" >&2; exit 1; }
echo "Load contract: $contract"

nonce=$(foundry cast nonce "$ADDR" --rpc-url "$RPC")
first_block=$(( $(rpc eth_blockNumber '[]') + 1 ))
foundry sh -c "for i in \$(seq 0 $((TXS - 1))); do
  cast send --async --gas-limit 6000000 --nonce \$(($nonce + \$i)) --private-key $PK \
    --rpc-url $RPC $contract 'write(uint256)' $SLOTS >/dev/null
done"
echo "Sent $TXS transactions (write($SLOTS) each); waiting for them to be mined..."

target=$((nonce + TXS))
deadline=$(( $(date +%s) + TIMEOUT ))
until [ $(( $(rpc eth_getTransactionCount "[\"$ADDR\",\"latest\"]") )) -ge "$target" ]; do
  [ "$(date +%s)" -lt "$deadline" ] || { echo "timed out after ${TIMEOUT}s waiting for transactions" >&2; exit 1; }
  sleep 2
done

# Pick the block with the most load transactions.
last_block=$(( $(rpc eth_blockNumber '[]') ))
best=; best_txs=0
for b in $(seq "$first_block" "$last_block"); do
  hex=$(printf '0x%x' "$b")
  n=$(rpc eth_getBlockByNumber "[\"$hex\",true]" \
    "[.result.transactions[] | select((.to // \"\" | ascii_downcase) == \"$(tr 'A-F' 'a-f' <<<"$contract")\")] | length")
  if [ "$n" -gt "$best_txs" ]; then best=$hex; best_txs=$n; fi
done
[ -n "$best" ] || { echo "no block with load transactions found" >&2; exit 1; }
echo "Heaviest block: $best ($best_txs load txs)"
echo
echo "Run the benchmark with:"
echo "  scripts/bench.py all --contract $contract --block $best"
