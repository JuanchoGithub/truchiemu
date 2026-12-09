#!/usr/bin/env python3
"""Build the LaunchBox metadata snapshot that ships inside the app.

The LaunchBox GamesDB offers a full Metadata.zip file. The file is large, and
the app must not download it without the user's action. This script builds a
small file that holds only the metadata fields of every game. The app uses the
file when it reads the metadata of the library.

The script reads the platform lists that the app already downloaded. It reads
the Metadata.zip file when the platform lists are not there.

Usage:
    python3 scripts/build_launchbox_snapshot.py [--platforms DIR] [--output FILE]

The output file is a zlib stream with a UTF-8 JSON object. The object holds
the version, the date of the build, and the list of games. Each game is a
list of values. The order of the values is fixed:

    0 databaseID
    1 name
    2 platform
    3 genres
    4 developer
    5 publisher
    6 releaseYear
    7 releaseDate
    8 maxPlayers
    9 cooperative
    10 esrb
    11 communityRating
"""

import argparse
import glob
import json
import os
import sys
import zlib

DEFAULT_PLATFORMS = os.path.expanduser(
    "~/Library/Application Support/TruchiEmu/LaunchBox/Platforms"
)
DEFAULT_OUTPUT = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "TruchiEmu",
    "Resources",
    "LaunchBox",
    "launchbox-metadata.zlib",
)


def read_platforms(platform_dir):
    """Read the game list of every platform file."""
    games = []
    files = sorted(glob.glob(os.path.join(platform_dir, "*.json")))
    for path in files:
        base = os.path.basename(path)
        if base.startswith("_"):
            continue
        try:
            with open(path, encoding="utf-8") as handle:
                data = json.load(handle)
        except (OSError, ValueError) as error:
            print(f"Skip {base}: {error}", file=sys.stderr)
            continue
        if not isinstance(data, list):
            continue
        for game in data:
            row = [
                game.get("databaseID"),
                game.get("name"),
                game.get("platform"),
                game.get("genres"),
                game.get("developer"),
                game.get("publisher"),
                game.get("releaseYear"),
                game.get("releaseDate"),
                game.get("maxPlayers"),
                game.get("cooperative"),
                game.get("esrb"),
                game.get("communityRating"),
            ]
            if not row[1] or not row[2]:
                continue
            games.append(row)
    return games


def read_zip(zip_path):
    """Read the game list of the Metadata.zip file."""
    import xml.etree.ElementTree as ElementTree

    games = []
    with zipfile.ZipFile(zip_path) as archive:
        names = [n for n in archive.namelist() if n.lower().endswith("metadata.xml")]
        if not names:
            raise SystemExit(f"No Metadata.xml in {zip_path}")
        with archive.open(names[0]) as handle:
            for _, element in ElementTree.iterparse(handle, events=("end",)):
                if element.tag != "Game":
                    continue
                values = {child.tag: (child.text or "") for child in element}
                if not values.get("Name") or not values.get("Platform"):
                    element.clear()
                    continue
                games.append(
                    [
                        int(values.get("DatabaseID") or 0),
                        values.get("Name"),
                        values.get("Platform"),
                        values.get("Genres"),
                        values.get("Developer"),
                        values.get("Publisher"),
                        values.get("ReleaseYear"),
                        values.get("ReleaseDate"),
                        int(values.get("MaxPlayers") or 0) or None,
                        (values.get("Cooperative") or "").lower() == "true",
                        values.get("ESRB"),
                        float(values["CommunityRating"])
                        if values.get("CommunityRating")
                        else None,
                    ]
                )
                element.clear()
    return games


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platforms", default=DEFAULT_PLATFORMS)
    parser.add_argument("--zip", default=None)
    parser.add_argument("--output", default=DEFAULT_OUTPUT)
    args = parser.parse_args()

    if args.zip and os.path.isfile(args.zip):
        games = read_zip(args.zip)
    else:
        if not os.path.isdir(args.platforms):
            raise SystemExit(
                f"No platform list in {args.platforms}. Run the app once or pass --zip."
            )
        games = read_platforms(args.platforms)

    games.sort(key=lambda row: (str(row[2]), str(row[1]).lower()))
    payload = {
        "version": 1,
        "games": games,
    }
    raw = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    compressed = zlib.compress(raw, 9)

    os.makedirs(os.path.dirname(args.output), exist_ok=True)
    with open(args.output, "wb") as handle:
        handle.write(compressed)

    print(f"Games: {len(games)}")
    print(f"Raw: {len(raw) / 1_000_000:.1f} MB")
    print(f"Compressed: {len(compressed) / 1_000_000:.1f} MB")
    print(f"Output: {args.output}")


if __name__ == "__main__":
    import zipfile  # noqa: E402  (only the zip path needs it)

    main()
