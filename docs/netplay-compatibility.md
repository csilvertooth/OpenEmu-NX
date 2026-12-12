# Network Play compatibility catalog

The bundled OpenEmu/NetplayCompatibility.json records exact ROM SHA-256, system, runtime profile, app version, test status and evidence. Unknown hashes and new runtime profiles display ! Untested. ROM hacks are separate entries.

The expanded SNES runtime accepts games without a title allowlist, with two standard joypads or an experimental 3–5-player multitap and fresh SRAM. PAL uses its native frame interval. Other consoles remain visible but need a netplay runtime integration before they can host. Installed local-play cores alone do not provide deterministic rollback.

To promote a game to tested, record matching two-machine state hashes, direct and relay runs, save/leave/resume, and manual controller/audio checks. Include region, revision, controller and sidecar limitations and the exact runtime profile. Historical evidence is retained, not applied automatically to new runtimes. The initial entry preserves the 0.1.5 Mario Kart evidence.

No ROM data or download links belong in this catalog. Submit test evidence through repository issues for review before catalog updates ship.

## Experimental SNES multitap

The host selects 2–5 players before creating a room. All selected players must
join before starting. Each Mac uses its own controller/keyboard bindings for its
assigned player slot; bindings are never copied between players. Spectators do
not consume player slots. The selected capacity is not a claim that the game
supports that many players.

The 3–5-player runtime connects a joypad to port 1 and a multitap to port 2.
Player count is part of the runtime profile and saved-state identity. Every
player's actual inputs must arrive before a frame is confirmed. Local inputs
remain unchanged during rollback; replayed audio is discarded. Multitap saves
record all player slots in version 2 journals; two-player journals retain their
existing format. A departing player ends the active session, retaining the other
room members so a replacement can join before a restart.

Development checks on 2026-11-12 passed 600-frame delayed-input rollback and
save replay with Secret of Mana at three players and Super Bomberman 2 with
five adapter slots. Independent three- and five-client local network tests also
matched state hashes with simulated 20 ms send delay and 1% packet loss. The
five-slot test verifies transport/adapter handling, not five-player gameplay in
Bomberman 2. A 5,400-frame four-client Bomberman 2 run reached a four-human-player battle,
accepted independent directional and bomb inputs, and matched state hashes at
about 60 fps. A five-client saved-session restore and continuation also passed.
These were automated local-process tests, not a new cross-Mac audio listening test.

These profiles remain untested in the public compatibility catalog pending
cross-Mac direct/relay checks and hands-on controller/audio validation. The new
multiplayer input path currently uses reliable GNS messages via the host;
higher-loss Internet behavior still needs measurement. Matching lobby and app
updates are required; an older lobby cannot admit more than two players.

### Four-player cross-Mac check — 2026-11-12

Super Bomberman 2 completed 5,400 frames with two independent clients on each
of two Macs. All four confirmed the same final state and video hashes after
entering a four-human-slot battle with scripted directional and bomb inputs.
Simulation rates were 60.10, 60.03, 60.03 and 60.00 fps with 20 ms simulated
send delay and 1% loss. The host saved all 5,400 confirmed frames.

This test exposed a direct-LAN listener issue on a Mac with two network
interfaces: replies used a different source address from the advertised host.
The listener now binds the advertised interface explicitly. The successful run
used that correction. Opt-in headless local-test connection diagnostics are
available through `network_debug`; normal sessions do not enable verbose logs.

This was an automated direct-LAN check, not a four-person controller test or an
audio listening test. Relay testing and hands-on validation remain outstanding.
The isolated test lobby was shut down; the deployed lobby and installed apps
were not replaced.

### Four-player hosted relay validation — 2026-11-13

The private 0.1.8-beta.2 candidate completed a 600-frame Super Bomberman 2
four-player TURN run across Mac host and Mac peer with identical final
state hashes on all four clients (approximately 59.5–60.1 simulation fps).
A second run resumed the host’s 600-frame save, ran another 600 frames,
and saved frame 1200 with matching state hashes on all clients (about 60 fps).
Guest departure invalidated the session and rejoining reused its player slot.
These checks are headless; controller feel and physical audio still require
a hands-on check. Three guest processes on the MacBook simulate the other
players, so this is not yet a four-machine Internet validation.

The run exposed two setup issues: concurrent room writes now return a
retryable response with staggered server retries, and multi-player ICE
setup allows 45 seconds while the gameplay disconnect deadline remains
unchanged. The two-player hosted-relay baseline also passed.
