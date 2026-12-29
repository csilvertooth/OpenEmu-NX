// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
import AppKit
#if !TV_MANAGER_TEST
import OpenEmuKit
#endif
import CoreData
import Network
import CryptoKit

extension NSWindow {
    /// Preserve the native title for accessibility and the Window menu.
    @discardableResult
    func nxCenteredTitle(_ value: String) -> NSTextField? {
        title = value
        guard let frame = contentView?.superview, let close = standardWindowButton(.closeButton),
              styleMask.contains(.closable) else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("NXCenteredWindowTitle")
        titleVisibility = .hidden
        if let label = frame.subviews.first(where: { $0.identifier == identifier }) as? NSTextField {
            label.stringValue = value
            return label
        }
        let label = NSTextField(labelWithString: value)
        label.identifier = identifier
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityElement(false)
        frame.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: close.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: frame.widthAnchor, constant: -180)
        ])
        return label
    }
}

// Pixel scene from docs/mac-apple-tv.html. The dimmed state follows the live connection.
private final class NXTVScreen: NSView {
    var connected = false { didSet { if oldValue != connected { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 156, height: 98) }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let cabinet = NSRect(x: bounds.midX - 78, y: 0, width: 156, height: 90)
        NSColor.darkGray.setFill()
        NSRect(x: bounds.midX - 8, y: 88, width: 16, height: 9).fill()
        NSRect(x: bounds.midX - 30, y: 95, width: 60, height: 3).fill()
        NSColor.black.setFill()
        NSBezierPath(roundedRect: cabinet, xRadius: 9, yRadius: 9).fill()
        let screen = cabinet.insetBy(dx: 5, dy: 5)
        NSBezierPath(roundedRect: screen, xRadius: 5, yRadius: 5).addClip()
        context.translateBy(x: screen.minX, y: screen.minY)
        context.scaleBy(x: screen.width / 160, y: screen.height / 90)
        context.setShouldAntialias(false)
        func color(_ rgb: Int) -> NSColor {
            let tint = NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255, alpha: 1)
            return connected ? tint : tint.usingColorSpace(.genericGray)?.withAlphaComponent(0.55) ?? .darkGray
        }
        func pixel(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ rgb: Int) {
            context.setFillColor(color(rgb).cgColor)
            context.fill(CGRect(x: x, y: y, width: width, height: height))
        }
        NSGradient(colors: [color(0x282151), color(0x8a61ce), color(0xf69c98)])?
            .draw(in: NSRect(x: 0, y: 0, width: 160, height: 60), angle: 90)
        for i in 0..<40 { pixel(i * 37 % 160, i * i * 3 % 35, 1, 1, 0xffe2fd) }
        for y in -14..<14 where y < 3 || y % 3 != 0 {
            let radius = Int(sqrt(Double(196 - y * y)).rounded())
            pixel(103 - radius, 37 + y, radius * 2, 1, 0xffd5ad)
        }
        for x in 0..<160 {
            let t = Double(x)
            pixel(x, Int(43 + sin(t * 0.11) * 7 + cos(t * 0.24) * 2), 1, 48, 0x604597)
            pixel(x, Int(50 + sin(t * 0.09) * 5 + sin(t * 0.35) * 2), 1, 40, 0x312c67)
        }
        pixel(0, 55, 160, 35, 0x393673)
        for i in 0..<90 { pixel(i * 43 % 160, 56 + i * 13 % 34, 2 + i % 9, 1, 0x695699) }
        for i in 0..<13 { pixel(97 + Int(sin(Double(i)) * 5), 55 + 2 * i, 13 - i * 7 / 10, 1, 0xf5adbb) }
        for i in 0..<19 {
            let x = i < 10 ? i * 5 : 155 - (i - 10) * 4
            let height = 10 + Int(abs(cos(Double(i * 4))) * 23)
            pixel(x, 79 - height, 2, height, 0x171832)
            for n in 0..<(height - 4) { pixel(x - n / 5, 79 - height + n, 2 + 2 * (n / 5), 1, 0x171832) }
        }
        for x in 0..<160 { pixel(x, 81 + Int(sin(Double(x) * 0.055) * 5), 1, 16, 0x171832) }
    }
}

private final class NXTVGameTable: NSTableView {
    var usesSelectionCheckboxes = false
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = row(at: point)
        guard usesSelectionCheckboxes, isEnabled, index >= 0,
              column(at: point) == column(withIdentifier: .init("send")) else {
            super.mouseDown(with: event)
            return
        }
        // Toggle without AppKit first replacing the previous selection.
        window?.makeFirstResponder(self)
        if isRowSelected(index) { deselectRow(index) }
        else { selectRowIndexes(IndexSet(integer: index), byExtendingSelection: true) }
    }
}

private final class NXTVLibraryTextCell:NSTextFieldCell {
    override func drawInterior(withFrame cellFrame:NSRect,in controlView:NSView){
        let height=min(cellFrame.height,cellSize.height)
        let centered=NSRect(x:cellFrame.minX+3,y:cellFrame.minY+floor((cellFrame.height-height)/2),width:max(0,cellFrame.width-6),height:height)
        super.drawInterior(withFrame:centered,in:controlView)
    }
}

/// Separate delegate so the connection list never shares selection or cell
/// handling with the library, firmware and saves tables.
@MainActor private final class NXTVConnections: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Row: Equatable {
        let service: String
        let title: String
        let suffix: String
        let state: String
    }
    private let list = NSTableView()
    private let scroll = NSScrollView()
    private var rows: [Row] = []
    private var refreshing = false
    var onSelection: ((String) -> Void)?
    var isEnabled: Bool {
        get { list.isEnabled }
        set { list.isEnabled = newValue }
    }

    func makeSidebar() -> NSScrollView {
        list.headerView = nil
        list.style = .sourceList
        list.rowHeight = 62
        list.intercellSpacing = NSSize(width: 0, height: 6)
        list.allowsEmptySelection = false
        list.allowsMultipleSelection = false
        list.backgroundColor = .clear
        list.setAccessibilityLabel("Paired Apple TVs")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("device"))
        column.width = 230
        list.addTableColumn(column)
        list.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        list.dataSource = self
        list.delegate = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = list
        return scroll
    }

    func update(_ items: [Row], selected: String) {
        refreshing = true
        defer { refreshing = false }
        if rows != items {
            rows = items
            list.reloadData()
        }
        if let index = rows.firstIndex(where: { $0.service == selected }), list.selectedRow != index {
            list.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            list.scrollRowToVisible(index)
        }
    }

    #if DEBUG && !TV_MANAGER_TEST
    func selectForReview(_ service: String) throws {
        guard let row = rows.firstIndex(where: { $0.service == service }) else { throw CocoaError(.fileWriteUnknown) }
        list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    #endif

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !refreshing, list.isEnabled, rows.indices.contains(list.selectedRow) else { return }
        onSelection?(rows[list.selectedRow].service)
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let cell = NSTableCellView(frame: NSRect(x: 0, y: 0, width: 230, height: 62))
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "appletv", accessibilityDescription: nil)
        icon.contentTintColor = item.state == "Connected" ? .systemGreen : .secondaryLabelColor
        let title = NSTextField(labelWithString: item.title)
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let note = NSTextField(labelWithString: item.suffix + "  ·  " + item.state)
        note.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        note.textColor = .secondaryLabelColor
        cell.textField = title
        cell.imageView = icon
        cell.toolTip = item.title + " · " + note.stringValue
        cell.setAccessibilityLabel(cell.toolTip)
        for field in [title, note] {
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for child in [icon, title, note] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(child)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 24),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            title.bottomAnchor.constraint(equalTo: cell.centerYAnchor, constant: -1),
            note.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            note.topAnchor.constraint(equalTo: cell.centerYAnchor, constant: 3)
        ])
        return cell
    }
}

private struct CoreBIOS {
    private static let purposes: [String: [String: (String, String?)]] = [
        "Mednafen": [
            "lynxboot.img": ("lynx", nil), "scph5500.bin": ("psx", "Japan"),
            "scph5501.bin": ("psx", "North America"), "scph5502.bin": ("psx", "Europe"),
            "syscard3.pce": ("pcecd", nil), "pcfx.rom": ("pcfx", nil),
            "sega_101.bin": ("saturn", nil), "mpr-17933.bin": ("saturn", nil),
        ],
        "GenesisPlus": [
            "BIOS_CD_E.bin": ("scd", "Europe"), "BIOS_CD_U.bin": ("scd", "North America"),
            "BIOS_CD_J.bin": ("scd", "Japan"), "Sonic & Knuckles (World) (Lock-on).bin": ("sg", nil),
        ],
        "Nestopia": ["disksys.rom": ("fds", nil)],
    ]
    private static func label(_ system: String) -> String {
        let key = system.replacingOccurrences(of: "openemu.system.", with: "")
        return [
            "lynx": "Lynx", "psx": "PlayStation", "pcecd": "PC Engine CD", "pcfx": "PC-FX",
            "saturn": "Saturn", "scd": "Sega CD", "sg": "Genesis", "fds": "Famicom Disk System",
        ][key] ?? key.uppercased()
    }

    var consoles = "—"
    var summary = "—"
    var details = "TV runtime not available yet. BIOS files can be stored for future support."
    var missingRequired = 0

    init(_ core: [String: Any]) {
        guard core["available"] as? Bool == true else { return }
        let id = core["id"] as? String ?? ""
        let systems =
            core["playableSystems"] as? [String]
            ?? (id == "Mednafen" ? ["openemu.system.lynx", "openemu.system.psx"] : core["systems"] as? [String] ?? [])
        if !systems.isEmpty { consoles = systems.map(Self.label).joined(separator: ", ") }
        var requiredCount = 0
        var missingOptional = 0
        var affected = Set<String>()
        var entries = [String]()
        var specific = false
        for file in core["files"] as? [[String: Any]] ?? [] {
            guard let name = file["name"] as? String else { continue }
            let purpose = Self.purposes[id]?[name]
            var description = file["description"] as? String ?? id
            var appliesTo = systems
            if let (key, region) = purpose {
                let system = "openemu.system." + key
                guard systems.contains(system) else { continue }
                specific = true
                appliesTo = [system]
                description = Self.label(system) + (region.map { ", " + $0 } ?? "")
            }
            let optional = file["optional"] as? Bool == true
            let installed = file["installed"] as? Bool == true
            if optional {
                if !installed { missingOptional += 1 }
            } else {
                requiredCount += 1
                if !installed {
                    missingRequired += 1
                    affected.formUnion(appliesTo)
                }
            }
            let state = (optional ? "Optional · " : "") + (installed ? "Installed" : "Missing")
            entries.append("\(name) · \(description) · \(state)")
        }
        if entries.isEmpty {
            summary = "Not required"
            details = "No BIOS files for this core."
            if id == "MAME" || id == "FBNeo" {
                details += " Some arcade games need a separate BIOS ZIP, such as neogeo.zip. Send it as a game in Add Games."
            }
            return
        }
        if missingRequired > 0 {
            summary = missingRequired == requiredCount ? "⚠ Missing" : "⚠ \(missingRequired) of \(requiredCount) missing"
            if !affected.isEmpty && affected.isStrictSubset(of: Set(systems)) {
                summary += " (" + systems.filter(affected.contains).map(Self.label).joined(separator: ", ") + ")"
            }
        } else {
            summary = missingOptional > 0 ? "Optional" : "Installed"
        }
        details = entries.joined(separator: "  •  ")
        if specific { details += ". Only games for the listed system or region need its BIOS file." }
    }
}

@MainActor final class NXTVLibraryController:NSWindowController,NSTableViewDataSource,NSTableViewDelegate,NSSearchFieldDelegate {
    static let shared=NXTVLibraryController()
    private let devices = NXTVConnections()
    private let code=NSTextField(), search=NSSearchField(), table=NXTVGameTable()
    private let status=NSTextField(wrappingLabelWithString:"On Apple TV, open Settings and choose Pair Mac. Both devices must be on the same network.")
    private let progress=NSProgressIndicator()
    private let connectionLabel=NSTextField(labelWithString:"Not Paired")
    private let networkStatus=NSTextField(wrappingLabelWithString:"Checking local network access…")
    private var pathMonitor:NWPathMonitor?,networkReady=false,permissionBlocked=false
    private var firewallStatus="Not checked yet (Mac-to-TV transfers connect outward)."
    private var tvHealth="Not connected"
    private var discoveryStatus="Discovery has not started.",lastConnectionError="",retryCount=0
    private var retryAllowed=true
    private let pairingSession = NXPairingSession()
    private var diagnosticsWindow:NSWindow?,diagnosticsText=NSTextField(wrappingLabelWithString:"")
    private var pairedServices=Set<String>(), attemptedServices=Set<String>(), repairServices=Set<String>()
    private var discoveredIDs=[String:String](),discoveredNames=[String:String]()
    private var heartbeatTask:Task<Void,Never>?,heartbeatRequest:Task<Void,Never>?,reconnectTask:Task<Void,Never>?
    private var connectedService:String?, connectingService:String?
    private var connectingChannel:NXDeviceChannel?
    private var operationGeneration=0
    private var selectedService = ""
    // The transport, inventory and copy task always belong to selectedService.
    private var inspectedService: String?
    private var managerService: String { inspectedService ?? selectedService }
    private var activeLibrarySummary = ""
    private func identity(for service:String)->String? {
        if let id=discoveredIDs[service],UUID(uuidString:id) != nil{return id}
        if let id=UUID(uuidString:service.components(separatedBy:" · ").last ?? ""){return id.uuidString}
        return knownTVs.first{$0["service"]==service || ($0["id"].map{NXPairing.legacyMatches(service,id:$0)} ?? false)}?["id"]
    }
    private func aliases(for service:String,id:String?)->[String] {
        knownTVs.filter{$0["service"]==service || (id != nil && $0["id"]?.lowercased()==id?.lowercased())}.flatMap{record->[String] in
            let saved=record["aliases"].flatMap{$0.data(using:.utf8)}.flatMap{try? JSONDecoder().decode([String].self,from:$0)} ?? []
            return saved+[record["service"] ?? ""]
        }
    }
    private func updateConnectionState(){
        defer { updateManager() }
        let service=managerService
        let online=endpoints.contains{name($0)==service}
        if connectingService==service && !service.isEmpty{connectionLabel.stringValue="Connecting…";connectionLabel.textColor = .systemOrange}
        else if connectedService==service && channel != nil{connectionLabel.stringValue="Connected";connectionLabel.textColor = .systemGreen}
        else if permissionBlocked{connectionLabel.stringValue="Local Network blocked";connectionLabel.textColor = .systemOrange}
        else if repairServices.contains(service){connectionLabel.stringValue="Authentication needs attention";connectionLabel.textColor = .systemOrange}
        else if pairedServices.contains(service) || (!registryLoaded && !service.isEmpty){connectionLabel.stringValue=online ? "Paired · Disconnected":"Paired · Offline";connectionLabel.textColor = .secondaryLabelColor}
        else{connectionLabel.stringValue="Not Paired";connectionLabel.textColor = .secondaryLabelColor}
    }
    private func autoConnectSelected(){
        let service=selectedService
        guard !pairingSession.blocked,pairingSheet == nil,retryAllowed,!permissionBlocked,!busy,channel==nil,connectingService==nil,code.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,pairedServices.contains(service),endpoints.contains(where:{name($0)==service}),!attemptedServices.contains(service) else{return}
        attemptedServices.insert(service);connect()
    }
    private let tvName=NSTextField()
    private var tvNames=UserDefaults.standard.dictionary(forKey:"NXTVFriendlyNames") as? [String:String] ?? [:]
    private func nameKey(_ service:String)->String{identity(for:service)?.lowercased() ?? service.components(separatedBy:" · ").last ?? service}
    private func displayName(_ service:String)->String{tvNames[nameKey(service)] ?? identity(for:service).flatMap{tvNames[String($0.suffix(8)).uppercased()]} ?? discoveredNames[service] ?? service.components(separatedBy:" · ").first ?? service}
    private let consoles=NSPopUpButton(), selectionCount=NSTextField(labelWithString:"0 games selected")
    private var checked=Set<NSManagedObjectID>()
    private var libraryFilters: NSStackView?
    private enum LibraryPage { case television, addGames, cores }
    private var libraryPage: LibraryPage = .television
    private var canDeleteGames = false
    private lazy var addGamesButton = button("Add Games to Apple TV…", #selector(showAddGames))
    private lazy var backToTVButton = button("‹ Apple TV Library", #selector(returnToTV))
    private lazy var coresButton = button("Cores & BIOS", #selector(showCores))
    private lazy var refreshTVButton = button("Refresh TV Library", #selector(refreshInventory))
    private lazy var deleteGamesButton = button("Delete Games…", #selector(deleteTVGames))
    private var copyTask: Task<Void, Never>?
    private var copySummary = ""
    private var skippedGames: [(title: String, filename: String, reason: String)] = []
    private lazy var skippedButton = button("Skipped Games…", #selector(showSkippedGames))
    private var copyReport = ""

    @objc private func showSkippedGames() {
        guard !skippedGames.isEmpty, let window = libraryWindow, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Skipped Games"
        alert.informativeText = copyReport
        alert.addButton(withTitle: "Done")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 240))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.contentView.bounds)
        text.isEditable = false
        text.isSelectable = true
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.string = skippedGames.map { "\($0.title) · \($0.filename)\n\($0.reason)" }.joined(separator: "\n\n")
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.beginSheetModal(for: window)
    }

    private lazy var cancelCopyButton = button("Cancel Copy", #selector(cancelGameCopy))
    private let sendButton=NSButton(title:"Send Selected Games",target:nil,action:nil)
    private let artworkButton=NSButton(title:"Update Artwork",target:nil,action:nil)
    private var artworkRefreshSummary=""
    private lazy var missingOnly = NSButton(checkboxWithTitle: "Only games missing from Apple TV", target: self, action: #selector(missingFilterChanged))
    private var inventoryCheck: Task<Void, Never>?
    private let forceSend=NSButton(checkboxWithTitle:"Force Send",target:nil,action:nil)
    private var verifiedGames=[NSManagedObjectID:(fingerprint:String,sha:String)]()
    private var selectionCheck: Task<Void, Never>?
    private func cancelSelectionCheck() {
        selectionCheck?.cancel()
        selectionCheck = nil
    }
    private let coreToggleButton=NSButton(title:"Enable Core",target:nil,action:nil)
    private let selectAllButton=NSButton(title:"Select All Shown",target:nil,action:nil)
    private let clearSelectionButton=NSButton(title:"Clear Selection",target:nil,action:nil)
    private let inventoryNote=NSTextField(labelWithString:"Connect to an Apple TV to see its games.")
    private var knownTVs=UserDefaults.standard.array(forKey:"NXPairedTVs") as? [[String:String]] ?? []
    private var remoteIDs = Set<String>()
    private var remoteGames: [[String: Any]] = [] {
        didSet { remoteIDs = Set(remoteGames.compactMap { $0["id"] as? String }) }
    }
    private var shownRemote: [[String: Any]] = []
    private var coreMode:Bool{libraryPage == .cores}
    private lazy var biosOnly = NSButton(
        checkboxWithTitle: "Only BIOS missing from Apple TV", target: self, action: #selector(filterCores))
    private var shownCores: [[String: Any]] = []
    private var coresLoaded = false
    private var gameColumnWidths: [String: CGFloat] = [:]
    private var selectedCoreRow: [String: Any]? {
        coreMode && shownCores.indices.contains(table.selectedRow) ? shownCores[table.selectedRow] : nil
    }
    private var coreRows:[[String:Any]]=[]
    private var remoteMode:Bool{libraryPage == .television}
    private var consoleNames:[String]=[]
    private var shownWindow:NSWindow?
    private var browser: NWBrowser?, endpoints: [NWEndpoint] = []
    private var channel: NXDeviceChannel? {
        didSet {
            supportsArcadeLookup = false
            supportsGameErrors = false
            arcadeAnswers.removeAll()
        }
    }
    private var supportsArcadeLookup = false
    private var supportsGameErrors = false
    private var arcadeAnswers: [String: Bool] = [:]
    #if !TV_MANAGER_TEST
    private var games:[OEDBRom]=[], filtered:[OEDBRom]=[]
    #endif
    private var busy=false, deviceID=""
    private var savesWindow:NSWindow?
    private let savesTable=NSTableView(),saveDetails=NSTextField(wrappingLabelWithString:"Select a save to see its details."),saveImage=NSImageView()
    private let saveTransfer=NSButton(title:"Select a Save",target:nil,action:nil)
    private var saveRows:[[String:Any]]=[]
    private var allSaveRows: [[String: Any]] = []
    private let saveScope = NSSegmentedControl(labels: ["On Apple TV", "On This Mac"], trackingMode: .selectOne, target: nil, action: nil)
    private let firstPairing = NSTextField(labelWithString: "Pair your first Apple TV")
    private let television = NXTVScreen()
    private let firstScreen = NXTVScreen()
    private let noResults = NSTextField(labelWithString: "No matching games")
    private var selectedTVGames: Set<String> {
        guard remoteMode else { return [] }
        return Set(table.selectedRowIndexes.compactMap { row in
            shownRemote.indices.contains(row) ? shownRemote[row]["id"] as? String : nil
        })
    }
    #if !TV_MANAGER_TEST
    private var saveObjects:[String:OEDBSaveState]=[:]
    private var saveROMs:[String:OEDBRom]=[:]
    #endif
    private let saveProgress=NSProgressIndicator()
    private let savesStatus=NSTextField(wrappingLabelWithString:"Connect to your Apple TV, then refresh saves.")
    private lazy var cancelSaveButton = button("Cancel Transfer", #selector(cancelSaveTransfer))
    private var saveCancelled=false
    init(){
        super.init(window:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(applicationActivated),name:NSApplication.didBecomeActiveNotification,object:nil)
    }

    // Installing the application menu must never require Keychain access.
    private var registryLoaded = false
    private func restoreTVs() throws {
        guard !registryLoaded else { return }
        // The local index contains only device names and IDs. Access the old
        // Keychain registry only for recovery after a preferences reset.
        if UserDefaults.standard.object(forKey: "NXPairedTVs") == nil {
            let saved = try NXDeviceLink.loadCredential(NXPairing.registryAccount)
            knownTVs = NXPairing.registry(knownTVs, saved: saved)
            if knownTVs.isEmpty, let service = UserDefaults.standard.string(forKey: "NXLastSelectedTV"),
               let id = UUID(uuidString: service.components(separatedBy: " · ").last ?? "")?.uuidString,
               let account = NXPairing.canonical(id), try pairingSession.key(account) != nil {
                knownTVs = [["id": id, "service": service]]
            }
        }
        registryLoaded = true
        persistTVs()
    }
    private func persistTVs(backup: Bool = false) {
        guard registryLoaded else { return }
        UserDefaults.standard.set(knownTVs, forKey: "NXPairedTVs")
        // Never rewrite the Keychain registry during discovery or reconnect.
        guard backup else { return }
        do { try NXDeviceLink.store(JSONEncoder().encode(knownTVs), account: NXPairing.registryAccount) }
        catch { status.stringValue = "Could not back up the device list in Keychain." }
    }
    @objc private func applicationActivated(){
        guard registryLoaded, shownWindow?.isVisible==true else{return}
        if channel==nil && retryAllowed && pairingSheet == nil{retryCount=0;attemptedServices.removeAll();discover()}
        refreshDiagnostics()
    }
    private func monitorNetwork(){
        guard pathMonitor==nil else{return}
        let monitor=NWPathMonitor();pathMonitor=monitor
        monitor.pathUpdateHandler={ [weak self] path in Task{@MainActor in
            guard let self else{return};let wasReady=self.networkReady;self.networkReady=path.status == .satisfied
            if !self.networkReady{self.networkStatus.stringValue="Mac network is unavailable. Connect Wi-Fi or Ethernet."}
            else if !wasReady{self.retryCount=0;self.attemptedServices.removeAll();if self.shownWindow?.isVisible==true{self.discover()}}
            self.refreshDiagnostics()
        }};monitor.start(queue:DispatchQueue(label:"nx.tv.network-health"))
    }
    private func scheduleReconnect(){
        guard !pairingSession.blocked,pairingSheet == nil,shownWindow?.isVisible==true,retryAllowed,retryCount<3,!permissionBlocked,!repairServices.contains(selectedService),channel==nil,!selectedService.isEmpty else{return}
        retryCount+=1;let service=selectedService,delay=UInt64([2,5,10][retryCount-1])
        reconnectTask?.cancel();reconnectTask=Task{[weak self] in
            try? await Task.sleep(nanoseconds:delay*1_000_000_000)
            guard !Task.isCancelled,let self,self.shownWindow?.isVisible==true,self.selectedService==service,self.channel==nil else{return}
            self.attemptedServices.remove(service);self.discover()
        }
    }
    @objc private func openLocalNetworkSettings(){
        if !NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_LocalNetwork")!){NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/System Settings.app"))}
    }
    @objc private func openFirewallSettings(){
        NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.Network-Settings.extension?Firewall")!)
    }
    @objc private func checkConnection(){
        if diagnosticsWindow==nil {
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:540),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            w.title="Apple TV Connection Check";w.isReleasedWhenClosed=false;w.center();diagnosticsWindow=w
            let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=18;stack.edgeInsets=NSEdgeInsets(top:24,left:24,bottom:24,right:24)
            diagnosticsText.font = .systemFont(ofSize:15);diagnosticsText.setContentCompressionResistancePriority(.required,for:.vertical)
            stack.addArrangedSubview(diagnosticsText)
            stack.addArrangedSubview(NSStackView(views:[button("Local Network Settings…",#selector(openLocalNetworkSettings)),button("Firewall Settings…",#selector(openFirewallSettings)),button("Retry Connection",#selector(refreshDevices))]))
            w.contentView=stack;diagnosticsText.widthAnchor.constraint(equalTo:stack.widthAnchor,constant:-48).isActive=true
        }
        diagnosticsWindow?.nxCenteredTitle("Check Connection · " + deviceTitle(selectedService))
        refreshDiagnostics();diagnosticsWindow?.makeKeyAndOrderFront(nil);retryCount=0;retryAllowed=true;discover()
        Task{[weak self] in
            let result=await Task.detached{() -> String in
                let process=Process(),pipe=Pipe();process.executableURL=URL(fileURLWithPath:"/usr/libexec/ApplicationFirewall/socketfilterfw");process.arguments=["--getglobalstate"];process.standardOutput=pipe;process.standardError=pipe
                do{try process.run();let data=pipe.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit();return String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? "State unavailable"}catch{return "State unavailable"}
            }.value
            self?.firewallStatus=result+" Incoming firewall rules normally do not affect the Mac's outbound library connection."
            self?.refreshDiagnostics()
        }
    }
    private func refreshDiagnostics(){
        let paired = pairedServices.contains(selectedService)
        let text="Mac network: \(networkReady ? "Available":"Unavailable or still checking")\nLocal Network permission: \(permissionBlocked ? "Blocked — allow OpenEmu-NX in Local Network Settings":"No denial reported; discovery/connection confirms access")\nDiscovery: \(discoveryStatus)\nSaved pairing: \(paired ? "Saved on this Mac":"No saved pairing for the selected TV")\nConnection: \(connectionLabel.stringValue)\nTV service: \(tvHealth)\nFirewall: \(firewallStatus)\n\n\(lastConnectionError)\n\nKeep the Apple TV awake with OpenEmu-NX open. On the TV, Settings → Your Mac Library → Check Connection shows its network and library-service status. tvOS has no Local Network permission switch.\n\nThe Mac connects outward to the TV. Do not disable your firewall; if network filtering is suspected, review its rules. Guest Wi-Fi or client isolation can block this connection."
        diagnosticsText.stringValue=text
    }

    required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    #if !TV_MANAGER_TEST
    func installMenu(){
        guard let menu=NSApp.mainMenu?.items.first?.submenu,
              let settingsIndex=menu.items.firstIndex(where:{$0.action == #selector(AppDelegate.showPreferencesWindow(_:))}),
              !menu.items.contains(where:{$0.action == #selector(showManager)}) else{return}
        let item=NSMenuItem(title:"Manage Apple TVs…",action:#selector(showManager),keyEquivalent:"")
        item.target=self
        item.image=NSImage(systemSymbolName:"appletv",accessibilityDescription:"Manage Apple TV")
        menu.insertItem(item,at:settingsIndex+1)
    }
    #endif
    @objc func showManager(){
        if shownWindow==nil{makeWindow()}
        shownWindow?.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
        do {
            if !registryLoaded { pairingSession.retry() }
            try restoreTVs()
            lastConnectionError = ""
        } catch {
            lastConnectionError = error.localizedDescription
            updateManager()
            return
        }
        retryCount=0;retryAllowed=true;attemptedServices.removeAll();monitorNetwork();discover()
    }
    private func button(_ name: String, _ action: Selector) -> NSButton {
        #if !TV_MANAGER_TEST
        if [#selector(toggleConnection), #selector(checkConnection), #selector(renameDevice), #selector(unpair), #selector(addTV), #selector(showLibrary), #selector(showSaves),
            #selector(showBackups), #selector(backup), #selector(pairSelected)].contains(action) {
            let control = NXDesignButton(title: name, target: self, action: action)
            control.primary = [#selector(addTV), #selector(backup), #selector(pairSelected)].contains(action)
            control.font = .systemFont(ofSize: 15, weight: .medium)
            return control
        }
        #endif
        return NSButton(title: name, target: self, action: action)
    }
    private var libraryWindow: NSWindow?
    private var backupsWindow: NSWindow?
    private let backupList = NSStackView()
    private let backupHeading = NSTextField(labelWithString: "Save backups on this Mac")
    private let backupStatus = NSTextField(wrappingLabelWithString: "")
    private let nearby = NSPopUpButton()
    private let pairingMessage = NSTextField(wrappingLabelWithString: "")
    private var pairingSheet: NSWindow?
    private var pendingName: String?
    private let deviceHeading = NSTextField(labelWithString: "")
    private let deviceIdentifier = NSTextField(labelWithString: "")
    private let librarySummary = NSTextField(labelWithString: "")
    private let backupSummary = NSTextField(labelWithString: "")
    private let latestSummary = NSTextField(labelWithString: "")
    private lazy var renameButton = button("Rename…", #selector(renameDevice))
    private lazy var checkButton = button("Check Connection…", #selector(checkConnection))
    private lazy var unpairButton = button("Unpair…", #selector(unpair))
    private lazy var connectButton = button("Connect", #selector(toggleConnection))
    private lazy var libraryButton = button("Library", #selector(showLibrary))
    private lazy var savesButton = button("Saves", #selector(showSaves))
    private lazy var backupsButton = button("Backups", #selector(showBackups))
    private lazy var backupNow = button("Back Up Now", #selector(backup))
    private lazy var pairButton = button("Pair and Connect", #selector(pairSelected))
    private lazy var addButton = button("Add Apple TV…", #selector(addTV))
    private let managerSpinner = NSProgressIndicator()
    private var activity: String?
    private func showActivity(_ text: String, fraction: Double? = nil) {
        activity = text
        status.stringValue = text
        if inspectedService == nil { managerMessage.stringValue = text; managerMessage.toolTip = text }
        managerSpinner.isHidden = inspectedService != nil
        managerSpinner.startAnimation(nil)
        if let fraction {
            progress.stopAnimation(nil)
            progress.isIndeterminate = false
            progress.doubleValue = fraction
        } else if !progress.isIndeterminate {
            progress.isIndeterminate = true
            progress.startAnimation(nil)
        }
    }
    private func finishActivity() {
        guard activity != nil else { return }
        activity = nil
        managerSpinner.stopAnimation(nil)
        managerSpinner.isHidden = true
        progress.stopAnimation(nil)
        progress.isIndeterminate = false
    }
    private let managerMessage = NSTextField(wrappingLabelWithString: "")
    private let pairedPanel = NSStackView()

    private func stack(_ views: [NSView], vertical: Bool = false) -> NSStackView {
        let result = NSStackView(views: views)
        result.orientation = vertical ? .vertical : .horizontal
        result.alignment = vertical ? .leading : .centerY
        result.spacing = 12
        return result
    }

    private func install(_ stack: NSStackView, in panel: NSWindow) {
        guard let content = panel.contentView else { return }
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(srgbRed: 0.118, green: 0.118, blue: 0.145, alpha: 1)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor)
        ])
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    #if DEBUG && !TV_MANAGER_TEST
    func captureManager(in directory: URL) throws {
        // Exercise the real pre-discovery window without pairing, backing up or accessing credentials.
        guard shownWindow == nil else { return }
        makeWindow()
        guard let shownWindow else { throw CocoaError(.fileWriteUnknown) }
        try shownWindow.writeReviewImage("apple-tv", in: directory)
        // Traverse the actual list before Bonjour starts. No credentials, network
        // activity or selection defaults are needed to inspect local metadata.
        let original = selectedService
        if let other = orderedServices().first(where: { $0 != original }) {
            defer { try? devices.selectForReview(original) }
            try devices.selectForReview(other)
            guard selectedService == other, deviceID == identity(for: other),
                  selectedBackupRoot?.lastPathComponent == deviceID,
                  deviceIdentifier.stringValue.hasSuffix(String(deviceID.suffix(8)).uppercased()) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try shownWindow.writeReviewImage("apple-tv-second", in: directory)
            guard deviceIdentifier.bounds.width >= deviceIdentifier.intrinsicContentSize.width,
                  deviceHeading.bounds.width >= 380 else { throw CocoaError(.fileWriteUnknown) }
        }
    }
    #endif

    private func makeWindow() {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 486),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        panel.nxCenteredTitle("Manage Apple TV Connections")
        panel.isReleasedWhenClosed = false
        panel.center()
        window = panel
        shownWindow = panel
        guard let content = panel.contentView else { return }
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = NSColor(srgbRed: 0.105, green: 0.105, blue: 0.13, alpha: 1)
        let sidebar = NSView()
        sidebar.wantsLayer = true
        sidebar.layer?.backgroundColor = NSColor(srgbRed: 0.14, green: 0.14, blue: 0.17, alpha: 1).cgColor
        let heading = NSTextField(labelWithString: "Apple TVs")
        heading.font = .boldSystemFont(ofSize: 20)
        let list = devices.makeSidebar()
        devices.onSelection = { [weak self] service in self?.selectDevice(service) }
        addButton.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: nil)
        addButton.imagePosition = .imageLeading
        let detail = NSView()
        for child in [sidebar, detail] {
            child.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(child)
        }
        for child in [heading, list, addButton] as [NSView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(child)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 270),
            heading.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 22),
            heading.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 24),
            list.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 14),
            list.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 6),
            list.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -6),
            list.bottomAnchor.constraint(equalTo: addButton.topAnchor, constant: -12),
            addButton.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            addButton.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -16),
            addButton.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -20),
            detail.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 30),
            detail.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -30),
            detail.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
            detail.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        ])
        deviceHeading.font = .boldSystemFont(ofSize: 23)
        deviceHeading.lineBreakMode = .byTruncatingTail
        deviceIdentifier.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        deviceIdentifier.isSelectable = true
        deviceIdentifier.textColor = .secondaryLabelColor
        connectionLabel.font = .systemFont(ofSize: 14, weight: .medium)
        let info = stack([deviceHeading, connectionLabel, deviceIdentifier], vertical: true)
        info.spacing = 8
        for field in [deviceHeading, connectionLabel, deviceIdentifier] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.widthAnchor.constraint(equalTo: info.widthAnchor).isActive = true
        }
        television.widthAnchor.constraint(equalToConstant: 156).isActive = true
        let deviceRow = stack([info, television])
        deviceRow.distribution = .fill
        // Reserve only the illustration width and row spacing. Compressed
        // labels otherwise let AppKit leave the rest of the row unused.
        info.widthAnchor.constraint(equalTo: deviceRow.widthAnchor, constant: -168).isActive = true
        let actions = stack([connectButton, checkButton, NSView(), renameButton, unpairButton])
        let shortcuts = stack([libraryButton, savesButton, backupsButton])
        shortcuts.distribution = .fillEqually
        for (control, symbol) in [(libraryButton, "books.vertical"), (savesButton, "square.and.arrow.down"),
                                  (backupsButton, "clock.arrow.circlepath")] {
            control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            control.imagePosition = .imageLeading
            control.heightAnchor.constraint(equalToConstant: 46).isActive = true
        }
        func dataRow(_ title: String, _ value: NSTextField) -> NSStackView {
            let caption = NSTextField(labelWithString: title)
            caption.textColor = .secondaryLabelColor
            caption.widthAnchor.constraint(equalToConstant: 144).isActive = true
            value.font = .systemFont(ofSize: 14, weight: .medium)
            value.lineBreakMode = .byTruncatingTail
            return stack([caption, value])
        }
        let rule = NSBox()
        rule.boxType = .separator
        pairedPanel.orientation = .vertical
        pairedPanel.alignment = .leading
        pairedPanel.spacing = 16
        for row in [deviceRow, actions, rule, dataRow("Game library", librarySummary),
                    dataRow("Local backups", backupSummary), dataRow("Latest backup", latestSummary), shortcuts] as [NSView] {
            pairedPanel.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: pairedPanel.widthAnchor).isActive = true
        }
        firstPairing.font = .boldSystemFont(ofSize: 20)
        firstPairing.alignment = .center
        firstScreen.connected = true
        managerMessage.maximumNumberOfLines = 3
        managerMessage.preferredMaxLayoutWidth = 570
        managerMessage.textColor = .secondaryLabelColor
        managerSpinner.style = .spinning
        managerSpinner.controlSize = .small
        managerSpinner.isHidden = true
        managerSpinner.setContentHuggingPriority(.required, for: .horizontal)
        managerMessage.setContentHuggingPriority(.defaultLow, for: .horizontal)
        managerMessage.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let feedback = stack([managerSpinner, managerMessage])
        // Reserve room for three lines without stretching the label away from the spinner.
        feedback.heightAnchor.constraint(equalToConstant: 54).isActive = true
        let root = stack([pairedPanel, firstScreen, firstPairing, feedback], vertical: true)
        root.spacing = 20
        root.translatesAutoresizingMaskIntoConstraints = false
        detail.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
            root.centerYAnchor.constraint(equalTo: detail.centerYAnchor)
        ])
        for row in root.arrangedSubviews { row.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true }
        code.delegate = self
        code.placeholderString = "ABC-DEF"
        code.font = .monospacedSystemFont(ofSize: 21, weight: .semibold)
        code.alignment = .center
        code.controlSize = .large
        code.setAccessibilityLabel("Six-letter pairing code")
        tvName.placeholderString = "Name on this Mac (optional)"
        tvName.setAccessibilityLabel("Apple TV name")
        nearby.target = self
        nearby.action = #selector(nearbyChanged)
        nearby.setAccessibilityLabel("Nearby Apple TVs")
        makeLibraryWindow()
        rebuildConnections()
    }

    private func updateManager() {
        guard shownWindow != nil else { return }
        let empty = managerService.isEmpty
        pairedPanel.isHidden = empty
        firstPairing.isHidden = !empty
        firstScreen.isHidden = !empty
        let showingActive = inspectedService == nil
        television.connected = showingActive && channel != nil
        if showingActive { librarySummary.stringValue = activeLibrarySummary }
        saveScope.isEnabled = !busy
        if busy { saveTransfer.isEnabled = false }
        refreshRows()
        deviceHeading.stringValue = displayName(managerService)
        deviceHeading.toolTip = deviceTitle(managerService)
        deviceIdentifier.stringValue = "Device ID  " + String((identity(for: managerService) ?? "").suffix(8)).uppercased()
        deviceIdentifier.toolTip = identity(for: managerService)
        addButton.title = "Add Apple TV…"
        managerMessage.alignment = empty ? .center : .left
        addButton.isEnabled = !busy
        for action in [checkButton, renameButton, unpairButton] { action.isEnabled = !busy && !empty }
        if let inspectedService { unpairButton.isEnabled = offlineCopyPeer(inspectedService) != nil }
        devices.isEnabled = !busy || copyTask != nil
        connectButton.title = !showingActive || channel == nil ? "Connect" : "Disconnect"
        #if !TV_MANAGER_TEST
        (connectButton as? NXDesignButton)?.primary = channel == nil
        #endif
        connectButton.isEnabled = !busy
        libraryButton.isEnabled = showingActive && channel != nil && (!busy || copyTask != nil)
        savesButton.isEnabled = channel != nil && !busy
        backupNow.isEnabled = channel != nil && !busy
        backupsButton.isEnabled = !busy
        if !showingActive {
            managerMessage.stringValue = "Copying games to \(deviceTitle(selectedService)). Select that Apple TV to view or cancel the copy."
        } else if let activity {
            managerMessage.stringValue = activity
        } else if !registryLoaded && !lastConnectionError.isEmpty {
            managerMessage.stringValue = lastConnectionError
            addButton.title = "Retry Keychain Access"
            pairedPanel.isHidden = true
            firstScreen.isHidden = false
            firstPairing.isHidden = true
        } else if empty {
            addButton.title = "Add Apple TV…"
            managerMessage.stringValue = "Open OpenEmu-NX on your Apple TV and connect both devices to the same network."
        } else if !lastConnectionError.isEmpty {
            managerMessage.stringValue = lastConnectionError
        } else if permissionBlocked {
            managerMessage.stringValue = "Allow Local Network access in System Settings to find this Apple TV."
        } else if channel == nil && !endpoints.contains(where: { name($0) == selectedService }) {
            managerMessage.stringValue = "Open OpenEmu-NX on this Apple TV and connect it to the same network. Local backups are available offline."
        } else {
            managerMessage.stringValue = ""
        }
        managerSpinner.isHidden = !showingActive || activity == nil
        managerMessage.isHidden = false
        managerMessage.toolTip = managerMessage.stringValue
        pairButton.isEnabled = !busy && nearby.selectedItem?.representedObject != nil && NXDeviceLink.pairingCode(code.stringValue).filter { $0 != "-" }.count == 6
        nearby.isEnabled = !busy
        code.isEnabled = !busy
        tvName.isEnabled = !busy
    }

    @objc private func toggleConnection() {
        guard !busy else { return }
        if channel != nil { disconnect(); return }
        pairingSession.retry()
        if !pairedServices.contains(selectedService) || repairServices.contains(selectedService) {
            addTV()
        } else if endpoints.contains(where: { name($0) == selectedService }) {
            connect()
        } else {
            refreshDevices()
            checkConnection()
        }
    }

    @objc private func renameDevice() {
        guard !busy, !selectedService.isEmpty else { return }
        let service = selectedService
        let dialog = NSAlert()
        dialog.messageText = "Rename " + deviceTitle(service)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
        field.stringValue = displayName(service)
        dialog.accessoryView = field
        dialog.window.initialFirstResponder = field
        dialog.addButton(withTitle: "Save Name")
        dialog.addButton(withTitle: "Cancel")
        while dialog.runModal() == .alertFirstButtonReturn {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard validName(value, for: service) else {
                dialog.informativeText = "Enter a unique name of 1–80 characters."
                continue
            }
            tvNames[nameKey(service)] = value
            UserDefaults.standard.set(tvNames, forKey: "NXTVFriendlyNames")
            rebuildConnections()
            return
        }
    }

    private func validName(_ value: String, for service: String) -> Bool {
        !value.isEmpty && value.count <= 80 && !knownTVs.compactMap({ $0["service"] }).contains {
            nameKey($0) != nameKey(service) && displayName($0).localizedCaseInsensitiveCompare(value) == .orderedSame
        }
    }

    @objc private func addTV() {
        guard registryLoaded else { showManager(); return }
        guard !busy, let panel = shownWindow, pairingSheet == nil else { return }
        reconnectTask?.cancel()
        let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 525, height: 354),
                             styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "Add Apple TV"
        pairingSheet = sheet
        let instructions = NSTextField(wrappingLabelWithString: "On your Apple TV, open OpenEmu-NX and choose Settings → Pair Mac. Enter the six letters shown on the TV.")
        let actions = stack([button("Search Again", #selector(searchAgain)), NSView(),
                             button("Cancel", #selector(cancelPairing)), pairButton])
        pairButton.keyEquivalent = "\r"
        pairingMessage.maximumNumberOfLines = 3
        let form = stack([instructions, nearby, tvName, code, pairingMessage, actions], vertical: true)
        install(form, in: sheet)
        panel.beginSheet(sheet)
        nearby.removeAllItems()
        nearbyChanged()
        searchAgain()
    }

    @objc private func searchAgain() {
        guard !busy else { return }
        pairingMessage.stringValue = "Looking for nearby Apple TVs…"
        discover()
    }

    @objc private func nearbyChanged() {
        tvName.stringValue = ""
        code.stringValue = ""
        pendingName = nil
        updateManager()
    }

    private func refreshNearby() {
        guard pairingSheet != nil, !busy else { return }
        let previous = nearby.selectedItem?.representedObject as? String
        nearby.removeAllItems()
        var seen = Set<String>()
        for service in endpoints.map({ name($0) }) where seen.insert(nameKey(service)).inserted {
            if pairedServices.contains(service) && !repairServices.contains(service) { continue }
            let item = NSMenuItem(title: displayName(service), action: nil, keyEquivalent: "")
            item.representedObject = service
            nearby.menu?.addItem(item)
            if service == previous { nearby.select(item) }
        }
        if nearby.numberOfItems == 0 {
            nearby.addItem(withTitle: "No new Apple TVs found")
            pairingMessage.stringValue = permissionBlocked ? networkStatus.stringValue : "Keep Pair Mac open on the same local network."
        } else {
            if nearby.indexOfSelectedItem < 0 { nearby.selectItem(at: 0) }
            pairingMessage.stringValue = "Choose a nearby Apple TV."
        }
        if previous != (nearby.selectedItem?.representedObject as? String) { nearbyChanged() }
        updateManager()
    }

    @objc private func cancelPairing() {
        if busy {
            guard connectingService != nil else { return }
            disconnect()
        }
        if let sheet = pairingSheet { shownWindow?.endSheet(sheet) }
        pairingSheet = nil
        nearbyChanged()
    }

    @objc private func pairSelected() {
        pairingSession.retry()
        guard !busy, let service = nearby.selectedItem?.representedObject as? String else { return }
        let alias = tvName.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = alias.isEmpty ? displayName(service) : alias
        guard validName(value, for: service) else {
            pairingMessage.stringValue = "Choose a unique name of 1–80 characters."
            return
        }
        guard NXDeviceLink.pairingCode(code.stringValue).replacingOccurrences(of: "-", with: "").count == 6 else {
            pairingMessage.stringValue = "Enter the six letters shown on your Apple TV."
            return
        }
        disconnect()
        pendingName = value
        pairingMessage.stringValue = "Pairing with \(value)…"
        connect()
    }

    @objc private func showLibrary() {
        if copyTask != nil { libraryWindow?.makeKeyAndOrderFront(nil); return }
        guard channel != nil, !busy else { return }
        showPage(.television)
        libraryWindow?.makeKeyAndOrderFront(nil)
        reloadGames()
        refreshInventory()
    }

    private var selectedBackupRoot: URL? {
        guard let id = identity(for: managerService), UUID(uuidString: id) != nil else { return nil }
        return URL.oeApplicationSupportDirectory.appendingPathComponent("Apple TV Backups").appendingPathComponent(id)
    }

    @objc private func showBackups() {
        if backupsWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 630, height: 410),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.center()
            panel.isReleasedWhenClosed = false
            backupsWindow = panel
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.heightAnchor.constraint(equalToConstant: 212).isActive = true
            backupHeading.font = .boldSystemFont(ofSize: 19)
            backupList.orientation = .vertical
            backupList.alignment = .leading
            backupList.spacing = 10
            backupList.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            let document = NXTVBackupDocument()
            document.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = document
            document.addSubview(backupList)
            backupList.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                backupList.leadingAnchor.constraint(equalTo: document.leadingAnchor),
                backupList.trailingAnchor.constraint(equalTo: document.trailingAnchor),
                backupList.topAnchor.constraint(equalTo: document.topAnchor),
                backupList.bottomAnchor.constraint(equalTo: document.bottomAnchor)
            ])
            let actions = stack([button("Show in Finder", #selector(reveal)), NSView(),
                                 button("Done", #selector(closeDetail(_:))), backupNow])
            install(stack([backupHeading, backupStatus, scroll, actions], vertical: true), in: panel)
        }
        backupsWindow?.nxCenteredTitle("Backups · " + deviceTitle(selectedService))
        backupStatus.stringValue = channel == nil ? "Connect to back up this TV’s saves." : "Only new or changed saves are copied."
        refreshBackups()
        backupsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func closeDetail(_ sender: NSButton) { sender.window?.orderOut(nil) }

    private final class NXTVBackupDocument: NSView {
        override var isFlipped: Bool { true }
    }

    @objc private func toggleSnapshot(_ sender: NSButton) {
        guard let group = backupList.arrangedSubviews.compactMap({ $0 as? NSStackView }).first(where: { sender.isDescendant(of: $0) }), let details = group.arrangedSubviews.last else { return }
        details.isHidden = sender.state != .on
    }

    private func refreshBackups() {
        for row in backupList.arrangedSubviews {
            backupList.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        if let folder = selectedBackupRoot?.appendingPathComponent("Snapshots"),
           let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) {
            for url in entries.sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
                guard let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      let data = try? Data(contentsOf: url.appendingPathComponent("manifest.json")),
                      let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let files = manifest["files"] as? [[String: Any]] else { continue }
                let title = date.formatted(date: .abbreviated, time: .shortened) + "   ·   \(files.count) save files"
                let disclosure = NSButton(title: title, target: self, action: #selector(toggleSnapshot(_:)))
                disclosure.setButtonType(.onOff)
                disclosure.bezelStyle = .disclosure
                disclosure.imagePosition = .imageOnly
                disclosure.setAccessibilityLabel(title)
                let names = files.compactMap { file in file["path"] as? String ?? file["name"] as? String }
                let details = NSTextField(wrappingLabelWithString: names.joined(separator: "\n"))
                details.preferredMaxLayoutWidth = 510
                details.isSelectable = true
                details.isHidden = true
                let row = stack([disclosure, NSTextField(labelWithString: title), NSView()])
                let group = stack([row, details], vertical: true)
                backupList.addArrangedSubview(group)
            }
        }
        if backupList.arrangedSubviews.isEmpty {
            backupList.addArrangedSubview(NSTextField(labelWithString: "No backups for this Apple TV yet."))
        }
    }

    private func makeLibraryWindow(){
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:960,height:570),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        w.title="Library";w.minSize=NSSize(width:820,height:480);w.isReleasedWhenClosed=false;w.center();libraryWindow=w
        w.appearance = NSAppearance(named: .darkAqua)
        guard let content=w.contentView else{return}
        addGamesButton.controlSize = .large
        deleteGamesButton.hasDestructiveAction = true
        search.setAccessibilityLabel("Search games")
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        func vertical(_ views:[NSView])->NSStackView{let stack=NSStackView(views:views);stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=12;stack.translatesAutoresizingMaskIntoConstraints=false;return stack}
        coreToggleButton.target=self;coreToggleButton.action=#selector(toggleCore)
        selectAllButton.target=self;selectAllButton.action=#selector(selectShown)
        clearSelectionButton.target=self;clearSelectionButton.action=#selector(clearSelection)
        consoles.target=self;consoles.action=#selector(consoleChanged)
        search.placeholderString="Search games in this console";search.delegate=self
        let filters = NSStackView(views:[NSTextField(labelWithString:"Console"),consoles,search])
        libraryFilters = filters
        let header=vertical([
            NSStackView(views: [backToTVButton, addGamesButton, coresButton, refreshTVButton, missingOnly, biosOnly]),
            filters,
            NSStackView(views:[selectAllButton,clearSelectionButton,selectionCount]),inventoryNote])
        content.addSubview(header)
        let check=NSTableColumn(identifier:NSUserInterfaceItemIdentifier("send"));check.title="Select";check.width=70;check.minWidth=70;check.maxWidth=70
        let cell=NSButtonCell();cell.setButtonType(.switch);cell.title="";check.dataCell=cell;check.isEditable=true;table.addTableColumn(check)
        for (id, title, width) in [
            ("game", "Game", 460.0), ("console", "Console", 190.0), ("bios", "BIOS", 250.0), ("support", "TV Support", 150.0),
        ] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title
            column.width = width
            let text=NXTVLibraryTextCell(textCell:"");text.font = .systemFont(ofSize:13);text.textColor = .labelColor;text.lineBreakMode = .byTruncatingTail;text.wraps=false
            column.dataCell=text;table.addTableColumn(column)}
        table.dataSource=self;table.delegate=self;table.allowsMultipleSelection=true;table.rowHeight=36;table.intercellSpacing=NSSize(width:8,height:2)
        let scroll=NSScrollView();scroll.documentView=table;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;scroll.translatesAutoresizingMaskIntoConstraints=false;content.addSubview(scroll)
        noResults.translatesAutoresizingMaskIntoConstraints = false
        noResults.textColor = .secondaryLabelColor
        content.addSubview(noResults)
        noResults.centerXAnchor.constraint(equalTo: scroll.centerXAnchor).isActive = true
        noResults.centerYAnchor.constraint(equalTo: scroll.centerYAnchor).isActive = true
        sendButton.target=self;sendButton.action=#selector(sendGames);sendButton.bezelStyle = .rounded;sendButton.controlSize = .large;sendButton.keyEquivalent="\r"
        progress.isIndeterminate=false;progress.minValue=0;progress.maxValue=1
        artworkButton.target=self;artworkButton.action=#selector(sendSelectedArtwork)
        artworkButton.toolTip="Send the current Mac library covers for selected installed games, including mod labels, without resending their ROMs."
        forceSend.target=self;forceSend.action=#selector(forceSendChanged)
        forceSend.toolTip="Send again even when the same ROM is installed, including its current Mac artwork."
        cancelCopyButton.isHidden = true
        cancelCopyButton.keyEquivalent = "."
        cancelCopyButton.keyEquivalentModifierMask = .command
        skippedButton.isHidden = true
        let footer = vertical([
            progress, status,
            NSStackView(views: [
                button("Done", #selector(closeDetail(_:))), skippedButton, forceSend, coreToggleButton, artworkButton,
                deleteGamesButton, sendButton, cancelCopyButton,
            ]),
        ])
        content.addSubview(footer)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo:content.topAnchor,constant:20),header.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:20),header.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-20),
            scroll.topAnchor.constraint(equalTo:header.bottomAnchor,constant:14),scroll.leadingAnchor.constraint(equalTo:header.leadingAnchor),scroll.trailingAnchor.constraint(equalTo:header.trailingAnchor),scroll.bottomAnchor.constraint(equalTo:footer.topAnchor,constant:-16),scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:180),
            footer.leadingAnchor.constraint(equalTo:header.leadingAnchor),footer.trailingAnchor.constraint(equalTo:header.trailingAnchor),footer.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-20),progress.widthAnchor.constraint(equalTo:footer.widthAnchor),status.widthAnchor.constraint(equalTo:footer.widthAnchor)])
    }
    @objc private func showAddGames() {
        guard !busy else { return }
        reloadGames()
        showPage(.addGames)
        #if !TV_MANAGER_TEST
        if supportsArcadeLookup, let channel {
            run { [self] in try await queryArcadeSupport(games, on: channel) }
        }
        #endif
    }
    @objc private func returnToTV() { if !busy { showPage(.television) } }
    @objc private func showCores() { if !busy { showPage(.cores) } }

    private func showPage(_ page: LibraryPage) {
        if !coreMode && page == .cores {
            for column in table.tableColumns {
                gameColumnWidths[column.identifier.rawValue] = column.width
            }
        }
        let leavingCores = coreMode && page != .cores
        libraryPage = page
        inventoryNote.isHidden = coreMode
        if coreMode {
            biosOnly.state = .off
            coresLoaded = false
            coreRows.removeAll()
            shownCores.removeAll()
        }
        table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("support"))?.isHidden = remoteMode
        for column in table.tableColumns {
            let key = column.identifier.rawValue
            if leavingCores, let width = gameColumnWidths[key] { column.width = width }
            switch key {
            case "bios":
                column.isHidden = !coreMode
                column.minWidth = 250
                column.width = 250
            case "game" where coreMode: column.width = 125
            case "console" where coreMode: column.width = 150
            case "support" where coreMode: column.width = 120
            default: break
            }
        }
        missingOnly.state = .on
        table.usesSelectionCheckboxes = remoteMode
        let heading = coreMode ? "Cores & BIOS" : remoteMode ? "Library" : "Add Games to Apple TV"
        libraryWindow?.nxCenteredTitle(heading + " · " + deviceTitle(selectedService))
        search.stringValue = ""
        if consoles.numberOfItems > 0 { consoles.selectItem(at: 0) }
        status.stringValue = remoteMode ? "Select games with a click, Shift-click or Command-click." : ""
        progress.doubleValue = 0
        checked.removeAll()
        table.deselectAll(nil)
        forceSend.state = .off
        table.tableColumn(withIdentifier:NSUserInterfaceItemIdentifier("game"))?.title=coreMode ? "Core":"Game"
        table.tableColumn(withIdentifier:NSUserInterfaceItemIdentifier("support"))?.title=coreMode ? "Availability":"TV Support"
        table.tableColumn(withIdentifier:NSUserInterfaceItemIdentifier("send"))?.title=coreMode ? "Enabled":"Select"
        table.allowsMultipleSelection = !coreMode
        rebuildConsoles();filterGames();if coreMode{refreshCores()}
    }
    private func applyCoreInventory(_ rows:[[String:Any]]){
        coresLoaded = true
        coreRows=rows.sorted{a,b in
            let aa=a["available"] as? Bool ?? false,ba=b["available"] as? Bool ?? false
            if aa != ba{return aa};return (a["name"] as? String ?? "").localizedStandardCompare(b["name"] as? String ?? "") == .orderedAscending
        }
        filterCores()
    }

    @objc private func filterCores() {
        let selectedID = selectedCoreRow?["id"] as? String
        shownCores = biosOnly.state == .on ? coreRows.filter { CoreBIOS($0).missingRequired > 0 } : coreRows
        table.deselectAll(nil)
        table.reloadData()
        if let selectedID, let row = shownCores.firstIndex(where: { $0["id"] as? String == selectedID }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        status.stringValue = selectedCoreRow.map { CoreBIOS($0).details } ?? ""
        updateSelection()
    }
    @objc private func refreshCores() {
        run { [self] in
            guard let channel else { throw NXDeviceLink.error("Connect to an Apple TV to manage its cores.") }
            let response = try await channel.request(["action": "cores"])
            guard self.channel === channel else { return }
            applyCoreInventory(response["cores"] as? [[String: Any]] ?? [])
        }
    }
    @objc private func toggleCore(){
        guard let core = selectedCoreRow else { return }
        setCoreEnabled(row: table.selectedRow, enabled: core["enabled"] as? Bool != true)
    }
    private func setCoreEnabled(row:Int,enabled:Bool){
        guard shownCores.indices.contains(row), let id = shownCores[row]["id"] as? String,
            shownCores[row]["available"] as? Bool == true
        else { return }
        let name = shownCores[row]["name"] as? String ?? id
        run{[self] in
            guard let channel else{throw NXDeviceLink.error("Connect to your Apple TV first.")}
            _=try await channel.request(["action":"coreEnabled","core":id,"enabled":enabled])
            guard self.channel === channel,
                let current = coreRows.firstIndex(where: { $0["id"] as? String == id })
            else { return }
            coreRows[current]["enabled"] = enabled
            filterCores()
            status.stringValue = "\(name) is now \(enabled ? "enabled" : "disabled") on Apple TV. " + status.stringValue
        }
    }
    func tableViewSelectionDidChange(_ notification:Notification){
        if (notification.object as? NSTableView) === savesTable{previewSave();return}
        updateSelection()
        if coreMode && !busy { status.stringValue = selectedCoreRow.map { CoreBIOS($0).details } ?? "" }
    }
    private func sendFirmware() {
        guard coreMode, !busy, let channel, let window = libraryWindow else { return }
        let targets = NXTVFirmwareTarget.catalog(coreRows)
        let selectedCore = selectedCoreRow?["id"] as? String
        run { [self] in
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = false
            panel.prompt = "Send System Files"
            #if !TV_MANAGER_TEST
            let biosFolder = BIOSFile.biosFolderURL
            try FileManager.default.createDirectory(at: biosFolder, withIntermediateDirectories: true)
            panel.directoryURL = biosFolder
            panel.title = "Send BIOS / System Files"
            #endif
            panel.message =
                "Choose one or more BIOS files. Each file is matched to its core by size and checksum. For PlayStation, choose scph5500.bin (Japan), scph5501.bin (US), or scph5502.bin (Europe)."
            let response = await withCheckedContinuation { continuation in
                panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
            }
            guard response == .OK else { return }
            guard self.channel === channel else { throw NXDeviceLink.error("Reconnect to the Apple TV and try again.") }
            var verified = [(NXTVFirmwareTarget, Data)]()
            var seen = Set<NXTVFirmwareTarget>()
            for url in panel.urls {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard targets.contains(where: { $0.size == size }), size > 0, size <= 64 * 1024 * 1024 else {
                    throw NXDeviceLink.error("\(url.lastPathComponent) has no matching BIOS size. Nothing was sent.")
                }
                let data = try Data(contentsOf: url)
                guard let target = NXTVFirmwareTarget.match(data, in: targets, selectedCore: selectedCore) else {
                    throw NXDeviceLink.error("\(url.lastPathComponent) has no unique BIOS checksum match. Nothing was sent.")
                }
                if seen.insert(target).inserted { verified.append((target, data)) }
            }
            do {
                for (index, item) in verified.enumerated() {
                    let (target, data) = item
                    let core = target.core
                    let name = target.name
                    let md5 = target.md5
                    let label = "Sending \(index + 1) of \(verified.count) · \(core) · \(name)"
                    progress.doubleValue = 0
                    status.stringValue = label
                    _ = try await channel.request([
                        "action": "firmwareBegin", "core": core, "name": name, "size": data.count, "md5": md5,
                        "sha256": NXDeviceLink.hash(data)
                    ])
                    do {
                        var offset = 0
                        while offset < data.count {
                            let end = min(offset + NXDeviceLink.chunk, data.count)
                            _ = try await channel.request([
                                "action": "firmwareChunk", "offset": offset,
                                "data": data.subdata(in: offset..<end).base64EncodedString()
                            ])
                            offset = end
                            progress.doubleValue = Double(offset) / Double(data.count)
                            status.stringValue = "\(label) · \(Int(progress.doubleValue*100))%"
                        }
                        _ = try await channel.request(["action": "firmwareFinish"])
                    } catch {
                        _ = try? await channel.request(["action": "cancel"])
                        throw error
                    }
                }
                let inventory = try await channel.request(["action": "cores"])
                applyCoreInventory(inventory["cores"] as? [[String: Any]] ?? [])
            } catch {
                if self.channel === channel, let reply = try? await channel.request(["action": "cores"]),
                    self.channel === channel, let rows = reply["cores"] as? [[String: Any]]
                {
                    applyCoreInventory(rows)
                }
                throw error
            }
            for target in seen {
                let row = coreRows.first { $0["id"] as? String == target.core }
                let files = row?["files"] as? [[String: Any]] ?? []
                guard files.contains(where: { $0["name"] as? String == target.name && $0["installed"] as? Bool == true }) else {
                    throw NXDeviceLink.error("Apple TV did not confirm installation of \(target.name) for \(target.core).")
                }
            }
            let names = verified.map { $0.0.name }.joined(separator: ", ")
            status.stringValue = "Transferred and verified on Apple TV · " + names + "  " + status.stringValue
        }
    }
    private func orderedServices() -> [String] {
        pairedServices.sorted {
            let order = displayName($0).localizedStandardCompare(displayName($1))
            return order == .orderedSame ? $0 < $1 : order == .orderedAscending
        }
    }

    private func deviceTitle(_ service: String) -> String {
        guard let id = identity(for: service) else { return displayName(service) }
        return displayName(service) + " · " + String(id.suffix(8)).uppercased()
    }

    private func refreshRows() {
        let rows = orderedServices().map { service -> NXTVConnections.Row in
            let state: String
            if connectedService == service && channel != nil { state = "Connected" }
            else if connectingService == service { state = "Connecting…" }
            else if permissionBlocked { state = "Blocked" }
            else if endpoints.contains(where: { name($0) == service }) { state = "Available" }
            else { state = "Offline" }
            return .init(service: service, title: displayName(service),
                         suffix: String((identity(for: service) ?? "").suffix(8)).uppercased(), state: state)
        }
        devices.update(rows, selected: managerService)
    }

    private func inspectDuringCopy(_ service: String?) {
        inspectedService = service
        if let service, let id = identity(for: service) {
            let count = UserDefaults.standard.array(forKey: "NXTVInventory-" + id)?.count
            librarySummary.stringValue = count.map { $0 == 1 ? "1 game · last known library" : "\($0) games · last known library" } ?? "No saved inventory"
        }
        updateBackupSummary()
        updateConnectionState()
    }

    private func selectDevice(_ service: String) {
        if copyTask != nil, pairedServices.contains(service) {
            inspectDuringCopy(service == selectedService ? nil : service)
            return
        }
        guard !busy, service != selectedService, pairedServices.contains(service) else { return }
        disconnect()
        selectedService = service
        code.stringValue = ""
        forceSend.state = .off
        retryAllowed = true
        retryCount = 0
        if registryLoaded { UserDefaults.standard.set(service, forKey: "NXLastSelectedTV") }
        attemptedServices.remove(service)
        lastConnectionError = ""
        loadSavedDetails()
        rebuildConsoles()
        filterGames()
        updateConnectionState()
        autoConnectSelected()
    }

    private func loadSavedDetails() {
        let id = identity(for: selectedService) ?? ""
        canDeleteGames = false
        deviceID = id
        let cached = UserDefaults.standard.array(forKey: "NXTVInventory-" + id) as? [[String: Any]]
        remoteGames = (cached ?? []).map(NXTVConsole.normalized)
        inventoryNote.stringValue = cached == nil ? "Connect to refresh this TV’s games." : "Saved inventory · connect and refresh for the latest games."
        activeLibrarySummary = cached.map { $0.count == 1 ? "1 game · last known library" : "\($0.count) games · last known library" } ?? "No saved inventory"
        updateBackupSummary()
    }

    private func updateBackupSummary() {
        backupSummary.stringValue = "No snapshots on this Mac"
        latestSummary.stringValue = "—"
        guard let folder = selectedBackupRoot?.appendingPathComponent("Snapshots"),
              let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey]) else { return }
        let snapshots = entries.compactMap { url -> (Date, URL)? in
            let manifest = url.appendingPathComponent("manifest.json")
            guard FileManager.default.fileExists(atPath: manifest.path),
                  let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate else { return nil }
            return (date, manifest)
        }
        guard let latest = snapshots.max(by: { $0.0 < $1.0 }) else { return }
        backupSummary.stringValue = snapshots.count == 1 ? "1 snapshot" : "\(snapshots.count) snapshots"
        latestSummary.stringValue = latest.0.formatted(date: .abbreviated, time: .shortened)
        if let data = try? Data(contentsOf: latest.1),
           let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let files = manifest["files"] as? [[String: Any]] {
            latestSummary.stringValue += files.count == 1 ? " · 1 save file" : " · \(files.count) save files"
        }
    }

    private func rebuildConnections(){
        let savedBeforeDiscovery = knownTVs
        var previous = selectedService.isEmpty ? UserDefaults.standard.string(forKey: "NXLastSelectedTV") : selectedService
        let previousID=previous.flatMap{identity(for:$0)}
        let live=endpoints.map{name($0)}
        // Reconcile renamed Bonjour registrations before choosing the saved TV.
        for service in Set(live) {
            guard let id=identity(for:service),let index=knownTVs.firstIndex(where:{$0["id"]?.lowercased()==id.lowercased()}) else{continue}
            if knownTVs[index]["service"] != service {
                let legacy=Array(Set(aliases(for:service,id:id)+[knownTVs[index]["service"] ?? ""]))
                knownTVs[index]["aliases"]=(try? JSONEncoder().encode(legacy)).flatMap{String(data:$0,encoding:.utf8)}
                knownTVs[index]["service"]=service
                if previousID?.lowercased()==id.lowercased(){previous=service}
                if connectedService.flatMap({identity(for:$0)})?.lowercased()==id.lowercased(){connectedService=service}
            }
        }
        // Discovery must never replace a durable registry with an empty index.
        if knownTVs != savedBeforeDiscovery { persistTVs() }
        let saved = knownTVs.compactMap { $0["service"] }
        pairedServices = Set(saved)
        if let inspectedService, !pairedServices.contains(inspectedService) { inspectDuringCopy(nil) }
        let preferred = connectedService ?? previous
        let next = preferred.flatMap { pairedServices.contains($0) ? $0 : nil } ?? orderedServices().first ?? ""
        if next != selectedService {
            selectedService = next
            lastConnectionError = ""
            loadSavedDetails()
        }
        refreshNearby()
        updateConnectionState()
    }
    private func rebuildConsoles(){
        let previous=consoles.titleOfSelectedItem
    #if TV_MANAGER_TEST
        consoleNames = Array(Set(remoteGames.compactMap { $0["system"] as? String })).sorted()
    #else
        consoleNames=Array(Set(remoteMode ? remoteGames.compactMap{$0["system"] as? String} : games.compactMap{consoleName($0)})).sorted()
    #endif
        consoles.removeAllItems();consoles.addItem(withTitle:"All Consoles");consoles.addItems(withTitles:consoleNames)
        if let previous,consoles.itemTitles.contains(previous){consoles.selectItem(withTitle:previous)}
    }
    @objc private func deleteTVGames() {
        guard remoteMode, !busy, canDeleteGames, let target = channel else { return }
        let ids = selectedTVGames.sorted()
        guard !ids.isEmpty, Set(ids).isSubset(of: remoteIDs) else { return }
        let tv = deviceTitle(selectedService), id = deviceID
        let names = table.selectedRowIndexes.prefix(4).compactMap { shownRemote[$0]["name"] as? String }
        let more = ids.count > 4 ? "\n…and \(ids.count - 4) more" : ""
        let count = ids.count == 1 ? "1 game" : "\(ids.count) games"
        let alert = NSAlert()
        alert.messageText = "Delete \(count) from \(tv)?"
        alert.informativeText = names.joined(separator: "\n") + more + "\n\nThis removes the selected games and their artwork from this Apple TV. Saves, backups and games on your Mac are kept. This can’t be undone."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete from Apple TV").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, !busy, channel === target,
              deviceID == id, remoteMode, selectedTVGames == Set(ids) else { return }

        run { [self] in
            var completed = 0
            progress.doubleValue = 0
            do {
                // Bound each request below Device Link's frame size. Never send a wildcard.
                while completed < ids.count {
                    guard channel === target, deviceID == id else { return }
                    let end = min(completed + 1000, ids.count)
                    let batch = Array(ids[completed..<end])
                    status.stringValue = "Deleting \(count) from \(tv)…"
                    let reply = try await target.request(["action":"deleteGames", "device":id, "ids":batch])
                    guard reply["deleted"] as? Int == batch.count else {
                        throw NXDeviceLink.error("Apple TV did not confirm the deletion.")
                    }
                    completed = end
                    progress.doubleValue = Double(completed) / Double(ids.count)
                }
                guard channel === target else { return }
                try await loadInventory(afterCopy: true)
                guard channel === target else { return }
                rebuildConsoles()
                filterGames()
                status.stringValue = "Deleted \(count) from \(tv). Saves kept."
            } catch {
                guard channel === target else { return }
                canDeleteGames = false
                try? await loadInventory(afterCopy: true)
                guard channel === target else { return }
                rebuildConsoles()
                filterGames()
                throw NXDeviceLink.error("\(completed) of \(ids.count) deletions confirmed. \(error.localizedDescription) Refresh the TV library before retrying.")
            }
        }
    }

    @objc private func refreshInventory(){run(initialActivity: "Refreshing Apple TV library…"){[self] in try await loadInventory()}}
    private func loadInventory(afterCopy: Bool = false) async throws {
        guard let channel else{throw NXDeviceLink.error("Connect to the selected Apple TV first.")}
        if !afterCopy { lastConnectionError = ""; showActivity("Reading the Apple TV library…") }
        artworkRefreshSummary=""
        var entries=[[String:Any]](),offset=0,artworkUpdates=false,deletionSupported=false
        while true {
            let reply=try await channel.request(["action":"list","offset":offset])
            deletionSupported = reply["delete_games"] as? Bool == true
            artworkUpdates = artworkUpdates || (reply["artwork_updates"] as? Bool == true)
            guard let page=reply["games"] as? [[String:Any]],entries.count+page.count<=10000 else{throw NXDeviceLink.error("Invalid TV library response.")}
            guard self.channel === channel else { throw CancellationError() }
            entries.append(contentsOf:page.map(NXTVConsole.normalized))
            if !afterCopy { showActivity("Reading the Apple TV library · \(entries.count) games loaded…") }
            guard let next=reply["next"] as? Int else{break}
            guard next>offset,next==entries.count else{throw NXDeviceLink.error("Invalid TV library page.")};offset=next
        }
        guard self.channel === channel else { return }
        canDeleteGames = deletionSupported
        remoteGames=entries;UserDefaults.standard.set(entries,forKey:"NXTVInventory-"+deviceID)
        activeLibrarySummary = entries.count == 1 ? "1 game · current library" : "\(entries.count) games · current library"
        if inspectedService == nil { librarySummary.stringValue = activeLibrarySummary }
        inventoryNote.stringValue="\(entries.count) games on connected Apple TV · refreshed just now."
        // Copy already checked the artwork for each upload. A list-only refresh
        // also keeps the unprocessed selection available after cancellation.
        if afterCopy {
            table.reloadData()
            return
        }
    #if !TV_MANAGER_TEST
        var updatedArtwork = 0
        // A name narrows candidates only. ROM content hashes establish identity.
        let names = Set(entries.map { [$0["name"] as? String, $0["system"] as? String] })
        var byID = [String: [String: Any]]()
        for entry in entries { if let id = entry["id"] as? String { byID[id] = entry } }
        let matches = games.filter { names.contains([$0.game?.displayName, consoleName($0)]) }
        for (index, rom) in matches.enumerated() {
            if index % 8 == 0 || index + 1 == matches.count {
                showActivity("Checking artwork · \(index + 1) of \(matches.count) games", fraction: Double(index) / Double(matches.count))
                await Task.yield()
            }
            guard self.channel === channel else { throw CancellationError() }
            if let sha=try? await identify(rom),artworkUpdates,let remote=byID[sha],let game=rom.game {
                if remote["needs_summary"] as? String == "yes", let summary=game.gameDescription, !summary.isEmpty {
                    _=try await channel.request(["action":"fillSummary","id":sha,"summary":String(summary.prefix(8000))])
                }
                let art=artwork(for:game)
                if !art.isEmpty,remote["artwork_sha256"] as? String != NXDeviceLink.hash(art) {
                    showActivity("Updating artwork · \(index + 1) of \(matches.count) · \(game.displayName)", fraction: Double(index) / Double(matches.count))
                    try await updateArtwork(art,sha:sha,channel:channel);updatedArtwork+=1
                }
            }
        }
        artworkRefreshSummary=updatedArtwork>0 ? " Updated \(updatedArtwork) \(updatedArtwork==1 ? "cover":"covers") on Apple TV.":""
    #endif
        rebuildConsoles();filterGames()
        showActivity("TV library refreshed."+artworkRefreshSummary, fraction: 1)
    }
    @objc private func refreshDevices(){if !busy{retryCount=0;retryAllowed=true;repairServices.remove(selectedService);attemptedServices.removeAll();discover()}}
    private func discover(){
        browser?.cancel();let b=NWBrowser(for:.bonjourWithTXTRecord(type:NXDeviceLink.service,domain:nil),using:.tcp);browser=b
        b.stateUpdateHandler={ [weak self,weak b] state in Task{@MainActor in
            guard let self,let b,self.browser === b else{return}
            switch state {
            case .ready:self.permissionBlocked=false;self.discoveryStatus="Searching for Apple TVs…"
            case .waiting(let error),.failed(let error):
                self.permissionBlocked=NXDeviceLink.networkPermissionDenied(error)
                self.discoveryStatus=self.permissionBlocked ? "Blocked by macOS Local Network permission":error.localizedDescription
                self.networkStatus.stringValue=self.permissionBlocked ? "Local Network access is blocked. Open Local Network Settings and enable OpenEmu-NX.":"Discovery is waiting: \(error.localizedDescription)"
                self.updateConnectionState()
            default:break
            }
            self.refreshNearby()
            self.refreshDiagnostics()
        }}
        b.browseResultsChangedHandler={ [weak self,weak b] results,_ in Task{@MainActor in
            guard let self,let b else{return}
            guard self.browser === b else{return}
            let old=Set(self.endpoints.map{self.name($0)})
            self.endpoints=results.map(\.endpoint).sorted{String(describing:$0)<String(describing:$1)}
            for result in results {
                let service=self.name(result.endpoint)
                if case let .bonjour(txt)=result.metadata {
                    if let id=txt["id"],let uuid=UUID(uuidString:id){self.discoveredIDs[service]=uuid.uuidString}
                    if let name=txt["name"],!name.isEmpty,name.count<=80{self.discoveredNames[service]=name}
                    if service==self.selectedService,let state=txt["status"]{self.tvHealth=state=="unpaired" ? "Ready; choose Pair Mac on the TV to enroll this Mac":state=="locked" ? "Saved TV pairing is locked; unlock or restart the TV":"Saved pairing present; authentication will verify it"}
                }
                if !old.contains(service){self.attemptedServices.remove(service)}
            }
            if !results.isEmpty{self.permissionBlocked=false}
            self.discoveryStatus=results.isEmpty ? "No Apple TV library found yet; pairing is unchanged":"Found \(results.count) TV library service(s)"
            self.networkStatus.stringValue=self.discoveryStatus
            self.refreshDiagnostics()
            guard !self.busy else{return};self.rebuildConnections();self.autoConnectSelected()
        }};b.start(queue:.main);rebuildConnections();autoConnectSelected()
    }
    private func name(_ endpoint:NWEndpoint)->String{if case let .service(name,_,_,_)=endpoint{return name};return String(describing:endpoint)}
    private func reloadGames() {
        #if !TV_MANAGER_TEST
        games = libraryROMs().sorted { ($0.game?.displayName ?? "") < ($1.game?.displayName ?? "") }
        #endif
        filterGames()
    }
    #if !TV_MANAGER_TEST
    private func libraryROMs() -> [OEDBRom] {
        guard let context = OELibraryDatabase.default?.mainThreadContext else { return [] }
        let request = NSFetchRequest<OEDBRom>(entityName: OEDBRom.entityName)
        return ((try? context.fetch(request)) ?? []).filter { !$0.isDeleted && $0.game != nil }
    }

    private func arcadeDriver(_ rom: OEDBRom) -> String? {
        guard let url = rom.url, url.pathExtension.lowercased() == "zip" else { return nil }
        let driver = url.deletingPathExtension().lastPathComponent.lowercased()
        guard driver.range(of: #"^[a-z0-9_]{1,32}\z"#, options: .regularExpression) != nil else { return nil }
        return driver
    }

    private func gameSupport(_ rom: OEDBRom) -> (label: String, selectable: Bool) {
        let system = rom.game?.system?.systemIdentifier
        if system == "openemu.system.arcade" {
            guard let driver = arcadeDriver(rom) else { return ("Invalid ZIP name", false) }
            if arcadeAnswers[driver] == false { return ("Not on this Apple TV", false) }
            return ("MAME / FBNeo", true)
        }
        guard tvSupported(system) else { return ("Not yet available", false) }
        return (system == "openemu.system.snes" ? "Supported" : "Experimental local", true)
    }

    private func selectable(_ rom: OEDBRom) -> Bool {
        gameSupport(rom).selectable && (forceSend.state == .on || !installed(rom))
    }

    // Called inside run, including when connect already owns the request channel.
    private func queryArcadeSupport(_ roms: [OEDBRom], on peer: NXDeviceChannel) async throws {
        let generation = operationGeneration
        guard supportsArcadeLookup, channel === peer else { return }
        let arcade = roms.filter { $0.game?.system?.systemIdentifier == "openemu.system.arcade" }
        let names = Set(arcade.compactMap(arcadeDriver)).filter { arcadeAnswers[$0] == nil }.sorted()
        defer {
            if generation == operationGeneration && channel === peer {
                for rom in arcade where !gameSupport(rom).selectable { checked.remove(rom.objectID) }
                table.reloadData()
            }
        }
        for start in stride(from: 0, to: names.count, by: 512) {
            let drivers = Array(names[start...].prefix(512))
            let reply: [String: Any]
            do {
                reply = try await peer.request(["action": "arcadeSupport", "drivers": drivers])
            } catch {
                guard channel === peer, generation == operationGeneration else { return }
                if (error as NSError).userInfo["NXRemoteReply"] as? Bool == true { continue }
                throw error
            }
            guard channel === peer, generation == operationGeneration else { return }
            guard let answers = reply["support"] as? [String: Any] else { continue }
            for name in drivers {
                switch answers[name] as? String {
                case "available": arcadeAnswers[name] = true
                case "missing": arcadeAnswers[name] = false
                default: break
                }
            }
        }
    }
    #endif
    func controlTextDidChange(_ obj:Notification){
        guard let field=obj.object as? NSTextField,field === code else{filterGames();return}
        defer { updateManager() }
        let editor=code.currentEditor(),raw=editor?.string ?? code.stringValue
        let formatted=NXDeviceLink.pairingCode(raw)
        guard raw != formatted else{return}
        let selection=editor?.selectedRange ?? NSRange(location:(raw as NSString).length,length:0)
        func position(_ offset:Int)->Int {
            let prefix=(raw as NSString).substring(to:min(offset,(raw as NSString).length))
            let count=NXDeviceLink.pairingCode(prefix).filter{$0 != "-"}.count
            return min((formatted as NSString).length,count+(count>3 ? 1:0))
        }
        let start=position(selection.location),end=position(NSMaxRange(selection))
        code.stringValue=formatted
        if let editor{editor.string=formatted;editor.selectedRange=NSRange(location:start,length:max(0,end-start))}
    }
    @objc private func consoleChanged(){filterGames()}
    private func tvSupported(_ id:String?)->Bool {[
        "openemu.system.2600",
        "openemu.system.7800",
        "openemu.system.5200",
        "openemu.system.atari8bit",
        "openemu.system.intellivision",
        "openemu.system.colecovision",
        "openemu.system.odyssey2",
        "openemu.system.pokemonmini",
        "openemu.system.sv",
        "openemu.system.vectrex",
        "openemu.system.msx",
        "openemu.system.n64","openemu.system.jaguar","openemu.system.32x","openemu.system.arcade","openemu.system.lynx","openemu.system.psx","openemu.system.snes","openemu.system.gb","openemu.system.gba","openemu.system.nes","openemu.system.fds","openemu.system.scd","openemu.system.sg","openemu.system.sms","openemu.system.gg","openemu.system.sg1000"].contains(id ?? "")}
    @objc private func selectShown() {
        guard !busy, !coreMode else { return }
        if remoteMode {
            table.selectAll(nil)
            return
        }
        #if !TV_MANAGER_TEST
        checked = Set(filtered.filter(selectable).map(\.objectID))
        verifySelection()
        table.reloadData()
        updateSelection()
        #endif
    }
    @objc private func clearSelection(){guard !busy else{return};cancelSelectionCheck();checked.removeAll();table.deselectAll(nil);table.reloadData();updateSelection()}
    private func updateSelection(){
        updateManager()
        let core = selectedCoreRow
        let connected=channel != nil && !busy
        skippedButton.isHidden = skippedGames.isEmpty || copyTask != nil
        skippedButton.isEnabled = !busy
        coreToggleButton.isHidden = !coreMode
        coreToggleButton.title=(core?["enabled"] as? Bool ?? false) ? "Disable Core":"Enable Core"
        coreToggleButton.isEnabled=connected && core?["available"] as? Bool==true
        libraryFilters?.isHidden = coreMode
        selectAllButton.isHidden = coreMode
        clearSelectionButton.isHidden = coreMode
        noResults.isHidden = coreMode || numberOfRows(in: table) > 0
        selectAllButton.isEnabled = connected && numberOfRows(in: table) > 0
        clearSelectionButton.isEnabled = !busy
        missingOnly.isHidden = libraryPage != .addGames
        missingOnly.isEnabled = connected
        biosOnly.isHidden = !coreMode
        biosOnly.isEnabled = connected && coresLoaded
        addGamesButton.isHidden = !remoteMode
        coresButton.isHidden = !remoteMode
        refreshTVButton.isHidden = coreMode
        backToTVButton.isHidden = remoteMode
        for control in [addGamesButton, coresButton, refreshTVButton, backToTVButton] { control.isEnabled = connected }
        deleteGamesButton.isHidden = !remoteMode
        let selectedCount = remoteMode ? table.numberOfSelectedRows : 0
        deleteGamesButton.title = selectedCount == 1 ? "Delete Game…" : selectedCount > 1 ? "Delete \(selectedCount) Games…" : "Delete Games…"
        deleteGamesButton.isEnabled = connected && canDeleteGames && selectedCount > 0
        deleteGamesButton.toolTip = canDeleteGames ? "Delete selected games from this Apple TV and keep their saves." : "Update OpenEmu-NX on Apple TV to build 76 or later and refresh."
        table.isEnabled = !busy
        noResults.stringValue = remoteMode && remoteGames.isEmpty ? "No games on this Apple TV" : "No matching games"
        consoles.isEnabled = !coreMode && !busy;search.isEnabled = !coreMode && !busy
        artworkButton.isHidden = !remoteMode
    #if TV_MANAGER_TEST
        artworkButton.isHidden = true
        forceSend.isHidden = true
        addGamesButton.isHidden = true
        selectionCount.stringValue = remoteMode ? "\(selectedCount) selected" : ""
        sendButton.isHidden = !coreMode
        sendButton.title = "Send BIOS / System Files…"
    #else
        artworkButton.isEnabled = connected && selectedCount > 0
        sendButton.isHidden = remoteMode
        forceSend.isHidden=coreMode || remoteMode || missingOnly.state == .on;forceSend.isEnabled=connected && missingOnly.state == .off
        if remoteMode {
            selectionCount.stringValue = "\(selectedCount) selected"
        } else if coreMode {
            sendButton.title="Send BIOS / System Files…"
        }else{
            selectionCount.stringValue="\(checked.count) \(checked.count==1 ? "game":"games") selected"
            let checking = selectionCheck != nil
            sendButton.title = checking ? "Checking Games…" : (checked.isEmpty ? "Send Selected Games" : "Send \(checked.count) \(checked.count == 1 ? "Game" : "Games")")
            sendButton.isEnabled = connected && !checked.isEmpty && !checking
        }
    #endif
        if coreMode {
            noResults.isHidden = !coresLoaded || channel == nil || biosOnly.state != .on || !shownCores.isEmpty
            noResults.stringValue = "No required BIOS files are missing."
            selectionCount.stringValue = core?["name"] as? String ?? "Select a core to see its BIOS requirements"
            sendButton.isEnabled = connected && !NXTVFirmwareTarget.catalog(coreRows).isEmpty
        }
        if inventoryCheck != nil && libraryPage == .addGames {
            noResults.stringValue = "Checking the Apple TV library…"
            selectAllButton.isEnabled = false
        } else if libraryPage == .addGames && missingOnly.state == .on && numberOfRows(in: table) == 0 {
            noResults.stringValue = "No missing games match these filters."
        }
        table.needsDisplay=true
    }
    @objc private func missingFilterChanged() {
        forceSend.state = .off
        filterGames()
    }
    private func filterGames(){
        inventoryCheck?.cancel()
        inventoryCheck = nil
        cancelSelectionCheck()
        checked.removeAll()
        table.deselectAll(nil)
        let console=consoles.indexOfSelectedItem>0 ? consoles.titleOfSelectedItem:nil
    #if !TV_MANAGER_TEST
        if libraryPage == .addGames {
            let matches = games.filter { (console == nil || consoleName($0) == console) &&
                (search.stringValue.isEmpty || ($0.game?.displayName ?? "").localizedCaseInsensitiveContains(search.stringValue)) }
            filtered = matches
            if missingOnly.state == .on, !remoteIDs.isEmpty {
                // Titles can be renamed on the TV. Only verified bytes prove installation.
                let unknown = matches.filter { rom in
                    tvSupported(rom.game?.system?.systemIdentifier) &&
                    verifiedGames[rom.objectID]?.fingerprint != fingerprint(rom)
                }
                if unknown.isEmpty {
                    filtered.removeAll(where: installed)
                } else {
                    filtered = []
                    inventoryCheck = Task { [weak self] in
                        guard let self else { return }
                        for rom in unknown {
                            guard !Task.isCancelled else { return }
                            _ = try? await identify(rom)
                            await Task.yield()
                        }
                        guard !Task.isCancelled else { return }
                        filtered = matches.filter { !installed($0) }
                        inventoryCheck = nil
                        table.reloadData()
                        updateSelection()
                    }
                }
            }
        }
    #endif
        shownRemote=remoteGames.filter{(console==nil || $0["system"] as? String==console) && (search.stringValue.isEmpty || ($0["name"] as? String ?? "").localizedCaseInsensitiveContains(search.stringValue))}
        table.reloadData();updateSelection()
    }
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView === savesTable { return saveRows.count }
        if coreMode { return shownCores.count }
        #if TV_MANAGER_TEST
        return shownRemote.count
        #else
        return remoteMode ? shownRemote.count : filtered.count
        #endif
    }
    func tableView(_ tableView:NSTableView,objectValueFor tableColumn:NSTableColumn?,row:Int)->Any?{
        let column=tableColumn?.identifier.rawValue ?? ""
        if tableView === savesTable {
            guard saveRows.indices.contains(row) else{return nil};let item=saveRows[row]
            if column=="created",let time=item["created"] as? Double{return Date(timeIntervalSince1970:time).formatted(date:.abbreviated,time:.shortened)}
            return item[column] as? String ?? "—"
        }
        if coreMode {
            guard shownCores.indices.contains(row) else { return nil }
            let core = shownCores[row]
            switch column {
            case "send": return NSNumber(value: core["enabled"] as? Bool ?? false)
            case "game": return core["name"]
            case "console": return CoreBIOS(core).consoles
            case "bios": return CoreBIOS(core).summary
            case "support":
                return core["available"] as? Bool == true
                    ? (core["enabled"] as? Bool == true ? "Enabled" : "Disabled") : "TV port required"
            default: return nil
            }
        }
        if remoteMode {
            guard shownRemote.indices.contains(row) else{return nil}
            switch column{case "send":return NSNumber(value:table.isRowSelected(row));case "game":return shownRemote[row]["name"];case "console":return shownRemote[row]["system"];default:return nil}
        }
    #if TV_MANAGER_TEST
        return nil
    #else
        guard filtered.indices.contains(row) else{return nil};let rom=filtered[row]
        switch column {
        case "send": return NSNumber(value: checked.contains(rom.objectID))
        case "game": return rom.game?.displayName
        case "console": return consoleName(rom)
        default: return installed(rom) ? "On Apple TV" : gameSupport(rom).label
        }
    #endif
    }
    func tableView(_ tableView:NSTableView,willDisplayCell cell:Any,for tableColumn:NSTableColumn?,row:Int){
        if tableColumn?.identifier.rawValue == "bios", let text = cell as? NSTextFieldCell {
            let warning = coreMode && shownCores.indices.contains(row) && CoreBIOS(shownCores[row]).missingRequired > 0
            text.font = .systemFont(ofSize: 13, weight: warning ? .bold : .regular)
        }
        if let cell=cell as? NSButtonCell {
            if coreMode {
                cell.isEnabled =
                    !busy && channel != nil && shownCores.indices.contains(row) && shownCores[row]["available"] as? Bool == true
            }
            #if !TV_MANAGER_TEST
            if remoteMode { cell.isEnabled = !busy && channel != nil && shownRemote.indices.contains(row) }
            else if !coreMode {
                cell.isEnabled = !busy && filtered.indices.contains(row) && selectable(filtered[row])
            }
            #endif
        }
    }
    func tableView(_ tableView:NSTableView,setObjectValue object:Any?,for tableColumn:NSTableColumn?,row:Int){
        if coreMode {
            guard !busy,channel != nil,tableColumn?.identifier.rawValue=="send",let enabled=(object as? NSNumber)?.boolValue else{return}
            setCoreEnabled(row:row,enabled:enabled);return
        }
        if remoteMode {
            guard !busy, channel != nil, tableColumn?.identifier.rawValue == "send", shownRemote.indices.contains(row) else { return }
            if (object as? NSNumber)?.boolValue == true { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: true) }
            else { table.deselectRow(row) }
            return
        }
    #if !TV_MANAGER_TEST
        guard !busy, !remoteMode, tableColumn?.identifier.rawValue == "send", filtered.indices.contains(row),
            selectable(filtered[row])
        else { return }
        let id=filtered[row].objectID
        if (object as? NSNumber)?.boolValue==true{checked.insert(id)}else{checked.remove(id)}
        verifySelection();updateSelection()
    #endif
    }
    @objc private func cancelGameCopy() {
        guard let copyTask else { return }
        cancelCopyButton.isEnabled = false
        status.stringValue = "Cancelling copy…"
        copyTask.cancel()
        channel?.cancelPendingCopy()
    }

    private func run(gameCopy: Bool = false, initialActivity: String? = nil, _ work:@escaping() async throws->Void){
        guard !busy else{return};busy=true;devices.isEnabled=false;updateSelection()
        if let initialActivity { showActivity(initialActivity) }
        let generation=operationGeneration
        let operation = Task { @MainActor in
            await heartbeatRequest?.value
            guard generation == operationGeneration else { return }
            var failure: String?
            do { try await work() }
            catch is CancellationError where gameCopy {
                guard generation == operationGeneration else { return }
                cancelCopyButton.isEnabled = false
                if channel != nil { try? await loadInventory(afterCopy: true) }
                status.stringValue = "Copy cancelled · \(copySummary). Completed games were kept."
            }
            catch { failure = error.localizedDescription }
            guard generation == operationGeneration else { return }
            if gameCopy {
                copyTask = nil
                if inspectedService != nil { inspectDuringCopy(nil) }
                cancelCopyButton.isHidden = true
                table.reloadData()
            }
            if activity != nil, let failure { lastConnectionError = failure }
            finishActivity()
            busy = false
            connectingService = nil
            connectingChannel = nil
            rebuildConnections()
            if let failure {
                status.stringValue = gameCopy ? "\(copySummary) · \(failure)" : failure
                saveDetails.stringValue = failure
                if !gameCopy { progress.doubleValue = 0 }
                if pendingName != nil {
                    pendingName = nil
                    pairingMessage.stringValue = failure
                } else if channel == nil {
                    lastConnectionError = failure
                }
                if backupsWindow?.isVisible == true { backupStatus.stringValue = failure }
            }
            updateSelection()
            if savesWindow?.isVisible == true { previewSave() }
            savesStatus.stringValue = status.stringValue
            if gameCopy {
                copyReport = status.stringValue
                showSkippedGames()
            }
            refreshDiagnostics()
            scheduleReconnect()
        }
        if gameCopy {
            skippedGames.removeAll()
            skippedButton.isHidden = true
            copyReport = ""
            copyTask = operation
            cancelCopyButton.isEnabled = true
            cancelCopyButton.isHidden = false
            updateManager()
        }
    }
    @objc private func connect(){run(initialActivity: "Connecting to Apple TV…"){[self] in
        retryAllowed=true
        let service = (pendingName == nil ? nil : nearby.selectedItem?.representedObject as? String) ?? selectedService
        showActivity("Connecting to \(displayName(service))…")
        guard let endpoint=endpoints.first(where:{name($0)==service}) else{throw NXDeviceLink.error("Choose an online Apple TV. Open Pair Mac on the TV if none appear.")}
        // Explicit code entry always replaces an old connection, even if its object still exists.
        heartbeatTask?.cancel();heartbeatTask=nil;reconnectTask?.cancel();reconnectTask=nil
        let previous=channel;channel=nil;connectedService=nil;previous?.close()
        let input=NXDeviceLink.pairingCode(code.stringValue).replacingOccurrences(of:"-",with:"")
        let generation=operationGeneration,expected=identity(for:service)
        guard input.isEmpty || input.count == 6 else { throw NXDeviceLink.error("Enter the six-letter code shown on Apple TV.") }
        let accounts = input.isEmpty ? NXPairing.accounts(id: expected, service: service, aliases: aliases(for: service, id: expected)) : ["pair"]
        var tried = Set<Data>()
        var lastError: Error = NXDeviceLink.error("No saved key was found. Choose Add Apple TV to pair again.")
        // Try the canonical account first. Read staging or legacy entries only
        // if needed for an interrupted pairing or upgrade.
        for account in accounts {
            let candidate = input.isEmpty ? try pairingSession.key(account) : Data(SHA256.hash(data: Data(input.utf8)))
            guard let key = candidate, tried.insert(key).inserted else { continue }
            let choice = (account: account, key: key)
            let c=NXDeviceChannel(NWConnection(to:endpoint,using:NXDeviceLink.parameters(keys:[input.isEmpty ? "paired":"pair":choice.key])))
            connectingChannel=c;connectingService=service;attemptedServices.insert(service);updateConnectionState();showActivity("Connecting to \(displayName(service))…")
            do {
                try await c.start();guard generation==operationGeneration else{c.close();return}
                showActivity("Authenticating with \(displayName(service))…")
                let reply=try await c.request(["action":"authenticate","secret":input.isEmpty ? choice.key.base64EncodedString():input,"name":Host.current().localizedName ?? "Mac","pairVersion":2])
                guard generation==operationGeneration else{c.close();return}
                guard let raw=reply["device"] as? String,let uuid=UUID(uuidString:raw) else{throw NXDeviceLink.error("Invalid device identity.")}
                let id=uuid.uuidString
                guard expected==nil || expected?.lowercased()==id.lowercased() else{throw NXDeviceLink.error("The TV identity changed. Unpair this entry and pair the TV again.")}
                var key=choice.key
                if !input.isEmpty {
                    guard let encoded=reply["secret"] as? String,let fresh=Data(base64Encoded:encoded),fresh.count==32 else{throw NXDeviceLink.error("The TV did not return a valid pairing key.")}
                    key=fresh
                    // Stage before confirming: an update or lost reply can recover this candidate.
                    try NXPairing.stage(key,id:id,write:{try pairingSession.store($0,account:$1)})
                    if reply["pairPending"] as? Bool==true {
                        _=try await c.request(["action":"confirmPair","proof":NXPairing.proof(key:key,id:id).base64EncodedString()])
                    }
                }
                guard generation==operationGeneration else{c.close();return}
                let migrated = choice.account != NXPairing.canonical(id)
                if migrated {
                    try NXPairing.commit(key,id:id,write:{try pairingSession.store($0,account:$1)})
                }
                let legacy=Array(Set(aliases(for:service,id:id)+[service]))
                let encoded=String(data:try JSONEncoder().encode(legacy),encoding:.utf8) ?? "[]"
                deviceID=id;channel=c;connectedService=service;connectingService=nil;pairedServices.insert(service);repairServices.remove(service)
                knownTVs.removeAll{$0["id"]?.lowercased()==id.lowercased() || $0["service"]==service};knownTVs.append(["id":id,"service":service,"aliases":encoded]);persistTVs(backup: migrated);retryCount=0;permissionBlocked=false;lastConnectionError="";UserDefaults.standard.set(service,forKey:"NXLastSelectedTV")
                c.ended={ [weak self,weak c] in
                    guard let self,self.channel === c else{return}
                    self.channel=nil;self.connectedService=nil;self.heartbeatTask?.cancel();self.heartbeatTask=nil;self.loadSavedDetails();self.updateConnectionState();self.updateSelection()
                        let message = "Apple TV disconnected. Reconnecting when available…"
                        self.status.stringValue = self.copyTask == nil ? message : self.copySummary + " · " + message
                    self.scheduleReconnect()
                }
                if let alias = pendingName {
                    tvNames[id.lowercased()] = alias
                    UserDefaults.standard.set(tvNames, forKey: "NXTVFriendlyNames")
                    selectedService = service
                    loadSavedDetails()
                    if let sheet = pairingSheet { shownWindow?.endSheet(sheet) }
                    pairingSheet = nil
                    pendingName = nil
                }
                code.stringValue="";rebuildConnections();startHeartbeat(c,service:service);showActivity("Connected · Checking Apple TV status…")
                    let health = try? await c.request(["action": "ping"])
                    guard channel === c, generation == operationGeneration else { return }
                    supportsArcadeLookup = health?["arcade_support_v1"] as? Bool == true
                    supportsGameErrors = health?["game_errors_v1"] as? Bool == true
                    if let health {
                        tvHealth = health["network_status"] as? String ?? "Authenticated and responding"
                        networkStatus.stringValue = "Mac network available · Apple TV: \(tvHealth)"
                        refreshDiagnostics()
                    }
                    #if !TV_MANAGER_TEST
                    if supportsArcadeLookup {
                        try await queryArcadeSupport(libraryROMs(), on: c)
                        guard channel === c, generation == operationGeneration else { return }
                    }
                    #endif
                // A backup refused during gameplay must not tear down a valid pairing.
                do{try await backupSaves();status.stringValue="Connected. "+status.stringValue}
                catch{if channel === c{lastConnectionError="Connected. "+error.localizedDescription;status.stringValue=lastConnectionError}}
                return
            }catch{c.close();lastError=error;guard generation==operationGeneration else{return};if pairingSession.blocked { break }}
        }
        lastConnectionError=lastError.localizedDescription
        permissionBlocked=NXDeviceLink.networkPermissionDenied(lastError)
        if tried.isEmpty || NXDeviceLink.isAuthenticationFailure(lastError){repairServices.insert(service)}
        updateConnectionState();refreshDiagnostics()
        throw NXDeviceLink.error(lastConnectionError+" Your saved pairing was kept. Use Check Connection for the next step.")
    }}
    private func startHeartbeat(_ c:NXDeviceChannel,service:String){
        heartbeatTask?.cancel()
        heartbeatTask=Task{[weak self,weak c] in
            while !Task.isCancelled {
                do{try await Task.sleep(nanoseconds:30_000_000_000)}catch{return}
                guard let self,let c,self.channel === c else{return}
                if self.busy{continue}
                let request=Task{@MainActor [weak self,weak c] in
                    guard let self,let c,self.channel === c else{return}
                    do{_=try await c.request(["action":"ping"])}catch{if error.localizedDescription != "Unknown device request."{c.close(error)}}
                }
                self.heartbeatRequest=request;await request.value;self.heartbeatRequest=nil
            }
        }
    }
    @objc private func disconnect(){
        finishActivity()
        copyTask?.cancel()
        copyTask = nil
        if inspectedService != nil { inspectDuringCopy(nil) }
        cancelCopyButton.isHidden = true
        retryAllowed=false
        operationGeneration+=1;reconnectTask?.cancel();reconnectTask=nil;heartbeatTask?.cancel();heartbeatTask=nil;heartbeatRequest?.cancel();heartbeatRequest=nil
        attemptedServices.insert(selectedService)
        inventoryCheck?.cancel()
        inventoryCheck = nil
        libraryWindow?.orderOut(nil)
        savesWindow?.orderOut(nil)
        backupsWindow?.orderOut(nil)
        diagnosticsWindow?.orderOut(nil)
        cancelSelectionCheck()
        checked.removeAll()
        saveRows.removeAll()
        allSaveRows.removeAll()
        table.deselectAll(nil)
        savesTable.reloadData()
        saveImage.image = nil
        saveDetails.stringValue = "Select a save to see its details."
        savesStatus.stringValue = "Connect to your Apple TV, then refresh saves."
        coreRows.removeAll()
        shownCores.removeAll()
        coresLoaded = false
        remoteGames.removeAll()
        shownRemote.removeAll()
        loadSavedDetails()
        table.reloadData()
        tvHealth = "Not connected"
        let old=channel;channel=nil;connectedService=nil;old?.close();connectingChannel?.close();connectingChannel=nil;connectingService=nil;busy=false;devices.isEnabled=true;updateConnectionState();status.stringValue="Disconnected. Games and saves are unchanged.";updateSelection()
    }
    private func offlineCopyPeer(_ service: String) -> String? {
        guard copyTask != nil, registryLoaded, !permissionBlocked,
              service == inspectedService, service != selectedService, pairedServices.contains(service),
              let id = identity(for: service)?.lowercased(), UUID(uuidString: id) != nil,
              id != deviceID.lowercased(),
              knownTVs.contains(where: { $0["service"] == service && $0["id"]?.lowercased() == id }) else { return nil }
        let live = endpoints.map { name($0) } + [connectedService, connectingService].compactMap { $0 } + [selectedService]
        guard !live.contains(where: { $0 == service || identity(for: $0)?.lowercased() == id }) else { return nil }
        return id
    }

    private func forgetOfflinePeer(_ service: String) {
        guard let id = offlineCopyPeer(service) else { return }
        let alert = NSAlert()
        alert.messageText = "Unpair \(deviceTitle(service)) on this Mac?"
        alert.informativeText = "Games, saves and backups will stay in place. To revoke access on the offline Apple TV, choose Unpair Mac there. The current copy will continue."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Unpair").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn, offlineCopyPeer(service) == id else { return }

        // Never send an unpair request over the other TV’s active channel.
        let remaining = knownTVs.filter { $0["id"]?.lowercased() != id }
        let protected = Set(remaining.flatMap { record -> [String] in
            let key = record["service"] ?? ""
            return NXPairing.accounts(id: record["id"], service: key, aliases: aliases(for: key, id: record["id"]))
        })
        do {
            pairingSession.retry()
            for account in NXPairing.accounts(id: id, service: service, aliases: aliases(for: service, id: id))
                where !protected.contains(account) && account != NXPairing.registryAccount {
                try pairingSession.store(nil, account: account)
            }
            knownTVs = remaining
            repairServices.remove(service)
            attemptedServices.remove(service)
            persistTVs(backup: true)
            inspectedService = nil
            updateBackupSummary()
            rebuildConnections()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func unpair(){
        if let inspectedService { forgetOfflinePeer(inspectedService); return }
        guard !busy || connectingService != nil else{return}
        let service=selectedService,id=identity(for:service),oldAliases=aliases(for:service,id:id)
        guard !service.isEmpty else{return}
        let alert=NSAlert();alert.messageText="Unpair \(deviceTitle(service))?";alert.informativeText="This removes the saved pairing. Games, artwork, saves and backups stay in place. If the TV is offline, also choose Unpair Mac on the TV to revoke its saved connection.";alert.addButton(withTitle:"Unpair");alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, service == selectedService, id == identity(for: service), copyTask == nil else{return}
        if connectingService != nil{disconnect()}
        pairingSession.retry()
        run{[self] in
            var remote=false
            if let c=channel{do{_=try await c.request(["action":"unpair"]);remote=true}catch{}}
            for account in NXPairing.accounts(id:id,service:service,aliases:oldAliases){try pairingSession.store(nil,account:account)}
            disconnect();pairedServices.remove(service);repairServices.remove(service)
            knownTVs.removeAll{$0["service"]==service || (id != nil && $0["id"]?.lowercased()==id?.lowercased())};persistTVs(backup: true)
            code.stringValue="";remoteGames=[];deviceID="";rebuildConnections();filterGames();updateConnectionState()
            status.stringValue=remote ? "Unpaired on this Mac and Apple TV. Games and saves are unchanged.":"Unpaired on this Mac. On Apple TV choose Unpair Mac to revoke its saved connection."
        }
    }
    @objc private func reveal(){if let root = selectedBackupRoot, !NSWorkspace.shared.open(root) { backupStatus.stringValue = "No local backups yet." }}
    @objc private func showSaves(){
        if savesWindow==nil {
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:650),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
            w.title="SNES Saves · Mac & Apple TV";w.minSize=NSSize(width:850,height:520);w.isReleasedWhenClosed=false;w.center();savesWindow=w
            let root=NSStackView();root.orientation = .vertical;root.alignment = .leading;root.spacing=16;root.edgeInsets=NSEdgeInsets(top:20,left:20,bottom:20,right:20);w.contentView=root
            w.appearance = NSAppearance(named: .darkAqua)
            cancelSaveButton.isHidden = true
            saveScope.selectedSegment = 0
            saveScope.target = self
            saveScope.action = #selector(changeSaveSource)
            saveScope.controlSize = .large
            saveScope.setAccessibilityLabel("Copy saves from")
            let note=NSTextField(wrappingLabelWithString:"Transfers create separate save states. Your existing saves stay in place. Only single-player SNES save states can be transferred. Use Back Up Saves for multiplayer sessions.")
            #if TV_MANAGER_TEST
            saveScope.setEnabled(false, forSegment: 1)
            note.stringValue = "This test app can browse and back up TV saves. Importing save states requires the full Mac library."
            #endif
            root.addArrangedSubview(saveScope);root.addArrangedSubview(note)
            for (id,name,width) in [("name","Game",270.0),("kind","Save",210.0),("source","Device",130.0),("created","Saved",200.0)] {
                let col=NSTableColumn(identifier:NSUserInterfaceItemIdentifier(id));col.title=name;col.width=width;savesTable.addTableColumn(col)
            }
            savesTable.dataSource=self;savesTable.delegate=self;savesTable.rowHeight=36;savesTable.usesAlternatingRowBackgroundColors=true
            let scroll=NSScrollView();scroll.documentView=savesTable;scroll.hasVerticalScroller=true;scroll.autohidesScrollers=true;root.addArrangedSubview(scroll)
            saveImage.imageScaling = .scaleProportionallyUpOrDown;saveImage.widthAnchor.constraint(equalToConstant:150).isActive=true;saveImage.heightAnchor.constraint(equalToConstant:110).isActive=true
            saveDetails.font = .systemFont(ofSize:14);saveDetails.textColor = .labelColor
            let preview=NSStackView(views:[saveImage,saveDetails]);preview.spacing=20;root.addArrangedSubview(preview)
            saveTransfer.target=self;saveTransfer.action=#selector(transferSave);saveTransfer.bezelStyle = .rounded;saveTransfer.controlSize = .large;saveTransfer.isEnabled=false
            saveProgress.isIndeterminate=false;saveProgress.minValue=0;saveProgress.maxValue=1;root.addArrangedSubview(saveProgress);root.addArrangedSubview(savesStatus)
            let actions=NSStackView(views:[button("Refresh Saves",#selector(refreshSaves)),cancelSaveButton, NSView(),button("Done", #selector(closeDetail(_:))),saveTransfer]);root.addArrangedSubview(actions)
            for v in [note,scroll,preview,saveProgress,savesStatus,actions]{v.widthAnchor.constraint(equalTo:root.widthAnchor,constant:-40).isActive=true}
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant:180).isActive=true
        }
        savesWindow?.nxCenteredTitle("Saves · " + deviceTitle(selectedService))
        savesWindow?.makeKeyAndOrderFront(nil);refreshSaves()
    }
    @objc private func refreshSaves(){run{[self] in
        reloadGames()
        allSaveRows.removeAll()
        saveRows.removeAll()
        savesTable.reloadData()
        var entries: [[String: Any]] = []
        #if !TV_MANAGER_TEST
        saveObjects=[:];saveROMs=[:]
        #endif
        if let channel {
            let reply=try await channel.request(["action":"saveList"])
            guard let remote=reply["files"] as? [[String:Any]],remote.count<=500 else{throw NXDeviceLink.error("Invalid save list.")}
            entries=remote.map { item in
                var row=item
                row["source"]="Apple TV"
                // Normalize labels from earlier TV builds without changing save identities.
                switch item["kind"] as? String {
                case "Save point": row["kind"]="Save State"
                case "Resume checkpoint": row["kind"]="Resume State"
                default: break
                }
                return row
            }
        }
    #if !TV_MANAGER_TEST
        for rom in games where rom.game?.system?.systemIdentifier=="openemu.system.snes" {
            guard let source=rom.url else{continue}
            guard let prepared=try? await NetworkROMPreparation.shared.prepare(source:source,index:rom.archiveFileIndex?.intValue,retainedRoot:nil) else { continue }
            saveROMs[prepared.sha256]=rom
            for state in rom.saveStates where state.coreIdentifier=="org.openemu.SNES9x" && state.filesAvailable {
                let key=UUID().uuidString;saveObjects[key]=state
                var row:[String:Any]=["id":key,"game":prepared.sha256,"name":rom.game?.displayName ?? "SNES game","kind":state.name.hasPrefix(OEDBSaveState.specialNamePrefix) ? "Resume / Quick Save State":state.name,"source":"This Mac","created":(state.timestamp ?? Date.distantPast).timeIntervalSince1970]
                // Inspect bytes without rewriting a legacy save or inventing missing bus state.
                guard let size=try state.dataFileURL.resourceValues(forKeys:[.fileSizeKey]).fileSize,size<=16*1024*1024 else{continue}
                let data=try Data(contentsOf:state.dataFileURL)
                if (try? NXSNESCheckpoint.make(gameID:prepared.sha256,name:rom.game?.displayName ?? "SNES game",created:state.timestamp ?? Date(),state:data))==nil{row["unavailable"]="Legacy Mac state. Resume it on Mac and create a new save with this build before transferring. The original remains playable and unchanged."}
                entries.append(row)
            }
        }
    #endif
        allSaveRows = entries.sorted{($0["name"] as? String ?? "",-($0["created"] as? Double ?? 0)) < ($1["name"] as? String ?? "",-($1["created"] as? Double ?? 0))}
        changeSaveSource();status.stringValue=channel==nil ? "Mac saves shown. Connect to Apple TV to see its saves and transfer progress.":"Saves refreshed. Select one to inspect before transferring."
    }}
    @objc private func changeSaveSource() {
        let fromTV = saveScope.selectedSegment == 0
        let source = fromTV ? "Apple TV" : "This Mac"
        saveRows = allSaveRows.filter { $0["source"] as? String == source }
        savesTable.deselectAll(nil)
        savesTable.reloadData()
        if !saveRows.isEmpty { savesTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
        saveTransfer.title = fromTV ? "Copy to Mac" : "Copy to Apple TV"
        previewSave()
    }

    private func previewSave(){
        guard saveRows.indices.contains(savesTable.selectedRow) else{saveTransfer.isEnabled=false;saveDetails.stringValue = saveRows.isEmpty ? "No saves yet." : "Select a save to see its details.";saveImage.image=nil;return}
        let item=saveRows[savesTable.selectedRow],local=item["source"] as? String=="This Mac"
        saveTransfer.title = local ? "Copy to Apple TV" : "Copy to Mac";saveTransfer.isEnabled = channel != nil && !busy && item["unavailable"]==nil
    #if TV_MANAGER_TEST
        saveTransfer.isEnabled = false
    #else
        let id=item["id"] as? String ?? "",sha=item["game"] as? String ?? ""
        let rom=saveObjects[id]?.rom ?? saveROMs[sha]
        saveImage.image=saveObjects[id].flatMap{NSImage(contentsOf:$0.url.appendingPathComponent("ScreenShot"))}
        if saveImage.image==nil,let url=rom?.game?.boxImage?.imageURL{saveImage.image=NSImage(contentsOf:url)}
    #endif
        let frames=(item["frames"] as? NSNumber)?.doubleValue ?? 0
        let time=frames>0 ? "Emulated time: \(Int(frames/3600)) min \(Int(frames/60)%60) sec":"Game time was not recorded for this save."
        let date=(item["created"] as? Double).map{Date(timeIntervalSince1970:$0).formatted(date:.long,time:.standard)} ?? "Unknown date"
        saveDetails.stringValue="\(item["name"] as? String ?? "SNES game")\n\(item["kind"] as? String ?? "Save State") · \(item["source"] as? String ?? "")\n\(date)\n\(time)\nSnes9x 1.63 · Portable SNES state v1\n"+(item["unavailable"] as? String ?? "Transfers as a new save state. Existing progress is kept.")
    }
    @objc private func cancelSaveTransfer(){saveCancelled=true}
    #if TV_MANAGER_TEST
    @objc private func transferSave() {}
    #else
    @objc private func transferSave(){
        guard saveRows.indices.contains(savesTable.selectedRow) else{return}
        let item=saveRows[savesTable.selectedRow];saveCancelled=false;saveProgress.doubleValue=0
        run{[self] in
            cancelSaveButton.isHidden = false
            defer { cancelSaveButton.isHidden = true }
            guard let channel,let id=item["id"] as? String,let sha=item["game"] as? String,item["unavailable"]==nil else{throw NXDeviceLink.error("Choose a compatible save first.")}
            guard GameDocumentController.shared.gameDocuments.isEmpty else{throw NXDeviceLink.error("Close the Mac game before transferring saves. Your current game is unchanged.")}
            if let state=saveObjects[id] {
                let native=try Data(contentsOf:state.dataFileURL)
                let checkpoint=try NXSNESCheckpoint.make(gameID:sha,name:item["name"] as? String ?? "SNES game",created:state.timestamp ?? Date(),state:native)
                let data=try PropertyListEncoder().encode(checkpoint)
                _=try await channel.request(["action":"saveBegin","size":data.count,"sha256":NXDeviceLink.hash(data)])
                do {
                    var offset=0
                    while offset<data.count {if saveCancelled{throw NXDeviceLink.error("Transfer cancelled. Existing saves are unchanged.")};let end=min(offset+NXDeviceLink.chunk,data.count);_=try await channel.request(["action":"saveChunk","offset":offset,"data":data.subdata(in:offset..<end).base64EncodedString()]);offset=end;progress.doubleValue=Double(offset)/Double(data.count);saveProgress.doubleValue=progress.doubleValue;status.stringValue="Sending save · \(Int(progress.doubleValue*100))%"}
                    _=try await channel.request(["action":"saveFinish"])
                }catch{_=try? await channel.request(["action":"cancel"]);throw error}
                status.stringValue="Save state sent. Open Save States on Apple TV. Existing saves are unchanged."
            } else {
                guard let size=item["size"] as? Int,size>0,size<=20*1024*1024,let hash=item["sha256"] as? String else{throw NXDeviceLink.error("Invalid save metadata.")}
                var data=Data()
                while data.count<size{if saveCancelled{throw NXDeviceLink.error("Transfer cancelled. Existing saves are unchanged.")};let reply=try await channel.request(["action":"backupChunk","id":id,"offset":data.count]);guard let encoded=reply["data"] as? String,let bytes=Data(base64Encoded:encoded),!bytes.isEmpty,bytes.count<=NXDeviceLink.chunk,data.count+bytes.count<=size else{throw NXDeviceLink.error("Save transfer interrupted. Existing saves are unchanged.")};data.append(bytes);progress.doubleValue=Double(data.count)/Double(size);saveProgress.doubleValue=progress.doubleValue}
                guard NXDeviceLink.hash(data)==hash else{throw NXDeviceLink.error("Save checksum does not match.")}
                let checkpoint=try NXSNESCheckpoint.decode(data)
                guard checkpoint.gameID==sha else{throw NXDeviceLink.error("Save game identity changed. Refresh and retry.")}
                var match=saveROMs[sha]
                if match==nil {
                    for rom in games where rom.game?.system?.systemIdentifier=="openemu.system.snes" {
                        guard let source=rom.url else{continue}
                        if try await NetworkROMPreparation.shared.prepare(source:source,index:rom.archiveFileIndex?.intValue,retainedRoot:nil).sha256==sha{match=rom;break}
                    }
                }
                guard let rom=match,let md5=rom.md5,let context=OELibraryDatabase.default?.mainThreadContext else{throw NXDeviceLink.error("Import the matching SNES ROM into your Mac library first. SHA-256 must match.")}
                guard let core=OECorePlugin.corePlugin(bundleIdentifier:"org.openemu.SNES9x"),core.bundle.infoDictionary?["NXSNESCheckpointVersion"] as? Int==1 else{throw NXDeviceLink.error("Install the matching SNES core update before importing this portable save.")}
                // Durable byte-identical source, separate from the playable library copy.
                let root=URL.oeApplicationSupportDirectory.appendingPathComponent("Save Transfer Originals").appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
                try data.write(to:root.appendingPathComponent("Original.nxcheckpoint"),options:.atomic)
                let bundle=root.appendingPathComponent("Import.oesavestate")
                try FileManager.default.createDirectory(at:bundle,withIntermediateDirectories:true)
                try checkpoint.state.write(to:bundle.appendingPathComponent("State"),options:.atomic)
                let name="Apple TV · \(checkpoint.gameName) · \(checkpoint.created.formatted(date:.abbreviated,time:.shortened))"
                let metadata:[String:Any]=["Version":"1.0","Name":name,"ROM MD5":md5,"Core Identifier":core.bundleIdentifier,"Core Version":core.version,"Timestamp":checkpoint.created]
                try PropertyListSerialization.data(fromPropertyList:metadata,format:.xml,options:0).write(to:bundle.appendingPathComponent("Info.plist"),options:.atomic)
                guard OEDBSaveState.createSaveState(byImportingBundleURL:bundle,into:context,copy:true) != nil else{throw NXDeviceLink.error("Could not import the playable save. The original is backed up and existing saves are unchanged.")}
                try context.save();status.stringValue="Save imported. Open the game’s Save States and resume the Apple TV save. Existing saves are unchanged."
            }
            progress.doubleValue=1;saveProgress.doubleValue=1
            saveDetails.stringValue=status.stringValue
        }
    }
    #endif
    @objc private func backup() {
        backupStatus.stringValue = "Checking save changes…"
        run { [self] in
            try await backupSaves()
            backupStatus.stringValue = status.stringValue
            refreshBackups()
        }
    }
    private func backupSaves(showProgress: Bool = true) async throws{
        guard let channel else{throw NXDeviceLink.error("Connect to your Apple TV first.")}
        let root=URL.oeApplicationSupportDirectory.appendingPathComponent("Apple TV Backups").appendingPathComponent(deviceID)
        let backup=NXIncrementalSaveBackup(root:root)
        if showProgress { showActivity("Checking for changed saves…") } else { status.stringValue="Checking save changes…" }
        let known=try await Task.detached{try backup.knownHashes()}.value
        try Task.checkCancellation()
        let reply=try await channel.request(["action":"backupList","known_hashes":Array(known.prefix(3000))])
        do {
            guard let files=reply["files"] as? [[String:Any]],files.count<=1000 else{throw NXDeviceLink.error("Invalid backup list.")}
            var total=0,copied=0
            for (n,file) in files.enumerated(){
                try Task.checkCancellation()
                guard let id=file["id"] as? String,UUID(uuidString:id) != nil,let size=file["size"] as? Int,size>=0,size<=64*1024*1024,let sha=file["sha256"] as? String,NXIncrementalSaveBackup.validHash(sha) else{throw NXDeviceLink.error("Invalid save metadata.")}
                total+=size;guard total<=512*1024*1024 else{throw NXDeviceLink.error("Backup exceeds 512 MB.")}
                if await Task.detached(operation:{backup.contains(sha,size:size)}).value{continue}
                if showProgress { showActivity("Backing up saves · \(n+1) of \(files.count)", fraction: Double(n)/Double(files.count)) }
                var data=Data()
                while data.count<size{try Task.checkCancellation();let reply=try await channel.request(["action":"backupChunk","id":id,"offset":data.count]);guard let encoded=reply["data"] as? String,let chunk=Data(base64Encoded:encoded),!chunk.isEmpty,chunk.count<=NXDeviceLink.chunk,data.count+chunk.count<=size else{throw NXDeviceLink.error("Save backup was interrupted.")};data.append(chunk);if showProgress {progress.doubleValue=(Double(n)+Double(data.count)/Double(max(1,size)))/Double(max(1,files.count))}}
                let bytes=data
                try await Task.detached{try backup.store(bytes,hash:sha)}.value;copied+=1
            }
            if showProgress { showActivity("Finishing save backup…") }
            let changed=try await Task.detached{try backup.commit(files)}.value
            _=try await channel.request(["action":"backupDone"]);if showProgress {progress.doubleValue=1}
            updateBackupSummary()
            status.stringValue=copied>0 ? "Backed up \(copied) new or changed save files. Unchanged saves reused." : changed ? "Save inventory updated; existing backups reused." : "No save changes. Backup is up to date."
        }catch{_=try? await channel.request(["action":"backupDone"]);throw error}
    }
    @objc private func forceSendChanged() {
        #if !TV_MANAGER_TEST
        verifySelection()
        #endif
        table.reloadData()
        updateSelection()
    }
    #if TV_MANAGER_TEST
    @objc private func sendSelectedArtwork() {}
    #else
    private func consoleName(_ rom:OEDBRom)->String? {
        guard let system=rom.game?.system else {return nil}
        return NXTVConsole.name(system.name,id:system.systemIdentifier)
    }
    private func installed(_ rom:OEDBRom)->Bool {
        guard let record = verifiedGames[rom.objectID], remoteIDs.contains(record.sha) else { return false }
        return record.fingerprint == fingerprint(rom)
    }
    private func fingerprint(_ rom:OEDBRom)->String {
        guard let url=rom.url,let v=try? url.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey]) else{return ""}
        return "\(url.path)|\(v.fileSize ?? -1)|\(v.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(rom.archiveFileIndex?.intValue ?? -1)"
    }
    private func identify(_ rom:OEDBRom) async throws->String {
        let stamp=fingerprint(rom)
        guard !stamp.isEmpty else {throw NXDeviceLink.error("The game file is unavailable.")}
        if let cached=verifiedGames[rom.objectID],cached.fingerprint==stamp{return cached.sha}
        guard let source=rom.url else{throw NXDeviceLink.error("The game file is unavailable.")}
        let sha:String
        if ["openemu.system.scd","openemu.system.psx","openemu.system.dc"].contains(rom.game?.system?.systemIdentifier ?? "") {
            let check=Task.detached{try NXDiscBundle.packageHash(source)}
            sha=try await withTaskCancellationHandler(operation:{try await check.value},onCancel:{check.cancel()})
        }else if rom.game?.system?.systemIdentifier=="openemu.system.arcade" {
            sha=try await Task.detached{try NXDiscBundle.hashFile(source)}.value
        }else{sha=try await NetworkROMPreparation.shared.prepare(source:source,index:rom.archiveFileIndex?.intValue,retainedRoot:nil).sha256}
        guard stamp==fingerprint(rom) else{throw NXDeviceLink.error("The game changed while checking it. Try again.")}
        verifiedGames[rom.objectID]=(stamp,sha);return sha
    }
    private func verifySelection() {
        cancelSelectionCheck()
        // Sending always verifies the source. Preflight only serves to deselect
        // games already on this TV, so an empty TV requires no file access.
        guard !checked.isEmpty, !remoteIDs.isEmpty, forceSend.state == .off else { return }
        let candidates = filtered.filter { checked.contains($0.objectID) }
        selectionCheck = Task { [weak self] in
            guard let self else { return }
            var lastRefresh = ProcessInfo.processInfo.systemUptime
            for (index, rom) in candidates.enumerated() {
                guard !Task.isCancelled else { return }
                let hash = try? await identify(rom)
                guard !Task.isCancelled else { return }
                if let hash, remoteIDs.contains(hash) { checked.remove(rom.objectID) }
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastRefresh >= 0.1 {
                    selectionCount.stringValue = "Checking \(index + 1) of \(candidates.count)"
                    table.needsDisplay = true
                    lastRefresh = now
                }
                // Cached checks may never suspend. Give AppKit time to handle Clear.
                if index % 16 == 15 { await Task.yield() }
            }
            selectionCheck = nil
            table.reloadData()
            updateSelection()
        }
    }
    private func artwork(for game:OEDBGame)->Data {
        guard let url=game.boxImage?.imageURL,let image=NSImage(contentsOf:url) else{return Data()}
        // Send the embedded library image itself whenever it fits. This keeps
        // mod bands and user-supplied covers exactly as stored on the Mac.
        if let bytes=try? Data(contentsOf:url),bytes.count<=4*1024*1024{return bytes}
        let size=image.size,scale=min(1,1024/max(size.width,size.height))
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: max(1, Int(size.width * scale)),
                pixelsHigh: max(1, Int(size.height * scale)), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return Data() }
        NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bitmap)
        image.draw(in:NSRect(x:0,y:0,width:CGFloat(bitmap.pixelsWide),height:CGFloat(bitmap.pixelsHigh)));NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using:.png,properties:[:]) ?? Data()
    }
    private enum GameStep {
        case prepare, begin, upload, finish, artwork
    }

    private static let missingArcade = "This Apple TV's arcade engines don't include this game."

    private func skipReason(for error: Error, at step: GameStep) -> String? {
        var cause: Error? = error
        while let current = cause {
            if current is CancellationError { return nil }
            let ns = current as NSError
            if (ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError)
                || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOSPC))
            {
                return nil
            }
            cause = ns.userInfo[NSUnderlyingErrorKey] as? Error
        }
        let message = error.localizedDescription
        let info = (error as NSError).userInfo
        let remote = info["NXRemoteReply"] as? Bool == true
        if let code = info["NXGameErrorCode"] as? String {
            if step == .upload && !remote && code == "sourceRead" { return message }
            guard remote else { return nil }
            switch step {
            case .begin:
                if code == "arcadeUnavailable" { return Self.missingArcade }
                return ["invalidGame", "mediaSize"].contains(code) ? message : nil
            case .finish, .artwork:
                return ["invalidGame", "mediaSize", "invalidArtwork", "gameConflict"].contains(code) ? message : nil
            default: return nil
            }
        }
        // Only preparation consists entirely of local work.
        if step == .prepare && !remote { return message }
        guard remote else { return nil }
        // Even peers advertising game_errors_v1 may send an uncoded refusal.
        switch step {
        case .begin:
            if message
                == "This arcade driver is unavailable on this device. Check the original ZIP name and the supported driver list."
            {
                return Self.missingArcade
            }
            return [
                "Game media exceeds this system’s size limit.",
                "Unsupported game system or invalid game metadata. Check the enabled cores on this device.",
            ].contains(message) ? message : nil
        case .finish:
            return [
                "Artwork is not a valid image.", "Invalid downloaded game metadata.",
                "An existing game file differs. It was kept unchanged.", "Invalid game metadata or unsupported system.",
            ].contains(message) ? message : nil
        default: return nil
        }
    }

    private func cancelItem(on channel: NXDeviceChannel) async throws {
        let reply = try await channel.request(["action": "cancel"])
        guard reply["ok"] as? Bool == true else {
            throw NXDeviceLink.error("Apple TV did not confirm cancellation of the transfer.")
        }
    }

    private func updateArtwork(_ art: Data, sha: String, channel: NXDeviceChannel) async throws {
        guard !art.isEmpty, art.count <= 4 * 1024 * 1024 else {
            throw NXDeviceLink.error("No readable library artwork is available for this game.")
        }
        _ = try await channel.request(["action": "artworkBegin", "id": sha, "size": art.count, "sha256": NXDeviceLink.hash(art)])
        do {
            var offset = 0
            while offset < art.count {
                try Task.checkCancellation()
                let end = min(offset + NXDeviceLink.chunk, art.count)
                _ = try await channel.request([
                    "action": "artworkChunk", "offset": offset, "data": art.subdata(in: offset..<end).base64EncodedString()
                ])
                offset = end
            }
            let received = try await channel.request(["action": "artworkFinish"])
            guard received["artwork_sha256"] as? String == NXDeviceLink.hash(art) else {
                throw NXDeviceLink.error(
                    "The TV did not confirm the artwork checksum. Update Preview 71 and try Update Artwork again.")
            }
        } catch {
            do { try await cancelItem(on: channel) } catch {
                // A failed cancel is never an artwork refusal, even if the peer supplied a code.
                throw NXDeviceLink.error(error.localizedDescription)
            }
            throw error
        }
    }
    @objc private func sendSelectedArtwork(){
        let requested = selectedTVGames
        run(initialActivity:"Checking selected games…"){[self] in
            guard let channel,!requested.isEmpty else {throw NXDeviceLink.error("Connect and select games first.")}
            let targets=remoteGames.filter { requested.contains($0["id"] as? String ?? "") }
            let systems=Set(targets.compactMap{$0["system"] as? String})
            let titles=Set(targets.compactMap{$0["name"] as? String})
            let candidates=games.filter { systems.contains(consoleName($0) ?? "") }
            var remaining=requested, selected=[OEDBRom]()
            // Try title matches first, then handle renamed games and cold caches by content.
            for exact in [true,false] {
                for (index,rom) in candidates.enumerated() {
                    if remaining.isEmpty {break}
                    guard titles.contains(rom.game?.displayName ?? "") == exact else {continue}
                    if index % 16 == 0 {await Task.yield()}
                    guard self.channel === channel else {throw CancellationError()}
                    if let sha=try? await identify(rom),remaining.remove(sha) != nil {selected.append(rom)}
                }
            }
            guard remaining.isEmpty else {throw NXDeviceLink.error("No identical ROM was found on this Mac for every selected game. Check the local files and game revisions.")}
            guard self.channel === channel else {throw CancellationError()}
            for (index,rom) in selected.enumerated(){
                guard let game=rom.game else{continue}
                let sha=try await identify(rom),art=artwork(for:game)
                guard requested.contains(sha) else { throw NXDeviceLink.error("The selected game changed. Refresh the TV library.") }
                showActivity("Sending artwork · \(index+1) of \(selected.count) · \(game.displayName)", fraction: Double(index)/Double(selected.count))
                try await updateArtwork(art,sha:sha,channel:channel)
                progress.doubleValue=Double(index+1)/Double(selected.count)
            }
            try await loadInventory()
            status.stringValue="Artwork updated and verified for \(selected.count) \(selected.count==1 ? "game":"games") on \(displayName(selectedService)). ROMs and saves were not resent."
        }
    }
    #endif
    @objc private func sendGames() {
        if coreMode {
            sendFirmware()
            return
        }
        #if !TV_MANAGER_TEST
        let selected = games.filter { checked.contains($0.objectID) }
        let force = forceSend.state == .on
        run(gameCopy: true) { [self] in
            let total = selected.count
            var sent = 0
            var alreadyThere = 0
            @MainActor func updateCounts() {
                let processed = sent + alreadyThere + skippedGames.count
                progress.doubleValue = Double(processed) / Double(max(1, total))
                copySummary =
                    "\(processed) of \(total) processed · \(sent) sent · \(alreadyThere) already on Apple TV · \(skippedGames.count) skipped"
                selectionCount.stringValue = copySummary
            }
            updateCounts()
            guard let channel, !selected.isEmpty else { throw NXDeviceLink.error("Connect and select games to send.") }
            try Task.checkCancellation()
            try await backupSaves(showProgress: false)
            let started = ProcessInfo.processInfo.systemUptime
            var sentBytes = 0
            var installedIDs = remoteIDs
            for (index, rom) in selected.enumerated() {
                try Task.checkCancellation()
                guard self.channel === channel else { throw NXDeviceLink.error("Apple TV disconnected.") }
                let title = rom.game?.displayName ?? "Game \(index + 1) of \(total)"
                let filename = rom.url?.lastPathComponent ?? "—"
                let current = "\(index + 1) of \(total) · \(title)"
                var step = GameStep.prepare
                var active = false
                @MainActor func markProcessed() {
                    checked.remove(rom.objectID)
                    updateCounts()
                    table.needsDisplay = true
                }
                do {
                    guard let source = rom.url, let game = rom.game else {
                        throw NXDeviceLink.error("Game \(index + 1) of \(total) is unavailable")
                    }
                    status.stringValue = "Preparing \(current)"
                    let support = gameSupport(rom)
                    let originalSystem = game.system?.systemIdentifier
                    let arcade = originalSystem == "openemu.system.arcade"
                    guard support.selectable else {
                        if arcade {
                            throw NXDeviceLink.error(arcadeDriver(rom) == nil ? support.label : Self.missingArcade)
                        }
                        throw NXDeviceLink.error("This TV core is not available yet.")
                    }
                    let stamp = fingerprint(rom)
                    let disc = ["openemu.system.scd", "openemu.system.psx", "openemu.system.dc"].contains(
                        game.system?.systemIdentifier ?? "")
                    if game.system?.systemIdentifier == "openemu.system.dc", source.pathExtension.lowercased() != "gdi" {
                        throw NXDeviceLink.error("Dreamcast needs a GDI file with its BIN and RAW tracks.")
                    }
                    if game.system?.systemIdentifier == "openemu.system.psx", source.pathExtension.lowercased() != "cue" {
                        throw NXDeviceLink.error(
                            "PlayStation TV playback currently needs a CUE/BIN disc set. Choose its CUE file; CHD, ISO and playlists are not supported yet."
                        )
                    }
                    let driver = arcade ? arcadeDriver(rom) : nil
                    let payload: URL
                    let sha: String
                    let size: Int
                    if disc {
                        let preparation = Task.detached { try NXDiscBundle.prepare(source) }
                        let prepared = try await withTaskCancellationHandler(
                            operation: { try await preparation.value }, onCancel: { preparation.cancel() })
                        payload = prepared.url
                        sha = prepared.sha256
                        size = prepared.size
                    } else if arcade {
                        payload = source
                        size = (try source.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                        sha = try await Task.detached { try NXDiscBundle.hashFile(source) }.value
                    } else {
                        let prepared = try await NetworkROMPreparation.shared.prepare(
                            source: source, index: rom.archiveFileIndex?.intValue, retainedRoot: nil)
                        payload = prepared.url
                        sha = prepared.sha256
                        size = (try payload.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                    }
                    defer { if disc { try? FileManager.default.removeItem(at: payload) } }
                    try Task.checkCancellation()
                    guard size > 0,
                        size
                            <= (disc
                                ? NXDiscBundle.maximum + 32780
                                : (arcade ? 256 : game.system?.systemIdentifier == "openemu.system.n64" ? 64 : 32) * 1024 * 1024)
                    else {
                        throw NXDeviceLink.error(
                            "Arcade ZIPs support up to 256 MB, N64 cartridges 64 MB, other cartridges 32 MB and discs 2 GB.")
                    }
                    guard !stamp.isEmpty, stamp == fingerprint(rom) else {
                        throw NXDeviceLink.error("The game changed while preparing it. Try again.")
                    }
                    verifiedGames[rom.objectID] = (stamp, sha)
                    let art = artwork(for: game)
                    if game.boxImage?.imageURL != nil && art.isEmpty {
                        throw NXDeviceLink.error(
                            "The library cover could not be read. The game has not been sent; restore its artwork and try again."
                        )
                    }
                    guard art.count <= 4 * 1024 * 1024 else { throw NXDeviceLink.error("Artwork exceeds 4 MB.") }
                    guard let system = game.system, self.tvSupported(system.systemIdentifier) else {
                        throw NXDeviceLink.error("This TV core is not available yet.")
                    }
                    guard rom.game === game, game.displayName == title, rom.url == source,
                        system.systemIdentifier == originalSystem,
                        gameSupport(rom).selectable, !arcade || driver == arcadeDriver(rom)
                    else {
                        throw NXDeviceLink.error("The selected game changed. Refresh the TV library.")
                    }
                    try Task.checkCancellation()
                    if !force && installedIDs.contains(sha) {
                        if !art.isEmpty {
                            step = .artwork
                            try await updateArtwork(art, sha: sha, channel: channel)
                        }
                        alreadyThere += 1
                        markProcessed()
                        continue
                    }
                    var metadata: [String: Any] = [
                        "id": sha, "name": game.displayName, "system": system.name, "systemIdentifier": system.systemIdentifier,
                        "summary": String((game.gameDescription ?? "").prefix(8000)), "players": arcade ? 1 : 2,
                        "rom": sha + "."
                            + ([
                                "openemu.system.arcade": "zip", "openemu.system.snes": "sfc", "openemu.system.nes": "nes",
                                "openemu.system.fds": "fds", "openemu.system.psx": "nxdisc", "openemu.system.dc": "nxdisc",
                                "openemu.system.lynx": "lnx", "openemu.system.scd": "nxdisc", "openemu.system.sg": "md",
                                "openemu.system.sms": "sms", "openemu.system.gg": "gg", "openemu.system.sg1000": "sg",
                                "openemu.system.gb": "gb", "openemu.system.gba": "gba"
                            ][system.systemIdentifier] ?? "rom")
                    ]
                    if let driver { metadata["arcadeDriver"] = driver }
                    let input = try FileHandle(forReadingFrom: payload)
                    defer { try? input.close() }
                    step = .begin
                    try Task.checkCancellation()
                    let capabilities = try await channel.request([
                        "action": "begin", "game": metadata, "rom_size": size, "art_size": art.count
                    ])
                    active = true
                    step = .upload
                    status.stringValue = "Sending \(current)"
                    var lastUpdate = 0.0
                    try await channel.uploadGame(
                        rom: input, size: size, artwork: art, binary: capabilities["binary_chunks"] as? Bool == true
                    ) { acknowledged in
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - lastUpdate >= 0.25 && !Task.isCancelled {
                            let rate = Double(sentBytes + acknowledged) / max(0.001, now - started) / 1_000_000
                            let fraction = Double(acknowledged) / Double(size + art.count)
                            progress.doubleValue = (Double(index) + 0.9 * fraction) / Double(total)
                            status.stringValue =
                                "Sending \(current) · \(Int(fraction*100))% · \(String(format: "%.1f", rate)) MB/s average"
                            lastUpdate = now
                        }
                    }
                    sentBytes += size + art.count
                    status.stringValue = "Verifying \(current)"
                    step = .finish
                    let received = try await channel.request(
                        ["action": "finish", "report_progress": true],
                        verification: { [weak self] percent in
                            self?.progress.doubleValue = (Double(index) + 0.9 + 0.001 * Double(percent)) / Double(total)
                            self?.status.stringValue = "Verifying \(current) · \(percent)%"
                        })
                    active = false
                    guard received["artwork_sha256"] as? String == NXDeviceLink.hash(art) else {
                        throw NXDeviceLink.error(
                            "The ROM arrived, but its cover was not confirmed. Update the TV app and choose Update Artwork.")
                    }
                    installedIDs.insert(sha)
                    sent += 1
                    markProcessed()
                    if received["background"] as? Bool == true {
                        // The TV can suspend immediately after acknowledging this game.
                        // Don't issue another request or lose the remaining selection.
                        guard self.channel === channel else {
                            status.stringValue = copySummary + " · Apple TV went into the background."
                            return
                        }
                        var confirmed = metadata
                        confirmed["artwork_sha256"] = NXDeviceLink.hash(art)
                        remoteGames = remoteGames.filter { $0["id"] as? String != sha } + [NXTVConsole.normalized(confirmed)]
                        UserDefaults.standard.set(remoteGames, forKey: "NXTVInventory-" + deviceID)
                        table.reloadData()
                        let remaining = total - index - 1
                        status.stringValue =
                            copySummary + " · Apple TV went into the background."
                            + (remaining == 0
                                ? " · Copy complete. Refresh Library when the TV app is open."
                                : " · Reopen the TV app to send the remaining \(remaining) games.")
                        return
                    }
                } catch {
                    guard !Task.isCancelled, let reason = skipReason(for: error, at: step) else {
                        if active { try? await cancelItem(on: channel) }
                        try Task.checkCancellation()
                        throw error
                    }
                    if active { try await cancelItem(on: channel) }
                    try Task.checkCancellation()
                    guard self.channel === channel else { throw NXDeviceLink.error("Apple TV disconnected.") }
                    skippedGames.append((title, filename, reason))
                    markProcessed()
                }
            }
            try Task.checkCancellation()
            cancelCopyButton.isEnabled = false
            forceSend.state = .off
            status.stringValue = "\(total) of \(total) processed · Refreshing TV library…"
            try await loadInventory(afterCopy: true)
            guard self.channel === channel else { throw NXDeviceLink.error("Apple TV disconnected.") }
            showPage(.television)
            progress.doubleValue = 1
            status.stringValue = copySummary
        }
        #endif
    }
}
