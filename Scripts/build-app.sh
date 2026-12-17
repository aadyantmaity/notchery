#!/bin/zsh
# Builds "build/Notchery.app".
# Usage: Scripts/build-app.sh [debug|release] [--run] [--sandbox-test | --app-store]
# --sandbox-test makes "build/Notchery Test.app", which has the limits of the App Store version. It has its own ID, thus it
# does not use the data or the permissions of the usual app.
# --app-store makes "build/Notchery.pkg" for App Store Connect. It must have Xcode, an Apple Distribution certificate and a Mac
# Installer Distribution certificate. Set PROFILE to the path of a Mac App Store provisioning profile, if you have one.
# The signature is only for this Mac. To change this, set SIGN_IDENTITY to the name of a Developer ID certificate.
set -euo pipefail
root=${0:A:h:h}
configuration=release
run=false
sandbox=false
store=false
for argument in "$@"; do
  case $argument in
    debug|release) configuration=$argument ;;
    --run) run=true ;;
    --sandbox-test) sandbox=true ;;
    --app-store) store=true ;;
    *) echo "Unknown option: $argument" >&2; exit 2 ;;
  esac
done
identity=${SIGN_IDENTITY:--}
scratch=()
if $store; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  [[ $identity == - ]] && identity="Apple Distribution"
  # Xcode and Command Line Tools must not share the results of their builds.
  scratch=(--scratch-path "$root/build/xcode")
fi

cd "$root/App"
swift build $scratch -c $configuration --product Notchery 2>&1 | grep -v "ld: warning: search path '/Library/Developer/CommandLineTools"
bin=$(swift build $scratch -c $configuration --show-bin-path)

app="$root/build/Notchery.app"
entitlements="$root/App/Notchery.entitlements"
if $sandbox; then app="$root/build/Notchery Test.app"; entitlements="$root/App/AppStore.entitlements"; fi
if $store; then
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  app="$root/build/store/Notchery.app"
  entitlements="$work/app.entitlements"
  cp "$root/App/AppStore.entitlements" "$entitlements"
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
cp "$bin/Notchery" "$app/Contents/MacOS/"
cp Info.plist "$app/Contents/"
plist="$app/Contents/Info.plist"
if $sandbox; then
  plutil -replace CFBundleIdentifier -string io.github.aadyantmaity.notchery.test "$plist"
  for key in CFBundleName CFBundleDisplayName; do plutil -replace $key -string "Notchery Test" "$plist"; done
fi
if $sandbox || $store; then
  # The sandbox does not let the app use these folders without the user, thus macOS never shows these texts.
  for folder in Desktop Documents Downloads; do plutil -remove NS${folder}FolderUsageDescription "$plist"; done
fi
# The small sizes are separate drawings. Do not make them from the large one.
iconutil --convert icns --output "$app/Contents/Resources/AppIcon.icns" AppIcon.iconset
cp "$root/LICENSES.md" "$app/Contents/Resources/"
cp "$root/Packages/LAME/COPYING" "$app/Contents/Resources/LAME-COPYING.txt"
# The licenses make it necessary to include their text in the app.
checkouts=.build/checkouts
$store && checkouts="$root/build/xcode/checkouts"
for package in Yams libwebp-Xcode; do cp "$checkouts/$package/LICENSE" "$app/Contents/Resources/$package-LICENSE.txt"; done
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

if $store; then
  # The App Store must have the icon in an asset catalog, and information about the Xcode that made the app.
  icons="$work/Assets.xcassets/AppIcon.appiconset"
  mkdir -p "$icons"
  cp AppIcon.iconset/*.png "$icons/"
  {
    print '{"images":['
    comma=""
    for size in 16 32 128 256 512; do
      print "$comma{\"idiom\":\"mac\",\"size\":\"${size}x$size\",\"scale\":\"1x\",\"filename\":\"icon_${size}x$size.png\"},"
      print "{\"idiom\":\"mac\",\"size\":\"${size}x$size\",\"scale\":\"2x\",\"filename\":\"icon_${size}x$size@2x.png\"}"
      comma=","
    done
    print '],"info":{"author":"xcode","version":1}}'
  } > "$icons/Contents.json"
  xcrun actool "$work/Assets.xcassets" --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 26.0 \
    --app-icon AppIcon --output-partial-info-plist "$work/icon.plist" > "$work/actool.txt" || { cat "$work/actool.txt" >&2; exit 1; }
  plutil -replace CFBundleIconName -string AppIcon "$plist"
  sdk=$(xcrun --sdk macosx --show-sdk-version) sdkBuild=$(xcrun --sdk macosx --show-sdk-build-version)
  version=($(xcodebuild -version | awk '{print $NF}'))
  number=(${(s:.:)version[1]})
  set_key() { plutil -replace $1 -string "$2" "$plist"; }
  set_key DTXcode "$(printf '%02d%d%d' ${number[1]} ${number[2]:-0} ${number[3]:-0})"
  set_key DTXcodeBuild "${version[2]}"
  set_key DTSDKName "macosx$sdk"
  set_key DTSDKBuild "$sdkBuild"
  set_key DTPlatformName macosx
  set_key DTPlatformVersion "$sdk"
  set_key DTPlatformBuild "$sdkBuild"
  set_key DTCompiler com.apple.compilers.llvm.clang.1_0
  set_key BuildMachineOSBuild "$(sw_vers -buildVersion)"
  plutil -replace CFBundleSupportedPlatforms -json '["MacOSX"]' "$plist"
  if [[ -n ${PROFILE:-} ]]; then
    cp "$PROFILE" "$app/Contents/embedded.provisionprofile"
    security cms -D -i "$PROFILE" > "$work/profile.plist"
    for key in com.apple.application-identifier com.apple.developer.team-identifier; do
      /usr/libexec/PlistBuddy -c "Add :$key string $(/usr/libexec/PlistBuddy -c "Print :Entitlements:$key" "$work/profile.plist")" "$entitlements"
    done
  fi
  # The licenses come from folders that are read-only. The App Store must have files that everyone can read.
  chmod -R u+w,a+rX "$app"
  # The App Store refuses files with this mark, which downloads have.
  xattr -cr "$app"
fi

signing=(--force --sign "$identity")
[[ $identity != - ]] && signing+=(--options runtime --timestamp)
for library in "$app"/Contents/Frameworks/*; do codesign $signing "$library"; done
# A Developer ID build must have this to use the microphone.
codesign $signing --entitlements "$entitlements" "$app"
codesign --verify --deep --strict "$app"
echo "Built $app"
if $store; then
  productbuild --component "$app" /Applications --sign "${INSTALLER_IDENTITY:-3rd Party Mac Developer Installer}" "$root/build/Notchery.pkg"
  echo "Built $root/build/Notchery.pkg"
fi

if $run; then open "$app"; fi
