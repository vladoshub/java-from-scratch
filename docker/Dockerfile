FROM alpine:3.23

RUN apk add --no-cache bash build-base linux-headers autoconf automake \
    libtool pkgconf perl python3 tar patch coreutils gawk grep sed xz bzip2 gzip \
    zlib-dev findutils diffutils gperf gettext gettext-dev texinfo file curl ca-certificates \
    && test "$(gcc -dumpfullversion)" = '15.2.0' \
    && ! command -v java

COPY download-jdk21-sources.sh build-jdk21.sh /opt/jdk-bootstrap/
WORKDIR /work
