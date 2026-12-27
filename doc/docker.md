# Running OpenRailRouting with Docker

Unofficial image of OpenRailRouting with the API and the web frontend, built for `linux/amd64` and `linux/arm64`:

- `hbre/openrailrouting` on Docker Hub
- `ghcr.io/hbre/openrailrouting` on GHCR

Tags:

- `latest` follows the `main` branch. It is rebuilt every Monday with the latest Java 25 and Debian packages, and only published if the tests succeed.
- `2026.12.0` and `2026.12` are releases. Set `ORR_VERSION` to pin a version.

## Quick start

Requires Docker with the Compose plugin.

```shell
mkdir openrailrouting && cd openrailrouting
curl -fLO https://raw.githubusercontent.com/hbre/OpenRailRouting/main/compose.yaml
curl -fL -o .env https://raw.githubusercontent.com/hbre/OpenRailRouting/main/.env.example
```

Set `OSM_DATA_URL` in `.env`, for example to an extract of [Geofabrik](https://download.geofabrik.de/), and start the server:

```shell
docker compose up -d
docker compose logs -f
```

The first start downloads and imports the data, later starts use the existing graph. The server answers when the import has finished:

- <http://localhost:8989/maps/>: web frontend
- <http://localhost:8989/map-matching/>: web frontend for map matching
- <http://localhost:8989/route?profile=all_tracks&point=50.9430,6.9583&point=50.8513,6.9089>: [API](https://github.com/geofabrik/railway-routing-api)

By default, nothing external is requested by the web frontend, and the server only connects to `OSM_DATA_URL`. The map shows the imported railways without a background map, see [External resources](#external-resources).

By default, the server is only reachable from the host. There is no authentication and no rate limit: use a reverse proxy to make it public.

## Map data

Use your own file instead of `OSM_DATA_URL` by mounting it as `/data/data.osm.pbf`, see `compose.yaml`. It has to be readable for the user with the ID 1000.

Only railways are imported, but the whole file has to be downloaded and read. For large regions, filter the file with [Osmium](https://osmcode.org/osmium-tool/) first:

```shell
osmium tags-filter -o railway.osm.pbf region.osm.pbf nwr/railway r/restriction
```

Update the data, for example with a cron job. The running server is not affected until it is restarted, and keeps its data if the update fails:

```shell
docker compose run --rm openrailrouting update
docker compose restart
```

`update` downloads the data and imports it. With your own file, use `import`. During the import, memory is needed for both the import and the server.

The graph is also imported again on the next start if `config.yml`, the custom models or the version of OpenRailRouting have changed.

## Configuration

| Variable | Description |
| --- | --- |
| `OSM_DATA_URL` | Map data to download (`.osm.pbf`) |
| `OSM_FILE` | Path of the map data in the container, by default `/data/data.osm.pbf` |
| `JAVA_OPTS` | Options of the Java VM, by default `-XX:MaxRAMPercentage=75` |
| `HTTP_PROXY`, `HTTPS_PROXY`, `NO_PROXY` | See [HTTP proxy](#http-proxy-optional) |
| `BASEMAP_*`, `GEOCODING_API` | See [External resources](#external-resources) |
| `IMPRINT_URL`, `PRIVACY_URL`, `TERMS_URL` | Links in the web frontend |

| Path | Description |
| --- | --- |
| `/data` | Volume with the map data and the graph. Has to be writable for the user with the ID 1000 |
| `/config/config.yml` | [Configuration](../config.yml) with the profiles. Address, port and paths of the data are set by the image |
| `/config/custom_models` | Your own custom models |

## Map matching of GPX files

```shell
docker compose run --rm -v "$PWD/gpx:/gpx" openrailrouting match --profile all_tracks --gpx-location '/gpx/*.gpx'
```

The results are written to the same directory, which has to be writable for the user with the ID 1000.

## HTTP proxy (optional)

If the server only has access to the internet through a proxy, set it in `.env`:

```shell
HTTP_PROXY=http://proxy.example.com:3128
HTTPS_PROXY=http://proxy.example.com:3128
```

It is used for downloading the map data. This is the only outgoing request of the container.

It is **not** used for:

- **Pulling images.** This is done by the Docker daemon, which has [its own proxy configuration](https://docs.docker.com/engine/daemon/proxy/).
- **Resources loaded by the browser**, such as the background map. Browsers use the proxy configuration of the computer of the user.
- **Elevation data**, if you enable it in your own `config.yml`. Java needs its own options: `JAVA_OPTS=-XX:MaxRAMPercentage=75 -Dhttps.proxyHost=proxy.example.com -Dhttps.proxyPort=3128`.

If the proxy decrypts HTTPS with its own certificate authority, mount the CA bundle of your organization as `/etc/ssl/certs/ca-certificates.crt`.

Without any access to the internet, [use your own file](#map-data).

## External resources

All variables are empty by default, which disables the resource. Check the usage policy of a provider before you enable it: you are responsible for the requests of your users.

| Variable | Loaded by | Description |
| --- | --- | --- |
| `BASEMAP_URL` | Browser | Background map. Tile URL with `{z}`, `{x}` and `{y}`, or the URL of a MapLibre style |
| `BASEMAP_TYPE` | | `raster` (default) or `vector` for a MapLibre style. The map matching frontend only supports `raster` |
| `BASEMAP_ATTRIBUTION` | | Attribution of the background map, may contain HTML |
| `BASEMAP_EXTRA_ORIGINS` | Browser | Other origins used by a vector style, separated by spaces |
| `GEOCODING_API` | Browser | Address search. Search terms are sent to this server |

For example, use your own [OpenFreeMap tile server](https://github.com/hbre/openfreemap) as background map:

```shell
BASEMAP_URL=https://tiles.example.com/styles/positron
BASEMAP_TYPE=vector
BASEMAP_ATTRIBUTION=OpenFreeMap © OpenMapTiles
```

With a vector style, the frontend tries to load matching fonts from `cdn.jsdelivr.net`. This is blocked by default, and the fonts of the system are used instead.

### How requests are prevented

- The providers in the prebuilt web frontend of upstream are replaced when the image is built. The build fails if an update of upstream changes this code.
- The pages contain a `Content-Security-Policy` which only allows the browser to load resources from your server and the configured origins. Everything else is blocked, including resources which are added by future versions.
- Automated tests fail if the default configuration requests anything external.

Links remain available. They are only opened when clicked.

## Reverse proxies

The web frontends and the API can be served from the root of a host name or from a subdirectory. The reverse proxy has to remove the subdirectory from the path. Allow request bodies of several megabytes for map matching.

## License

OpenRailRouting is licensed under the [Apache License 2.0](../LICENSE.txt). The image also contains software under other licenses, for example the GPL with Classpath Exception (Java), the EPL and the LGPL. [NOTICE](../NOTICE) lists where to find the license texts in the image, and the source code. The label `org.opencontainers.image.revision` contains the commit of the source code in [this repository](https://github.com/hbre/OpenRailRouting).

The map data is available under the [Open Database License](https://www.openstreetmap.org/copyright). The railways and routes are based on it, so the web frontends show the attribution of OpenStreetMap also with your own background map. Keep it visible, and show it in your own applications which use the API.

## Development

```shell
docker build -t openrailrouting:test .
docker/test.sh openrailrouting:test
docker/browser-test/run.sh openrailrouting:test
```

The build also runs the unit tests. The browser test requires Node.js and Google Chrome.
