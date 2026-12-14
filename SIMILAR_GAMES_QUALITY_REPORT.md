# The quality of the suggested games

Date: 14 December 2026

## 1. Summary

The similar-games engine gives a good list for most of the library. The list
is good when the target game has a series, or a narrow kind of game. The list
is weak when the target game has only a broad word, such as "Sports" or
"Arcade / Single Screen".

**The fixes work on a clean app.** A clean app has no stored metadata. The
check of a clean app rebuilds the metadata of every game from the sources. The
check then runs the real engine. The numbers below come from that check.

| Measure | The library today | A clean app before the fixes | A clean app after the fixes | A clean app after the date rule |
|---|---|---|---|---|
| Games in the library | 2 097 | 2 097 | 2 097 | 2 097 |
| Games with at least one suggestion | 2 036 (97 %) | 2 010 (95 %) | 2 003 (95 %) | 2 004 (95 %) |
| Games with a full list of 6 suggestions | 1 986 (95 %) | 1 855 | 1 930 | 1 933 |
| Games with a fine genre | 1 845 | 1 510 | 1 792 | 1 797 |
| Share of the `subgenre` signal | 76 % | 65 % | 75 % | 76 % |
| Lists with a repeated title | 0 | 131 | 0 | 0 |

The last column has the date rule of the section 6.6.1. The rule finds the
first game of a series by the date of the release. The rule gives the genre of
6 more games. The rule does not add a match with a wrong number.

The review of 15 named games gives these results.

| Measure | Before the fixes | After the fixes |
|---|---|---|
| Good suggestions in the review of 15 games | 59 of 90 (66 %) | 66 of 90 (73 %) |
| Good suggestions in the first 3 places | 33 of 45 (73 %) | 39 of 45 (87 %) |

The fixes work in both cases. The library of today has the stored metadata of
the old build. A clean app has no stored metadata. The engine reads the same
words in both cases.

Four causes of the weak lists existed. The fixes remove three of them.

1. The word "Arcade / Single Screen" names no kind of game. The app now drops
   the word when the game has another narrow word.
2. The source Wikidata wrote words that the app did not know. The app now
   knows about 100 more words.
3. The canonical names of the app hold a slash, for example "Tile-Matching /
   Block". The app split such a name. The app now reads the name as one word.
4. The source TheGamesDB wrote the wrong year for some games. The repair
   works now, but the service sends no answer until January 2027.

## 2. The method

The check uses the real engine files of the app. The check does not change the
library of the app.

The script `scripts/run_similar_quality_check.sh` reads the real library of
the app, with the metadata that the app stores today. It runs the engine for
every game of the library. It prints the measurements of the whole library. It
also prints the list of each named game.

```sh
scripts/run_similar_quality_check.sh
scripts/run_similar_quality_check.sh "Star Fox|snes" "Chrono Trigger|snes"
```

The pipe in the query names the system. The query without a pipe names the
first game that starts with the name.

The script `scripts/run_clean_app_check.sh` builds the metadata of every game
from the sources. The script uses the snapshot of LaunchBox, the platform
lists of LaunchBox, the cache of RetroAchievements, the values of Wikidata,
and the values of TheGamesDB. The script then runs the real engine. The
script does not change the library of the app.

```sh
scripts/run_clean_app_check.sh
```

The script `scripts/run_clean_app_rule.sh` does the same work with a given
version of the taxonomy. The script measures the effect of one change.

```sh
scripts/run_clean_app_rule.sh TruchiEmu/Services/Metadata/GameTaxonomy.swift
```

The review of 15 named games used this rule.

- **Good**: the game belongs to the same series, or the game is the same
  narrow kind of game from the same company and the same era.
- **Poor**: the user would not expect the game in this list.

## 3. The measurements of the whole library

### 3.1 The coverage

| Measure | Before the fixes | After the fixes |
|---|---|---|
| Games in the library | 2 097 | 2 097 |
| Games with at least one suggestion | 2 034 (96 %) | 2 036 (97 %) |
| Games with no suggestion | 63 | 61 |
| Games with 6 suggestions | 1 912 | 1 986 |
| Games with 1 to 5 suggestions | 122 | 50 |

The 61 games without a suggestion have no genre. Most of them are homebrew
games and test ROMs. The app cannot find these games in any source. The app
cannot recommend a game that it knows nothing about.

### 3.2 The signals

The engine uses these signals.

| Signal | Weight | Share before | Share after |
|---|---|---|---|
| Fine genre | 0.34 | 8 002 (67 %) | 9 232 (76 %) |
| Related games of a source | 0.55 | 1 802 (15 %) | 1 778 (14 %) |
| Broad genre | 0.14 | 1 348 (11 %) | 655 (5 %) |
| Series | 0.18 | 596 (5 %) | 358 (2 %) |
| Developer | 0.08 | 57 (0 %) | 12 (0 %) |
| Tags | 0.16 | 0 | 0 |
| Publisher | 0.03 | 0 | 0 |
| Year | 0.04 | 0 | 0 |

The publisher, the year, and the players never form the main reason of a
suggestion. They only refine the score of a suggestion.

The `related` signal gives the best result. It comes from the hubs of
RetroAchievements. It gives the first place in 514 lists (25 %).

### 3.3 The limits of the signals

| Measure | Before the fixes | After the fixes |
|---|---|---|
| Games with a fine genre | 1 579 | 1 845 |
| Average size of the group of the fine genre | 277 games | 235 games |
| Games whose group holds 30 games or more | 1 434 (90 %) | 1 644 (89 %) |
| Games without a fine genre | 455 | 191 |
| Average number of games with the same score as the last suggestion | 7 | 7 |
| Lists that hold the same title on two systems | 131 (6 %) | 0 |

The group of the fine genre is large. A game such as "Star Fox" is in a group
of 194 games. The order of the list comes from the other signals.

### 3.4 The words that the app does not know

The vocabulary of the app must know every word of a genre. A word that the app
does not know never matches the other games.

Before the fixes, 60 games had such a word. After the fixes, only 12 games
have such a word.

| Word | Games | Why the app does not use it |
|---|---|---|
| Side Scrolling | 6 | The word names the view of the game. |
| Minigames | 4 | The word names no kind of game. |
| Mystery | 2 | The word names no kind of game. |
| Non-Scrolling | 2 | The word names the view of the game. |
| Vertical-Scrolling | 2 | The word names the view of the game. |
| Multi-view | 2 | The word names the view of the game. |
| Modern | 2 | The word names no kind of game. |
| Combat | 2 | The word names no kind of game. |
| Subgenre | 2 | The word names no kind of game. |
| Top Down | 2 | The word names the view of the game. |

## 4. The check of 15 named games

Each line shows the list that the app shows in the game info window.

| Target | Good before | Good after | Note |
|---|---|---|---|
| Star Fox (snes) | 4 | 5 | The two Star Fox games are first. AcceleBrid is wrong. |
| Super Mario World (snes) | 6 | 6 | All 6 suggestions are Mario games. |
| Chrono Trigger (snes) | 5 | 6 | All 6 suggestions are Square games of 1992 to 1996. |
| Metal Gear (nes) | 0 | 3 | The list now starts with 007 GoldenEye and Perfect Dark. |
| Doom (genesis) | 0 | 3 | The genre of the game is wrong. See the section 6.5. |
| Castlevania (n64) | 6 | 6 | All 6 suggestions are Castlevania games. The signal comes from the hubs. |
| Contra - Hard Corps (genesis) | 6 | 6 | All 6 suggestions are run-and-gun games. |
| Tetris (mame) | 6 | 6 | All 6 suggestions are Tetris games. |
| NBA Jam (snes) | 2 | 2 | The 2 first suggestions are NBA Jam games. The game has only the broad word "Sports". |
| Gradius (nes) | 6 | 6 | All 6 suggestions are shoot-em-up games. |
| Pac-Man (nes) | 2 | 2 | Dig Dug is first. The 5 other suggestions are general arcade games. |
| Gauntlet (sms) | 4 | 3 | The 3 first suggestions are Gauntlet games. |
| Final Fantasy VI (snes) | 6 | 6 | All 6 suggestions are Final Fantasy games. |
| Super Metroid (snes) | 1 | 2 | The genre of the game is wrong. See the section 6.5. |
| Super Mario Kart (snes) | 5 | 4 | The list now starts with Mario Kart 64 and a clone of the game. |

The games with a weak list have no RetroAchievements ID. The app cannot use
the `related` signal for these games.

## 5. The check of a clean app

This section answers the question: do the fixes work on a clean app?

A clean app has no stored metadata. The app must find the game in a source
before it can give the game a genre. The check rebuilds that work. The check
then runs the real engine on the result.

| Measure | Before the fixes | After the fixes | After the date rule |
|---|---|---|---|
| Games that LaunchBox matched | 1 856 | 1 883 | 1 889 |
| Matches with a number that the game does not have | 29 | 4 | 4 |
| Games with at least one suggestion | 2 010 (95 %) | 2 003 (95 %) | 2 004 (95 %) |
| Games with a full list of 6 suggestions | 1 855 | 1 930 | 1 933 |
| Games with a genre | 1 897 | 1 911 | 1 916 |
| Games with a fine genre | 1 510 | 1 792 | 1 797 |
| Share of the `subgenre` signal | 65 % | 75 % | 76 % |
| Share of the `genre` signal | 11 % | 5 % | 5 % |

The result is clear. The fixes work on a clean app.

- The number of games with a fine genre goes from 1 510 to 1 797. The value
  grows by 19 %.
- The number of games with a full list of 6 suggestions goes from 1 855 to
  1 933.
- The engine uses the narrow words of the games. The share of the `subgenre`
  signal goes from 65 % to 76 %.
- The number of matches with a wrong number goes from 29 to 4.

The number of games with at least one suggestion goes down by 6. The reason is
the new name rule of LaunchBox. The rule does not use a name with another
number. Some games lose the genre of another game. These games are homebrew
games and test ROMs without a genre in any source.

The last column of the table has the date rule of the section 6.6.1. The rule
finds 6 more games. The rule does not add a match with a wrong number.

## 6. The findings

### 6.1 The catch-all genre word

The word "Arcade / Single Screen" names no kind of game. The table of the app
maps these 18 raw words of LaunchBox to this word.

- Action
- Arcade
- Field
- Gallery
- Collect
- Collect & Put
- Digging
- Defeat Enemies
- Fighter
- Surround
- Escape
- Cross
- Ladders
- Paint
- Move and Sort
- Integrate
- Jump and Touch
- Change Surface

The word has the weight of a narrow kind of game. 207 games have this word
and another narrow word. For these games, the catch-all word competes with
the narrow word.

The app now drops the catch-all word when the game has another narrow word.

| Target | List before the fix | List after the fix |
|---|---|---|
| Metal Gear (nes) | Green Beret, Circus Charlie, TMNT | 007 GoldenEye, Perfect Dark, Elevator Action |
| Road Rash 64 (n64) | Road Rash 3, Road Rash, Chase HQ, Road Rash 2 | Road Rash 3, Road Rash, Road Rash 2, Chase HQ |
| Battletoads (mame) | 5 Battletoads games, then Battlemaniacs | 6 Battletoads games |
| Pac-Man (nes) | Dig Dug, Circus Charlie, Trojan, Green Beret, Gauntlet, Paperboy | no change |

The fix changes the list of 207 games. The change helps the games that have
another narrow word. The change does not hurt the 93 games that have only the
catch-all word.

### 6.2 The words of Wikidata and of LaunchBox

The source Wikidata writes the names of the items of Wikidata. The vocabulary
of the app did not know these names. The merge service kept the names as they
are.

60 games had such a word. 59 of them came from Wikidata.

| Word | Games |
|---|---|
| adventure video game | 37 |
| first-person shooter | 22 |
| point-and-click adventure | 17 |
| platform game | 4 |
| science fiction video game | 4 |
| fighting game | 3 |
| graphic adventure game | 3 |
| puzzle video game | 2 |

These games never matched the other games. The app now knows about 100 more
words. The table below shows the words with the most games.

| Word | Games | The word of the app |
|---|---|---|
| adventure video game | 37 | Point-and-Click |
| Action-Adventure | 33 | Action Adventure |
| first-person shooter | 22 | First-Person Shooter |
| point-and-click adventure | 17 | Point-and-Click |
| Run & Gun | 16 | Run and Gun |
| 3D Platforming | 15 | 3D Platformer |
| CRPG | 10 | Dungeon Crawler |
| Collect-a-thon | 10 | Tile-Matching / Block |
| Dungeon Crawl | 10 | Dungeon Crawler |
| 2.5D Platforming | 8 | 2D Platformer |
| Third-Person Shooter | 7 | Third-Person Shooter |

The app does not map the words that name no kind of game. The words "Side
Scrolling", "Top Down", "Non-Scrolling", "Vertical-Scrolling", and
"Multi-view" name the view of the game. The words "Minigames", "Modern",
"Combat", "Mystery", and "Subgenre" name no kind of game. The app drops these
words.

After the fixes, only 12 games of the library hold a word that the app does
not know. The list of the words is in the section 3.4.

### 6.3 The round trip of the canonical names

The app stores the canonical names of the taxonomy. A canonical name can hold
a slash, for example "Tile-Matching / Block" or "Life / Pet Sim".

The app split the stored name at the slash. The app then read the words
"Tile-Matching" and "Block". The app did not know these words. The game then
had no narrow kind of game.

The app now reads a stored canonical name as one word. The app then finds the
same name again.

| Name | Games | Effect of the fix |
|---|---|---|
| Tile-Matching / Block | 83 | The games now have the narrow word "Tile-Matching / Block". |
| Life / Pet Sim | 5 | The games now have the narrow word "Life / Pet Sim". |

The fix gives a narrow word to 88 games. The fix also repairs the genre that
the app stored for these games. The next run of the metadata writes the new
value.

### 6.4 The same title appears twice in one list

131 lists (6 %) held the same title on two systems. The example was the list
of "Doom", which held "Earthworm Jim 2" for the Genesis and for the SNES.

The engine removes the target from the list. The engine now also removes a
candidate that has the same title as a candidate that is already in the list.
The engine removes the tags of the title before the comparison. The engine
then does not show "Earthworm Jim 2 (Genesis)" and "Earthworm Jim 2 (SNES)".

No list has a repeated title now.

### 6.5 The wrong values of TheGamesDB are still in the library

The fix of commit `8abd69da` stops the source from writing the values of
another game. The fix cannot repair the values that the source already wrote.
The source sends no answer until about 10 January 2027.

These games still hold a wrong value.

| Game | Wrong value | Correct value | Source of the wrong value |
|---|---|---|---|
| Star Fox (snes) | year 2003, the text of Shadow Tower Abyss | year 1993 | TheGamesDB |
| NBA Jam (snes) | year 2018 | year 1994 | TheGamesDB |
| Final Fantasy III (snes) | year 2007 | year 1994 | TheGamesDB |
| Final Fantasy II (snes) | release date 1991-07-19 | 1991-03-06 | TheGamesDB |
| Star Fox 2 (snes) | year 2017 | year 1993 | LaunchBox |
| Doom (genesis) | genre "2D Platformer; Shooter" | genre "Shooter" | TheGamesDB |

The last two lines are different cases. The snapshot of LaunchBox holds the
date of the release of 2017. The app cannot repair this value with the
snapshot. The app must use another source for this date.

The wrong genre of "Doom" makes the list weak. The list of "Doom" holds the
platformer games of the Genesis, because the genre of the target says
"2D Platformer". The list is correct for the stored genre. The genre of the
game is wrong.

The year has a low weight. The effect on the lists is small. The wrong text of
Star Fox is more visible in the game info window.

### 6.6 The name rule of LaunchBox

The app found the game of LaunchBox with a loose rule. The rule compared the
words of the names with a fuzzy match. The rule then gave the metadata of
another game to the game.

The old rule gave these wrong values.

| Name of the file | Name of LaunchBox | Effect |
|---|---|---|
| Final Fantasy IV (snes) | Final Fantasy II | The genre of another game. |
| Final Fantasy III (snes) | Final Fantasy VI | The genre of another game. |
| Rocket Knight 2 (genesis) | Sparkster | The genre of another game. |
| Strider 1 (genesis) | Phantasy Star II Text Adventure Volume 1 | The genre of another game. |
| Jikkyou World Soccer 2 (snes) | International Superstar Soccer Deluxe | The genre of another game. |
| Pitfall (gb) | Sports Illustrated: Championship Football & Baseball | The genre of another game. |
| Kakutou Denshou - F-Cup Maniax (n64) | Fighter Destiny 2 | The genre of another game. |

The app now uses a strict rule. The rule has five steps.

1. The number 1 names the first game of a series. The source can leave out the
   number. The rule then uses the game with the earliest date of the release.
   The rule finds the game "The Legend of Zelda" for the name "Zelda 1".
2. The game must have every word of the query.
3. The words of the query and the words of the game must be the same without
   the spaces. The rule then finds "Mega Man X2" for the name "Mega Man X 2".
4. A word of the query can be the start of a word of the game. The rule then
   finds "MechWarrior" for the name "MechWar".
5. The name of the game can have a subtitle. The rule then uses the name
   before the subtitle. The rule finds the game "Buriki One" for the name
   "Buriki One: World Grapple Tournament".

The rule also uses these rules.

- The game must not have a number that the query does not have. Another number
  means another game.
- The source can leave out the number of the game. The rule then uses the name
  only when the name has the same words. The first step is the exception. The
  first step uses the date of the release.
- An alternate name of LaunchBox can name another game. The rule then does not
  use that alternate name. For example, "Final Fantasy II" has the alternate
  name "Final Fantasy IV".

The number of the matches with a wrong number goes from 29 to 4 in the check
of a clean app. The rule also finds more games. The number of the games that
LaunchBox matched goes from 1 856 to 1 889.

### 6.6.1 The date rule

The first step of the rule uses the date of the release. The rule looks for the
games of the same system. The rule uses the games that have every word of the
name. The rule then takes the game with the earliest date of the release.

The rule only runs when the name of the file has the number 1. The number 1
names the first game of a series. The rule does not run for another number.
Another number names another game of the series.

The rule runs in two places. The rule runs on the full database of LaunchBox.
The rule also runs on the lists of the platforms. The full database has the
date of the release of every game.

The rule uses these rules for the order of the games.

1. A game with the same words as the name has the best rank. The rule then
   does not need the date. The rule finds the game "Castlevania" for the name
   "Castlevania 1". The list of the platforms has the wrong date for this
   game. The rule still finds it.
2. A game with the same words as the name does not exist. The rule then uses
   the game with the earliest date. The rule finds the game "The Legend of
   Zelda" for the name "Zelda 1".
3. The words of a release, such as "edition", count as new words. The rule
   then does not use the game "Mario Edition" for the name "Mario 1".

The rule fixes 6 games of the library. The check of a clean app gives these
names.

| Name of the file | Name of LaunchBox | Correct |
|---|---|---|
| Zelda 1 | The Legend of Zelda | yes |
| Lufia 1 | Lufia & the Fortress of Doom | yes |
| Chip N Dale 1 | Disney's Chip 'n Dale: Rescue Rangers | yes |
| TMNT 1 | Teenage Mutant Ninja Turtles | yes |
| The Legend of Kyrandia 1 | The Legend of Kyrandia: Book One | yes |
| Dune 1 | Dune: The Battle for Arrakis | no |

The rule also fixes one wrong match. The name "Castlevania 1" gave the game
"Castlevania 1: Fortified Army". The rule now gives the game "Castlevania".

The game "Dune 1" is the only wrong value. The list of LaunchBox has no game
"Dune" for the Sega Genesis. The list has the game "Dune: The Battle for
Arrakis". This game is the second game of the series. The source has this
wrong name. The rule gives the genre of a strategy game. The genre is correct.
The year of the game is 1994. The year of the game "Dune" is 1992.

The rule must not use a name with the initials of the words of another game.
The rule then found the game "Batsu & Terry: Makyou no Tetsujin Race" for the
name "TMNT 1". The rule now uses the initials of the first words of the name
only. The rule also needs three letters in every word. The rule then finds the
game "Teenage Mutant Ninja Turtles".

The rule has a limit. The list of the source can have no game for the first
game of the series. The rule then uses the game with the earliest date. The
game can be another game of the series. For example, the list of the Sega
Genesis has no game "Contra". The list has the game "Contra: Hard Corps". The
rule then gives the data of "Contra: Hard Corps" for the name "Contra 1". The
games with the number 1 of the library of the app do not have this problem.
The rule gives the right game for all of them. The only exception is the game
"Dune 1".

### 6.7 The games with a number in the name

The rule of LaunchBox rejects a name with another number. The rule can then
lose a game when the source leaves out the number of the game and the name of
the source has other words.

The check of a clean app gives these numbers. The name of the file is the name
of the ROM file without the extension. A number is any digit in this name.

| Group | Before the date rule | After the date rule |
|---|---|---|
| All the games | 1 883 of 2 097 (90 %) | 1 889 of 2 097 (90 %) |
| The name of the file has a number | 498 of 602 (83 %) | 504 of 602 (84 %) |
| The name of the file has no number | 1 385 of 1 495 (93 %) | 1 385 of 1 495 (93 %) |
| The name of the file ends with a number | 275 of 321 (86 %) | 280 of 321 (87 %) |
| The name of the file ends with "1" | 52 of 65 (80 %) | 57 of 65 (88 %) |

The rule works well for most of the games with a number. The rule finds these
games.

| Name of the file | Name of LaunchBox |
|---|---|
| Mortal Kombat 1 | Mortal Kombat |
| Double Dragon 1 | Double Dragon |
| Gauntlet 1 | Gauntlet |
| Secret of Mana 1 | Secret of Mana |
| Earthworm Jim 1 | Earthworm Jim |
| Ninja Gaiden 1 | Ninja Gaiden |
| Super Mario Land 1 | Super Mario Land |
| Addams Family 1 | The Addams Family |
| Goonies 1 | The Goonies |
| Duck tales 1 | DuckTales |
| Startropics 1 | StarTropics |
| Jurassic Park 1 | Jurassic Park |
| Ecco the Dolphin 1 | Ecco the Dolphin |
| Toejam & Earl 1 | ToeJam & Earl |
| Adventure Island 1 | Adventure Island |
| Sonic Advance 1 | Sonic Advance |
| Donkey Kong Country 1 | Donkey Kong Country |
| Breath of Fire 1 | Breath of Fire |

The rule loses 8 games of the library. The name of the file of these games
ends with "1". The causes of the losses are different.

| Name of the file | Cause of the loss |
|---|---|
| Tiny Toons 1 | The name of the source is "Tiny Toon Adventures". |
| RC Pro AM 1 | The name of the source is "R.C. Pro-Am". |
| Jelly Boy 1 | The title of RetroAchievements is "Jerry Boy \| Smart Ball". |
| Lost Vikings 1 | The title of RetroAchievements is "~Z~ A Cheated ROM [SNES]". |
| Civil-War-Battleset_DOS_EN_v11 | The file is a homebrew. No source has the game. |
| ISSD+WC26RC1 | The file is a homebrew. No source has the game. |
| Mega Man The Sequel Wars Episode Red v1_1 | The file is a homebrew. No source has the game. |
| egatrk31 | The name of the file uses the short name. The name of the source is "EGA Trackball". |

The date rule of the section 6.6.1 finds 5 of the 13 losses of the old rule.
The games "Zelda 1", "Lufia 1", "Chip N Dale 1", "TMNT 1", and "Dune 1" now
have the genre of their game. The game "Dune 1" has the wrong name in the
source.

The test of a loose rule shows that the rule must stay strict. A loose rule
that allows the name of the source to have other words gives 20 more matches.
The rule then gives these wrong values.

| Name of the file | Wrong name of LaunchBox |
|---|---|
| Zelda 1 | Metroid Quest |
| TMNT 3 | Teenage Mutant Ninja Turtles: Texas Edition |
| Final Fantasy III | Final Fantasy C2 |
| Ultima 6 | Ultima: The Black Gate |
| Sonic 4 | Sonic & Ashuro |
| Aliens 3 | Submarine Canyon Bomber vs Marine Aliens |

The rule must not give the data of another game to a game. The loose rule is
not in the code. The date rule gives the data of the first game of the series
instead.

## 7. The recommended actions

The actions are in this order.

| Priority | Action | Effect |
|---|---|---|
| 1 | Add the words of Wikidata and of LaunchBox to the vocabulary of the app | 70 games match the other games |
| 2 | Drop the catch-all word when the game has another narrow word | 207 games get a better list |
| 3 | Read a stored canonical name as one word | 88 games get a narrow word |
| 4 | Remove a candidate that has the same title as a candidate in the list | 131 lists lose a repeat |
| 5 | Use the strict name rule for LaunchBox | 25 wrong matches stop, 27 games get a genre |
| 6 | Use the date of the release for the first game of a series | 6 games get a genre, 1 wrong match stops |
| 7 | Store the name of the series from the hub of RetroAchievements | The series signal reaches more games |
| 8 | Use another source for the release date of Star Fox 2 | The year of the game is correct |
| 9 | Wait for the answer of TheGamesDB | The wrong years and texts are repaired |

The actions 1, 2, 3, 4, 5, and 6 are now in the code. The action 7 needs a
change of the index of the hubs. The action 8 needs a change of the source of
the years. The action 9 needs no change of the code.

## 8. How to run the checks again

The check of the engine with the list of one game.

```sh
scripts/run_similar_check.sh "Star Fox"
```

The check of the quality of all the lists.

```sh
scripts/run_similar_quality_check.sh
```

The check of the list of named games.

```sh
scripts/run_similar_quality_check.sh "Star Fox|snes" "Chrono Trigger|snes"
```

The check of a clean app.

```sh
scripts/run_clean_app_check.sh
```

The check of a clean app with a given version of the taxonomy. The script
measures the effect of one change.

```sh
scripts/run_clean_app_rule.sh TruchiEmu/Services/Metadata/GameTaxonomy.swift
```

The scripts read the library of the app and the platform lists of LaunchBox
from the folder of the app support. The scripts do not write to them.
