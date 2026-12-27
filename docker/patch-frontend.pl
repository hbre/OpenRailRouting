#!/usr/bin/env perl
# Replaces the external map providers and absolute paths in the prebuilt web frontends by the
# configuration of the image. Fails if the code to replace is not found exactly once, so an
# update of upstream cannot silently bring back external requests.
#
# Usage: docker/patch-frontend.pl src/main/resources
use strict;
use warnings;

my $resources = shift or die "Usage: $0 RESOURCES_DIRECTORY\n";

sub patch {
    my ($file, @replacements) = @_;
    open(my $in, '<:raw', $file) or die "$file: $!\n";
    my $content = do { local $/; <$in> };
    close($in);
    while (my ($description, $pattern, $replacement) = splice(@replacements, 0, 3)) {
        my $count = () = $content =~ /$pattern/g;
        die "$file: $description: expected 1 match, found $count\n" if $count != 1;
        $content =~ s/$pattern/$replacement/;
    }
    die "$file: still contains an external tile server\n" if $content =~ m{tile\.openstreetmap\.org|tiles\.openrailwaymap\.org};
    # Notice about the modification, required by the Apache License 2.0
    $content = "/* Modified by https://github.com/hbre/OpenRailRouting, see docker/patch-frontend.pl */\n$content";
    open(my $out, '>:raw', $file) or die "$file: $!\n";
    print $out $content;
    close($out) or die "$file: $!\n";
}

my $maps = "$resources/de/geofabrik/openrailrouting/maps";
open(my $index, '<', "$maps/index.html") or die "$maps/index.html: $!\n";
my ($bundle) = do { local $/; <$index> } =~ /src="(bundle\.[0-9a-f]+\.js)"/ or die "No bundle in index.html\n";

# The license file has to be updated together with the bundle
my $licenses = "docker/licenses/frontend-$bundle" =~ s/\.js$/.txt/r;
-f $licenses or die "$licenses is missing: the licenses of the third party software in $bundle\n";

# Bundles of earlier versions, which are not used
for my $file (glob("$maps/bundle.*.js*")) {
    unlink($file) or die "$file: $!\n" if index($file, "$maps/$bundle") != 0;
}

# See docker/maps-config.js for the layers
patch("$maps/$bundle",
    'list of background maps',
    qr/=\[\w+,\{name:"OpenStreetMap\.de".{1,1500}?\}\](?=,\w+=\[\{url:\["https:\/\/tiles\.openrailwaymap\.org)/s,
    '=config.baseLayers',
    'list of overlays',
    qr/=\[\{url:\["https:\/\/tiles\.openrailwaymap\.org.{1,600}?\}\](?=;class )/s,
    '=config.overlayLayers',
    'default background map',
    qr/\{name:"OpenStreetMap",type:"raster",url:\["https:\/\/tile\.openstreetmap\.org[^}]*\}\/\{x\}\/\{y\}\.png"\],[^}]*\}/,
    'config.baseLayers[0]',
    'initial state of the routing graph layer',
    qr/routingGraphEnabled:!1(?=,urbanDensityEnabled:!1,externalMVTEnabled:!1)/,
    'routingGraphEnabled:config.routingGraphEnabled',
    # The server omits most railways at low zoom levels by default
    'URL of the routing graph layer',
    qr/mvt\/\{z\}\/\{x\}\/\{y\}\.mvt(?=`)/,
    'mvt/{z}/{x}/{y}.mvt?render_all=true',
);

patch("$resources/map-matching-frontend/application.js",
    'background map',
    qr/L\.tileLayer\("\/\/\{s\}\.tile\.openstreetmap\.org.*?\}\);/s,
    'L.tileLayer(settings.rasterUrl, {maxZoom: 19, attribution: settings.attribution});',
    'path of the info API', qr/'\/info\?/, q('../info?),
    'path of the match API', qr/"\/match\?/, q("../match?),
);
