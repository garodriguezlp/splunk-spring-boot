#!/usr/bin/env bash
# stop.sh — Gracefully stop the Splunk container; data is preserved
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$(dirname "$SCRIPT_DIR")"

if docker compose version > /dev/null 2>&1; then
  COMPOSE_CMD=(docker compose)
elif command -v docker-compose > /dev/null 2>&1; then
  COMPOSE_CMD=(docker-compose)
else
  echo "✘  Docker Compose is not available. Install docker compose (v2) or docker-compose (v1)."
  exit 1
fi

echo "==> Stopping Splunk container (data preserved)..."
"${COMPOSE_CMD[@]}" stop
echo "✔  Done. Run ./scripts/start.sh to restart."
