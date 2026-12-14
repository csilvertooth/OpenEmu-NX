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

import Foundation
import OpenEmuKit
import Sparkle.SUStandardVersionComparator
import OSLog

final class CoreUpdater: NSObject {
    
    enum Errors: Error {
        case noDownloadableCoreForIdentifierError
        case newCoreCheckAlreadyPendingError
    }
    
    static let shared = CoreUpdater()
    
    @objc dynamic private(set) var coreList: [CoreDownload] = []
    
    var completionHandler: ((_ plugin: OECorePlugin?, Error?) -> Void)?
    var coreIdentifier: String?
    var alert: OEAlert?
    var coreDownload: CoreDownload?
    
    private var coresDict: [String : CoreDownload] = [:]
    private var autoInstall = false
    private var lastCoreListURLTask: URLSessionDataTask?
    private var pendingCoreListCompletionHandlers: [(_ error: Error?) -> Void] = []
    private var pendingUserInitiatedDownloads: Set<CoreDownload> = []
    // Appcasts complete independently. Avoid presenting only the first core to respond.
    private let pendingSystems = NSCountedSet()

    func isLoadingDownloads(for id: String) -> Bool {
        pendingSystems.contains(id)
    }

    private var oeKnownCoreIDs: Set<String> = []
    
    // Backup directory
    private var coresDirectory: URL {
        URL.oeApplicationSupportDirectory.appendingPathComponent("Cores", isDirectory: true)
    }
    
    override init() {
        super.init()
        
        for plugin in OECorePlugin.allPlugins {
            let download = CoreDownload(plugin: plugin)
            download.delegate = self
            let bundleID = plugin.bundleIdentifier.lowercased()
            coresDict[bundleID] = download
        }
        
        updateCoreList()
    }
    
    private func updateCoreList() {
        willChangeValue(forKey: #keyPath(coreList))
        coreList = coresDict.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        didChangeValue(forKey: #keyPath(coreList))
    }
    
    @objc func checkForUpdates() {
        guard Thread.isMainThread else {
            performSelector(onMainThread: #selector(checkForUpdates), with: nil, waitUntilDone: false)
            return
        }
        
        for plugin in OECorePlugin.allPlugins {
            let coreID = plugin.bundleIdentifier.lowercased()
            guard !OECorePlugin.updatesWithApp(coreID), !oeKnownCoreIDs.contains(coreID) else { continue }
            // `infoDictionary` is cached at plugin load. Stale URLs on disk are
            // rewritten by `AppDelegate.refreshStaleCoreFeedURLs()` at launch,
            // but the rewrite only takes effect from the *next* launch onwards.
            if let appcastURLString = plugin.infoDictionary["SUFeedURL"] as? String,
               let feedURL = URL(string: appcastURLString) {
                checkForUpdateInformation(url: feedURL, plugin: plugin) { item in
                    DispatchQueue.main.async {
                        self.updaterDidFindValidUpdate(for: plugin, item: item)
                    }
                }
            }
        }
    }
    
    private func checkForUpdateInformation(url: URL, plugin: OECorePlugin, handler: @escaping (CoreAppcastItem) -> Void) {
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = URLSession.nxSession.dataTask(with: request) { data, response, error in
            if let error {
                if #available(macOS 11.0, *) {
                    Logger.download.error("Failed to download \(url, privacy: .public): \(error, privacy: .public)")
                }
                return
            }
            
            guard let data else {
                if #available(macOS 11.0, *) {
                    Logger.download.error("Data was nil for \(url, privacy: .public): \(error, privacy: .public)")
                }
                return
            }
            
            do {
                let items: [XMLElement]
                let appcast = try XMLDocument(data: data)
                items = try appcast.nodes(forXPath: "/rss/channel/item") as! [XMLElement]
                
                for item in items {
                    if let enclosure = item.elements(forName: "enclosure").first,
                       let fileURL = enclosure.attribute(forName: "url")?.stringValue,
                       let url = URL(string: fileURL),
                       let version = enclosure.attribute(forName: "sparkle:version")?.stringValue,
                       let minOSVersion = item.elements(forName: "sparkle:minimumSystemVersion").first?.stringValue,
                       SUStandardVersionComparator.default.compareVersion(version, toVersion: plugin.version) == .orderedDescending
                    {
                        let pubDateString = item.elements(forName: "pubDate").first?.stringValue
                        let item = CoreAppcastItem(url: url, version: version, minOSVersion: minOSVersion, pubDate: pubDateString)
                        if item.isSupported {
                            handler(item)
                        }
                    }
                }
            } catch {
                if #available(macOS 11.0, *) {
                    Logger.download.error("Failed to process XML document for \(url, privacy: .public): \(error, privacy: .public)")
                }
            }
        }
        
        task.resume()
    }
    
    func checkForUpdatesAndInstall() {
        if let val = ProcessInfo.processInfo.environment["OE_DISABLE_UPDATE_CHECK"] as? NSString, val.boolValue {
            if #available(macOS 11.0, *) {
                Logger.download.info("OE_DISABLE_UPDATE_CHECK found; skipping check for updates.")
            }
            return
        }
        autoInstall = true
        checkForUpdates()
    }
    
    func checkForNewCores(completionHandler handler: ((_ error: Error?) -> Void)? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.checkForNewCores(completionHandler: handler) }
            return
        }
        
        guard lastCoreListURLTask == nil else {
            if let handler {
                pendingCoreListCompletionHandlers.append(handler)
            }
            return
        }
        
        let coreListURL = URL(string: Bundle.main.infoDictionary!["OECoreListURL"] as! String)!
        
        var coreListRequest = URLRequest(url: coreListURL)
        coreListRequest.cachePolicy = .reloadIgnoringLocalCacheData
        lastCoreListURLTask = URLSession.nxSession.dataTask(with: coreListRequest) { data, response, error in
            defer {
                DispatchQueue.main.async {
                    if error == nil {
                        self.updateCoreList()
                    }
                    
                    let pendingHandlers = self.pendingCoreListCompletionHandlers
                    self.pendingCoreListCompletionHandlers.removeAll()
                    self.lastCoreListURLTask = nil
                    
                    handler?(error)
                    for pendingHandler in pendingHandlers {
                        pendingHandler(error)
                    }
                }
            }
            
            if let error {
                if #available(macOS 11.0, *) {
                    Logger.download.error("Failed to check for new cores for \(coreListURL, privacy: .public): \(error, privacy: .public)")
                }
                return
            }
            
            guard let data else {
                if #available(macOS 11.0, *) {
                    Logger.download.error("Data was nil for \(coreListURL, privacy: .public)")
                }
                return
            }

            if let coreList = try? XMLDocument(data: data, options: []),
               let coreNodes = try? coreList.nodes(forXPath: "/cores/core") as? [XMLElement] {
                DispatchQueue.main.async {
                    self.oeKnownCoreIDs = Set(coreNodes.compactMap {
                        $0.attribute(forName: "id")?.stringValue?.lowercased()
                    })

                    for coreNode in coreNodes {
                        guard
                            let coreID = coreNode.attribute(forName: "id")?.stringValue?.lowercased(),
                            !OECorePlugin.updatesWithApp(coreID),
                            let coreName = coreNode.attribute(forName: "name")?.stringValue,
                            let systemNodes = try? coreNode.nodes(forXPath: "./systems/system") as? [XMLElement],
                            let appcastURLString = coreNode.attribute(forName: "appcastURL")?.stringValue,
                            let appcastURL = URL(string: appcastURLString)
                        else { continue }

                        let ids = systemNodes.compactMap { $0.attribute(forName: "id")?.stringValue }
                        for id in ids { self.pendingSystems.add(id) }

                        // If already installed, refresh its appcast from oecores.xml so
                        // "Check for Update" uses our fork's appcast, not upstream's.
                        if let existing = self.coresDict[coreID] {
                            let appcast = CoreAppcast(url: appcastURL)
                            appcast.fetch {
                                DispatchQueue.main.async {
                                    for id in ids { self.pendingSystems.remove(id) }
                                    // The catalog also contains cores the user never installed.
                                    // Refresh their metadata without treating them as updates.
                                    if existing.canBeInstalled {
                                        existing.appcastItem = appcast.items.first(where: { $0.isSupported })
                                    } else if let item = appcast.items.first(where: { $0.isSupported }),
                                              SUStandardVersionComparator.default.compareVersion(item.version, toVersion: existing.version) == .orderedDescending {
                                        existing.appcastItem = item
                                        existing.hasUpdate = true
                                        if self.autoInstall {
                                            existing.start()
                                        }
                                    }
                                    self.updateCoreList()
                                }
                            }
                            continue
                        }
                        
                        let download = CoreDownload()
                        download.name = coreName
                        download.bundleIdentifier = coreID
                        
                        download.systemNames = systemNodes.compactMap { $0.stringValue }
                        download.systemIdentifiers = ids
                        download.canBeInstalled = true
                        
                        let appcast = CoreAppcast(url: appcastURL)
                        
                        appcast.fetch {
                            download.appcastItem = appcast.items.first { $0.isSupported }
                            download.delegate = self
                            
                            DispatchQueue.main.async {
                                for id in ids { self.pendingSystems.remove(id) }
                                if download == self.coreDownload {
                                    download.start()
                                }
                                
                                self.coresDict[coreID] = download  // coreID already lowercased above
                                self.updateCoreList()
                            }
                        }
                    }
                }
            }
        }
        
        lastCoreListURLTask?.resume()
    }
    
    func cancelCheckForNewCores() {
        lastCoreListURLTask?.cancel()
        lastCoreListURLTask = nil
    }
    
    // MARK: - Installing with OEAlert
    
    // coreList is sorted by name, matching the automatic core picker.
    func downloads(for systemIdentifier: String) -> [CoreDownload] {
        var candidates = coreList.filter {
            $0.canBeInstalled && $0.appcastItem != nil && $0.systemIdentifiers.contains(systemIdentifier)
        }
        if let preferred = UserDefaults.standard.string(forKey: "defaultCore.\(systemIdentifier)"),
           let index = candidates.firstIndex(where: { preferred.caseInsensitiveCompare($0.bundleIdentifier) == .orderedSame }) {
            let match = candidates.remove(at: index)
            candidates.insert(match, at: 0)
        }
        return candidates
    }

    func installCore(for game: OEDBGame, withCompletionHandler handler: @escaping (_ plugin: OECorePlugin?, _ error: Error?) -> Void) {
        
        let systemIdentifier = game.system?.systemIdentifier ?? ""
        let choices = downloads(for: systemIdentifier)
        let message = choices.count > 1
            ? "Choose a core to install for “\(game.displayName)”."
            : "Install \(choices.first?.name ?? "a core") to play “\(game.displayName)”?"
        installCore(choosingFrom: choices, message: message, completionHandler: handler)
    }

    /// Whether a core with this bundle identifier could still be obtained — either
    /// it is installed, or it is offered by the core feed. False means there is no
    /// route to it at all, so offering the user a "switch to that core" action would
    /// be offering something that cannot succeed.
    func canProvideCore(withIdentifier identifier: String) -> Bool {
        OECorePlugin.corePlugin(bundleIdentifier: identifier) != nil
            || coresDict[identifier.lowercased()] != nil
    }
    
    func installCore(for state: OEDBSaveState, withCompletionHandler handler: @escaping (_ plugin: OECorePlugin?, _ error: Error?) -> Void) {
        
        let coreID = state.coreIdentifier.lowercased()
        if let download = coresDict[coreID] {
            let coreName = download.name
            let message = String(format: NSLocalizedString("To launch the save state %@ you will need to install the '%@' Core", comment: ""), state.displayName, coreName)
            installCore(choosingFrom: [download], message: message, completionHandler: handler)
        } else {
            handler(nil, Errors.noDownloadableCoreForIdentifierError)
        }
    }
    
    func installCore(choosingFrom choices: [CoreDownload], message: String, completionHandler handler: @escaping (_ plugin: OECorePlugin?, _ error: Error?) -> Void) {
        
        guard let download = choices.first else {
            handler(nil, Errors.noDownloadableCoreForIdentifierError)
            return
        }
        let alert = OEAlert()
        if choices.count > 1 {
            let picker = NSPopUpButton(frame: .zero, pullsDown: false)
            picker.setAccessibilityLabel("Emulator core")
            for core in choices {
                let item = NSMenuItem(title: core.name, action: nil, keyEquivalent: "")
                item.representedObject = core.bundleIdentifier.lowercased()
                picker.menu?.addItem(item)
            }
            picker.selectItem(at: 0)
            alert.choiceButton = picker
        }
        alert.messageText = choices.count > 1 ? "Choose a Core" : NSLocalizedString("Missing Core", comment: "")
        alert.informativeText = message
        alert.defaultButtonTitle = NSLocalizedString("Install", comment: "")
        alert.alternateButtonTitle = NSLocalizedString("Cancel", comment: "")
        alert.setDefaultButtonAction(#selector(startInstall), andTarget: self)
        
        coreIdentifier = coresDict.first(where: { $1 == download })?.key
        completionHandler = handler
        
        self.alert = alert
        
        if alert.runModal() == .alertSecondButtonReturn {
            handler(nil, NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        
        completionHandler = nil
        coreDownload = nil
        coreIdentifier = nil
        
        self.alert = nil
    }
    
    func installCore(with download: CoreDownload, completionHandler handler: @escaping (_ plugin: OECorePlugin?, _ error: Error?) -> Void) {
        
        let alert = OEAlert()
        
        coreIdentifier = coresDict.first(where: { $1 == download })?.key
        completionHandler = handler
        self.alert = alert
        
        alert.performBlockInModalSession {
            self.startInstall()
        }
        alert.runModal()
        
        completionHandler = nil
        coreDownload = nil
        coreIdentifier = nil
        
        self.alert = nil
    }
    
    // MARK: -
    
    func backupCore(bundleID: String) {
        let fileManager = FileManager.default
        let coreURL = coresDirectory.appendingPathComponent("\(bundleID).oecoreplugin")
        let backupURL = coresDirectory.appendingPathComponent("\(bundleID).oecoreplugin.bak")
        
        // Remove existing backup if any
        try? fileManager.removeItem(at: backupURL)
        
        // Copy current core to backup if it exists
        if fileManager.fileExists(atPath: coreURL.path) {
            do {
                try fileManager.copyItem(at: coreURL, to: backupURL)
                if #available(macOS 11.0, *) {
                    Logger.download.info("Backed up core \(bundleID) to \(backupURL.lastPathComponent)")
                }
            } catch {
                if #available(macOS 11.0, *) {
                    Logger.download.error("Failed to backup core \(bundleID): \(error.localizedDescription)")
                }
            }
        }
    }
    
    func revertCore(bundleID: String, completionHandler: @escaping (Error?) -> Void) {
        let fileManager = FileManager.default
        let coreURL = coresDirectory.appendingPathComponent("\(bundleID).oecoreplugin")
        let backupURL = coresDirectory.appendingPathComponent("\(bundleID).oecoreplugin.bak")
        
        guard fileManager.fileExists(atPath: backupURL.path) else {
            completionHandler(NSError(domain: "OpenEmu", code: 404, userInfo: [NSLocalizedDescriptionKey: "No backup found"]))
            return
        }
        
        do {
            try? fileManager.removeItem(at: coreURL)
            try fileManager.moveItem(at: backupURL, to: coreURL)
            completionHandler(nil)
            
            // Allow re-updating
            if let download = coresDict[bundleID.lowercased()] {
                download.hasUpdate = true
                updateCoreList()
            }
            
        } catch {
            completionHandler(error)
        }
    }
    
    func hasBackup(bundleID: String) -> Bool {
        let backupURL = coresDirectory.appendingPathComponent("\(bundleID).oecoreplugin.bak")
        return FileManager.default.fileExists(atPath: backupURL.path)
    }

    @objc func cancelInstall() {
        coreDownload?.cancel()
        completionHandler = nil
        coreDownload = nil
        alert?.close(withResult: .alertSecondButtonReturn)
        alert = nil
        coreIdentifier = nil
    }
    
    @objc func startInstall() {
        if let selected = alert?.choiceButton?.selectedItem?.representedObject as? String {
            coreIdentifier = selected
        }
        alert?.choiceButton = nil
        alert?.alternateButtonTitle = NSLocalizedString("Cancel", comment: "")
        alert?.messageText = NSLocalizedString("Downloading and Installing Core…", comment: "")
        alert?.informativeText = ""
        alert?.defaultButtonTitle = ""
        alert?.setAlternateButtonAction(#selector(cancelInstall), andTarget: self)
        alert?.showsProgressbar = true
        alert?.progress = 0
        
        guard
            let coreID = coreIdentifier,
            let pluginDL = coresDict[coreID]
        else {
            alert?.messageText = NSLocalizedString("Error!", comment: "")
            alert?.informativeText = NSLocalizedString("The core could not be downloaded. Try installing it from the Cores preferences.", comment: "")
            alert?.defaultButtonTitle = NSLocalizedString("OK", comment: "")
            alert?.alternateButtonTitle = ""
            alert?.setDefaultButtonAction(#selector(OEAlert.buttonAction(_:)), andTarget: alert)
            alert?.showsProgressbar = false
            alert?.layoutWindowIfNeeded()
            return
        }
        
        alert?.layoutWindowIfNeeded()
        coreDownload = pluginDL
        
        // Backup before updating
        if coreDownload?.hasUpdate == true {
             if let bundleID = coreDownload?.bundleIdentifier {
                 backupCore(bundleID: bundleID)
             }
        }
        
        coreDownload?.start()
    }
    
    func failInstallWithError(_ error: Error?) {
        alert?.close(withResult: .alertFirstButtonReturn)
        
        completionHandler?(OECorePlugin.corePlugin(bundleIdentifier: coreIdentifier!), error)
        
        alert = nil
        coreIdentifier = nil
        completionHandler = nil
    }
    
    func finishInstall() {
        alert?.close(withResult: .alertFirstButtonReturn)
        
        completionHandler?(OECorePlugin.corePlugin(bundleIdentifier: coreIdentifier!), nil)
        
        alert = nil
        coreIdentifier = nil
        completionHandler = nil
    }
    
    // MARK: - Other user-initiated (= with error reporting) downloads
    
    func installCoreInBackgroundUserInitiated(_ download: CoreDownload) {
        assert(download.delegate === self, "download \(download)'s delegate is not the singleton CoreUpdater!?")
        
        pendingUserInitiatedDownloads.insert(download)
        
        download.start()
    }
}

// MARK: - CoreDownload Delegate

private var CoreDownloadProgressContext = 0

extension CoreUpdater: CoreDownloadDelegate {
    
    func coreDownloadDidStart(_ download: CoreDownload) {
        updateCoreList()
        
        download.addObserver(self, forKeyPath: #keyPath(CoreDownload.progress), options: [.new, .old, .initial, .prior], context: &CoreDownloadProgressContext)
    }
    
    func coreDownloadDidFinish(_ download: CoreDownload) {
        updateCoreList()
        // The sidebar filters enabled systems by installed core availability.
        NotificationCenter.default.post(name: .OEDBSystemAvailabilityDidChange, object: nil)
        
        download.removeObserver(self, forKeyPath: #keyPath(CoreDownload.progress), context: &CoreDownloadProgressContext)
        
        if download == coreDownload {
            finishInstall()
        }
        
        pendingUserInitiatedDownloads.remove(download)
    }
    
    func coreDownloadDidFail(_ download: CoreDownload, withError error: Error?) {
        updateCoreList()
        
        if download == coreDownload {
            failInstallWithError(error)
        }
        
        if pendingUserInitiatedDownloads.contains(download),
           let error = error {
            NSApp.presentError(error)
        }
        
        pendingUserInitiatedDownloads.remove(download)
    }
    
    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
        
        guard context == &CoreDownloadProgressContext else {
            return super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
        }
        
        if let object = object as? CoreDownload,
           object == coreDownload {
            alert?.progress = coreDownload!.progress
        }
    }
}

extension CoreUpdater {
    
    private func updaterDidFindValidUpdate(for plugin: OECorePlugin, item: CoreAppcastItem) {
        
        let coreID = plugin.bundleIdentifier.lowercased()
        guard let download = coresDict[coreID], !download.canBeInstalled else { return }
        download.hasUpdate = true
        download.appcastItem = item
        download.delegate = self

        if autoInstall {
            download.start()
        }
        
        updateCoreList()
    }
}

private final class CoreAppcast {
    
    let url: URL
    var items: [CoreAppcastItem] = []
    
    init(url: URL) {
        self.url = url
    }
    
    func fetch(completionHandler handler: (() -> Void)? = nil) {
        let url = url
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let task = URLSession.nxSession.dataTask(with: request) { data, response, error in
            defer { handler?() }
            
            guard let data else { return }
            
            do {
                self.items = try self.process(data: data)
            } catch { 
                if #available(macOS 11.0, *) {
                    Logger.download.error("Failed to process data for \(url, privacy: .public): \(error, privacy: .public)")
                }
            }
        }
        
        task.resume()
    }
    
    private func process(data: Data) throws -> [CoreAppcastItem] {
        let appcast = try XMLDocument(data: data, options: [])
        let items = try appcast.nodes(forXPath: "/rss/channel/item") as! [XMLElement]
        return items.compactMap { item in
            if let enclosure = item.elements(forName: "enclosure").first,
               let fileURL = enclosure.attribute(forName: "url")?.stringValue,
               let url = URL(string: fileURL),
               let version = enclosure.attribute(forName: "sparkle:version")?.stringValue,
               let minOSVersion = item.elements(forName: "sparkle:minimumSystemVersion").first?.stringValue
            {
                let pubDateString = item.elements(forName: "pubDate").first?.stringValue
                return .init(url: url, version: version, minOSVersion: minOSVersion, pubDate: pubDateString)
            } else {
                return nil
            }
        }
    }
}

struct CoreAppcastItem {
    
    var version: String
    var fileURL: URL
    var minimumSystemVersion: String
    var pubDate: Date?
    
    init(url: URL, version: String, minOSVersion: String, pubDate: String? = nil) {
        fileURL = url
        self.version = version
        minimumSystemVersion = minOSVersion
        if let pubDate {
            let formatter = DateFormatter()
            formatter.dateFormat = "E, d MMM yyyy HH:mm:ss Z"
            self.pubDate = formatter.date(from: pubDate)
        }
    }
    
    var isSupported: Bool {
        return SUStandardVersionComparator.default.compareVersion(minimumSystemVersion, toVersion: Self.osVersionString) != .orderedDescending
    }
    
    private static let osVersionString: String = {
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        return "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
    }()
}

// MARK: - Error messages

extension CoreUpdater.Errors: LocalizedError {
    
    var errorDescription: String? {
        switch self {
        case .noDownloadableCoreForIdentifierError:
            // Raised both when opening a game whose system has no core and when a save
            // state names one, so the wording has to fit either. It also fires when the
            // core list simply has not loaded yet, so it must not assert permanence.
            return NSLocalizedString("OpenEmu couldn't find a core to use. One may not be available for this system yet, or you may not be connected to the internet.",
                                     comment: "Error shown when no core is installed or downloadable for a game or save state")
        case .newCoreCheckAlreadyPendingError:
            return NSLocalizedString("A check for new cores is already in progress.",
                                     comment: "Error shown when a core check is requested while one is already running")
        }
    }
}
