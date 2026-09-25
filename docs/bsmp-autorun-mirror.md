# Map autorun start mirroring

`1261 - BSMP Autorun Mirror.rb` mirrors starts of map-event autorun pages that
`1245` would suppress on a non-owner. No map/event allowlist is required.
Existing `SHARED_CUTSCENE_EVENTS` keep their previous independent execution.
Parallel pages and autorun common events are not mirrored.

The map owner announces the exact page when its main interpreter begins running
it. Peers already on that map queue the original command list, even if synced
flags subsequently select a terminal page. They do not replace a running map
interpreter, start during battle/transfer, or requeue a duplicate run token.
Leaving the map/lobby discards queued runs. A departing source cancels its queued
runs and releases a mirror waiting for a battle result (without inventing a win).
This is not rollback or complete recovery of partially executed visual effects.

Packets 57 (AUTORUN_START: map;event;page;run) and 58
(AUTORUN_BATTLE_RESULT: map;run;battle_ordinal;result) are reserved in Core.
The server only relays these guest packets from the registered map owner.
Both peers need the updated scripts and matching event data.

Battles still start through the existing global BSMP mechanism. A mirrored
BattleProcessing never requests a second fight; it waits for the original
interpreter's result for that run and ordinal, including escape/loss. Results
remain available if the peer only starts the queued autorun after the fight.
Nested common events inherit this context explicitly via command_117.
The lobby host also suppresses natural world autoruns when visiting a guest-owned
map, so it follows the same queued-start mechanism.

## Limits

This is not the planned online interpreter. Choices, ordinary switch/variable
writes, rewards, movement and visual timing retain existing execution semantics.
Running a full page on multiple peers can still duplicate relative progress or
race with page changes on NPCs. Mirroring death common events and other existing
scene mechanisms may need further integration for events beyond the initial
examples. These behaviours must be checked in multiplayer; unit tests do not
establish that the full game scenes finish correctly.

## Validation

Run `ruby tests/bsmp_autorun_mirror_test.rb` outside the game. The harness tests
pinned pages, duplicate packets, busy/battle/transfer guards, map/disconnect cleanup,
source announcements, exclusions, multiple battles and all result branches,
child-interpreter context, and departure while waiting.
Runtime code uses Ruby 1.9-era syntax and interpreter instance variables; no
Fiber.current, thread-local context, extra standard libraries, or modern Ruby API.
Local verification used Ruby 2.6, not the game's embedded Ruby 1.9.2.

Two-peer playtest:

1. Map080, EV123 group: choose the battle branch, finish with different dialogue
   speeds. Guest should queue EV102 and reach its FadeinScreen. Check var59 too.
2. Map093, EV043/075-078 group, then EV048 battle: test win and loss. Guest should
   execute the corresponding CE125/78 continuation without a second battle and
   remove the appropriate screen effects (blur reset is conditional on switch27).
3. Repeat with a guest owning the map; verify host receives the same continuation.
4. Ordinary doors/shops and parallel events should retain previous behaviour.

With debug logging enabled, look for `autorun send` and `autorun queued` with
map/event, zero-based page and run token.
