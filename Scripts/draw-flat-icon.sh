#!/bin/bash
# Exports the app icon's flat copies (FlatIcon/) from AppIcon.icon. Run it after changing the icon:
#   bash Scripts/draw-flat-icon.sh
#
# iOS draws AppIcon.icon itself on the Home Screen. Apple's payment sheet shows the flat copy as it
# is, without rounding it, and the one Xcode makes is a full square with the glass rim inside. These
# are the icon in its own shape, with transparent corners; a build step puts them into the app
# (project.yml, "Flat icons").
set -euo pipefail
cd "$(dirname "$0")/.."
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
export_icon() { # name, points
    "$ictool" Sources/App/AppIcon.icon --export-image --output-file "FlatIcon/$1" \
        --platform iOS --rendition Default --width "$2" --height "$2" --scale 2 >/dev/null
}
export_icon "AppIcon60x60@2x.png" 60
export_icon "AppIcon76x76@2x~ipad.png" 76
