# Player ROM transfers

A player without the matching ROM requests it before the game starts. The host receives a **Send ROM / Decline** prompt. Approval starts a separate headless transfer connection; it does not open a game window or start gameplay.

When no library file matches the host's SHA-256, a player may request a download instead of selecting a local game. They must confirm they own the game and are authorized to receive a copy. Spectators never receive this option and the helper rejects spectator credentials.

During transfer the room is marked transferring, not playing. Start Game remains disabled until the receiver verifies and imports the ROM. When the host chooses **Start Game**, lobby players connect automatically. The receiving player uses direct ICE/STUN only. TURN candidates and relay credentials are disabled for both file-transfer helpers. Both sender and receiver also reject a relayed route before any ROM or multiplayer-save chunk is sent. If a direct path cannot be established, the user must import their own copy or repair direct connectivity; the transfer never silently falls back to a relay. ROM bytes never pass through the lobby API or directory. Only an admitted player's session key can request the host's current ROM, before gameplay begins. Each membership may download once; leaving and rejoining is required after an interrupted transfer.

Transfers use one bounded 16 KiB chunk request at a time, an overall three-minute deadline, a size limit of 8,000,512 bytes, and full SHA-256 verification before writing. The recipient cannot request a different host file or choose a path on the host. The destination name is selected locally. Existing files are never overwritten.

The recipient stages the verified ROM temporarily, then uses the regular library importer. With Copy files to Game Library enabled, the normal system ROM folder and collision rules apply. With that option disabled, the user chooses the permanent file location before the transfer. Temporary staging is removed afterward. There is no separate Received ROMs library folder.

The transfer helper disconnects without leaving the room. The player waits for the host to start, then connects using the newly imported, verified ROM. The receiver shows approval, connection, byte/percentage and verification progress. Declines and cancellation are reported explicitly. ROM compatibility checks still apply; transfers do not expand the current netplay runtime's supported games.



## Direct Connect

On the joining Mac, open **Network Play → Join Game → Direct Connect** and enter the host address, UDP port and six-digit player code. Choose **Join Lobby** to use your own matching game. If you need the game and the host enabled **Allow game downloads**, choose **Download & Join…**. Confirm you own the game and have permission to receive it. The app uses a matching local copy when available and verifies a received copy before importing it. Spectators need their own copy. See [hosting instructions](HOSTING.md).
