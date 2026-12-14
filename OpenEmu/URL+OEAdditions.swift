// Copyright (c) 2021, OpenEmu Team
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are met:
//     * Redistributions of source code must retain the above copyright
//       notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above copyright
//       notice, this list of conditions and the following disclaimer in the
//       documentation and/or other materials provided with the distribution.
//     * Neither the name of the OpenEmu Team nor the
//       names of its contributors may be used to endorse or promote products
//       derived from this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY OpenEmu Team ''AS IS'' AND ANY
// EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
// WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
// DISCLAIMED. IN NO EVENT SHALL OpenEmu Team BE LIABLE FOR ANY
// DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES
// (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES;
// LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND
// ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS
// SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

import Cocoa
import Darwin
import OpenEmuBase

extension URL {
    static let userGuideBIOSFiles = URL(string: "https://github.com/OpenEmu/OpenEmu/wiki/User-guide:-BIOS-files")!
    static let userGuideCDBasedGames = URL(string: "https://github.com/OpenEmu/OpenEmu/wiki/User-guide:-CD-based-games")!
    static let userGuideWiimotePairing = URL(string: "https://github.com/OpenEmu/OpenEmu/wiki/User-guide:-Wiimote-and-Wii-U-Pro-pairing")!
    static let pugsyMAMECheats = URL(string: "https://www.mamecheat.co.uk/mame_downloads.htm")!
}

extension URL {
    
    /// The configured host app's data folder, shared with its nested helpers.
    static var oeApplicationSupportDirectory: URL { OEApplicationSupportDirectoryURL() }

}

extension URL {
    
    var isDirectory: Bool {
        
        guard let resourceValues = try? resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) else {
            return false
        }
        
        return resourceValues.isDirectory! && !resourceValues.isPackage!
    }
    
    var fileSize: Int {
        
        guard let resourceValues = try? resourceValues(forKeys: [.fileSizeKey]) else {
            return 0
        }
        
        return resourceValues.fileSize!
    }
    
    func url(relativeTo url: URL) -> URL? {
        
        let selfAbsoluteString = standardized.absoluteString
        let urlAbsoluteString = url.standardized.absoluteString
        
        let range = (selfAbsoluteString as NSString).range(of: urlAbsoluteString)
        
        if range.location != NSNotFound && range.location == 0 {
            return URL(string: (selfAbsoluteString as NSString).substring(from: range.length))
        } else {
            return standardized
        }
    }
    
    var hasImageSuffix: Bool {
        let urlSuffix = pathExtension.lowercased()
        return NSImage.imageTypes.contains(urlSuffix)
    }
    
    func isSubpath(of url: URL) -> Bool {
        
        let parentPathComponents = url.standardized.pathComponents
        let ownPathComponents = standardized.pathComponents
        
        let ownPathCount = ownPathComponents.count
        
        for i in 0..<parentPathComponents.count {
            if i >= ownPathCount || parentPathComponents[i] != ownPathComponents[i] {
                return false
            }
        }
        
        return true
    }
    
    func uniqueURL(_ block: (Int) -> URL) -> URL {
        
        var result = self
        var triesCount = 1
        
        while (try? result.checkResourceIsReachable()) == true {
            triesCount += 1
            result = block(triesCount)
        }
        
        return result
    }
    
    static func validFilename(from fileName: String) -> String {
        let illegalFileNameCharacters = CharacterSet(charactersIn: "/\\?%*|\":<>")
        return fileName.deleting(illegalFileNameCharacters)
    }
}

extension URLSession {
    // Share cookies and responses only for this run.
    static let nxSession = URLSession(configuration: .ephemeral)
}

// BEGIN NX_DATA_MIGRATION_FILES
/// Folder and preference operations, parameterized for testing in a
/// temporary fixture with an isolated preference domain.
enum NXDataMigrationFiles {
    static let markerName = ".nx-data-migration-v1"

    static let migrationKey = "NXPreferencesMigratedV1"
    static let resetKey = "NXCleanStart"
    static let identityKey = "NXFolderID"

    static func settingsFile(_ root: URL, domain: String) -> URL {
        root.appendingPathComponent(domain.hasSuffix(".debug") ? "Preferences-Debug.plist" : "Preferences.plist")
    }

    // A helper can recreate subdirectories before launch. Identify the folder by
    // its marker, and keep separate settings for Debug and Release inside it.
    static func reconcile(_ root: URL, domain: String, defaults: UserDefaults) throws {
        let marker = root.appendingPathComponent(markerName)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let existing = files.contains(markerName)
        let oldID = existing ? try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let id = UUID(uuidString: oldID)?.uuidString ?? UUID().uuidString
        let current = defaults.persistentDomain(forName: domain) ?? [:]
        let snapshot = settingsFile(root, domain: domain)
        var settings = current
        if files.contains(snapshot.lastPathComponent) {
            let data = try Data(contentsOf: snapshot)
            guard let saved = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            // Preserve live preferences on the first upgrade from the v1 marker.
            // Restore the folder's snapshot when switching folders or restoring a backup.
            if current[identityKey] as? String != id && (current[identityKey] != nil || current[migrationKey] == nil) {
                settings = saved
            }
        } else if oldID != "1" && current[identityKey] as? String != id {
            settings = [resetKey: true, "NXPairedTVs": [[String: String]]()]
        }
        if id != oldID {
            try Data(id.utf8).write(to: marker, options: .atomic)
        }
        settings[identityKey] = id
        settings[migrationKey] = true
        if !NSDictionary(dictionary: current).isEqual(to: settings) {
            defaults.setPersistentDomain(settings, forName: domain)
        }
    }

    static func relocatedURL(_ url: URL, from legacyRoot: URL, to destinationRoot: URL) -> URL? {
        let source = legacyRoot.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path == source || path.hasPrefix(source + "/") else { return nil }
        let suffix = String(path.dropFirst(source.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return suffix.isEmpty ? destinationRoot : destinationRoot.appendingPathComponent(suffix)
    }

}
// A complete, verified recovery copy stays independent of the live library.
// SQLite stores and save packages are indivisible. Never mix their contents.
enum NXPreviousData {
    private static let fm = FileManager.default
    static let recoveryFolder = "Recovered Data"
    private static let liveFolders: Set<String> = [
        "Save States", "Screenshots", "BIOS", "Bindings", "Multiplayer Sessions", "Battery Saves",
        "Dolphin", "PPSSPP"
    ]

    static func folder(_ url: URL) -> Bool {
        (try? fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeDirectory
    }

    static func hasData(_ root: URL) -> Bool {
        guard folder(root), let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return false }
        return children.contains { child in
            guard folder(child) else { return false }
            if child.lastPathComponent == "Game Library" || liveFolders.contains(child.lastPathComponent) {
                return (try? fm.contentsOfDirectory(atPath: child.path).contains { !$0.hasPrefix(".") }) == true
            }
            return folder(child.appendingPathComponent("Battery Saves"))
        }
    }

    static func verify(_ source: URL, _ copy: URL) throws {
        let type = try fm.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType
        let other = try fm.attributesOfItem(atPath: copy.path)[.type] as? FileAttributeType
        let mismatch = NSError(domain: "NXPreviousData", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "Could not verify “\(source.lastPathComponent)”. The original folder has been kept."])
        guard type == other else { throw mismatch }
        switch type {
        case .typeDirectory:
            let names = try fm.contentsOfDirectory(atPath: source.path)
            guard try Set(names) == Set(fm.contentsOfDirectory(atPath: copy.path)) else { throw mismatch }
            for name in names { try verify(source.appendingPathComponent(name), copy.appendingPathComponent(name)) }
        case .typeRegular:
            guard fm.contentsEqual(atPath: source.path, andPath: copy.path) else { throw mismatch }
        case .typeSymbolicLink:
            guard try fm.destinationOfSymbolicLink(atPath: source.path) == fm.destinationOfSymbolicLink(atPath: copy.path) else { throw mismatch }
        default: throw mismatch
        }
    }

    // Publish a new file or directory only after it is complete, even on a full disk.
    private static func publish(_ source: URL, to target: URL) throws {
        let staging = target.deletingLastPathComponent().appendingPathComponent(".nx-copy-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: source, to: staging)
        try verify(source, staging)
        try fm.moveItem(at: staging, to: target)
    }

    private static func restoreMissing(_ source: URL, to target: URL) throws {
        let type = try fm.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType
        guard type == .typeDirectory || type == .typeRegular else { return }
        if !fm.fileExists(atPath: target.path) {
            try publish(source, to: target)
            return
        }
        guard type == .typeDirectory, folder(target), source.pathExtension.lowercased() != "oesavestate",
              (try source.resourceValues(forKeys: [.isPackageKey])).isPackage != true else { return }
        for name in try fm.contentsOfDirectory(atPath: source.path) where !name.hasPrefix(".") {
            try restoreMissing(source.appendingPathComponent(name), to: target.appendingPathComponent(name))
        }
    }

    static func recover(from source: URL, into root: URL, id: UUID) throws -> URL {
        let parent = root.appendingPathComponent(recoveryFolder, isDirectory: true)
        guard folder(source), folder(root),
              source.resolvingSymlinksInPath().deletingLastPathComponent().path == root.resolvingSymlinksInPath().deletingLastPathComponent().path,
              source.standardizedFileURL.path != root.standardizedFileURL.path else { throw CocoaError(.fileReadInvalidFileName) }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder(parent) else { throw CocoaError(.fileWriteNoPermission) }
        let backup = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        if fm.fileExists(atPath: backup.path) {
            guard folder(backup) else { throw CocoaError(.fileWriteNoPermission) }
            try verify(source, backup)
        } else {
            try publish(source, to: backup)
        }

        let library = backup.appendingPathComponent("Game Library")
        let active = root.appendingPathComponent("Game Library")
        if folder(library), fm.fileExists(atPath: library.appendingPathComponent("Library.storedata").path) {
            // prepare() creates an empty folder. rmdir refuses to remove a populated library.
            if folder(active), try fm.contentsOfDirectory(atPath: active.path).isEmpty {
                guard rmdir(active.path) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            }
            if !fm.fileExists(atPath: active.path) {
                do { try publish(library, to: active) }
                catch {
                    try? fm.createDirectory(at: active, withIntermediateDirectories: false)
                    throw error
                }
            }
        }
        for child in try fm.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil) where folder(child) {
            let name = child.lastPathComponent
            let target = root.appendingPathComponent(name)
            if liveFolders.contains(name) {
                try restoreMissing(child, to: target)
            } else if !name.hasPrefix("."), !["Game Library", "Cores", "Systems", "Shaders", recoveryFolder].contains(name),
                      folder(child.appendingPathComponent("Battery Saves")) {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                guard folder(target) else { throw CocoaError(.fileWriteNoPermission) }
                try restoreMissing(child.appendingPathComponent("Battery Saves"), to: target.appendingPathComponent("Battery Saves"))
            }
        }
        return backup
    }

    static func dataRoot(for library: URL, in root: URL) -> URL {
        let parent = library.deletingLastPathComponent()
        guard parent.deletingLastPathComponent().standardizedFileURL.path == root.appendingPathComponent(recoveryFolder).standardizedFileURL.path,
              UUID(uuidString: parent.lastPathComponent) != nil else { return root }
        return parent
    }
}
// END NX_DATA_MIGRATION_FILES

/// macOS owns the live preference domain. The data folder also contains a
/// private, readable snapshot for backup; credentials remain in their own store.
enum NXDataMigration {
    private static var preferenceObserver: NSObjectProtocol?
    private static var pendingSnapshot: DispatchWorkItem?

    static var legacyRoot: URL? {
        guard let name = OEHostApplicationBundle().object(forInfoDictionaryKey: "OELegacyApplicationSupportFolder") as? String,
              !name.isEmpty, name != ".", name != "..", !name.contains("/") else { return nil }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent(name, isDirectory: true)
    }

    static func relocatedOwnedURL(_ url: URL, libraryRoot: URL) -> URL {
        guard libraryRoot.isSubpath(of: URL.oeApplicationSupportDirectory),
              let source = legacyRoot,
              let relocated = NXDataMigrationFiles.relocatedURL(url, from: source, to: NXPreviousData.dataRoot(for: libraryRoot, in: URL.oeApplicationSupportDirectory)),
              (try? relocated.checkResourceIsReachable()) == true else { return url }
        return relocated
    }

    private static let reviewedKey = "NXPreviousDataReviewed"
    private static let recoveryKey = "NXPreviousDataCopyID"

    static func requestReview() {
        let alert = NSAlert()
        guard let source = legacyRoot, NXPreviousData.hasData(source) else {
            alert.messageText = "No older library or saves found"
            alert.runModal()
            return
        }
        alert.messageText = "Review older files on the next launch?"
        alert.informativeText = "Quit normally and reopen OpenEmu-NX to review \(source.path) before the library opens."
        alert.addButton(withTitle: "Review Next Launch")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            UserDefaults.standard.set(false, forKey: reviewedKey)
            writePreferencesSnapshot()
        }
    }

    private static var anotherBuildRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
            var path = app.bundleURL
            while let url = path, url.path.count > 1 {
                if url.pathExtension == "app", let id = Bundle(url: url)?.bundleIdentifier,
                   ["org.openemu.OpenEmu", "org.openemu.OpenEmu.debug", "net.azimuthsystems.OpenEmuNX", "net.azimuthsystems.OpenEmuNX.debug"].contains(id) { return true }
                path = url.deletingLastPathComponent()
            }
            return false
        }
    }

    // Run before opening Core Data. The window stays responsive during large copies.
    static func reviewBeforeOpeningLibrary(completion: @escaping () -> Void) {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: reviewedKey), let source = legacyRoot, NXPreviousData.hasData(source) else {
            completion()
            return
        }
        let root = URL.oeApplicationSupportDirectory
        let prompt = NSAlert()
        prompt.messageText = "Bring older games and saves into OpenEmu-NX?"
        prompt.informativeText = """
        Found files in \(source.path).

        OpenEmu-NX will verify a complete copy in Recovered Data and restore missing saves, BIOS files, bindings and screenshots. If you already have a library, the older library and its ROMs stay separate. Current files always take priority.

        Close other builds first and allow space for both copies. Review again in Settings → Library.
        """
        prompt.addButton(withTitle: "Copy and Verify")
        prompt.addButton(withTitle: "Keep Separate")
        guard prompt.runModal() == .alertFirstButtonReturn else {
            defaults.set(true, forKey: reviewedKey)
            writePreferencesSnapshot()
            completion()
            return
        }
        guard !anotherBuildRunning else {
            let busy = NSAlert()
            busy.messageText = "Close other builds before copying"
            busy.informativeText = "Your files are unchanged. OpenEmu-NX will ask again next launch."
            busy.runModal()
            completion()
            return
        }

        let id = defaults.string(forKey: recoveryKey).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: recoveryKey)
        writePreferencesSnapshot()
        let progress = NSAlert()
        progress.messageText = "Copying and verifying older files…"
        progress.informativeText = "Keep other builds closed until verification finishes."
        let indicator = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 260, height: 16))
        indicator.isIndeterminate = true
        indicator.startAnimation(nil)
        progress.accessoryView = indicator
        progress.addButton(withTitle: "Please Wait").isEnabled = false
        progress.window.center()
        progress.window.makeKeyAndOrderFront(nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try NXPreviousData.recover(from: source, into: root, id: id) }
            DispatchQueue.main.async {
                progress.window.orderOut(nil)
                do {
                    let backup = try result.get()
                    defaults.set(true, forKey: reviewedKey)
                    relocatePreferences(from: source, to: root, backup: backup)
                    writePreferencesSnapshot()
                    offerCleanup(source: source, backup: backup, completion: completion)
                } catch {
                    // A changed source needs a fresh copy. Never replace an earlier recovery.
                    defaults.removeObject(forKey: recoveryKey)
                    let failure = NSAlert()
                    failure.messageText = "Recovery incomplete. The original folder is unchanged."
                    failure.informativeText = error.localizedDescription + "\n\nQuit and reopen to retry, or continue with the current library."
                    failure.addButton(withTitle: "Quit")
                    failure.addButton(withTitle: "Continue")
                    if failure.runModal() == .alertFirstButtonReturn { NSApp.terminate(nil) }
                    else { completion() }
                }
            }
        }
    }

    private static func relocatePreferences(from source: URL, to root: URL, backup: URL) {
        let defaults = UserDefaults.standard
        for key in ["databasePath", "defaultDatabasePath", "saveStateFolder", "screenshotFolder"] {
            guard let value = defaults.string(forKey: key) else { continue }
            let isPath = key.hasSuffix("Path")
            let old = isPath ? URL(fileURLWithPath: (value as NSString).expandingTildeInPath) : URL(string: value)
            guard let old, old.isFileURL,
                  let live = NXDataMigrationFiles.relocatedURL(old, from: source, to: root),
                  let copy = NXDataMigrationFiles.relocatedURL(old, from: source, to: backup) else { continue }
            let updated = NXPreviousData.folder(live) ? live : copy
            defaults.set(isPath ? updated.path : updated.absoluteString, forKey: key)
        }
    }

    private static func offerCleanup(source: URL, backup: URL, completion: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Older files copied and verified"
        alert.informativeText = """
        Your recovery copy is in \(backup.path). To open a separate library, hold Option while launching and choose its Game Library folder.

        Keep the original if another app still uses it. Moving the entire original folder to Trash affects every app that uses \(source.path).
        """
        alert.addButton(withTitle: "Keep Original")
        alert.addButton(withTitle: "Show Copy in Finder")
        alert.addButton(withTitle: "Move Original to Trash").hasDestructiveAction = true
        let response = alert.runModal()
        if response == .alertSecondButtonReturn { NSWorkspace.shared.open(backup) }
        guard response == .alertThirdButtonReturn else { completion(); return }

        let progress = NSAlert()
        progress.messageText = "Checking for changes before cleanup…"
        progress.addButton(withTitle: "Please Wait").isEnabled = false
        progress.window.center()
        progress.window.makeKeyAndOrderFront(nil)
        // Recheck after the user's decision, including any changes made while the prompt was open.
        DispatchQueue.global(qos: .userInitiated).async {
            let verification = Result { try NXPreviousData.verify(source, backup) }
            DispatchQueue.main.async {
                progress.window.orderOut(nil)
                defer { completion() }
                do {
                    try verification.get()
                    guard !anotherBuildRunning, NXPreviousData.folder(source), NXPreviousData.folder(backup) else {
                        throw NSError(domain: "NXPreviousData", code: 2, userInfo: [NSLocalizedDescriptionKey:
                            "Another build is running or the folders changed. Review the files again before cleanup."])
                    }
                    try FileManager.default.trashItem(at: source, resultingItemURL: nil)
                } catch {
                    let failure = NSAlert(error: error)
                    failure.messageText = "Original folder kept"
                    failure.runModal()
                }
            }
        }
    }

    static func prepare() throws {
        let fm = FileManager.default
        let destination = URL.oeApplicationSupportDirectory
        let defaults = UserDefaults.standard
        let domain = OEApplicationPreferencesDomain()
        try fm.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let reset = defaults.object(forKey: NXDataMigrationFiles.identityKey) != nil &&
            !fm.fileExists(atPath: destination.appendingPathComponent(NXDataMigrationFiles.markerName).path)
        try NXDataMigrationFiles.reconcile(destination, domain: domain, defaults: defaults)
        if reset { defaults.set(true, forKey: reviewedKey) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: destination.path)
        for folder in ["Bindings", "Cores", "Game Library", "Save States", "Screenshots", "BIOS", "Multiplayer Sessions/Autosaves", "Logs"] {
            try fm.createDirectory(at: destination.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    static func observePreferences() {
        guard preferenceObserver == nil else { return }
        preferenceObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main) { _ in
            pendingSnapshot?.cancel()
            let work = DispatchWorkItem { writePreferencesSnapshot() }
            pendingSnapshot = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
        writePreferencesSnapshot()
    }

    static func writePreferencesSnapshot() {
        let domain = OEApplicationPreferencesDomain()
        let values = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
        let publicSettings = values.filter { key, _ in
            let name = key.lowercased()
            return !["password", "secret", "token", "credential", "apikey", "api_key", "accesskey", "access_key", "privatekey", "private_key"].contains(where: name.contains)
        }
        let url = NXDataMigrationFiles.settingsFile(URL.oeApplicationSupportDirectory, domain: domain)
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: publicSettings, format: .xml, options: 0)
            // Atomic replacement first, then restrict the new inode.
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            NSLog("Could not update the preferences backup in the application data folder: %@", error.localizedDescription)
        }
    }
}
