# Privacy and data

What Nrage Assistant stores, what it shares and how to take it back. The guild's decisions on retention and on
which fields are shared are still open (see the issues labelled `decision`).

## The short version

- Nothing about you leaves your client until you say so, one kind of data at a time, except two things that are on
  by default and can be switched off: sharing your map position, and sharing enemy sightings (see *Enemy players*).
- **Addon messages are not encrypted or confidential.** Anything shared is readable by every guild member running
  the addon, and possibly by others. Do not share what you would not put in guild chat.
- The addon is meant for the Nrage guild only and disables itself elsewhere.

## What is stored on your machine

Everything is kept in the game's `SavedVariables` (`NrageAssistantDB`). It is a normal file on your disk, not a
secret store.

| Data | Where it comes from |
|---|---|
| Your sheet: class, level, item level, professions, guid, and the fields you declared (role, main, notes) | read from the game, or typed by you |
| Your readiness confirmations | you |
| Profiles received from other members | the guild channel |
| Your PvP counters (honourable kills, killing blows, per day for 30 days) | read from the game |
| PvP counters received from other members | the guild channel |
| Recent guild kills (killer, victim, place), in memory only | the guild channel, and your own kills |
| Your map position, if you chose to share it, and the positions other members share, in memory only | read from the game map, and the guild channel (prefix `NRAGEPOS`) |
| The guild blacklist: names of players, a short free-text reason, who added each one and when | you, or received |
| Enemy players you met: name, class, race, level, guild, faction, when first and last seen, how often, your wins and losses against them, and the map and position you stood at when you last met them | read from the game, and your own honourable kills and deaths; shared only as a sighting |
| Your personal Kill on Sight list and Ignore list | you; never shared |
| The guild Kill on Sight list: name, category, reason, who added each entry and when, and who changed it last | you, or received over the guild channel |
| Enemy sightings you receive, in memory only, for two minutes | the guild channel, or your group in a battleground (prefix `NRAGEINT`) |
| Tombstones of removed guild Kill on Sight entries | local removals and received ones |
| Which members run the addon, their version and when each was last heard from | the guild channel |
| Raid events, attendance, assignments, loot sessions and awards | you, or received |
| Tombstones (records of deletions) | local deletions and received ones |
| Assignment templates (each keeps the roster of the event it was saved from) | you; never shared |
| Raid rosters and the role and roster the guild master assigned to each member | the guild master, received over the guild channel |
| Your PvP mission log, for the active season only: each honour kill (time, victim name, zone id, open world or battleground, the victim's class and race when you had seen them, and whether the victim was on the guild Kill on Sight list), each battleground win, and your claims | your own kills and what you see in the game; never shared except inside a claim |
| PvP seasons: the season, its missions and prizes, the PvP officers, who earned how many points for which mission (the grants), and the final standings of past seasons | the guild master and PvP officers, received over the guild channel and from a catch-up whisper |

Every stored value keeps where it came from (`observed`, `declared` or `received`), when, and who authored it.

## Rosters are a filter, not a lock

The guild can split its raiders into rosters (teams). A player sees in the window only the events, reports and loot
of their own roster, and the loot popup and the voting window only open for the members of the roster of a session.
**This is a visibility filter in the interface, not access control.** Raid data still travels over the guild addon
channel, which is not private: every guild member with the addon receives all of it (all rosters), and anyone who
reads their saved data or the channel can see it. What the roster does enforce is who may change what (a raid
leader only acts on the events of their roster). Real confidentiality would need each roster's data to be whispered
member by member, which this addon does not do.

The addon role of a member (member, raid leader, loot council) and their roster are set by the guild master and
shared with the whole guild: everybody can see who is in which roster.

## Your sheet is shared automatically

**Your sheet is shared with the guild without a consent switch** (decision in issue #36). Every guild member
running the addon receives it after you log in and again whenever it changes, at most once every 30 seconds, and you
receive theirs. It holds:

| Shared | |
|---|---|
| class and level | always |
| item level | when known |
| professions and skill | when known |
| declared role and main | when you set them |
| recipes you have learned | after you open each profession window |

Never shared: your **declared notes** (they stay on this computer), the enchants and buffs the readiness checks read
from your character, your guid, your inventory and chat. The Profile tab lists what is shared and when it was last published. Text you declare has escape characters (`|`) and control characters stripped before it is sent. Like
every addon message the sheet is **not encrypted**, and the only way not to share it is not to run the addon.

**PvP counters are shared automatically, without a consent switch.** Every guild member running the addon
receives your honourable kills and killing blows (open world and battleground, totals and today's count), and you
receive theirs; that is what the ranking shows. Nothing else about the fights is shared: no victim names, places or
times of single kills. Like every addon message they are **not encrypted**, so anyone able to read the addon
channel can read them. An admin can reset a member's counters.

**The kill feed shares the names of the players you kill.** When you kill a player, the guild members running the
addon receive the victim's name, whether it was in the open world or a battleground, and whether you landed the
killing blow, together with your name as the sender. It is always on, in the open world and in
battlegrounds, and cannot be turned off. The *Recent kills* sub-tab of the PvP tab only lists your own kills. Kills are sent about 5 seconds after they happen, at most 5
per minute and never during an encounter. The feed is not saved: the last 50 entries are kept in memory until you
log out. Like every addon message it is **not encrypted**, and a message already sent cannot be recalled.

**The blacklist shares names and free text about other people.** When you add a player to the guild blacklist, every
guild member running the addon receives the player's name, the reason you typed (up to 100 characters) and your
name as the author, and you receive the entries of the others; a member who logs in later gets the whole list from
a leader. There is no consent switch: adding a player is the act of sharing, and anyone with a guild role can do
it. Only the guild master and officers can remove an entry. The reason is about a third party who has not agreed
to it, so write only what you would say to them in the guild channel. Like every addon message these are **not
encrypted**, a message already sent cannot be recalled, and removing an entry does not erase copies held by
clients that never received the removal (the removal itself is remembered for 30 days). The blacklist is not part
of the text export.

Other data is shared because of the role someone plays, not by your choice: a raid leader recording attendance
publishes it, and a loot session's candidates, votes and awards are published to the guild. Loot **votes are
visible to everyone** while a session is open.

## PvP seasons

A season's ledger is shared with the whole guild like the rest of the shared data: the points each player was granted
and by whom, and, for a PvP officer, the dates the flag was on. A claim (what a member asks points for, with a note)
goes over the guild channel too, and only admins and PvP officers keep it. When a season is closed, every client
keeps the final standing and the delivery list and drops the detail (each grant, the pending claims).

**The mission log.** While a season is active, the addon keeps a log in your `SavedVariables`, per character, of your
own honour kills (time, the victim's name, the zone id, open world or battleground, and the victim's class and race)
and battleground wins, at most 2000 rows. Class and race come from a cache of the enemy players you saw (target,
mouseover, nameplates), which lives in memory only and is never saved or sent. Grey kills are not logged. The log is
**not shared**: only when you press *Claim* does a claim go to the guild channel with up to 60 of the rows that back
it (time, victim, zone, place, class and race), the counts and the note you typed, so an admin or PvP officer can
check it. The claim is repeated about every 10 minutes while it is waiting, so an officer who logs in later gets
it, and only admins and PvP officers keep it. When the season closes, the log, your claims and the pending claims of
everyone are deleted.

## Enemy players (Intel)

Intel records the enemy players you meet and can tell the guild about them. Everything here is about people who have
not agreed to it, so read the switches before you play with them.

- **Sharing sightings is on by default.** The addon told you once in chat when it was turned on. A sighting carries
  the enemy's name, class, race, level and whether they are stealthed, and **your position**: the map and the
  coordinates where you were when you saw them. Every guild member running the addon receives it, so the guild learns
  where you were, not where the enemy was. Sightings go to the guild in the open world and to your group in
  battlegrounds. Nothing is sent from arenas, dungeons or raids, or during an encounter.
- **To switch sharing off**, run `/nrage intel config`, open *Sharing* and clear **Share sightings with the guild**.
  Your own records and lists stay on your machine as they are.
- **Received sightings stay in memory only.** They are kept for two minutes, for at most 200 enemies, and are gone
  when you log out.
- **Your records are saved.** Each enemy you meet is kept in your `SavedVariables` with the fields of the table above.
  The guild Kill on Sight list is not part of this: it is shared, as described below.
- **Your personal Kill on Sight and Ignore lists never leave your client.** An ignored player gives no alert and is
  not shared.
- **The guild Kill on Sight list is shared with the guild.** Every entry goes to every member running the addon, with
  its name, category, reason, the member who added it and the member who last changed it. Removals are shared too.
  Anyone can add an entry; the author, the GM or the CoGM can change it; the author, the GM or the CoGM can remove it.
  The reason is about a third party, so write only what you would say in guild chat. Like every addon message these
  are **not encrypted**, and a message already sent cannot be recalled.
- **Bounties** count kills of players who are on the guild list at the moment of the kill, and that flag is saved in
  your mission log of the season (see *PvP seasons*).

## Your map position

Your position on the map is shared only while **Share my position** (settings, the gear of the window) is
**on by default**. While it is on, the addon sends the map and your coordinates to the guild channel every few
seconds while you move, on its own addon prefix (`NRAGEPOS`); the message carries only the map and two numbers, not
your name, class or level (the others already know those from the guild roster). Guildmates see you as a pin on the
minimap and the world map. Nothing is saved: positions are kept **in memory only** and forgotten by everyone after 60
seconds without a new message. Switching sharing off tells the guild once to forget you and sends nothing more. The update to schema v14 turned it
on for every account where it was off, and the player was told once at login; a choice to switch it off afterwards is
kept.
Nothing is sent from an instance or a battleground. Receiving and drawing do not need sharing: **Show guildmates on
the minimap** and **Show guildmates on the world map** (both on by default) only control what you see.

## Groups

Group posts and applications travel on the **guild channel**, so **every member running the addon can read them**.
Only a post you make and an application you send are shared, and only when you click:

- A post carries your character name as the leader, the type, the title, the roles still needed, the party size, and
  the minimum level and note if you set them.
- An application carries your character name, the role you go as and your note.
- Your level is never sent. A minimum level is checked by the applicant's own client, and the leader sees only who
  applied.

Anything you write in a title or a note is readable by every addon user in the guild, so write only what you would
say in guild chat. Like every addon message, these are **not encrypted**.

The leader's active post and incoming applications are saved locally for that character so the leader can resume them
after a UI reload. Closing the post or logging in normally clears that local copy. The received board and your own
outgoing application are kept in memory. When the leader closes a post, the others drop it at once. If a post stops
being republished, the other clients forget it six minutes after the last message.

## Crafting requests

Completed, cancelled and expired requests are removed after one hour. Completed requests retain a compact
record with the request ID, crafter, points and completion time for the cumulative classification.
The terminal revision is retained locally for 24 hours to reject recent stale messages.

Crafting requests use the guild addon channel. Members running the feature can see the requester, recipe or item,
quantity, comments, priority, expiry, offers, selected crafter and confirmed delivery. The ranking shows character
names and points. Offer notes are shared with the requester and selected crafter as part of the offer. Requests and
confirmations are saved locally, and a guild master or co-guild master can relay the history to another guild member.
A reply via the chat box is sent by the player through the game's whisper channel.

## Taking data back

- A sheet that was already published **cannot be recalled** from the clients that received it.
- Deleting an event or an assignment sends a tombstone so other clients delete it too, but a client that never
  receives it keeps its copy.
- A tool to view, export and delete your own data is planned (tracked as an issue).

## Retention

Events are purged from your client 90 days after their start, and tombstones after 30 days. These periods are
placeholders until the guild decides them. Enemy players you have not met for 180 days are removed when you log in,
and at most 5000 are kept, the least recently seen first to go.

## Where data comes from when it is not yours

Everything received is validated before it is stored, and marked `received`. A received value is never shown as
verified, and a received profile older than seven days is shown as `stale` in the roster.
