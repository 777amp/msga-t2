#!/usr/bin/env bash
# Raspberry Pi 4B (BCM2711 / Cortex-A72 / aarch64) static release:
# a fully static musl binary tuned with -O3 -mcpu=cortex-a72, ThinLTO,
# ARM64 NEON gfx/stb, ChaCha20-first mbedTLS, and NEON-accelerated libwebp
# → dist/msga-rpi4-arm64 (+ .manifest, + .debug).
#
# Built natively on aarch64 Linux (e.g. GitHub Actions ubuntu-24.04-arm)
# inside an Alpine 3.23 container with clang + lld.
#
# Usage:
#   scripts/release-rpi4-static.sh [--skip-tests] [--rebuild-image]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${PROJECT_ROOT}/dist"
OUTPUT_NAME="msga-rpi4-arm64"
NPROC="${NPROC:-$(nproc)}"
SKIP_TESTS=0
REBUILD_IMAGE=0

for arg in "$@"; do
    case "$arg" in
        --skip-tests) SKIP_TESTS=1 ;;
        --rebuild-image) REBUILD_IMAGE=1 ;;
        *) echo "error: unknown argument: $arg" >&2; exit 2 ;;
    esac
done

command -v docker >/dev/null 2>&1 || {
    echo "error: docker is required" >&2
    exit 1
}

read -r -d '' DOCKERFILE <<'DOCKERFILE' || true
FROM alpine:3.23

RUN apk add --no-cache \
    build-base clang lld cmake ninja meson python3 pkgconf linux-headers curl xz bison \
    procps-ng git \
    libxcb-dev libxdmcp-dev xcb-proto \
    xcb-util-cursor-dev xcb-util-image-dev xcb-util-renderutil-dev \
    libxkbcommon-dev \
    wayland-dev wayland-protocols libffi-dev \
    expat-dev expat-static

ENV CC=clang CXX=clang++ \
    CFLAGS="-O3 -mcpu=cortex-a72 -ffunction-sections -fdata-sections" \
    CXXFLAGS="-O3 -mcpu=cortex-a72 -ffunction-sections -fdata-sections"
WORKDIR /src-build

RUN curl -fL https://xorg.freedesktop.org/archive/individual/lib/libXau-1.0.11.tar.gz | tar xz && \
    cd libXau-1.0.11 && ./configure --prefix=/usr --disable-shared --enable-static && \
    make -j"$(nproc)" install && cd .. && rm -rf libXau-1.0.11

RUN curl -fL https://xcb.freedesktop.org/dist/libxcb-1.17.0.tar.xz | tar xJ && \
    cd libxcb-1.17.0 && ./configure --prefix=/usr --disable-shared --enable-static \
        --disable-devel-docs --without-doxygen && \
    make -j"$(nproc)" install && cd .. && rm -rf libxcb-1.17.0

RUN curl -fL https://github.com/xkbcommon/libxkbcommon/archive/refs/tags/xkbcommon-1.12.2.tar.gz | tar xz && \
    mv libxkbcommon-xkbcommon-1.12.2 libxkbcommon-1.12.2 && cd libxkbcommon-1.12.2 && \
    meson setup build --prefix=/usr --libdir=lib --default-library=static --buildtype=release \
        -Denable-x11=true -Denable-wayland=false -Denable-docs=false -Denable-tools=false \
        -Denable-xkbregistry=false -Denable-bash-completion=false && \
    ninja -C build install && cd .. && rm -rf libxkbcommon-1.12.2

RUN curl -fL https://xcb.freedesktop.org/dist/xcb-util-0.4.1.tar.gz | tar xz && \
    cd xcb-util-0.4.1 && ./configure --prefix=/usr --disable-shared --enable-static && \
    make -j"$(nproc)" install && cd .. && rm -rf xcb-util-0.4.1 && \
    sed -i 's/^Requires: xcb xcb-shm$/Requires: xcb xcb-shm\nRequires.private: xcb-util/' \
        /usr/lib/pkgconfig/xcb-image.pc && grep -q 'Requires.private: xcb-util' /usr/lib/pkgconfig/xcb-image.pc

RUN curl -fL https://dbus.freedesktop.org/releases/dbus/dbus-1.14.10.tar.xz | tar xJ && \
    cd dbus-1.14.10 && \
    ./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
        --disable-shared --enable-static --without-x --with-xml=expat \
        --disable-doxygen-docs --disable-xml-docs --disable-tests --disable-asserts \
        --disable-systemd --disable-selinux --disable-libaudit && \
    make -j"$(nproc)" install && cd .. && rm -rf dbus-1.14.10

RUN curl -fL https://gitlab.freedesktop.org/wayland/wayland/-/releases/1.24.0/downloads/wayland-1.24.0.tar.xz | tar xJ && \
    cd wayland-1.24.0 && \
    meson setup build --prefix=/usr --libdir=lib --default-library=static --buildtype=release \
        -Dtests=false -Ddocumentation=false -Ddtd_validation=false -Dscanner=true -Dlibraries=true && \
    ninja -C build install && cd .. && rm -rf wayland-1.24.0 && \
    ! readelf -SW /usr/lib/libwayland-client.a | grep -q gnu.lto

# Static NEON-accelerated libwebp + libwebpdemux for still and animated WebP
RUN curl -fL https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.5.0.tar.gz | tar xz && \
    cd libwebp-1.5.0 && \
    cmake -B build -G Ninja \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr \
        -DCMAKE_INSTALL_LIBDIR=lib \
        -DBUILD_SHARED_LIBS=OFF \
        -DWEBP_ENABLE_SIMD=ON \
        -DWEBP_BUILD_ANIM_UTILS=OFF \
        -DWEBP_BUILD_CWEBP=OFF \
        -DWEBP_BUILD_DWEBP=OFF \
        -DWEBP_BUILD_GIF2WEBP=OFF \
        -DWEBP_BUILD_IMG2WEBP=OFF \
        -DWEBP_BUILD_VWEBP=OFF \
        -DWEBP_BUILD_WEBPINFO=OFF \
        -DWEBP_BUILD_LIBWEBPMUX=OFF \
        -DWEBP_BUILD_WEBPMUX=OFF \
        -DWEBP_BUILD_EXTRAS=OFF && \
    cmake --build build -j"$(nproc)" && \
    cmake --install build && \
    cd .. && rm -rf libwebp-1.5.0

WORKDIR /
DOCKERFILE

IMAGE="msga-rpi4-static-builder:$(printf '%s' "$DOCKERFILE" | sha256sum | cut -c1-12)"
if [[ $REBUILD_IMAGE -eq 1 ]]; then
    docker image rm -f "$IMAGE" >/dev/null 2>&1 || true
fi
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "Building the RPi4 static builder image ${IMAGE}..."
    printf '%s\n' "$DOCKERFILE" | docker build --tag "$IMAGE" -
fi

CONFIGURE="-G Ninja -DCMAKE_BUILD_TYPE=Release -DMSGA_RPI4=ON -DMSGA_STATIC=ON -DMSGA_GFX_WEBP=ON -DMSGA_DEMO=OFF"
CONFIGURE+=" -DCMAKE_C_FLAGS=-g -DCMAKE_CXX_FLAGS=-g -DMSGA_LINK_STRIP=OFF -DMSGA_SIZE_MAP=OFF"

for dir in build-rpi4-static build-rpi4-static-tests; do
    mkdir -p "${PROJECT_ROOT}/${dir}"
    if [[ "$(cat "${PROJECT_ROOT}/${dir}/.builder-image" 2>/dev/null)" != "$IMAGE" ]]; then
        rm -f "${PROJECT_ROOT}/${dir}/CMakeCache.txt"
        echo "$IMAGE" >"${PROJECT_ROOT}/${dir}/.builder-image"
    fi
done

docker run --rm \
    --user "$(id -u):$(id -g)" \
    --env HOME=/tmp \
    --volume "${PROJECT_ROOT}:/src:ro" \
    --volume "${PROJECT_ROOT}/build-rpi4-static:/build" \
    --volume "${PROJECT_ROOT}/build-rpi4-static-tests:/build-tests" \
    --volume /usr/share/fonts:/usr/share/fonts:ro \
    "$IMAGE" sh -euc "
        if [ ${SKIP_TESTS} -eq 0 ]; then
            echo 'Running the test suite (RPi4 static, musl aarch64)...'
            cmake -S /src -B /build-tests ${CONFIGURE} -DMSGA_BUILD_TESTS=ON >/dev/null
            cmake --build /build-tests --parallel ${NPROC}
            ctest --test-dir /build-tests --output-on-failure -j ${NPROC}
        fi
        echo 'Building msga (RPi4 static, Cortex-A72 + NEON + ThinLTO + WebP)...'
        cmake -S /src -B /build ${CONFIGURE} -DMSGA_BUILD_TESTS=OFF
        cmake --build /build --target msga --parallel ${NPROC}
    "

BIN="${PROJECT_ROOT}/build-rpi4-static/msga"

if readelf -lW "$BIN" | grep -q 'INTERP' || readelf -dW "$BIN" | grep -q 'NEEDED'; then
    echo "error: ${BIN} is not fully static:" >&2
    readelf -dW "$BIN" | grep NEEDED >&2 || true
    exit 1
fi
STACK_MEMSZ=$(( $(readelf -lW "$BIN" | awk '/GNU_STACK/ { print $6 }' | grep . || echo 0) ))
if [[ "$STACK_MEMSZ" -lt 8388608 ]]; then
    echo "error: PT_GNU_STACK size is ${STACK_MEMSZ} (< 8 MiB)" >&2
    exit 1
fi
if ! readelf -hW "$BIN" | grep -q 'AArch64'; then
    echo "error: ${BIN} is not an AArch64 binary" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
OUT="${OUT_DIR}/${OUTPUT_NAME}"
rm -f "$OUT" "${OUT}.debug"
objcopy --only-keep-debug "$BIN" "${OUT}.debug"
objcopy --strip-all --add-gnu-debuglink="${OUT}.debug" "$BIN" "$OUT"
chmod 755 "$OUT"

smoke() {
    local name="$1"
    shift
    local home log rc=0
    home="$(mktemp -d)"
    log="$(mktemp)"
    mkdir -p "${home}/run"
    chmod 700 "${home}/run"
    env -u DBUS_SESSION_BUS_ADDRESS HOME="$home" XDG_RUNTIME_DIR="${home}/run" \
        XDG_CONFIG_HOME="${home}/.config" \
        XDG_DATA_HOME="${home}/.local/share" XDG_CACHE_HOME="${home}/.cache" "$@" >"$log" 2>&1 || rc=$?
    if [[ $rc -eq 124 ]]; then
        echo "Smoke launch (${name}): OK, still running after 6 s."
    else
        echo "error: smoke launch (${name}) exited with ${rc}:" >&2
        sed 's/^/    /' "$log" >&2
        rm -rf "$home" "$log"
        exit 1
    fi
    rm -rf "$home" "$log"
}

if command -v xvfb-run >/dev/null 2>&1; then
    smoke "X11, Xvfb" env -u WAYLAND_DISPLAY xvfb-run -a timeout --kill-after=3 6 "$OUT"
else
    echo "warning: no xvfb-run — X11 smoke launch skipped." >&2
fi

MSGA_VERSION="$(grep -m1 'MSGA_VERSION' "${PROJECT_ROOT}/version.cmake" | grep -oE '[0-9]+')"
printf '{"version":%s,"updatedAt":"%s","sha256":"%s"}\n' "$MSGA_VERSION" \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(sha256sum "$OUT" | cut -d' ' -f1)" \
    >"${OUT}.manifest"

echo ""
echo "RPi4 static release: ${OUT} (version ${MSGA_VERSION})"
ls -lh "$OUT" "${OUT}.manifest" "${OUT}.debug"
file "$OUT"
