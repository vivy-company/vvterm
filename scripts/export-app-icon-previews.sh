#!/bin/bash
# Run after changing Icon Composer artwork. The picker and macOS Dock share these images.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)/VVTerm/Resources"
tool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"

export_tinted() {
    local document="$1" tinted="Assets.xcassets/Preview$2Tinted.imageset"
    mkdir -p "$tinted"
    # A fixed sample tint. The user chooses the actual color on the Home Screen.
    "$tool" "$document" --export-image --platform iOS --rendition TintedDark \
        --tint-color 0.60 --tint-strength 0.65 --width 192 --height 192 --scale 1 \
        --output-file "$PWD/$tinted/Tinted.png" >/dev/null
    cat > "$tinted/Contents.json" <<'JSON'
{
  "images": [{ "idiom": "universal", "filename": "Tinted.png" }],
  "info": { "author": "xcode", "version": 1 }
}
JSON
}

for icon in AppIcons/*.icon; do
    name=$(basename "$icon" .icon)
    export_tinted "$PWD/$icon" "$name"
    set_path="Assets.xcassets/Preview$name.imageset"
    mkdir -p "$set_path"
    for mode in Default Dark; do
        "$tool" "$PWD/$icon" --export-image --platform iOS --rendition "$mode" \
            --width 410 --height 410 --scale 1 --output-file "$PWD/$set_path/$mode.png" >/dev/null
    done
    cat > "$set_path/Contents.json" <<'JSON'
{
  "images": [
    { "idiom": "universal", "filename": "Default.png" },
    { "idiom": "universal", "filename": "Dark.png", "appearances": [{ "appearance": "luminosity", "value": "dark" }] }
  ],
  "info": { "author": "xcode", "version": 1 }
}
JSON
done
# The original icon uses a flat iOS image. The Mac artwork already has rounded corners.
classic="Assets.xcassets/PreviewVVIconClassic.imageset"
mkdir -p "$classic"
cp Assets.xcassets/AppIcon.appiconset/icon-mac-256.png "$classic/Classic.png"
cat > "$classic/Contents.json" <<'JSON'
{
  "images": [{ "idiom": "universal", "filename": "Classic.png" }],
  "info": { "author": "xcode", "version": 1 }
}
JSON

# Classic has no layered source. Use the same flat artwork for a preview-only tint.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/Classic.icon/Assets"
cp Assets.xcassets/AppIcon.appiconset/icon-ios-1024.png "$scratch/Classic.icon/Assets/Classic.png"
cat > "$scratch/Classic.icon/icon.json" <<'JSON'
{
  "fill": { "solid": "extended-srgb:0,0,0,1" },
  "groups": [{
    "layers": [{ "image-name": "Classic.png", "name": "Classic", "glass": false }],
    "shadow": { "kind": "neutral", "opacity": 0 },
    "specular": false,
    "translucency": { "enabled": false, "value": 0 }
  }],
  "supported-platforms": { "circles": [], "squares": "shared" }
}
JSON
export_tinted "$scratch/Classic.icon" VVIconClassic
