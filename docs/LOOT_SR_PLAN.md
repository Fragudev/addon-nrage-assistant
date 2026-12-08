# Loot: Soft Reserve 2 + 1 (replaces the loot council)

Status: design agreed on 2026-12-08, all open questions decided (section 10). Ready to implement.
Branch: `docs/loot-sr-plan`. Implementation goes phase by phase (see "Phases").

## 1. The guild rules (source)

The NRAGE loot rules, as written by the officers:

- **Hard reserve (HR)**: key items are assigned to specific roles or players, decided by the officers.
- **Soft reserve (SR)**: each player reserves 2 items before each raid. Only the players who reserved an item may roll on
  it. Every week a player does not get a reserved item, they get +30 on the roll.
- **+1 system**: everybody starts at 0. Winning a Main Spec item that was not reserved gives +1. The +1s accumulate over a
  4-week period. Fewer +1s means higher priority. Off Spec items neither give nor consume +1.
- **Unreserved items**: MS > OS. Among MS, fewest +1 wins; ties go to `/roll`. Winning an unreserved MS item gives +1.
- **General**: new members start at 0. Missing a raid loses nothing. Reservations must be for the player's Main Spec.
  Officers settle exceptions. Serious misconduct or lateness can add +1s.

## 2. Decisions

| # | Topic | Decision |
|---|---|---|
| D1 | How much the addon decides | **Semi-automatic.** The loot master opens the item; the addon computes eligibility, collects rolls, applies bonuses and proposes a winner; an officer confirms. Nothing is recorded until confirmed. |
| D2 | +30 bonus shape | **Per player and per item, cumulative, reset on win.** Changing a reservation to another item starts that item at 0. |
| D3 | What earns +30 | **Each lockout week the player attended a raid of that roster with that reservation active and did not win the item**, whether it dropped or not. Missing a week earns nothing and loses nothing. At most +30 per item per week. |
| D4 | +1 period | **Fixed 4-week season** per roster. Officers set the start date; every 4 lockout weeks the +1 counts return to 0. History is kept. |
| D5 | Hard reserve | Officers keep a list **item → player(s) or role**. HR items cannot be soft-reserved. HR wins give no +1. |
| D6 | Scope | **Everything is per roster**: reservations, bonuses, +1 ledger, season, hard-reserve list, history. A player in two rosters has two independent standings. Edited by that roster's officers and by global officers (GM / co-GM). |
| D7 | Which roster a raid is | **From the calendar event**: the loot master picks tonight's event when starting the session (pre-selected when one is today); its `rosterId` is used. Without an event, the loot master picks the roster by hand. |
| D8 | Rolls | **Players type `/roll`**; the addon reads `CHAT_MSG_SYSTEM`. Only eligible players, only `1-100`, only the first roll per player within the roll window (default 30 s). Bonus is added by the addon. |
| D9 | Making reservations | **In the addon**, "Reserves" view: pick 2 items from the instance's item list for your roster. Reservations persist week to week until changed, lock while a loot session of that roster is open, and are visible to the whole roster. Officers can enter reservations for players without the addon. |
| D10 | MS/OS for unreserved items | **Popup** for every raid member with the addon: Main Spec / Off Spec / Pass, ~30 s. Players without the addon say "MS"/"OS" in raid chat and the loot master marks them. Reuses `UI/LootPopup.lua`. |
| D11 | Penalties and corrections | **Manual adjustments with a mandatory reason and a public history**: add/remove +1, undo an award (reverses its +1 or restores the +30 and the reservation). Each entry records who, when and why. |

Defaults chosen without a separate question (the user accepted "all recommended"):

- The 2 reservations must be **2 different items**. An HR item cannot be reserved.
- Winning an SR item **consumes that reservation** (the slot frees up for the next lock) and resets its bonus. No +1.
- If the HR target is not in the raid, or passes, the item falls through to SR, then to MS/OS.
- If only one eligible player remains at any step, they get the proposal without a roll.
- If nobody wants the item, the loot master records it as **free** (disenchant, bank, free roll). No +1.
- "Attended" means: in the raid group at any moment while the loot session was open (snapshot at start plus joins).
- A new season does not reset SR bonuses or reservations: only the +1 counts (D4 is about +1).

## 3. Resolution, step by step

When the loot master opens an item in a session of roster R:

1. **Hard reserve.** If R has HR entries for the item: eligible = raid members named in the entry, or whose role matches.
   They get a "Take / Pass" popup. One taker → proposal. Several → `/roll` among them (no bonus). Winner: no +1.
2. **Soft reserve.** Eligible = raid members of R with an active reservation of the item. They are in by default (the
   popup lets them pass). Score = roll + bonus(player, item). Highest score → proposal; tie → re-roll among the tied.
   Winner: reservation consumed, bonus reset, no +1.
3. **Unreserved.** MS/OS/Pass popup to everybody.
   - MS group not empty: keep those with the fewest +1 in the current season; if more than one, `/roll` among them.
     Winner gets **+1**.
   - Else OS group: `/roll` among them. Winner: no +1.
   - Else: free (loot master's choice).
4. **Confirm.** An officer (`loot_manage`) confirms the proposal or picks another player with a reason (that is an
   override, recorded as such). Only now is the award written and synced.

The whole resolution (eligible list, rolls, bonuses, +1 counts at the time) is stored in the award, so anybody can audit it.

## 4. Data model

Everything lives under `db.global.loot[rosterId]`. Shared state is an **append-only log of records**, each with an id,
author, time and `rev`; standings are **derived** from the log, never stored. This keeps sync merges trivial (union by id,
newer `rev` wins on the same id) and makes undo a record, not a mutation.

```lua
db.global.loot[rosterId] = {
  season     = { startWeek = <week index>, rev, updatedBy, updatedAt },   -- D4
  hard       = { [itemId] = { players = {"Name-Realm", ...}, role = "tank"|"heal"|"dps"|nil, rev, ... } },
  catalog    = { [itemId] = { itemName, rev, ... } },                       -- Q3
  reserves   = { ["Name-Realm"] = { items = { itemId1, itemId2 }, role = "tank"|"heal"|"dps"|nil,
                                    since = { [itemId] = weekIndex }, rev, ... } },
  sessions   = { [sessionId] = { eventId?, week, openedAt, closedAt?, attendees = { ["Name-Realm"] = true }, by } },
  awards     = { [awardId] = { sessionId, itemId, winner, tier = "hr"|"sr"|"ms"|"os"|"free",
                               plusOne = true|false, override = reason?, snapshot = {...}, undone = reason?, by, at } },
  adjustments= { [adjId] = { player, delta = +1|-1, reason, by, at, week } },
}
```

Derived values (pure functions in the domain, fully unit tested):

- `PlusOnes(roster, player, week)` = awards with `plusOne` in the current season, minus undone, plus adjustments.
- `Bonus(roster, player, itemId, week)` = 30 × number of distinct weeks `w` with `since[itemId] <= w < week` in which the
  player attended a session of the roster and did not win that item.
- `Eligibility(roster, itemId, raidMembers)` = the step-1/2/3 groups of section 3.

Week index: lockout weeks counted from a fixed epoch, using the server weekly reset. See open question Q2.

Bounds (in `Constants.lua`, like everything shared): max reserves per player 2; caps on sessions, awards and adjustments
per roster per season; older seasons are pruned to a summary after N seasons.

## 5. Sync

Same principles as today (`SyncRules`): authority is checked by the **receiver** from its own guild roster, the author is
the message sender, conflicts are settled by `rev`, then time, then sender. New messages replace `LOOT_*`:

| Message | Sender permission | Content |
|---|---|---|
| `SR_RESERVE` | `loot_apply` for oneself; `loot_manage` on behalf of another | roster, player, up to 2 catalog item ids, main role |
| `SR_CATALOG` | `loot_manage` | roster, item id + name, or removal |
| `SR_HARD` | `loot_manage` | roster, item, players/role, or removal |
| `SR_SEASON` | `loot_manage` | roster, start week |
| `SR_SESSION` | `loot_manage` | open/close, roster, event, attendees |
| `SR_ITEM` | `loot_manage` | live: item opened for resolution (drives the popups) |
| `SR_RESPONSE` | `loot_apply` | live: Take/Pass or MS/OS/Pass to an open item |
| `SR_AWARD` | `loot_manage` | the confirmed award with its snapshot |
| `SR_UNDO` | `loot_manage` | award id + reason |
| `SR_ADJUST` | `loot_manage` | player, ±1, reason |

Rolls are **not** synced one by one: each client reads them from chat locally, and the award snapshot carries the final
values. `Transfer.lua` (full sync for late joiners) carries `db.global.loot` instead of `event.loot`.

Reservations are rejected while a session of that roster is open (D9 lock), on both sender and receiver.

## 6. Roll parsing

`Platform.ParseRoll(msg)` builds its pattern from the client global `RANDOM_ROLL_RESULT` ("%s rolls %d (%d-%d)"), never
from a hardcoded English string, so it works on the esES client. Rejected: rolls outside `1-100`, players not eligible,
second rolls, rolls outside the window. Missing global → the addon falls back to "loot master enters rolls by hand".

## 7. UI

- **Loot tab** (replaces the council view): roster picker (own roster by default), sub-views:
  - **Reserves**: my 2 reservations with their current bonus; the roster's reservation list (public, D9); lock badge.
  - **Standings**: +1 per player in the current season, season dates, bonuses per reservation.
  - **Hard reserve** (officers): item → player/role editor.
  - **History**: awards, undos and adjustments with who/when/why; undo and adjust actions for officers.
- **Session frame** (loot master): start/close session (event picker, D7), open an item (from the loot window strip that
  exists today, or by link), live list of responses and rolls, proposal, Confirm / Override with reason.
- **Popup** (`LootPopup.lua`, reused): Take/Pass for HR, Pass for SR, MS/OS/Pass for unreserved, with countdown.
- Item list for reservations: the roster's catalog (Q3); officers get an "Add item" field that accepts a link.

All strings through `Locales/esES.lua`. Style follows `docs/NRAGE_STYLE_GUIDE.md`.

## 8. What is removed

The loot council goes away completely, with its data:

- `Domain/LootModel.lua`, `Domain/LootService.lua` → rewritten for SR (same file names are fine, new content).
- `Sync/LootSync.lua` → rewritten; `LOOT_SESSION`, `LOOT_CANDIDATE`, `LOOT_VOTE`, `LOOT_AWARD` removed from
  `Sync/Protocol.lua` and `docs/PROTOCOL.md`. Old clients' `LOOT_*` messages are ignored as unknown.
- `UI/VotingFrame.lua` deleted. `UI/Tabs/Loot.lua`, `UI/LootPopup.lua`, `Commands/LootCommands.lua`, loot parts of
  `UI/ViewModel*.lua` rewritten.
- `Constants.lua`: `LOOT_SESSIONS_MAX`, `LOOT_CANDIDATES_MAX`, `LOOT_VOTES_MAX` replaced by the SR bounds.
- Saved data: `event.loot` is dropped on load (one-time cleanup, logged). Council minutes are not migrated.
- Permissions keep their names: `loot_view`, `loot_manage`, `loot_apply` (= may reserve and answer popups).
- Specs: `tests/loot_service_spec.lua`, `tests/loot_sync_spec.lua` and loot parts of other specs rewritten.
- Docs: `README.md`, `docs/USER_GUIDE.md`, `docs/CURSEFORGE_DESCRIPTION.md` (English), `docs/PRIVACY.md`.

## 9. Phases

Each phase is one PR to `develop`, green on `busted` + `luacheck` + `stylua --check`.

1. **Remove the council.** Delete the voting flow, protocol messages, views and specs; keep the "Last boss loot" strip.
   The Loot tab shows a placeholder. Release notes say the council is gone.
2. **Domain.** `LootModel` (validation) + `LootService` (records, derived standings, resolution of section 3) as pure
   Lua with injected `now`/`week`. Test-first: one spec per rule of sections 2–3, including tie re-roll, HR fall-through,
   undo restoring bonus and reservation, season boundary, reservation lock.
3. **Sync.** `LootSync` + protocol validators + `Transfer` + `PROTOCOL.md`. Specs for authority, roster guard, rev merge.
4. **Rolls and session.** `Platform.ParseRoll`, roll window, session lifecycle, attendance snapshot.
5. **UI.** Loot tab sub-views, session frame, popup. ViewModel specs + `ui_smoke_spec`.
6. **Docs and locale.** User guide, CurseForge description, release notes.

## 10. Former open questions (decided 2026-12-08, recommended options)

- **Q1 Roll messages.** Build the pattern from `RANDOM_ROLL_RESULT`, via `pcall`-safe global lookup in `Platform`.
  Missing global → manual roll entry by the loot master. Added to `docs/API_NOTES.md` as "not measured yet".
- **Q2 Week index.** Computed, no client API: `week = floor((GetServerTime() - LOOT_WEEK_EPOCH) / 604800)`, where
  `LOOT_WEEK_EPOCH` (in `Constants.lua`) is a Wednesday 07:00 UTC timestamp (EU weekly reset). The epoch is one
  constant, so a wrong reset hour is a one-line fix. Domain code receives `week` injected, never reads the clock.
- **Q3 Reservable items.** No static loot tables (no item ids are invented in the repo). Each roster has an **item
  catalog**: officers add items by link (chat link / shift-click) or from the "Last boss loot" strip, and every item
  opened in a loot session is added automatically. Players reserve from that catalog. Synced with `SR_CATALOG`
  (`loot_manage`), stored as `db.global.loot[rosterId].catalog[itemId] = { itemName, rev, ... }`.
- **Q4 Role for role-based HR.** Each player declares a **main role** (`tank` | `heal` | `dps`, the LFG role values in
  `LfgModel.ROLES`) in the Reserves view; it travels in `SR_RESERVE` and is stored on the reserve record. Officers can
  set it for players without the addon. A player without a declared role never matches a role-based HR entry.
