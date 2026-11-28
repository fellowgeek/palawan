#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

xcrun swift build -c release
bin="$(xcrun swift build -c release --show-bin-path)"
mkdir -p dist
staging="$(mktemp -d "$project/dist/.package.XXXXXX")"
trap 'rm -rf "$staging"' EXIT
app="$staging/Palawan.app"
cli="$staging/cli"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources" "$cli"

install -m 755 "$bin/Palawan" "$app/Contents/MacOS/Palawan"
install -m 755 "$bin/palawan-cli" "$cli/palawan-cli"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
install -m 644 LICENSE "$resources/LICENSE"
install -m 644 LICENSE "$cli/LICENSE"
install -m 644 ASSETS.md "$resources/AssetCredits.md"
install -m 644 ASSETS.md "$cli/AssetCredits.md"

icons=Packaging/Assets.xcassets/AppIcon.appiconset
iconset="$staging/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    install -m 644 "$icons/icon_${size}.png" "$iconset/icon_${size}x${size}.png"
    install -m 644 "$icons/icon_$((size * 2)).png" "$iconset/icon_${size}x${size}@2x.png"
done
iconutil -c icns -o "$resources/AppIcon.icns" "$iconset"

# Assemble the two SwiftPM bundles explicitly so old optional assets never leak from a build cache.
for module in CoastCore CoastRenderer; do
    bundle="Palawan_${module}.bundle"
    content="$cli/$bundle/Contents"
    mkdir -p "$content/Resources"
    install -m 644 "$bin/$bundle/Contents/Info.plist" "$content/Info.plist"
done
core="$cli/Palawan_CoastCore.bundle/Contents/Resources"
renderer="$cli/Palawan_CoastRenderer.bundle/Contents/Resources"
install -m 644 Sources/CoastCore/Resources/* "$core"
install -m 644 Sources/CoastRenderer/Shaders/Coast.metal "$renderer"
mkdir -p "$renderer/Materials"
install -m 644 Sources/CoastRenderer/Materials/* "$renderer/Materials"
if xcrun -sdk macosx metal -v >/dev/null 2>&1; then
    xcrun -sdk macosx metal -std=metal3.0 -mmacosx-version-min=13.0 -c "$renderer/Coast.metal" -o "$staging/Coast.air"
    xcrun -sdk macosx metallib "$staging/Coast.air" -o "$renderer/Coast.metallib"
fi
cp -R "$cli"/*.bundle "$resources/"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$cli/palawan-cli"
codesign --force --sign - "$app"
codesign --verify --strict "$cli/palawan-cli"
codesign --verify --strict "$app"
ln -s cli/palawan-cli "$staging/palawan-cli"

for product in Palawan.app cli palawan-cli; do
    if [[ -e "dist/$product" || -L "dist/$product" ]]; then
        mv "dist/$product" "$staging/previous-$product"
    fi
    if ! mv "$staging/$product" "dist/$product"; then
        if [[ -e "$staging/previous-$product" || -L "$staging/previous-$product" ]]; then
            mv "$staging/previous-$product" "dist/$product"
        fi
        exit 1
    fi
done
echo "Built $project/dist/Palawan.app and $project/dist/palawan-cli"
