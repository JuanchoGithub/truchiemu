#!/usr/bin/env python3
"""Adds the wizard metadata source keys to the four translation files.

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
        "wizard.step.metadataSources": "Metadata Sources",
        "wizard.metadataSources.title": "Metadata Sources",
        "wizard.metadataSources.description": "The app reads the genre, the year, the developer, and other values of your games from game databases. Add a key to use a database. You can also do this later in Settings.",
        "wizard.metadataSources.note": "The app sends one request at a time and stops at the daily limit of the server. The app never sends a request that the server does not allow.",
    },
    "es.json": {
        "wizard.step.metadataSources": "Fuentes de metadatos",
        "wizard.metadataSources.title": "Fuentes de metadatos",
        "wizard.metadataSources.description": "La aplicación lee el género, el año, el desarrollador y otros valores de tus juegos desde bases de datos de juegos. Añade una clave para usar una base de datos. También puedes hacerlo después en Ajustes.",
        "wizard.metadataSources.note": "La aplicación envía una petición cada vez y se detiene en el límite diario del servidor. La aplicación nunca envía una petición que el servidor no permite.",
    },
    "pt.json": {
        "wizard.step.metadataSources": "Fontes de metadados",
        "wizard.metadataSources.title": "Fontes de metadados",
        "wizard.metadataSources.description": "O app lê o gênero, o ano, o desenvolvedor e outros valores dos seus jogos a partir de bases de dados de jogos. Adicione uma chave para usar uma base de dados. Também pode fazer isto mais tarde nas Definições.",
        "wizard.metadataSources.note": "O app envia um pedido de cada vez e para no limite diário do servidor. O app nunca envia um pedido que o servidor não permite.",
    },
    "ja.json": {
        "wizard.step.metadataSources": "メタデータソース",
        "wizard.metadataSources.title": "メタデータソース",
        "wizard.metadataSources.description": "アプリはゲームデータベースから、ジャンル、年、開発者などのゲームの情報を読み取ります。データベースを使うにはキーを入力してください。あとから設定で入力することもできます。",
        "wizard.metadataSources.note": "アプリは一度に一つのリクエストだけを送ります。サーバーの一日の上限で停止します。サーバーが許可しないリクエストは送りません。",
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
