#!/usr/bin/env python3
"""Adds the key help and the key test keys to the four translation files.

The script keeps the order of the keys. It writes the file only when the
value of a key changes.
"""

import json
import os
from collections import OrderedDict

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                    "..", "TruchiEmu", "Resources", "Translations")

# The keys that the app does not use any more.
REMOVALS = [
    "metadata.source.screenScraperKey",
]

VALUES = {
    "en.json": {
        "metadata.source.screenScraperAccount": "ScreenScraper account name",
        "metadata.source.screenScraperPassword": "ScreenScraper password",
        "metadata.source.retroAchievements": "RetroAchievements",
        "metadata.source.retroAchievementsNote": "The app uses the Web API key from the Retro Achievements settings. Enter it there, then test it here.",
        "metadata.source.launchbox": "LaunchBox GamesDB",
        "metadata.source.libretro": "Libretro Database",
        "metadata.source.mame": "Progetto-SNAPS",
        "metadata.help.screenScraper": "1. Create a free account at screenscraper.fr. 2. Enter your account name and your password here. The service gives no key to a user.",
        "metadata.help.igdb": "1. Create a Twitch account. 2. Register an application in the Twitch developer console. 3. Copy the Client ID and the Client Secret here.",
        "metadata.help.theGamesDB": "1. Log in to thegamesdb.net. 2. Open the page of the API keys. 3. Copy the key here.",
        "metadata.help.mobyGames": "1. Create a MobyGames account. 2. Ask for an API key on the API page. 3. Copy the key here.",
        "metadata.help.wikidata": "Wikidata needs no key. The app reads the public API of the service.",
        "metadata.help.retroAchievements": "1. Log in to your RetroAchievements account. 2. Open the control panel. 3. Copy the Web API key from the Keys section.",
        "metadata.help.launchbox": "The app holds the metadata database. The app never downloads the full database without your action.",
        "metadata.help.libretro": "The app reads the metadata files of Libretro from the disk. The app needs no key.",
        "metadata.help.mame": "The list of the games comes with the app. The app needs no key.",
        "metadata.keyTest.test": "Test key",
        "metadata.keyTest.testSource": "Test source",
        "metadata.keyTest.getKey": "Get the key",
        "metadata.keyTest.moreInfo": "More information",
        "metadata.keyTest.running": "The app tests the key",
        "metadata.keyTest.success": "The key works.",
        "metadata.keyTest.rejected": "The server did not accept the key.",
        "metadata.keyTest.missingKey": "Enter the key first.",
        "metadata.keyTest.missingAccount": "Enter the account name and the password first.",
        "metadata.keyTest.networkError": "The app could not reach the server.",
        "metadata.keyTest.dailyCap": "The source used its daily allowance. The app stops the requests for today.",
        "metadata.keyTest.failed": "The test failed.",
        "metadata.keyTest.igdbToken": "The app could not get an access token. Check the Client ID and the Client Secret.",
        "metadata.keyTest.screenScraperAccount": "The account name or the password is wrong.",
        "metadata.keyTest.screenScraperDeveloper": "The app has no developer access to ScreenScraper yet. Ask ScreenScraper for the developer credentials of the app.",
        "metadata.keyTest.launchBoxReady": "The metadata database is ready. It holds {count} games.",
        "metadata.keyTest.launchBoxMissing": "The metadata database is not on the disk. Restart the app to install it.",
        "metadata.keyTest.libretroReady": "The app holds {count} metadata files.",
        "metadata.keyTest.libretroMissing": "The app has no metadata files yet. The app reads them when it identifies a game.",
        "metadata.keyTest.mameReady": "The list of the games is ready. It holds {count} games.",
        "metadata.keyTest.mameMissing": "The list of the games is missing.",
    },
    "es.json": {
        "metadata.source.screenScraperAccount": "Nombre de la cuenta de ScreenScraper",
        "metadata.source.screenScraperPassword": "Contraseña de ScreenScraper",
        "metadata.source.retroAchievements": "RetroAchievements",
        "metadata.source.retroAchievementsNote": "La aplicación usa la clave de API web de los ajustes de Retro Achievements. Escríbela allí y pruébala aquí.",
        "metadata.source.launchbox": "LaunchBox GamesDB",
        "metadata.source.libretro": "Base de datos de Libretro",
        "metadata.source.mame": "Progetto-SNAPS",
        "metadata.help.screenScraper": "1. Crea una cuenta gratuita en screenscraper.fr. 2. Escribe aquí el nombre de la cuenta y la contraseña. El servicio no da una clave al usuario.",
        "metadata.help.igdb": "1. Crea una cuenta de Twitch. 2. Registra una aplicación en la consola de desarrolladores de Twitch. 3. Copia aquí el Client ID y el Client Secret.",
        "metadata.help.theGamesDB": "1. Entra en thegamesdb.net. 2. Abre la página de las claves de API. 3. Copia aquí la clave.",
        "metadata.help.mobyGames": "1. Crea una cuenta de MobyGames. 2. Pide una clave de API en la página de la API. 3. Copia aquí la clave.",
        "metadata.help.wikidata": "Wikidata no necesita una clave. La aplicación lee la API pública del servicio.",
        "metadata.help.retroAchievements": "1. Entra en tu cuenta de RetroAchievements. 2. Abre el panel de control. 3. Copia la clave de API web de la sección Keys.",
        "metadata.help.launchbox": "La aplicación tiene la base de datos de metadatos. La aplicación nunca descarga la base de datos completa sin tu acción.",
        "metadata.help.libretro": "La aplicación lee los archivos de metadatos de Libretro del disco. La aplicación no necesita una clave.",
        "metadata.help.mame": "La lista de los juegos viene con la aplicación. La aplicación no necesita una clave.",
        "metadata.keyTest.test": "Probar la clave",
        "metadata.keyTest.testSource": "Probar la fuente",
        "metadata.keyTest.getKey": "Obtener la clave",
        "metadata.keyTest.moreInfo": "Más información",
        "metadata.keyTest.running": "La aplicación prueba la clave",
        "metadata.keyTest.success": "La clave funciona.",
        "metadata.keyTest.rejected": "El servidor no aceptó la clave.",
        "metadata.keyTest.missingKey": "Escribe la clave primero.",
        "metadata.keyTest.missingAccount": "Escribe primero el nombre de la cuenta y la contraseña.",
        "metadata.keyTest.networkError": "La aplicación no pudo llegar al servidor.",
        "metadata.keyTest.dailyCap": "La fuente usó su cuota diaria. La aplicación detiene las peticiones por hoy.",
        "metadata.keyTest.failed": "La prueba falló.",
        "metadata.keyTest.igdbToken": "La aplicación no pudo obtener un token de acceso. Revisa el Client ID y el Client Secret.",
        "metadata.keyTest.screenScraperAccount": "El nombre de la cuenta o la contraseña no son correctos.",
        "metadata.keyTest.screenScraperDeveloper": "La aplicación todavía no tiene acceso de desarrollador a ScreenScraper. Pide a ScreenScraper las credenciales de desarrollador de la aplicación.",
        "metadata.keyTest.launchBoxReady": "La base de datos de metadatos está lista. Tiene {count} juegos.",
        "metadata.keyTest.launchBoxMissing": "La base de datos de metadatos no está en el disco. Reinicia la aplicación para instalarla.",
        "metadata.keyTest.libretroReady": "La aplicación tiene {count} archivos de metadatos.",
        "metadata.keyTest.libretroMissing": "La aplicación todavía no tiene archivos de metadatos. Los lee cuando identifica un juego.",
        "metadata.keyTest.mameReady": "La lista de los juegos está lista. Tiene {count} juegos.",
        "metadata.keyTest.mameMissing": "Falta la lista de los juegos.",
    },
    "pt.json": {
        "metadata.source.screenScraperAccount": "Nome da conta ScreenScraper",
        "metadata.source.screenScraperPassword": "Palavra-passe ScreenScraper",
        "metadata.source.retroAchievements": "RetroAchievements",
        "metadata.source.retroAchievementsNote": "A aplicação usa a chave de API web das configurações de Retro Achievements. Introduza-a lá e teste-a aqui.",
        "metadata.source.launchbox": "LaunchBox GamesDB",
        "metadata.source.libretro": "Base de dados Libretro",
        "metadata.source.mame": "Progetto-SNAPS",
        "metadata.help.screenScraper": "1. Crie uma conta gratuita em screenscraper.fr. 2. Escreva aqui o nome da conta e a palavra-passe. O serviço não dá uma chave ao utilizador.",
        "metadata.help.igdb": "1. Crie uma conta Twitch. 2. Registe uma aplicação na consola de programadores da Twitch. 3. Copie aqui o Client ID e o Client Secret.",
        "metadata.help.theGamesDB": "1. Entre em thegamesdb.net. 2. Abra a página das chaves de API. 3. Copie aqui a chave.",
        "metadata.help.mobyGames": "1. Crie uma conta MobyGames. 2. Peça uma chave de API na página da API. 3. Copie aqui a chave.",
        "metadata.help.wikidata": "O Wikidata não precisa de uma chave. A aplicação lê a API pública do serviço.",
        "metadata.help.retroAchievements": "1. Entre na sua conta RetroAchievements. 2. Abra o painel de controlo. 3. Copie a chave de API web da secção Keys.",
        "metadata.help.launchbox": "A aplicação tem a base de dados de metadados. A aplicação nunca descarrega a base de dados completa sem a sua ação.",
        "metadata.help.libretro": "A aplicação lê os ficheiros de metadados do Libretro do disco. A aplicação não precisa de uma chave.",
        "metadata.help.mame": "A lista dos jogos vem com a aplicação. A aplicação não precisa de uma chave.",
        "metadata.keyTest.test": "Testar a chave",
        "metadata.keyTest.testSource": "Testar a fonte",
        "metadata.keyTest.getKey": "Obter a chave",
        "metadata.keyTest.moreInfo": "Mais informação",
        "metadata.keyTest.running": "A aplicação testa a chave",
        "metadata.keyTest.success": "A chave funciona.",
        "metadata.keyTest.rejected": "O servidor não aceitou a chave.",
        "metadata.keyTest.missingKey": "Escreva a chave primeiro.",
        "metadata.keyTest.missingAccount": "Escreva primeiro o nome da conta e a palavra-passe.",
        "metadata.keyTest.networkError": "A aplicação não conseguiu chegar ao servidor.",
        "metadata.keyTest.dailyCap": "A fonte usou a sua cota diária. A aplicação para os pedidos por hoje.",
        "metadata.keyTest.failed": "O teste falhou.",
        "metadata.keyTest.igdbToken": "A aplicação não conseguiu obter um token de acesso. Verifique o Client ID e o Client Secret.",
        "metadata.keyTest.screenScraperAccount": "O nome da conta ou a palavra-passe não estão corretos.",
        "metadata.keyTest.screenScraperDeveloper": "A aplicação ainda não tem acesso de programador à ScreenScraper. Peça à ScreenScraper as credenciais de programador da aplicação.",
        "metadata.keyTest.launchBoxReady": "A base de dados de metadados está pronta. Tem {count} jogos.",
        "metadata.keyTest.launchBoxMissing": "A base de dados de metadados não está no disco. Reinicie a aplicação para a instalar.",
        "metadata.keyTest.libretroReady": "A aplicação tem {count} ficheiros de metadados.",
        "metadata.keyTest.libretroMissing": "A aplicação ainda não tem ficheiros de metadados. Lê-os quando identifica um jogo.",
        "metadata.keyTest.mameReady": "A lista dos jogos está pronta. Tem {count} jogos.",
        "metadata.keyTest.mameMissing": "Falta a lista dos jogos.",
    },
    "ja.json": {
        "metadata.source.screenScraperAccount": "ScreenScraper のアカウント名",
        "metadata.source.screenScraperPassword": "ScreenScraper のパスワード",
        "metadata.source.retroAchievements": "RetroAchievements",
        "metadata.source.retroAchievementsNote": "アプリは Retro Achievements の設定にある Web API キーを使います。そこで入力してから、ここでテストします。",
        "metadata.source.launchbox": "LaunchBox GamesDB",
        "metadata.source.libretro": "Libretro データベース",
        "metadata.source.mame": "Progetto-SNAPS",
        "metadata.help.screenScraper": "1. screenscraper.fr で無料アカウントを作ります。2. アカウント名とパスワードをここに入力します。このサービスはユーザーにキーを渡しません。",
        "metadata.help.igdb": "1. Twitch アカウントを作ります。2. Twitch の開発者コンソールでアプリを登録します。3. Client ID と Client Secret をここに入力します。",
        "metadata.help.theGamesDB": "1. thegamesdb.net にログインします。2. API キーのページを開きます。3. キーをここに入力します。",
        "metadata.help.mobyGames": "1. MobyGames アカウントを作ります。2. API のページで API キーを求めます。3. キーをここに入力します。",
        "metadata.help.wikidata": "Wikidata はキーを使いません。アプリは公開 API を使います。",
        "metadata.help.retroAchievements": "1. RetroAchievements アカウントにログインします。2. コントロールパネルを開きます。3. Keys の欄にある Web API キーをここに入力します。",
        "metadata.help.launchbox": "メタデータのデータベースはアプリにあります。アプリはあなたの操作なしには完全版をダウンロードしません。",
        "metadata.help.libretro": "アプリは Libretro のメタデータファイルをディスクから読みます。キーは要りません。",
        "metadata.help.mame": "ゲームの一覧はアプリに付いています。キーは要りません。",
        "metadata.keyTest.test": "キーをテスト",
        "metadata.keyTest.testSource": "ソースをテスト",
        "metadata.keyTest.getKey": "キーを取得",
        "metadata.keyTest.moreInfo": "詳細情報",
        "metadata.keyTest.running": "アプリはキーをテストしています",
        "metadata.keyTest.success": "キーは正しく動きます。",
        "metadata.keyTest.rejected": "サーバはキーを受け入れませんでした。",
        "metadata.keyTest.missingKey": "先にキーを入力してください。",
        "metadata.keyTest.missingAccount": "先にアカウント名とパスワードを入力してください。",
        "metadata.keyTest.networkError": "アプリはサーバに届きませんでした。",
        "metadata.keyTest.dailyCap": "そのソースは 1 日の上限を使いました。アプリは今日の要求を止めます。",
        "metadata.keyTest.failed": "テストは失敗しました。",
        "metadata.keyTest.igdbToken": "アプリはアクセストークンを取得できませんでした。Client ID と Client Secret を確認してください。",
        "metadata.keyTest.screenScraperAccount": "アカウント名かパスワードが違います。",
        "metadata.keyTest.screenScraperDeveloper": "アプリにはまだ ScreenScraper の開発者権限がありません。ScreenScraper にアプリの開発者認証情報を申請してください。",
        "metadata.keyTest.launchBoxReady": "メタデータのデータベースは準備できました。{count} 個のゲームがあります。",
        "metadata.keyTest.launchBoxMissing": "メタデータのデータベースがディスクにありません。アプリを再起動して設置してください。",
        "metadata.keyTest.libretroReady": "アプリには {count} 個のメタデータファイルがあります。",
        "metadata.keyTest.libretroMissing": "アプリにはまだメタデータファイルがありません。ゲームを識別する時に読みます。",
        "metadata.keyTest.mameReady": "ゲームの一覧は準備できました。{count} 個のゲームがあります。",
        "metadata.keyTest.mameMissing": "ゲームの一覧がありません。",
    },
}


def main():
    for name, additions in VALUES.items():
        path = os.path.join(ROOT, name)
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle, object_pairs_hook=OrderedDict)
        changed = False
        for key in REMOVALS:
            if key in data:
                del data[key]
                changed = True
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
