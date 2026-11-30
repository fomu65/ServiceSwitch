#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
# The SwiftBuild backend stamps the deployment target as the SDK version.
sdk=$(xcrun --sdk macosx --show-sdk-path)
swift build --build-system native --sdk "$sdk" -c release
bin_dir=$(swift build --build-system native --sdk "$sdk" -c release --show-bin-path)
app="$PWD/dist/ServiceSwitch.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
resources="$app/Contents/Resources"
cp -R Assets/Localizations/*.lproj "$resources/"
cp Assets/hgc-logo.png Assets/support-qrcode.png Assets/MenuBarIcon.png Assets/MenuBarIcon@2x.png "$resources/"
icon_info="$bin_dir/AppIcon-Info.plist"
minimum_os=$(plutil -extract LSMinimumSystemVersion raw scripts/Info.plist)
xcrun actool --compile "$resources" --platform macosx --minimum-deployment-target "$minimum_os" \
    --app-icon AppIcon --output-partial-info-plist "$icon_info" Assets/AppIcon.icon
cp "$bin_dir/ServiceSwitch" "$app/Contents/MacOS/ServiceSwitch"
cp "scripts/Info.plist" "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Merge \"$icon_info\"" "$app/Contents/Info.plist"
if [ -n "${SERVICESWITCH_DEVELOPER_ID:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$SERVICESWITCH_DEVELOPER_ID" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
printf '%s\n' "$app"
