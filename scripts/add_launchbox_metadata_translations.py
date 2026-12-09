#!/usr/bin/env python3
"""Adds the LaunchBox metadata keys to the four translation files.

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
        "metadata.launchbox.section": "LaunchBox",
        "metadata.launchbox.snapshot": "Bundled metadata",
        "metadata.launchbox.snapshotReady": "Ready",
        "metadata.launchbox.snapshotMissing": "Not ready",
        "metadata.launchbox.size": "Size of the full download",
        "metadata.launchbox.lastRefresh": "Last refresh of the full database",
        "metadata.launchbox.download": "Download the full database",
        "metadata.launchbox.refreshing": "The app reads the full database",
        "metadata.launchbox.nextRefresh": "The app allows the next refresh on {date}",
        "metadata.launchbox.note": "The app never downloads the full database without your action. The app allows one download every 30 days.",
    },
    "es.json": {
        "metadata.launchbox.section": "LaunchBox",
        "metadata.launchbox.snapshot": "Metadatos incluidos",
        "metadata.launchbox.snapshotReady": "Listos",
        "metadata.launchbox.snapshotMissing": "No listos",
        "metadata.launchbox.size": "Tamaño de la descarga completa",
        "metadata.launchbox.lastRefresh": "Última actualización de la base de datos completa",
        "metadata.launchbox.download": "Descargar la base de datos completa",
        "metadata.launchbox.refreshing": "La aplicación lee la base de datos completa",
        "metadata.launchbox.nextRefresh": "La aplicación permite la próxima actualización el {date}",
        "metadata.launchbox.note": "La aplicación nunca descarga la base de datos completa sin tu acción. La aplicación permite una descarga cada 30 días.",
    },
    "pt.json": {
        "metadata.launchbox.section": "LaunchBox",
        "metadata.launchbox.snapshot": "Metadados incluídos",
        "metadata.launchbox.snapshotReady": "Prontos",
        "metadata.launchbox.snapshotMissing": "Não prontos",
        "metadata.launchbox.size": "Tamanho da transferência completa",
        "metadata.launchbox.lastRefresh": "Última atualização da base de dados completa",
        "metadata.launchbox.download": "Transferir a base de dados completa",
        "metadata.launchbox.refreshing": "O app lê a base de dados completa",
        "metadata.launchbox.nextRefresh": "O app permite a próxima atualização a {date}",
        "metadata.launchbox.note": "O app nunca transfere a base de dados completa sem a sua ação. O app permite uma transferência a cada 30 dias.",
    },
    "ja.json": {
        "metadata.launchbox.section": "LaunchBox",
        "metadata.launchbox.snapshot": "同梱のメタデータ",
        "metadata.launchbox.snapshotReady": "準備完了",
        "metadata.launchbox.snapshotMissing": "準備されていません",
        "metadata.launchbox.size": "全体ダウンロードのサイズ",
        "metadata.launchbox.lastRefresh": "全体データベースの最終更新",
        "metadata.launchbox.download": "全体データベースをダウンロード",
        "metadata.launchbox.refreshing": "アプリは全体データベースを読み込みます",
        "metadata.launchbox.nextRefresh": "次の更新は {date} にできます",
        "metadata.launchbox.note": "アプリは操作なしに全体データベースをダウンロードしません。30日に一度だけダウンロードできます。",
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
