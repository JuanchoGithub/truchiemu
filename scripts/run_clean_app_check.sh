#!/bin/sh
# Measures the quality of the suggested games on a clean app.
#
# The script compiles the real engine files of the app with a small stand-in
# for the app types. The script reads the games of the library of the app. It
# then builds the metadata of every game from the sources, in the same way
# that a clean app does. The script then runs the real recommendation engine
# and prints the measurements.
#
# The script does not change the library of the app.
#
# Usage:
#   scripts/run_clean_app_check.sh

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR=${TMPDIR:-/tmp}/te_cleanapp
SUPPORT="$HOME/Library/Application Support/TruchiEmu"
LIBRARY="$SUPPORT/TruchiEmu.sqlite"
SNAPSHOT="$ROOT/TruchiEmu/Resources/LaunchBox/launchbox-metadata.zlib"
PLATFORM_MAP="$SUPPORT/LaunchBox/Platforms/_crossref.json"

mkdir -p "$BUILD_DIR"

swiftc -O -o "$BUILD_DIR/check" \
    "$ROOT/scripts/clean_app_check/main.swift" \
    "$ROOT/scripts/similar_check/shim.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/CompressedData.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxSnapshotEntry.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxSnapshotMatcher.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxNameMatcher.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataPatch.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataSourceID.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataMergeService.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/GameTaxonomy.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/GenrePresetTables.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/SimilarGamesEngine.swift"

exec "$BUILD_DIR/check" "$LIBRARY" "$SNAPSHOT" "$PLATFORM_MAP"
