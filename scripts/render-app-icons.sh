#!/bin/bash
# Renders scripts/app-icons/*.svg (full-bleed 1024 squares) into Nook/AppIcons/AppIcon-<name>.png.
# Icon Composer's ictool adds the macOS corner shape and rim, so alternates match the default icon.
# Needs Xcode 26 or later, rsvg-convert and magick (brew install librsvg imagemagick).
#   scripts/render-app-icons.sh [svg-dir [out-dir]]
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${1:-}" = "--one" ]; then
  svg=$2 out=$3 name=$(basename "$2" .svg)
  tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
  mkdir -p "$tmp/i.icon/Assets"
  rsvg-convert -w 1024 -h 1024 "$svg" -o "$tmp/i.icon/Assets/art.png"
  cat >"$tmp/i.icon/icon.json" <<'JSON'
{"fill":"automatic","groups":[{"layers":[{"glass":false,"image-name":"art.png","name":"art"}],
"shadow":{"kind":"none","opacity":0},"specular":false,"translucency":{"enabled":false,"value":0}}],
"supported-platforms":{"squares":"shared"}}
JSON
  "$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool" "$tmp/i.icon" \
    --export-image --output-file "$tmp/i.png" --platform macOS --rendition Default \
    --width 824 --height 824 --scale 1 >/dev/null
  # 824 in a 1024 canvas plus a soft shadow is the macOS icon grid.
  magick "$tmp/i.png" -profile "/System/Library/ColorSync/Profiles/sRGB Profile.icc" \
    -background none -gravity center -extent 1024x1024 \
    \( +clone -background black -shadow 30x12+0+10 \) +swap -background none -layers merge +repage \
    -gravity center -extent 1024x1024 -resize 512x512 -depth 8 -strip "$out/AppIcon-$name.png"
  exit
fi

src=${1:-scripts/app-icons} out=${2:-Nook/AppIcons}
mkdir -p "$out"
find "$src" -maxdepth 1 -name '*.svg' -print0 | xargs -0 -P6 -I{} scripts/render-app-icons.sh --one {} "$out"
