#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
: "${SERVICESWITCH_DEVELOPER_ID:?Set this to your Developer ID Application signing identity}"
: "${SERVICESWITCH_NOTARY_PROFILE:?Set this to your notarytool Keychain profile}"
case "$SERVICESWITCH_DEVELOPER_ID" in
    "Developer ID Application: "*) ;;
    *) echo "A Developer ID Application signing identity is required." >&2; exit 1 ;;
esac

./scripts/build-app.sh
app="$PWD/dist/ServiceSwitch.app"
archive="$PWD/dist/ServiceSwitch.zip"
tmpdir=$(mktemp -d)
trap 'rmdir "$tmpdir" 2>/dev/null || true' EXIT
submission="$tmpdir/ServiceSwitch.zip"
ditto -c -k --keepParent "$app" "$submission"
if ! xcrun notarytool submit "$submission" --keychain-profile "$SERVICESWITCH_NOTARY_PROFILE" --wait; then
    unlink "$submission"
    exit 1
fi
unlink "$submission"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --strict "$app"
spctl --assess --type execute "$app"
ditto -c -k --keepParent "$app" "$archive"
printf '%s\n' "$archive"
