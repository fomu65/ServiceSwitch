#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

swiftc -parse-as-library \
    Sources/ServiceSwitch/Launcher.swift \
    Sources/ServiceSwitch/L10n.swift \
    Sources/ServiceSwitch/ServiceKeychain.swift \
    Sources/ServiceSwitch/Services.swift \
    Sources/ServiceSwitch/StaticFileServer.swift \
    Sources/ServiceSwitch/ServiceTemplate.swift \
    Tests/LocalServices/Smoke.swift \
    -o "$test_dir/service-smoke"

python3 Tests/LocalServices/run.py "$test_dir/service-smoke" "$@"
