![OpenEmu-NX — Classic games. Together.](docs/assets/openemu-nx-banner.svg?v=swirl-1)

<p align="center">
  <a href="https://github.com/csilvertooth/OpenEmu-NX/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/csilvertooth/OpenEmu-NX?include_prereleases&amp;style=flat-square&amp;color=9567ed" /></a>
  <img alt="Apple Silicon · macOS 14+ for netplay" src="https://img.shields.io/badge/netplay-Apple%20Silicon%20%C2%B7%20macOS%2014%2B-36aadd?style=flat-square" />
  <a href="docs/THIRD_PARTY.md"><img alt="Built on open-source projects" src="https://img.shields.io/badge/built%20on-open%20source-64748b?style=flat-square" /></a>
</p>

**OpenEmu-NX brings online multiplayer to your Mac game library.** Host a game, share an invite, and pick up the same multiplayer save together next time. Built on [OpenEmu-Silicon](https://github.com/OpenEmu-Silicon/OpenEmu-Silicon) and [OpenEmu](https://github.com/OpenEmu/OpenEmu), NX keeps the native Mac library and adds rollback netplay, a dedicated Metal renderer for online play, and tools for managing ROM hacks.

**[Download OpenEmu-NX 0.9.1 for Apple Silicon Macs](https://github.com/csilvertooth/OpenEmu-NX/releases/download/v0.9.1/OpenEmu-NX-0.9.1.dmg)** (macOS 14 or later).

**tvOS coming soon.** Already have the TV app? See the [Apple TV quick start](#apple-tv-quick-start).

## What changes when you play online?

In a close race, you want your kart to turn when you press the button, even if the other player’s input arrives late. NX uses rollback to handle late inputs and Metal to keep the display from holding up the game.

- **Responsive controls with rollback.** Your Mac can act on your input while predicting the other player’s input. If their input differs, NX restores a recent game state and replays the affected frames without displaying each intermediate step. Both Macs periodically compare game state hashes to detect when they fall out of sync.
- **Less work per frame with Metal.** For players and spectators, a Metal shader draws frames directly from the game’s 16-bit pixel data. NX reuses three textures and avoids creating a new Mac image object for every frame. Nearest-neighbor scaling keeps pixel art sharp.
- **Frame pacing under load.** When several frames are due, NX displays the newest one. If the GPU is still using all three textures, NX skips that screen update so emulation and audio can keep going.

Local games still use OpenEmu’s core plug-ins. SNES Network Play runs in a separate Snes9x helper. For implementation details, see [Metal rendering](docs/APPLE-GRAPHICS.md), [rollback](Runtime/Netplay/rollback.h) and [Network Play architecture](docs/ARCHITECTURE.md).

## Network Play

Online play is experimental. Start with a **SNES game or ROM hack** and use the same OpenEmu-NX version on both Macs. Check [game compatibility](docs/netplay-compatibility.md) before you play.

- **Host or join a lobby.** List a public game or share a private invite code. Add a password or allow spectators. Players with a verified game connect automatically when the host starts.
- **Connect by address.** Open **Network Play → Join Game → Direct Connect**. Enter the host address, UDP port and player code. Choose **Join Lobby** with a matching game or **Download & Join…** if the host allows transfers. See the [Direct Connect guide](docs/HOSTING.md).
- **Match the exact game revision.** NX checks the game’s SHA-256 hash against your library. Optional [game transfers](docs/rom-transfer.md) require host permission and confirmation that you own the game. Spectators need their own copy.
- **Resume together.** The host can reopen a multiplayer save and invite the other player back. Each player keeps their own controller mappings.

Lobby games try a direct connection first and can fall back to an authenticated TURN relay through Valve GameNetworkingSockets. Direct Connect and game file transfers require a direct path. Run [Network Check](docs/network-check.md) if you have trouble connecting.

## Make your library your own

Apply **IPS, BPS and UPS** patches to a separate copy of a base game. SNES is the primary patching target; NES, Game Boy / Color, GBA, Genesis, Master System and Game Gear support is experimental. Original ROMs and saves stay separate.

Already have a patched ROM? Import it normally, then right-click **Use Base Game Artwork…** to choose a cover and mod name. See [ROM hacks](docs/rom-hacks.md) and [player transfers](docs/rom-transfer.md).

ROMs and BIOS files are not included.

## Get started

See the [release notes](docs/CHANGELOG.md), [testing and network play](docs/TESTING.md), [build instructions](docs/BUILDING.md), and [architecture](docs/ARCHITECTURE.md). Find downloads under [OpenEmu-NX Releases](https://github.com/csilvertooth/OpenEmu-NX/releases).

Starting with 0.1.4, the app checks this repository's signed update feed. Downloads and feed metadata are verified with the NX public key; installation asks for confirmation by default. Builds through 0.1.3 need a one-time manual installation. Core updates use their existing upstream channels. See [update publishing](docs/UPDATES.md).

## Apple TV quick start

Connect your Mac and Apple TV to the same local network. Open OpenEmu-NX on both devices. If your Mac asks for local network access, allow it.

### Pair your Apple TV

1. **On Apple TV**, go to **Settings → Pair Mac** in OpenEmu-NX. Leave the six-letter code on screen.
2. **On your Mac**, choose **OpenEmu-NX → Manage Apple TVs…** from the menu bar, then click **Add Apple TV…**.
3. Choose your Apple TV from the nearby devices, enter the code, and click **Pair and Connect**.

> [!IMPORTANT]
> **Keep OpenEmu-NX open on your Apple TV after pairing.** Your Mac remembers the pairing, but the TV app needs to be on screen whenever you connect or send games. Wait for the transfer to finish before switching apps or putting the TV to sleep.

### Send your first games

1. On your Mac, select your Apple TV in **Manage Apple TVs…** and click **Library**.
2. Click **Add Games to Apple TV…** and choose a console.
3. Check the boxes next to the games you want to copy from your Mac library.
4. Click the **Send** button. Its label reflects your selection, such as **Send 3 Games**.
5. When the transfer finishes, choose a game from the library on your Apple TV to start playing.

### Next time

Open OpenEmu-NX on your Apple TV. On your Mac, go to **OpenEmu-NX → Manage Apple TVs…**, select the TV, and click **Connect** if needed. You can skip pairing.

If the TV shows **Paired · Offline**, make sure it’s awake, OpenEmu-NX is on screen, and both devices are on the same network. If it still won’t connect, click **Check Connection…** on your Mac.

## Data and preferences

OpenEmu-NX has its own data folder and app identity. Existing OpenEmu data can be copied without deleting the original, and custom library locations are preserved. Settings → Library provides a shortcut to the data folder. Core/library visibility controls determine which systems appear in the sidebar. See [data folders and fork configuration](docs/fork-data-configuration.md) for migration behavior and the settings a downstream fork should change.

## Future releases

See the [roadmap](docs/ROADMAP.md) for future platforms.

## Project scope

This repository contains the app, runtime, core wrappers and vendored dependencies. The hosted lobby, relay directory backend, infrastructure and deployment tooling are intentionally not included yet. Client protocol handling remains in the runtime so it can connect to the configured services.

The initial public snapshot has a new Git history. Original attribution, license files and copyright headers remain; upstream history is available through the projects linked in [credits and dependencies](docs/THIRD_PARTY.md).

## Contribute

Use an issue to report the app version, macOS version, Mac model, game revision, and steps to reproduce. Remove passwords, invite codes for active private games, tokens, local paths and personal information from diagnostics before posting. Do not upload ROMs or BIOS files.

Preserve licenses and copyright headers, make focused changes, and test the behavior you change. Signing identities, credentials, release artifacts, local libraries and private infrastructure do not belong in commits. See [security](.github/SECURITY.md).

## Credits and licenses

If you fork, redistribute, or build on this project, please credit **Chris Silvertooth / OpenEmu-NX**, **OpenEmu-Silicon**, and **OpenEmu**, and link to their project repositories. Preserve the applicable license notices and contributor credits for the emulator cores and other dependencies as well. This attribution request does not replace or add restrictions to the existing component licenses.

- [Chris Silvertooth / OpenEmu-NX](https://github.com/csilvertooth/OpenEmu-NX)
- [OpenEmu-Silicon](https://github.com/OpenEmu-Silicon/OpenEmu-Silicon)
- [OpenEmu](https://github.com/OpenEmu/OpenEmu)

OpenEmu-NX depends on extensive work by the OpenEmu, OpenEmu-Silicon, emulator-core and networking communities. [THIRD_PARTY.md](docs/THIRD_PARTY.md) identifies the major projects; [upstream credits](docs/UPSTREAM_CREDITS.md) preserve the inherited acknowledgments. The root [LICENSE](LICENSE) covers the frontend where applicable. Components retain their own licenses; there is no single license for the whole tree. Some cores have non-commercial restrictions.
