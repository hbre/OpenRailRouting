// Configuration of the map matching frontend in the Docker image. The entrypoint prepends the constant `settings`.
// Used by the frontend because of docker/patch-frontend.pl. Vector styles are not supported by this frontend.
settings.rasterUrl =
    settings.basemapUrl && settings.basemapType === 'raster'
        ? settings.basemapUrl
        : 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'
// The matched routes are data of OpenStreetMap, independent of the background map
settings.attribution = /openstreetmap/i.test(settings.basemapAttribution)
    ? settings.basemapAttribution
    : [
          settings.basemapAttribution,
          '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank">OpenStreetMap</a> contributors',
      ]
          .filter(Boolean)
          .join(' | ')
