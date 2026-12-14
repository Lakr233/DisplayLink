#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

BRANCH_SLUG="$(git rev-parse --abbrev-ref HEAD 2>/dev/null | tr '/ ' '--' | tr -cd 'A-Za-z0-9._-' || echo main)"
DERIVED_DATA="${DERIVED_DATA:-/private/tmp/displaylink-deriveddata-${BRANCH_SLUG}}"
PROJECT="./Example/DLExample.xcodeproj"
SCHEME="DLExample"

run_xcodebuild() {
    if command -v xcbeautify >/dev/null 2>&1; then
        xcodebuild "$@" | xcbeautify
    else
        xcodebuild "$@"
    fi
}

build_package() {
    local destination=$1
    echo "[*] package build for $destination"
    run_xcodebuild \
        -scheme DisplayLink \
        -destination "$destination" \
        -derivedDataPath "$DERIVED_DATA/package" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_ALLOWED=NO \
        build
}

build_example() {
    local destination=$1
    echo "[*] example build for $destination"
    run_xcodebuild \
        -project "$PROJECT" \
        -scheme "$SCHEME" \
        -destination "$destination" \
        -derivedDataPath "$DERIVED_DATA/example" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_ALLOWED=NO \
        build
}

build_tests() {
    local destination=$1
    local slug=$2
    echo "[*] test target compile check for $destination"
    run_xcodebuild \
        -scheme DisplayLink \
        -destination "$destination" \
        -derivedDataPath "$DERIVED_DATA/tests-$slug" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_ALLOWED=NO \
        build-for-testing
}

DESTINATIONS=(
    "generic/platform=macOS"
    "generic/platform=macOS,variant=Mac Catalyst"
    "generic/platform=iOS"
    "generic/platform=iOS Simulator"
    "generic/platform=tvOS"
    "generic/platform=tvOS Simulator"
    "generic/platform=visionOS"
    "generic/platform=visionOS Simulator"
)

for destination in "${DESTINATIONS[@]}"; do
    build_package "$destination"
    build_example "$destination"
done

build_tests "generic/platform=macOS,variant=Mac Catalyst" "catalyst"
build_tests "generic/platform=iOS Simulator" "ios-sim"
build_tests "generic/platform=tvOS Simulator" "tvos-sim"
build_tests "generic/platform=visionOS Simulator" "visionos-sim"

echo "[*] all builds succeeded"
