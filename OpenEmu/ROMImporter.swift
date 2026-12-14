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
import OpenEmuKit

extension Notification.Name {
    static let ROMImporterDidStart  = NSNotification.Name("OEROMImporterDidStart")
    static let ROMImporterDidCancel = NSNotification.Name("OEROMImporterDidCancel")
    static let ROMImporterDidPause  = NSNotification.Name("OEROMImporterDidPause")
    static let ROMImporterDidFinish = NSNotification.Name("OEROMImporterDidFinish")
    static let ROMImporterChangedItemCount = NSNotification.Name("OEROMImporterChangedItemCount")
    static let ROMImporterStoppedProcessingItem = NSNotification.Name("OEROMImporterStoppedProcessingItem")
}

@objc(OEROMImporter)
final class ROMImporter: NSObject {
    
    enum UserInfoKey: String {
        case itemKey = "OEROMImporterItemKey"
    }
    
    @objc(OEImporterStatus)
    enum Status: Int {
        case stopped, running, paused
    }
    
    @objc
    private(set) weak var database: OELibraryDatabase!
    private(set) var operationQueue: OperationQueue!
    var delegate: ROMImporterDelegate?
    @objc
    private(set) var status: Status = .stopped
    @objc
    private(set) var context: NSManagedObjectContext?
    
    // Main thread only. Pausing and resuming retain the current batch's decisions.
    private var skippedSystems = Set<String>()

    private(set) var numberOfProcessedItems = 0
    private var _totalNumberOfItems = 0
    private(set) var totalNumberOfItems: Int {
        get {
            return _totalNumberOfItems
        }
        set {
            _totalNumberOfItems = newValue
            postNotification(name: .ROMImporterChangedItemCount)
            delegateResponds(to: #selector(ROMImporterDelegate.romImporterChangedItemCount(_:)), block: { self.delegate?.romImporterChangedItemCount?(self) })
        }
    }
    
    @objc
    init(database: OELibraryDatabase) {
        super.init()
        
        self.database = database
        
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "org.openemu.importqueue"
        operationQueue = queue
        
        let initializeMOCOp = BlockOperation(block: { [weak self] in
            let context = database.makeChildContext()
            context.name = "OEROMImporter"
            // An OEDBSystem object's `enabled` property could become out of sync (always enabled=true) in ROMImporter child context without this.
            context.automaticallyMergesChangesFromParent = true
            self?.context = context
        })
        queue.addOperations([initializeMOCOp], waitUntilFinished: true)
        queue.isSuspended = true
    }
    
    // MARK: - State
    
    @objc
    @discardableResult
    func saveQueue() -> Bool {
        operationQueue.isSuspended = true
        
        let url = database.importQueueURL
        
        // remove last saved queue if any
        try? FileManager.default.removeItem(at: url)
        
        if let queueData = data(forOperationQueue: operationQueue.operations) {
            do {
                try queueData.write(to: url, options: [.atomic])
                return true
            } catch {
                os_log(.error, log: .import, "Error writing import queue data to disk: %{public}@", error.localizedDescription);
                return false
            }
        }
        return true
    }
    
    fileprivate func data(forOperationQueue queue: [Operation]) -> Data? {
        // only pick ImportOperations
        let sourceURLs: [URL] = queue.compactMap { operation in
            if let operation = operation as? ImportOperation,
               !operation.isFinished && !operation.isCancelled
            {
                return operation.sourceURL
            } else {
                return nil
            }
        }
        if !sourceURLs.isEmpty {
            do {
                return try PropertyListEncoder().encode(sourceURLs)
            } catch {
                assertionFailure(error.localizedDescription)
                return nil
            }
        }
        return nil
    }
    
    fileprivate func operationQueue(from data: Data) -> [ImportOperation]? {
        let sourceURLs: [URL]
        do {
            sourceURLs = try PropertyListDecoder().decode([URL].self, from: data)
        } catch {
            assertionFailure(error.localizedDescription)
            return nil
        }
        
        return sourceURLs.map { ImportOperation(url: $0, sourceURL: $0) }
    }
    
    @objc
    @discardableResult
    func loadQueue() -> Bool {
        let url = database.importQueueURL
        
        // read previously stored data
        guard let queueData = try? Data(contentsOf: url) else { return false }
        
        // remove file if reading was successfull
        try? FileManager.default.removeItem(at: url)
        
        if let operations = operationQueue(from: queueData),
           !operations.isEmpty {
            totalNumberOfItems += operations.count
            for operation in operations {
                operation.importer = self
                operation.completionBlock = completionHandler(for: operation)
            }
            operationQueue.addOperations(operations, waitUntilFinished: false)
            return true
        }
        return false
    }
    
    // MARK: - Importing items
    
    @objc(importItemsAtURL:intoCollectionWithID:withCompletionHandler:)
    @discardableResult
    func importItem(at url: URL, intoCollectionWith collectionID: NSManagedObjectID? = nil, withCompletionHandler handler: ImportItemCompletionBlock? = nil) -> Bool {
        
        if ["ips", "bps", "ups"].contains(url.pathExtension.lowercased()) {
            DispatchQueue.main.async { NXROMHackController.shared.show(patch: url) }
            return true
        }

        // check operation queue for items that have already import the same url
        let item = operationQueue.operations.first { item in
            if let item = item as? ImportOperation,
               item.url == url {
                return true
            } else {
                return false
            }
        }
        if item == nil,
           let item = ImportOperation(url: url, in: self) {
            item.completionHandler = handler
            item.collectionID = collectionID
            
            addOperation(item)
            return true
        }
        return false
    }
    
    @objc(importItemsAtURLs:intoCollectionWithID:withCompletionHandler:)
    @discardableResult
    func importItems(at urls: [URL], intoCollectionWith collectionID: NSManagedObjectID? = nil, withCompletionHandler handler: ImportItemCompletionBlock? = nil) -> Bool {
        
        var success = false
        for url in ImportOperation.importCandidates(in: urls) {
            success = importItem(at: url, intoCollectionWith: collectionID, withCompletionHandler: handler) || success
        }
        return success
    }
    
    // MARK: -
    
    @objc
    func addOperation(_ operation: ImportOperation) {
        if operation.completionBlock == nil {
            operation.completionBlock = completionHandler(for: operation)
        }
        
        operationQueue.addOperation(operation)
        totalNumberOfItems += 1
        start()
        
        postNotification(name: .ROMImporterChangedItemCount)
        delegateResponds(to: #selector(ROMImporterDelegate.romImporterChangedItemCount(_:)), block: { self.delegate?.romImporterChangedItemCount?(self) })
    }
    
    func rescheduleOperation(_ operation: ImportOperation) {
        let copy = operation.copy() as! ImportOperation
        copy.completionBlock = completionHandler(for: copy)
        
        operationQueue.addOperation(copy)
        
        numberOfProcessedItems -= 1
    }
    
    // Called by the serial import worker, outside its managed object context.
    func prepareSystem(_ id: String, for operation: ImportOperation) -> Bool {
        let ready: Bool? = DispatchQueue.main.sync {
            guard !skippedSystems.contains(id),
                  let system = OEDBSystem.system(for: id, in: database.mainThreadContext) else { return false }
            if !OECorePlugin.corePlugins(forSystemIdentifier: id).isEmpty {
                return system.isEnabled ? true : nil
            }
            return nil
        }
        if let ready { return ready }

        // Core appcasts arrive separately after the catalog. Give them time to load
        // without blocking AppKit or starting another download for every ROM.
        for attempt in 0..<20 {
            if operation.isCancelled { return false }
            let waiting = DispatchQueue.main.sync {
                let updater = CoreUpdater.shared
                guard OECorePlugin.corePlugins(forSystemIdentifier: id).isEmpty,
                      updater.isLoadingDownloads(for: id) || updater.downloads(for: id).isEmpty else { return false }
                if attempt == 0 && !updater.isLoadingDownloads(for: id) { updater.checkForNewCores() }
                return true
            }
            if !waiting { break }
            Thread.sleep(forTimeInterval: 0.25)
        }

        // The installer's modal loop needs to service main-queue download callbacks.
        // Enter it from the run loop, never from a synchronous main-queue block.
        var approved = false
        let prompt = DispatchWorkItem {
            guard !operation.isCancelled else { return }
            approved = self.confirmImport(id, fileName: operation.sourceURL.lastPathComponent)
            if !approved && !operation.isCancelled { self.skippedSystems.insert(id) }
        }
        RunLoop.main.perform(inModes: [.default]) { prompt.perform() }
        CFRunLoopWakeUp(CFRunLoopGetMain())
        prompt.wait()
        return approved
    }

    private func confirmImport(_ id: String, fileName: String) -> Bool {
        let context = database.mainThreadContext
        guard let system = OEDBSystem.system(for: id, in: context) else { return false }
        let name = system.name
        let games = "“\(fileName)” and other \(name) games in this import"
        let updater = CoreUpdater.shared
        if OECorePlugin.corePlugins(forSystemIdentifier: id).isEmpty {
            let choices = updater.downloads(for: id)
            guard let download = choices.first else {
                let alert = NSAlert()
                alert.messageText = "No compatible core available for \(name)"
                alert.informativeText = "OpenEmu-NX will skip \(games). Check your connection and Settings → Cores, then try importing again."
                alert.addButton(withTitle: "Skip \(name)")
                alert.runModal()
                return false
            }
            let action = system.isEnabled ? "" : "enable \(name) and "
            let request = choices.count > 1 ? "Install the selected core" : "Install \(download.name)"
            let message = "\(request) to \(action)import \(games). Cancel skips these games."
            var failure: Error?
            updater.installCore(choosingFrom: choices, message: message) { _, error in failure = error }
            if let failure {
                if (failure as NSError).code != NSUserCancelledError { NSApp.presentError(failure) }
                return false
            }
            guard !OECorePlugin.corePlugins(forSystemIdentifier: id).isEmpty else {
                let alert = NSAlert()
                alert.messageText = "Couldn’t load a core for \(name)"
                alert.informativeText = "OpenEmu-NX will skip \(games). Try reinstalling the core in Settings → Cores."
                alert.runModal()
                return false
            }
        } else if !system.isEnabled {
            let alert = NSAlert()
            alert.messageText = "Enable \(name)?"
            alert.informativeText = "A compatible core is already installed. Enable this library to import \(games)."
            alert.addButton(withTitle: "Enable and Import")
            alert.addButton(withTitle: "Skip \(name)").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }

        if !system.isEnabled {
            system.isEnabled = true
            do {
                try context.save()
            } catch {
                system.isEnabled = false
                NSApp.presentError(error)
                return false
            }
        }
        return true
    }

    private func completionHandler(for operation: ImportOperation) -> () -> Void {
        let importer = self
        return {
            let state = operation.exitStatus
            if state == .success || state == .skipped {
                importer.numberOfProcessedItems += 1
            } else if state == .errorFatal {
                importer.numberOfProcessedItems += 1
            } else if state == .errorResolvable {
            }
            
            if let block = operation.completionHandler {
                // save so changes propagate to other stores
                // This block runs on an operation-queue thread, not the context's own queue. Saving from here
                // crashed the app (a Core Data object released twice) while several imports finished at once.
                importer.context?.performAndWait { try? importer.context?.save() }
                
                DispatchQueue.main.asyncAfter(deadline: DispatchTime(uptimeNanoseconds: 1)) {
                    block(operation.romObjectID)
                }
            }
            
            self.postNotification(name: .ROMImporterStoppedProcessingItem, userInfo: [UserInfoKey.itemKey : operation])
            self.delegateResponds(to: #selector(ROMImporterDelegate.romImporter(_:stoppedProcessingItem:)), block: { self.delegate?.romImporter?(self, stoppedProcessingItem: operation) })
            
            if importer.operationQueue.operationCount == 0 {
                importer.finish()
            }
            
            operation.completionHandler = nil
        }
    }
    
    // MARK: - Controlling Import
    
    @objc
    func start() {
        DLog("\(operationQueue.operationCount != 0 && status != .running)")
        
        if operationQueue.operationCount != 0 && status != .running {
            if status == .stopped {
                if Thread.isMainThread {
                    skippedSystems.removeAll()
                } else {
                    DispatchQueue.main.sync { self.skippedSystems.removeAll() }
                }
            }
            status = .running
            operationQueue.isSuspended = false
            postNotification(name: .ROMImporterDidStart)
            delegateResponds(to: #selector(ROMImporterDelegate.romImporterDidStart(_:)), block: { self.delegate?.romImporterDidStart?(self) })
        }
    }
    
    func pause() {
        DLog("\(status == .running)")
        
        if status == .running {
            status = .paused
            operationQueue.isSuspended = true
            postNotification(name: .ROMImporterDidPause)
            delegateResponds(to: #selector(ROMImporterDelegate.romImporterDidPause(_:)), block: { self.delegate?.romImporterDidPause?(self) })
        }
    }
    
    func togglePause() {
        if status == .paused {
            DLog("start")
            start()
        } else if status == .running {
            DLog("pause")
            pause()
        } else {
            DLog("nothing")
        }
    }
    
    func cancel() {
        DLog("cancel")
        
        status = .stopped
        operationQueue.cancelAllOperations()
        
        numberOfProcessedItems = 0
        totalNumberOfItems = 0
        operationQueue.isSuspended = true
        
        postNotification(name: .ROMImporterDidCancel)
        delegateResponds(to: #selector(ROMImporterDelegate.romImporterDidCancel(_:)), block: { self.delegate?.romImporterDidCancel?(self) })
    }
    
    func finish() {
        DLog("Finish")
        
        status = .stopped
        operationQueue.cancelAllOperations()
        
        numberOfProcessedItems = 0
        totalNumberOfItems = 0
        operationQueue.isSuspended = true
        
        postNotification(name: .ROMImporterDidFinish)
        delegateResponds(to: #selector(ROMImporterDelegate.romImporterDidFinish(_:)), block: { self.delegate?.romImporterDidFinish?(self) })
    }
    
    // MARK: -
    
    private func delegateResponds(to selector: Selector, block: @escaping () -> Void) {
        if delegate?.responds(to: selector) ?? false {
            if Thread.isMainThread {
                block()
            } else {
                DispatchQueue.main.sync(execute: block)
            }
        }
    }
    
    private func postNotification(name: NSNotification.Name, userInfo: [AnyHashable : Any]? = nil) {
        let block = {
            NotificationCenter.default.post(name: name, object: self, userInfo: userInfo)
        }
        
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.sync(execute: block)
        }
    }
}

// MARK: - Importer Delegate

@objc protocol ROMImporterDelegate: NSObjectProtocol {
    @objc optional func romImporterDidStart(_ importer: ROMImporter)
    @objc optional func romImporterDidCancel(_ importer: ROMImporter)
    @objc optional func romImporterDidPause(_ importer: ROMImporter)
    @objc optional func romImporterDidFinish(_ importer: ROMImporter)
    @objc optional func romImporterChangedItemCount(_ importer: ROMImporter)
    @objc optional func romImporter(_ importer: ROMImporter, startedProcessingItem item: ImportOperation)
    @objc optional func romImporter(_ importer: ROMImporter, changedProcessingPhaseOfItem item: ImportOperation)
    @objc optional func romImporter(_ importer: ROMImporter, stoppedProcessingItem item: ImportOperation)
}

#if DEBUG
extension ROMImporter {
    
    func _data(forOperationQueue queue: [Operation]) -> Data? {
        return data(forOperationQueue: queue)
    }
    
    func _operationQueue(from data: Data) -> [ImportOperation]? {
        return operationQueue(from: data)
    }
}
#endif
