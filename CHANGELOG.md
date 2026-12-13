# Sharpie's Gear Judge [XP Bar] - Version History

## 🚀 v1.3.0

### ✨ New
- The Gear Judge minimap button's tooltip shows the XP to your next level and, once the session has some XP, the time to level (needs core 3.12.0).
- An **XP Tracker** card on the Gear Judge Home page: XP, rested XP, XP per hour and time to level (needs core 3.12.0). Your XP shows as a bar, with rested XP as a lighter piece after it.

### 🐛 Fixes
- A level-up in combat waits until the fight ends to check your bags.
- Two level-ups close together: the second Ding popup no longer closes early.

## 🚀 v1.2.0

### ✨ New
- Works with **Sharpie's Leveling Guide** (WoW Forever). With the guide installed:
  - A sky-blue section on the bar shows where the quests the guide sends you to next will take you, beyond the quests you've already finished.
  - When the guide asks you to reach a level before moving on, a marker on the bar shows the spot, and the tooltip gives the XP and the time left to get there.
  - The tooltip shows the steps left in the guide's chapter and about how long they will take.
  - The guide shows the bar's XP per hour, so both agree.
  - New options: show the guide's turn-ins on the bar, and their color.

### 🔧 Changed
- Rested XP is now a strip along the bottom of the bar, so the quest turn-in sections keep their own colors.

---

## 🚀 v1.1.9

### 🐛 Fixes
- The gear score log of a character saved while the game gave no realm name moves to the real realm once it's known (needs Gear Judge 3.9.4).

---

## 🚀 v1.1.8

### 🐛 Fixes
- WoW Forever: your XP history no longer looks reset on logins where the game gives no realm name (needs Gear Judge 3.7.0).

---

## 🚀 v1.1.7

### 🐛 Fixes
- WoW Forever: the stat weight warning listed stats you already value as "now valued". Forever's weights change a little every level, so it no longer warns about a step that isn't there.
- The warning's weights are rounded to two decimals.
- The gear score gain for the level counts only item changes, not weights that moved with your gear or talents.

---

## 🚀 v1.1.6

### 🐛 Fixes
- The session (time, XP per hour, kills and quests) now carries on through a `/reload`. Logging in still starts a new one.

---

## 🚀 v1.1.5

### 🐛 Fixes
- Small upgrades now count as upgrades, the same as on Gear Judge's tooltip (they needed more than +0.1).

---

## 🚀 v1.1.4

### 🎨 New Look
- Matches Gear Judge's new window: colored section titles, slimmer bars and your class color as the accent.

---

## 🚀 v1.1.3

### 🌍 Translations
- **Translated**: The XP Bar is now translated into every language WoW Forever launches with: German, Spanish (Spain and Latin America), French, Brazilian Portuguese, Russian, Korean and Traditional Chinese.

### ⚡ Performance
- **Lighter Stats Box**: The stats box redraws every second to keep the session timer ticking, and it re-laid out every line each time. Now only the lines that changed are redrawn (usually just the session time).

### 🐛 Bug Fixes
- **Fixed: Auto-Hide During Combat Didn't Stay Hidden**: Every XP gain in combat brought the bar and stats box back. They now stay hidden until combat ends and reappear afterwards.
- **Fixed: Korean Kill Tracking**: On Korean clients kills were never counted, because the kill message contains grammar markers the tracker didn't understand. Kill XP messages now match in every language.
- **Fixed: Opacity Slider and Stats Box**: The Background Opacity slider changed only the bar; it now changes the stats box too.
- **Fixed: Characters With the Same First Name**: WoW Forever names have two parts, and characters sharing a first name shared one gear score history. Each character now keeps its own.

---

## 🚀 v1.1.2

### 🖼️ Options Redesigned for the Bigger Window
- Gear Judge 3.2.0 makes the main window wider, and the XP Tracker options now sit in three columns: what the bar shows and when (left), size, opacity and colours (middle), and Gear Judge Integration (right).
- The width, height and opacity sliders are wider, so they are easier to set precisely.
- The five colour swatches are one list under the sliders. Before, the last one (Quest Turn-In Color) hung off the bottom of the page.
- The text-format button has a tooltip explaining the cycle (both, raw XP, percent, none).
- **Fixed: Quest Turn-In Projection Never Showed on Forever**: Forever uses the modern quest log functions and has none of the classic ones (`GetQuestLogTitle`, `SelectQuestLogEntry`), so the scan for ready quests stopped before it started: no projection on the bar, no quest-colour section, and no upgrade count for quest rewards. The scan now uses the modern quest log when the game has it, and the classic one otherwise.
- **Fixed: Colour Swatches Showed White**: The swatch frame was drawn on top of the colour, so each swatch looked white with a thin coloured rim. The colour now fills the box.
## 🚀 v1.1.1

### 🐛 Bug Fixes
- **Loads on WoW Forever**: The Forever client reads the plain `.toc` file, which only listed the TBC client, so the XP Bar showed as Incompatible. It now lists both.

## 🚀 v1.0.1

### ⚔️ Gear Judge Integration
- **Upgrades Waiting in Your Bags**: Scans your bags for items SGJ rates as upgrades but that you're too low level to equip. The tooltip lists them by unlock level, and when one unlocks at the next level its icon sits at the end of the bar.
- **Level-Up Gear Alert**: On level-up, a "Ding!" alert lists the bag upgrades you can now equip (also printed to chat as clickable links) and any unspent talent points. Left-click opens your bags; right-click dismisses it.
- **Stat Weight Change Warning**: Within 2 levels of a leveling weight band change (e.g. 20 -> 21), the tooltip shows the likely new profile and the biggest weight changes, so you know which items may re-rank. When a profile changes name between bands (Paladin DPS: `Leveling_41_51` -> `Leveling_Ret_52_59`), the warning uses the next band's profile that doesn't continue from an earlier band.
- **Mail/Plate Training Look-Ahead**: Warriors and Paladins (Plate) and Hunters and Shamans (Mail) now see those items under "Upgrades Waiting" before 40, marked "Train Mail at 40". At 40, the level-up alert reminds you to visit your trainer.
- **Upgrades Waiting Only Looks 5 Levels Ahead**: Items that unlock more than 5 levels away, or above the realm's level cap, are no longer listed. At level 20, Mail you can't train until 40 no longer shows up.
- **Stats Box Matches the Tooltip**: The standalone box and the bar's tooltip are built from the same list of lines, so the box now shows everything the tooltip does (rested plan, full upgrade list, weight warning, quest details). It resizes to fit, supports Shift-click to reset, and the level-up alert anchors to the box when the bar is hidden.
- **Quest Turn-In Projection**: Adds up completed quests in your log. A translucent gold section on the bar shows where you'll land after turning them in, and the tooltip says how many of them reward an upgrade and whether turning them in will level you. Quests under collapsed quest log headers aren't counted.
- **Gear Score Tracking**: Shows your SGJ character score and how much it grew this level. It's logged per level for each character.
- **Rested XP Planning**: The tooltip shows how much of the level your rested XP covers and roughly how many kills it lasts.
- **New Options**: A "Gear Judge Integration" column in the XP Tracker tab toggles each feature, plus a new Quest Turn-In color swatch.

### 🐛 Bug Fixes
- **Session Reset**: `SGJ_ResetXPSession` was defined twice, and the second copy didn't reset kill/quest counts or refresh the bar.
- **Quest XP Tracking Never Worked**: `CHAT_MSG_SYSTEM` was handled but never registered. Quest XP now comes from `QUEST_TURNED_IN` where the client has it, and chat parsing is the fallback.
- **Session Reset on Every Loading Screen**: Zoning or entering an instance restarted the session timer without clearing its totals, which inflated XP/hour. The session now starts once per login.
- **XP Lost on Level-Up**: Leftover XP from the previous level was calculated with the new level's max XP.
- **Hardcoded Level 70 Cap**: The bar stayed visible at max level on Era and Forever. It now uses the client's max level.
- **Localized Kill Parsing**: Kill and quest messages are matched using the client's own message formats, so tracking works on non-English clients.
- **Forever / Era TOCs**: Added `SharpiesGearJudge_XP_Forever.toc` and `SharpiesGearJudge_XP_Vanilla.toc` so the plugin isn't flagged out of date on those clients.
- **Cleanup**: Removed the unused `L1`-`L7` stats-box font strings and the duplicate drag handlers.

## 🚀 v1.0.0

### ✨ Features & Updates
- **Rested XP UI Updates**: Upgraded the visual tracking of the experience bar. The bar now draws a classic, translucent blue "tail" extending outward to show exactly where your rested XP ends.
- **Rested Tooltips**: Added exact Rested XP mathematical data directly into the tooltip when hovering over the experience bar.