# Host a game without the lobby or relay

Direct Connect connects two players by address. The game does not need the OpenEmu-NX directory, invite-code service, or relay. Both players need compatible cores and the same extracted ROM SHA-256. Direct spectators require updated Mac builds for the host and the viewer. Public listings still require a lobby. Direct Connect can discover the host’s game and transfer a missing SNES ROM directly before play when downloads are enabled.

## On the host

1. Choose the game from your library. Open **Host Game** and choose **Direct Connect**. On Mac, set your player name in **Profile** if prompted. Use **Hosting Settings…** to change the UDP port or allow game downloads.
2. The public address is detected automatically. The local address works for friends on the same home network. Public-address lookup is optional; you can obtain and share your address yourself.
3. Choose a UDP port. The default is **27888**; permitted ports are 1024–65535. The game reports the actual bound listening port after startup. If binding fails, choose another port or close the previous host.
4. On Mac choose **Open Direct Lobby →**. Share the address, UDP port and generated six-digit game code privately. The code grants admission to this session. Generate a new host session/code if it was shared with the wrong person. It is not an eight-character lobby invite.
5. On Mac, wait for the lobby to verify the second player and the game state. Choose **Start Game** when both players are ready.

## On the joining device

On the joining Mac, open **Network Play → Join Game → Direct Connect** and enter the host address, UDP port and six-digit player code. Choose **Join Lobby** to use your own matching game. If you need the game and the host enabled **Allow game downloads**, choose **Download & Join…**. Confirm you own the game and have permission to receive it. The app uses a matching local copy when available and verifies a received copy before importing it. Spectators need their own copy.

## If Internet joining fails

In your router, reserve the host device's local IP and forward the chosen **UDP** port to that IP and the same port. For example, forward UDP 27888 to the host device's UDP 27888. Allow this game through the host firewall; do not turn the firewall off. No TCP forwarding, router administration access, or relay-port range is needed for this direct listener.

Test from a different Internet connection. Testing your public IP from inside the home can fail when a router lacks NAT loopback. A successful public-IP lookup only tells you an address; it does not test inbound reachability. Two routers in sequence may require forwarding on both. Carrier-grade NAT can prevent inbound IPv4 hosting; ask your ISP about a public address or use lobby-assisted direct/relay play instead. IPv6 availability and firewall policy vary; IPv4 port forwarding does not configure IPv6.

Keep the host running while friends join. If the host leaves, its socket closes and the other player disconnects; no cloud room is left behind. Host multiplayer saves use the existing multiplayer-session save location. Do not paste game access keys into public issue reports.

The [OpenEmu-NX project](https://github.com/csilvertooth/OpenEmu-NX) remains the source and release destination. This guide is staged privately until its feature release is approved.

### Watching a Direct Connect game on Mac

Before opening the direct lobby, choose **Hosting Settings → Allow spectators** and set the limit. Use **Copy Watch Code** in the lobby to share the address, port and a separate six-digit code with viewers. Keep the player code private. Each viewer uses **Join Game → Direct Connect** and enters the watch code in the same field as a game code. The code determines the role. Viewers need a matching local game and compatible core. They can join during play, receive audio and video, and leave without occupying a player slot. The watch code does not grant downloads or input control.

### Direct Connect game code

New hosts generate a six-digit numeric game code, displayed as `123-456`. Leading zeros are significant. Enter it with or without the hyphen; it is separate from lobby invites. Share it privately along with the host address and UDP port. No lobby or relay is needed.

Incorrect codes are limited to 10 attempts per source address and 20 across the host in a 60-second window. These checks only affect admission; an established game is never polled or interrupted by them. A six-digit code is convenient access control, not a high-entropy credential. Older 32-character direct keys remain readable by the runtime for existing private clients; new host screens generate six digits.

While hosting, the Network Play status panel and connecting screen keep the local/public address, UDP port and game code visible. Incoming connections are shown separately from verified players; names are exchanged only as display labels and never establish identity. Player status comes from the direct connection, without a lobby or relay. The sharing code is not written to diagnostics.



See [player transfers](rom-transfer.md) for verification and troubleshooting.
