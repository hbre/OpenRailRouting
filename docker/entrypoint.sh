#!/usr/bin/env bash
# Entrypoint of the image, see doc/docker.md.
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: openrailrouting [COMMAND]

Commands:
  serve            Serve the API and the web frontend. Downloads and imports the data if needed (default)
  download         Download the map data from OSM_DATA_URL
  import           Import the map data, replaces the previous routing graph if successful
  update           Same as download, followed by import
  match ARGUMENTS  Match GPX files, for example: match --profile all_tracks --gpx-location '/gpx/*.gpx'
  help             Show this help

Any other command is executed as is.
EOF
}

data_dir=/data
osm_file=${OSM_FILE:-$data_dir/data.osm.pbf}
graph_dir=$data_dir/graph
config=/config/config.yml
main_class=de.geofabrik.railway_routing.http.RailwayRoutingApplication

log() {
  echo "openrailrouting: $*" >&2
}

fail() {
  log "error: $*"
  exit 1
}

# Splits JAVA_OPTS at spaces
read -r -a java_opts <<<"${JAVA_OPTS:-}"
classpath=/app/openrailrouting.jar

# Sets command_line. Usage: java_command GRAPH_DIR COMMAND [ARGUMENTS]
java_command() {
  local graph=$1
  shift
  # Protobuf uses sun.misc.Unsafe, Java prints a warning by default
  command_line=(
    java --sun-misc-unsafe-memory-access=allow "${java_opts[@]}"
    "-Ddw.graphhopper.datareader.file=$osm_file"
    "-Ddw.graphhopper.graph.location=$graph"
    # The default configuration only listens on localhost, which is not reachable from outside the container
    '-Ddw.server.application_connectors[0].bind_host=0.0.0.0'
    '-Ddw.server.application_connectors[0].port=8989'
    -cp "$classpath" "$main_class" "$@"
  )
}

check_writable() {
  [ -w "$data_dir" ] || fail "$data_dir is not writable for user $(id -u). Change the owner of the mounted directory, or use a volume."
}

# Identifies everything besides the map data that affects the content of the graph
fingerprint() {
  {
    cat /app/version
    # Without comments and empty lines
    grep -vE '^[[:space:]]*(#|$)' "$config"
    if [ -d custom_models ]; then
      find -L custom_models -type f -name '*.json' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
    fi
  } | sha256sum | cut -d ' ' -f 1
}

download() {
  [ -n "${OSM_DATA_URL:-}" ] || fail "OSM_DATA_URL is not set"
  check_writable
  log "downloading $OSM_DATA_URL"
  # curl ignores the variable HTTP_PROXY in upper case, but not HTTPS_PROXY and NO_PROXY
  if [ -n "${HTTP_PROXY:-}" ] && [ -z "${http_proxy:-}" ]; then
    export http_proxy=$HTTP_PROXY
  fi
  # An incomplete download never replaces existing data
  curl --fail --location --silent --show-error --retry 5 --retry-connrefused --connect-timeout 30 \
    --output "$osm_file.part" "$OSM_DATA_URL"
  mv -f "$osm_file.part" "$osm_file"
  log "downloaded $(stat -L -c %s "$osm_file") bytes"
}

import() {
  [ -f "$osm_file" ] || fail "no map data: set OSM_DATA_URL, or mount an .osm.pbf file as $osm_file"
  check_writable
  exec 9>"$data_dir/.import.lock"
  flock -n 9 || fail "another import is running"

  # Imported into a separate directory, so an aborted import never leaves an incomplete graph
  local new=$graph_dir.new old=$graph_dir.old print
  print=$(fingerprint)
  rm -rf "$new"
  log "importing $osm_file"
  java_command "$new" import "$config"
  "${command_line[@]}"
  [ -f "$new/properties.txt" ] || [ -f "$new/properties" ] || fail "the import did not create a graph"
  echo "$print" >"$new/.fingerprint"

  rm -rf "$old"
  if [ -d "$graph_dir" ]; then
    mv "$graph_dir" "$old"
  fi
  mv "$new" "$graph_dir"
  rm -rf "$old"
  exec 9>&-
  log "import finished"
}

prepare_graph() {
  if [ -d "$graph_dir" ]; then
    if [ "$(cat "$graph_dir/.fingerprint" 2>/dev/null)" = "$(fingerprint)" ]; then
      log "using the existing graph"
      return
    fi
    if [ ! -f "$osm_file" ]; then
      log "warning: the configuration or version has changed since the import, but there is no map data to import again"
      return
    fi
    log "the configuration or version has changed since the import"
  elif [ ! -f "$osm_file" ]; then
    if [ -z "${OSM_DATA_URL:-}" ]; then
      fail "no map data: set OSM_DATA_URL, or mount an .osm.pbf file as $osm_file"
    fi
    download
  fi
  import
}

# Usage: check_url NAME VALUE. Only allows characters that are safe in the Content-Security-Policy.
check_url() {
  local pattern='^https?://[A-Za-z0-9.-]+(:[0-9]+)?(/[][A-Za-z0-9._~:/?#@!&()*+,=%{}-]*)?$'
  [ -z "$2" ] || [[ "$2" =~ $pattern ]] || fail "$1 is not a valid http(s) URL: $2"
}

origin() {
  sed -E 's#^(https?://[^/]+).*$#\1#' <<<"$1"
}

js_string() {
  local value=$1
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  value=${value//</\\u003c}
  value=${value//[$'\r\n']/ }
  printf '"%s"' "$value"
}

# Generates the configuration and the Content-Security-Policy of the web frontends from the
# environment variables. They are written to a directory in front of the JAR file in the class path.
# If no external resources are configured, the browser is only allowed to connect to this server.
prepare_frontend() {
  local overlay maps matching settings head html origins='' connect url name
  local basemap_url=${BASEMAP_URL:-} basemap_type=${BASEMAP_TYPE:-raster} geocoding_api=${GEOCODING_API:-}

  for name in BASEMAP_URL GEOCODING_API IMPRINT_URL PRIVACY_URL TERMS_URL; do
    check_url "$name" "${!name:-}"
  done
  case "$basemap_type" in
    raster | vector) ;;
    *) fail "BASEMAP_TYPE must be 'raster' or 'vector': $basemap_type" ;;
  esac
  if [ -n "$basemap_url" ] && [ -z "${BASEMAP_ATTRIBUTION:-}" ]; then
    log "warning: BASEMAP_URL is set without BASEMAP_ATTRIBUTION, most tile providers require attribution"
  fi

  [ -z "$basemap_url" ] || origins=" $(origin "$basemap_url")"
  # Vector styles may refer to tiles, fonts and icons on other hosts
  local extra
  read -r -a extra <<<"${BASEMAP_EXTRA_ORIGINS:-}"
  for url in "${extra[@]}"; do
    check_url BASEMAP_EXTRA_ORIGINS "$url"
    origins+=" $(origin "$url")"
  done
  connect=$origins
  [ -z "$geocoding_api" ] || connect+=" $(origin "$geocoding_api")"
  log "allowed external origins of the web frontend:${connect:- none}"

  # The DNS option prevents that the hosts of links are resolved before they are clicked
  head="<head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; worker-src 'self' blob:; img-src 'self' data: blob:$origins; connect-src 'self' data: blob:$connect; font-src 'self' data:$origins; object-src 'none'; base-uri 'self'; form-action 'self'\"><meta http-equiv=\"x-dns-prefetch-control\" content=\"off\">"

  settings="const settings = {
  basemapUrl: $(js_string "$basemap_url"),
  basemapType: $(js_string "$basemap_type"),
  basemapAttribution: $(js_string "${BASEMAP_ATTRIBUTION:-}"),
  geocodingApi: $(js_string "$geocoding_api"),
  imprint: $(js_string "${IMPRINT_URL:-}"),
  privacy: $(js_string "${PRIVACY_URL:-}"),
  terms: $(js_string "${TERMS_URL:-}"),
}"

  overlay=$(mktemp -d)
  maps=$overlay/de/geofabrik/openrailrouting/maps
  matching=$overlay/map-matching-frontend
  mkdir -p "$maps" "$matching"
  { echo "$settings"; cat /app/frontend/maps-config.js; } >"$maps/config.js"
  { echo "$settings"; cat /app/frontend/map-matching-config.js; } >"$matching/config.js"
  html=$(</app/frontend/maps.html)
  echo "${html/<head>/"$head"}" >"$maps/index.html"
  html=$(</app/frontend/map-matching.html)
  echo "${html/<head>/"$head<script src=\"config.js\"></script>"}" >"$matching/index.html"
  classpath=$overlay:$classpath
}

[ -f "$config" ] || fail "$config not found"

case "${1:-serve}" in
  serve)
    prepare_graph
    prepare_frontend
    java_command "$graph_dir" serve "$config"
    exec "${command_line[@]}"
    ;;
  download)
    download
    ;;
  import)
    import
    ;;
  update)
    download
    import
    ;;
  match)
    shift
    [ -d "$graph_dir" ] || fail "no graph, run import first"
    java_command "$graph_dir" match "$@" "$config"
    exec "${command_line[@]}"
    ;;
  help | --help | -h)
    usage
    ;;
  *)
    exec "$@"
    ;;
esac
