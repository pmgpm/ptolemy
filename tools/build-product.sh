#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
cd "$(dirname "$0")/.."
if [ -n "${PT_PRODUCT_ENGINE:-}" ]; then python3 tools/check-product-engine.py "$PT_PRODUCT_ENGINE"; fi
# Start from an empty bundle, so a build without private inputs never keeps an earlier epicycle/ROM/Tools
# and codesign never meets a stale file's extended attributes.
rm -rf build/Ptolemy.app
mkdir -p build/product/modules build/Ptolemy.app/Contents/MacOS build/Ptolemy.app/Contents/Resources
# About Ptolemy and its puzzle: Objective-C shared with the engine and Ptolemy Tools (guest/agent/about.h).
clang -x objective-c -fobjc-arc -O2 -Wall -Wextra -Werror -target arm64-apple-macos15 -c guest/agent/about.h -o build/product/about.o
swiftc -swift-version 5 -target arm64-apple-macos15 -O -module-cache-path "$PWD/build/product/modules" \
    product/InstallCore.swift product/Launcher.swift product/PtolemyApp.swift product/SelfTest.swift product/Snapshot.swift \
    product/main.swift build/product/about.o \
    -framework AppKit -framework CryptoKit -framework IOKit -framework DiskArbitration \
    -o build/Ptolemy.app/Contents/MacOS/Ptolemy
# The private network between machines (src/lan_switch.c): an unprivileged switch the engines join.
clang -std=c11 -D_DARWIN_C_SOURCE -O2 -Wall -Wextra -Werror -target arm64-apple-macos15 -Iinclude src/lan_switch.c \
    src/net_user.c src/platform.c -pthread -o build/Ptolemy.app/Contents/Resources/ptolemy-lan
cp product/Info.plist build/Ptolemy.app/Contents/Info.plist
# The build's label in the launcher's title ("dev8", "rc1"), when given.
if [ -n "${PT_PRODUCT_LABEL:-}" ]; then plutil -replace PtolemyBuildLabel -string "$PT_PRODUCT_LABEL" build/Ptolemy.app/Contents/Info.plist; fi
icons=assets   # the icon and launcher art: assets/ in the repository
if test -f "$icons/app-icon-macos-1024.png"; then
    tmp=$(mktemp -d)
    set="$tmp/Ptolemy.iconset"
    mkdir -p "$set"
    for s in 16 32 128 256 512; do
        sips -z $s $s "$icons/app-icon-macos-1024.png" --out "$set/icon_${s}x${s}.png" >/dev/null
        sips -z $((s*2)) $((s*2)) "$icons/app-icon-macos-1024.png" --out "$set/icon_${s}x${s}@2x.png" >/dev/null
    done
    iconutil -c icns "$set" -o build/Ptolemy.app/Contents/Resources/Ptolemy.icns
    rm -rf "$tmp"
fi
# The pane's brushed metal (assets/launcher-art.py) and the systems' emblems (from the Ptolemy design kit).
for f in launcher-metal.jpg guest-tiger.png guest-leopard.png guest-panther.png guest-jaguar.png guest-puma.png guest-cheetah.png guest-mac-os-9.png; do
    if test -f "$icons/$f"; then cp -X "$icons/$f" build/Ptolemy.app/Contents/Resources/; fi
done
# Private build inputs only; release packets contain no firmware, guest binary or image.
if [ -n "${PT_PRODUCT_ENGINE:-}" ]; then cp -X "$PT_PRODUCT_ENGINE" build/Ptolemy.app/Contents/Resources/ptolemy-engine; fi
if [ -n "${PT_PRODUCT_ROM:-}" ]; then cp -X "$PT_PRODUCT_ROM" build/Ptolemy.app/Contents/Resources/openbios-ppc; fi
if [ -n "${PT_PRODUCT_TOOLS:-}" ]; then cp -X "$PT_PRODUCT_TOOLS" build/Ptolemy.app/Contents/Resources/PtolemyTools.dmg; fi
if [ -n "${PT_PRODUCT_TOOLS_LEGACY:-}" ]; then cp -X "$PT_PRODUCT_TOOLS_LEGACY" build/Ptolemy.app/Contents/Resources/PtolemyTools-legacy.dmg; fi
if [ -n "${PT_PRODUCT_TOOLS_CLASSIC:-}" ]; then
    cp -X "$PT_PRODUCT_TOOLS_CLASSIC" build/Ptolemy.app/Contents/Resources/PtolemyToolsClassic.rsrc
    cp -X "${PT_PRODUCT_V5_OPENBIOS:?Set the V5 board firmware path}" build/Ptolemy.app/Contents/Resources/openbios-ppc-v5
    python3 tools/pack-3dfx-classic.py "${PT_PRODUCT_V5_CD:?Set the Macintosh Voodoo 5 CD path}" \
        build/Ptolemy.app/Contents/Resources/3dfx-drivers.plist
fi
# The program store's seed (renderer.mm): the system's own Optics programs, compiled in the background at the first start.
if [ -n "${PT_PRODUCT_SEED:-}" ]; then cp -X "$PT_PRODUCT_SEED" build/Ptolemy.app/Contents/Resources/optics-programs.bin; fi
codesign --force --sign - build/Ptolemy.app
if [ "${1:-}" = --test ]; then build/Ptolemy.app/Contents/MacOS/Ptolemy --self-test; fi
# --snapshot DIR: the launcher's states as PNG files, drawn off screen (product/Snapshot.swift).
if [ "${1:-}" = --snapshot ]; then build/Ptolemy.app/Contents/MacOS/Ptolemy --snapshot "${2:-build/product/snapshots}"; fi
