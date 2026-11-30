#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
derived_data="$PWD/.build/xcode"
xcodebuild -project ServiceSwitch.xcodeproj -scheme ServiceSwitch \
    -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$derived_data" CODE_SIGNING_ALLOWED=NO build >&2

app="$PWD/dist/ServiceSwitch.app"
mkdir -p "$PWD/dist"
staging=$(mktemp -d "$PWD/dist/.serviceswitch-build.XXXXXX")
trap 'rm -rf "$staging"' EXIT
staged_app="$staging/ServiceSwitch.app"
ditto "$derived_data/Build/Products/Release/ServiceSwitch.app" "$staged_app"
if [ -n "${SERVICESWITCH_DEVELOPER_ID:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SERVICESWITCH_DEVELOPER_ID" "$staged_app"
else
    codesign --force --sign - "$staged_app"
fi
codesign --verify --strict "$staged_app"
rm -rf "$app"
mv "$staged_app" "$app"
printf '%s\n' "$app"
