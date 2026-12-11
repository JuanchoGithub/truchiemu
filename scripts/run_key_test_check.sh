#!/bin/sh
# Runs the check of the key tester of the metadata sources.
#
# The script compiles the real tester files of the app with a small stand-in
# for the app types. The script sends one test request to every source and
# prints the answer of the service.
#
# Usage:
#   scripts/run_key_test_check.sh

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR=${TMPDIR:-/tmp}/te_keycheck

mkdir -p "$BUILD_DIR"

swiftc -O -o "$BUILD_DIR/check" \
    "$ROOT/scripts/key_test_check/main.swift" \
    "$ROOT/scripts/key_test_check/shim.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataKeyTester.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataLog.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/ScreenScraperAPI.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataSourceHelp.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataSourceID.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataCredentials.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataRateLimits.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataRateLimiter.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/IGDBAuth.swift"

exec "$BUILD_DIR/check"
