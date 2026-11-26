#!/usr/bin/env bash
# Create .env with random eRPC API keys (read by docker compose).
# Does nothing if .env already has them.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -f .env ] && grep -q '^ERPC_PUBLIC_KEY=.' .env && grep -q '^ERPC_TRUSTED_KEY=.' .env; then
  echo ".env already has eRPC keys; not changing it."
  exit 0
fi
umask 077
{
  echo "ERPC_PUBLIC_KEY=$(openssl rand -hex 24)"
  echo "ERPC_TRUSTED_KEY=$(openssl rand -hex 24)"
} >> .env
echo "Wrote eRPC keys to .env"
