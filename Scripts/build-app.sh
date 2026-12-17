#!/bin/zsh
# Builds "build/Notchery.app".
# Usage: Scripts/build-app.sh [debug|release] [--run]
# The signature is only for this Mac. To change this, set SIGN_IDENTITY to the name of a Developer ID certificate.
set -euo pipefail
root=${0:A:h:h}
configuration=release
run=false
for argument in "$@"; do
  case $argument in
    debug|release) configuration=$argument ;;
    --run) run=true ;;
    *) echo "Unknown option: $argument" >&2; exit 2 ;;
  esac
done
identity=${SIGN_IDENTITY:--}

cd "$root/App"
swift build -c $configuration --product Notchery 2>&1 | grep -v "ld: warning: search path '/Library/Developer/CommandLineTools"
bin=$(swift build -c $configuration --show-bin-path)

app="$root/build/Notchery.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp "$bin/Notchery" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
# The small sizes are separate drawings. Do not make them from the large one.
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" AppIcon.iconset
cp "$root/LICENSES.md" "$app/Contents/Resources/"
cp "$root/Packages/LAME/COPYING" "$app/Contents/Resources/LAME-COPYING.txt"
# The licenses make it necessary to include their text in the app.
for package in Yams libwebp-Xcode; do cp ".build/checkouts/$package/LICENSE" "$app/Contents/Resources/$package-LICENSE.txt"; done
# LAME stays a separate library that the user can replace, because its license makes this necessary.
found=false
for name in libLAME.dylib LAME.framework PackageFrameworks/LAME.framework; do
  if [[ -e $bin/$name ]]; then cp -R "$bin/$name" "$app/Contents/Frameworks/"; found=true; break; fi
done
$found || { echo "LAME library not found in $bin" >&2; exit 1; }
cp "$root/App/LibYAML-LICENSE.txt" "$app/Contents/Resources/"
# The debug data contains the folders of the person who built the app.
strip -S "$app/Contents/MacOS/Notchery" "$app"/Contents/Frameworks/*.dylib
# The resource bundles of packages, if there are any.
for bundle in "$bin"/*.bundle(N); do cp -R "$bundle" "$app/Contents/Resources/"; done

signing=(--force --sign "$identity")
[[ $identity != - ]] && signing+=(--options runtime --timestamp)
for library in "$app"/Contents/Frameworks/*; do codesign $signing "$library"; done
# A Developer ID build must have this to use the microphone.
codesign $signing --entitlements "$root/App/Notchery.entitlements" "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"

if $run; then open "$app"; fi
