# Craftseeker
Craftseeker is a reagent and recipe browser for WoW: Forever, laid out like the profession window.

Alt+Click any item to see every recipe it goes into, how to learn each one, and where to get it. Alt+Click gear to see what it disenchants into.

<img alt="Start page with your reagents and professions" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/start-page.webp" />

---
What it shows:

- Recipes That Use or Make an Item
- How to Learn Every Recipe
- Reagent Sources and Drop Rates
- Prices by Reputation
- Reagent Compendium
- Bestiary of Creatures and Their Drops
- What Gear Disenchants Into
- Disenchanting for Enchanters
- Your Professions, Known and to Learn
- Profession Categories and Skill-Ups
- Alts Who Know a Recipe
- Reagent Counts Across Characters
- Shopping List
- Auction House Recipes
- Map Pins and TomTom

<img alt="A reagent with the recipes that use it and what drops it" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/item-page.webp" />

<img alt="Reagent counts on this character and its alts" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/alt-counts.webp" />

---

Workbench holds your favorites, tracked recipes, reagents and professions, Compendium lists every reagent by kind, profession or zone, and Bestiary lists the creatures of each zone that give reagents or recipes. You can search, filter, sort source tables, and hide any profession or class in the settings. Tick "Reopen where you left off" to have `/cs` bring back the page you closed, and each tab its last page after a reload.

<img alt="Reagent compendium grouped by profession" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/compendium.webp" />

<img alt="Shopping list for a tracked recipe" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/shopping-list.webp" />

<img alt="Filter menu with source, slot, tool, currency and quality filters" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/filter-menu.webp" />

<img alt="A pattern's page with what it teaches and who sells it" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/recipe-item-page.webp" />

---

A creature's page in the Bestiary shows where it lives and the reagents and recipes it gives, by loot, skinning or gathering, with the chance of each. The list can be sorted by name or level, and filtered by rank or to creatures near your level.

<img alt="A creature's page with its 3D model, where it lives and what it gives" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/bestiary.webp" />

<img alt="Creatures found by a search, listed by zone" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/bestiary-search.webp" />

Right-click a creature in a drop list to open its page, or right-click the frame of a mob you target and pick "Open bestiary". In dungeons and raids the game hides which mob it is, so the menu stays as it was. Tick "3D models in the bestiary" in the settings to see each creature in 3D.

<img alt="Open bestiary in a mob's right-click menu" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/bestiary-menu.webp" />

---

Drop rates improve as you play. Everything you loot, gather, fish and disenchant is counted and shared with other Craftseeker users. Herb, ore, skinning and fishing sources show the skill they need.

Type `/cs export` to send what you recorded to the next release, so every player gets it built in. Open the share page, paste the code and press Send; no account is needed. When you have new loot to share, a chat line reminds you while you rest at an inn or in a city. Untick "Remind me to share my data" in the settings to turn it off.

<img alt="Drop rates by creature and the herbs a reagent is gathered from" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/source-tables.webp" />

<img alt="Zones a fish is caught in and the skill each needs" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/fishing-zones.webp" />

<img alt="What a piece of gear disenchants into, with each material's chance" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/disenchants-into.webp" />

---

Vendor and trainer prices say which reputation they need, where that's known. Hover a row to see every recorded price, and whether the vendor's stock can sell out.

<img alt="Vendors with their prices and the reputation each needs" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/reputation-prices.webp" />

---

Reagents in your bags and bank get one tooltip line saying how many recipes use them.

<img alt="The one line Craftseeker adds to a reagent's tooltip" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/tooltip.webp" />

---

With [QuestieDB](https://github.com/Questie/QuestieDB) installed, Craftseeker also lists the creatures, vendors, chests and quests it knows.

---

## Commands:

- ` /cs ` — Open Craftseeker
- ` /cs <item link, ID or name> ` — Look up an item or recipe
- ` /cs options ` — Open the settings
- ` /cs minimap ` — Show / hide the minimap button
- ` /cs share ` — Turn sharing on / off
- ` /cs status ` — Check whether sharing works
- ` /cs export ` — Share your data for the next release
- ` /cs report ` — Details for a bug report, as text to copy
- ` /cs stats ` — What's been learned so far
- ` /cs profiler ` — Open the profiler
- ` /cs reset ` — Wipe learned data; keeps favorites and settings

---

## FAQ

**Q: Why are some drop rates missing?**

**A:** A rate shows once someone has looted that creature. Rare drops fill in as more players loot. Creatures with no drops yet are folded under the list.

<br>

**Q: Why don't I see the opposite faction's recipes?**

**A:** They come from the opposite faction's trainers, vendors or quests, so they're hidden. Recipes either faction can buy at the auction house show for both. Tick "Show opposite faction" in the settings to list the rest.

<br>

**Q: Why is a recipe I found missing?**

**A:** Recipes no player has seen on WoW: Forever yet stay hidden until you or two other Craftseeker users find them in game. Tick "Show unconfirmed recipes" in the settings to list them in grey.

<br>

**Q: How do I know which recipes I already know?**

**A:** Known recipes get a check mark, and "Already known" in the Filter menu lists only those. A blue name means one of your alts knows it — hover it to see who.

<br>

**Q: Sharing doesn't seem to work.**

**A:** Run `/cs status` to see whether sharing works and what it brought this session. "Show debug messages" in the settings adds the routes used and prints more.

<br>

**Q: What does `/cs export` send?**

**A:** Only what Craftseeker recorded, plus other players' data it received through sharing. Never your characters, bags, favourites or settings.

---

## Data and licensing

The code is MIT (`LICENSE`). The data comes from Forever Drop Tables, Polestar's Recorder sessions, AllTheThings, EG Link by Efficient Games, WhatsTraining, GatherLite, the game client and the players who share with Craftseeker. `DATA-NOTICES.md` lists every source, its licence and what Craftseeker changed. Each library keeps its own licence in `Libs`.

Made for WoW: Forever.
