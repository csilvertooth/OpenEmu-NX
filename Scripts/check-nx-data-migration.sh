#!/bin/bash
# Copyright (c) 2026, OpenEmu Team. See LICENSE.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$repo/build"
scratch="$(mktemp -d "$repo/build/data-migration.XXXXXX")"
export TMPDIR="$scratch/"
trap 'rm -rf "$scratch"' EXIT
printf 'import Foundation\nimport Darwin\n' > "$scratch/check.swift"
sed -n '/^\/\/ BEGIN NX_DATA_MIGRATION_FILES$/,/^\/\/ END NX_DATA_MIGRATION_FILES$/p' "$repo/OpenEmu/URL+OEAdditions.swift" >> "$scratch/check.swift"
cat >> "$scratch/check.swift" <<'SWIFT'
let fm = FileManager.default
let fixture = fm.temporaryDirectory.appendingPathComponent("nx-migration-check-" + UUID().uuidString)
defer { try? fm.removeItem(at: fixture) }
let domain = "test.NX." + UUID().uuidString
let defaults = UserDefaults(suiteName: domain)!
defer {
    defaults.removePersistentDomain(forName: domain)
    defaults.removePersistentDomain(forName: domain + ".debug")
}
let root = fixture.appendingPathComponent("OpenEmu-NX")
let backup = fixture.appendingPathComponent("Backup")
let old = fixture.appendingPathComponent("OpenEmu")
try fm.createDirectory(at: old, withIntermediateDirectories: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
let marker = root.appendingPathComponent(NXDataMigrationFiles.markerName)
try Data("1\n".utf8).write(to: marker)
let configured: [String: Any] = ["setupAssistantFinished": true, "databasePath": "/external", "NXPreferencesMigratedV1": true]
defaults.setPersistentDomain(configured, forName: domain)
defaults.setPersistentDomain(configured, forName: domain + ".debug")
func start(_ name: String) throws -> [String: Any] {
    try NXDataMigrationFiles.reconcile(root, domain: name, defaults: defaults)
    return defaults.persistentDomain(forName: name)!
}
let first = try start(domain)
precondition(first["databasePath"] as? String == "/external")
try PropertyListSerialization.data(fromPropertyList: first, format: .xml, options: 0)
    .write(to: NXDataMigrationFiles.settingsFile(root, domain: domain))
try fm.moveItem(at: root, to: backup)
try fm.createDirectory(at: root.appendingPathComponent("Cores"), withIntermediateDirectories: true)
for name in [domain, domain + ".debug"] {
    let fresh = try start(name)
    precondition(fresh["setupAssistantFinished"] == nil && fresh["databasePath"] == nil)
    precondition(fresh["NXCleanStart"] as? Bool == true)
    precondition(fresh["NXFolderID"] as? String != first["NXFolderID"] as? String)
}
defaults.set(true, forKey: "setupAssistantFinished")
let relaunched = try start(domain)
precondition(relaunched["setupAssistantFinished"] as? Bool == true)
try fm.removeItem(at: root)
try fm.moveItem(at: backup, to: root)
let restored = try start(domain)
precondition(restored["databasePath"] as? String == "/external")
precondition(NXDataMigrationFiles.relocatedURL(old.appendingPathComponent("Save"), from: old, to: root)?.path == root.appendingPathComponent("Save").path)
print("PASS: upgrade, one-folder reset for both builds, relaunch, backup restoration, save relocation")

// Use tiny stand-ins for opaque files. No actual games or user folders are touched.
let fresh = fixture.appendingPathComponent("New")
func put(_ dir: URL, _ name: String, _ text: String) throws {
    let file = dir.appendingPathComponent(name)
    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
}
func expect(_ dir: URL, _ name: String, _ text: String) throws {
    let bytes = try Data(contentsOf: dir.appendingPathComponent(name))
    precondition(bytes == Data(text.utf8), name)
}
try fm.createDirectory(at: fresh.appendingPathComponent("Game Library"), withIntermediateDirectories: true)
let data = ["Game Library/Library.storedata", "Game Library/Library.storedata-wal", "Game Library/roms/NES/fixture.nes",
            "SNES9x/Battery Saves/sample.srm", "Save States/game.oesavestate/State", "Multiplayer Sessions/Autosaves/fixture",
            "PPSSPP/PSP/SAVEDATA/save", "Dolphin/GC/card", "BIOS/sample", "Bindings/pad", "Screenshots/shot"]
for path in data { try put(old, path, "old") }
try put(old, "Cores/obsolete.oecoreplugin/binary", "inactive")
try put(old, ".hidden", "unchanged")
precondition(NXPreviousData.hasData(old))
let id = UUID()
let recovered = try NXPreviousData.recover(from: old, into: fresh, id: id)
try NXPreviousData.verify(old, recovered)
for path in data { try expect(fresh, path, "old") }
precondition(!fm.fileExists(atPath: fresh.appendingPathComponent("Cores").path))
try expect(recovered, ".hidden", "unchanged")
try put(fresh, "SNES9x/Battery Saves/sample.srm", "new")
try put(fresh, "Game Library/Library.storedata", "new")
_ = try NXPreviousData.recover(from: old, into: fresh, id: id)
try expect(fresh, "Game Library/Library.storedata", "new")
try expect(fresh, "SNES9x/Battery Saves/sample.srm", "new")
try expect(recovered, "SNES9x/Battery Saves/sample.srm", "old")
try put(root, "Game Library/Library.storedata", "active")
try put(root, "Save States/game.oesavestate/Info.plist", "existing")
let separate = try NXPreviousData.recover(from: old, into: root, id: UUID())
try expect(root, "Game Library/Library.storedata", "active")
for path in ["Game Library/Library.storedata-wal", "Game Library/roms/NES/fixture.nes", "Save States/game.oesavestate/State"] {
    precondition(!fm.fileExists(atPath: root.appendingPathComponent(path).path))
    try expect(separate, path, "old")
}
let second = separate.appendingPathComponent("Game Library")
precondition(NXPreviousData.dataRoot(for: second, in: root).path == separate.path)
try put(old, "BIOS/sample", "changed")
do { try NXPreviousData.verify(old, recovered); fatalError("Changed source accepted") } catch {}
do { _ = try NXPreviousData.recover(from: old, into: fresh, id: id); fatalError("Partial recovery accepted") } catch {}
try expect(old, "BIOS/sample", "changed")
let linked = fixture.appendingPathComponent("Link")
try fm.createSymbolicLink(at: linked, withDestinationURL: old)
precondition(!NXPreviousData.hasData(linked))
do { _ = try NXPreviousData.recover(from: linked, into: fresh, id: UUID()); fatalError("Followed root link") } catch {}
print("PASS: whole library, saves, conflicts, inactive plugins, repeat recovery, changed source and linked roots")

SWIFT
swift "$scratch/check.swift"

# Check the actual shared SDK resolver from a nested helper bundle. This does not
# create any Application Support data or alter a preference domain.
outer="$scratch/Fixture.app"
inner="$outer/Contents/Helpers/FixtureHelper.app"
mkdir -p "$inner/Contents/MacOS"
cat > "$outer/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.fixture.Host</string><key>CFBundlePackageType</key><string>APPL</string><key>OEApplicationSupportFolder</key><string>FixtureFork</string></dict></plist>
PLIST
cat > "$inner/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>test.fixture.Helper</string><key>CFBundleExecutable</key><string>check</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
cat > "$scratch/main.m" <<'OBJC'
#import <Foundation/Foundation.h>
#import "NSUserDefaults+OpenEmuSDK.h"
int main(void) {
    @autoreleasepool {
        NSCAssert([OEApplicationSupportFolderName() isEqualToString:@"FixtureFork"], @"Helper must use the host's configured folder");
        NSCAssert([OEApplicationPreferencesDomain() isEqualToString:@"test.fixture.Host"], @"Helper must use the host's preference domain");
        NSCAssert([OEApplicationSupportDirectoryURL().lastPathComponent isEqualToString:@"FixtureFork"], @"Configured support path missing");
        puts("PASS: nested helper resolves host folder and preference identity");
    }
    return 0;
}
OBJC
clang -fobjc-arc -framework Foundation -I "$repo/OpenEmu-SDK/OpenEmuBase" "$repo/OpenEmu-SDK/OpenEmuBase/NSUserDefaults+OpenEmuSDK.m" "$scratch/main.m" -o "$inner/Contents/MacOS/check"
"$inner/Contents/MacOS/check"

# Match the actual auxiliary helper layout, including its embedded Info.plist.
mkdir -p "$outer/Contents/MacOS"
clang -fobjc-arc -framework Foundation -I "$repo/OpenEmu-SDK/OpenEmuBase" "$repo/OpenEmu-SDK/OpenEmuBase/NSUserDefaults+OpenEmuSDK.m" "$scratch/main.m" -Wl,-sectcreate,__TEXT,__info_plist,"$inner/Contents/Info.plist" -o "$outer/Contents/MacOS/check"
"$outer/Contents/MacOS/check"
