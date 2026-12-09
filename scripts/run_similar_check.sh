#!/bin/sh
# Runs the check of the similar-games engine.
#
# The script compiles the real engine files of the app with a small stand-in
# for the app types. The script reads the library of the app, applies the
# LaunchBox snapshot and the answers of the RetroAchievements service, and
# then prints the recommendations of the engine.
#
# Usage:
#   scripts/run_similar_check.sh "1080 Snowboarding"

set -e

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD_DIR=${TMPDIR:-/tmp}/te_simcheck
SNAPSHOT="$ROOT/TruchiEmu/Resources/LaunchBox/launchbox-metadata.zlib"
SUPPORT="$HOME/Library/Application Support/TruchiEmu"
LIBRARY="$SUPPORT/TruchiEmu.sqlite"
PLATFORM_MAP="$SUPPORT/LaunchBox/Platforms/_crossref.json"

if [ ! -f "$SNAPSHOT" ]; then
    echo "The snapshot is missing. Run scripts/build_launchbox_snapshot.py first."
    exit 1
fi

if [ ! -f "$PLATFORM_MAP" ]; then
    echo "The platform map is missing. The app writes it when it reads the full database."
    exit 1
fi

mkdir -p "$BUILD_DIR"

swiftc -O -o "$BUILD_DIR/check" \
    "$ROOT/scripts/similar_check/main.swift" \
    "$ROOT/scripts/similar_check/shim.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/CompressedData.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxSnapshotEntry.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/LaunchBoxSnapshotMatcher.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataPatch.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataSourceID.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/MetadataMergeService.swift" \
    "$ROOT/TruchiEmu/Services/Metadata/GameTaxonomy.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/GenrePresetTables.swift" \
    "$ROOT/TruchiEmu/Features/Library/Services/SimilarGamesEngine.swift"

exec "$BUILD_DIR/check" "$LIBRARY" "$SNAPSHOT" "$PLATFORM_MAP" "${1:-1080}"
