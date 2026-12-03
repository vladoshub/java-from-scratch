#!/bin/sh
# Download the sources for build-jdk21.sh. Run this on a networked machine.
# Hashes for Java archives: upstream, GNU Guix, Alpine aports and Stalix.
# A "-" means the first HTTPS download is recorded in upstream.sha256.
set -eu

case "$#" in 0|1) ;; *) echo "Usage: $0 [source-directory]" >&2; exit 2 ;; esac
if [ "${1-}" = --help ]; then
    echo "Usage: $0 [source-directory] (default: ./jdk21-sources)"
    echo "Set STOP_AFTER=12 through 21 to download later OpenJDK sources."
    exit 0
fi
stop=${STOP_AFTER:-11}
case "$stop" in
    jikes|seed|7|8|9|10) stop=11 ;;
    11|12|13|14|15|16|17|18|19|20|21) ;;
    *) echo 'Invalid STOP_AFTER.' >&2; exit 2 ;;
esac
umask 022
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
builder="$script_dir/build-jdk21.sh"
[ -f "$builder" ] || { echo "Place build-jdk21.sh beside this script." >&2; exit 1; }
directory=${1:-./jdk21-sources}
mkdir -p "$directory"
cd "$directory"
for tool in curl sha256sum sha512sum awk mktemp python3; do
    command -v "$tool" >/dev/null || { echo "Missing command: $tool" >&2; exit 1; }
done
# Keep the entire previously checked source lock when selecting an earlier stop.
if [ -f sources.sha256 ]; then
    stop=$(awk -v stop="$stop" '
        $2 ~ /^jdk-(1[2-9]|2[01])[.]tar[.]gz$/ {
            major = substr($2, 5, 2) + 0
            if (major > stop) stop = major
        }
        END { print stop }
    ' sources.sha256)
fi
partial=$(mktemp .download.XXXXXX)
clean=$(mktemp .clean.XXXXXX)
lock=$(mktemp .checksums.XXXXXX)
upstream_lock=$(mktemp .upstream.XXXXXX)
record=$(mktemp .progress.XXXXXX)
trap 'rm -f "$partial" "$clean" "$lock" "$upstream_lock" "$record"' EXIT
progress=.source-cache-progress-v1
mkdir -p "$progress"
trap 'exit 130' INT
trap 'exit 143' TERM
LC_ALL=C
export LC_ALL

verify() {
    case ${#1} in
        64) printf '%s  %s\n' "$1" "$2" | sha256sum -c --status ;;
        128) printf '%s  %s\n' "$1" "$2" | sha512sum -c --status ;;
        *) return 1 ;;
    esac
}

while IFS=' ' read -r name expected urls; do
    case "$name" in ''|\#*) continue ;; esac
    case "$name" in
        jdk-1[2-9].tar.gz|jdk-2[01].tar.gz)
            source_major=${name#jdk-}
            [ "${source_major%%.*}" -le "$stop" ] || continue
            ;;
    esac
    prior=
    upstream_digest=
    if [ -f "$progress/$name" ]; then
        IFS=' ' read -r prior upstream_digest < "$progress/$name" || :
    elif [ -f source-cache-v2 ] && [ -f sources.sha256 ] && [ -f upstream.sha256 ]; then
        prior=$(awk -v file="$name" '$2 == file { print $1; exit }' sources.sha256)
        upstream_digest=$(awk -v file="$name" '$2 == file { print $1; exit }' upstream.sha256)
    fi
    if [ "$expected" = - ]; then expected=${upstream_digest:--}; fi
    if [ -n "$upstream_digest" ] && [ "$upstream_digest" = "$expected" ] &&
        [ -f "$name" ] && verify "$prior" "$name"; then
        printf 'Cached %s\n' "$name"
    else
        fetched=no
        for url in $urls; do
            printf 'Fetching %s\n' "$url"
            if ! curl --fail --location --silent --show-error --retry 2 --retry-all-errors \
                --proto '=https' --proto-redir '=https' --connect-timeout 20 \
                --output "$partial" "$url"; then
                continue
            fi
            if [ ! -s "$partial" ]; then continue; fi
            if [ "$expected" != - ] && ! verify "$expected" "$partial"; then
                printf 'Checksum mismatch for %s\n' "$url" >&2
                continue
            fi
            case "$name" in
                *.patch) grep -Eq '^--- |^diff |^Index: ' "$partial" || continue
                         cp "$partial" "$clean" ;;
                *) sh "$builder" --prepare-source "$name" "$partial" "$clean" || continue ;;
            esac
            upstream_digest=$expected
            if [ "$upstream_digest" = - ]; then
                upstream_digest=$(sha256sum "$partial" | cut -d ' ' -f 1)
            fi
            cp "$clean" "$name.part"
            mv -f "$name.part" "$name"
            fetched=yes
            break
        done
        [ "$fetched" = yes ] || { printf 'Unable to obtain %s\n' "$name" >&2; exit 1; }
    fi
    clean_digest=$(sha256sum < "$name" | cut -d ' ' -f 1)
    printf '%s %s\n' "$clean_digest" "$upstream_digest" > "$record"
    mv -f "$record" "$progress/$name"
    printf '%s  %s\n' "$clean_digest" "$name" >> "$lock"
    printf '%s  %s\n' "$upstream_digest" "$name" >> "$upstream_lock"
done <<'SOURCES'
jikes-1.22.tar.bz2 0cb02c763bc441349f6d38cacd52adf762302cce3a08e269f1f75f726e6e14e3 https://downloads.sourceforge.net/project/jikes/Jikes/1.22/jikes-1.22.tar.bz2 https://distfiles.macports.org/jikes/jikes-1.22.tar.bz2
classpath-0.93.tar.gz df2d093612abd23fe67e9409d89bb2a8e79b1664fe2b2da40e1c8ed693e32945 https://ftp.gnu.org/gnu/classpath/classpath-0.93.tar.gz
classpath-0.99.tar.gz f929297f8ae9b613a1a167e231566861893260651d913ad9b6c11933895fecc8 https://ftp.gnu.org/gnu/classpath/classpath-0.99.tar.gz
jamvm-1.5.1.tar.gz 663895bd69caf3a1fda6af5eea8263d90a5fd35ca8f4c32e2210ac410788901a https://downloads.sourceforge.net/project/jamvm/jamvm/JamVM%201.5.1/jamvm-1.5.1.tar.gz
jamvm-2.0.0.tar.gz 76428e96df0ae9dd964c7a7c74c1e9a837e2f312c39e9a357fa8178f7eff80da https://downloads.sourceforge.net/project/jamvm/jamvm/JamVM%202.0.0/jamvm-2.0.0.tar.gz
ant-1.8.4.tar.bz2 5de65f7ba3f67e436ffffcdc0a73f591d1006e9fb41af8632c1f1f84d4a3e0b1 https://archive.apache.org/dist/ant/source/apache-ant-1.8.4-src.tar.bz2
ecj-3.2.2-src.zip 070cd425f5324349073c8ea9a3a0d43166429264584da9e9537888d6a7401216 https://archive.eclipse.org/eclipse/downloads/drops/R-3.2.2-200702121330/ecjsrc.zip
ecj-4.2.1-src.zip d261b2158f598640f1923805d2e9bf47eb21d8333f4e1b37f59f847ad00d48f4 https://archive.eclipse.org/eclipse/downloads/drops4/R-4.2.1-201209141800/ecjsrc-4.2.1.jar
zip30.tar.gz - https://downloads.sourceforge.net/project/infozip/Zip%203.x%20%28latest%29/3.0/zip30.tar.gz https://deb.debian.org/debian/pool/main/z/zip/zip_3.0.orig.tar.gz
unzip60.tar.gz - https://downloads.sourceforge.net/project/infozip/UnZip%206.x%20%28latest%29/UnZip%206.0/unzip60.tar.gz https://deb.debian.org/debian/pool/main/u/unzip/unzip_6.0.orig.tar.gz
fastjar-0.98.tar.gz - https://deb.debian.org/debian/pool/main/f/fastjar/fastjar_0.98.orig.tar.gz https://download.savannah.gnu.org/releases/fastjar/fastjar-0.98.tar.gz
libffi-3.4.8.tar.gz - https://github.com/libffi/libffi/releases/download/v3.4.8/libffi-3.4.8.tar.gz
expat-2.7.3.tar.xz - https://github.com/libexpat/libexpat/releases/download/R_2_7_3/expat-2.7.3.tar.xz
freetype-2.13.3.tar.xz 0550350666d427c74daeb85d5ac7bb353acba5f76956395995311a9c6f063289 https://distfiles.macports.org/freetype/freetype-2.13.3.tar.xz https://downloads.sourceforge.net/project/freetype/freetype2/2.13.3/freetype-2.13.3.tar.xz https://download.savannah.gnu.org/releases/freetype/freetype-2.13.3.tar.xz
fontconfig-2.15.0.tar.xz - https://www.freedesktop.org/software/fontconfig/release/fontconfig-2.15.0.tar.xz https://fontconfig.pages.freedesktop.org/release/fontconfig-2.15.0.tar.xz
cups-2.4.11-source.tar.gz - https://github.com/OpenPrinting/cups/releases/download/v2.4.11/cups-2.4.11-source.tar.gz
alsa-lib-1.2.13.tar.bz2 - https://www.alsa-project.org/files/pub/lib/alsa-lib-1.2.13.tar.bz2
libxml2-2.13.8.tar.xz - https://download.gnome.org/sources/libxml2/2.13/libxml2-2.13.8.tar.xz
libxslt-1.1.43.tar.xz - https://download.gnome.org/sources/libxslt/1.1/libxslt-1.1.43.tar.xz
xorgproto-2024.1.tar.xz - https://www.x.org/releases/individual/proto/xorgproto-2024.1.tar.xz
xtrans-1.5.2.tar.xz - https://www.x.org/releases/individual/lib/xtrans-1.5.2.tar.xz
libXau-1.0.11.tar.xz - https://www.x.org/releases/individual/lib/libXau-1.0.11.tar.xz
libXdmcp-1.1.5.tar.xz - https://www.x.org/releases/individual/lib/libXdmcp-1.1.5.tar.xz
xcb-proto-1.17.0.tar.xz - https://www.x.org/releases/individual/proto/xcb-proto-1.17.0.tar.xz
libxcb-1.17.0.tar.xz - https://www.x.org/releases/individual/lib/libxcb-1.17.0.tar.xz
libX11-1.8.10.tar.xz - https://www.x.org/releases/individual/lib/libX11-1.8.10.tar.xz
libXext-1.3.6.tar.xz - https://www.x.org/releases/individual/lib/libXext-1.3.6.tar.xz
libXrender-0.9.12.tar.xz - https://www.x.org/releases/individual/lib/libXrender-0.9.12.tar.xz
libXrandr-1.5.4.tar.xz 1ad5b065375f4a85915aa60611cc6407c060492a214d7f9daf214be752c3b4d3 https://xorg.freedesktop.org/archive/individual/lib/libXrandr-1.5.4.tar.xz https://www.x.org/releases/individual/lib/libXrandr-1.5.4.tar.xz
libXi-1.8.2.tar.xz - https://www.x.org/releases/individual/lib/libXi-1.8.2.tar.xz
libXtst-1.2.5.tar.xz - https://www.x.org/releases/individual/lib/libXtst-1.2.5.tar.xz
libSM-1.2.5.tar.xz - https://www.x.org/releases/individual/lib/libSM-1.2.5.tar.xz
libICE-1.1.1.tar.xz - https://www.x.org/releases/individual/lib/libICE-1.1.1.tar.xz
libXt-1.3.1.tar.xz - https://www.x.org/releases/individual/lib/libXt-1.3.1.tar.xz
libXfixes-6.0.1.tar.xz - https://www.x.org/releases/individual/lib/libXfixes-6.0.1.tar.xz
libXinerama-1.1.5.tar.xz - https://www.x.org/releases/individual/lib/libXinerama-1.1.5.tar.xz
libXcomposite-0.4.6.tar.xz - https://www.x.org/releases/individual/lib/libXcomposite-0.4.6.tar.xz
util-macros-1.20.2.tar.xz - https://www.x.org/releases/individual/util/util-macros-1.20.2.tar.xz
libpthread-stubs-0.5.tar.xz - https://www.x.org/releases/individual/lib/libpthread-stubs-0.5.tar.xz
cpio-2.15.tar.bz2 - https://ftp.gnu.org/gnu/cpio/cpio-2.15.tar.bz2
jpegsrc.v9e.tar.gz - https://www.ijg.org/files/jpegsrc.v9e.tar.gz
libpng-1.6.50.tar.xz - https://downloads.sourceforge.net/project/libpng/libpng16/1.6.50/libpng-1.6.50.tar.xz
giflib-5.2.2.tar.gz be7ffbd057cadebe2aa144542fd90c6838c6a083b5e8a9048b8ee3b66b29d5fb https://downloads.sourceforge.net/project/giflib/giflib-5.x/giflib-5.2.2.tar.gz
lcms2-2.16.tar.gz - https://github.com/mm2/Little-CMS/releases/download/lcms2.16/lcms2-2.16.tar.gz
classpath-devel.tar.gz 36000528d99f1cb67b07c75329f0ad7fa2bf6e12884545d68ceb04afd1c7953e https://codeload.github.com/gnu-mirror-unofficial/classpath/tar.gz/e7c13ee0cf2005206fbec0eca677f8cf66d5a103 https://codeload.github.com/GitMirroring/classpath/tar.gz/e7c13ee0cf2005206fbec0eca677f8cf66d5a103
classpath-miscompilation.patch - https://raw.githubusercontent.com/GitMirroring/guix/v1.5.0/gnu/packages/patches/classpath-miscompilation.patch
jamvm-2.0.0-disable-branch-patching.patch - https://raw.githubusercontent.com/GitMirroring/guix/v1.5.0/gnu/packages/patches/jamvm-2.0.0-disable-branch-patching.patch
jamvm-2.0.0-opcode-guard.patch - https://raw.githubusercontent.com/GitMirroring/guix/v1.5.0/gnu/packages/patches/jamvm-2.0.0-opcode-guard.patch
icedtea-7-hotspot-pointer-comparison.patch - https://raw.githubusercontent.com/GitMirroring/guix/v1.5.0/gnu/packages/patches/icedtea-7-hotspot-pointer-comparison.patch
openjdk-9-pointer-comparison.patch - https://raw.githubusercontent.com/GitMirroring/guix/v1.5.0/gnu/packages/patches/openjdk-9-pointer-comparison.patch
icedtea-2.6.14.tar.gz 0fbcb53d1b8e3c3f5e489249d9aab63a32be25d1cace573b241ecbcae6b2788b844f889e8eb9131e629aecd6a8a7a2224161ac475e96e0b21f9a50395374322a https://icedtea.classpath.org/download/source/icedtea-2.6.14.tar.gz https://distfiles.alpinelinux.org/distfiles/v3.8/icedtea-2.6.14.tar.gz
openjdk-2.6.14.tar.bz2 7feb3c32ac2b08c3f5abfcc738156209dffd3f0af26b213e5afc2c13ec4547a9cdbb045d76bad9679417fbb4be059e9a688b12262236640caf9b09d5f84cab5c https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/openjdk.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/openjdk-2.6.14.tar.bz2
corba-2.6.14.tar.bz2 8ef1d3f4393666c84d0c927c6037f98a45db377c635611fa190b06d52bc52e1edc8f3e8caccc704d72c9d3b4a328c54b4fa5a8aa688c97f09e0850ac2e86fcc4 https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/corba.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/corba-2.6.14.tar.bz2
jaxp-2.6.14.tar.bz2 6417b6a400b80e46410bb5918a69461f37d0d6a7aa6de0227225ca4169b5c91beba828b6a9be7797f6d57a93243add3f878f5e3ee0f9d6fc13c12b2ae89eb4d6 https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/jaxp.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/jaxp-2.6.14.tar.bz2
jaxws-2.6.14.tar.bz2 ebc2570c729eb0af7907347663dc86447f03a50566a9251d48f183c17da238cc0278eb370d5ff986ba2e9544b49de7230563227aa8210171ce16f1da73f180c6 https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/jaxws.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/jaxws-2.6.14.tar.bz2
jdk-2.6.14.tar.bz2 d1a53d46582ae81daca23ce1116cc4f0dd9beef07f1e2059ed2fef8b0b6d6610ebee0a66c437e1c263626f7889910c12d688a037798deb0d241d619f78efdb86 https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/jdk.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/jdk-2.6.14.tar.bz2
langtools-2.6.14.tar.bz2 c1dd383b90bf89d770ce0afb838d6beb57edcc52d5172738be4fc11d72a08a4cce6b47bd2598ec2af36e7f752127e9f6d0bc0c20488a5224b6f77a615796feeb https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/langtools.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/langtools-2.6.14.tar.bz2
hotspot-2.6.14.tar.bz2 9a5fb4fb254e9a01199d42da8dedb121439f7970cbfda319c6085e879d3066c9bcfa780b7e497a24677333b29eec13c4e88beb4228847d3a2ad2f59a3a9c1863 https://icedtea.classpath.org/download/drops/icedtea7/2.6.14/hotspot.tar.bz2 https://distfiles.alpinelinux.org/distfiles/v3.8/hotspot-2.6.14.tar.bz2
iced7-icedtea-hotspot-musl.patch f62b942f0bacda8e37d0f1876d8ba14ddb4fc55a7d5fd1019463744927f40f422a85e9ee051948d566242f5a785aa28f275eb58768611283cba89af91235f43c https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-hotspot-musl.patch
iced7-icedtea-hotspot-musl-ppc.patch e5cf4d70f96fc1e72ae8b97a887adb96092ff36584711cbb8de9d9fa9e859cb8731d638838de0d9591239fc44ffe5c74422d1842bd9f10a0c00dff1627bdeeef https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-hotspot-musl-ppc.patch
iced7-icedtea-hotspot-noagent-musl.patch e7a2c1771bb582d427041f8d22e48c0daf8f20d7c0926cbce3549d49c4e949359ee25a35682b486e82f3e390535c950c5beee3bd8d06fb5a717b50f2d9b2a6bc https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-hotspot-noagent-musl.patch
iced7-icedtea-hotspot-uclibc-fixes.patch 822eee0dc4d3ba677a289dfeb3668b536d2d626708390a9d9702fb4144a481fd443a215a0d2041c6026113837aafa4ba0b5e9ead8589d2da6717a238bbc95a5a https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-hotspot-uclibc-fixes.patch
iced7-icedtea-jdk-fix-build.patch 213a537de5f011cb39d608515c3413513ac75fb93593f9a9ef4205f71d72bdd8b097c80db185f7b26021d5bb85045b866f34f3478482dc4189972d8614a13458 https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-jdk-fix-build.patch
iced7-icedtea-jdk-execinfo.patch 0391970e6a32946aa3cccf38fdef9c0fe2af26cd0df824b98aa2fcfa1bf661d4a68e339bffcfd16f386c565fc68bb28a29208a67d4bad8a0e847ad02bd8becbb https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-jdk-execinfo.patch
iced7-icedtea-jdk-fix-ipv6-init.patch 48533f87fc2cf29d26b259be0df51087d2fe5b252e72d00c6ea2f4add7b0fb113141718c116279c5905e03f64a1118082e719393786811367cf4d472b5d36774 https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-jdk-fix-ipv6-init.patch
iced7-icedtea-jdk-musl.patch 44a35941c80f408d0607e32763b3b6ccee21e1d39886309327d3d74d2900117e4346ef59e77c663fd022fec10ee8f365eeb46c1260014d5765d226ce175ce3c5 https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-jdk-musl.patch
iced7-icedtea-jdk-no-soname.patch bf4b184e170f7b0ff64ab30d2162784fe2bd5460d1fa31973259f7065fd4c511c46f97724fe2bd72bb94e9006cb568d0e0c87d1a9c90819e65880f8f44830bb1 https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-jdk-no-soname.patch
iced7-icedtea-cpio.patch a54c79c82afa1bc95265397b274260584c8b8c6be1651ddfb907d9523a809ea4581409e0d3fb0bbb63ef5a204e8ce29b7940e78cd640af1f490ae938c59129b6 https://raw.githubusercontent.com/alpinelinux/aports/v3.8.0/community/openjdk7/icedtea-cpio.patch
icedtea-3.18.0.tar.xz e94c365513e5fa8a17d61fe7957db85018510567df9ba115c9bca98c658257ff1f4dff7967e88b73088630f07670beeaa8cbe49706d6bd02fb2804abad5d95b1 https://icedtea.classpath.org/download/source/icedtea-3.18.0.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/icedtea-3.18.0.tar.xz
openjdk-3.18.0.tar.xz b4b40d19bb12ae85d68b110eb51051c089a9b7e857eceb10429b609a9f11671cbee34cfcef5c89ef23ad6aea80e4bcad1ed085fb310e09942816c5dccc8f171d https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/openjdk.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/openjdk-3.18.0.tar.xz
corba-3.18.0.tar.xz db71a9fd6288a8217a8338dda70a87eb4b97f1659c7e990eccd2774785bf1da9e35b71e231e108c610784922d1fa01cdaf115941189910ef9c68cf70746296ea https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/corba.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/corba-3.18.0.tar.xz
jaxp-3.18.0.tar.xz fe8d25e38d05e0f65f91712ee7e4b6469605c9a6bd9b0cbdd29f483889b267483008fb913191ffa277047a66ad43eb397582935d984fad00e469b118532a1adf https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/jaxp.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/jaxp-3.18.0.tar.xz
jaxws-3.18.0.tar.xz b6879bdab06d1706945960b64f8dcff5ee8e81b95a733807768a0c2a5f329967e671d760a64239a42d6d5f9bf55b2904bf67082a4cd01ca5656bc323b041ff19 https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/jaxws.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/jaxws-3.18.0.tar.xz
jdk-3.18.0.tar.xz 022115dbfc9ab7217a74b10e347a6a3a5eaa1112fef53cb37ff9dc003ec5bd3018b5b0bf675465d1c496e57b9b177102c6fef135acc881f3db49bea51c4f7375 https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/jdk.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/jdk-3.18.0.tar.xz
langtools-3.18.0.tar.xz d96ded5041e488860baf1c17346e9342fb086e999fbf5d5a4dd5be97e0db17771f594c60f584d549d7ce1b4e1aa58b165a32f0633101bb70ea5c2d77758bb42b https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/langtools.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/langtools-3.18.0.tar.xz
hotspot-3.18.0.tar.xz abc46441c6ea7f652ee42376425e2fdd34a18de0803a13f38aa002a57a2835f8e2995f9a762fb53f114ad7b1030fc9ab82bd00839fccf57315018519df1c5c5f https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/hotspot.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/hotspot-3.18.0.tar.xz
nashorn-3.18.0.tar.xz 2bd488893ac33a16480cceb16fab62c11f8032e68d84818ad20aaa4c3928af6c77c60f8bd94878aa02b703e0302847272688d8641145972071c4e9a048cd5a13 https://icedtea.classpath.org/download/drops/icedtea8/3.18.0/nashorn.tar.xz https://distfiles.alpinelinux.org/distfiles/v3.14/nashorn-3.18.0.tar.xz
iced8-icedtea-hotspot-musl.patch 28709285390a997adbd56ebda42ef718fbc08daf572b8568f484436d255514f9d25f033e3333dff8aa352fc9846057ac5bb42fa955d3e5e44eddc96dc273c07c https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-hotspot-musl.patch
iced8-icedtea-hotspot-musl-ppc.patch 54ef36ea5a749b733cadaf4fb47a2766db204fe7c9d4dbc1c2d49dd1cec14a552d18da5c49da9ebe8718329c59bdee2c34f94f7882a23837cee2f18af6ffe95f https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-hotspot-musl-ppc.patch
iced8-icedtea-hotspot-noagent-musl.patch 19459dbb922f5a71cd15b53199481498626a783c24f91d2544d55b7dddd2cdb34a64bbf0226b99548612dd1743af01b3f9ff32c30abbbc90ce727ca2dbbbd1f9 https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-hotspot-noagent-musl.patch
iced8-icedtea-hotspot-insantiate-arrayallocator.patch 4bf002ec25844f4e55b588d0516e658c548700d3bcae79be74bf75d9cf30cf9cd448767db36935924dd3b07f34d0cf087321cb35abb4943690353d11485ab0de https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-hotspot-insantiate-arrayallocator.patch
iced8-icedtea-jdk-execinfo.patch f6365cfafafa008bd6c1bf0ccec01a63f8a39bd1a8bc87baa492a27234d47793ba02d455e5667a873ef50148df3baaf6a8421e2da0b15faac675867da714dd5f https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-execinfo.patch
iced8-icedtea-jdk-fix-ipv6-init.patch 48533f87fc2cf29d26b259be0df51087d2fe5b252e72d00c6ea2f4add7b0fb113141718c116279c5905e03f64a1118082e719393786811367cf4d472b5d36774 https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-fix-ipv6-init.patch
iced8-icedtea-jdk-fix-libjvm-load.patch b135991c76b0db8fa7c363e0903624668e11eda7b54a943035c214aa4d7fc8c3e8110ed200edcec82792f3c9393150a9bd628625ddf7f3e55720ff163fbbb471 https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-fix-libjvm-load.patch
iced8-icedtea-jdk-musl.patch 3b01de971f64f082d3e289cf337e635ef001381e8ca427a77baa9c52c7ba423889f57665779ca5b3c8bcefb8feacbea31dfaac580c969a4f061439069ee34aae https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-musl.patch
iced8-icedtea-jdk-includes.patch 974fb54532b7e7d738f4278187fc6bd9f9b2d99866b94f68a617ee4911c89a3b8cc41ecfdcaefecf9157492d006b1844b6b0b41ac4209d84f9e8d13c9e485dd3 https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-includes.patch
iced8-icedtea-jdk-close-fds.patch 26d33ea5c55f89beebb0c05cc520e839439285f80d8ffca66ee9ef833ba65332dd7848de0b1a7e040d2eed494410d446729db72b09d8a23b6eea55749b8f6f54 https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-close-fds.patch
iced8-icedtea-autoconf-config.patch 662d662d0a7a84be2978e921317589f212f3ba3b7629527ba0f1140b5ac4c1024893e0ed176211688ed1a4505968c4befc841ed57ffcdbb9d355c2cb0571b167 https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-autoconf-config.patch
iced8-icedtea-jdk-disable-vfork.patch c70fee8f1a10c155494ab9c6e55e979d8a3e23f12358ffe9de2029ae15feff361957f1aa43af43c90ecf00523f92e3333b40311a8d0c132ebd456486cb85ed8a https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/icedtea-jdk-disable-vfork.patch
iced8-autoconf-2.7x.patch d05ef2da69d3e02cbee5bd55be86b61c0a701f65e8cfac287f9b5025934059870d09d5b006c1ffe4e9b9c8aca33842199512d3433249e19346d855e768c0d94f https://raw.githubusercontent.com/alpinelinux/aports/v3.14.0/community/openjdk8/autoconf-2.7x.patch
jdk-9.tar.gz b484c197a5ebdf95c80ad7d9a2cb65c0e2794f405f6c0094b1b33b36aeb27d01 https://github.com/openjdk/jdk/archive/refs/tags/jdk-9+181.tar.gz
jdk-10.tar.gz 18aa4b2f73d1b30370991bb4929f49ba19f4c2f87d9710c0fe9de423c818f1ee https://github.com/openjdk/jdk/archive/refs/tags/jdk-10+46.tar.gz
jdk-11.tar.gz 918a42d31544c5e7f70182c6ee76c95b1f042f914c375b814b64144cc8611adb https://github.com/openjdk/jdk11u/archive/refs/tags/jdk-11.0.32.1-ga.tar.gz
jdk-12.tar.gz b55b8ae3f39497cb59f85886caee9fa5e13d2b450f87d0bd2ca0100127fbe9d6 https://github.com/openjdk/jdk/archive/refs/tags/jdk-12+33.tar.gz
jdk-13.tar.gz 81445a3490ef911c4e74bc0dd0621c108506abdaea71cb191943f14b58c6de38 https://github.com/openjdk/jdk/archive/refs/tags/jdk-13+33.tar.gz
jdk-14.tar.gz 9f0bc01006ae5d52394da5e4615752daf10c9417b69f9142e0e8de94cef517e0 https://github.com/openjdk/jdk/archive/refs/tags/jdk-14+36.tar.gz
jdk-15.tar.gz aeae8245ee779fc99e1421f1fe7f26f83f6d46cc132549559300093aaeb57cea https://github.com/openjdk/jdk/archive/refs/tags/jdk-15+36.tar.gz
jdk-16.tar.gz 18916fc27b9695c01fa2519fd4c0693517647c043b5a2f84d9686c4a84ea6064 https://github.com/openjdk/jdk/archive/refs/tags/jdk-16+36.tar.gz
jdk-17.tar.gz 8e5f18f6f75a759fc9584c3c2f8c44a5737692f3ea348cc1f9e63704b9dd81ee https://github.com/openjdk/jdk17u/archive/refs/tags/jdk-17.0.20.1-ga.tar.gz
jdk-18.tar.gz 899a89bdb1279f6c49ad8b2118bd1af1b35e30f1dd2807f460366ad50873f134 https://github.com/openjdk/jdk/archive/refs/tags/jdk-18+37.tar.gz
jdk-19.tar.gz 5306038c2c72235f1ff78262868431b621537d3d80d1e2752ec8c4167196eb38 https://github.com/openjdk/jdk/archive/refs/tags/jdk-19+36.tar.gz
jdk-20.tar.gz 44cbb53d72f6f6bfe3c8cf56fe195a03116276c5d491f39c952134cadbd45708 https://github.com/openjdk/jdk/archive/refs/tags/jdk-20+36.tar.gz
jdk-21.tar.gz 9c719670e7be6080a46ebeb1223a375bd53818ba7c5ae11f11a02907b593775f https://github.com/openjdk/jdk21u/archive/refs/tags/jdk-21.0.12.1-ga.tar.gz
SOURCES
mv -f "$lock" sources.sha256
mv -f "$upstream_lock" upstream.sha256
touch source-cache-v2
printf '\nSource directory: %s\n' "$(pwd -P)"
