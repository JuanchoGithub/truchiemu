#!/usr/bin/env python3
"""Adds the daily cap key to the four translation files.

The script keeps the order of the keys. It writes the file only when the
value of a key changes.
"""

import json
import os
from collections import OrderedDict

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                    "..", "TruchiEmu", "Resources", "Translations")

VALUES = {
    "en.json": {
        "metadata.enrichment.dailyCap": "The run changed {count} games. A source used its daily allowance. The run stops for today.",
    },
    "es.json": {
        "metadata.enrichment.dailyCap": "La ejecución cambió {count} juegos. Una fuente usó su cuota diaria. La ejecución se detiene por hoy.",
    },
    "pt.json": {
        "metadata.enrichment.dailyCap": "A execução alterou {count} jogos. Uma fonte usou a sua cota diária. A execução para por hoje.",
    },
    "ja.json": {
        "metadata.enrichment.dailyCap": "処理は {count} 個のゲームを変更しました。あるソースが 1 日の上限を使いました。処理は今日は終了します。",
    },
}


def main():
    for name, additions in VALUES.items():
        path = os.path.join(ROOT, name)
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle, object_pairs_hook=OrderedDict)
        changed = False
        for key, value in additions.items():
            if data.get(key) != value:
                data[key] = value
                changed = True
        if not changed:
            print(f"{name}: no change")
            continue
        with open(path, "w", encoding="utf-8") as handle:
            json.dump(data, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        print(f"{name}: {len(additions)} keys written")


if __name__ == "__main__":
    main()
