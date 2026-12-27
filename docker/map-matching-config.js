// Configuration of the map matching frontend in the Docker image. The entrypoint prepends the constant `settings`.
// Used by the frontend because of docker/patch-frontend.pl. Vector styles are not supported by this frontend.
settings.rasterUrl =
    settings.basemapUrl && settings.basemapType === 'raster'
        ? settings.basemapUrl
        : 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'
settings.attribution =
    settings.basemapAttribution ||
    '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank">OpenStreetMap</a> contributors'
