# Loot Codex changelog

## Unreleased — WoW Forever test builds

**15 December 2026 · Based on Coldnova’s 2.2.1 · Interface 16001**

These entries cover the local Forever patches in newest-first order. The addon version remains 2.2.1.

### Target-frame tooltip refresh

- Moved loot rendering into the unit tooltip rebuild so the target frame can display drops immediately. The previous polling delay could leave the tooltip briefly empty between refreshes.
- Prefer the tooltip's unit GUID or unit token when the mouseover unit is unavailable or out of date.
- Retained a first-frame fallback for objects and clients without a unit callback. Reuse formatted lines for up to half a second during repeated refreshes.

### Expanded drop lists

- Added **Tap Alt to view all** to shortened creature and object drop lists. The scrollable window keeps the tooltip's filters, order and pinned quest items.
- Added `/lc more` to reopen the last shortened list after moving the pointer away. The existing `/lc` command still uses the current target.

### Performance

- Shared identical database rows while preserving all 349,286 NPC drop entries and their order.
- Reused visible rows in the loot window, Item Browser, Farm Finder and Spots. Existing display limits remain 500 browser results and 300 farm results.
- Pre-sorted the item catalogue and reused search results until newly available item data requires a refresh.
- Reduced repeated source lookups in item tooltips and skipped unnecessary icon updates for closed windows.

### Forever compatibility and fixes

- Removed Farm Finder's blocked combat-log registration and automatic kill-speed measurement. The saved manual kills-per-hour setting still drives hourly estimates.
- Added checks for restricted values before reading unit identifiers and quest text.
- Prevented duplicate loot sections when another addon adds tooltip lines.
- Restored delayed item icon updates and saved the main minimap button position.
- Preserved fractional drop rates and filter thresholds. Applied the minimum drop rate to the main hover list while retaining priority for pinned quest items.

### Verification

Simulated tests covered 500 consecutive unit tooltip rebuilds without missing or duplicate loot lines. The Unliving Resident test displayed all seven matching drops after pressing Alt. Database comparison, scrolling, quest and price-refresh checks also passed.

**Pending in-game verification** — Hover over the target portrait and name on WoW Forever. Check that the tooltip stays steady through repeated updates and that Alt opens the full list.
