# The quality of the suggested games

Date: 13 December 2026

## 1. Summary

The similar-games engine gives a good list for most of the library. The list is
good when the target game has a series, or a narrow kind of game. The list is
weak when the target game has only a broad word, such as "Sports" or
"Arcade / Single Screen".

The review of 15 named games gives these results.

| Measure | Result |
|---|---|
| Suggestions in the whole library | 11 805 |
| Suggestions with a strong signal | 10 442 (88 %) |
| Suggestions with the `related` signal | 1 802 (15 %) |
| Games with at least one suggestion | 2 034 of 2 097 (96 %) |
| Games with a full list of 6 suggestions | 1 912 (91 %) |
| Good suggestions in the review of 15 games | 59 of 90 (66 %) |
| Good suggestions in the first 3 places | 33 of 45 (73 %) |

Three clear causes of the weak lists exist.

1. The word "Arcade / Single Screen" names no kind of game. LaunchBox says
   "Action" for many games. The app maps 18 raw words to this one word. The
   word has the weight of a narrow kind of game. 300 games have this word.
2. The source Wikidata writes words that the app does not know. 60 games have
   a word such as "adventure video game". These games never match the other
   games.
3. The source TheGamesDB wrote the wrong year for some games. The repair
   works now, but the service sends no answer until January 2027.

## 2. The method

The check uses the real engine files of the app. The check reads the real
library of the app, with the metadata that the app stores today. The check
does not change the library.

The new script `scripts/run_similar_quality_check.sh` does this work. It runs
the engine for every game of the library and it prints the measurements of the
whole library. It also prints the list of each named game.

```sh
scripts/run_similar_quality_check.sh
scripts/run_similar_quality_check.sh "Star Fox|snes" "Chrono Trigger|snes"
```

The pipe in the query names the system. The query without a pipe names the
first game that starts with the name.

The review of 15 named games used this rule.

- **Good**: the game belongs to the same series, or the game is the same
  narrow kind of game from the same company and the same era.
- **Poor**: the user would not expect the game in this list.

## 3. The measurements of the whole library

### 3.1 The coverage

| Measure | Value |
|---|---|
| Games in the library | 2 097 |
| Games with at least one suggestion | 2 034 (96 %) |
| Games with no suggestion | 63 |
| Games with 6 suggestions | 1 912 |
| Games with 1 to 5 suggestions | 122 |
| Games without any genre word | 120 |

The 63 games without a suggestion are a small part of the library. 53 of these
games have no genre. Most of them are homebrew games and test ROMs. The app
cannot find these games in any source. The other 10 games have a genre that
no other game shares. The app does not know these words either.

### 3.2 The signals

The engine uses these signals.

| Signal | Weight | Share of the suggestions |
|---|---|---|
| Fine genre | 0.34 | 8 002 (67 %) |
| Related games of a source | 0.55 | 1 802 (15 %) |
| Broad genre | 0.14 | 1 348 (11 %) |
| Series | 0.18 | 596 (5 %) |
| Developer | 0.08 | 57 (0 %) |
| Tags | 0.16 | 0 |
| Publisher | 0.03 | 0 |
| Year | 0.04 | 0 |

The publisher, the year, and the players never form the main reason of a
suggestion. They only refine the score of a suggestion.

The `related` signal gives the best result. It comes from the hubs of
RetroAchievements. It gives the first place in 513 lists (25 %).

### 3.3 The limits of the signals

| Measure | Value |
|---|---|
| Games with a fine genre | 1 579 |
| Average size of the group of the fine genre | 277 games |
| Games whose group holds 30 games or more | 1 434 (90 %) |
| Games without a fine genre | 455 |
| Average number of games with the same score as the last suggestion | 7 |
| Lists that hold the same title on two systems | 131 (6 %) |

The group of the fine genre is large. A game such as "Star Fox" is in a group
of 194 games. The order of the list comes from the other signals.

## 4. The check of 15 named games

Each line shows the list that the app shows in the game info window.

| Target | Good | Poor | Note |
|---|---|---|---|
| Star Fox (snes) | 4 | 2 | The two Star Fox games are first. R-Type III and AcceleBrid are wrong. |
| Super Mario World (snes) | 6 | 0 | All 6 suggestions are Mario games. |
| Chrono Trigger (snes) | 5 | 1 | All 6 suggestions are Square games of 1992 to 1996. The third suggestion is the same game as the second. |
| Metal Gear (nes) | 0 | 6 | The list holds Green Beret and Circus Charlie. The game has no other stealth game in the library. |
| Doom (genesis) | 0 | 6 | The genre of the game is "2D Platformer; Shooter". The list holds Earthworm Jim and Gunstar Heroes. |
| Castlevania (n64) | 6 | 0 | All 6 suggestions are Castlevania games. The signal comes from the hubs. |
| Contra - Hard Corps (genesis) | 6 | 0 | All 6 suggestions are Contra games. |
| Tetris (mame) | 6 | 0 | All 6 suggestions are Tetris games. |
| NBA Jam (snes) | 2 | 4 | The 2 first suggestions are NBA Jam games. The 4 other suggestions are WWF games and a pool game. |
| Gradius (nes) | 6 | 0 | All 6 suggestions are shoot-em-up games. |
| Pac-Man (nes) | 2 | 4 | Dig Dug is first. The 5 other suggestions are general arcade games. |
| Gauntlet (sms) | 4 | 2 | The 3 first suggestions are Gauntlet games. |
| Final Fantasy VI (snes) | 6 | 0 | All 6 suggestions are Final Fantasy games. |
| Super Metroid (snes) | 1 | 5 | Metroid is first. The 5 other suggestions are general platformer games. |
| Super Mario Kart (snes) | 5 | 1 | Mario Kart 64 is first. The other suggestions are Nintendo racing games. |

The 3 games with a weak list have no RetroAchievements ID. The app cannot use
the `related` signal for these games.

## 5. The findings

### 5.1 The lists are good when the game has a series

The `related` signal comes from the hubs of RetroAchievements. The index holds
1 380 series hubs with 19 603 games. The library holds 1 101 different
RetroAchievements IDs. 666 of these games are in the index. 536 of these games
have a list of related games.

The lists of Castlevania, Contra, Tetris, Battletoads, Final Fantasy, Mario,
Gauntlet, and Ys are all correct. These games are in a hub that holds another
game of the library.

### 5.2 The lists are weak when the game has only a broad word

The games NBA Jam, Super Metroid, Pac-Man, and Doom have only a broad word.
"Sports" has 324 games. "Arcade / Single Screen" has 300 games. The engine
must then use the developer, the publisher, and the year. These signals are
weak.

### 5.3 The catch-all genre word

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

The test build shows the effect. The test build drops the catch-all word when
the game has another narrow word.

| Target | List now | List with the test build |
|---|---|---|
| Metal Gear (nes) | Green Beret, Circus Charlie, TMNT | 007 GoldenEye, Perfect Dark, Elevator Action |
| Road Rash 64 (n64) | Road Rash 3, Road Rash, Chase HQ, Road Rash 2 | Road Rash 3, Road Rash, Road Rash 2, Chase HQ |
| Battletoads (mame) | 5 Battletoads games, then Battlemaniacs | 6 Battletoads games |
| Pac-Man (nes) | Dig Dug, Circus Charlie, Trojan, Green Beret, Gauntlet, Paperboy | no change |

The test build changes the list of 207 games. The change helps the games that
have another narrow word. The change does not hurt the 93 games that have only
the catch-all word.

### 5.4 The words of Wikidata and of LaunchBox are not in the vocabulary

The source Wikidata writes the names of the items of Wikidata. The vocabulary
of the app does not know these names. The merge service keeps the names as
they are.

60 games have such a word. 59 of them come from Wikidata.

| Word | Games |
|---|---|
| adventure video game | 27 |
| point-and-click adventure | 4 |
| platform game | 3 |
| fighting game | 3 |
| science fiction video game | 3 |
| puzzle video game | 2 |
| graphic adventure game | 2 |
| shoot 'em up | 2 |

These games never match the games of the library. The words "adventure video
game" and "point-and-click adventure" must map to "Point-and-Click" and
"Adventure".

10 more games have a word of LaunchBox that no other game shares. These games
have no suggestion at all.

| Word | Game |
|---|---|
| first-person shooter | starlstr (mame) |
| Sliding Puzzle | agress (mame) |
| athletics video game | hyperspt (mame) |
| Business Simulation | Aerobiz Supersonic (genesis) |
| Tactical shooting | Rescue - The Embassy Mission (nes) |
| Action-Puzzle | Fushigi no Oshiro Pit Pot (sms) |
| Chess | Sega Chess (sms) |
| Real Time Tactics | Commandos (genesis) |
| Light-Phaser Game | Rescue Mission (sms) |
| Platform Fighting | Super Smash Bros. (n64) |

### 5.5 The wrong values of TheGamesDB are still in the library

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

The last line is a different case. The snapshot of LaunchBox holds the date of
the release of 2017. The app cannot repair this value with the snapshot. The
app must use another source for this date.

The year has a low weight. The effect on the lists is small. The wrong text of
Star Fox is more visible in the game info window.

### 5.6 The same title appears twice in one list

131 lists (6 %) hold the same title on two systems. The example is the list of
"Doom", which holds "Earthworm Jim 2" for the Genesis and for the SNES.

The engine removes the target from the list. The engine does not remove a
candidate that has the same title as a candidate that is already in the list.

### 5.7 The games without a suggestion

63 games have no suggestion. 53 of these games have no genre at all. The
source that has the genre of the game does not know the game. The app cannot
recommend a game that it knows nothing about.

The other 10 games have a genre that no other game shares. The list of these
words is in the section 5.4. The app must know these words.

## 6. The recommended actions

The actions are in this order.

| Priority | Action | Effect |
|---|---|---|
| 1 | Add the words of Wikidata and of LaunchBox to the vocabulary of the app | 70 games match the other games |
| 2 | Drop the catch-all word when the game has another narrow word | 207 games get a better list |
| 3 | Remove a candidate that has the same title as a candidate in the list | 131 lists lose a repeat |
| 4 | Store the name of the series from the hub of RetroAchievements | The series signal reaches more games |
| 5 | Use another source for the release date of Star Fox 2 | The year of the game is correct |
| 6 | Wait for the answer of TheGamesDB | The wrong years and texts are repaired |

The action 1, the action 2, and the action 3 need a small change of the code.
The action 4 needs a change of the index of the hubs. The action 5 needs a
change of the source of the years. The action 6 needs no change of the code.

## 7. How to run the checks again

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
