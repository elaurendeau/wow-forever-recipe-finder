# PRD: WoW Forever Recipe Finder

**Owner:** elaurendeau
**Last updated:** 2026-11-27

**Related docs:** [ARCHITECTURE.md](ARCHITECTURE.md) (resilience & system design) · [DATA_SOURCES.md](DATA_SOURCES.md) (verified external sources: Warcraft Wiki pattern/reagent data, TSM export format) · [TECH_STACK.md](TECH_STACK.md) (technology decisions) · [SCHEMA.md](SCHEMA.md) (database schema) · [CODE_STYLE.md](CODE_STYLE.md) (Elixir code style/design) · [DEPLOYMENT.md](DEPLOYMENT.md) (packaging & pipeline)

## 1. Overview

WoW Forever players running [TradeSkillMaster (TSM)](https://tradeskillmaster.com) accumulate a complete live snapshot of their realm's Auction House — every item's current price, sale rate, and sale confidence — in a single exported file (`AppData.lua`). That file has no information about *what can be crafted*; a profession's pattern list and reagent costs live only in community wiki pages, entirely separate from TSM's data.

This product is a website that joins the two: upload your TSM export, and see — per profession, one tab each — which patterns are actually worth crafting right now, ranked by profit and by how often the result actually sells. It is a **read-only analysis tool**: it computes and displays, it does not post auctions, craft items, or touch your TSM installation.

## 2. Problem Statement

Figuring out "what's actually profitable to craft" today means manually cross-referencing a wiki's pattern list against TSM's price data, item by item — tedious enough that most players don't do it systematically, even though real margin exists and shifts constantly (WoW Forever's market moves fast enough that even TSM's own built-in averages routinely lag reality, as repeatedly observed working with this exact data this session). TSM's own Restock/Crafting views can approximate this, but only after extensive manual per-operation price-string configuration, and only for items you've already set up — there's no single browsable, filterable view across a whole profession's pattern list ranked by live profitability and sell-through.

## 3. Goals

- Let a player upload their own TSM AuctionDB export and immediately see profitable patterns computed from their own realm's live prices — no manual TSM operation configuration required.
- Cover every WoW Forever profession eventually, one tab each, built and shipped incrementally rather than held back for full coverage.
- Surface both **profit** (gold/day) and **liquidity** (sold/day + sale confidence) side by side — a high-profit item nobody actually buys is a trap, and the UI should make that visible rather than hide it behind a single ranking number.
- Keep the player's own data entirely theirs: the uploaded price snapshot and everything computed from it lives in their browser, never persisted server-side.

## 4. Non-Goals

- No automated AH posting, crafting, or any action taken on the player's behalf — analysis only.
- No price history or trend tracking in v1 — each upload replaces the last; no stored snapshots over time (may revisit later; a deliberate simplicity choice for now, not a technical ceiling).
- No user accounts or authentication of any kind.
- No active publicizing — the site may be usable by strangers who find it, but promoting it isn't a goal for v1.
- No support for WoW versions other than WoW Forever — the scraped pattern/reagent catalogs are specific to it (other versions' profession data would need their own catalogs entirely).
- No mobile app — a responsive web page is in scope, a native app is not.

## 5. Target User

Primarily the builder (elaurendeau), extended to any other WoW Forever player who finds and uses it. Each visitor uploads their own TSM export for their own realm; nothing about one visitor's session is visible to another.

## 6. Terminology

| Term | Meaning |
|---|---|
| **TSM AuctionDB export** | The `AppData.lua` file TSM's AppHelper addon writes, containing realm- and region-wide price/volume tables (`AUCTIONDB_REGION_SALE`, `AUCTIONDB_REGION_STAT`, `AUCTIONDB_NON_COMMODITY_DATA`, etc.), numbers encoded in a custom base-32 scheme. |
| **Pattern / Recipe** | A profession recipe that produces a craftable item; scraped from Warcraft Wiki's per-profession pattern tables. |
| **Reagent** | A material consumed by a pattern; each has its own item ID and a quantity required. |
| **Tier** | A pattern's skill bracket: Apprentice, Journeyman, Expert, or Artisan. |
| **Source** | How a pattern is learned/acquired: Trainer, Vendor, Drop, or Quest. |
| **Sold/day** | `regionSoldPerDay` from the TSM export — the average number of a given item sold per day, region-wide. |
| **Sale confidence** | `regionSalePercent` from the TSM export — how consistently TSM actually observed the item listed for sale; low values mean a thin, noisy sample. |
| **Net profit** | `price × (1 − AH cut) − total reagent cost` for a pattern's crafted item — the AH cut (5%, WoW/Classic's standard) is the cut the auction house takes on a successful sale, deducted before material cost. |
| **Profit %** | Net profit as a percentage of total reagent cost (ROI on what crafting it cost) — undefined, not zero, when the craft costs nothing. |
| **Catalog** | The static, shared reference data (patterns, reagents, tiers, sources) for one profession — stored server-side in Postgres, refreshed via a manual scrape skill, identical in shape across all visitors. |
| **Craftsman's Writ** | A repeatable quest: buy a "writ" item from the AH, buy (never craft, per § 7.8) the specific item it asks for, hand both in to a named NPC in a named zone for reputation (and sometimes gold). See § 7.8. |
| **Recent Value** | `marketValueRecent` from the TSM export's realm-level `AUCTIONDB_NON_COMMODITY_DATA` table — unlike Sale Avg, never populated for commodity items. The only price figure used for Craftsman's Writ cost (§ 7.8), per this session's explicit decision. |
| **Rep per gold spent** | A writ's total reputation reward divided by its total cost in gold (writ item + every required item, all at Recent Value) — § 7.8's ranking objective. |
| **Skill-up band** | A recipe's own real `[orange, yellow, green, grey]` skill thresholds, read from Wowhead's per-recipe data (never Classic's generic offset formula) — `grey` is the one boundary every recipe has; a recipe stops giving skill-ups once the visitor's skill reaches it. See § 7.13. |

## 7. Core Features

### 7.1 Feature A — TSM Export Upload & Parsing

A visitor uploads their `AppData.lua` file. The server parses it (an Elixir port of the base-32 decode + `LoadData(...)` table extraction already built and validated in this project's research phase), extracting the region-wide `AUCTIONDB_REGION_SALE` table (item ID → price, sold/day, sale confidence) at minimum.

**Requirements:**
- Reject/clearly report a file that isn't a recognizable TSM export, rather than failing silently or crashing.
- Reject/clearly report a file with no usable price tables (e.g. from a realm/region combination with insufficient scan data).
- Parsing happens server-side (per the client-owns-its-data model, the *result* goes to the browser — the file itself is not retained after the request completes).

### 7.2 Feature B — Profession Catalogs

Server-stored, shared reference data per profession: every known pattern, its tier, skill requirement, source, crafted item ID, and full reagent list (item ID + quantity each). Built once per profession via scraping Warcraft Wiki (the same pipeline already proven for Tailoring and Enchanting this session, including the validation step that catches name-collision mismatches against the wiki's own item category tags).

**Requirements:**
- One profession at a time, shipped incrementally — Tailoring and Enchanting are complete and go first; each additional profession is its own unit of work.
- Refreshed via a manual `.claude/skill` (mirroring the reference project's `refresh-currency-names`/`refresh-item-icons-catalog` skills) — run deliberately, diffed, and committed, not automatic.
- Gaps are recorded, not hidden: a pattern with no resolvable wiki page (new content not yet documented) stays in the catalog with that fact flagged, not silently dropped.

### 7.3 Feature C — Profit Computation

For every pattern in the active profession's catalog, join the uploaded price data against the catalog to compute: current price, sold/day, sale confidence, total reagent cost, net profit per craft (after the AH cut), and profit %.

**Requirements:**
- A pattern missing price data (illiquid or unscanned), a missing item ID, or an incomplete reagent cost is flagged with the specific reason, never silently shown as zero profit.
- Computation is deterministic from the uploaded file + the stored catalog — no live external calls during this step.

**Revised 2026-11-25 — a single Price & Cost Basis toggle, DB Recent by default.** The original build used Region Sale Avg (`price_copper`) for both the crafted item's sale price and every reagent's cost, with a second always-on "Recent"/"Recent Profit" column pair computed from Recent Value on the side — inconsistent with the Writs and Merchant's Favor pages, which settled on Recent Value as the one cost basis everywhere. A user noticed the inconsistency directly (comparing this page's Cost figure against TSM's own in-game tooltip) and asked for a toggle instead of a silently-fixed default. A visitor now picks `price_basis` (`DB Recent` or `Region Sale Avg`, **DB Recent is the default**) in a toggle above the table, and it applies to the sale price, every reagent's unit cost, and the resulting Profit/% consistently — never a mix of the two bases in one row. The old separate Recent/Recent Profit columns are gone; switching the toggle is what they were for. See `ProfitComputation`'s own moduledoc for the full rationale, including a real, expected consequence: defaulting to DB Recent means commodity reagents (most raw materials) show "no sale data" far more often than under Region Sale Avg, since TSM's `AUCTIONDB_NON_COMMODITY_DATA` table never tracks commodities at all — confirmed directly (56 of 409 Tailoring patterns show under DB Recent vs. 71 under Region Sale Avg, with the default "Profitable only" filter on), not a bug to paper over.

### 7.4 Feature D — One Tab Per Profession

The main view is a row of profession tabs; selecting one shows that profession's computed pattern table. A profession with no catalog yet shows a clear "not built yet" state rather than an empty table.

### 7.5 Feature E — Filterable, Sortable Results Table

**Requirements:**
- Free-text search by pattern/item name.
- Source-type toggle (Trainer / Drop / Vendor / Quest).
- Inline min/max threshold filters built into the relevant column headers (min/max skill, min sold/day, min confidence, max price, min profit, min profit %) — not a separate filter bar. The skill filter is the only min/max *pair* (every other column is a single bound) — added 2026-11-28 so a visitor can scope the table to their own current skill bracket.
- Sortable columns with a visible active-sort indicator.
- A "profitable only" toggle (hide anything with net profit ≤ 0).

### 7.6 Feature F — Client-Owned Persistence

Once a file is processed, the computed per-profession results are stored in the browser (`localStorage` — plain cookies are far too small for this volume of rows) so returning to the site without re-uploading still shows the last computed snapshot. A new upload replaces the stored snapshot entirely; no history of past uploads is kept (see Non-Goals).

### 7.7 Feature G — Data Freshness Indicator

The UI displays when the currently-shown snapshot was computed (from the upload timestamp held client-side), so a player is never looking at stale numbers without knowing it — same underlying concern as the reference project's Data Freshness Banner, adapted to a client-held timestamp rather than a server-tracked one.

### 7.8 Feature H — Craftsman's Writ Route Optimizer

**Added 2026-11-16, revised 2026-11-22 (reputation is per-side, not both factions summed).** A separate page (not a tab on the main Recipe Finder page) for WoW Forever's Craftsman's Writ system: daily/repeatable quests bought from the Auction House as a "writ" item, completed by handing in a specific crafted/tradeable item at a specific NPC, rewarding reputation and sometimes gold. The goal is to rank writs — and, eventually, sequence a visiting order across zones — by how efficiently they convert AH gold into reputation.

**The 2026-11-22 correction: a user reported that turning in 5 writs this app said would pay 1050 reputation actually paid 525 — exactly half.** The original build (line above, now corrected) assumed a writ "rewards reputation with two factions simultaneously" and summed both factions' listed amounts (`Enum.sum` over `reputation_rewards`). That was wrong: the extraction's two listed amounts (one for "Azeroth Commerce Authority," one for "Durotar Supply and Logistics") are the Alliance and Horde versions of the *same* reward, not two separate grants — a player only ever receives the one matching their own faction. Confirmed directly: the sum of just the Horde-side amounts across those same 5 writs is 525, an exact match. Checking the full 150-writ catalog afterward found every single writ pays an **identical** amount to both factions (zero exceptions) — which is exactly why this bug produced a clean 2x error every time, not an inconsistent one. `WritEfficiency.compute_result/3` now takes the viewer's selected side and returns that faction's own amount (`nil` for the `:any`/browse-both-sides mode, which isn't a real play state); see its own moduledoc.

**Decisions locked in before implementation (per the drilling conversation this session):**
- **Horde only, for now.** Zone/travel-path modeling (Phase 2/3 below) assumes the Horde flight network. Alliance support is a real future goal, not a non-goal, but out of scope for this round.
- **Cost is always "buy from the AH," never "craft it yourself."** Both the writ item and every required turn-in item are costed at their TSM **Recent Value** (`recent_value_copper` — the realm-level figure, never the region-wide Sale Avg used elsewhere in this app) — explicitly chosen over the existing crafting-reagent-cost engine, even for turn-in items this app already tracks as a crafting pattern elsewhere (e.g. "Elixir of Ogre Strength" under Alchemy). This is a deliberate simplification, not an oversight.
- **Ranking objective: reputation gained per gold spent** (`total_reputation / (total_cost_copper / 10_000)`), not raw gold profit and not raw reputation — `total_reputation` is the viewer's own selected side's amount (see the 2026-11-22 correction above), never both factions summed.
- **Fidelity is phased.** This section covers Phase 1 only — a filterable/sortable ranked table, no pathing. Phase 2 (group writs by zone/hub) and Phase 3 (full flight-path travel-time sequencing, with a fidelity toggle across all three modes) are real planned work, deferred until more of the writ dataset is resolved and a Horde travel graph exists — see "Deferred to Phase 2/3" below.

**Data provenance:** the writ catalog comes from a Wowhead-sourced extraction (same family of source as `docs/CATALOG_REFRESH.md`'s profession catalogs, see `docs/DATA_SOURCES.md` for the exact shape once committed). The first extraction delivered to this app is **partial by design** — a `data_status` of `pending_quest_page` on a writ means its required turn-in item(s) haven't been fetched yet, not that none exist. A second, fuller extraction pass is expected to follow and must be re-seedable without manual cleanup.

**Use cases discovered (per docs/ELIXIR_TEST_MANIFESTO.md's discovery procedure) — each must have a covering test:**

*Happy path:*
- A writ with `resolution_status: :complete` (known writ item + all required items) and full AH Recent Value coverage in the visitor's uploaded snapshot computes total cost, total reputation, and rep-per-gold efficiency, and sorts among the rest by that efficiency.
- Visiting this page after already uploading a snapshot on the main Recipe Finder page shows computed rows immediately — the two pages share the same client-held snapshot (same `localStorage` keys, same `TsmSnapshot` hook), so a visitor never re-uploads per page.
- A fresh, snapshot-less visit shows the same upload prompt / empty state as the main page.

*Boundary/edge conditions:*
- A writ with `resolution_status: :pending_quest_page` (required items not yet known) is **always rendered, never dropped** — same "flagged, not hidden" rule as `Pattern.resolution_status` — with cost shown as a visible pending/unknown state, and sorts last regardless of sort direction (same nils-last convention as `ResultsFilter`).
- A writ item or required item that IS known, but has no `recent_value_copper` in the visitor's own snapshot (e.g. it's a commodity TSM only tracks region-wide — `AUCTIONDB_NON_COMMODITY_DATA` never covers these at all, confirmed in `docs/DATA_SOURCES.md`) computes a `nil` cost with a specific recorded reason — never a fabricated zero.
- A writ requiring more than one distinct turn-in item (the schema supports N, via a join table, even though every writ seen in the first extraction needs exactly one).
- A writ listing more than one profession (e.g. "Craftsman's Writ: Goblin Rocket Fuel" lists both Alchemy and Engineering) stores and displays the full set, never collapsing to one.
- `repeat: null` means **"not yet confirmed," never "non-repeating."** Only a literal `"daily"` value is trusted and surfaced as a repeat indicator; `null` renders as unknown, not as "one-time."
- A writ with no hand-in NPC name (`null`) still shows its zone; the NPC cell renders "—".
- Multiple writs sharing the same hand-in zone are both shown as distinct rows — no collapsing by zone in Phase 1 (that grouping is Phase 2's job).

*Error/failure paths:*
- An uploaded file that isn't a recognizable TSM export surfaces the same existing upload error as the main page — this page reuses `ProfitComputation.parse_export/1` rather than re-implementing parsing, so this path is already covered by existing tests and isn't retested here beyond confirming the same assign is used.
- A malformed writ-catalog seed file (missing a required field) fails the seeder loudly, inside its transaction — never silently skipping one writ and committing the rest, mirroring `CatalogSeeder`.

*State-dependent variations:*
- Forgetting the snapshot on the main Recipe Finder page also clears it here (shared storage) — visiting this page afterward shows the same no-data state.
- Re-running the writ seeder once the fuller extraction lands replaces `pending_quest_page` rows with `complete` ones **atomically** — a partial reseed must never leave some writs half-updated.

**Requirements (Phase 1 — this round):**
- New page, linked from the main Recipe Finder page's nav, not a new profession tab.
- Table columns: writ name, profession(s), tier, hand-in zone, hand-in NPC, total cost (AH Recent Value only), total reputation (both factions shown), rep-per-gold efficiency — sortable, with the same inline min/max filter-row convention as the existing results table.
- A writ with pending data is visible with a clear "awaiting extraction" indicator, not hidden and not silently costed as free.

**Deferred to Phase 2/3 (documented here so a future session doesn't have to re-derive the decision):**
- **Phase 2 — zone grouping:** group writs by a hand-authored "shares a Horde flight hub" zone grouping, order zone visits by that grouping. Needs a small, explicitly-labeled-as-approximate zone→hub reference table; not scraped/verified data, since no such verified source exists for WoW Forever specifically.
- **Phase 3 — full travel-time pathing:** a Horde flight-path/boat graph with travel-time estimates, used to compute a near-optimal full visiting order. Same provenance caveat as Phase 2, at higher fidelity and higher authoring/maintenance cost.
- **A fidelity toggle** across ranked-table / zone-grouped / full-pathing once Phase 2 and 3 exist.
- **Alliance support**, once Horde is proven out.
- **Valuing reward items** (`rewards.items`, `rewards.item_choices`) via their own AH price and folding them into the efficiency metric — not persisted at all in Phase 1; only reputation and `money_copper` are counted.
- **Any crafting-cost comparison** for turn-in items we already track as patterns elsewhere — Phase 1 always assumes buying from the AH, per the locked-in decision above.
- **Netting a non-zero `money_copper` reward into the cost side of the rep-per-gold ratio.** Every writ in the extraction delivered so far rewards 0 gold, so `reward_money_copper` is modeled and stored but not yet subtracted from cost in `WritEfficiency`. Revisit if a future extraction pass surfaces a writ with a real gold reward.

### 7.9 Feature I — Writ Shopping List

**Added 2026-11-17, revised 2026-11-17 (twice).** A visitor checks the writs they intend to do; the page builds a shopping list — one group per selected writ, its writ item and required item(s) together — and a copy button exports it in a format the [Auctionator](https://github.com/tiny/auctionator) addon's Shopping List feature can import.

**Presentation: a FAB + popup, not an inline panel.** The first cut placed the shopping list inline in the page flow, which shifted the whole results table down every time a row was checked — rejected on sight. It now lives behind a floating action button — bottom-right (this app's own as-yet-unbuilt calculator FAB in `docs/mockups/recipe-finder-reference.html` sits bottom-left; deliberately the opposite corner here, not an inconsistency) — which only appears once at least one writ is selected. A small red badge appears on the FAB whenever the selection changes while the popup is closed, and clears the moment the popup is opened — so a visitor who's mid-browse always has an unobtrusive "something changed" signal without the page ever shifting under them.

**Numbered, grouped by writ — not merged by item name.** A second revision: each checked row shows a small number badge (1, 2, 3…, in the order checked), and the popup groups that writ's items under the same number, rather than merging same-named items from different writs into one flat deduplicated-by-name line (the first cut's approach). A visitor can now tell, at a glance, which writ a given item in the list is actually for. Numbers are a row's *current position* in the selection, recomputed live — unchecking one shifts every later number down by one, same as deleting a line from a numbered list; re-checking it later appends it at the end with whatever number that position is now. The Auctionator export text still deduplicates identical item names across groups (its format has no use for a repeated watch-list entry), and the running total cost still sums every line correctly regardless of grouping, since copper totals don't care whether they were added up per-group or all at once.

**Verified, not guessed, per CLAUDE.md's Diagnosis Discipline:** Auctionator's shopping-list export/import format was read directly from its own Lua source (`Atr_ShpList_Export_GetText` and `Atr_SList_ImportCore` in `AuctionatorConfig.lua`) rather than assumed from memory or a forum post. The real format is a `*** <List Name>` header line followed by one plain item display name per line, until the next `***` line or end of text — **no item IDs, no quantities**. Auctionator's shopping list is a watch-list of names, not a cart with amounts. This directly shapes the design below: quantities are this app's own display concern, dropped entirely from the exported text.

**Use cases:**

*Happy path:*
- Checking a writ's row checkbox shows a number badge next to it (its position in selection order) and makes the FAB appear — the results table itself never shifts.
- Clicking the FAB opens the popup: one group per selected writ, each tagged with its own number, its writ item and required item(s) listed together with quantities and (where computable) per-item and total AH cost in Recent Value, plus total reputation across every selected writ.
- The copy button copies `*** <list name>\n<item name>\n<item name>...` (every distinct item name across every group, deduplicated once) — verified-format text ready to paste into Auctionator's own Import dialog.
- Unchecking a writ removes its whole group from the list; every later writ's number shifts down by one to close the gap.
- Unchecking the last selected writ (or clicking "clear" inside the popup) empties the selection and hides the FAB and popup entirely.

*Boundary/edge conditions:*
- A selected writ with no computable cost (missing Recent Value, or `pending_quest_page` prior to the full extraction) still forms its own group, listed by name/quantity — cost and the running total show as unknown (`—`) rather than silently excluding the item or fabricating a cost.
- A required item needed in bulk (e.g. 200 Crafted Solid Shot for one real writ in the catalog) shows its real quantity inside that writ's own group; the exported Auctionator text still lists its name exactly once, since the format has no quantity field at all.
- Two different selected writs that happen to need the same item name each keep their own group and their own line for it (never merged into one line) — only the Auctionator export text, and the running total cost, treat them as what they are: two real, separate purchases.
- Checking/unchecking more rows while the popup is already open never shows the red badge — the visitor is already looking at the list, so there's nothing to flag. The badge only appears for changes made while the popup is closed, and only clears again once it's reopened.

*State-dependent variations:*
- Selection (an ordered list, not a set — order is what the number badges and group order are derived from), popup-open state, and the "unseen changes" badge all live in LiveView socket state only for this round — none of it persists across a page reload or in `localStorage`, unlike the uploaded snapshot. A deliberate v1 scope cut, not an oversight; revisit if visitors want a selection that survives a refresh.

### 7.10 Feature J — Craftsman's Writs Map

**Added 2026-11-17, revised 2026-11-17.** A second FAB, stacked above the shopping-cart one, opens a vector world map — the zone/travel-path fidelity this feature's Phase 2/3 always planned to reach (§ 7.8), arriving sooner once a real vector world-map source (`priv/world_map/world_map_vectors.json`, see [DATA_SOURCES.md](DATA_SOURCES.md#wowhead-wow-forever-world-map)) became available, rather than the screenshot-tracing/recoloring this session tried first and abandoned.

**The map starts with no writ pins on it at all.** The first cut placed every filtered writ's hand-in as a pin the moment the map opened — rejected on sight as cluttered and not actually useful for planning a route. A pin now only ever appears for a writ that's **checked** (the same checkbox selection the shopping list already uses — see § 7.9) or **currently hovered** in the table: the map is a view of the route you're actually building, not a directory of every hand-in NPC in the game.

**Hovering previews, checking commits.** Hovering a table row (while the map popup is open) makes that row's pin blink on the map — a transient preview, gone the instant you stop hovering, entirely client-side (no server round-trip: hover fires far more often than a filter change, and a pin's position never changes based on hover) via a `data-pin-id` attribute per row and a delegated listener on the table body. Checking a row's box puts its pin on persistently (no blink — a steady pin, same visual state whether the map popup is open or not, consistent with the shopping list treating the same checkbox state the same way) and adds it to the map's side panel list; unchecking removes it. Every pin — checked, hovered, or neither — is still rendered in the page's DOM from the start (for the hover listener to target instantly, no patch needed), just invisible (`opacity: 0`) until one of those two states applies.

**A faction toggle, defaulting to Horde — replacing the text-only "Horde only for now" note.** Per § 7.8's locked-in decision, the page now actually enforces it rather than just stating it: `WritResultsFilter`'s `side` criterion defaults to `:horde`, filtering both the table and which writs are even eligible for a pin identically (not two separately-filtered views of the same data). "Either"/`:any` and "Alliance" are one click away via chips next to the existing search/cost/reputation filters.

**Use cases discovered (per docs/ELIXIR_TEST_MANIFESTO.md's discovery procedure):**

*Happy path:*
- A hand-in with a known zone and in-game coordinates (`way_x`/`way_y`, percentages of that zone's own map rectangle) is placed on the shared canvas via that zone's `rect`, ready to become a pin once checked or hovered.
- Checking a writ's row puts its pin on the map (and into the panel's checked-writs list); unchecking takes it back off. Several checked writs sharing the same hand-in NPC (by Wowhead NPC id) share one pin, numbered with how many checked writs it carries; clicking it opens a side panel listing them, with a `/way <zone> <x> <y>` waypoint command and a copy button.
- Hovering a table row blinks that row's pin on the map, whether or not it's checked, then reverts the instant the mouse leaves the row (back to invisible if unchecked, back to its steady checked appearance if it is).
- Zoom (wheel + buttons), drag-to-pan, and per-continent shortcut buttons are client-side only (same `WritMap` JS hook pattern as the shopping-list's `CopyButton`) and survive every filter/pin-selection LiveView patch.

*Boundary/edge conditions:*
- A hand-in reported **neutral** (Wowhead reaction `0`) to every faction is never hidden by the faction toggle regardless of which side is selected — see docs/DATA_SOURCES.md's verified reaction semantics; only a hand-in explicitly friendly to the *other* faction only is excluded.
- A writ whose hand-in isn't known/placeable yet (no zone id, or a zone id the map has no rectangle for) can never become a pin even if checked, but is also never dropped from the page — same "listed, never dropped" rule as § 7.8's `pending_quest_page` state.
- A hand-in with coordinates but no NPC id in the data still gets its own pin, keyed by zone + spot rather than NPC id.
- A checked writ that a filter change would otherwise hide from the table stays on the map — the map (like the shopping list) reads every checked writ from the full result set, not just the currently filtered/visible rows.
- If the vector world-map file is missing or malformed, the map FAB simply doesn't render (the table/shopping-list still work) rather than crashing the page — a specific, named `WorldMapLoadError`, never a silent empty map.

*State-dependent variations:*
- Switching the faction toggle clears any currently-open pin detail panel (that pin's writs may no longer match the new filter).
- The world map itself is loaded once at mount (static reference data, identical for every visitor) — checking/unchecking a writ re-renders which of the already-loaded pins are visible, never re-fetches the map.

**Deliberately not done in this round:** matching every one of the vector file's ~50 zone/subzone polygons individually back to a specific writ's zone by name beyond what `zone_id` already resolves; a fidelity toggle between this map view and a future full flight-path-time-aware route (the map now has the real flight-master/ship/zeppelin/tram route data to build that from, but using it for actual pathing is new, scoped work, not assumed here).

### 7.11 Feature K — Merchant's Favor Crate Ranking

**Added 2026-11-18, revised 2026-11-22 (Favor amount + cost-per-Favor ranking).** A third separate page, for WoW Forever's Waylaid Crate / Merchant's Favor system: a Waylaid Crate (looted or AH-bought) is filled with any ONE of several listed material bundles, which turns it into a matching-tier Sealed Crate, which is turned in via an "A Sealed Crate" quest for Merchant's Favor currency (`wowhead_id` 3402). Crates pay no reputation at all — reputation only comes from writs (§ 7.8–7.10); this feature is purely about the cheapest way to convert AH gold into Merchant's Favor.

**The 2026-11-22 revision: a visitor asked to see how much Favor each crate pays, and to see the total Favor a shopping list would earn — the exact two numbers the cost-ranking table couldn't show without a Favor amount per crate.** The underlying blocker (below) hadn't gone away, but re-examining the extraction's own 8 captured hand-in-quest Favor amounts (5, 10, 15, 20, 10, 20, 30, 40) turned up a formula that fits all 8 exactly: `Favor = 5 × tier_index × quality_multiplier` (tier_index Apprentice=1/Journeyman=2/Expert=3/Artisan=4; quality_multiplier Common=1/Uncommon=2) — see `MerchantFavorFormula`'s own moduledoc for the full derivation. This covers every tier/quality combination the app's real 30-crate catalog actually has, with zero extrapolation beyond directly-checked data points — but it was never read off a Wowhead quest page (Wowhead's CloudFront blocks this app's own tooling outright), so it's **inferred, not confirmed**, and is labeled "estimated" everywhere it's shown, per CLAUDE.md's Diagnosis Discipline. Added:
- A **Favor** column (the crate's estimated payout) and a **Price/Favor** column (`total_cost_copper ÷ favor_amount`) — sortable, same convention as Total cost.
- **The table's default sort changed from cheapest-total-cost to cheapest-price-per-Favor** — the actual "most cost-effective" question once Favor amounts are known, since two crates can cost the same but pay different Favor.
- The shopping-list popup now shows **total estimated Favor across every selected crate** (`CrateShoppingList.total_favor/2`), alongside the existing total cost.

**Scope cut, made explicitly by the user mid-session, not assumed:** the user's original ask was "choose a number of tokens OR a number of crates, get a shopping list." That requires knowing which Sealed Crate (and therefore which Merchant's Favor amount) each Waylaid Crate becomes once filled — and the delivered extraction has that mapping **unresolved**: every one of the 8 captured "A Sealed Crate" hand-in quests has `sealed_crate_id: null` (not yet read off each quest's own page), against 15 real Sealed Crate variants. Rather than guess a mapping or block the whole feature on it, the user chose, via an explicit prompted choice, to **ship the cost-ranking half now and defer the favor-target half** until a future extraction pass resolves `sealed_crate_id` on the hand-in quests (and ideally the quest→favor-amount relationship generally, since 8 quests for 15 crate variants means even a complete mapping may still be many-to-one in a way that isn't obvious yet). The Favor amount shown per crate (above) is a cost-ranking enhancement, not a resolution of this gap — **picking a target number of Favor and getting a sized shopping list is still deferred**, same blocker as before.

**Scope cut, made explicitly by the user mid-session, not assumed:** the user's original ask was "choose a number of tokens OR a number of crates, get a shopping list." That requires knowing which Sealed Crate (and therefore which Merchant's Favor amount) each Waylaid Crate becomes once filled — and the delivered extraction has that mapping **unresolved**: every one of the 8 captured "A Sealed Crate" hand-in quests has `sealed_crate_id: null` (not yet read off each quest's own page), against 15 real Sealed Crate variants. Rather than guess a mapping or block the whole feature on it, the user chose, via an explicit prompted choice, to **ship the cost-ranking half now and defer the favor-target half** until a future extraction pass resolves `sealed_crate_id` on the hand-in quests (and ideally the quest→favor-amount relationship generally, since 8 quests for 15 crate variants means even a complete mapping may still be many-to-one in a way that isn't obvious yet). Nothing about the favor-target mode is modeled or persisted in this round.

**Data provenance:** a Wowhead-sourced extraction delivered on the `feat/waylaid-crates-data` branch (`app/priv/crates/waylaid_supply_crates.json` there; copied into this app as `priv/crate_seeds/waylaid_supply_crates.json`) — same extraction family/caveats as the writ catalog (§ 7.8), see [DATA_SOURCES.md](DATA_SOURCES.md#waylaid-crates-privcrate_seedswaylaid_supply_cratesjson) for the verified specifics once committed.

**Cost, same rule as every other page in this app:** a crate's own cost and every fill-option material's cost are both TSM realm-level **Recent Value** (`recent_value_copper`) — never Region Sale Avg, never a crafting-reagent cost. The cheapest priceable fill option is picked automatically for the "total cost" column, since any one option fills the crate equally well — this is a genuine optimization (pick the min), not an arbitrary default.

**Use cases discovered (per docs/ELIXIR_TEST_MANIFESTO.md's discovery procedure) — each must have a covering test:**

*Happy path:*
- A crate with a Recent Value in the visitor's snapshot, and at least one fill option that's both resolved to a real item ID and priced in that snapshot, computes `crate_cost + cheapest_fill_cost` and ranks among the rest by that total.
- Visiting this page after already uploading a snapshot on the main Recipe Finder or Writs page shows computed rows immediately — same shared `localStorage` snapshot, same `TsmSnapshot` hook, as every other page in this app.
- Setting a quantity on one or more crates' Qty input shows a shopping-list FAB; opening it groups by crate (crate line + its cheapest fill option's line, both quantity-multiplied), with an Auctionator-ready copy button — same FAB/popup/group pattern as § 7.9's writ shopping list, reusing its CSS and `AuctionatorExport` export format rather than duplicating either.
- The popup header also shows the total estimated Favor every selected crate would earn (sum of each crate's `favor_amount × quantity`), so a visitor can see what a shopping list is actually worth in Merchant's Favor, not just gold spent.
- Two crates with the same total cost but different tier/quality rank differently by Price/Favor (the default sort) since they pay different amounts of Favor — the higher-Favor one ranks better even at equal cost.

*Boundary/edge conditions:*
- **6 of the 30 captured crates have `fill_options: null`** (Wowhead rate-limited the extraction session before their options were read) — rendered with a "not captured yet" pending pill in the Cheapest Fill column, never hidden and never priced as free. All 6 are Expert/Artisan-tier Ingots/Parts/Fabrics crates.
- **Every Ore crate's fill options (Copper Ore, Tin Ore, …) resolve to `wowhead_id: null`** — not a data-entry gap specific to this feature, but the same structural finding already documented for Mining in DATA_SOURCES.md: this app's catalog seeds have no Mining/raw-ore items at all (Mining was never one of the scraped professions), so there's no id to resolve a raw-ore fill option's name against. These crates show "no priceable option," distinct from "not captured yet."
- A crate whose fill options ARE captured, but none of them has both a resolved id and a price in the visitor's own snapshot, shows the same "no priceable option" pending state — distinguished in the UI (and in `CrateEfficiencyResult.missing_data_reasons`, which can hold more than one reason at once) from "not captured yet."
- A crate itself missing a Recent Value in the snapshot (independent of whether its fill options are priceable) shows "unknown" in the Crate Cost column and a `nil` total cost — never summed as if it were free.
- A crate with several fill options where more than one is priceable picks the strictly cheapest one, not the first one listed or an arbitrary one — verified by a mixed-resolution fixture where the cheapest priceable option is not Wowhead's own listed order.
- A fill option that has a resolved item id but no price in the snapshot is excluded from the "cheapest" comparison (never treated as free/zero-cost) — only an option with a real price can win.
- `variant` (`"earthly herbs"` / `"flowering herbs"`, both only on Expert/Artisan Herbs crates) is shown alongside Category where present and omitted entirely where it's `null` — it does not apply to most crates.

*Error/failure paths:*
- An uploaded file that isn't a recognizable TSM export surfaces the same existing parse-error messages as every other page — reuses `ProfitComputation.parse_export/1`, not a reimplementation.
- A malformed crate-catalog seed entry fails the seeder loudly inside its transaction, same discipline as the writ and profession-catalog seeders.

*State-dependent variations:*
- Quantities are keyed by crate id in LiveView socket state only, same deliberate "survives this session, not a reload" scope cut as the writs' selection (§ 7.9) — not persisted to `localStorage`.
- Forgetting the snapshot on any page clears it everywhere (shared storage); visiting this page afterward shows the same no-data state as a fresh visit.

**Requirements (this round):**
- New page, linked from the main Recipe Finder's and the Writs page's nav (not a tab).
- Table columns: Qty (quantity input), Crate (name + required level, links to its Wowhead item page), Tier, Category (+ variant where present), Quality, Crate cost, Cheapest fill (material + quantity), Fill cost, Total cost, Favor (estimated), Price/Favor (estimated) — Total cost and Price/Favor are independently sortable; default sort is Price/Favor ascending.
- Search by crate name or category; a tier filter (Any/Apprentice/Journeyman/Expert/Artisan); an optional max-cost threshold — same filter-row conventions as the other two pages.
- A shopping-list FAB + popup, grouped by crate, showing total estimated Favor and total cost across every selected crate, Auctionator copy button — reusing § 7.9's CSS classes and the newly-extracted shared `AuctionatorExport` module (also now used by the writ shopping list, replacing its own prior duplicate of the same export-text logic).
- A visible "estimated" label (with a tooltip explaining the inference) on every Favor-derived figure — the page intro, the Favor/Price-per-Favor column headers, and the shopping-list popup total all carry it.

**Deferred, pending the missing `sealed_crate_id` mapping (documented so a future session doesn't have to re-derive the decision):**
- **Favor-target mode** — the user's original ask: pick a target number of Merchant's Favor, or a target number of crates, and get a shopping list sized to reach it. Needs `sealed_crate_id` resolved on each of the 8 hand-in quests (and the Sealed-Crate↔Waylaid-Crate tier/quality correspondence, which the current extraction doesn't carry either) before it can be built without guessing. The 2026-11-22 revision shows the Favor total a *chosen* shopping list would earn — it does not let a visitor work backward from a target Favor count to a shopping list, which is what this deferred item still means.
- **The 6 not-yet-captured crates' fill options**, and **resolving ore/raw-material item ids** (would need a Mining catalog seed this app has never had, for any feature) — both real, scoped follow-ups, not assumed here.

### 7.12 Feature L — Realm Selector

**Added 2026-11-22.** A dropdown in the top-right of every page's topbar, listing every realm TSM has ever scanned in the visitor's uploaded export, so they can pick which realm's **Recent Value** figures apply. Cross-cutting: it affects every cost computed on all three pages (Recipe Finder, Writs, Merchant's Favor), since Recent Value is this app's one cost basis everywhere.

**Why this exists — a real, confirmed bug, not a hypothetical:** a visitor asked how the app decides which realm's prices it's showing, since there was no way to tell or control it. Checking the code directly (per CLAUDE.md's Diagnosis Discipline) turned up two real, distinct bugs, both now fixed and regression-tested:
1. **TSM keeps history for every realm it has ever scanned**, not just the one currently played, so a visitor's export can carry more than one `AUCTIONDB_NON_COMMODITY_DATA` block. The app used to silently merge them, with whichever block happened to be written last in the file winning — an arbitrary, undefined outcome that could show a stale/alt-realm price for an item instead of the current realm's. Fixed by reading each block's own trailing-comment timestamp and using it to order them, and — per this feature — by not silently picking a winner at all anymore: every realm's figures are kept separate and the visitor chooses.
2. **A base-32-encoded price whose digits all happen to be `0`–`9` was misread as a plain decimal number** — e.g. 1033 copper encodes to `"109"` in base-32, which the parser's old per-token heuristic silently read as decimal 109, a ~9.5x understatement. Confirmed against a real reported case before fixing. See [DATA_SOURCES.md](DATA_SOURCES.md#tsm-export-format-appdatalua) for the full technical explanation.

**Never blended across realms.** Switching to a realm shows that realm's own figures only — an item the selected realm never scanned shows "unknown," never a different realm's price standing in for it. This is the explicit requirement behind `PriceSnapshot.for_realm/2`'s design: rebuild every item's Recent Value from scratch for the chosen realm, not patch over the existing map.

**Defaults to the most recently scanned realm**, so a visitor who's only ever played one realm sees no behavior change at all. A visitor who's scanned several sees a sensible default and can override it.

**Persisted across every page, the same way the uploaded snapshot already is:** a separate `localStorage` key (not bundled into the snapshot blob, so switching realms never re-saves the whole multi-hundred-KB export text), restored via the same `TsmSnapshot` JS hook and `restore_snapshot` event every page already uses. A visitor who picks a realm on one page and navigates to another sees the same realm already selected — confirmed in a real browser, not just asserted. A refresh preserves the choice the same way.

**Use cases discovered:**

*Happy path:*
- A single-realm export shows no meaningful choice to make but still renders the dropdown with that one realm selected — consistent, not a special-cased hidden state.
- A multi-realm export defaults to the most recently scanned realm; picking another from the dropdown recomputes every cost on the page immediately, no re-upload needed.
- The choice follows the visitor to the other two pages and survives a page reload.

*Boundary/edge conditions:*
- An item the selected realm never scanned (but a different realm in the same export did) shows an unknown/missing Recent Value — the other realm's figure is never substituted in.
- A saved realm choice from localStorage that isn't among the current export's `available_realms` (e.g. a different file was uploaded since) is ignored safely, falling back to the new export's own default — never a crash or a stale reference.

**Deliberately not done in this round:** a per-page override (e.g. viewing Writs on one realm and Merchant's Favor on another simultaneously) — one visitor is assumed to care about one realm's economy at a time, consistent with how the uploaded snapshot itself is already shared, not per-page.

### 7.13 Feature M — Profession Leveling

**Added 2026-11-27.** A fourth separate page: pick a profession, see a full 1→max-skill leveling path, each skill range paired with the one recipe to craft there — picked by the visitor's own stated priority, **never lose money, and among the recipes that don't, craft whichever sells fastest.** Not a side-effect of the existing profit table (§ 7.3) — a visitor asked explicitly for this as its own page, confirming "a new page" (not a tab) when the distinction was raised, and explicitly rejected a simpler skill-bracket ranker in favor of the full path.

**Why "sells fastest," not "most profitable":** the visitor's own framing — crafting something that sells fast matters more than squeezing out extra profit, since a recipe that never sells doesn't actually generate gold no matter its margin. The ranking is therefore: filter to recipes that are still in range (§ below) and never lose money, then pick the single highest `sold_per_day` among them — not the highest profit. A fast-selling recipe that's merely break-even still beats a high-margin recipe nobody's buying.

**No skill-up probability model drives the ranking decision, by deliberate design — not a gap.** Classic WoW's generic color-offset formula (orange/yellow/green/grey tied to a fixed offset from the recipe's own skill requirement) does not reliably apply to WoW Forever: the community's own leveling tools fall back to it only for lack of anything better, and their own analysis flags at least 595 recipes that turn yellow/grey at different points than Classic. Rather than build on that assumption, this feature uses a real, Forever-specific capture of each recipe's own `[orange, yellow, green, grey]` skill-up thresholds, read directly off Wowhead's own per-recipe listview data (not scraped from a rendered page — see [DATA_SOURCES.md § Profession Leveling capture](DATA_SOURCES.md#profession-leveling-capture-skill_up_colors--recipe_cost_item-on-pattern-added-2026-11-27)) and provided by the visitor as a one-time merge onto the existing catalog. *Which* recipe is a candidate at a given skill is decided purely from these real boundaries, never a probability.

**Revised 2026-11-28 — stop at green, not grey; estimated crafts/cost/sell; a per-segment shopping list.** Three changes, all from the same follow-up ask:
1. **"Still useful" now means `skill < green`, not `skill < grey`** (`SkillUpBands.worth_crafting_at?/2`) — the visitor's own explicit choice: once a recipe turns green its skill-up chance is low enough that switching to a different recipe (or accepting a gap) beats grinding it out. Falls back to `grey` when a recipe's own `green` threshold is unknown (the leading-zero-skip case), never silently treating an unknown green as "already past it." This *is* a ranking-affecting change, but it's still a pure boundary comparison — no probability involved.
2. **`SkillUpCurve` adds an estimated "expected crafts" figure** (and the Total cost/Total sell that depend on it) **per segment** — genuinely needs a per-skill probability, which no source has for Forever, so a commonly-cited Classic-era community formula is used instead (100% success below `yellow`, linearly declining to 0% at `grey` — see the module's own moduledoc for the citation). Labeled "estimated" on the page itself, same discipline as § 7.11's Favor formula. This estimate is used only for the craft-count projection, never to decide which recipe wins a skill range.
3. **Clicking a segment's "Shopping list" button opens an Auctionator-copy popup** scoped to just that recipe — its own one-time purchase item (if it has one, quantity 1) plus every reagent, each scaled by the segment's rounded-up estimated craft count. Reuses the same popup CSS and `AuctionatorExport` format as the Writs (§ 7.9) and Merchant's Favor (§ 7.11) shopping lists, but simpler: one segment's recipe at a time, no multi-select cart, since the quantity is derived automatically rather than chosen by the visitor.

**Revised 2026-11-28 (second revision, same day) — a least-bad recommendation instead of a gap when nothing is safe.** A visitor asked: when no recipe in range never loses money, recommend the best available option anyway — on the Auction House at the smallest known loss if nothing can be vendored for less, with it made unambiguous which channel (AH or vendor) is being recommended. `best_at/2` now falls back to `loss_candidates_at/2` — every in-range recipe with a *known* profit figure that does lose money, ranked by smallest loss first (tied by sold/day, same priority as the safe path) — before giving up and showing a gap. **The "vendor" half of the ask is not implemented: this app has no vendor sell-price data anywhere, for any item, and TSM's own export doesn't carry it either (AuctionDB tracks Auction House activity only).** Every recommendation this page makes, safe or losing, is therefore an AH sale — made explicit with a persistent "sell: AH" pill on every real segment, plus a red "loses money" pill and a tinted row for the fallback case, so the two are never visually ambiguous even before a vendor option could exist. A real vendor-vs-AH comparison needs that data captured first (same open-ended, explicitly-flagged state as this section's existing recipe-cost gap). A segment is a true gap now only when no in-range recipe has a *computable* profit at all (price or reagent cost missing from the snapshot) — not merely because every option loses money.

**Fixed 2026-11-28 — a pattern with no recorded source showed an unknown Total cost, even with no recipe purchase item to justify it.** A visitor noticed Total cost showing "—" for some recipes despite a known per-craft profit. The cause: `LevelingResult.total_cost_copper/2` originally special-cased `pattern.source == :trainer` as "no AH purchase needed," so a pattern with no recorded source at all (a real, non-trivial share of the catalog — see docs/DATA_SOURCES.md) fell through to "unknown total," even though it also had no `recipe_cost_item` to justify treating it as having an unresolved purchase. Fixed to branch on `recipe_cost_item` directly: no purchase item attached at all (regardless of source) means no one-time cost to add, full stop; only a recipe whose purchase item IS known but whose price isn't in the current snapshot still makes the total `nil`. The same change also stopped an empty source pill (`to_string(nil)`) from rendering for these recipes.

**The recipe's own purchase cost is counted separately from its per-craft reagent cost, per an explicit mid-session request.** Many non-trainer recipes (Vendor/Drop/Quest) must themselves be bought from the AH as an item ("Pattern: X", "Plans: X", etc.) before they can be learned at all — a real one-time cost distinct from the reagents consumed on every craft after that. `recipe_cost_copper` surfaces this, using the same visitor-chosen price basis (§ 7.3) as everything else; it is `nil`, never a fabricated zero, for trainer-taught recipes (no AH purchase applies) and for the real cases this app's capture couldn't match a recipe to its own purchasable item (**~3–4%** of non-trainer recipes across the professions checked — see DATA_SOURCES.md).

**Mining, Herbalism, Skinning and Fishing are excluded from this page entirely**, per an explicit instruction once the capture confirmed they have no `recipe_items` data at all (0 for each — consistent with being gathering skills whose few recipes are mostly auto-learned). They were never part of this app's catalog to begin with (§ 7.2), so this is a non-change for them, not a removal.

**Fixed 2026-11-28 — a cooldown-limited recipe (Alchemy's Transmutes) is never recommended, no matter its margin.** A visitor pointed out that the leveling path's own "craft it N times" math (expected crafts, total cost/sell, the shopping list) assumes a recipe can be crafted on demand — which doesn't hold for Alchemy's 13 `Transmute: X` recipes, all sharing WoW's real "Transmutation Mastery" cooldown (one transmute per day). `LevelingResult.has_cooldown?/1` excludes them from `still_useful_at?/2` entirely, so they're never a candidate at any skill, however good their per-craft profit looks. **This is a name-based heuristic (every `Transmute:`-prefixed pattern), not captured data** — no source this app has tracks per-recipe cooldowns at all, but it's stable, well-documented Classic-era game knowledge, confirmed to match exactly this app's own 13 real Transmute patterns and nothing else, in any profession. Scope checked explicitly with the visitor: Transmutes are the only cooldown-limited recipes in this app's catalog as far as either of us know; if WoW Forever has others, they aren't accounted for yet.

**The path's own max skill is the highest `grey` threshold any pattern in the chosen profession actually has — never a hardcoded 300.** Professions cap at different real skill levels; assuming one universal cap would be exactly the kind of un-verified guess this feature's data-gathering effort exists to avoid.

**Use cases discovered (per docs/ELIXIR_TEST_MANIFESTO.md's discovery procedure) — each must have a covering test:**

*Happy path:*
- A profession with real skill-up band and recipe-cost data computes a path from skill 1 to its real max (highest `grey` present), one segment per contiguous skill range recommending the same recipe.
- A segment's recipe shows its sell price, sold/day, per-craft profit, and (if non-trainer) its one-time recipe cost — all under the visitor's currently-chosen price basis and realm, same shared snapshot as every other page.
- A better-selling recipe becoming available mid-range (e.g. newly learnable at a higher skill) starts a new segment exactly at the skill it becomes the better choice, not one skill early or late.
- Switching the profession tab recomputes the whole path for the newly chosen profession's own real max skill.

- Clicking a segment's Shopping list button opens the popup for that recipe; the Copy for Auctionator button copies the real `*** <name>` / one-name-per-line format, deduplicated.
- A skill range with no safe recipe but at least one in-range recipe with a known profit shows that recipe anyway — the smallest known loss, tied by sold/day — with a red "loses money" pill and a visibly tinted row, never presented as if it were a safe pick.
- Every real segment, safe or losing, carries a "sell: AH" pill, so a visitor never has to guess which sale channel a figure assumes.

*Boundary/edge conditions:*
- **A skill range with no in-range recipe that has a computable profit at all (not merely one that loses money) is its own segment, shown with a visible "no data" gap state — never silently skipped or merged into a neighboring segment**, since hiding a real gap would misrepresent the leveling path as more complete than the data supports.
- A recipe with no known skill-up band at all (the rare capture miss, not the common leading-zero case) is never treated as available at any skill — it simply never appears as a candidate, rather than defaulting to "always available."
- A cooldown-limited recipe (any `Transmute: X` pattern) never appears as a candidate at any skill, even one with an enormous per-craft profit — the whole "N crafts" model this page runs on doesn't apply to it.
- A non-trainer recipe whose purchase item has no price in the visitor's snapshot makes the whole segment's Total cost "unknown" (`nil`), distinct from and never confused with a trainer recipe's reagent-only total (no AH purchase applies at all, not an unknown one).
- The last skill level before a recipe turns `green` is still in range; the skill level equal to `green` itself is not (strictly `skill < green`, falling back to `grey` when `green` is unknown) — the visitor's own stated cutoff, not the raw "still gives any skill-up" fact (which remains `skill < grey`, still available via `SkillUpBands.still_useful_at?/2` even though this feature no longer uses it for ranking).
- A recipe whose own skill-up band has no `yellow` threshold recorded (it starts already yellow or green the moment it's learnable) anchors the estimated decline at the recipe's own learned-at skill instead, rather than crashing or silently assuming 100% all the way to grey.

*Error/failure paths:*
- An uploaded file that isn't a recognizable TSM export surfaces the same existing parse-error messages as every other page — reuses `ProfitComputation.parse_export/1`, not a reimplementation.

*State-dependent variations:*
- Forgetting the snapshot clears it everywhere (shared storage); visiting this page afterward shows the same no-data/empty state as a fresh visit, matching every other page's existing pattern of requiring an upload before any computed table renders.

**Reference mockup:** [docs/mockups/profession-leveling-reference.html](mockups/profession-leveling-reference.html) — same working non-framework HTML/CSS/vanilla-JS treatment as this app's other pages' own mockups.

**Requirements (this round):**
- New page at `/profession-leveling`, linked from every other page's nav and linking back to all three.
- A profession tab bar, limited to the 8 professions this app actually has a catalog for (no gathering skills, no "soon" placeholders — the ones that don't exist in WoW Forever at all were already excluded from every page's tab list per § 7.4).
- Shares the uploaded snapshot, realm selector, and price-basis toggle with every other page (same `TsmSnapshot` hook, same `localStorage` keys).
- Table columns: Skill range, Recipe (name + tier + source, links to its Wowhead item page), Sold/day, Profit/craft, Est. crafts, Total cost, Total sell, Total profit/loss, and a Shopping list button — the last five all estimated, labeled as such. A gap segment renders as a single muted row spanning the table, explaining that no in-range recipe has a computable profit there.
- **Total profit/loss (added 2026-11-28) is Total sell minus Total cost — not `net_profit_per_unit_copper × crafts`.** The per-craft figure only ever covers reagents; a recipe with its own one-time AH purchase would otherwise look more profitable overall than it really is. `nil` under the same condition as Total cost (a known purchase item with no price in the snapshot), never a partial sum.
- Every real segment's Recipe cell carries a "sell: AH" pill (this app has no vendor data, so every recommendation is an AH sale); a segment recommending a known loss additionally gets a red "loses money" pill and a tinted row background.
- A Shopping list button per real segment opens a popup (same FAB-less, click-to-open pattern, reusing the Writs/Merchant's Favor popup CSS): the segment's recipe name, estimated craft count, total cost, a line per item (the recipe's own purchase item first, if any, then every reagent), and a Copy for Auctionator button.

### 7.14 Feature N — Recipe Market

**Added 2026-11-29.** A fifth separate page: browse every recipe/pattern item this app has real acquisition data for — vendor gold/currency/item cost, or a confirmed "free" source (loot/quest reward) — alongside its own current Auction House price, so a visitor can spot a cheap vendor recipe worth reselling, or a drop/quest recipe worth farming for and selling outright. A visitor asked for this directly after seeing the Profession Leveling page's `recipe_cost_item` data (the purchasable "Pattern: X" items patterns need): "how much each recipe cost and how much they sell on the AH... neat to browse and go buy recipe and sell them for more," plus reusing the Writs map to show where to find them.

**What this app already had, with no new data:** `recipe_cost_item` on every non-trainer `Pattern` (1,502 across all 8 professions) already carries the item's own `wowhead_id` — so its current AH price (same visitor-chosen price basis as every other page) was always fully computable. What never existed anywhere, confirmed by checking every field this app has (not assumed) before asking for more: a vendor's actual gold price, and a zone or map coordinate for any vendor, drop mob, or quest giver — TSM's own export only ever tracks Auction House activity, never vendor prices or NPC locations.

**Real data gathered, not guessed.** Per CLAUDE.md's Diagnosis Discipline, rather than build a page admitting that gap, the visitor was given an exact spec of what to capture (`recipe_market_data_needed.md`/`recipe_market_items_needed.json`, same workflow as the earlier skill-up-band gap) and came back with a real Wowhead capture: 759 of 1,502 items (678 vendor-sourced + 89 quest-sourced) actually looked up — 308 with a real gold price, 364 costing a currency (287 of those confirmed as Merchant's Favor, wowhead_id 3402, this app's own already-verified currency from § 7.11) or a barter item instead of gold, and 1,076 total NPC/mob/quest-giver locations with real `zone_id` + `/way`-style `x,y` coordinates + faction reaction, in the exact same shape `writ.hand_in_zone_id`/`hand_in_way_x`/`hand_in_way_y`/`hand_in_friendly_to` already use. The other 567 items (drop-sourced) were deliberately not looked up at all — a drop recipe has no gold cost and no single location worth capturing — and 168 more have no recorded source category in the catalog itself, so there was nothing to look up. See docs/DATA_SOURCES.md § Recipe Market for the full provenance and verification.

**The world map itself needed no new work.** `priv/world_map/world_map_vectors.json` (built for § 7.10) is already a general-purpose, whole-continent vector dataset, not scoped to writ zones — checked directly: of the 1,076 captured locations, 946 (88%) resolve against a zone already on that map with zero further map work, confirmed by actually placing them (`RecipeMarketMapPlacement`, mirroring `WritMapPlacement`'s own canvas-placement math). The other ~12% are real locations whose zone simply isn't one of the ~50 top-level zones this map tracks (mostly dungeon/instance interiors, which Wowhead itself has no map point for either — the capture's own notes confirm this, it isn't a bug) or, after placement, have no NPC id at all for a stable pin key — still real data, just not placeable.

**Scope cut, made at first — reversed the same day.** The first round of this feature deliberately shipped without an interactive map (the Writs map's draggable/zoomable SVG canvas was judged not worth re-building for a 1,502-item, many-locations-per-item dataset "for a first pass"), showing every location as a `/way`-command copy button instead. The visitor asked for the real map back almost immediately ("a little map button like in the writ with an overview when we mouse over and id like to be able to create a route by clicking like the writ one"), so it was built the same day — see the follow-up round below. The `/way`-copy popup (click "Locations" on a row) stays as a second, complementary way to get a single item's coordinates without opening the map at all.

**Follow-up round, same day: the interactive route map, and splitting Acquire into Method + Cost + Profit.** Two more things the first round's own design left on the table, both requested directly:

1. *The interactive map.* `RecipeMarketMapPlacement` already existed from the first round (`location_pins/2` groups every location into one pin per NPC/spot, even across different items sharing an NPC) — only the UI was missing. Reused, not rebuilt: the Writs map's own `WritMap` JS hook (pan/zoom/continent-switch) and `WritRowHover` hook (hover a table row, its pin blinks) are both wired to this page's own SVG/table unchanged in substance — `WritRowHover` was generalized to accept a *space-separated list* of pin ids per row (`pin_ids_by_wowhead_id/1`), since a Writs row always has exactly one hand-in but a recipe item can have several locations/sellers. "Route" here means the same thing it means on the Writs map: checking a row's checkbox adds every one of its pins to the map as "checked" (an ordered, numbered selection, not a path/route optimizer — there's no literal travel-order routing on either page), with a side panel totaling the known gold cost of everything checked (`RecipeMarket.total_acquire_cost_copper/1`, skipping items with no known gold cost rather than treating them as free) and a click-to-open per-NPC detail panel with a copyable `/way` command (`RecipeMarketMapPlacement.waypoint_command/2`). Checking a row's map FAB and the single-item "Locations" popup are mutually exclusive — opening one closes the other, same "only one floating panel at a time" rule the Writs page already uses for its own two popups.
2. *Acquire split into Method + Cost, plus a new Profit column.* The original single Acquire cell mixed two different questions — "how" (gold/currency/item/free/pending) and "how much" — leaving no single numeric field to filter or sort a "Cost" column by. Split into `RecipeMarketItem.acquire_method/1` (the coarse "how") and a Cost column showing the specific value (still the fine-grained `capture_status` text for a pending item, never collapsed). A new Cost filter is a ceiling, not a floor (`max_cost_copper` — "what can I afford," same semantics as the Writs page's own "Max cost" filter), unlike every other threshold filter on this page which is a minimum. Profit is `(price after the Auction House's 5% cut) − the gold acquire cost` — `nil`, never a fabricated number, whenever either side is unknown (a currency/item-only cost has no known gold-equivalent value, so profit can't be computed for it either) — mirrors `ProfitComputation`'s own cut-then-subtract shape and rate, kept as a small duplicated constant (`RecipeMarket`'s own `@ah_cut_pct`) rather than shared, since the two modules' profit shapes differ enough (no per-unit "crafts" multiplier here) that sharing would need its own indirection for no real gain.

**Found right after shipping the above: a second, separate Source filter made Method look broken.** Reported back as "nothing shows or hides except Pending" with a screenshot. Checked directly (per CLAUDE.md's Diagnosis Discipline) by reproducing it with Playwright against production rather than guessing: unchecking Vendor/Drop/Quest (the Source filter, carried over from the page's first round) and Gold/Currency/Item/Free/Pending (the new Method filter) really did both work correctly in isolation — the real problem was that they were ANDed together, and almost every item's `source` and `acquire_method` are tightly correlated (a gold-priced item is also always `source: :vendor`), so unchecking a Source box silently hid everything of that source regardless of which Method boxes were checked. The two filters looked independent in the UI but weren't in practice. Fixed by removing Source as an independent filter entirely (`RecipeMarketFilter` no longer has a `sources` criterion) — it stays a plain display column — leaving Method as the only acquisition filter, see `RecipeMarketFilter`'s own moduledoc for the full reasoning.

**Also requested in the same message: an Excel-style per-column filter, replacing the inline checkbox row.** Clicking the Method column header opens a small dropdown anchored under it (`All`/`None` shortcuts, a `({checked}/{total})` count in the header itself, an explicit × to close — no outside-click-to-dismiss, same explicit-close convention as this page's other two popups) instead of a permanent row of checkboxes cluttering the filter bar above the table. **A real bug caught while building this, not shipped:** the dropdown's checkboxes were first removed from the DOM entirely via a LiveView `<%= if %>` whenever closed — which meant the submitted form silently dropped the `acquire_methods` field on ANY unrelated change (typing a search term, sorting a column) while the dropdown was shut, resetting the filter back to "everything" without the visitor doing anything to it. Fixed by always rendering the checkboxes and hiding the dropdown with CSS only (`.rf-hidden`), so the form's real state survives regardless of the popup's visibility — covered by a dedicated regression test (open the dropdown, narrow to one method, close it, change the search box, assert the method filter is still narrowed).

**Two more fixes requested right after deploying the dropdown, both real:**

1. *"Free" split into Drop and Quest.* A visitor asked "what is Free?" and then, after the answer, asked to split it — farming a mob and completing a quest are different things to actually go do, even though neither costs gold, so collapsing them into one bucket hid a real distinction. `RecipeMarketItem.acquire_method/1` now returns `:drop`/`:quest` instead of one `:free` (6 Method categories, not 5); the Cost column's own "No gold cost (loot)"/"No gold cost (quest)" text already distinguished them, so only the Method category itself needed splitting.
2. *The dropdown was unusable once the table had zero rows.* Reported with a screenshot: clicking "None" in the Method dropdown (to then rebuild a filter from scratch) left the dropdown visibly clipped to a sliver, with a stray scrollbar, and most of its checkboxes unreachable. Root cause, confirmed directly rather than guessed: `.rf-table-wrap` sets `overflow-x: auto` for the table's own horizontal scroll, and per the CSS overflow spec, setting only one axis forces the *other* axis to compute as non-`visible` too — so the wrapper clips any `position: absolute` descendant (the dropdown) once the table's content, and so the wrapper's height, shrinks close to zero. This is why it only showed up with an empty table; it was always one unlucky row-count away from happening with any amount of content. Fixed with a small JS hook (`ThDropdown`) that positions the dropdown `position: fixed` instead, anchored to its own `<th>`'s real screen coordinates via `getBoundingClientRect()` — `fixed` positioning is removed from the wrapper's containing-block chain entirely, so its overflow clipping no longer applies, regardless of how many rows are showing.

**Filter/sort criteria persist across visits, same `localStorage` mechanism as the uploaded snapshot, requested directly after rebuilding the Method filter more than once and not wanting it to keep resetting.** `RecipeMarketFilter.to_storable/1`/`from_storable/1` round-trip the whole criteria map (search, acquire methods, every threshold, sort) to/from a plain JSON-safe map — a new `FilterPersistence` JS hook (generic, keyed by its element's own `data-storage-key` so other pages could reuse it without colliding) mirrors `TsmSnapshot`'s own restore/store shape: read `localStorage` on mount and `pushEvent("restore_filter", ...)` if present, `handleEvent("store_filter", ...)` to persist every change. `from_storable/1` never trusts the stored JSON blindly (it's visitor-editable browser storage, not a validated input) — an unrecognized acquire-method value is dropped rather than kept, an invalid `sort_by`/`sort_dir` or non-numeric threshold falls back to the default rather than raising, and non-map/corrupted storage returns `default_criteria/0` outright. Deliberately scoped to this page only (the request was about this page's own Method filter specifically), not generalized to every other page's filters.

**Column rework, requested in one message: Buy/Sell renamed and placed adjacent, plus two new filterable columns (Zone, Limited).** The old "Cost"/"Price" headers (not adjacent — Sold/day and Confidence sat between them) are now "Buy"/"Sell", next to each other, since that's the actual comparison a visitor makes (what I'd pay vs. what it sells for). A new **Zone** column names every zone an item has a known location in (`RecipeMarketItem.zone_ids/1`, resolved to real names via `RecipeMarketMapPlacement.known_zones/2`), with its own Excel-style dropdown — unlike Method's small fixed enum, the zone list is whatever the catalog actually has (53 real zones), so there's no static `@known_zones` constant; `RecipeMarketFilter.default_criteria/0`'s `zones: nil` means "no restriction" until the LiveView fills it in with the current catalog's real zone set on mount (`ensure_zones_initialized/1`) — from then on it behaves as an ordinary concrete set, same as Method. An item with no known location at all always passes the zone filter regardless of what's selected (same "unknown bypasses" rule as Source elsewhere) — it isn't the *wrong* zone, its zone is simply unknown. A new **Limited** column shows `RecipeMarketItem.stock_status/1` (`:limited`/`:unlimited`/`:unknown`, aggregated across every location an item has — `:limited` wins if *any* seller is capped, since that's a real "watch out" signal even if another seller isn't), with the same small-fixed-enum dropdown pattern as Method.

**Found during production verification: an unfiltered 1,502-row table is slow enough to look broken, not just slow.** Checked directly against the live deploy with Playwright (per CLAUDE.md's Diagnosis Discipline, not assumed from reading the code): LiveView's connected-mount diff for the full, unfiltered table took several seconds for the browser to actually finish applying, during which clicks (e.g. "Locations") landed on a DOM that wasn't done patching yet and were silently dropped — confirmed via raw websocket frame capture showing no `event` frame sent at all for a click issued during that window, versus a normal `event` frame once the same click was issued a few seconds later. The main Recipe Finder page never hits this because it's already scoped to one profession tab at a time (a few hundred rows, not 1,502). Fixed by capping the table's default/unfiltered render at the first 150 matching rows (`RecipeMarketLive`'s `@page_size`), with a "Showing the first 150 — narrow with search/filters above to see the rest" hint whenever the filtered set exceeds it — the fix is a render cap, not a search/sort change, so every row is still fully searchable/sortable, just not all rendered into the DOM at once by default. Covered by a dedicated test seeding 160 items and asserting both the cap and that narrowing below it removes the hint.

**Use cases discovered (per docs/ELIXIR_TEST_MANIFESTO.md's discovery procedure) — each must have a covering test:**

*Happy path:*
- The table renders immediately on page load, before any upload — acquisition data (vendor cost, source, locations) doesn't depend on a TSM snapshot at all, only the Sold/day/Confidence/Price columns do.
- A vendor item with a known gold price shows it (e.g. "1s 47c"); one with a known currency cost shows it by name when it's Merchant's Favor, or by raw id otherwise; a drop/quest item with no gold cost shows "Loot — no gold cost"/"Quest reward — no gold cost", never a blank or a fabricated zero.
- An item's "Teaches" cell names every pattern (profession + skill) it unlocks, cross-referenced against the main catalog live, not stored redundantly.
- Clicking "Locations" opens a popup listing every known NPC/zone for that item, its faction reaction, and a Copy button for its real `/way` command.
- Switching the price basis recomputes every row's AH figures, same shared toggle as every other page.
- Checking a row's checkbox numbers it and marks every one of its pins "checked" on the route map; the map's side panel totals the known gold cost of everything checked and lists each checked pin, clickable for its own NPC/zone/recipe detail and a copyable `/way` command.
- Hovering a table row blinks its pin(s) on the map, same client-side-only highlight as the Writs map (no server round-trip).
- Profit shows a value whenever both the AH price and a gold acquire cost are known, colored green/red by sign; the Cost filter excludes anything over the typed ceiling, and the Method filter narrows to just Gold/Currency/Item/Free/Pending rows.

*Boundary/edge conditions:*
- An item with `capture_status` other than `:captured` (not looked up, or looked up and found nothing) shows a clearly labeled pending pill naming exactly why (e.g. "Loot — not looked up", "No seller found") — never silently blank, never conflated with a confirmed "free" source.
- A location with coordinates but no zone on this app's map, or no coordinates at all, shows its real NPC/zone name/quest text but no `/way` button — a real gap, shown as such, not hidden.
- Two different recipe items sold by the exact same NPC are two separate rows that both mark the *same* pin checked/hovered (one pin, several recipes listed) — this mirrors the map's own one-pin-per-NPC grouping, unlike the single-item "Locations" popup which is organized by recipe, not by NPC.
- A currency/item-only cost (no known gold price) always shows Profit as blank, never a guess at a gold-equivalent value — and is excluded once a Cost ceiling is set, same rule as any other missing-value threshold filter on this page.

*Error/failure paths:*
- An uploaded file that isn't a recognizable TSM export surfaces the same existing parse-error messages as every other page — reuses `ProfitComputation.parse_export/1`, not a reimplementation.

*State-dependent variations:*
- Forgetting the snapshot clears the AH-side figures everywhere (shared storage) but leaves the acquisition-data table exactly as it was — visiting this page afterward never needs a re-upload just to keep browsing what's purchasable.
- Opening the route map closes an open Locations popup, and vice versa — only one floating panel at a time, same rule as the Writs page's own two popups.

**Requirements (this round):**
- New page at `/recipe-market`, linked from every other page's nav and linking back to all four.
- Search by recipe name, three Excel-style filter dropdowns (Method: Gold/Currency/Item/Drop/Quest/Pending; Zone: every real zone the catalog has a location in; Limited: Limited/Unlimited/Unknown — each anchored under its own column header, not a permanent checkbox row; no separate Source filter), min sold/day, min price, and max cost thresholds, sortable Sold/day/Confidence/Buy/Sell/Profit columns (default: Sell descending) — same filter-row conventions as every other page, except Buy's threshold is a ceiling, not a floor.
- Whenever any filter dimension is narrowed below "everything selected" (including a value silently restored from browser storage), a banner above the table names every active dimension and offers one-click "Clear all filters" — never leaves a visitor looking at a quietly filtered subset with no visible explanation.
- Table columns, in order: a route-selection checkbox, Recipe (name, links to its Wowhead item page), Teaches, Source, Method, Zone, Sold/day, Confidence, Buy, Sell, Limited, Profit, and a Locations button where any are known — Buy and Sell adjacent, since that's the actual comparison a visitor makes.
- A Locations popup per item: NPC name, faction pill, zone name, that location's own price (can differ seller to seller), the quest name if it's a quest reward, and a Copy `/way` button where coordinates are known.
- A route map (FAB + popup, reusing the Writs map's own pan/zoom/continent-switch SVG and row-hover-highlight JS hooks unchanged): every checked row's pin(s) shown, a side panel totaling checked items' known gold cost, and a per-pin detail view with a copyable `/way` command.

**Bug fixed:** a visitor reported the table staying permanently empty across reloads (0 shown / 0 matching, regardless of search term), with the Zone and Limited dropdowns both reading "0/N selected." Root cause: clicking a dropdown's "None" button (an ordinary, intentional Excel-style step for rebuilding a selection one checkbox at a time) sets that filter to a literal empty `MapSet`, which `persist_filter/2` then saves to the visitor's own `localStorage` as-is. The *next* page load restores that same empty set via `RecipeMarketFilter.from_storable/1` — and since "zero selected" legitimately means "show nothing" while filtering is live, the table stayed stuck empty on every subsequent visit with no visible explanation, recoverable only by manually clicking "All" again. Fixed in `RecipeMarketFilter.from_storable/1`: restoring a stored `acquire_methods`/`zones`/`stock_statuses` that comes back fully unchecked is now treated the same as missing/invalid data and normalized back to "every option selected" (`nil`/no-restriction for Zone, since it has no static "every option" the way Method/Limited do) — so a reload can never silently come back to "show nothing." Live, in-session clicking of "None" is untouched and still shows 0 rows immediately, exactly as Excel's own column filters do.

**Active-filters banner added:** following straight on from the bug above — once the "stuck at 0" case was fixed, the same visitor hit a softer version of it: a *partial* filter (e.g. Method narrowed to 1/6, Limited to 1/3) silently restored from browser storage made the table look sparse/broken with no visible explanation, since the only clue is the small "(1/6)" text in a column header, easy to miss entirely. Added `RecipeMarketFilter.active_filters/2` — a pure function reporting every dimension currently narrowed below "everything selected" (search, Method, Zone, Limited, and the three thresholds) — and a prominent gold banner above the table ("Showing a filtered subset: ⟨chip per active dimension⟩") with a one-click "Clear all filters" button, rendered only when `active_filters/2` returns anything. Business logic (what counts as "narrowed") stays in the context, per docs/CODE_STYLE.md's Humble Object rule; the LiveView only labels and renders what the context reports.
