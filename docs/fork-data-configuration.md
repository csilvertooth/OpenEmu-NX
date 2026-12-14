# Data folders and fork configuration

The host app declares `OEApplicationSupportFolder` in
`OpenEmu/OpenEmu-Info.plist`. It is `OpenEmu-NX` in this fork. A downstream fork
changes that single folder value and the main app's Debug/Release
`PRODUCT_BUNDLE_IDENTIFIER` values in the Xcode project. The current bundle IDs
are `net.azimuthsystems.OpenEmuNX.debug` and `net.azimuthsystems.OpenEmuNX`.

OpenEmuBase's `OEHostApplicationBundle`, `OEApplicationSupportFolderName`,
`OEApplicationSupportDirectoryURL`, and `OEApplicationPreferencesDomain`
accessors are shared by the app, plugin loader, core support directories,
controller bindings, and nested helpers. Helpers locate the containing host
app's configuration rather than using a helper-specific folder or preference
domain. Standalone SDK clients without this configuration retain upstream's
OpenEmu fallback. Shader caches live under `Caches/Shaders` inside the data folder.
App network requests use ephemeral sessions. macOS and frameworks can still
create caches, preferences, temporary files and logs outside the folder.

## Starting over

Quit all builds, move `~/Library/Application Support/OpenEmu-NX` aside, and
reopen the app. Keep the original folder to preserve games and saves. External
libraries are left alone. The app never automatically copies another app’s
library or preferences. The legacy path is used only to resolve existing
records for files already in the NX library.

A folder ID connects the live macOS preferences to this folder. On a change
of folder the app restores its private `Preferences.plist` or
`Preferences-Debug.plist` snapshot, or starts fresh without a snapshot.
Credentials are excluded from the snapshot. A clean start skips old credential
and device list imports. Keychain items and macOS privacy grants remain intact.
To restore a backup, quit all builds and swap the original folder back in.

Run `Scripts/check-nx-data-migration.sh` for isolated reset and recovery checks.

## Reviewing files from older installations

On launch, OpenEmu-NX offers to review recognized data in the previous
Application Support folder before it opens the database. Choose **Keep
Separate** to leave it alone. To review it again, use **Settings → Library →
Review Older Data**, then quit and reopen. Quit other builds first.

**Copy and Verify** keeps a full copy under **OpenEmu-NX/Recovered Data**
and restores missing saves, screenshots, controller bindings and BIOS files.
Allow room for the recovery copy and the restored files. Old core plugins
stay inactive. Install current cores in Settings. Existing files win conflicts.
An empty default Game Library receives the entire older library, including
ROMs. When a library already exists, hold Option at launch and choose the
recovered Game Library to open it separately. External libraries stay in place.

Keep the original until you have checked your games and saves. The optional
**Move Original to Trash** action checks the copy again and affects the
entire previous folder, including any files used by a separate installation.
It does not empty Trash, delete external files or remove Keychain entries.
