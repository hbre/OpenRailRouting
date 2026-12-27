#!/usr/bin/env bash
# Tests the image with the map data in files/. Usage: docker/test.sh IMAGE
# Set CONTAINER_CLI=podman to test with Podman.
set -euo pipefail

image=${1:?Usage: docker/test.sh IMAGE}
cli=${CONTAINER_CLI:-docker}
name=orr-test-$$
files=$(cd "$(dirname "$0")/../files" && pwd)

cleanup() {
  "$cli" rm -f "$name" "$name-proxy" >/dev/null 2>&1 || true
  "$cli" network rm "$name" >/dev/null 2>&1 || true
  "$cli" volume rm -f "$name" >/dev/null 2>&1 || true
}
trap cleanup EXIT

fail() {
  echo "FAILED: $*" >&2
  "$cli" logs "$name" 2>&1 | tail -50 >&2 || true
  exit 1
}

pass() {
  echo "ok: $*"
}

# Starts the server like in compose.yaml: read-only and without capabilities
start() {
  "$cli" rm -f "$name" >/dev/null 2>&1 || true
  "$cli" run -d --name "$name" --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \
    --memory 2g -p 127.0.0.1::8989 -v "$name:/data" \
    -v "$files/cologne-railway.osm.pbf:/data/data.osm.pbf:ro" "$@" "$image" >/dev/null
  url=http://$("$cli" port "$name" 8989/tcp | head -1)
  for _ in $(seq 60); do
    if curl -fs -o /dev/null "$url/health"; then
      return
    fi
    [ "$("$cli" inspect -f '{{.State.Running}}' "$name")" = true ] || fail "the container has stopped"
    sleep 1
  done
  fail "the server did not start"
}

expect() {
  local description=$1 pattern=$2
  shift 2
  local output
  output=$(curl -fsS "$@") || fail "$description: request failed"
  grep -qE "$pattern" <<<"$output" || fail "$description: expected $pattern, got: ${output:0:500}"
  pass "$description"
}

if output=$("$cli" run --rm -e BASEMAP_URL="https://example.com'; script-src *" "$image" serve 2>&1); then
  fail "accepted an invalid URL"
fi

# Without map data
if output=$("$cli" run --rm "$image" 2>&1); then
  fail "started without map data"
fi
grep -q 'no map data' <<<"$output" || fail "no message about missing map data: $output"
pass "error message without map data"

start
expect "info" '"name":"all_tracks_1435"' "$url/info"
expect "route" '"distance":[0-9]{4,}' \
  "$url/route?profile=all_tracks&point=50.8513932,6.9088983&point=50.9419637,6.9600105&instructions=false"
expect "route with a custom model" '"distance":[0-9]{4,}' -H 'Content-Type: application/json' \
  -d '{"profile":"all_tracks","ch.disable":true,"instructions":false,"points":[[6.9088983,50.8513932],[6.9600105,50.9419637]],"custom_model":{"priority":[{"if":"railway_class == TRAM","multiply_by":"0"}]}}' \
  "$url/route"
expect "map matching" '"distance":[0-9]{4,}' -H 'Content-Type: application/gpx+xml' \
  --data-binary "@$files/cologne-train-test.gpx" "$url/match?profile=all_tracks&type=json&gps_accuracy=40"
expect "web frontend" 'config\.js' "$url/maps/"
expect "configuration of the web frontend" 'new URL\(' "$url/maps/config.js"
expect "content security policy" "connect-src 'self' data: blob:;" "$url/maps/"
expect "content security policy of map matching" "connect-src 'self' data: blob:;" "$url/map-matching/"
size=$(curl -fsS -o /dev/null -w '%{size_download}' "$url/mvt/12/2127/1372.mvt?render_all=true")
[ "$size" -gt 1000 ] || fail "railways as vector tiles: $size bytes"
pass "railways as vector tiles"
expect "map matching frontend" 'Map Matching' "$url/map-matching/"

"$cli" exec "$name" sh -c 'cd /licenses && test -s LICENSE.txt && test -s NOTICE && test -s java-runtime.txt &&
  test -s graphhopper.txt && test -s frontend-map-matching.txt && ls frontend-bundle.*.txt &&
  test -s java/jetty-server/NOTICE.txt && test -s java/logback-core/LICENSE-logback-core.txt &&
  grep -q "org.glassfish.jersey.core:jersey-server" java/INDEX.md && test -s /opt/java/legal/java.base/LICENSE' >/dev/null ||
  fail "license files are missing"
pass "license files"

[ "$("$cli" exec "$name" id -u)" = 1000 ] || fail "runs as root"
pass "runs without root"

"$cli" stop -t 20 "$name" >/dev/null
code=$("$cli" inspect -f '{{.State.ExitCode}}' "$name")
[ "$code" = 143 ] || [ "$code" = 0 ] || fail "exit code $code when stopped"
pass "stops on SIGTERM"

start -e 'BASEMAP_ATTRIBUTION="A" & B' -e 'BASEMAP_URL=https://tiles.example.com/{z}/{x}/{y}.png'
grep -q 'using the existing graph' <<<"$("$cli" logs "$name" 2>&1)" || fail "imported again"
pass "restart without import"
expect "escaped setting" 'basemapAttribution: "\\"A\\" & B"' "$url/maps/config.js"
expect "allowed origin of the background map" 'img-src .self. data: blob: https://tiles.example.com;' "$url/maps/"

config=$(mktemp -d)
chmod 755 "$config"
sed 's/prepare.min_network_size: 30/prepare.min_network_size: 40/' "$files/../config.yml" >"$config/config.yml"
start -v "$config/config.yml:/config/config.yml:ro"
rm -r "$config"
grep -q 'import finished' <<<"$("$cli" logs "$name" 2>&1)" || fail "not imported again after a change of the configuration"
pass "import after a change of the configuration"

# The host name cannot be resolved, so the download only succeeds through the proxy. Python answers
# requests for any host with the test data.
"$cli" rm -f "$name" >/dev/null
"$cli" network create "$name" >/dev/null
"$cli" run -d --name "$name-proxy" --network "$name" -v "$files:/files:ro" docker.io/library/python:3-alpine python3 -c '
from http.server import HTTPServer, SimpleHTTPRequestHandler
class Handler(SimpleHTTPRequestHandler):
    def translate_path(self, path):
        assert path.startswith("http://maps.invalid/"), path
        return "/files/cologne-railway.osm.pbf"
HTTPServer(("", 3128), Handler).serve_forever()' >/dev/null
sleep 2
"$cli" run --rm --network "$name" -e HTTP_PROXY="http://$name-proxy:3128" \
  -e OSM_DATA_URL=http://maps.invalid/data.osm.pbf -e OSM_FILE=/tmp/data.osm.pbf "$image" download 2>/dev/null ||
  fail "download through a proxy"
pass "download through a proxy"

"$cli" run -d --name "$name" --network none -v "$files/cologne-railway.osm.pbf:/data/data.osm.pbf:ro" "$image" >/dev/null
for _ in $(seq 60); do
  if "$cli" exec "$name" curl -fs -o /dev/null http://localhost:8989/health; then
    offline=true
    break
  fi
  sleep 1
done
[ "${offline:-}" = true ] || fail "does not work without network"
pass "import and server without network"

echo "All tests passed"
