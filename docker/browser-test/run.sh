#!/usr/bin/env bash
# Runs the browser test with and without a background map. Usage: docker/browser-test/run.sh IMAGE
# Requires Node.js and Google Chrome. Set CONTAINER_CLI=podman to test with Podman.
set -euo pipefail

image=${1:?Usage: docker/browser-test/run.sh IMAGE}
cli=${CONTAINER_CLI:-docker}
name=orr-browser-test-$$
cd "$(dirname "$0")"

cleanup() {
  "$cli" rm -f -v "$name-default" "$name-basemap" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Usage: start NAME [OPTIONS]
start() {
  local container=$1
  shift
  "$cli" run -d --name "$container" -p 127.0.0.1::8989 \
    -v "$PWD/../../files/cologne-railway.osm.pbf:/data/data.osm.pbf:ro" "$@" "$image" >/dev/null
}

wait_for() {
  url=http://$("$cli" port "$1" 8989/tcp | head -1)
  for _ in $(seq 60); do
    if curl -fs -o /dev/null "$url/health"; then
      return
    fi
    sleep 1
  done
  "$cli" logs "$1"
  exit 1
}

npm install --no-audit --no-fund --silent
start "$name-default"
start "$name-basemap" -e 'BASEMAP_URL=https://tiles.example.com/{z}/{x}/{y}.png' -e BASEMAP_ATTRIBUTION=Test
wait_for "$name-default"
node test.mjs "$url"
wait_for "$name-basemap"
node test.mjs "$url" --basemap https://tiles.example.com
