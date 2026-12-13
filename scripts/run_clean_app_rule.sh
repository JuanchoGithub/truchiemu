#!/bin/sh
# Measures the clean app with a given version of the taxonomy.
#
# The script compiles the real engine files of the app with the given
# taxonomy file. The script then prints the measurements of the clean app.
#
# Usage:
#   scripts/run_clean_app_rule.sh <taxonomy file>

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TAXONOMY=${1:?The taxonomy file is required}
BUILD_DIR=${TMPDIR:-/tmp}/te_cleanrule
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
    "$TAXONOMY" \
    "$ROOT/TruchiEmu/Features/Library/Services/GenrePresetTables.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/SimilarGamesEngine.swift"

exec "$BUILD_DIR/check" "$LIBRARY" "$SNAPSHOT" "$PLATFORM_MAP"
