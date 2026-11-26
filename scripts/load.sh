#!/usr/bin/env bash
# Deploy scripts/load/Load.sol and send heavy transactions so the benchmark has
# heavy blocks to query. Uses the Foundry Docker image (no local install).
# Usage: scripts/load.sh [TX_COUNT=40] [SLOTS_PER_TX=200]
# Prints the contract address; pass it to scripts/bench.py.
set -euo pipefail
cd "$(dirname "$0")/load"

TXS=${1:-40}
SLOTS=${2:-200}
RPC=http://localhost:8545
# First account of the network's dev mnemonic ("test test ... junk"), funded at genesis.
PK=0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
ADDR=0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266
IMG=ghcr.io/foundry-rs/foundry:stable

# forge downloads solc on first use; behind a TLS-intercepting proxy, set
# HTTPS_PROXY and SSL_CERT_FILE and they are passed through.
foundry() { docker run --rm --network host -u "$(id -u):$(id -g)" -e HOME=/tmp \
  ${HTTPS_PROXY:+-e HTTPS_PROXY=$HTTPS_PROXY -e NO_PROXY=localhost,127.0.0.1} \
  ${SSL_CERT_FILE:+-v $SSL_CERT_FILE:/ca.crt:ro -e SSL_CERT_FILE=/ca.crt} \
  -v "$PWD:/w" -w /w --entrypoint "$1" "$IMG" "${@:2}"; }

contract=$(foundry forge create Load.sol:Load --broadcast --rpc-url "$RPC" \
  --private-key "$PK" --contracts . 2>&1 | awk '/Deployed to:/ {print $3}')
[ -n "$contract" ] || { echo "deploy failed" >&2; exit 1; }
echo "Load contract: $contract" >&2

nonce=$(foundry cast nonce "$ADDR" --rpc-url "$RPC")
foundry sh -c "for i in \$(seq 0 $((TXS - 1))); do
  cast send --async --gas-limit 6000000 --nonce \$(($nonce + \$i)) --private-key $PK \
    --rpc-url $RPC $contract 'write(uint256)' $SLOTS >/dev/null
done"
echo "Sent $TXS transactions (write($SLOTS) each); they land within a few slots." >&2
echo "$contract"
