#!/bin/bash
# Render the app icon from its SVG sources into the asset catalog.
#
#   Scripts/make-app-icon.sh
#
# The sources are docs/design/app-icon/app-icon-{light,dark,tinted}.svg. Each becomes one 1024 x 1024 PNG in AppIcon.appiconset; Xcode
# derives every smaller size from it. The light icon is the App Store icon and must not have an
# alpha channel, so its alpha is flattened away. The dark and tinted icons drop their full-size
# background and keep transparency: iOS draws its own dark backdrop behind them, and tints the
# grey shapes for the tinted look. Needs rsvg-convert and magick (brew install librsvg imagemagick).
set -euo pipefail
cd "$(dirname "$0")/.."

SRC="docs/design/app-icon"
OUT="App/Assets.xcassets/AppIcon.appiconset"
mkdir -p "$OUT"

rsvg-convert -w 1024 -h 1024 "$SRC/app-icon-light.svg" \
  | magick png:- -background black -alpha remove -alpha off -strip "PNG24:$OUT/AppIcon-light.png"
echo "$OUT/AppIcon-light.png"

for look in dark tinted; do
  # The background is the one full-size rect; without it the shapes sit on transparency.
  sed '/<rect width="1024" height="1024"/d' "$SRC/app-icon-$look.svg" \
    | rsvg-convert -w 1024 -h 1024 \
    | magick png:- -strip "PNG32:$OUT/AppIcon-$look.png"
  echo "$OUT/AppIcon-$look.png"
done
