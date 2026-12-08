# Client API notes

What has been measured on the WoW: Forever client, what the addon assumes, and what is still to be checked.
The API reference used is [warcraft.wiki.gg](https://warcraft.wiki.gg/wiki/Api) (Mainline branch); only deviations
from it and measured behaviour belong here.

## Independent PARTY_KILL probe (2026-11-22)

### Production world HK attribution (2026-11-23)

#### Rejection diagnostics, version 3 (2026-11-27)

The live save contains six distinct mission credits, but two more HKs (Hubertus Hafer and Fury Waffe) were rejected
as `unresolved_deaths`. Both GUID queries resolved and both finishing blows came from a group member; the probe
classified hostility by race rather than by a currently readable hostile unit. Old logs do not retain the production
cache state, so they cannot establish the exact failed gate retroactively.

Credit rules remain unchanged. New `quiet` captures carry `diagnosticVersion=3` as well as `rulesVersion=2` and record:

- `world_kill_death`: production batch ID, event type, resolved identity, query result/read stage or error, reason for
  ignoring self/allies/nonplayers, live cache state/age/source unit, and last cached observation state/age/unit. A bounded
  512-GUID history distinguishes expiry, capacity removal and world reset when that history is still available.
- Exact subrejections: `identity_unresolved`, `cache_missing`, `cache_expired`, `name_unavailable`, or `repeat_death`.
  Duplicates log `duplicate_ignored`, the earlier outcome and the *current* cache state. This detects the case where
  an early rejection prevents a second event with better evidence from being considered.
- `world_kill_hostility`: an independent, diagnostic-only same-GUID check of local visible tokens and `partyNtarget` /
  `raidNtarget`, including the matching attacker group unit when readable. It distinguishes enemy, friendly, conflicting
  and unknown results. It does not populate the production cache, infer hostility from race, or grant credit.
- `world_kill_decision`: victim identity even for an unresolved known player, HK and candidate/name/unknown counts,
  a sorted breakdown such as `cache_missing:1`, counter invalidation reason, and (when evaluable) death-credit offset.

Records include flat sanitized `fields` alongside the human-readable text. The latter is still capped at 1,024
characters; structured fields preserve the evidence separately. The production `batchId` is independent of probe
window numbering. `/nrage debug pvp world` shows recent final decisions and their details; `capturelog` and the saved
file contain the per-event traces. `quiet`, `stop`, reload and file export work as before. Older captures are unchanged.

The promising extension is to use verified hostile group-target observations of the *same GUID*, with the existing
one-HK/no-competing-deaths/counter/Feign-Death checks. If a duplicate supplies new valid evidence, it could promote the
existing unresolved GUID rather than add a second death; only that GUID's unresolved marker could be cleared. Unknown
GUIDs and other victims must continue to block attribution. Merely accepting opposite-faction races, group finishing
blows, longer cache TTLs or an HK increase alone does not prove an unambiguous hostile identity. The new traces are
intended to validate that narrower extension before changing live attribution or backfilling rejected kills.

The live world test identified an attackable orc hunter through UNIT_DIED and a readable GUID; both HK counters rose
by one 316 ms later. The earlier nearby warlock death gave no HK. This supports a conservative world-only mission
route, not BG identity attribution. `PvPWorldKills` now runs automatically with the PvP module, independently of debug.

The route observes independent UNIT_DIED and PARTY_KILL, reuses the mission service's hostile-unit scans, and requires
a recent (15 seconds) matching hostile GUID on the same world/map. Self, current group members and readable non-player
GUIDs are ignored. Other unresolvable deaths invalidate attribution. No race-only faction guess qualifies for production.
It waits six seconds, accepts exactly one HK agreed by session and lifetime counters, exactly one hostile victim (or
one explicit legacy honor-text victim), and no competing identities or unresolved deaths. Death and credit must be
within two seconds. Repeated event notifications for the same GUID within three seconds are deduplicated. Several
HKs or enemy deaths in the observation window are skipped, even when that omits genuine kills.
Before settlement, a matching visible unit that is alive or using Feign Death also vetoes attribution. A missing unit
does not supply that extra check; readable HK and identity evidence are still required.

Parsed world honor names enter the same arbiter instead of writing immediately, so the chat and GUID paths cannot
both award the same credit. BG legacy text behavior is unchanged; this fallback never identifies victims inside BGs,
arenas or instances. World/map changes, counter rebases, unavailable reads, module deactivation and reload abandon
pending evidence. Both the probe and production use the shared `PvPCounterGuard` against temporary counter zeros.

Accepted evidence is passed through the existing feed and mission service with its class/race and a
`world-hk:<lifetime-total>` credit ID. The mission row retains that ID and rejects replay against retained mission rows
after reload. Map, time, KOS and guild-group context are captured when the death/name is observed. Class/race filters,
season dates, caps, progress publication and automatic claims still use the existing mission tracker. The generic HK
statistics are not incremented by this route: their existing counter tracker remains the owner of those totals.

In development builds, `/nrage debug pvp world` prints the latest 20 production decisions. `credited` confirms an actual
write; `unresolved_deaths`, `multiple_victims`, `multiple_hks`, `no_hk`, and `counter_or_world_changed` explain omissions.
`victim_alive_or_feigning` means a readable live unit vetoed the candidate at settlement.
While `quiet` is recording, `world_kill_decision` entries are also included in its persistent capture. Production and
probe windows are independent, so a production decision can arrive after the probe's own six-second summary. Check
the decision and actual mission events, rather than requiring both summaries to close in the same polling tick.
No active mission is needed to retain a kill row, but advancing progress requires an active matching mission/season.

There are new TOC-listed files: restart the client after updating before an in-game test. Activate `quiet` if evidence
is wanted, repeat the isolated solo/group/outsider world tests, wait eight seconds, inspect `world` and `events`, then
stop the probe and reload to export the SavedVariables file. Automated tests replay the 316 ms world observation,
duplicate death/honor notifications, conflicting identities, counter disagreements/resets, and persistent credit replay.

The [Forever 1.60.1.71037 client export](https://github.com/reckhou/WoWBlzCode) documents
`PARTY_KILL(attackerGUID, targetGUID)` and `UNIT_DIED(unitGUID)` as independent events in `UnitDocumentation.lua`, separate from the restricted
combat-log events. Its GUIDs carry `SecretWhenUnitIdentityRestricted`; both events have now been observed, with
context-dependent identity restrictions (see the rules-version-2 measurements below).
[PvP Tally](https://github.com/Albert-RC/wow-pvp-tally/blob/main/PvPTally/Game/Tracker.lua) uses that independent event,
classifies the attacker as player/pet/group, and resolves victims through a GUID cache or `GetPlayerInfoByGUID`.
Our diagnostic uses the direct GUID query to test that route without changing mission credit.

### GUID-first diagnostic, rules version 2 (2026-11-22)

A recorded battleground gave 54 session HKs, while all 61 honor messages lacked a victim name. Independent events
did arrive, but 97 UNIT_DIED and 9 PARTY_KILL observations failed at the probe's GUID comparison before the resolver
was called. Readable deaths included allies and the player's own GUID. Therefore the old single-candidate summaries
did not validate enemy attribution. Temporary zero counters at instance boundaries also produced false increases.

New `quiet` / `kills` captures call `GetPlayerInfoByGUID` with the original event argument *before* its type, prefix,
equality, text or table-key inspection. `guid_probe` records the query result (`resolved`, `partial`, `missing`,
`error`), readable class/race/name/realm, and whether the GUID itself is readable or restricted. This is a test of
what the client API permits, not a way to remove restrictions; returned secret fields stay unreadable and are never
saved as identity data. Readable non-player GUIDs are discarded after the query.

Self and group deaths are excluded using readable GUIDs. For other readable GUIDs the probe checks matching visible
unit tokens for hostility/friendliness. As a conservative fallback, same-faction classic races are excluded; opposing
classic races are labelled `enemy_race`, an inference rather than proof of battleground team. A visible hostile unit
is labelled `enemy_unit`. Unknown races/factions remain unresolved instead of being assumed enemies. When a restricted
GUID resolves to readable name/realm and race, that identity can be retained without comparing or keying the restricted
GUID. `death_ignored` retains exclusions for review. Ignored deaths do not open attribution windows.

Unresolved deaths increment `unknownDeaths`; any such observation makes the window `ambiguous` even with just one
readable enemy candidate. Reports include that count and each retained identity's classification. Fully unknown
deaths are retained as raw warnings, not inserted into the enemy candidate set. These checks still do not establish
which individual death granted honor.

The HK observer rebases after world/zone events, instance/map changes, or counter decreases. A previous readable
lifetime total remains a floor, so a temporary zero cannot generate fresh HK credit when the total recovers. After
recovery, two valid samples and at least two seconds since invalidation are required to establish the new baseline.
Windows crossing an invalidation show `hk=counters_rebased`, with zero credited `hkDelta`; raw counter deltas remain
available for diagnosis. Real HKs inside this uncertain transition can be omitted deliberately. Stable subsequent
increases are observed normally. These rules affect the probe, not production mission credit or PvP statistics.

Persistent captures carry `rulesVersion=2`; reports label older captures as version 1 and do not rewrite their results.
Update, `/reload`, then `/nrage debug pvp quiet` for the next BG. The same `report`, `detail`, `capturelog` and saved-file
workflow applies. The key next measurement is whether restricted enemy GUID queries succeed and which returned fields
are actually readable in the client. Automated secret-value stand-ins verify call order and error handling only.

In a development build, `/nrage debug pvp kills` starts a continuous diagnostic on its own; no `start` or `watch` is
required. It prints and retains independent kill/death events, attacker category (PARTY_KILL only), victim GUID, class/race/name/realm from
`GetPlayerInfoByGUID`, instance and map. Repeated events for the same victim within three seconds are marked as
duplicates, not discarded. Honor chat arguments and HK counter snapshots are recorded separately, including a delayed
snapshot after 0.5 seconds. Each death also triggers a delayed counter snapshot. Both live output and retained records
include monotonic timestamps to compare event order. They are observations, not proof of a particular victim's honor credit.
`unit_died_direct` identifies an observed player death, not its attacker or whether the player earned an HK for it.
Readable NPC deaths are skipped. Registrations are independent, so one unavailable event does not prevent the others.

Test a personal killing blow, a group member's killing blow (pets too if possible), and an HK credited when an outsider
lands the killing blow. Both death events skip readable non-player victim GUIDs, but retain warnings for unavailable
or restricted GUIDs. Player victims killed by pets remain eligible for diagnostic output. Compare the victim's full
name and the attacker category with what happened. `/nrage debug pvp killlog` reprints up to 200 retained records,
isolated from noisy nameplate logs. `/nrage debug pvp status` reports whether it is active; `stop` unregisters it.
The diagnostic lasts until stopped or reloaded; its records are in memory only. It never registers
`COMBAT_LOG_EVENT_UNFILTERED` and never writes kills into the mission log.

### Observing the complete mission chain

For a full battleground, prefer the silent persistent mode:

```text
/nrage debug pvp quiet
```

It captures the same evidence without printing live events (including unreadable GUID warnings, which are retained).
One startup acknowledgement is printed. No `start` or `watch` is required; enabling `quiet` stops older verbose probes.
Repeating `quiet` while it is running preserves the current capture. After the last kill, wait seven seconds and use:

```text
/nrage debug pvp stop
/nrage debug pvp report
/nrage debug pvp report ambiguous
```

`report` defaults to windows with a measured HK increase and shows victim GUID/name/class/race and attacker category
when known. `report all` also includes nearby deaths without credit and pending/partial windows. Reports show five
windows per page; for example `report hk 2` shows the next page. `detail <window> [page] [session]` shows the stored
victims, location, and raw evidence (20 records per page). `capturelog [page] [session]` includes registration errors
and unreadable GUID warnings even when no death window could be opened. `sessions` lists retained capture IDs;
`report hk 1 2` explicitly selects session 2. Without a session ID the latest capture is used.

Captures are stored locally in `NrageAssistantDB.chars[characterKey].pvpProbe`, outside the actual mission log, and
never shared. They survive normal reloads/logouts; WoW writes SavedVariables at reload/logout, so crashes can lose
unsaved data. Reloading stops capture: review stored data immediately or run `quiet` again to start a new capture.
Logout/reload/stop finalizes any open window; one shorter than six seconds is marked `partial`. An unexpected
interruption can leave `pending` data, which `report all` exposes. Existing captures are not cleared by `pvp clear`.

Retention is the latest three captures, each with 600 window summaries, 4,000 raw records and at most 64 victim
descriptions per window; each saved text field is limited to 1,024 characters. Older raw records can roll off without
erasing their structured victim/HK summaries. Reports expose dropped-window/record counts; victim truncation is
flagged. Restricted client values are replaced with `<secret>` before saving. Multiple HKs in one window are marked
ambiguous even if only one victim GUID was observed. These remain temporal observations, not automatic mission credit.

After updating the addon and reloading, run only `/nrage debug pvp kills`. The diagnostic also polls counters and
the existing mission service every second. It opens a six-second observation window on a player death, honor event,
or polled HK increase. The baseline is the previous poll (or startup), because counters may already have updated
when an event is delivered. Wait at least seven seconds after the kill, then use `/nrage debug pvp killlog`.

The window prints `chain_parser` (the existing honor-text parser's result), `chain_cache` (the cache lookup for that
parsed name), `chain_feed` (new or changed feed entries), `chain_mission_event` (actual new retained mission rows),
and `chain_progress` (before/after values for active missions whose progress changed). A final `chain_summary` includes:

- `hk=increase_observed`: session or lifetime HK increased; honor points alone do not establish an HK.
- `candidates`: distinct observed player GUIDs; PARTY_KILL and UNIT_DIED for the same GUID are one candidate.
- `relation=single_temporal_candidate`, `ambiguous`, or `no_victim`: temporal evidence only, never a guaranteed pairing.
- `missionEvents`, `progressChanges`, `activeMissions`, and `missionStatus`: actual production results, including an
  absent mission service or no active season. A logged kill need not advance a mission if its filters/caps exclude it.
- Counter deltas, including reset or unavailable counters. Each window has an `id` linking its stage records.

Test solo, a party/raid member's final blow, and an outsider's final blow after your participation. Also observe a
nearby death that gives you no HK. For mission progress, have an active season and an active mission with matching
race/class/place and remaining capacity. Expect an HK increase, the victim data, an actual mission event, and a progress
change. If HK rises but `missionEvents=0`, the production route still has a gap; the GUID probe does not bridge it.
An absent parsed name alongside readable GUID data identifies a candidate replacement route for a later implementation.
Several deaths or HKs in a window, activity across window boundaries, and updates later than six seconds require manual
inspection of timestamps; the summary does not prove individual attribution or automatically award mission credit.

Automated tests simulate both event orders, duplicate death notifications, outsider deaths, missing APIs, multiple
victims, honor without HKs, counter resets, delayed/polled HK changes, and capped mission logs. One integration case
uses the real feed, unit cache, mission service and tracker to verify race/class-filtered progress. Client event
delivery and GUID restrictions still require the in-game tests above.

## Measured

| Item | Value | Where it is used |
|---|---|---|
| Interface number (`select(4, GetBuildInfo())`) | 16001 (beta) | TOC |
| Normalized realm name | `ClassicBetaPvP` (beta), `CAMWOWEU4Realm2PvP` (live, EU) | ruleset check: the PvP ruleset is detected as the substring `PvP` |
| Guild club id (`C_Club.GetGuildClubId()`) | read by a Nrage member on live (the value is in `Constants.lua`); it changed from beta to live because the guild was created again; that it is the same across sessions and members is not confirmed yet | access check |
| Faction | `Alliance` | access check |

| Character names | **can have several words** (`Yonemon Gg`, `Black Coffee`) | everywhere a character is named |
| `UnitName("player")` | only the **first word** (`Yonemon` for `Yonemon Gg`) | must not be used to identify a character |
| `GetGuildRosterInfo` names | the full name, **without** a realm suffix (`Macedonio Macedoniez`) | the authority for names in permission checks |

All of the beta values above must be measured again at launch (tracked as an issue).

### How the addon identifies a character

Because `UnitName` is not the roster's name, the addon finds its own full name in the guild roster by GUID (the
seventeenth value of `GetGuildRosterInfo`) and uses that as its identity in everything shared. Until the roster has
loaded it falls back to the `UnitName`-based key, which is also the stable key of the saved data. Names received
from other clients are compared without a `-<this realm>` suffix. `/nrage debug roster` shows the result and
`/nrage debug senders` shows the last senders exactly as the client delivered them.

## Assumed, not measured yet

- Automatic readiness checks read the equipped enchants from `GetInventoryItemLink("player", slot)` (the second
  field of the `item:` link) and the active buffs from `UnitBuff("player", index)` (name first, spell id tenth).
  Both are untested on Forever. A value that is secret or unreadable leaves the slot or buff out (unknown, never
  met). The Profile tab shows what was read, with its source.

- The libraries (Ace3 parts, LibSerialize, LibDeflate) load on the Forever build.
- The `sender` of `CHAT_MSG_ADDON` is the full name, with or without the realm suffix. If it turns out to be the
  first word only, like `UnitName`, permission lookups by sender will not work. `/nrage debug senders` (after
  another member's message arrives) shows the raw sender and whether the roster finds it.
- Addon whispers between guild members work and their sender name can be used as a whisper target.
- The behaviour of the encounter lockdown: when it starts and ends, and what happens to queued messages. The probe
  (`/nrage debug lockdown start | send | log | clear`) exists; the two-client test has not been run.
- Whether `CHAT_MSG_LOOT` and item links arrive as secret values during an encounter. Loot sessions currently take
  the item from a link typed after the encounter.

## Groups (not measured yet)

The Groups feature (`docs/LFG_PLAN.md`) is built for v1.2.0 without measuring the four P0 questions of its plan
(decided 2026-11-06). It calls the invite and group APIs through `Core/Platform.lua`. Check
these in game before relying on Groups: two clients, one with a multi-word name. Invite from the Groups tab, form and
leave a party, and check what the Groups tab shows.

| # | Question | API | Assumption in the code | Result |
|---|---|---|---|---|
| G1 | Does `InviteByName` invite the right character for a multi-word name? | `InviteByName` | the name as the guild roster gives it | not measured yet |
| G2 | Does it work with the `sender` of `CHAT_MSG_ADDON` as delivered? Run `/nrage debug senders`, then invite that exact string | `CHAT_MSG_ADDON`, `InviteByName` | the sender is the full name (see the `sender` assumption above) | not measured yet |
| G3 | Does the invite need a hardware event? Groups calls it only from a button click, and a refused call must show in the Groups tab | invite | a click | not measured yet |
| G4 | Do `IsGroupLeader`, `GetGroupSize`, `IsGroupMember` and `GROUP_ROSTER_UPDATE` behave as assumed when a party is formed and left? | group, event | yes | not measured yet |

If G1 or G2 fails, Invite does not work for that name. The fallback in the plan, a prefilled whisper through
`Platform.PrefillChat`, is also unmeasured. Nothing in this section is measured yet, and no result should be written
here until it is.

## Soft reserve loot (not measured yet)

| # | Question | API | Assumption in the code | Result |
|---|---|---|---|---|
| L1 | Does the global `RANDOM_ROLL_RESULT` exist on build 16001, and does `/roll` from every raid member arrive as `CHAT_MSG_SYSTEM`? | `RANDOM_ROLL_RESULT`, `CHAT_MSG_SYSTEM` (`Platform.ParseRoll`) | the global exists and the roll pattern is built from it, never hardcoded; every `/roll` arrives as a system message. If the global is missing or rolls do not arrive, the loot master enters rolls by hand | not measured yet |

## Guild map (not measured yet)

The guild map (`docs/GUILD_MAP_PLAN.md`) uses the APIs below, none of them measured on Forever. Each is guarded in
`Core/Platform.lua`, so a wrong assumption leaves the feature quietly unavailable (no position is sent, no pin is
drawn). **All of this must be verified in game before release.** Record the result and remove the marker.

| # | Question | API (through `Platform`) | Assumption in the code | Result |
|---|---|---|---|---|
| 1 | `C_Map.GetBestMapForUnit("player")` and `C_Map.GetPlayerMapPosition(map, "player"):GetXY()`: what do they return in the open world, and nil in instances? | `Platform.PlayerMapPosition` | a map id and `x`, `y` in 0..1; nil in an instance (also checked with `IsInInstance`) | not measured yet |
| 2 | Do `UnitInParty(name)` / `UnitInRaid(name)` find a guildmate by the name the guild roster gives (a multi-word name)? | `Platform.IsGroupMember` | yes; a miss only means the pin is also drawn | not measured yet |
| 3 | Does HereBeDragons 2.18 draw minimap pins correctly on Forever (rotation, zoom, indoors) and place world map pins? | `HereBeDragons-Pins-2.0` in `UI/MapPins.lua` | yes; it has a `WoWForever` branch upstream | not measured yet |
| 4 | Does `ChatThrottleLib` "BULK" traffic on `NRAGEPOS` with 20 or more members delay `NRAGE` messages? | `ChatThrottleLib:SendAddonMessage` | no: BULK is the lowest priority | not measured yet |

HereBeDragons was scanned for divisions that could raise `Division by zero` on this client (see the section above):
there is no literal zero and no `1 / x` operand. Its divisors are map sizes and radii that the code checks
(`data[1] == 0 or data[2] == 0` returns nil before the division) or that come from fixed tables, and the distance
divisor sits behind `dist > 1`. The one divisor that comes from the client is the minimap radius
(`C_Minimap.GetViewRadius()`, `HereBeDragons-Pins-2.0.lua`): it is not checked for zero upstream. If any division
raises in game, report it here.

```text
/dump C_Map.GetBestMapForUnit("player")
/dump C_Map.GetPlayerMapPosition(C_Map.GetBestMapForUnit("player"), "player"):GetXY()   -- 0..1 values; nil/error in an instance
/dump UnitInParty("Name"), UnitInRaid("Name")
/dump CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS.MAGE, RAID_CLASS_COLORS and RAID_CLASS_COLORS.MAGE
/dump LibStub("HereBeDragons-Pins-2.0", true)
```

## PvP (to be measured, issue #92)

Nothing PvP-related has been measured on Forever yet. Run the probe on a PvP realm, in the open world and in a
battleground: `/nrage debug pvp start`, do some honourable kills (also grey targets and repeated kills of the same
target), then `/nrage debug pvp log` and copy the result here. `/nrage debug pvp status | stop | clear` do what
they say. Every value is logged through `pcall`; a secret value shows as `<secret>`.

| # | Question | API | Result |
|---|---|---|---|
| 1 | Do the honour counters exist, and do they increase on an honourable kill, including group credit? | `GetPVPSessionStats()`, `GetPVPLifetimeStats()` | not measured yet |
| 2 | Does `CHAT_MSG_COMBAT_HONOR_GAIN` fire? What text and arguments does it carry (victim name, rank, honour)? Is it a secret value? | event | not measured yet |
| 3 | Can an addon register `COMBAT_LOG_EVENT_UNFILTERED` outside encounters? Does `CombatLogGetCurrentEventInfo()` return readable `PARTY_KILL` data (source GUID = player, destination = hostile player)? | event | Right after login the client showed "NrageAssistant has been blocked from an action only available to the Blizzard UI". The dialog does not name the call; this registration is the suspect (Midnight protects the event, and a `pcall` does not hide the dialog), not a confirmed cause. The addon no longer registers it (`PVP_COMBAT_LOG_ENABLED = false`). `/nrage debug pvp start` still tries it, so the dialog may show when you run the probe. |
| 4 | Does `IsInInstance()` return `instanceType == "pvp"` inside a battleground? | `IsInInstance` | not measured yet |
| 7 | Does the global `COMBATLOG_HONORGAIN` (and `COMBATLOG_HONORGAIN_NO_RANK`) exist, and does it match the text of `CHAT_MSG_COMBAT_HONOR_GAIN`? Is `destName` of `PARTY_KILL` readable (not secret)? | globals, event | not measured yet |

The kill feed (phase 6, #97) needs a victim name and takes it from either source, whichever works: the first `%s`
of `COMBATLOG_HONORGAIN` turned into a pattern and matched against the chat text, or `destName` of a `PARTY_KILL` by
the player. Neither is measured (#99). Without a readable name no feed entry is produced, and the tab says the feed
is not available when neither source exists on the client.
Decisions still open: the source of honourable kills (counter delta, chat event, or both) and whether killing
blows are available.

## PvP seasons (to be measured)

The PvP missions (`docs/PVP_MISSIONS_PLAN.md`, sections 2 and 5) read the client in five places that nobody has
measured on Forever yet. Each reader in `Core/Platform.lua` is guarded (a missing API, an error or a secret value gives
nil) and a mission criterion whose source does not work is shown as "Not available on this client" instead of
blocking anything. Run `/nrage debug pvp start` on a PvP realm, play, then `/nrage debug pvp log` and copy the
lines here. The probe logs the map (`GetBestMapForUnit` and `C_Map.GetMapInfo` name) at start, on login and zone
changes, the victim parsed from the honour message next to the names of the target (`victim` lines), each distinct
unit seen on `target`, `mouseover` and nameplates (`unit` lines, with `UnitIsPlayer`, `UnitIsEnemy`, `UnitClass`,
`UnitRace`, `GetUnitName(unit, true)` and `UnitName`), and the battleground winner on every
`UPDATE_BATTLEFIELD_STATUS` (`winner` lines). It also registers the unit events in `pcall`; if the client shows the
"blocked action" dialog at that moment, that is the answer to M4.

| # | Question | API | Result |
|---|---|---|---|
| M1 | Does `C_Map.GetBestMapForUnit("player")` return a stable uiMapId (not secret) in cities and contested zones? Record the ids for Orgrimmar, Stormwind, Ironforge, Darnassus, Thunder Bluff, Undercity, Stranglethorn Vale, Hillsbrad Foothills, Alterac Mountains, Ashenvale, Arathi Highlands | `C_Map.GetBestMapForUnit`, `C_Map.GetMapInfo` | not measured yet. `PVP_MISSION_ZONES` in `Core/Constants.lua` holds the Classic map ids (1454, 1453, 1455, 1457, 1456, 1458, 1434, 1424, 1416, 1440, 1417) as a starting point; fix them there once measured. Without a map id a kill never matches a zone criterion |
| M2 | Does the kill feed produce a victim name for honour kills (issue #92, questions 2, 6, 7)? Multi-word or first word? | `CHAT_MSG_COMBAT_HONOR_GAIN` text, `COMBATLOG_HONORGAIN` | not measured yet. Without a victim name no kill is logged for the missions |
| M3 | Do `UnitClass` / `UnitRace` on `target`, `mouseover` and `nameplateN` return readable file tokens for enemy players? Does `GetUnitName(unit, true)` match the feed's victim name? | `UnitIsPlayer`, `UnitIsEnemy`, `UnitClass`, `UnitRace`, `GetUnitName` | not measured yet. The unit cache (`Domain/PvPUnitCache.lua`) keys by the name as `GetUnitName(unit, true)` gives it (without the own realm suffix), compared without case; if the feed uses another form (first word only) the class and race of its kills stay unknown and the approver decides from the evidence |
| M4 | Do `NAME_PLATE_UNIT_ADDED` and `UPDATE_MOUSEOVER_UNIT` fire for enemy players without triggering the "blocked action" dialog? | events | not measured yet. The events are registered one by one in `pcall`; a refused one only removes its own source, and `distinct = class/race` missions show "Not available on this client" when none of the three could be registered |
| M5 | Does `GetBattlefieldWinner()` return the winner after a battleground, and does `UPDATE_BATTLEFIELD_STATUS` fire then? | `GetBattlefieldWinner`, `UnitFactionGroup`, event | not measured yet. The addon assumes `1` is the Alliance and `0` the Horde (the Classic values) and compares it with `UnitFactionGroup("player")`; any other value, or no winner, logs nothing |
| M6 | Does `COMBAT_LOG_EVENT_UNFILTERED` `PARTY_KILL` fire with `sourceGUID == UnitGUID("player")` for a player kill in the open world and in a battleground, without taint or blocked-action dialogs? | `COMBAT_LOG_EVENT_UNFILTERED`, `CombatLogGetCurrentEventInfo` | not measured yet. Gates phase C3 (killing blows), not implemented |
| M7 | Does `GetPlayerInfoByGUID(destGUID)` return class and race for an enemy player (also from `UNIT_DIED`)? | `GetPlayerInfoByGUID` | not measured yet. Gates C3 |
| M8 | `UnitFactionGroup("player")` and the winner value mapping of `GetBattlefieldWinner` (closes M5) | `UnitFactionGroup`, `GetBattlefieldWinner` | not measured yet. The addon assumes 1 = Alliance, 0 = Horde and compares with the own faction |
| M9 | Does `RequestBattlefieldScoreData` followed by `UPDATE_BATTLEFIELD_SCORE` give a non-nil `GetBattlefieldWinner` at the end of Warsong Gulch, Arathi Basin and Alterac Valley? Is the eighth return of `GetInstanceInfo` the map id 489 / 529 / 30? | `RequestBattlefieldScoreData`, `UPDATE_BATTLEFIELD_SCORE`, `GetInstanceInfo` | not measured yet. The addon requests the score after combat and every 30 s inside a battleground, and logs the result once per instance |
| M10 | Do the globals `DUEL_WINNER_KNOCKOUT` ("%1$s has defeated %2$s in a duel") and `DUEL_WINNER_RETREAT` ("%2$s has fled from %1$s in a duel") exist, does `CHAT_MSG_SYSTEM` fire with them for a knockout and a retreat (also for duels of nearby players), and does `UnitName("player")` match the name in the message for a character with a space in its name? | `CHAT_MSG_SYSTEM` (`Platform.ParseDuelResult`, `PvPMissionService:OnSystemMessage`) | not measured yet. The addon builds its patterns from the globals, logs only the own win and logs nothing when a global is missing |
| M6 | Are `UnitLevel` and `GetGuildInfo` readable on enemy players? | `UnitLevel`, `GetGuildInfo` (`Platform.GetEnemyDetails`) | not measured yet. An unreadable value is stored as unknown, and a skull enemy is shown as own level + 10, marked as estimated |
| M7 | Does `/targetexact` from a secure button work, outside and inside combat? | `SecureActionButtonTemplate` with `macrotext1` (`UI/IntelWindow.lua`, `UI/IntelTargetButton.lua`) | not measured yet. The buttons are changed outside combat only; a newcomer in combat cannot be targeted until combat ends |
| M8 | Do the death recap functions name the killer? | `C_DeathRecap.GetRecapEvents`, `DeathRecap_GetEvents` (`Platform.GetDeathKiller`) | not measured yet. Without a named killer, a loss uses the enemy who targeted the player in the last 10 seconds, and the debug output counts that source separately |
| M9 | Does `UNIT_SPELLCAST_SUCCEEDED` fire for enemy nameplates with a readable spell id, and are the stealth spell ids right? | `UNIT_SPELLCAST_SUCCEEDED` (`Platform.ReadSpellEvent`), `INTEL_STEALTH_SPELLS` | not measured yet. The stealth ids are Classic values to confirm on Forever |
| M10 | Does `NRAGEINT` work on `GUILD`, and on the group channel in a battleground? | `C_ChatInfo.RegisterAddonMessagePrefix`, `ChatThrottleLib:SendAddonMessage`, `CHAT_MSG_ADDON` | not measured yet. Sightings go to `GUILD` in the open world and to the group channel in a battleground |
| M11 | Is the minimap tooltip text readable? | the tooltip of the minimap button and its dots (`Domain/IntelMinimapTooltip.lua`) | not measured yet. The tooltip details are optional (the `minimapTooltip` setting) |
| M12 | Does `Menu.ModifyMenu` exist, and does it stay free of taint? | `Menu.ModifyMenu` on `MENU_UNIT_ENEMY_PLAYER` (`Platform.AddEnemyPlayerMenuEntry`) | not measured yet. The entry is added inside `pcall`; without the function it is not added and the rest of Intel works |
| M13 | Does `FromSpy` find the saved data of Spy (Forever) when both addons are loaded? | Spy's saved variables, read through the globals (`Domain/IntelImport.lua`, `FromSpy`) | not measured yet. When nothing is found, `/nrage intel import spy` says so and imports nothing |

Until M3, M4 and M6 pass in game, do not tell the guild that Spy can be removed.

## Rank mapping (not measured yet)

The rank mapping (`docs/ANNOUNCEMENTS_MODULES_PVP_PLAN.md`, part D) keys addon roles by the guild rank index. The plan
calls this measurement M10 (phase D0); the number is already used by the Intel table above, so it is written here as
**D0 / M10 (rank mapping)**.

| # | Question | API (through `Platform`) | Assumption in the code | Result |
|---|---|---|---|---|
| D0 / M10 | Do `GuildControlGetNumRanks()` and `GuildControlGetRankName(i)` (1-based) match the 0-based `rankIndex` of `GetGuildRosterInfo` / `GetGuildInfo` as `i - 1`? | `Platform.GetGuildRanks` | yes: position `i` is rank index `i - 1`, and rank index 0 is the guild master | not measured yet. If the index is shifted, the Ranks tab would show the wrong name next to a role; the stored map itself is unaffected, because members are matched by the index they report |

```text
/dump GuildControlGetNumRanks()
/dump GuildControlGetRankName(1), GuildControlGetRankName(2)
/dump GetGuildInfo("player")   -- the third value is the own rank index; compare it with the position above minus 1
```

## Group names for the blacklist alert (to be measured)

The blacklist alert compares the members of the party or raid with the blacklist. Nothing about group names has
been measured on Forever yet; the addon assumes the same behaviour as `UnitName`, and handles both possibilities:
a single-word group name that equals the first word of a listed multi-word name is reported as a possible match
("may be ..."). Check in game with a character that has a multi-word name in a party and in a raid:

| # | Question | API | Result |
|---|---|---|---|
| 1 | Does `UnitName("party1")` return only the first word of a multi-word name, like `UnitName("player")`? | `UnitName` | not measured yet |
| 2 | Does `GetRaidRosterInfo(i)` return the full multi-word name or only the first word? Is a realm suffix ever added? | `GetRaidRosterInfo` | not measured yet |
| 3 | Do `IsInGroup`, `IsInRaid`, `GetNumGroupMembers` and the events `GROUP_ROSTER_UPDATE` and `PLAYER_ENTERING_WORLD` exist and fire as on Mainline? | APIs, events | not measured yet |
| 4 | Do `RaidNotice_AddMessage(RaidWarningFrame, ...)` and `PlaySound` work for the warning? | UI | not measured yet |

verify-in-game: record the answers above here, and if the full name is available the first-word fallback can be
removed. Every call is guarded, so a missing API or a secret value leaves a name out instead of raising.

## Redesign APIs (phase P0, to be measured in the game)

The UI redesign (`docs/REDESIGN_PLAN.md`) depends on a few client APIs nobody has measured on Forever yet. Each one is
wrapped in `Core/Platform.lua` behind `pcall` and an availability check, and the feature that needs it ships
**disabled or hidden** when the check says it is missing. Record the result of every row, then update the table and
remove the "not measured yet" marker.

| # | Question | API (through `Platform`) | Feature that depends on it | If unavailable | Result |
|---|---|---|---|---|---|
| 1 | Does `GetGuildInfo("player")` return the rank index (third value), and is 0 the guild master? | `GetGuildInfo` (`Platform.GetOwnGuildRank`) | Admin = the guild master only (plan 3.4.2) | Nobody is admin: fix before shipping | not measured yet |
| 2 | Does `IsGuildLeader()` exist and answer a boolean? | `IsGuildLeader` (`Platform.IsGuildLeader`) | Second source for "I am the guild master" | The rank index alone decides | not measured yet |
| 3 | Does `GetGuildRosterInfo` return `isOnline` as the ninth value? Is it kept up to date without a new request? | `GetGuildRosterInfo` (`Platform.GetGuildRosterEntry`, `online`) | Online crafters first, "Connected only", disabled "Ask" for offline members | Every crafter shows as offline-unknown; "Ask" stays enabled | not measured yet |
| 4 | `IsInRaid`, `GetNumGroupMembers`, `GetRaidRosterInfo`, `UnitName("partyN")`: do they exist, and do they return the full multi-word name or only the first word? | `Platform.GroupApiAvailable`, `Platform.GetFullGroupNames` | "Fill from current group" (Raid, Attendance) | The button is hidden | not measured yet |
| 7 | Do the events `TRADE_SKILL_SHOW` and `TRADE_SKILL_LIST_UPDATE` fire, and is `TRADE_SKILL_LIST_UPDATE` fired before the recipe list is complete? | events (registered through `Platform.TryRegisterEvent`) | When to scan | Scan on `TRADE_SKILL_SHOW` only | not measured yet |
| 8 | Does a recipe id give a name and icon through `C_TradeSkillUI.GetRecipeInfo(id)` when no window is open, or only through the spell (`C_Spell.GetSpellInfo(id)`)? Does `C_TradeSkillUI.GetRecipeOutputItemData(id)` give a link? | `Platform.GetRecipeInfo` | Recipe names, icons and the item link in the "Ask" text | The recipe shows as `Recipe <id>` without an icon | not measured yet |
| 10 | Do `LOOT_OPENED`, `GetNumLootItems`, `GetLootSlotLink`, `GetLootSlotInfo` work on a boss corpse, and are the links readable (not secret values) right after the kill? Does `ENCOUNTER_LOOT_RECEIVED` fire and carry the link? | `Platform.LootWindowAvailable`, `Platform.GetLootWindowItems` | The "Last boss loot" strip in the Loot tab | The strip is not shown | not measured yet |
| 12 | Does `Frame:SetResizeBounds` exist (else `SetMinResize`)? | `Kit/Shell.lua` | Resizable windows | Fixed size | not measured yet |

### Checklist for the owner (run these in the game, then fill the Result column)

```text
/dump GetGuildInfo("player")                       -- 3rd value is the rank index; the GM should be 0
/dump IsGuildLeader and IsGuildLeader()
/dump select(9, GetGuildRosterInfo(1))             -- isOnline, repeat for a few rows (online and offline)
/dump IsInRaid(), IsInGroup(), GetNumGroupMembers()
/dump GetRaidRosterInfo(1)                         -- in a raid; is the name the full multi-word name?
/dump UnitName("party1")                           -- in a party
/dump GetProfessions()                             -- 5 values: prof1, prof2, archaeology, fishing, cooking
/dump GetProfessionInfo((select(4, GetProfessions())))   -- fishing, when learned
/dump C_TradeSkillUI.GetBaseProfessionInfo()       -- with a profession window open
/dump #C_TradeSkillUI.GetAllRecipeIDs()
/dump C_TradeSkillUI.GetRecipeInfo(C_TradeSkillUI.GetAllRecipeIDs()[1])   -- look at .learned, .name, .icon
/dump C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked()
/dump C_TradeSkillUI.GetRecipeOutputItemData and C_TradeSkillUI.GetRecipeOutputItemData(C_TradeSkillUI.GetAllRecipeIDs()[1])
/dump C_Spell and C_Spell.GetSpellInfo(C_TradeSkillUI.GetAllRecipeIDs()[1])
/dump ChatFrameUtil and ChatFrameUtil.OpenChat, ChatFrame_OpenChat
/run ChatFrameUtil.OpenChat("/w Test hello")       -- the edit box must open with the text and send nothing
/dump GetNumLootItems()                            -- while a boss corpse is open
/dump GetLootSlotLink(1)
/dump GetPhysicalScreenSize and GetPhysicalScreenSize()
/dump CreateFrame("Frame").SetResizeBounds
```

For the two events, log them for a minute while opening professions and a corpse:
`/run local f=CreateFrame("Frame") for _,e in ipairs{"TRADE_SKILL_SHOW","TRADE_SKILL_LIST_UPDATE","LOOT_OPENED","ENCOUNTER_LOOT_RECEIVED"} do pcall(f.RegisterEvent,f,e) end f:SetScript("OnEvent",function(_,e,...) print(e,...) end)`

## APIs the addon uses

`/nrage debug selftest` checks each of these on the running client.

| Area | APIs |
|---|---|
| Identity | `UnitGUID`, `UnitName`, `UnitClass`, `UnitLevel`, `UnitFactionGroup`, `GetNormalizedRealmName` |
| Gear and professions | `GetAverageItemLevel`, `GetProfessions`, `GetProfessionInfo` |
| Guild | `IsInGuild`, `GetGuildInfo`, `C_GuildInfo.GuildRoster`, `GetNumGuildMembers`, `GetGuildRosterInfo`, `C_Club.GetGuildClubId`, event `GUILD_ROSTER_UPDATE` |
| Messaging | `C_ChatInfo.RegisterAddonMessagePrefix`, `C_ChatInfo.SendAddonMessage`, `C_ChatInfo.InChatMessagingLockdown`, event `CHAT_MSG_ADDON` |
| Encounters and combat | events `ENCOUNTER_START`, `ENCOUNTER_END`, `PLAYER_REGEN_DISABLED`, `PLAYER_REGEN_ENABLED` (the lockdown probe) |
| PvP counters (**not measured yet**, #99) | `GetPVPSessionStats`, `IsInInstance`, `CombatLogGetCurrentEventInfo` (also the destination name, for the kill feed), the globals `COMBATLOG_HONORGAIN` and `COMBATLOG_HONORGAIN_NO_RANK`, events `CHAT_MSG_COMBAT_HONOR_GAIN`, `PLAYER_PVP_KILLS_CHANGED`, `COMBAT_LOG_EVENT_UNFILTERED`. Each is guarded and registered in `pcall`, so a missing or restricted one disables only that counter; they are not in the self test on purpose, because a missing one would show a permanent warning on the minimap button |
| PvP probe | the above plus `GetPVPLifetimeStats` (`/nrage debug pvp`, to answer #99) |
| Guild map (**not measured yet**) | `C_Map.GetBestMapForUnit`, `C_Map.GetPlayerMapPosition`, `UnitInParty`, `UnitInRaid`, `IsInInstance`, `ChatThrottleLib`, the globals `RAID_CLASS_COLORS`, `CLASS_ICON_TCOORDS`, `HBD_PINS_WORLDMAP_SHOW_CONTINENT`, events `CHAT_MSG_ADDON` (prefix `NRAGEPOS`), `GROUP_ROSTER_UPDATE`. Each is guarded; not in the self test on purpose |
| PvP probe | the above plus `GetPVPLifetimeStats`, `C_Map`, the unit functions and `GetBattlefieldWinner` (`/nrage debug pvp`, to answer #99 and the PvP seasons questions M1 to M5) |
| PvP missions (**not measured yet**) | `C_Map.GetBestMapForUnit`, `UnitIsPlayer`, `UnitIsEnemy`, `UnitClass`, `UnitRace`, `GetUnitName`, `GetBattlefieldWinner`, `UnitFactionGroup`, events `PLAYER_TARGET_CHANGED`, `UPDATE_MOUSEOVER_UNIT`, `NAME_PLATE_UNIT_ADDED`, `UPDATE_BATTLEFIELD_STATUS`. Each reader is guarded and each event registered in `pcall`; not in the self test, for the same reason as the PvP counters |
| Group and warning (**not measured yet**) | `IsInGroup`, `IsInRaid`, `GetNumGroupMembers`, `GetRaidRosterInfo`, `UnitName("party1".."party4")`, `RaidNotice_AddMessage`, `RaidWarningFrame`, `PlaySound`, events `GROUP_ROSTER_UPDATE`, `PLAYER_ENTERING_WORLD`. Each is guarded and registered in `pcall`; not in the self test on purpose |
| Intel (**not measured yet**) | `C_CVar.GetCVar` and `SetCVar` (`nameplateShowEnemies`), `UnitIsPlayer`, `UnitIsEnemy`, `UnitClass`, `UnitRace`, `UnitLevel`, `GetGuildInfo`, `UnitFactionGroup`, `IsInInstance`, `GetPVPSessionStats`, `C_DeathRecap.GetRecapEvents`, `Menu.ModifyMenu`, `ChatThrottleLib`, events `NAME_PLATE_UNIT_ADDED`, `NAME_PLATE_UNIT_REMOVED`, `PLAYER_TARGET_CHANGED`, `UPDATE_MOUSEOVER_UNIT`, `PLAYER_DEAD`, `UNIT_SPELLCAST_SUCCEEDED`, `CHAT_MSG_COMBAT_HONOR_GAIN`, `PLAYER_PVP_KILLS_CHANGED`, `CHAT_MSG_ADDON` (prefix `NRAGEINT`). Each is guarded and registered in `pcall`; not in the self test on purpose |
| Time | `GetServerTime`, `GetTime`, `date`, `time` |
| UI | `CreateFrame`, `C_Timer.After`, `C_Timer.NewTicker`, `C_AddOns.GetAddOnMetadata` |
| Load | events `ADDON_LOADED`, `PLAYER_LOGIN`, `PLAYER_GUILD_UPDATE`, `## SavedVariables` |

All access goes through `NrageAssistant/Core/Platform.lua`, so a change in the client API is fixed in one place,
and the domain code is tested against fakes.

## Restrictions to keep in mind

Forever adopts the Midnight addon restrictions: during an encounter `C_ChatInfo.InChatMessagingLockdown()` is true
and sending addon or chat messages is blocked, and some combat data and chat arrive as secret values that cannot
be inspected, compared or saved. The addon is therefore a coordination tool for outside combat: nothing is sent
during the lockdown, and anything raising on a secret value is dropped. Re-read the restriction notes after every
Forever or Mainline patch, because they may reach Forever in the following one.

## Division by zero raises an error on the Forever client

Found in game on the Forever client: `LibSerialize` failed to encode any message with `Division by zero`
(`LibSerialize.lua:1562`, `1 / num < 0`, its test for negative zero). Every message carries a `0` (the protocol
minor), so nothing was ever sent. Standard Lua gives `inf` for `1 / 0`; this client raises.

Also, `LibStub` returns one instance per library name, and other addons (DBM ships `LibSerialize` too) load first,
so asking for `LibSerialize` returned DBM's copy. The vendored copy is therefore patched and registered as
`NrageAssistant-LibSerialize` (see `Libs/README.md`). Never divide by a value that can be zero in addon code
either.
