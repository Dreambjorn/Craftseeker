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
- What Gear Disenchants Into
- Disenchanting for Enchanters
- Your Professions, Known and to Learn
- Profession Categories and Skill-Ups
- Alts Who Know a Recipe
- Reagent Counts Across Characters
- Shopping List
- Auction House Recipes
- Map Pins and TomTom

<img alt="A recipe with its reagents, trainers and where to get a reagent" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/item-page.webp" />

<img alt="Reagent counts on this character and its alts" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/alt-counts.webp" />

---

Workbench holds your favorites, tracked recipes, reagents and professions, while Compendium lists every reagent by kind or zone. You can search, filter, sort source tables, and hide any profession or class in the settings. Tick "Reopen where you left off" to have `/cs` bring back the page you closed.

<img alt="Shopping list with the cheapest vendor" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/shopping-list.webp" />

<img alt="Filter menu with source and slot filters" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/filter-menu.webp" />

<img alt="A pattern's page with what it teaches and who sells it" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/recipe-item-page.webp" />

---

Drop rates improve as you play. Every loot, gathered node, disenchant and catch is counted and shared with other Craftseeker users online, who pass it on to players you never meet. Rates also count tries that didn't give the item. Disenchant chances add up items of one quality and level band, or show each item on its own.

<img alt="Drop rates by creature and the containers a reagent comes from" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/source-tables.webp" />

<img alt="Zones a fish is caught in" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/fishing-zones.webp" />

<img alt="What a piece of gear disenchants into, with each material's chance" src="https://raw.githubusercontent.com/Dreambjorn/Craftseeker/main/.github/images/disenchants-into.webp" />

---

Vendor and trainer prices say which reputation they need, where that's known. Hover a row to see every recorded price.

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
- ` /cs stats ` — What's been learned so far
- ` /cs profiler ` — Open the profiler
- ` /cs reset ` — Wipe learned data; keeps favorites and settings

---

## FAQ

**Q: Why are some drop rates missing?**

**A:** A rate shows once someone has looted that creature. Rare drops fill in as more players loot.

<br>

**Q: Why don't I see the opposite faction's recipes?**

**A:** They come from the opposite faction's trainers, vendors or quests, so they're hidden. Recipes either faction can buy at the auction house show for both. Tick "Show opposite faction" in the settings to list the rest.

<br>

**Q: Why is a recipe I found missing?**

**A:** Recipes no player has seen on WoW: Forever yet stay hidden until you or two other Craftseeker users find them in game. Tick "Show unconfirmed recipes" in the settings to list them in grey.

<br>

**Q: How do I know which recipes I already know?**

**A:** Known recipes get a check mark. A blue name means one of your alts knows it — hover it to see who.

<br>

**Q: Sharing doesn't seem to work.**

**A:** Run `/cs status` to see whether sharing works and what it brought this session. "Show debug messages" in the settings adds the routes used and prints more.

---

## Credits

- Drop rates and skinning: Forever Drop Tables contributors, https://github.com/valcheffnet/DropTables (CC BY-SA 4.0), and the Polestar authors' Recorder sessions, https://github.com/fitzforge/polestar (CC BY 4.0). The rate, gathering and creature-place tables are shared under CC BY-SA 4.0.
- Drop Tables' database also carries data from Blackthornes Farmer, https://github.com/Blackthornes/Blackthornes_Farmer (MIT), and Everloot, https://everloot.app (CC BY-SA 4.0).
- Recipe sources: WhatsTraining, https://github.com/fusionpit/WhatsTraining (MIT).
- Which profession opens each herb and ore node: GatherLite, https://github.com/Wuild/GatherLite (MIT).
- Trainers, vendors and creature names: Data from Efficient Games (https://efficient.games), licensed under CC BY 4.0.
- Creature places, quest names and givers, fishing zones: AllTheThings, https://github.com/ATTWoWAddon/AllTheThings (MIT).
- Libraries: Ace3, CallbackHandler, LibStub, LibDataBroker, LibDBIcon, ChatThrottleLib and LibDeflate, each under its own licence in its `Libs` folder or file header; LibDataBroker states none.
- Full notices: `DATA-NOTICES.md`.

## License
The code is MIT (`LICENSE`); data licences are in `DATA-NOTICES.md`.

Made for WoW: Forever.
