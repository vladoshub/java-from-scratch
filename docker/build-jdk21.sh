#!/bin/sh
# Experimental native OpenJDK bootstrap for the i686-musl live-bootstrap rootfs.
# This script only reads local sources. The compiler comes from live-bootstrap.
set -eu

usage() {
    echo "Usage: $0 SOURCE_DIR [BUILD_DIR]"
    echo "Optional: JOBS=2 STOP_AFTER=7 (jikes, seed, 7 through 21)"
}
die() { printf '%s\n' "$*" >&2; exit 1; }

# Used by the downloader. Preserve the upstream archive layout and attributes,
# while dropping precompiled code before preparing the offline source cache.
if [ "${1-}" = --prepare-source ]; then
    [ "$#" -eq 4 ] || die 'Usage: --prepare-source ARCHIVE INPUT OUTPUT'
    exec python3 - "$2" "$3" "$4" <<'PYTHON'
import gzip
import io
import pathlib
import sys
import tarfile
import zipfile

archive_name, input_path, output_path = sys.argv[1:]
compiled_suffixes = {
    ".a", ".aar", ".apk", ".bc", ".class", ".dex", ".dll", ".dylib",
    ".exe", ".gch", ".jimage", ".jmod", ".lib", ".o", ".obj", ".pyc",
    ".pyo", ".so",
}
binary_magic = (
    b"\x7fELF", b"\xca\xfe\xba\xbe", b"!<arch>\n", b"!<thin>\n",
    b"\x00asm", b"dex\n", b"BC\xc0\xde", b"\xfe\xed\xfa\xce",
    b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe",
)
zip_suffixes = {".jar", ".war", ".zip"}
removed = []


def compiled_name(member_name):
    path = pathlib.PurePosixPath(member_name)
    return path.suffix.lower() in compiled_suffixes or ".so." in path.name


def keep(member_name, stream):
    if compiled_name(member_name) or stream.read(8).startswith(binary_magic):
        removed.append(member_name)
        return False

    stream.seek(0)
    if pathlib.PurePosixPath(member_name).suffix.lower() in zip_suffixes:
        # Keep source-only archives and archives containing ordinary data.
        try:
            with zipfile.ZipFile(io.BytesIO(stream.read())) as archive:
                if any(compiled_name(name) or pathlib.PurePosixPath(name).suffix.lower()
                       in zip_suffixes for name in archive.namelist()):
                    removed.append(member_name)
                    return False
                for entry in archive.infolist():
                    if not entry.is_dir():
                        with archive.open(entry) as content:
                            if content.read(8).startswith(binary_magic):
                                removed.append(member_name)
                                return False
        except zipfile.BadZipFile:
            removed.append(member_name)
            return False
        finally:
            stream.seek(0)

    return True


def write_tar(destination, mode):
    with tarfile.open(input_path, "r:*") as upstream, tarfile.open(
        fileobj=destination, mode=mode, format=tarfile.PAX_FORMAT
    ) as clean:
        for member in upstream:
            path = pathlib.PurePosixPath(member.name)
            if path.is_absolute() or ".." in path.parts:
                raise ValueError(f"Unsafe archive member: {member.name}")
            if member.isfile():
                with upstream.extractfile(member) as content:
                    if keep(member.name, content):
                        clean.addfile(member, content)
            elif member.isdir() or member.issym() or member.islnk():
                if not compiled_name(member.name) and not compiled_name(member.linkname):
                    clean.addfile(member)
                else:
                    removed.append(member.name)
            else:
                raise ValueError(f"Unsupported archive member: {member.name}")


if archive_name.endswith(".zip"):
    with zipfile.ZipFile(input_path) as upstream, zipfile.ZipFile(output_path, "w") as clean:
        for member in upstream.infolist():
            path = pathlib.PurePosixPath(member.filename)
            if path.is_absolute() or ".." in path.parts:
                raise ValueError(f"Unsafe archive member: {member.filename}")
            with upstream.open(member) as content:
                if member.is_dir() or keep(member.filename, content):
                    clean.writestr(member, content.read())
elif archive_name.endswith(".tar.gz"):
    with open(output_path, "wb") as file, gzip.GzipFile(
        filename="", mode="wb", fileobj=file, mtime=0
    ) as destination:
        write_tar(destination, "w")
elif archive_name.endswith((".tar.bz2", ".tar.xz")):
    with open(output_path, "wb") as destination:
        write_tar(destination, "w:bz2" if archive_name.endswith(".bz2") else "w:xz")
else:
    raise ValueError(f"Unknown source archive: {archive_name}")

if removed:
    print(f"{archive_name}: excluded {len(removed)} precompiled files or archives")
PYTHON
fi

if [ "${1-}" = --help ]; then usage; exit 0; fi
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then usage >&2; exit 2; fi
sources=$(cd "$1" && pwd -P) || die "Cannot open the source directory: $1"
mkdir -p "${2:-./jdk21-build}"
work=$(cd "${2:-./jdk21-build}" && pwd -P) || die "Cannot open build directory"
case "$work:$sources" in *[[:space:]]*) die 'Use paths without whitespace.' ;; esac

jobs=${JOBS:-2}
case "$jobs" in ''|*[!0-9]*|0) die 'JOBS must be a positive integer.' ;; esac
stop=${STOP_AFTER:-21}
case "$stop" in jikes|seed|7|8|9|10|11|12|13|14|15|16|17|18|19|20|21) ;; *) die 'Invalid STOP_AFTER.' ;; esac

export LC_ALL=C TZ=UTC
unset JAVA_HOME JDK_HOME ANT_HOME CLASSPATH JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS
unset MAKEFLAGS MFLAGS CONFIG_SITE CFLAGS CPPFLAGS CXXFLAGS LDFLAGS LD_PRELOAD
for tool in bash gcc g++ make autoconf autoreconf automake libtoolize pkg-config \
    perl python3 tar patch sha256sum gawk grep sed sort xz bzip2 gzip readelf; do
    command -v "$tool" >/dev/null || die "Missing live-bootstrap tool: $tool"
done
target=$(gcc -dumpmachine)
case "$(uname -m):$target" in
    i[3456]86:i[3456]86-*-linux-musl|x86_64:x86_64-*-linux-musl) ;;
    *) die "Expected a native x86 musl toolchain, found $(uname -m):$target." ;;
esac
gcc --version | sed -n '1p'
[ -f "$sources/source-cache-v2" ] || die 'Refresh the source cache with the current downloader.'
[ -s "$sources/sources.sha256" ] || die 'Run download-jdk21-sources.sh first.'
(cd "$sources"; sha256sum -c --strict --quiet sources.sha256) || die 'Source integrity check failed.'

mkdir -p "$work"/logs "$work"/stamps "$work"/src "$work"/stage "$work"/home "$work"/no-download
build_signature() {
    {
        if [ -n "${2-}" ] || [ -n "${3-}" ]; then
            awk -v file="${2-}" -v jdk_limit="${3:-21}" '
                $2 == file { next }
                $2 ~ /^jdk-(1[2-9]|2[01])[.]tar[.]gz$/ && substr($2, 5, 2) + 0 > jdk_limit { next }
                { print }
            ' "$sources/sources.sha256" | sha256sum
        else
            sha256sum < "$sources/sources.sha256"
        fi
        printf '%s  -\n' "$1"
        gcc -v 2>&1
    } | sha256sum
}
recipe=$(sha256sum < "$0" | cut -d ' ' -f 1)
signature=$(build_signature "$recipe")
previous_signature=
if [ -f "$work/stamps/build-id" ]; then
    previous_signature=$(cat "$work/stamps/build-id")
fi
if [ "$previous_signature" != "$signature" ]; then
    if [ -f "$work/stamps/build-id" ]; then
        # Appending later JDK sources leaves the inputs of earlier stages unchanged.
        compatible_recipe=no
        for source_limit in 11 12 13 14 15 16 17 18 19 20; do
            if [ "$previous_signature" = "$(build_signature "$recipe" "" "$source_limit")" ]; then
                compatible_recipe=yes
                break
            fi
        done
        # These earlier recipes all stopped their source lock at JDK 11.
        if [ "$compatible_recipe" = no ]; then
            for previous_recipe in \
                bf95fcea738356c2582e2bb8d02037b042e7c8b4d1a15154ebd37e346a21d73e \
                4d5c094b7dda7fe73b924d292567e319ab5ee1cb7d8df7ba643655daa8378b53; do
                if [ "$previous_signature" = "$(build_signature "$previous_recipe" "" 11)" ]; then
                    compatible_recipe=yes
                    break
                fi
            done
        fi
        # Older recipes did not include LibXrandr.
        if [ "$compatible_recipe" = no ]; then
            for previous_recipe in \
                4132a8753b4d3ce95cc848903ccaf9130b595fb03e2e365842ce74a8f5468b7a \
                c7d5048d1d777ac598dc14a4b5b6089bc295de5f3ac89cc1763c53abd53dbac4 \
                e2dd572252299c6cf8fded60785db22bca240f4a8b02bc69ca22d07c4278310a \
                c1d3ec743916a99b01bd2eb4aadd06a76646d9c25cc23668723408496877645f \
                fc4bf4e3e86cc04287620ebc33c553a8723d6a08640a10fa9563e57db5e725e0 \
                33aa269b0c71d23543a1c31f300e5a0cf9f625c07b1efe5733d871066594ed4d \
                eb0e6790a59d032312f073b4ca5b1f179e2cbca9214e302b4694b0c3a461edb4; do
                if [ "$previous_signature" = "$(build_signature "$previous_recipe" libXrandr-1.5.4.tar.xz 11)" ]; then
                    compatible_recipe=yes
                    break
                fi
            done
        fi
        [ "$compatible_recipe" = yes ] ||
            die 'The recipe, source lock, or compiler changed. Use a fresh build directory.'
        printf '%s\n' 'Keeping build outputs from the previous Docker recipe.'
    fi
    signature_file=$(mktemp "$work/stamps/build-id.XXXXXX")
    printf '%s\n' "$signature" > "$signature_file"
    mv -f "$signature_file" "$work/stamps/build-id"
fi

prefix="$work/native"
export HOME="$work/home"
export PATH="$work/no-download:$prefix/bin:/usr/bin:/bin"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig:$prefix/share/pkgconfig"
export CPATH="$prefix/include"
export LIBRARY_PATH="$prefix/lib"
export LD_LIBRARY_PATH="$prefix/lib"
export CC=gcc CXX=g++
source_epoch=1234567890

# Catch accidental fetches made by package recipes. For isolation at OS level,
# the script also works with networking disabled or with a network namespace.
for downloader in curl wget git hg svn ftp fetch; do
    printf '%s\n' '#!/bin/sh' 'echo "Network fetch attempted during the offline build" >&2' 'exit 1' > "$work/no-download/$downloader"
    chmod +x "$work/no-download/$downloader"
done
for java_tool in java javac jar javadoc javah javap jlink; do
    printf '%s\n' '#!/bin/sh' 'echo "An undeclared Java tool was requested" >&2' 'exit 1' > "$work/no-download/$java_tool"
    chmod +x "$work/no-download/$java_tool"
done

stage() {
    name=$1
    shift
    if [ -f "$work/stamps/$name" ]; then printf 'Already built: %s\n' "$name"; return; fi
    log="$work/logs/$name.log"
    printf 'Building %-18s %s\n' "$name" "$log"
    (
        set -e
        "$@"
    ) >"$log" 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || :; exit 130' INT
    trap 'kill "$pid" 2>/dev/null || :; exit 143' TERM
    if ! wait "$pid"; then
        tail -n 55 "$log" >&2
        grep -m 12 -E '(^|[[:space:]])(error:|fatal error:|undefined reference to)' "$log" >&2 || :
        die "Stage $name failed. Full log: $log"
    fi
    trap - INT TERM
    touch "$work/stamps/$name"
}

# Each retry gets a fresh copy. Do not copy upstream precompiled Java
# classes, native objects or packages into the build inputs.
unpack() {
    archive=$1
    tree=$2
    [ -f "$sources/$archive" ] || die "Missing source: $archive"
    rm -rf -- "$work/src/$tree"
    mkdir -p "$work/src/$tree"
    tar -xf "$sources/$archive" --strip-components=1 -C "$work/src/$tree"
    cd "$work/src/$tree"
    prune_compiled_inputs .
}

prune_compiled_inputs() {
    python3 - "$1" <<'PY'
import os
import pathlib
import sys
import zipfile

compiled_suffixes = {
    ".a", ".apk", ".bc", ".class", ".dex", ".dll", ".dylib", ".exe",
    ".jimage", ".jmod", ".lib", ".o", ".obj", ".pyc", ".pyo", ".so",
}
binary_magic = (
    b"\x7fELF", b"\xca\xfe\xba\xbe", b"!<arch>\n", b"!<thin>\n",
    b"\x00asm", b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf",
    b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe",
)
for directory, _, filenames in os.walk(sys.argv[1]):
    for name in filenames:
        path = pathlib.Path(directory) / name
        if path.is_symlink() or not path.is_file():
            continue
        suffix = path.suffix.lower()
        if suffix in compiled_suffixes or ".so." in name:
            path.unlink()
            continue
        with path.open("rb") as source:
            magic = source.read(8)
        if magic.startswith(binary_magic):
            path.unlink()
        elif suffix in {".jar", ".zip", ".war", ".aar"}:
            # Drop fixture archives with executable code. Allow non-code
            # resources and source-only ZIP files to remain.
            try:
                with zipfile.ZipFile(path) as archive:
                    contains_code = any(
                        pathlib.PurePosixPath(member).suffix.lower()
                        in compiled_suffixes | {".jar", ".war", ".aar"}
                        for member in archive.namelist()
                    )
            except zipfile.BadZipFile:
                contains_code = True
            if contains_code:
                path.unlink()
PY
}

run_autoconf_package() {
    source_file=$1
    label=$2
    shift 2
    unpack "$source_file" "$label"
    ./configure --prefix="$prefix" --libdir="$prefix/lib" "$@"
    make -j "$jobs"
    make install
}

build_jikes() {
    unpack jikes-1.22.tar.bz2 jikes
    sed -i -E 's/(Symbol(Set|Map)::primes)\[[^]]*\]/\1[]/' src/set.cpp
    CXXFLAGS='-O2 -std=gnu++98' ./configure --prefix="$prefix"
    make -j "$jobs"
    make install
    "$prefix/bin/jikes" -version
}

build_native() {
    old_cflags='-O2 -std=gnu11 -fcommon -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=implicit-int -Wno-error=int-conversion'
    export CFLAGS="$old_cflags"
    unpack zip30.tar.gz zip
    # Info-ZIP also invokes CC in feature probes that omit CFLAGS.
    make -f unix/Makefile -j "$jobs" generic CC="gcc $old_cflags"
    install -Dm755 zip "$prefix/bin/zip"
    unpack unzip60.tar.gz unzip
    make -f unix/Makefile -j "$jobs" generic CC="gcc $old_cflags"
    install -Dm755 unzip "$prefix/bin/unzip"
    run_autoconf_package fastjar-0.98.tar.gz fastjar
    if ! command -v cpio >/dev/null 2>&1; then
        run_autoconf_package cpio-2.15.tar.bz2 cpio
    fi
    run_autoconf_package libffi-3.4.8.tar.gz libffi --disable-docs
    run_autoconf_package expat-2.7.3.tar.xz expat --without-docbook
    run_autoconf_package freetype-2.13.3.tar.xz freetype \
        --without-bzip2 --without-png --without-harfbuzz --without-brotli
    run_autoconf_package fontconfig-2.15.0.tar.xz fontconfig --disable-docs --disable-nls
    run_autoconf_package alsa-lib-1.2.13.tar.bz2 alsa --disable-python --disable-ucm
    run_autoconf_package cups-2.4.11-source.tar.gz cups --without-tls \
        --disable-avahi --disable-dbus --disable-gssapi --disable-gnutls \
        --disable-libpaper --disable-pam --disable-systemd
    run_autoconf_package libxml2-2.13.8.tar.xz libxml2 --without-python --without-lzma
    run_autoconf_package libxslt-1.1.43.tar.xz libxslt --without-python --without-crypto
    run_autoconf_package util-macros-1.20.2.tar.xz util-macros
    run_autoconf_package xorgproto-2024.1.tar.xz xorgproto --enable-legacy
    run_autoconf_package xtrans-1.5.2.tar.xz xtrans
    run_autoconf_package libXau-1.0.11.tar.xz libXau
    run_autoconf_package libXdmcp-1.1.5.tar.xz libXdmcp
    run_autoconf_package xcb-proto-1.17.0.tar.xz xcb-proto
    run_autoconf_package libpthread-stubs-0.5.tar.xz libpthread-stubs
    # The host Python must keep the Expat it was built against.
    cat > "$work/host-python" <<'SH'
#!/bin/sh
unset LD_LIBRARY_PATH
exec python3 "$@"
SH
    chmod +x "$work/host-python"
    run_autoconf_package libxcb-1.17.0.tar.xz libxcb --disable-doxygen PYTHON="$work/host-python"
    run_autoconf_package libX11-1.8.10.tar.xz libX11 --disable-specs
    run_autoconf_package libXext-1.3.6.tar.xz libXext --disable-specs
    run_autoconf_package libXrender-0.9.12.tar.xz libXrender
    run_autoconf_package libXfixes-6.0.1.tar.xz libXfixes
    run_autoconf_package libXi-1.8.2.tar.xz libXi --disable-specs
    run_autoconf_package libXtst-1.2.5.tar.xz libXtst --disable-specs
    run_autoconf_package libICE-1.1.1.tar.xz libICE --disable-specs
    run_autoconf_package libSM-1.2.5.tar.xz libSM --without-libuuid --disable-specs
    run_autoconf_package libXt-1.3.1.tar.xz libXt --disable-specs
    run_autoconf_package libXinerama-1.1.5.tar.xz libXinerama
    run_autoconf_package libXcomposite-0.4.6.tar.xz libXcomposite
    run_autoconf_package jpegsrc.v9e.tar.gz libjpeg
    run_autoconf_package libpng-1.6.50.tar.xz libpng
    run_autoconf_package lcms2-2.16.tar.gz lcms2
    unpack giflib-5.2.2.tar.gz giflib
    # Build only the library and header. The GIF command-line tools are unused.
    gif_sources='dgif_lib.c egif_lib.c gifalloc.c gif_err.c gif_font.c gif_hash.c openbsd-reallocarray.c'
    gcc -shared -fPIC -Wl,-soname,libgif.so.7 -o "$prefix/lib/libgif.so.7" $gif_sources
    ln -sfn libgif.so.7 "$prefix/lib/libgif.so"
    install -m644 gif_lib.h "$prefix/include/gif_lib.h"
}

classpath_flags() {
    ./configure --prefix="$classpath_home" \
        --disable-Werror --disable-gmp --disable-gtk-peer --disable-gconf-peer \
        --disable-plugin --disable-dssi --disable-alsa --disable-gjdoc "$@"
    make -j "$jobs" JAVAC_MEM_OPT='-J-Xms128M -J-Xmx640M'
    make install
    make install-data
}

jamvm_build() {
    jamvm_version=$1
    jamvm_home=$2
    classpath_home=$3
    compiler=$4
    unpack "jamvm-$jamvm_version.tar.gz" "jamvm-$jamvm_version"
    if [ "$jamvm_version" = 2.0.0 ]; then
        patch -p1 < "$sources/jamvm-2.0.0-disable-branch-patching.patch"
        patch -p1 < "$sources/jamvm-2.0.0-opcode-guard.patch"
    fi
    # Use the x87 control-word instructions on x86, independent of libc.
    case "$target" in
        x86_64-*) init=src/os/linux/x86_64/init.c ;;
        *) init=src/os/linux/i386/init.c ;;
    esac
    if [ -f "$init" ] && grep -q '<fpu_control.h>' "$init"; then
        sed -i '/#include <fpu_control.h>/c\typedef unsigned short fpu_control_t;\n#define _FPU_GETCW(c) __asm__ volatile ("fnstcw %0" : "=m" (c))\n#define _FPU_SETCW(c) __asm__ volatile ("fldcw %0" : : "m" (c))\n#define _FPU_EXTENDED 0x300\n#define _FPU_DOUBLE 0x200' "$init"
    fi
    rm -f lib/classes.zip src/classlib/gnuclasspath/lib/classes.zip
    JAVAC="$compiler" ZIP="$prefix/bin/zip" ./configure --prefix="$jamvm_home" \
        --with-classpath-install-dir="$classpath_home" --disable-int-caching \
        --enable-runtime-reloc-checks --enable-ffi
    make -j "$jobs"
    make install
    mkdir -p "$jamvm_home/lib"
    ln -sfn "$classpath_home/share/classpath/glibj.zip" "$jamvm_home/lib/rt.jar"
    "$jamvm_home/bin/jamvm" -version
}

make_ecj_wrapper() {
    wrapper=$1
    vm=$2
    classpath_home=$3
    ecj=$4
    default_level=$5
    mkdir -p "$(dirname "$wrapper")"
    cat > "$wrapper" <<EOF
#!/bin/bash
set -eu
vm_args=()
compiler_args=()
boot=()
source_level=(-source $default_level)
target_level=(-target $default_level)
for arg in "\$@"; do
    case "\$arg" in
        -J*) vm_args+=("\${arg#-J}") ;;
        -bootclasspath) boot_option=yes; compiler_args+=("\$arg") ;;
        -source) source_level=(); compiler_args+=("\$arg") ;;
        -target) target_level=(); compiler_args+=("\$arg") ;;
        *) compiler_args+=("\$arg") ;;
    esac
done
if [[ \${boot_option:-no} = no ]]; then
    boot=(-bootclasspath '$classpath_home/share/classpath/glibj.zip:$classpath_home/share/classpath/tools.zip')
fi
exec '$vm' -Xnocompact -Xnoinlining "\${vm_args[@]}" \\
    -classpath '$ecj':"\${CLASSPATH:-.}" org.eclipse.jdt.internal.compiler.batch.Main \\
    "\${boot[@]}" "\${source_level[@]}" "\${target_level[@]}" -nowarn "\${compiler_args[@]}"
EOF
    chmod +x "$wrapper"
}

compile_ecj() {
    ecj_version=$1
    compiler=$2
    ecj_classpath=$3
    ecj_output=$4
    ecj_src="$work/src/ecj-$ecj_version"
    rm -rf -- "$ecj_src"
    mkdir -p "$ecj_src"
    unzip -q "$sources/ecj-$ecj_version-src.zip" -d "$ecj_src"
    cd "$ecj_src"
    prune_compiled_inputs .
    if [ "$ecj_version" = 4.2.1 ]; then
        find org -name '*.java' -exec sed -i 's/@Override//g' {} +
        rm -rf org/eclipse/jdt/internal/antadapter
        rm -f org/eclipse/jdt/core/JDTCompilerAdapter.java
    fi
    find org -name '*.java' | sort > sources.list
    [ -s sources.list ]
    CLASSPATH="$ecj_classpath" "$compiler" -d . @sources.list
    export_manifest='Manifest-Version: 1.0
Main-Class: org.eclipse.jdt.internal.compiler.batch.Main'
    printf '%s\n\n' "$export_manifest" > manifest
    fastjar cfm "$ecj_output" manifest org
}

build_seed() {
    export CFLAGS='-O2 -std=gnu11 -fcommon -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=implicit-int -Wno-error=int-conversion'
    base="$work/stage"
    cp93="$base/classpath93"
    cp99="$base/classpath99"
    cpdev="$base/classpath-devel"
    vm1="$base/jamvm1"
    vm2="$base/jamvm2"
    seed="$base/seed"
    mkdir -p "$seed/bin" "$seed/jre/lib" "$base/ant" "$base/wrappers"
    unpack classpath-0.93.tar.gz classpath93
    patch -p1 < "$sources/classpath-miscompilation.patch"
    classpath_home="$cp93"
    classpath_flags JAVAC="$prefix/bin/jikes"
    jamvm_build 1.5.1 "$vm1" "$cp93" "$prefix/bin/jikes"
    cat > "$base/wrappers/java1" <<EOF
#!/bin/sh
exec '$vm1/bin/jamvm' -Xnocompact -Xnoinlining "\$@"
EOF
    chmod +x "$base/wrappers/java1"

    unpack ant-1.8.4.tar.bz2 ant
    touch "$HOME/.ant.properties"
    sed -i 's/depends="jars,test-jar"/depends="jars"/g' build.xml
    JAVA_HOME="$vm1" JAVACMD="$base/wrappers/java1" JAVAC="$prefix/bin/jikes" \
        CLASSPATH="$vm1/lib/rt.jar" ANT_OPTS=-Dbuild.compiler=jikes \
        BOOTJAVAC_OPTS=-nowarn bash bootstrap.sh "-Ddist.dir=$base/ant"
    compile_ecj 3.2.2 "$prefix/bin/jikes" "$vm1/lib/rt.jar:$base/ant/lib/ant.jar" "$base/ecj3.jar"
    make_ecj_wrapper "$base/wrappers/javac3" "$vm1/bin/jamvm" "$cp93" "$base/ecj3.jar" 1.5

    unpack classpath-0.99.tar.gz classpath99
    classpath_home="$cp99"
    classpath_flags --with-ecj-jar="$base/ecj3.jar" \
        JAVAC="$base/wrappers/javac3" JAVA="$base/wrappers/java1" \
        GCJ_JAVAC_TRUE=no ac_cv_prog_java_works=yes
    cat > "$base/wrappers/javah" <<EOF
#!/bin/sh
exec '$base/wrappers/java1' -classpath '$cp99/share/classpath/tools.zip' \\
    gnu.classpath.tools.javah.Main "\$@"
EOF
    chmod +x "$base/wrappers/javah"

    unpack classpath-devel.tar.gz classpath-devel
    find java -name '*.java' -exec sed -i 's/@Override//g' {} +
    autoreconf -vif -I /usr/share/gettext/m4
    classpath_home="$cpdev"
    PATH="$base/wrappers:$PATH" classpath_flags --with-ecj-jar="$base/ecj3.jar" \
        JAVAC="$base/wrappers/javac3" JAVA="$base/wrappers/java1" \
        GCJ_JAVAC_TRUE=no ac_cv_prog_java_works=yes
    jamvm_build 2.0.0 "$vm2" "$cpdev" "$base/wrappers/javac3"
    make_ecj_wrapper "$base/wrappers/javac3-final" "$vm2/bin/jamvm" "$cpdev" "$base/ecj3.jar" 1.5
    compile_ecj 4.2.1 "$base/wrappers/javac3-final" "$vm2/lib/rt.jar:$base/ant/lib/ant.jar" "$base/ecj4.jar"
    make_ecj_wrapper "$seed/bin/javac" "$vm2/bin/jamvm" "$cpdev" "$base/ecj4.jar" 1.6
    cat > "$seed/bin/java" <<EOF
#!/bin/sh
exec '$vm2/bin/jamvm' -Xnocompact -Xnoinlining "\$@"
EOF
    chmod +x "$seed/bin/java"
    ln -sfn "$vm2/lib/rt.jar" "$seed/jre/lib/rt.jar"
    # Classpath's installed tools were configured with JamVM 1. Use 2.0
    # with the matching Classpath at the first IcedTea build instead.
    for entry in javah rmic native2ascii; do
        type=Main
        if [ "$entry" = native2ascii ]; then type=Native2ASCII; fi
        cat > "$seed/bin/$entry" <<EOF
#!/bin/sh
exec '$seed/bin/java' -classpath '$cpdev/share/classpath/tools.zip' \\
    'gnu.classpath.tools.$entry.$type' "\$@"
EOF
        chmod +x "$seed/bin/$entry"
    done
    cat > "$seed/bin/jar" <<EOF
#!/bin/sh
exec '$seed/bin/java' -classpath '$cpdev/share/classpath/tools.zip' \\
    gnu.classpath.tools.jar.Main "\$@"
EOF
    chmod +x "$seed/bin/jar"
    "$seed/bin/java" -version
    "$seed/bin/javac" -version
}

currency_patch() {
    find "$1" -name GenerateCurrencyData.java -exec sed -i \
        '/throw new RuntimeException("time is more than 10 years from present/d' {} +
}

make_legacy_musl_headers() {
    compatibility_dir="$work/musl-compat"
    mkdir -p "$compatibility_dir/gnu" "$compatibility_dir/bits"
    cat > "$compatibility_dir/gnu/libc-version.h" <<'HEADER'
#pragma once
#define gnu_get_libc_version() "musl"
#define gnu_get_libc_release() "stable"
HEADER
    cat > "$compatibility_dir/fpu_control.h" <<'HEADER'
#pragma once
typedef unsigned short fpu_control_t;
#define _FPU_GETCW(c) __asm__ volatile ("fnstcw %0" : "=m" (c))
#define _FPU_SETCW(c) __asm__ volatile ("fldcw %0" : : "m" (c))
#define _FPU_EXTENDED 0x300
#define _FPU_DOUBLE 0x200
HEADER
    printf '%s\n' '#include <sys/ioctl.h>' > "$compatibility_dir/bits/ioctls.h"
    export CPATH="$compatibility_dir:$CPATH"
}

copy_jdk() {
    image=$1
    destination=$2
    [ -x "$image/bin/java" ] && [ -x "$image/bin/javac" ] ||
        die "No JDK image at $image"
    "$image/bin/java" -version
    "$image/bin/javac" -version
    rm -rf -- "$destination"
    mkdir -p "$destination"
    cp -a "$image/." "$destination/"
}

build_icedtea() {
    major=$1
    release=$2
    prior=$3
    make_legacy_musl_headers
    icedtea_dir="$work/src/icedtea-$major"
    resume=no
    if [ "$major" = 7 ] && [ -f "$icedtea_dir/Makefile" ] &&
        [ -f "$icedtea_dir/stamps/patch-boot.stamp" ] &&
        [ -s "$icedtea_dir/openjdk.build-boot/lib/classlist" ]; then
        resume=yes
        cd "$icedtea_dir"
        printf '%s\n' 'Resuming the configured JDK 7 build.'
    else
        if [ "$major" = 7 ]; then packing=bz2; main=gz; else packing=xz; main=xz; fi
        unpack "icedtea-$release.tar.$main" "icedtea-$major"
        mkdir openjdk.src
        tar -xf "$sources/openjdk-$release.tar.$packing" --strip-components=1 -C openjdk.src
        parts='corba hotspot jaxp jaxws jdk langtools'
        if [ "$major" = 8 ]; then parts="$parts nashorn"; fi
        for part in $parts; do
            mkdir -p "openjdk.src/$part"
            tar -xf "$sources/$part-$release.tar.$packing" --strip-components=1 -C "openjdk.src/$part"
        done
        prune_compiled_inputs openjdk.src
        currency_patch openjdk.src
    fi
    export DISTRIBUTION_PATCHES=
    if [ "$major" = 8 ]; then
        # OpenJDK 8's patches depend on the Alpine order recorded by the downloader.
        set --
        while read -r checksum patch_file; do
            case "$patch_file" in iced8-*.patch) set -- "$@" "$sources/$patch_file" ;; esac
        done < "$sources/sources.sha256"
    else
        set -- "$sources"/iced"$major"-*.patch
    fi
    for local_patch do
        patch_name=${local_patch##*/}
        patch_name=${patch_name#iced?-}
        case "$patch_name" in
            icedtea-*)
                if [ "$resume" = no ]; then cp "$local_patch" "patches/$patch_name"; fi
                DISTRIBUTION_PATCHES="$DISTRIBUTION_PATCHES patches/$patch_name" ;;
            *) if [ "$resume" = no ]; then patch -p1 < "$local_patch"; fi ;;
        esac
    done
    export PATH="$prior/bin:$work/stage/ant/bin:$PATH"
    export JAVA_HOME="$prior"
    export CFLAGS='-O1 -D_LARGEFILE64_SOURCE -std=gnu11 -fcommon -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=implicit-int -Wno-error=int-conversion'
    export CXXFLAGS='-O2 -D_LARGEFILE64_SOURCE -fcommon -std=gnu++98 -fno-delete-null-pointer-checks -fno-lifetime-dse -fwrapv'
    export EXTRA_CPP_FLAGS="$CXXFLAGS"
    export EXTRA_CFLAGS="$CFLAGS"
    if [ "$resume" = no ]; then
        if [ "$major" = 7 ]; then
            (cd openjdk.src/hotspot; patch --fuzz=2 -p1 < "$sources/icedtea-7-hotspot-pointer-comparison.patch")
            sed -i '/fpu_control.h/d' openjdk.src/hotspot/src/os/linux/vm/os_linux.cpp
            sed -i -e '1i#define _GNU_SOURCE' -e 's/strcmp(v, QUOTEMACRO/strverscmp(v, QUOTEMACRO/g' \
                openjdk.src/jdk/make/tools/freetypecheck/freetypecheck.c
            sed -i '/^[[:space:]]*free(family);$/{N;s/\n\([[:space:]]*\)free(family);/\n\1free(fullname);/;P;D;}' \
                openjdk.src/jdk/src/solaris/native/sun/awt/fontpath.c
            sed -i 's/const char \* const \*parentPathv;/extern const char * const *parentPathv;/' \
                openjdk.src/jdk/src/solaris/native/java/lang/childproc.h
            printf '\nconst char * const *parentPathv;\n' >> openjdk.src/jdk/src/solaris/native/java/lang/childproc.c
            set -- --enable-zero --enable-bootstrap --disable-compile-against-syscalls "--with-ecj=$prior/bin/javac" \
                "--with-java=$prior/bin/java" "--with-jar=$prior/bin/jar"
        else
            # OpenJDK runs the boot JDK's AWT tools during a headless build.
            sed -i 's|LD_LIBRARY_PATH=""|LD_LIBRARY_PATH="$(NATIVE_LIBRARY_PATH)"|' Makefile.am
            set -- --enable-zero --disable-bootstrap --disable-jfr --disable-precompiled-headers
        fi
        if [ -f autogen.sh ]; then autoreconf -fi; fi
        bash ./configure --prefix="$work/stage/jdk-$major" \
            --disable-downloading --disable-docs --disable-tests --without-rhino \
            --disable-system-gio --disable-system-gtk --disable-system-gconf \
            --disable-system-pcsc --disable-system-sctp --disable-system-kerberos \
            --disable-nss \
            --with-openjdk-src-dir=./openjdk.src "--with-jdk-home=$prior" \
            "--with-parallel-jobs=$jobs" "$@"
    fi

    if [ "$major" = 7 ]; then
        # GNU make exports command-line UNZIP. Info-ZIP reads it as arguments.
        cat > "$prefix/bin/unzip-for-make" <<'SH'
#!/bin/sh
unset UNZIP UNZIPOPT
exec "$(dirname -- "$0")/unzip" "$@"
SH
        chmod +x "$prefix/bin/unzip-for-make"
        make SHELL=/bin/bash stamps/icedtea-boot.stamp BUILD_HEADLESS_ONLY=yes DISABLE_HOTSPOT_OS_VERSION_CHECK=1 \
            MAX_VM_MEMORY=1024 MIN_VM_MEMORY=128 \
            ALT_OPENWIN_HOME="$prefix" \
            ZIPEXE="$prefix/bin/zip" UNZIP="$prefix/bin/unzip-for-make" \
            ALSA_INCLUDE="$prefix/include/alsa/version.h" ALSA_LIBRARY="$prefix/lib/libasound.so" \
            USE_PRECOMPILED_HEADER=0 ALT_CUPS_HEADERS_PATH="$prefix/include" \
            ALT_FREETYPE_HEADERS_PATH="$prefix/include/freetype2" ALT_FREETYPE_LIB_PATH="$prefix/lib"
        image=openjdk.build-boot/j2sdk-image
    else
        make SHELL=/bin/bash NATIVE_LIBRARY_PATH="$prefix/lib" \
            BUILD_HEADLESS_ONLY=yes DISABLE_HOTSPOT_OS_VERSION_CHECK=1 \
            USE_PRECOMPILED_HEADER=0 ALT_CUPS_HEADERS_PATH="$prefix/include" \
            ALT_FREETYPE_HEADERS_PATH="$prefix/include/freetype2" ALT_FREETYPE_LIB_PATH="$prefix/lib"
        image=openjdk.build/images/j2sdk-image
    fi
    if [ ! -x "$image/bin/javac" ] && [ "$major" = 8 ]; then image=openjdk.build/j2sdk-image; fi
    copy_jdk "$image" "$work/stage/jdk-$major"
}

build_openjdk() {
    major=$1
    prior="$work/stage/jdk-$((major - 1))"
    [ -x "$prior/bin/javac" ] || die "Missing locally built boot JDK: $prior"
    unpack "jdk-$major.tar.gz" "jdk-$major"
    export PATH="$prior/bin:$PATH" JAVA_HOME="$prior" SOURCE_DATE_EPOCH="$source_epoch"
    unset CLASSPATH
    currency_patch .
    cflags='-std=gnu11 -D_GNU_SOURCE -D_LARGEFILE64_SOURCE -fcommon -fwrapv -fno-strict-aliasing -Wno-error=implicit-function-declaration -Wno-error=incompatible-pointer-types -Wno-error=implicit-int -Wno-error=int-conversion'
    cxxflags='-D_GNU_SOURCE -D_LARGEFILE64_SOURCE -fwrapv -fno-delete-null-pointer-checks -fno-strict-aliasing'
    if [ "$major" -le 15 ]; then
        # Older HotSpot trees predate upstream musl support. Backport the
        # libc-detection and JNI fixes needed by their headless Zero VM.
        make_legacy_musl_headers
        cflags="$cflags -DHAS_GLIBC_GETHOSTBY_R=1"
        cxxflags="$cxxflags -DHAS_GLIBC_GETHOSTBY_R=1"
        python3 - <<'PY'
from pathlib import Path
import re
for path in Path(".").rglob("*"):
    if not path.is_file() or path.suffix not in {".c", ".cpp", ".hpp", ".h"}:
        continue
    if path.name not in {"os_linux.cpp", "os_linux_zero.cpp", "linux_close.c",
                         "PlainSocketImpl.c", "PlainDatagramSocketImpl.c",
                         "virtualspace.cpp", "lcm.cpp", "childproc.h", "childproc.c",
                         "globalDefinitions_gcc.hpp", "NativeThread.c",
                         "java_md_solinux.c",
                         "nativeCallStack.hpp", "nativeCallStack.cpp"}:
        continue
    source = path.read_text(errors="surrogateescape")
    patched = re.sub(r"(?m)^\s*#\s*include\s+[<\"]sys/sysctl\.h[>\"]",
                     "#include <linux/sysctl.h>", source)
    patched = re.sub(r"^.*#\s*error\s+.*glibc too old.*$", "", patched, flags=re.MULTILINE)
    patched = re.sub(r"(\w*base\(\)) > 0\)", r"\1 != NULL)", patched)
    patched = patched.replace("if (p < 0)", "if (p == NULL)")
    patched = patched.replace("static const NativeCallStack EMPTY_STACK;",
                              "static NativeCallStack EMPTY_STACK;")
    patched = patched.replace("const NativeCallStack NativeCallStack::EMPTY_STACK",
                              "NativeCallStack NativeCallStack::EMPTY_STACK")
    patched = re.sub(r"^static int sigWakeup\s*=\s*\(__SIGRTMAX - 2\);$",
                     "#define sigWakeup (SIGRTMAX - 2)", patched, flags=re.MULTILINE)
    if path.name == "java_md_solinux.c":
        # Backport the musl launcher fix from JDK-8247589. Reuse its
        # existing re-exec path, which already checks the new path prefix.
        anchor = "RequiresSetenv(const char *jvmpath) {\n"
        patched = patched.replace(anchor, anchor + '''
#if defined(__linux__) && !defined(__GLIBC__)
    return getgid() == getegid() && getuid() == geteuid();
#endif
''', 1)
    if path.name == "NativeThread.c":
        # Match the signal already used by the patched Linux socket close.
        patched = patched.replace(
            "#define INTERRUPT_SIGNAL (__SIGRTMAX - 2)",
            "#define INTERRUPT_SIGNAL (SIGRTMAX - 2)")
    if path.name == "globalDefinitions_gcc.hpp":
        # The C99 isnan macro accepts float and double on musl.
        # Keep the separate Solaris definitions intact.
        patched = patched.replace(
            "#elif defined(LINUX) || defined(_ALLBSD_SOURCE)\n"
            "inline int g_isnan(float  f) { return isnanf(f); }",
            "#elif defined(LINUX) || defined(_ALLBSD_SOURCE)\n"
            "inline int g_isnan(float  f) { return isnan(f); }")
    if path.name == "os_linux.cpp" and "dlvsym(" in patched and "static void *dlvsym(" not in patched:
        # Backport the OpenJDK musl port's unversioned symbol lookup.
        anchor = "#define ALL_64_BITS CONST64(0xFFFFFFFFFFFFFFFF)\n"
        patched = patched.replace(anchor, anchor + '''
#ifndef __GLIBC__
static void *dlvsym(void *handle, const char *symbol, const char *) {
  return dlsym(handle, symbol);
}
#endif
''', 1)
    if path.name == "os_linux.cpp" and "os::Linux::set_glibc_version(str);" in patched:
        # Older HotSpot probes glibc's pthread and allocator version strings.
        # musl does not provide either confstr entry.
        begin = patched.find("size_t n = confstr(_CS_GNU_LIBC_VERSION")
        tail = re.search(r"(?:os::)?Linux::set_libpthread_version\(str\);",
                         patched[max(begin, 0):])
        if begin >= 0 and tail:
            end = begin + tail.end()
            patched = (patched[:begin] + 'os::Linux::set_glibc_version("musl");\n'
                       '  os::Linux::set_libpthread_version("NPTL");' + patched[end:])
    if path.name == "childproc.h" and re.search(r"^const char \* const \*parentPathv;", patched, re.M):
        companion = path.with_suffix(".c")
        if companion.exists():
            patched = patched.replace("const char * const *parentPathv;",
                                      "extern const char * const *parentPathv;")
            with companion.open("a") as out:
                out.write("\nconst char * const *parentPathv;\n")
    if patched != source:
        path.write_text(patched, errors="surrogateescape")
PY
    fi
    if [ "$major" -le 10 ]; then
        cxxflags="$cxxflags -std=gnu++98"
        # JDK-8237879: GNU Make 4.3 and newer need the include to exist
        # before parsing it. JDK 11 already has this fix.
        patch --forward --batch --fuzz=0 -p1 <<'OPENJDK_MAKE_43_PATCH'
# HG changeset patch
# User ihse
# Date 1580378910 -3600
# Node ID 0a3f080b7f94e194efd98e45a11ac847d5b3291a
# Parent  f6ebf6148ff0ca648ea0574469091d481dd965d0
8237879: make 4.3 breaks build
Reviewed-by: erikj, tbell

diff -r f6ebf6148ff0 -r 0a3f080b7f94 make/common/MakeBase.gmk
--- a/make/common/MakeBase.gmk	Mon Feb 03 09:39:39 2020 +0100
+++ b/make/common/MakeBase.gmk	Thu Jan 30 11:08:30 2020 +0100
@@ -1036,15 +1036,16 @@
 # Param 2 - (optional) name of file to store value in
 DependOnVariableHelper = \
     $(strip \
-        $(eval -include $(call DependOnVariableFileName, $1, $2)) \
+        $(eval $1_filename := $(call DependOnVariableFileName, $1, $2)) \
+        $(if $(wildcard $($1_filename)), $(eval include $($1_filename))) \
         $(if $(call equals, $(strip $($1)), $(strip $($1_old))),,\
-          $(call MakeDir, $(dir $(call DependOnVariableFileName, $1, $2))) \
+          $(call MakeDir, $(dir $($1_filename))) \
           $(if $(findstring $(LOG_LEVEL), trace), \
               $(info NewVariable $1: >$(strip $($1))<) \
               $(info OldVariable $1: >$(strip $($1_old))<)) \
           $(call WriteFile, $1_old:=$(call DoubleDollar,$(call EscapeHash,$($1))), \
-              $(call DependOnVariableFileName, $1, $2))) \
-        $(call DependOnVariableFileName, $1, $2) \
+              $($1_filename))) \
+        $($1_filename) \
     )
 
 # Main macro
OPENJDK_MAKE_43_PATCH
    fi
    make_boot=$(command -v make)
    if [ "$major" -eq 9 ]; then
        # JDK 9's two comparable-pointer errors match this Guix patch. The
        # port above may have already applied the same substitutions.
        if patch --dry-run -f -p1 < "$sources/openjdk-9-pointer-comparison.patch" >/dev/null 2>&1; then
            patch -p1 < "$sources/openjdk-9-pointer-comparison.patch"
        fi
    fi

    set -- "--with-boot-jdk=$prior" --with-jvm-variants=zero --enable-headless-only \
        --with-debug-level=release --with-native-debug-symbols=none \
        --disable-warnings-as-errors --disable-precompiled-headers \
        "--with-jobs=$jobs" "--with-extra-cflags=$cflags" "--with-extra-cxxflags=$cxxflags" \
        "--with-extra-ldflags=-Wl,--undefined-version -L$prefix/lib" \
        --with-zlib=system "--with-cups=$prefix" \
        "--with-alsa=$prefix" "--with-libffi=$prefix" \
        "--x-includes=$prefix/include" "--x-libraries=$prefix/lib"

    if [ "$major" -ge 11 ]; then
        set -- "$@" --with-freetype=system \
            "--with-freetype-include=$prefix/include/freetype2" "--with-freetype-lib=$prefix/lib"
    else
        set -- "$@" "--with-freetype=$prefix"
    fi

    settings=$(bash configure --help)
    for option in --disable-generate-classlist --disable-hotspot-gtest --disable-javac-server; do
        if printf '%s\n' "$settings" | grep -q -- "$option"; then set -- "$@" "$option"; fi
    done
    MAKE="$make_boot" bash configure "$@"
    "$make_boot" images
    for image in build/*/images/jdk; do
        if [ -x "$image/bin/javac" ]; then
            copy_jdk "$image" "$work/stage/jdk-$major"
            return
        fi
    done
    die "JDK $major did not produce an image."
}

stage jikes build_jikes
[ "$stop" != jikes ] || exit 0
stage native build_native
stage seed build_seed
[ "$stop" != seed ] || exit 0
stage jdk-7 build_icedtea 7 2.6.14 "$work/stage/seed"
[ "$stop" != 7 ] || exit 0
stage jdk-8 build_icedtea 8 3.18.0 "$work/stage/jdk-7"
[ "$stop" != 8 ] || exit 0
major=9
while [ "$major" -le "$stop" ]; do
    if [ "$major" -eq 11 ]; then
        stage libxrandr run_autoconf_package libXrandr-1.5.4.tar.xz libXrandr
    fi
    stage "jdk-$major" build_openjdk "$major"
    major=$((major + 1))
done

jdk="$work/stage/jdk-$stop"
smoke=$(mktemp -d "$work/smoke.XXXXXX")
trap 'rm -rf -- "$smoke"' EXIT
cat > "$smoke/Smoke.java" <<'JAVA'
class Smoke {
    public static void main(String[] args) {
        System.out.println(Runtime.version().major());
    }
}
JAVA
"$jdk/bin/javac" -d "$smoke" "$smoke/Smoke.java"
[ "$("$jdk/bin/java" -cp "$smoke" Smoke)" = "$stop" ] || die 'Smoke test reported the wrong JDK version.'
printf '\nJDK %s: %s\n' "$stop" "$jdk"
