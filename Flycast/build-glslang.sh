#!/bin/bash
# Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
set -eu
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
base="${FLYCAST_VK:-$SRCROOT/vk}"
if [[ "$PLATFORM_NAME" == macosx ]]; then
    python3 "$SRCROOT/moltenvk.py" "$(dirname "$base")"
    system=Darwin
    target="$MACOSX_DEPLOYMENT_TARGET"
    mkdir -p "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
    cp "$base/FlycastDependencies.txt" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/"
fi
prefix="$base/$PLATFORM_NAME"
cmake -S "$base/glslang-15.4.0" -B "$prefix/build" -G "Unix Makefiles" \
    -DCMAKE_SYSTEM_NAME="$system" -DCMAKE_OSX_SYSROOT="$SDKROOT" \
    -DCMAKE_OSX_ARCHITECTURES="${ARCHS// /;}" -DCMAKE_OSX_DEPLOYMENT_TARGET="$target" \
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_BUILD_TYPE=Release \
    -DENABLE_GLSLANG_BINARIES=OFF -DENABLE_OPT=OFF -DENABLE_HLSL=OFF \
    -DGLSLANG_TESTS=OFF -DGLSLANG_ENABLE_INSTALL=ON
cmake --build "$prefix/build" --parallel 6 --target install
