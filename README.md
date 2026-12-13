# Sharpie's Gear Judge - XP Bar

**Version 1.3.0** | Requires **Sharpie's Gear Judge** | Works on **WoW Forever**, **Classic Era** and **TBC Anniversary**

A lightweight, gear-aware experience bar plugin built for **Sharpie's Gear Judge (SGJ)**.

## 🌟 Features

- **Dynamic Tracking**: Tracks your current experience, with optional milestone ticks or classic 20-segment brackets.
- **Rested Strip**: A blue strip along the bottom of the bar shows exactly where your Rested XP ends.
- **Precision Tooltips**: Hover the bar for current XP, XP remaining, Rested XP (how much of the level it covers and roughly how many kills it lasts), and session stats: session time, XP per hour, estimated time to level, and kill and quest XP.
- **Standalone Stats Box**: Optionally show everything from the tooltip in a box of its own. Shift-click it to reset the session. The session carries on through a `/reload`; logging in starts a new one.
- **Native Integration**: Ties into the core SharpiesGearJudge addon for a cohesive HUD experience. The Gear Judge minimap button's tooltip shows your XP to go and time to level, and the Home page has an XP card.

### ⚔️ Gear-Aware Leveling
- **Upgrades Waiting in Your Bags**: See which bag items SGJ rates as upgrades once you reach their level, looking up to 5 levels ahead. The next one shows as an icon at the end of the bar.
- **Mail/Plate Look-Ahead**: Before 40, Warriors and Paladins see Plate (and Hunters and Shamans see Mail) under Upgrades Waiting, with a reminder to visit your trainer at 40.
- **Level-Up Gear Alert**: A "Ding!" alert lists the upgrades you can equip now (also in chat as clickable links) and any unspent talent points. Left-click opens your bags; right-click dismisses it.
- **Stat Weight Change Warning**: A heads-up before your leveling weights change, with the stats that shift the most, so you know which items may re-rank.
- **Quest Turn-In Projection**: A gold section on the bar shows where your completed quests will take you, and the tooltip says which of them reward an upgrade and whether turning them in will level you. Works on WoW Forever too.
- **Gear Score Tracking**: Your SGJ character score and how much it has grown this level, logged per level for each character.

### 🗺️ Sharpie's Leveling Guide (WoW Forever)
With **Sharpie's Leveling Guide** installed:
- **The guide's next turn-ins**: a sky-blue section on the bar shows where the quests the guide sends you to next will take you.
- **The guide's level goal**: a marker on the bar, with the XP and the time left to get there.
- **Chapter progress**: the steps left in the guide's chapter and about how long they will take.
- **One XP per hour**: the guide shows the bar's, so both agree.

## 🎛️ Options

Open Sharpie's Gear Judge (`/sgj`) and click the **XP Tracker** tab:
- **What the bar shows and when**: show the main bar, the standalone stats box, milestone ticks or 20-segment brackets, hide the Blizzard XP bar, auto-hide during combat, lock frames, and the bar text (both, raw XP, percent or none).
- **Size and Look**: bar width, height and background opacity, plus normal, rested, quest turn-in, Leveling Guide turn-in and text colors.
- **Gear Judge Integration**: turn each gear-aware feature on or off.

## 🌍 Translations

The XP Bar is translated into English, German, Spanish (Spain and Latin America), French, Brazilian Portuguese, Russian, Korean and Traditional Chinese.

## ⚙️ Installation

1. Ensure the core **SharpiesGearJudge** addon is installed.
2. Drop the `SharpiesGearJudge_XP` folder into your `Interface/AddOns` directory.
3. Enable the plugin on your character select screen.

## 💬 Feedback

Found a bug? Come say hi on the **[Discord](https://discord.gg/aYmhmtGxYs)**.

## 📝 Changelog

Please see the [CHANGELOG.md](CHANGELOG.md) file for a detailed history of updates and fixes.
