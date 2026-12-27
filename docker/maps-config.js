// Configuration of the web frontend in the Docker image. The entrypoint prepends the constant `settings`.
// Based on https://github.com/geofabrik/openrailrouting-maps/blob/openrailrouting/config.js

// The API of this server, also if it is served from a subdirectory by a reverse proxy
const routingApi = new URL('../', document.baseURI).href

// Display names of the profiles in the default config.yml
const profileNames = {
    tgv_all: 'TGV 320 km/h',
    non_tgv: 'freight train 120 km/h',
    tramtrain: 'tramtrain 100 km/h',
    all_tracks: 'any track',
    all_tracks_1435: 'any track, 1435 mm gauge only',
}

// The profiles and path details of the server, which depend on its config.yml.
// Synchronous, because the frontend reads the configuration immediately.
const serverInfo = (() => {
    try {
        const request = new XMLHttpRequest()
        request.open('GET', routingApi + 'info', false)
        request.send()
        const info = JSON.parse(request.responseText)
        return {
            profiles: info.profiles.map(profile => profile.name),
            encodedValues: Object.keys(info.encoded_values),
        }
    } catch (error) {
        console.warn('Could not load the profiles of the server', error)
        return { profiles: Object.keys(profileNames), encodedValues: [] }
    }
})()

const osmAttribution = '&copy; <a href="https://www.openstreetmap.org/copyright" target="_blank">OpenStreetMap</a> contributors'

// The railways and routes are data of OpenStreetMap, independent of the background map
const withOsmAttribution = attribution =>
    /openstreetmap/i.test(attribution) ? attribution : [attribution, osmAttribution].filter(Boolean).join(' | ')

const config = {
    // Used by the frontend because of docker/patch-frontend.pl
    baseLayers: [
        settings.basemapUrl
            ? {
                  name: 'Background map',
                  type: settings.basemapType,
                  url: settings.basemapType === 'vector' ? settings.basemapUrl : [settings.basemapUrl],
                  attribution: withOsmAttribution(settings.basemapAttribution),
                  maxZoom: 19,
              }
            : {
                  name: 'No background map',
                  type: 'raster',
                  // Transparent pixel
                  url: ['data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'],
                  attribution: osmAttribution,
              },
    ],
    overlayLayers: [],
    // Shows the railways of this server if there is no background map
    routingGraphEnabled: !settings.basemapUrl,
    routingApi,
    // Address search, disabled if empty
    geocodingApi: settings.geocodingApi,
    reverseGeocodingEnabled: false,
    // Sends requests to overpass-api.de
    poiSearch: false,
    defaultTiles: settings.basemapUrl ? 'Background map' : 'No background map',
    keys: {
        graphhopper: '',
        maptiler: '',
        omniscale: '',
        thunderforest: '',
        kurviger: '',
        tracestrack: '',
    },
    info: null,
    docs: 'https://github.com/hbre/OpenRailRouting/blob/main/doc/docker.md',
    backend_sources: 'https://github.com/hbre/OpenRailRouting',
    frontend_sources: 'https://github.com/geofabrik/openrailrouting-maps',
    imprint: settings.imprint || null,
    privacy: settings.privacy || null,
    terms: settings.terms || null,
    routingGraphLayerAllowed: true,
    urbanDensityLayerAllowed: false,
    request: {
        details: [
            'gauge',
            'voltage',
            'electrified',
            'frequency',
            'road_environment',
            'max_speed',
            'rail_access',
            'rail_average_speed',
            'railway_class',
            'railway_service',
            'preferred_direction',
        ].filter(name => serverInfo.encodedValues.includes(name)),
    },
    profiles: Object.fromEntries(serverInfo.profiles.map(name => [profileNames[name] || name, { profile: name }])),
    profileSpeeds: [
        { profile: 'non_tgv', speedColors: [40, 60, 100, 120] },
        { profile: 'tramtrain', speedColors: [15, 30, 50, 70] },
    ],
    profile_group_mapping: {},
}
