#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
cloud_profile=${SERVICESWITCH_CLOUDKIT_PROFILE:-}
if [ -n "$cloud_profile" ] && [ -z "${SERVICESWITCH_DEVELOPER_ID:-}" ]; then
    echo "CloudKit distribution requires a Developer ID Application signing identity." >&2
    exit 1
fi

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
signing_identity=${SERVICESWITCH_DEVELOPER_ID:--}
set --
if [ "$signing_identity" != "-" ]; then
    set -- --options runtime --timestamp
fi

# Xcode's unsigned build leaves Sparkle's vendored signature in place. Match
# the host's signing team for hardened runtime library validation.
sparkle="$staged_app/Contents/Frameworks/Sparkle.framework/Versions/Current"
for component in "$sparkle"/Autoupdate "$sparkle"/Updater.app "$sparkle"/XPCServices/*.xpc "$sparkle"; do
    codesign --force --sign "$signing_identity" "$@" --preserve-metadata=identifier,entitlements "$component"
done

if [ -n "${SERVICESWITCH_DEVELOPER_ID:-}" ]; then
    set --
    if [ -n "$cloud_profile" ]; then
        profile_plist="$staging/profile.plist"
        security cms -D -i "$cloud_profile" > "$profile_plist"
        entitlements="$staging/CloudKit.entitlements"
        python3 - "$profile_plist" "$entitlements" <<'PYTHON'
import plistlib
import sys

with open(sys.argv[1], "rb") as file:
    profile = plistlib.load(file)
with open("ServiceSwitch.Direct.CloudKit.entitlements", "rb") as file:
    requested = plistlib.load(file)
granted = profile["Entitlements"]
identifier = granted.get("com.apple.application-identifier", "")
team = granted.get("com.apple.developer.team-identifier")
if (not identifier.endswith(".local.serviceswitch.app") or not team
        or not profile.get("ProvisionsAllDevices")):
    sys.exit("Use a Developer ID provisioning profile for local.serviceswitch.app.")
for key, values in requested.items():
    if not set(values).issubset(granted.get(key, [])):
        sys.exit(f"The profile does not grant {key}.")
requested["com.apple.application-identifier"] = identifier
requested["com.apple.developer.team-identifier"] = team
requested["com.apple.developer.icloud-container-environment"] = "Production"
with open(sys.argv[2], "wb") as file:
    plistlib.dump(requested, file)
PYTHON
        cp "$cloud_profile" "$staged_app/Contents/embedded.provisionprofile"
        set -- --entitlements "$entitlements"
    fi
    codesign --force --options runtime --timestamp --sign "$SERVICESWITCH_DEVELOPER_ID" "$@" "$staged_app"
else
    codesign --force --sign - "$staged_app"
fi
codesign --verify --deep --strict "$staged_app"
rm -rf "$app"
mv "$staged_app" "$app"
printf '%s\n' "$app"
