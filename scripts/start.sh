#!/usr/bin/env bash
# start.sh — Build the Spring Boot app and start the Splunk container
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

cd "$ROOT_DIR"

if docker compose version > /dev/null 2>&1; then
  COMPOSE_CMD=(docker compose)
elif command -v docker-compose > /dev/null 2>&1; then
  COMPOSE_CMD=(docker-compose)
else
  echo "✘  Docker Compose is not available. Install docker compose (v2) or docker-compose (v1)."
  exit 1
fi

echo "==> Creating logs directory..."
mkdir -p logs

echo "==> Building Spring Boot application..."
./mvnw package -q -DskipTests

echo "==> Starting Splunk container..."
"${COMPOSE_CMD[@]}" up -d

echo "==> Waiting for Splunk to become healthy (this takes ~60-90 s)..."
RETRIES=30
DELAY=5
for i in $(seq 1 $RETRIES); do
  if curl -sf http://localhost:8000 > /dev/null 2>&1; then
    echo ""
    echo "✔  Splunk is ready!"
    break
  fi
  printf "."
  sleep $DELAY
  if [ "$i" -eq "$RETRIES" ]; then
    echo ""
    echo "✘  Splunk did not become healthy after $((RETRIES * DELAY))s. Check container logs with your compose command"
    exit 1
  fi
done

echo ""
echo "==> Starting Spring Boot application (logs → ./logs/app.log.prefixed)..."
echo "    Press Ctrl-C to stop the app. Splunk container keeps running."
echo ""
echo "    SplunkWeb:  http://localhost:8000  (admin / changeme123)"
echo "    Search:     index=main sourcetype=pcf_prefixed_json | head 20"
echo ""
java -jar target/splunk-spring-boot-0.0.1-SNAPSHOT.jar
