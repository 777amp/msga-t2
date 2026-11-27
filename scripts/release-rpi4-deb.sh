#!/usr/bin/env bash
# Raspberry Pi 4B (BCM2711 / Cortex-A72 / aarch64) Debian package (.deb):
# built inside Debian Bookworm (glibc 2.36) so it runs on both Raspberry Pi OS
# Bookworm (Debian 12) and Raspberry Pi OS Trixie (Debian 13)+.
#
# Output: dist/msga_<version>_arm64.deb
#
# Usage:
#   scripts/release-rpi4-deb.sh [--skip-tests] [--rebuild-image]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUT_DIR="${PROJECT_ROOT}/dist"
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
FROM debian:bookworm

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -q && apt-get install -y -q --no-install-recommends \
    ca-certificates curl git python3 pkgconf cmake ninja-build dpkg-dev fakeroot \
    clang-16 lld-16 llvm-16 \
    libxkbcommon-dev libxkbcommon-x11-dev \
    libwayland-dev wayland-protocols \
    libxcb1-dev libxcb-xkb-dev libxcb-shm0-dev libxcb-randr0-dev \
    libxcb-cursor-dev libxcb-xfixes0-dev libxcb-xinput-dev libxcb-xtest0-dev \
    libdbus-1-dev libwebp-dev \
    fonts-dejavu-core fonts-liberation2 fonts-noto-core fonts-noto-color-emoji && \
    rm -rf /var/lib/apt/lists/* && \
    ln -sf /usr/bin/clang-16 /usr/local/bin/clang && \
    ln -sf /usr/bin/clang++-16 /usr/local/bin/clang++ && \
    ln -sf /usr/bin/ld.lld-16 /usr/local/bin/ld.lld && \
    ln -sf /usr/bin/llvm-strip-16 /usr/local/bin/llvm-strip

# Bookworm ships wayland-protocols 1.31; cursor-shape-v1.xml arrived in 1.32.
# Pure XML build-time protocol definitions (no runtime dependency).
RUN curl -fL https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/1.41/downloads/wayland-protocols-1.41.tar.xz | tar xJ -C /tmp && \
    cp -r /tmp/wayland-protocols-1.41/stable /tmp/wayland-protocols-1.41/staging /tmp/wayland-protocols-1.41/unstable /usr/share/wayland-protocols/ && \
    rm -rf /tmp/wayland-protocols-1.41

ENV CC=clang CXX=clang++
WORKDIR /
DOCKERFILE

IMAGE="msga-rpi4-deb-builder:$(printf '%s' "$DOCKERFILE" | sha256sum | cut -c1-12)"
if [[ $REBUILD_IMAGE -eq 1 ]]; then
    docker image rm -f "$IMAGE" >/dev/null 2>&1 || true
fi
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    echo "Building the RPi4 Debian Bookworm builder image ${IMAGE}..."
    printf '%s\n' "$DOCKERFILE" | docker build --tag "$IMAGE" -
fi

MSGA_VERSION="$(grep -m1 'MSGA_VERSION' "${PROJECT_ROOT}/version.cmake" | grep -oE '[0-9]+')"
DEB_NAME="msga_${MSGA_VERSION}_arm64.deb"

CONFIGURE="-G Ninja -DCMAKE_BUILD_TYPE=Release -DMSGA_RPI4=ON -DMSGA_STATIC=OFF"
CONFIGURE+=" -DMSGA_BUNDLED_FONT_LIBS=ON -DMSGA_GFX_WEBP=ON"
CONFIGURE+=" -DMSGA_SELF_UPDATE=OFF -DMSGA_INSTALL_LAUNCHER=OFF -DMSGA_DEMO=OFF -DMSGA_SIZE_MAP=OFF"

for dir in build-rpi4-deb build-rpi4-deb-tests; do
    mkdir -p "${PROJECT_ROOT}/${dir}"
    if [[ "$(cat "${PROJECT_ROOT}/${dir}/.builder-image" 2>/dev/null)" != "$IMAGE" ]]; then
        rm -f "${PROJECT_ROOT}/${dir}/CMakeCache.txt"
        echo "$IMAGE" >"${PROJECT_ROOT}/${dir}/.builder-image"
    fi
done
mkdir -p "$OUT_DIR"

docker run --rm \
    --user "$(id -u):$(id -g)" \
    --env HOME=/tmp \
    --volume "${PROJECT_ROOT}:/src:ro" \
    --volume "${PROJECT_ROOT}/build-rpi4-deb:/build" \
    --volume "${PROJECT_ROOT}/build-rpi4-deb-tests:/build-tests" \
    --volume "${OUT_DIR}:/out" \
    "$IMAGE" sh -euc "
        if [ ${SKIP_TESTS} -eq 0 ]; then
            echo 'Running the test suite (Debian Bookworm arm64)...'
            cmake -S /src -B /build-tests ${CONFIGURE} -DMSGA_BUILD_TESTS=ON >/dev/null
            cmake --build /build-tests --parallel ${NPROC}
            ctest --test-dir /build-tests --output-on-failure -j ${NPROC}
        fi
        echo 'Building msga for Raspberry Pi OS (.deb, Cortex-A72 + NEON + ThinLTO + WebP)...'
        cmake -S /src -B /build ${CONFIGURE} -DMSGA_BUILD_TESTS=OFF
        cmake --build /build --target msga --parallel ${NPROC}

        PKG=/tmp/pkg
        rm -rf \"\$PKG\"
        mkdir -p \"\$PKG/DEBIAN\" \
                 \"\$PKG/usr/bin\" \
                 \"\$PKG/usr/share/applications\" \
                 \"\$PKG/usr/share/icons/hicolor/scalable/apps\" \
                 \"\$PKG/usr/share/icons/hicolor/256x256/apps\"

        install -m 755 /build/msga \"\$PKG/usr/bin/msga\"
        install -m 644 /src/gfx/icon.svg \"\$PKG/usr/share/icons/hicolor/scalable/apps/msga.svg\"
        install -m 644 /src/gfx/icon_256.png \"\$PKG/usr/share/icons/hicolor/256x256/apps/msga.png\"

        cat >\"\$PKG/usr/share/applications/msga.desktop\" <<'EOF'
[Desktop Entry]
Type=Application
Name=msga
Comment=Fast native Slack client optimized for Raspberry Pi 4B
Exec=/usr/bin/msga %U
Icon=msga
Terminal=false
Categories=Network;InstantMessaging;Chat;
StartupWMClass=msga
EOF

        # Auto-compute exact runtime shared library dependencies via dpkg-shlibdeps
        mkdir -p /tmp/shlib/debian
        cat >/tmp/shlib/debian/control <<'EOF'
Source: msga
Section: net
Priority: optional
Maintainer: msga-t2 <noreply@github.com>

Package: msga
Architecture: arm64
Description: Native Slack client optimized for Raspberry Pi 4B
EOF
        DEPS=\$(cd /tmp/shlib && dpkg-shlibdeps -O \"\$PKG/usr/bin/msga\" | sed 's/^shlibs:Depends=//')
        INSTALLED_KB=\$(du -sk \"\$PKG/usr\" | awk '{print \$1}')

        cat >\"\$PKG/DEBIAN/control\" <<EOF
Package: msga
Version: ${MSGA_VERSION}
Section: net
Priority: optional
Architecture: arm64
Installed-Size: \${INSTALLED_KB}
Depends: \${DEPS}
Maintainer: msga-t2 <noreply@github.com>
Description: Make Slack Great Again (Raspberry Pi 4B optimized)
 Fast native C++20 Slack and Claude Code client with no Electron.
 Compiled specifically for Raspberry Pi 4B (ARM Cortex-A72, NEON SIMD,
 ThinLTO, ChaCha20-first TLS, WebP).
EOF

        fakeroot dpkg-deb --build --root-owner-group \"\$PKG\" \"/out/${DEB_NAME}\"
    "

DEB_PATH="${OUT_DIR}/${DEB_NAME}"
echo ""
echo "RPi4 Debian package: ${DEB_PATH}"
ls -lh "$DEB_PATH"
dpkg-deb -I "$DEB_PATH" || true
