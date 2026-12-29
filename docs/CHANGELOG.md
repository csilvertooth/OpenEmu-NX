# 0.9.3 (153)

- Sending many games to another device no longer stops at the first one it can't use. Those games are skipped, and a list at the end shows each name, ZIP and reason.
- **Cores & BIOS** shows at a glance which cores need a BIOS file and which are missing one. A checkbox shows only the cores with missing BIOS files.

Requires an Apple Silicon Mac running macOS 14 or later. Network Play is experimental. Games and BIOS files are not included.

tvOS coming soon.

# 0.9.2 (152)

- Arcade games choose the core that works. If MAME or FBNeo can't load a game's ZIP, OpenEmu-NX tries the other one when both are installed, and remembers which one worked.
- Clearer help when you import loose arcade files: keep the original ZIP, with its original name.
- Network Play handles more kinds of games and controllers, and checks that both players use a matching system before a game starts or downloads.

**Network Play** — NES, Genesis and GBA link games need 0.9.2 on every Mac. Update everyone before you play.

Requires an Apple Silicon Mac running macOS 14 or later. Network Play is experimental. Games and BIOS files are not included.

tvOS coming soon.

# 0.9.1 (147)

- Choose cores by console during setup. Multiplayer cores are highlighted, and only the consoles you check appear in your library.
- Import games for a disabled console to enable it or install a compatible core. When several cores are available, choose one for the batch. You can also skip that console.
- SNES9x and Flycast now update with the app. Setup leaves both unchecked until you select them.
- Review older files before opening your library or use **Settings → Library → Review Older Data** to schedule a review at next launch. OpenEmu-NX verifies a recovery copy before offering to move the original folder to Trash.

**Upgrading** — Back up your library and saves first. Allow space for the recovery copy and restored files. Existing libraries stay separate. Hold Option at launch to open a recovered Game Library. Keep the original if another app uses it.

Requires an Apple Silicon Mac running macOS 14 or later. Network Play is experimental. Games and BIOS files are not included.

tvOS coming soon.

# 0.1.9 (128)

[Direct Connect](HOSTING.md) adds **Download & Join…** on Mac. A matching local copy is used automatically. Missing games require host permission and player confirmation before transfer.

# 0.1.8 (126)

Guests connect automatically when the host starts a lobby game. Manage individual save states from the Mac library.

# 0.1.8 Beta 3

An updated library and multiplayer experience for OpenEmu-NX.

- Artwork-focused game pages, grouped console sidebar, search and list view, plus a consistent purple theme across Settings and Network Play.
- Browse multiplayer saves, resume a session or locate a file in Finder. Deleting a save moves it to Trash. New autosave filenames include game name, date, time and player count.
- Experimental multi-core netplay, GBA link play and SNES multitap support for compatible games.
- Compressed ROM support uses the extracted game hash so compressed and uncompressed copies can match.
- Controller and keyboard mappings remain local to each player, with clearer connection feedback.
- Updated first-launch What's New and About presentation.

Netplay remains experimental; compatibility depends on the game and core. ROMs and BIOS files are not included. Apple silicon, macOS 14 or later.

Validation: the preceding preview was tested interactively, and networking was confirmed by the user. Save naming and recoverable Trash operations passed focused checks; the final Delete button interaction was not independently completed through UI automation. No new cross-Mac gameplay run was performed for this packaging update.


## 0.1.7-beta.5

- Corrected all app icon asset variants, including dark appearance, to use the approved D-pad and two-button artwork.
- Added the project banner to a compact About window without stretching or cropping.
- Credits now name Chris Silvertooth alongside OpenEmu, OpenEmu-Silicon and emulator core contributors.

Validation: successful build, icon variant checks and user-approved visual inspection. Gameplay code is unchanged from Beta 4. Build 52.

## 0.1.7-beta.4

- Network play uses each Mac’s own saved controller layout, independently of the other players.
- Fixed keyboard-only input in the foreground network game window; background keyboard permission is not required.
- Added a branded connecting animation with player names, room presence, connection stages and saved-game restoration progress.
- Restored the approved D-pad and two-button icon in the release package and build source.

Validation: build, focused input checks and connecting-screen visual check passed. Two-Mac gameplay was confirmed working by the tester. Signed and notarized release, build 51.

## 0.1.7-beta.2

- Stable lobby address: https://lobby.azimuthsystems.net.
- Automatically migrate the previous default AWS address; preserve custom lobby settings.

## 0.1.7-beta.1

- Central Lambda lobby for rooms, invites and approved relay registration; relay servers carry TURN traffic.
- Games and relay lists refresh on demand. Joined rooms receive live updates.
- Player name is editable on both Host and Join, with clear missing-name errors.
- Button pulse no longer paints a rectangular background behind the native button.
- Simpler D-pad and two-button app icon; updated beta welcome notes.
- Prevent startup failure when the legacy library view has no sidebar selection.

Both players should update for the central lobby. Network play remains experimental outside validated game/core combinations. ROMs and BIOS files are not included.

# 0.1.6 testing

- Redesigned Network Play with Host, Join, Relays and Settings tabs, centered navigation, fixed player fields, a scrollable host list and compact game status.
- Clearer Create Room, Start Game and Connect actions, with invite-code joining and player/room name placeholders.
- Host-approved ROM transfers before gameplay, progress feedback, SHA-256 verification and library artwork refresh.
- Collapsible sidebar sections, favorite consoles, vendor/custom grouping and drag ordering; corrected Nintendo grouping.
- Updated first-launch What’s New notes.

Validation: Release build and focused UI checks passed. Earlier two-Mac gameplay and pre-start transfer checks passed, with user-confirmed controls and audio. Drag reordering needs further hands-on testing because the UI automation could not perform the drag gesture. This release has not received a fresh full-game regression run.

Apple Silicon Mac required. SNES netplay is experimental; untested games and ROM hacks are marked in the app. Other emulator systems are not supported by the netplay runtime yet. ROMs and BIOS files are not included.

# OpenEmu-NX changes

## 0.1.5 testing

- Add safe IPS, BPS and UPS ROM patching, with SNES as the primary target and other cartridge systems marked experimental.
- Add base-game cover artwork and mod-name overlays, including a right-click option for already patched games.
- Fix helper-launch failures that prevented games from starting.
- Add public/custom STUN options and a wider Network Check with troubleshooting guidance and current-session route reporting.
- Add optional host-approved, player-only ROM downloads with ownership confirmation, SHA-256 verification and normal library import placement. Spectators cannot download.
- Show updated What's New notes once on the first launch of this version; refresh first-run setup notes and NX branding.

Validation: two Apple Silicon Macs completed 600 synchronized frames per test for direct play, Automatic relay fallback with direct candidates excluded by the test harness, and reconnection after a peer ROM download. Rejection checks covered disabled sharing and spectator downloads. This is not a fresh separate-ISP/hotspot test, nor a new subjective audio/controller test.

## 0.1.4 testing

- Enable GitHub-hosted app updates with NX-owned Ed25519 signatures for both the feed and installer.
- Check automatically and prompt before installing by default.
- Require valid signatures before extracting downloads; reject invalid or unsigned feeds.
- Builds through 0.1.3 require this update to be installed manually once.

## 0.1.3 testing

- Select a joining player's imported game by the host's SHA-256, with an explicit mismatch explanation.
- Use Automatic/direct-first transport for invite joins, with relay fallback.
- Add quick system visibility toggles in Cores and a larger available-libraries area.
- Give NX its own configurable data folder and preferences identity, with non-destructive legacy-data migration.
- Open the NX data folder from Library settings; start multiplayer-save browsing in the saved-sessions folder.

## 0.1.2 testing

- Make Network Play resizable and let game/relay tables expand with it.
- Keep Join Selected Room inside its tab and group it with Refresh.
- Preserve readable column headers at the minimum window size.

## Earlier NX testing work

- Integrate the portable Snes9x runtime, GameNetworkingSockets transport, rollback, state-hash diagnostics, spectator viewing, and multiplayer saves.
- Add library-based game selection, host passwords, private invites, public game discovery and a public relay directory client.
- Improve display pacing, audio continuity and controller/input scheduling through two-Mac LAN/hosted-relay testing.
- Introduce NX branding and icon, readable eight-character invites, connected-state controls and first-launch core-list refresh.

These changes build on the upstream projects credited in THIRD_PARTY.md. They do not imply every emulator core supports netplay, or that every network condition has been tested.
