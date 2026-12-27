# OpenRailRouting with its web frontend. See doc/docker.md.
#
# Build from the repo root:
#   docker build -t openrailrouting .

# Overridable for internal registries and mirrors.
ARG MAVEN_IMAGE=docker.io/library/maven:3-eclipse-temurin-25
ARG BASE_IMAGE=docker.io/library/debian:trixie-slim

FROM ${MAVEN_IMAGE} AS build

WORKDIR /build

# Java runtime with all standard modules, but without the compiler and other development tools
RUN "$JAVA_HOME/bin/jlink" \
        --add-modules java.se,jdk.unsupported,jdk.zipfs,jdk.management,jdk.jcmd,jdk.jfr \
        --strip-java-debug-attributes --no-header-files --no-man-pages --compress zip-6 \
        --output /opt/jre

COPY pom.xml ./
COPY src src
# Makes the external resources of the web frontends configurable
COPY docker/patch-frontend.pl docker/
COPY docker/licenses docker/licenses
RUN docker/patch-frontend.pl src/main/resources
# Test data
COPY files files
# Also runs the unit tests
RUN --mount=type=cache,target=/root/.m2 \
    mvn -B -ntp package \
    && version=$(sed -n 's:^  <version>\(.*\)</version>$:\1:p' pom.xml) \
    && graphhopper=$(sed -n 's:.*<graphhopper.version>\(.*\)</graphhopper.version>.*:\1:p' pom.xml) \
    && test -n "$version" && test -n "$graphhopper" \
    && mkdir /app \
    && cp "target/railway_routing-$version.jar" /app/openrailrouting.jar \
    && mkdir /app/frontend \
    && cp src/main/resources/de/geofabrik/openrailrouting/maps/index.html /app/frontend/maps.html \
    && cp src/main/resources/map-matching-frontend/index.html /app/frontend/map-matching.html \
    && echo "$version (GraphHopper $graphhopper)" > /app/version \
    && mvn -B -ntp -q dependency:list -DincludeScope=runtime -DoutputFile=/tmp/dependencies

# The license files of the libraries get lost when they are merged into the JAR file
RUN java docker/licenses/CollectLicenses.java /app/openrailrouting.jar /tmp/dependencies \
        docker/licenses/java-extra.txt docker/licenses/java /licenses/java \
    && cp docker/licenses/graphhopper.txt docker/licenses/frontend-*.txt /licenses/ \
    && /opt/jre/bin/java -version 2> /licenses/java-runtime.txt

FROM ${BASE_IMAGE}

RUN apt-get update \
    && apt-get upgrade -y \
    && apt-get install -y --no-install-recommends ca-certificates curl tini \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --uid 1000 --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin openrailrouting \
    && install -d -o openrailrouting -g openrailrouting /data

COPY --from=build /opt/jre /opt/java
COPY --from=build /app /app
COPY --from=build /licenses /licenses
COPY LICENSE.txt THIRD_PARTY.md NOTICE /licenses/
COPY docker/maps-config.js docker/map-matching-config.js /app/frontend/
# The custom models directory in config.yml is relative to the working directory
COPY config.yml /config/config.yml
COPY --chmod=755 docker/entrypoint.sh /usr/local/bin/openrailrouting

ENV PATH=/opt/java/bin:$PATH \
    LANG=C.UTF-8 \
    JAVA_OPTS=-XX:MaxRAMPercentage=75

WORKDIR /config
USER 1000:1000
VOLUME /data
EXPOSE 8989
STOPSIGNAL SIGTERM

# The server answers only after the import, which can take hours for large regions
HEALTHCHECK --interval=30s --timeout=5s --start-period=12h --start-interval=5s \
    CMD ["curl", "--fail", "--silent", "--output", "/dev/null", "--noproxy", "*", "http://localhost:8989/health"]

# -g: also stop an import, which is not the main process
ENTRYPOINT ["tini", "-g", "--", "openrailrouting"]
CMD ["serve"]
