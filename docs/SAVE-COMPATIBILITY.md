# Save compatibility contract

App versions, UI changes, signing identities and notarization are not save-format versions. Releases must retain supported readers or ship a tested converter when a core format changes. A converter writes a new copy; it must never destroy the original to make an upgrade succeed.

## Multiplayer journals

Live participants still require matching ROM/runtime/state identities. Persistent input journals may be read on a newer compatible runtime when the ROM, replay-family profile and initial-state hash match. OpenEmu core profiles containing binary signatures can change inside the same versioned NES/Genesis/GBA replay family; cross-system profiles remain rejected.

A migrated journal cannot be re-encoded until the entire input history has been replayed and the resulting state hash exactly matches its saved final-state hash. Only then adopt the current runtime identity. Corruption, different ROMs, changed initial state or divergent replay fail without replacing the source file. The host uses a separate autosave destination when continuing a previous session.

## Release gates

- Keep previous-format local checkpoints and multiplayer journals as regression fixtures, using original generated/homebrew test content in the repository and private user-owned content only outside it.
- Load prior-release checkpoints, including independent save points, after UI-only updates. Verify preserved originals and native state restoration.
- Resume a prior-runtime multiplayer journal and compare continuation with uninterrupted play; reject a deliberately divergent final state.
- If upgrading a core breaks a fixture, retain a compatible reader or implement and validate a converter before removing support. Never bump metadata to pretend conversion happened.
