#!/bin/sh
# Measures the quality of the similar-games engine.
#
# The script compiles the real engine files of the app with a small stand-in
# for the app types. The script reads the library of the app, with the
# metadata that the app stores today, and then runs the real recommendation
# engine for every game. The script prints the quality of all the lists.
#
# The script does not change the library of the app.
#
# Usage:
#   scripts/run_similar_quality_check.sh [detail query ...]

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR=${TMPDIR:-/tmp}/te_simquality
SUPPORT="$HOME/Library/Application Support/TruchiEmu"
LIBRARY="$SUPPORT/TruchiEmu.sqlite"

mkdir -p "$BUILD_DIR"

swiftc -O -o "$BUILD_DIR/check" \
    "$ROOT/scripts/similar_quality_check/main.swift" \
    "$ROOT/scripts/similar_check/shim.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/CompressedData.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxSnapshotEntry.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxNameMatcher.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxSnapshotMatcher.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataPatch.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataSourceID.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataMergeService.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/GameTaxonomy.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/GenrePresetTables.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/SimilarGamesEngine.swift"

exec "$BUILD_DIR/check" "$LIBRARY" "$@"
