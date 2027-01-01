# Craftseeker data licences

Craftseeker's code is under the MIT License (`LICENSE`). This file covers the data in `Data.lua` and any
numbered files after it (`Data2.lua` and on), which is
generated from the sources below. Tables are named as `Data.lua` defines them. Each source keeps its licence, and its notice is reproduced here. None of these sources endorses Craftseeker.

## Overview

| Table | What it holds | Sources | Licence of the table |
| --- | --- | --- | --- |
| `BUILTIN_RATES` | Drop rates of recipe items and clams, with creature names | Drop Tables, Polestar Recorder sessions; names as in `BUILTIN_NAMES` | CC BY-SA 4.0 |
| `BUILTIN_DT`, `BUILTIN_DT_HEARD`, `BUILTIN_DT_ITEMS`, `BUILTIN_DT_IDS` | Drop Tables' loot counts behind `BUILTIN_RATES`, per creature and per install, the installs Craftseeker users heard in game since, and which items they list in full | Drop Tables, Craftseeker users | CC BY-SA 4.0 |
| `BUILTIN_GATHER` | Gathering rates of reagents: skinned creatures, mining and herb nodes, chests | Drop Tables (skinning), Polestar Recorder sessions (objects) | CC BY-SA 4.0 |
| `BUILTIN_INSTALLS`, `BUILTIN_COPIES_READ`, `BUILTIN_SET_ASIDE` | Loot and gathering counts, kept apart per Craftseeker install as it last shared them, so the addon counts each install once, how new each install's data was when read, and the records left out because their counts can't be right | Craftseeker users | MIT |
| `BUILTIN_SEEN_ZONES`, `BUILTIN_INSTALL_ZONES`, `BUILTIN_SEEN_ZONE_NAMES` | Where players saw each creature, added up, with each install's own part and the zone names they number | Craftseeker users | MIT |
| `BUILTIN_PLACES` | Where each creature is | Drop Tables, AllTheThings, Craftseeker users | CC BY-SA 4.0 |
| `BUILTIN_TRAINERS`, `BUILTIN_TRAINERS_HONORED`, `BUILTIN_VENDORS`, `BUILTIN_HONORED`, `BUILTIN_LIMITED` | Trainers and vendors, with prices, the ones at Honored apart, places and stock that sells out | EG Link, Craftseeker users, game client, WhatsTraining (MIT); names as in `BUILTIN_NAMES`; the Salt Shaker's Tanaris trainer from Wowhead's WoW: Forever pages | CC BY 4.0; facts |
| `BUILTIN_QUESTS` | Quests that teach recipes, with givers and places | AllTheThings; the givers it lacks from Craftseeker users, else Polestar's forever-db; the names it lacks from Polestar's forever-db, else WhatsTraining, else Craftseeker users | MIT; facts |
| `BUILTIN_AH` | Recipe items seen for sale on a WoW: Forever auction house | Profitmancer's public auction scans, item ids only | facts |
| `BUILTIN_TRAINED_BY` | Which trainers teach a recipe no player saw taught: the regular ones, or a specialization or special trainer | AllTheThings | MIT |
| `BUILTIN_PINS` | Map pins | EG Link, AllTheThings, Craftseeker users | CC BY 4.0 |
| `BUILTIN_SOURCES` | How each recipe is learned | WhatsTraining | MIT |
| `BUILTIN_LEARNED_AT` | Objects and creatures players learned a recipe from, with no trainer, recipe item or quest | Craftseeker users; creature names as in `BUILTIN_NAMES` | MIT |
| `BUILTIN_COSTS` | What vendors ask besides money: tokens, items or currency | Craftseeker users, AllTheThings, WhatsTraining | MIT |
| `BUILTIN_ITEM_SOURCES`, `BUILTIN_OBJECTS`, `BUILTIN_REWARDS` | Creatures, vendors, objects, quests and containers each recipe item and reagent comes from | AllTheThings, Craftseeker users, Drop Tables (the creatures seen dropping clams and other containers); the dragonscales' and clams' droppers and the Undermine Satchel from Wowhead's WoW: Forever loot counts; quest and object names AllTheThings lacks from Polestar's forever-db before Craftseeker users, and a few object names from Wowhead's WoW: Forever pages | MIT; facts |
| `BUILTIN_FISH_SKILL`, `BUILTIN_FISH_AREAS` | Fishing skill each zone needs, and its areas that differ | cmangos classic-db, OneCast | facts |
| `BUILTIN_FISH` | Zones each reagent and recipe item is fished in | AllTheThings, WhatsTraining (recipe items); Deviate Fish, Raw Plated Armorfish, Raw Sunscale Salmon, Bloated Rockscale Cod and Big-mouth Clam from Wowhead's WoW: Forever catch counts | MIT; facts |
| `BUILTIN_NODES`, `BUILTIN_NODE_ZONES`, `BUILTIN_NODE_SKILL` | Which profession opens each herb and ore node, the skill it needs, and the maps it grows on | GatherLite | MIT |
| `BUILTIN_NAMES`, `BUILTIN_LEVELS` | Creature names, levels, ranks and factions | Names: EG Link's English creature details, a few from Wowhead's WoW: Forever pages, AllTheThings, the game client, Polestar's forever-db, then the ones players recorded in EG Link, Craftseeker and Drop Tables. The rest: Drop Tables, AllTheThings, game client, Craftseeker users, and levels no other source has from Polestar's forever-db | CC BY-SA 4.0 |
| `BUILTIN`, `BUILTIN_ITEMS`, `BUILTIN_SOURCE_ITEMS`, `BUILTIN_LEARNED_WITH`, `BUILTIN_SKILL`, `BUILTIN_AREAMAPS`, `BUILTIN_CLASS`, `BUILTIN_CLASS_SIDE`, `BUILTIN_POISON_LEVELS`, `BUILTIN_COST_ITEMS`, `BUILTIN_INSTANCES`, `BUILTIN_CATEGORIES`, `BUILTIN_CATEGORY` | Recipes, items, the containers and devices reagents come from, recipes learned with another, skill colours, zone maps, class spells and those only one faction learns, the level each poison is taught at, the tokens vendors ask for, dungeon and raid names, profession window categories | Game client | Game data |
| `BUILTIN_REQUIRES`, `BUILTIN_TOOL_ITEMS`, `BUILTIN_STATIONS` | The tools and crafting station each recipe needs, which of those are stations, and the items they are or are placed by | Game client | Game data |
| `BUILTIN_GEAR`, `BUILTIN_GEAR_NAMES` | Quality and item level of gear, for the disenchant tiers of items the game hasn't loaded yet, and the names of gear players disenchanted | Game client | Game data |
| `BUILTIN_FACTIONS`, `BUILTIN_FACTION_NAMES`, `BUILTIN_FACTION_SIDE` | Which reputation each faction template belongs to, the names of those recipes ask for, and those only one side holds | Game client | Game data |
| `BUILTIN_NO_DISENCHANT` | Gear that can't be disenchanted | Game client | Game data |
| `ZONE_NAMES`, `ZONE_PARTS` | Every zone's name in each of the game's languages, so players' records read the same in all of them, and the places in them that are no zone, as caves | Game client | Game data |
| `BUILTIN_DEVICES` | Reagents made by using an item: the Salt Shaker, essences turned lesser or greater | Game client | Game data |
| `BUILTIN_NOT_SOLD` | Vendors the classic lists name for a reagent that every recorded visit showed without it | CMaNGOS classic-db, EG Link | GPL-3.0 and CC BY 4.0; facts |
| `BUILTIN_UNCONFIRMED` | Recipes no player has seen on WoW: Forever yet | Worked out from the sources above | MIT |

`BUILTIN_RATES`, the `BUILTIN_DT` tables, `BUILTIN_GATHER`, `BUILTIN_PLACES`, `BUILTIN_NAMES` and `BUILTIN_LEVELS` hold data adapted from CC BY-SA 4.0 sources, so they are shared under CC BY-SA 4.0
(https://creativecommons.org/licenses/by-sa/4.0/); anything made from them must be too. Craftseeker's own
changes to the other tables are under the MIT License, while the data they come from keeps the licence
named for it. "Craftseeker users" is what players' Craftseeker addons recorded in game and shared: game ids, names
and numbers only, never player names, and another player's record only once two players sent it.

## Drop Tables

Forever Drop Tables contributors, https://github.com/valcheffnet/DropTables, licensed under CC BY-SA 4.0.

- Used in: `BUILTIN_RATES` (loot counts), `BUILTIN_DT`, `BUILTIN_DT_HEARD`, `BUILTIN_DT_ITEMS` and `BUILTIN_DT_IDS`
  (loot counts per creature and per install, so players' newer counts add to them), `BUILTIN_GATHER` (skinning counts), `BUILTIN_PLACES` (the maps players killed each creature on), and `BUILTIN_NAMES`
  and `BUILTIN_LEVELS` (creature names and levels), and `BUILTIN_ITEM_SOURCES` (the creatures seen dropping clams and
  other containers, as ids only).
- Changed by Craftseeker: loot counts reduced to recipe items and clams, skinning counts to reagents, every creature with
  a count kept, chances worked out per looted corpse and rounded to hundredths of a percent. In the
  `BUILTIN_DT` tables, loot counts reduced to recipe items, and in `BUILTIN_DT_HEARD` to recipe items and reagents,
  install ids numbered, and the installs Craftseeker users heard in game kept where they hold more kills than the
  database.

Drop Tables' shared database carries data from three other sources, whose notices stay with it:

**Blackthornes Farmer**, harvested on the WoW Forever beta, https://github.com/Blackthornes/Blackthornes_Farmer.
Drop Tables took it from commit `43bc5ee7dada13896b358b33e6533182c36dbff0`, published under the MIT License:

```
MIT License

Copyright (c) 2026 Blackthornes

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

**Efficient Games**: Data from Efficient Games (https://efficient.games), licensed under CC BY 4.0
(https://creativecommons.org/licenses/by/4.0/). Changed by Drop Tables: only corpses looted solo and corpses
skinned without the Bountiful Harvest perk on the live servers, without quest items and items the server
doesn't show, summed over the builds and turned into Drop Tables counts.

**Everloot**: Data from Everloot (https://everloot.app), CC BY-SA 4.0. Changed by Drop Tables: only the loot
and skinning windows of creatures, without quest items, counted per install and turned into Drop Tables
counts, with names, levels and places from the NPC sightings.

## Polestar Recorder sessions

Contains data from "Polestar Recorder sessions" by the Polestar authors, https://github.com/fitzforge/polestar
(`data/codex/recorded.json`), licensed under CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/).

- Used in: `BUILTIN_RATES`, for recipe items and clams Drop Tables has no rate for, and `BUILTIN_GATHER` (mining nodes, herbs and chests).
- Changed by Craftseeker: only rows marked trusted with a chance, only recipe items and clams (`BUILTIN_RATES`) and reagents (`BUILTIN_GATHER`).

## Polestar forever-db

Polestar's WoW: Forever database by the Polestar authors, https://github.com/fitzforge/polestar (`forever-db/data`),
licensed under GPL-3.0. Facts only: no data file or code of it is shipped.

- Used in: `BUILTIN_QUESTS` and `BUILTIN_REWARDS` (quest names AllTheThings lacks, and givers Craftseeker users lack too),
  `BUILTIN_NAMES`, `BUILTIN_RATES`, `BUILTIN_TRAINERS`, `BUILTIN_VENDORS` and `BUILTIN_LEARNED_AT` (creature names EG Link's
  English details, AllTheThings and the game client lack), `BUILTIN_LEVELS` (levels no other source has) and `BUILTIN_OBJECTS`
  (names of chests and nodes AllTheThings lacks).
- Changed by Craftseeker: only quest ids, titles, giver ids, creature names and level ranges and object names taken;
  givers only from quests a creature offers.

## CMaNGOS classic-db

The CMaNGOS project's classic world database, https://github.com/cmangos/classic-db (`Full_DB`), licensed under
GPL-3.0. Facts only: no data file or code of it is shipped.

- Used in: `BUILTIN_NOT_SOLD` (which reagents each classic vendor always stocks).
- Changed by Craftseeker: only vendor ids, item ids and whether the stock runs out taken; a vendor is kept only where
  EG Link recorded its wares without the reagent.

## EG Link

Data from Efficient Games (https://efficient.games), licensed under CC BY 4.0
(https://creativecommons.org/licenses/by/4.0/): EG Link's WoW Forever trainers, vendors, NPCs and creature
details, https://github.com/JIVESCORP/eg-link-output-wowf.

- Used in: `BUILTIN_TRAINERS`, `BUILTIN_TRAINERS_HONORED`, `BUILTIN_VENDORS`, `BUILTIN_HONORED`, `BUILTIN_LIMITED`, `BUILTIN_NOT_SOLD`, the creature names in `BUILTIN_RATES` and most map pins in `BUILTIN_PINS`.
- Changed by Craftseeker: merged over every client build, reduced to recipes, recipe items and reagents, with
  prices by standing and the first recorded place and position. Where only a Honored price was seen, the full
  price is the game client's (vendors) or WhatsTraining's (trainers), if the Honored one is 10% less.

## AllTheThings

AllTheThings' WoW Forever database, https://github.com/ATTWoWAddon/AllTheThings (`.contrib/.db/forever`),
read as text and reduced to facts, under the MIT License:

```
MIT License

Copyright (c) 2026 AllTheThings WoW Addon

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

- Used in: `BUILTIN_QUESTS` (quest names, givers and places), `BUILTIN_ITEM_SOURCES`, `BUILTIN_OBJECTS` and `BUILTIN_REWARDS` (where recipe items and reagents come from),
  creature names in `BUILTIN_NAMES`, factions in `BUILTIN_LEVELS`, `BUILTIN_PLACES` (instance names and places) and the map pins in `BUILTIN_PINS`
  that EG Link has no position for, the fishing zones in `BUILTIN_FISH`, and what vendors ask besides money in `BUILTIN_COSTS`.

## GatherLite

GatherLite's node catalog and Forever node data, https://github.com/Wuild/GatherLite (`scripts/nodes.lua` and
`plugins/database/data/forever.lua`), reduced to which node
ids are ore and which are herbs, the skill levels listed for each, and how many spots each has per map, without coordinates, under the MIT License:

```
MIT License

Copyright (c) 2019 Wuild

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

- Used in: `BUILTIN_NODES` (ore nodes as Mining, herb nodes as Herbalism) and `BUILTIN_NODE_ZONES` (maps per node).

## WhatsTraining

WhatsTraining's Forever recipe files, https://github.com/fusionpit/WhatsTraining, under the MIT License:

```
MIT License

Copyright (c) 2019

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

- Used in: `BUILTIN_SOURCES` (how each recipe is learned), the Merchant's Favor prices in `BUILTIN_COSTS` no player
  recorded, the zones of recipe items that are only fished up in `BUILTIN_FISH`, quest names in `BUILTIN_QUESTS` that no
  other source has, and the list of which recipes exist on Forever.

A recipe or class spell shows only with proof that it exists on Forever: one of the sources above, a Forever
addition the Classic Era client lacks, both WoW Forever Tools and ForeverRecipes naming it with how it is
learned, its recipe item listed on a Forever auction house, or players finding it in game. Of those lists and
listings only the IDs are checked; nothing of them is shipped. The rest ship hidden, in `BUILTIN_UNCONFIRMED`,
until the game proves them.

## Game client

Recipe names and reagents (`BUILTIN`), item names and qualities (`BUILTIN_ITEMS`, and `BUILTIN_SOURCE_ITEMS` for the containers
and devices reagents come from), recipe items, automatically learned recipes and those learned with another (`BUILTIN_LEARNED_WITH`),
skill colours (`BUILTIN_SKILL`), zone maps (`BUILTIN_AREAMAPS`), zone names in every language (`ZONE_NAMES`) and the places that are no zone (`ZONE_PARTS`), faction templates (`BUILTIN_FACTIONS`), faction names and sides (`BUILTIN_FACTION_NAMES`, `BUILTIN_FACTION_SIDE`), gear that can't be disenchanted (`BUILTIN_NO_DISENCHANT`), the quality and item level of gear (`BUILTIN_GEAR`) and the names of disenchanted gear (`BUILTIN_GEAR_NAMES`), the tools
and crafting station each recipe needs (`BUILTIN_REQUIRES`, `BUILTIN_STATIONS`), the items those are or are placed by (`BUILTIN_TOOL_ITEMS`), the tokens
vendors ask for (`BUILTIN_COST_ITEMS`), poison levels (`BUILTIN_POISON_LEVELS`), and class spells with reagents (`BUILTIN_CLASS`),
with those only one faction learns (`BUILTIN_CLASS_SIDE`), come from the game client's data tables. Game data © Blizzard Entertainment, used as facts.

The 3D models in the bestiary are the game's own, drawn by the game; none is shipped. `TOO_LARGE` and `TOO_SMALL` in `Browser/Bestiary.lua` name the
model files that need more room or a larger picture, by file number, with the size and place measured from the model. Facts only.

Disenchanting (`DISENCHANT_RULES` and `DISENCHANT_TIERS` in `Compendium.lua`): the item-level tiers by quality are the client's ItemDisenchantLoot
table. Which dust, essence or shard each tier gives is the classic game's rule, checked against the cmangos
classic-db loot tables, https://github.com/cmangos/classic-db (GPL-3.0). Facts only: no data or code of it is shipped.

Fishing skill (`BUILTIN_FISH_SKILL`, and `BUILTIN_FISH_AREAS` for places without a map): each zone's base fishing skill from the same classic-db's `skill_fishing_base_level`,
as facts; fish bite from the base (1 at least) and stop getting away 95 above it. Leatrix Maps' zone list and Forever
fishing guides give the same brackets. Riverglades, Mount Hyjal, Zephras Isle, Dalaran and The Barrens come from the
catches and escapes players reported to OneCast, https://github.com/rynmon/OneCast, as facts. Skinning skill by creature level (`CS.CorpseSkill`) follows the cmangos-classic rules,
as facts.

## Read in game, not shipped

- From an installed QuestieDB, none of it stored in Craftseeker: what drops, sells, holds or rewards each item; the names, zones and map
  positions of creatures, chests and nodes; creatures' levels, ranks, factions and faction templates; quests' names, levels, zones, givers
  and the races they are for; and item names.
- Loot counts that other players' loot addons, Drop Tables among them, trade in game, read through those
  addons' own messages while playing, kept in the player's saved data and passed on to other Craftseeker users.
  No code of those addons is part of Craftseeker.
