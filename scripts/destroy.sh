#!/usr/bin/env bash
# destroy.sh — Stop containers AND remove all volumes (destructive)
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

echo "⚠  WARNING: This will permanently delete the Splunk index volume (splunk-data)."
read -r -p "    Are you sure? [y/N] " confirm
case "$confirm" in
  [yY][eE][sS]|[yY])
    echo "==> Tearing down containers and volumes..."
    "${COMPOSE_CMD[@]}" down -v
    echo "✔  All containers and volumes removed."
    ;;
  *)
    echo "Aborted."
    exit 0
    ;;
esac
