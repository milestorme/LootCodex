# Loot Codex for WoW Forever

**Version 2.2.1 · Forever test build · Interface 16001**

Hover over a creature or lootable object to see what it can drop. Loot Codex includes a local loot database, so you can look up drops without importing individual NPCs.

## Installation

1. Close WoW Forever and extract the addon ZIP.
2. Copy the `LootCodex` folder into the Forever client's `Interface/AddOns` directory. Check that the file sits at `Interface/AddOns/LootCodex/LootCodex_Forever.toc`.
3. Start the game, enable **Loot Codex** in the AddOns list and enter the world.
4. Type `/lc options` to customise the display.

## See every drop in a tooltip

When the tooltip says **…and 2 more**, tap **Alt** while the pointer is still over the creature or object. The scrollable window stays open when you move away. It includes the visible and hidden drops in the same order, with the same filters.

Use **`/lc more`** to reopen the last shortened list, even after changing targets. **`/lc`** opens the current target's loot table, which has separate world-drop and quest filters.

## Find an item or plan a farm

- **Item Browser** — Type `/lc browse`, search for an item and select it to see known sources and drop rates.
- **Farm Finder** — Type `/lc farm` to compare NPCs and farming spots. Enter your own kills per hour for a realistic hourly estimate. The default is 60. Auction estimates depend on available price data.
- **Waypoints** — Target a creature and type `/lc way`, or try `/lc way Hogger`. This requires known spawn coordinates and either TomTom or a supported map pin.

## Commands

| Command | Action |
| --- | --- |
| `/lc options` | Open settings. |
| `/lc settings` | Print the current filters. |
| `/lc tooltip` | Toggle tooltip loot information. |
| `/lc quality 2` | Show Uncommon or better. Values range from 0 (Poor) to 5 (Legendary). |
| `/lc droprate 0.5` | Set a 0.5% minimum drop rate. Use 0 to clear the threshold. |
| `/lc rate percent`, `/lc rate onein`, `/lc rate kills` | Toggle each drop-rate format independently. |
| `/lc confidence 95` | Set the probability used to estimate kills needed for a drop. |
| `/lc pickpocket`, `/lc skinning` | Toggle extra loot for rogues or skinners. |
| `/lc minimap`, `/lc farmicon` | Toggle the main or Farm Finder minimap button. |
| `/lc help` | Show the command list. |
| `/lc reset` | Restore default settings. |

## Troubleshooting

If a drop is missing, check `/lc settings` and review the quest and world-drop options. Pinned quest items can appear above the normal list. Restricted unit information can prevent a tooltip from appearing.

Drop rates describe probabilities. A 95% kill estimate still leaves a 5% chance of getting no drop at that point. Farm Finder uses manual kill speed because the Forever client blocked the combat-log event used for automatic tracking.

## Credits

Original addon by **Coldnova**. The addon manifest credits [Wowhead Forever](https://www.wowhead.com/forever) for loot data. See [CHANGELOG.md](CHANGELOG.md) for the Forever test changes.
