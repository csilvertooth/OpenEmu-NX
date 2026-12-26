// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
import Cocoa
import CoreData
import Network
import QuartzCore
import Darwin
import OpenEmuSystem
import OpenEmuBase

private final class NXHostChoice: NSButton {
    var chosen = false { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let tint = chosen ? NXDesign.accent : NXDesign.secondary
        let icon = image?.withSymbolConfiguration(.init(paletteColors: [tint]))
        icon?.draw(in: NSRect(x: 16, y: bounds.midY - 12, width: 24, height: 24),
                   from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.5, respectFlipped: true, hints: nil)
        let width = max(1, bounds.width - 96)
        let size = attributedTitle.boundingRect(with: NSSize(width: width, height: 90), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).size
        attributedTitle.draw(with: NSRect(x: 48, y: floor(bounds.midY - size.height / 2),
                                          width: width, height: ceil(size.height)), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let circle = NSRect(x: bounds.maxX - 32, y: bounds.midY - 8, width: 16, height: 16)
        (chosen ? NXDesign.accent : NXDesign.secondary).set()
        let outline = NSBezierPath(ovalIn: circle)
        outline.lineWidth = 1.5
        outline.stroke()
        if chosen { NSBezierPath(ovalIn: circle.insetBy(dx: 4, dy: 4)).fill() }
    }
}

// Native rendering of the 320 × 64 host and lobby banner in docs/mac-netplay.html.
private final class NXNetworkBanner: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        NSBezierPath(roundedRect: bounds, xRadius: 13, yRadius: 13).addClip()
        context.saveGState()
        context.scaleBy(x: bounds.width / 320, y: bounds.height / 64)
        context.setShouldAntialias(false)
        func color(_ rgb: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        func block(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int) {
            context.setFillColor(color(rgb).cgColor)
            context.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        NSGradient(colors: [color(0x28205f), color(0x8953ce), color(0xfb91a3)])?
            .draw(in: NSRect(x: 0, y: 0, width: 320, height: 48), angle: 90)
        for i in 0..<48 { block(i * 73 % 320, i * i * 7 % 29, 1, 1, 0xe7d1ff) }
        for y in -16..<16 where y < 3 || y % 4 != 0 {
            let radius = Int(sqrt(Double(256 - y * y)).rounded())
            block(241 - radius, 27 + y, radius * 2, 1, y < 0 ? 0xfff1b8 : 0xffb281)
        }
        for x in 0..<320 {
            let t = Double(x)
            let ridge = 32 + sin(t * 0.1) * 5 + sin(t * 0.23) * 2 + cos(t * 0.039) * 5
            block(x, Int(ridge.rounded()), 1, 40, 0x523686)
            block(x, Int(39 + cos(t * 0.15) * 4 + sin(t * 0.07) * 3), 1, 30, 0x281e51)
        }
        for y in 0..<22 {
            let width = 4 + Int(Double(y) * 2.45)
            let x = 241 + Int((sin(Double(y) / 6) * 7).rounded())
            block(0, 42 + y, 320, 1, y % 4 == 0 ? 0x483576 : 0x392664)
            block(x - width - 4, 42 + y, width * 2 + 8, 1, y % 6 < 3 ? 0xf08aaa : 0xffe4ce)
            block(x - width, 42 + y, width * 2, 1, 0x211e3c)
            if y % 8 < 4 { block(x, 42 + y, 1 + y / 9, 1, 0xfff0b6) }
        }
        for pole in [179, 301] {
            block(pole, 21, 2, 31, 0x14162b)
            for x in 0..<6 {
                for y in 0..<4 {
                    block(pole + (pole > 250 ? -18 : 2) + x * 3, 21 + y * 3, 3, 3,
                          (x + y) % 2 == 0 ? 0xf7eafa : 0x282345)
                }
            }
        }
        context.restoreGState()
        NSGradient(colors: [color(0x18152d), color(0x1d1737).withAlphaComponent(0.92), .clear])?
            .draw(from: .zero, to: NSPoint(x: bounds.width * 0.74, y: 0), options: [])
    }
}

private final class NetworkPlayNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Only bounded, typed progress crosses from the file reader to the UI actor.
private struct NetworkPlayProgress: Sendable {
    let resumed: UInt64
    let total: UInt64
    let confirmed: UInt64
    let videoFrames: UInt64
    let saved: UInt64
    let saveError: String
    let lobbyReconnecting: Bool
    let networkRoute: String
    let networkRTT: Int
    let lobbyReady: Bool
    let connectionStage: String
    let connectionPlayers: String

    nonisolated static func read(_ url: URL) -> NetworkPlayProgress? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        // Reports are a few KB. A partial atomic replacement or malformed report
        // is ignored until the next poll rather than presented as a game error.
        guard let data = try? handle.read(upToCount: 65_537), data.count <= 65_536,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func number(_ key: String) -> UInt64 { (object[key] as? NSNumber)?.uint64Value ?? 0 }
        return NetworkPlayProgress(resumed: number("resume_frame"), total: number("resume_total"),
                                   confirmed: number("confirmed_frame"), videoFrames: number("received_video_frames"),
                                   saved: number("save_completed_frame"),
                                   saveError: String((object["save_error"] as? String ?? "").prefix(512)),
                                   lobbyReconnecting: object["lobby_reconnecting"] as? Bool ?? false,
                                   networkRoute: object["network_route"] as? String ?? "connecting",
                                   networkRTT: (object["network_rtt_ms"] as? NSNumber)?.intValue ?? -1,
                                   lobbyReady: object["lobby_ready"] as? Bool == true,
                                   connectionStage: String((object["connection_stage"] as? String ?? "").prefix(512)),
                                   connectionPlayers: String((object["connection_players"] as? String ?? "").prefix(1024)))
    }
}

// Network input uses the same responder and live bindings as local emulation.
// Local player one is mapped to this machine's negotiated network slot.
private final class NetworkInputResponder: OESystemResponder, OESystemResponderClient, OESystemBindingsObserver {
    private var bindings: OESystemBindings?
    private var monitor: Any?
    private var memory: UnsafeMutableRawPointer?
    private var mask: UInt32 = 0
    private var frameCallback: ((TimeInterval) -> Void)?
    private var timer: Timer?
    let inputURL: URL

    private let inputBytes: Int
    func startDirectGame() {
        guard inputBytes == 520 else { return }
        memory?.storeBytes(of: UInt32(1), toByteOffset: 516, as: UInt32.self)
    }
    init(system: OESystemController, managedLobby: Bool) throws {
        inputBytes = managedLobby ? 520 : 516
        inputURL = FileManager.default.temporaryDirectory.appendingPathComponent("nx-input-" + UUID().uuidString)
        super.init(controller: system)
        let fd = Darwin.open(inputURL.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { Darwin.close(fd) }
        guard ftruncate(fd, off_t(inputBytes)) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let ptr = mmap(nil, inputBytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
        guard ptr != MAP_FAILED, let ptr else { throw CocoaError(.fileWriteUnknown) }
        memory = ptr; ptr.initializeMemory(as: UInt8.self, repeating: 0, count: inputBytes)
        client = self
        bindings = OEBindingsController.default.systemBindings(for: system)
        bindings?.add(self)
        monitor = OEDeviceManager.shared.addGlobalEventMonitorHandler { [weak self] _, event in
            if event.type.rawValue != 4 { self?.handle(event) }
            return true
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.frameCallback?(1.0 / 60)
        }
    }
    required init?(coder: NSCoder) { fatalError("Not used") }
    func stop() {
        timer?.invalidate(); timer = nil
        if let monitor { OEDeviceManager.shared.removeMonitor(monitor) }; monitor = nil
        bindings?.remove(self); bindings = nil
        if let memory { memory.storeBytes(of: UInt32(0), as: UInt32.self); munmap(memory, inputBytes) }; memory = nil
        try? FileManager.default.removeItem(at: inputURL)
    }
    override func pressEmulatorKey(_ key: OESystemKey) {
        guard key.player == 1, key.key < 12 else { return }
        mask |= UInt32(1) << key.key; memory?.storeBytes(of: mask, as: UInt32.self)
    }
    override func releaseEmulatorKey(_ key: OESystemKey) {
        guard key.player == 1, key.key < 12 else { return }
        mask &= ~(UInt32(1) << key.key); memory?.storeBytes(of: mask, as: UInt32.self)
    }
    func systemBindings(_ sender: OESystemBindings, didSetEvent event: OEHIDEvent, forBinding binding: OEBindingDescription, playerNumber: UInt) {
        if event.type.rawValue == 4 {
            if playerNumber == 1, let key = binding as? OEKeyBindingDescription,
               key.index < 12, event.virtualKeyCode < 128 {
                memory?.storeBytes(of: UInt32(1) << key.index, toByteOffset: 4 + Int(event.virtualKeyCode) * 4, as: UInt32.self)
            }
            return
        }
        systemBindingsDidSetEvent(event, forBinding: binding, playerNumber: playerNumber)
    }
    func systemBindings(_ sender: OESystemBindings, didUnsetEvent event: OEHIDEvent, forBinding binding: OEBindingDescription, playerNumber: UInt) {
        mask = 0; memory?.storeBytes(of: mask, as: UInt32.self)
        if event.type.rawValue == 4 {
            if playerNumber == 1, event.virtualKeyCode < 128 {
                memory?.storeBytes(of: UInt32(0), toByteOffset: 4 + Int(event.virtualKeyCode) * 4, as: UInt32.self)
            }
            return
        }
        systemBindingsDidUnsetEvent(event, forBinding: binding, playerNumber: playerNumber)
    }
    func perform(_ block: @escaping () -> Void) { block() }
    func setFrameCallback(_ block: @escaping (TimeInterval) -> Void) { frameCallback = block }
    func fastForward(_ flag: Bool) {}
    func fastForward(atSpeed speed: CGFloat) {}
    func rewind(_ flag: Bool) {}
    func rewind(atSpeed speed: CGFloat) {}
    func slowMotion(atSpeed speed: CGFloat) {}
    func stepFrameForward() {}
    func stepFrameBackward() {}
}

// Identifier fields must not open prose-completion panels. AppKit's
// automaticTextCompletionEnabled controls Touch Bar candidates, not the regular
// completion panel, so also suppress the documented NSCompletion entry points.
@MainActor
private final class NetworkPlayIdentifierEditor: NSTextView {
    func configurePlainInput() {
        isRichText = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        enabledTextCheckingTypes = 0
        if #available(macOS 14.0, *) { inlinePredictionType = .no }
        if #available(macOS 15.0, *) {
            writingToolsBehavior = .none
            mathExpressionCompletionType = .no
        }
    }

    override func becomeFirstResponder() -> Bool {
        // NSTextField configures its field editor after requesting it from the
        // window delegate. Apply the policy at editing time, not only at init.
        configurePlainInput()
        let accepted = super.becomeFirstResponder()
        configurePlainInput()
        return accepted
    }

    // AppKit may reapply the user's text preferences after first responder
    // setup. Keep these policies fixed for identifiers rather than allowing
    // a later field-editor configuration to re-enable suggestion panels.
    override var isAutomaticTextCompletionEnabled: Bool {
        get { false }
        set { super.isAutomaticTextCompletionEnabled = false }
    }
    override var isAutomaticSpellingCorrectionEnabled: Bool {
        get { false }
        set { super.isAutomaticSpellingCorrectionEnabled = false }
    }
    @available(macOS 14.0, *)
    override var inlinePredictionType: NSTextInputTraitType {
        get { .no }
        set { super.inlinePredictionType = .no }
    }
    override var rangeForUserCompletion: NSRange { NSRange(location: NSNotFound, length: 0) }
    override func complete(_ sender: Any?) {}
    override func completions(forPartialWordRange charRange: NSRange,
                              indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? { [] }
    override func updateCandidates() {}
}

// The wizard recommends the same cores the Network Play runtime actually uses.
enum NetworkPlayCore {
    private static let profiles = [
        ("openemu.system.snes", "SNES9x"),
        ("openemu.system.nes", "Nestopia"),
        ("openemu.system.sg", "GenesisPlus"),
        ("openemu.system.gba", "mGBA")
    ]
    static let consoles = profiles.map { $0.0 }

    static func name(for system: String) -> String? {
        profiles.first { $0.0 == system }?.1
    }

    // Runtime profiles this Mac can play. An unknown one is never assumed to be SNES.
    static func system(forProfile profile: String) -> String? {
        switch profile {
        case "snes9x-1.63-smk-ntsc-v1-abi1", "snes9x-1.63-general-v2-abi1",
             "snes9x-1.63-mp3-v1-abi1", "snes9x-1.63-mp4-v1-abi1", "snes9x-1.63-mp5-v1-abi1":
            return "openemu.system.snes"
        default: break
        }
        let parts = profile.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "oe1", parts[2].utf8.count == 64,
              parts[2].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        switch parts[1] {
        case "nes": return "openemu.system.nes"
        case "sg": return "openemu.system.sg"
        case "gbalink": return "openemu.system.gba"
        default: return nil
        }
    }

    static func fileExtension(for system: String) -> String? {
        switch system {
        case "openemu.system.snes": return ".sfc"
        case "openemu.system.nes": return ".nes"
        case "openemu.system.sg": return ".gen"
        case "openemu.system.gba": return ".gba"
        default: return nil
        }
    }
}

@MainActor
final class NetworkPlayController: NSObject, NSMenuItemValidation, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static let shared = NetworkPlayController()
    private let defaults = UserDefaults.standard
    private let prefix = "networkPlay."
    private lazy var identifierEditor: NetworkPlayIdentifierEditor = {
        let editor = NetworkPlayIdentifierEditor()
        editor.isFieldEditor = true
        editor.configurePlainInput()
        return editor
    }()
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard let field = client as? NSTextField,
              sender !== panel || [title, name, hostName, invite].contains(where: { $0 === field }) else { return nil }
        return identifierEditor
    }
    private var panel: NSWindow!
    private let tabs = NSTabView(frame: NSRect(x: 0, y: 0, width: 752, height: 320))
    private var designNavigation: [NXDesignButton] = []
    private let navigation = NSSegmentedControl(labels: ["Host Game", "Join Game", "Relays", "Profile", "Settings"], trackingMode: .selectOne, target: nil, action: nil)
    private let romMatch = NSTextField(wrappingLabelWithString: "")
    private let keepUncompressed = NXDesignCheckbox(checkboxWithTitle: "Keep uncompressed copies for netplay", target: nil, action: nil)
    private var verifiedSHA: String?
    private var downloadButton: NSButton!
    private var directDownloadButton: NSButton!
    private var exportButton: NSButton!
    private var directoryRefreshing = false
    private var operationError: String?
    private let navigationRow = NSView()
    private let hostSummary = NSTextField(wrappingLabelWithString: "")
    private let publicCount = NSTextField(labelWithString: "")
    private let relayCount = NSTextField(labelWithString: "")
    private let profileHint = NSTextField(wrappingLabelWithString: "")
    private let profileStatus = NSTextField(labelWithString: "")
    private let lobbyHeading = NSTextField(labelWithString: "")
    private let lobbyPlayers = NSTextField(wrappingLabelWithString: "")
    private let directAddress = NSComboBox(frame: .zero)
    private let directPort = NSTextField(string: "27888")
    private let directCode = NSTextField(string: "")
    private let hostPort = NSTextField(string: "27888")
    private var hostChoices: [NSButton] = []
    private var hostSettingsButton: NSButton!
    private var joinProfileButton: NSButton!
    private var spectateButton: NSButton!
    private var emptyGames: NSView!
    private var publicGames: NSScrollView!
    private var directFields: NSView!
    private var hero: NSView!
    private var actionBar: NSView!
    private let name = NSTextField(string: "")
    private let hostName = NSTextField(string: "")
    private let endpoint = NSTextField(string: "")
    private let route = NSPopUpButton()
    private let stunProvider = NSPopUpButton()
    private let customSTUN = NSTextField(string: "")
    private let networkResult = NSTextField(wrappingLabelWithString: "Check this network before playing. Direct connectivity is confirmed when both players connect.")
    private var networkCheckRunning = false
    private var liveRoute = "connecting"
    private var liveRTT = -1
    private let delay = NSPopUpButton()
    private let title = NSTextField(string: "")
    private let playerLimit = NSPopUpButton()
    private var joiningPlayerCount: Int?
    private var selectedPlayerCount: Int {
        room?["capacity"] as? Int ?? joiningPlayerCount ?? (selectedROM?.game?.system?.systemIdentifier == "openemu.system.snes" ? max(2, playerLimit.indexOfSelectedItem + 2) : 2)
    }
    private let publicRoom = NXDesignCheckbox(checkboxWithTitle: "List this game publicly", target: nil, action: nil)
    private let protectedRoom = NXDesignCheckbox(checkboxWithTitle: "Require a room password", target: nil, action: nil)
    private let password = NSSecureTextField(string: "")
    private let shareROM = NXDesignCheckbox(checkboxWithTitle: "Allow game downloads for players", target: nil, action: nil)
    private let directShareROM = NXDesignCheckbox(checkboxWithTitle: "Allow game downloads for players", target: nil, action: nil)
    private var transferProcess: Process?
    private let transferProgress = NSProgressIndicator()
    private var promptedROMRequests = Set<String>()
    private var connectPulseActive = false
    private let cancelTransferButton = NXDesignButton(title: "Cancel ROM Transfer", target: nil, action: nil)
    private let spectators = NXDesignCheckbox(checkboxWithTitle: "Allow spectators", target: nil, action: nil)
    private let spectatorLimit = NSPopUpButton()
    private let invite = NSTextField(string: "")
    private let joinPassword = NSSecureTextField(string: "")
    private let joinRole = NSPopUpButton()
    private let roomList = NSTableView()
    private let relayTable = NSTableView()
    private let relayPicker = NSPopUpButton()
    private let joiningMode = NSSegmentedControl(labels:["Public Games","Direct Connect"],trackingMode:.selectOne,target:nil,action:nil)
    private var lobbyJoiningViews:[NSView]=[]
    private let hostingMode = NSSegmentedControl(labels: ["Direct Connect", "Lobby"], trackingMode: .selectOne, target: nil, action: nil)
    private var directHosting: Bool { hostingMode.selectedSegment == 0 }
    private var relays: [[String: String]] = []
    private var relayStatus: [String: String] = [:]
    private var catalogMessage = ""
    private var directoryURL: URL? { (Bundle.main.object(forInfoDictionaryKey: "NXRelayDirectoryURL") as? String).flatMap(URL.init(string:)) }

    private let gameLabel = NSTextField(wrappingLabelWithString: "Choose a game from your OpenEmu library.")
    private let gameSubtitle = NSTextField(labelWithString: "")
    private let gameValidation = NSTextField(wrappingLabelWithString: "")
    private var selectionRevision = UUID()
    private let status = NSTextField(wrappingLabelWithString: "Not connected to a room.")
    private let roomStatus = NSTextField(wrappingLabelWithString: "")
    private var operationButtons: [NSButton] = []
    private var leaveButton: NSButton!
    private var directSpectators = false
    private var directSpectatorLimit = 4
    private var copyWatchButton: NSButton!
    private var copyButton: NSButton!
    private var updateButton: NSButton!
    private var chooseButton: NSButton!
    private var saveButton: NSButton!
    private var launchButton: NSButton!
    private var resumeGameButton: NSButton!
    private var newGameButton: NSButton!
    private let resumeLabel = NSTextField(wrappingLabelWithString: "")
    private var resumeURL: URL?
    private var currentAutosaveURL: URL?
    private var gameProcess: Process?
    private var networkInput: NetworkInputResponder?
    private var gameStopping = false
    private var lastGameError: String?
    private var gameMessage: String?
    private var progressTask: Task<Void, Never>?
    private var progressID: UUID?
    private var progressURL: URL?
    private var lastSavedFrame: UInt64 = 0
    private var selectedROM: OEDBRom?
    private var libraryBrowser: NetworkPlayLibraryBrowser?
    private var room: [String: Any]?
    private var standalonePublicAddress:String?
    private var standaloneAddressLookup=false
    private weak var standaloneCodeField:NSTextField?
    private weak var standaloneAddressField:NSTextField?
    private weak var standalonePortField:NSTextField?
    private var standaloneDNS=false
    private var standaloneAddresses=["",""]
    private var standaloneConfiguration: [String: Any]?
    private let standaloneAddressInfo = NSTextField(wrappingLabelWithString: "Public IP: not checked. Direct Connect needs no lobby or relay.")
    private var memberToken = ""
    private var activeEndpoint: URL?
    private var listedRooms: [[String: Any]] = []
    private var roomHeartbeatNanoseconds: UInt64 = 20_000_000_000
    private var heartbeatTask: Task<Void, Never>?
    private var roomEventsTask: Task<Void, Never>?
    private var roomSocket: URLSessionWebSocketTask?
    private var roomEventsConnected = false
    private var busy = false
    private var heartbeatInFlight = false
    private var directPlayerStatus=""
    private var directReady = false
    private var directStartSent = false
    private var gameConnected = false
    private var guestLaunch = NXGuestLaunch()
    private var gameLaunching = false
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NetworkPlayNoRedirect(), delegateQueue: nil)
    }()

    func installMenu() {
        guard let main = NSApp.mainMenu, main.item(withTitle: "Network Play") == nil else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelProgress(); self?.gameProcess?.terminate() }
        }
        let menu = NSMenu(title: "Network Play")
        for (label, action) in [("Host…", #selector(showHost)), ("Join…", #selector(showJoin)),
                                ("Relays…", #selector(showRelays)), ("Profile…", #selector(showProfile)), ("Network Settings…", #selector(showSettings))] {
            let item = NSMenuItem(title: label, action: action, keyEquivalent: "")
            item.target = self; menu.addItem(item)
        }
        let root = NSMenuItem(title: "Network Play", action: nil, keyEquivalent: "")
        root.submenu = menu
        let helpIndex = main.items.firstIndex(where: { $0.submenu == NSApp.helpMenu }) ?? main.numberOfItems
        main.insertItem(root, at: helpIndex)
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copyInvite) { return room?["role"] as? String == "host" && room?["invite_code"] is String }
        if item.action == #selector(leaveRoom) { return room != nil && !busy }
        if item.action == #selector(saveMultiplayerGame) {
            return !busy && currentAutosaveURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        }
        return true
    }
    @objc private func showHost() { show(0) }
    @objc private func showJoin() { show(1) }
    @objc private func showBrowse() { show(1); if !busy { refreshDirectory() } }
    @objc private func showRelays() { show(2) }
    @objc private func showSettings() { show(4) }
    @objc private func showProfile() { show(3) }
    @objc private func showRoom() { show(0) }
    private func show(_ index: Int) {
        if panel == nil { buildWindow() }
        if index == 0 && standalonePublicAddress == nil { refreshStandaloneAddress() }
        if room == nil {
            navigation.selectedSegment = index
            if index == 3 { hostName.stringValue = name.stringValue; profileStatus.stringValue = "" }
        }
        updatePageLayout()
        refreshGameHeader()
        refreshJoinIdentity()
        refreshControls()
        if room == nil && !busy && (index == 2 || (index == 1 && joiningMode.selectedSegment == 0) || (index == 0 && !directHosting)) { refreshDirectory() }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    private func label(_ value: String) -> NSTextField { NSTextField(wrappingLabelWithString: value) }
    private func button(_ title: String, _ action: Selector) -> NSButton {
        let result = NXDesignButton(title: title, target: self, action: action)
        result.bezelStyle = .rounded
        if title == "Direct Connect…" {result.toolTip="Connect directly using the host’s address and game code. No lobby or relay is used."}
        operationButtons.append(result); return result
    }
    private func tab(_ title: String, _ views: [NSView]) {
        let item = NSTabViewItem(identifier: title); item.label = title
        let scroll = NSScrollView(frame: tabs.bounds)
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        let holder = NXNetworkDocumentView(); let stack = NSStackView(views: views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16; stack.distribution = .fill
        holder.translatesAutoresizingMaskIntoConstraints = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = holder; holder.addSubview(stack)
        NSLayoutConstraint.activate([
            holder.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: holder.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: -16)])
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if view is NSScrollView {
                let height = view.heightAnchor.constraint(equalToConstant: 220)
                height.priority = .defaultHigh
                height.isActive = true
            }
        }
        // Keep complete control heights. The document grows to fit the form;
        // only its viewport scrolls when the window/divider leaves less room.
        item.view = scroll
        tabs.addTabViewItem(item)
    }
    private func settingsColumn(_ heading: String, _ views: [NSView]) -> NSView {
        let headingLabel = label(heading); headingLabel.font = .boldSystemFont(ofSize: 14)
        let stack = NSStackView(views: [headingLabel] + views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        for view in [headingLabel] + views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            view.setContentHuggingPriority(.required, for: .vertical)
            view.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        stack.setContentHuggingPriority(.required, for: .vertical)
        stack.distribution = .fill
        return NXContentSurface(content: stack)
    }
    private func fieldGroup(_ caption: String, _ control: NSView) -> NSStackView {
        let captionLabel = label(caption)
        if caption == "Relay Fallback" { captionLabel.font = .boldSystemFont(ofSize: 13) }
        captionLabel.setContentCompressionResistancePriority(.required,for:.vertical)
        control.setContentCompressionResistancePriority(.required,for:.vertical)
        let stack = NSStackView(views: [captionLabel, control])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6; stack.distribution = .fill
        stack.setContentHuggingPriority(.required, for: .vertical)
        stack.setContentCompressionResistancePriority(.required, for: .vertical)
        control.setContentHuggingPriority(.required, for: .vertical)
        control.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }
    #if DEBUG
    func captureNetworkViews(in directory: URL) throws {
        guard panel == nil else { return }
        buildWindow()
        defer {
            joiningMode.selectedSegment = 0
            navigation.selectedSegment = 0
            panel.makeFirstResponder(designNavigation[0])
            refreshControls()
        }
        for (index, file) in ["host", "join-direct", "relays", "profile", "settings"].enumerated() {
            navigation.selectedSegment = index
            joiningMode.selectedSegment = 1
            refreshControls()
            guard tabs.selectedTabViewItem === tabs.tabViewItem(at: index),
                  designNavigation.filter({ $0.selected }) == [designNavigation[index]] else {
                throw CocoaError(.fileWriteUnknown)
            }
            try panel.writeReviewImage(file, in: directory)
            if index == 1 {
                let frame = panel.frame
                let switchFrame = joiningMode.convert(joiningMode.bounds, to: nil)
                for (step, mode) in [0, 1, 0, 1].enumerated() {
                    joiningMode.selectedSegment = mode
                    refreshControls()
                    panel.contentView?.layoutSubtreeIfNeeded()
                    guard directDownloadButton.isHidden == (mode == 0),
                          mode == 0 || (!directDownloadButton.isHiddenOrHasHiddenAncestor &&
                                        directDownloadButton.bounds.height > 0 &&
                                        directDownloadButton.isEnabled == launchButton.isEnabled) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    if step == 0 {
                        try panel.writeReviewImage("join-public", in: directory)
                    }
                    guard panel.frame == frame, joiningMode.convert(joiningMode.bounds, to: nil) == switchFrame else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                }
                guard !name.isHiddenOrHasHiddenAncestor, name.bounds.height > 0,
                      joinProfileButton.isHidden, launchButton.title == "Join Lobby →",
                      launchButton.isEnabled == ((try? displayName()).map { $0.count <= 24 } ?? false) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            if index == 0 {
                guard tabs.frame.height >= 144, hostChoices.count == 2,
                      hostChoices.allSatisfy({ !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height > 0 }) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
        }
        for index in [1, 0, 2, 4, 3, 1, 0] {
            panel.makeFirstResponder(designNavigation[navigation.selectedSegment])
            navigation.selectedSegment = index
            refreshControls()
            guard tabs.selectedTabViewItem === tabs.tabViewItem(at: index),
                  designNavigation.filter({ $0.selected }) == [designNavigation[index]],
                  (panel.firstResponder as? NXDesignButton).map({ $0 === designNavigation[index] }) ?? true else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        if let context = OELibraryDatabase.default?.mainThreadContext {
            let request = NSFetchRequest<OEDBRom>(entityName: OEDBRom.entityName)
            let roms = try context.fetch(request).filter { !$0.isDeleted && $0.game != nil }
            let selection = roms.first { $0.game?.boxImage?.imageURL != nil } ?? roms.first
            try NetworkPlayLibraryBrowser(roms: roms, selected: selection).captureBrowser(in: directory)
        }
        // Verify the tabbed preferences window itself. A free-standing view
        // does not exercise the sizes used during Settings tab transitions.
        let settings = PreferencesWindowController(windowNibName: "Preferences")
        let defaults = UserDefaults.standard
        let preference = PreferencesWindowController.selectedPreferencesTabKey
        let previous = defaults.object(forKey: preference)
        guard let window = settings.window, let settingsTabs = settings.preferencesTabViewController else {
            throw CocoaError(.fileWriteUnknown)
        }
        settings.showWindow(nil)
        settings.selectPaneWithTabViewIdentifier("Library")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            settings.selectPaneWithTabViewIdentifier("Controls")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                defer {
                    settings.window?.orderOut(nil)
                    defaults.set(previous, forKey: preference)
                }
                do {
                    guard let controls = settingsTabs.tabView.selectedTabViewItem?.viewController as? PrefControlsController else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    try controls.checkControlBounds(in: window)
                    try window.writeReviewImage("controls", in: directory)
                } catch { NSLog("Settings bounds check failed: %@", error.localizedDescription) }
            }
        }

        let editor = PrefControlsController()
        editor.doneButton = NXDesignButton(title: "Done", target: self, action: #selector(closeControls(_:)))
        editor.doneButton?.primary = true
        let sheet = NSWindow(contentViewController: editor)
        sheet.title = "Controls"
        sheet.setContentSize(editor.viewSize)
        NXDesign.apply(to: sheet)
        try sheet.writeReviewImage("network-controls", in: directory)
        try editor.checkControlBounds(in: sheet)
    }
    #endif

    private func buildWindow() {
        panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 680),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        panel.title = "Network Play"; panel.isReleasedWhenClosed = false
        NXDesign.apply(to: panel)
        panel.delegate = self
        panel.nxCenteredTitle("Network Play")
        panel.contentMinSize = NSSize(width: 760, height: 560)
        if let screen = panel.screen ?? NSScreen.main {
            let available = panel.contentRect(forFrameRect: screen.visibleFrame).size
            panel.setContentSize(NSSize(width: min(800, available.width), height: min(680, available.height)))
        }
        panel.center()
        name.stringValue = defaults.string(forKey: prefix + "displayName") ?? ""
        hostName.stringValue = name.stringValue
        let central = Bundle.main.object(forInfoDictionaryKey: "NXCentralLobbyURL") as? String ?? "https://lobby.azimuthsystems.net"
        let savedEndpoint = defaults.string(forKey: prefix + "endpoint")
        let retiredDefaults = ["https://netplay.azimuthsystems.net", "https://97s93wu2jc.execute-api.us-west-2.amazonaws.com"]
        endpoint.stringValue = savedEndpoint == nil || retiredDefaults.contains(savedEndpoint!.trimmingCharacters(in: CharacterSet(charactersIn: "/"))) ? central : savedEndpoint!
        defaults.set(endpoint.stringValue, forKey: prefix + "endpoint")
        route.addItems(withTitles: ["Automatic (direct or relay)", "Direct only", "Relay only"])
        // Earlier test builds persisted Relay only. New sessions prefer direct ICE.
        if !defaults.bool(forKey: prefix + "automaticRoutingV1") {
            defaults.set(0, forKey: prefix + "route")
            defaults.set(true, forKey: prefix + "automaticRoutingV1")
        }
        route.selectItem(at: min(max(defaults.integer(forKey: prefix + "route"), 0), 2))
        stunProvider.addItems(withTitles: ["Cloudflare (public)", "Custom STUN server", "Lobby-provided STUN"])
        stunProvider.selectItem(at: min(max(defaults.integer(forKey: prefix + "stunProvider"), 0), 2))
        customSTUN.stringValue = defaults.string(forKey: prefix + "customSTUN") ?? ""
        customSTUN.placeholderString = "stun.example.com:3478"
        delay.addItems(withTitles: (1...12).map { "\($0) frames" })
        delay.selectItem(at: min(max(defaults.integer(forKey: prefix + "delay") - 1, 0), 11))
        if defaults.object(forKey: prefix + "delay") == nil { delay.selectItem(at: 2) }
        // Room/player names and invite codes are plain identifiers, not prose.
        // Keep system completion and Writing Tools popovers out of this form.
        for field in [title, name, hostName, invite] {
            field.isAutomaticTextCompletionEnabled = false
            if #available(macOS 15.2, *) { field.allowsWritingTools = false }
        }
        title.placeholderString = "Leave blank to use the game name"
        title.stringValue = defaults.string(forKey: prefix + "roomName") ?? ""
        publicRoom.state = .on
        protectedRoom.state = .off
        shareROM.state = defaults.bool(forKey: prefix + "publicDownloads") ? .on : .off
        directShareROM.state = defaults.bool(forKey: prefix + "directDownloads") ? .on : .off
        spectators.state = defaults.bool(forKey: prefix + "spectators") ? .on : .off
        playerLimit.addItems(withTitles: (2...5).map { "\($0) players" })
        playerLimit.target = self; playerLimit.action = #selector(optionsChanged)
        playerLimit.toolTip = "SNES multitap is experimental. Choose the number supported by this game; all selected players must join before starting."
        spectatorLimit.addItems(withTitles: (1...16).map(String.init))
        spectatorLimit.selectItem(at: min(max(defaults.integer(forKey: prefix + "spectatorLimit") - 1, 0), 15))
        if defaults.object(forKey: prefix + "spectatorLimit") == nil { spectatorLimit.selectItem(at: 3) }
        for control in [publicRoom, protectedRoom, spectators, shareROM] { control.target = self; control.action = #selector(optionsChanged) }
        joinRole.addItems(withTitles: ["Player", "Spectator"]); joinRole.setAccessibilityLabel("Join as")
        for field in [password, joinPassword] { field.placeholderString = "Room password (if required)"; field.setAccessibilityLabel("Room password") }
        for field in [name, hostName] {
            field.placeholderString = "Enter Player Name Here"
            field.setAccessibilityLabel("Player name")
            field.delegate = self
        }
        name.setAccessibilityLabel("Player name"); endpoint.setAccessibilityLabel("Lobby server")
        title.setAccessibilityLabel("Room name"); invite.setAccessibilityLabel("Invite code")
        title.delegate = self; password.delegate = self; name.delegate = self
        spectatorLimit.target = self; spectatorLimit.action = #selector(optionsChanged)
        invite.delegate = self; invite.placeholderString = "ABCD-EFGH"
        // Selection belongs to this library, not to an arbitrary external path.
        defaults.removeObject(forKey: prefix + "gamePath")
        if let context = OELibraryDatabase.default?.mainThreadContext,
           let saved = defaults.string(forKey: prefix + "romID"), let uri = URL(string: saved),
           let id = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri),
           let rom = try? context.existingObject(with: id) as? OEDBRom, !rom.isDeleted {
            selectedROM = rom; updateSelectedGame()
        }
        updateButton = button("Hosting Settings…", #selector(editHosting))
        saveButton = button("Save Defaults", #selector(saveDefaults))
        resumeGameButton = button("Resume Multiplayer Game…", #selector(chooseMultiplayerSave))
        newGameButton = button("Start Fresh", #selector(clearMultiplayerSave))
        cancelTransferButton.bezelStyle = .rounded
        cancelTransferButton.target = self; cancelTransferButton.action = #selector(cancelROMTransfer); cancelTransferButton.isHidden = true
        rebuildRelayPicker()
        relayPicker.target = self; relayPicker.action = #selector(selectRelay)
        relayPicker.setAccessibilityLabel("Relay fallback")
        roomList.target = self; roomList.doubleAction = #selector(joinListed)
        let hostList = makeDirectoryTable(roomList, columns: [("game", "Game / Host", 240), ("players", "Players", 80), ("options", "Access", 160)])
        hostList.autohidesScrollers = true
        roomList.rowHeight = 44
        hostList.heightAnchor.constraint(greaterThanOrEqualToConstant: 210).isActive = true
        joiningMode.selectedSegment = 0
        joiningMode.target = self
        joiningMode.action = #selector(joiningModeChanged)
        joiningMode.controlSize = .large
        joiningMode.setAccessibilityLabel("Joining method")
        joinProfileButton = button("Profile", #selector(showProfile))
        let joinHeading = NSStackView(views: [heading("Join a game"), NSView(), joinProfileButton])
        joinHeading.alignment = .centerY
        // Keep the mode switch in place when the inline player field replaces the profile button.
        joinHeading.heightAnchor.constraint(equalToConstant: joinProfileButton.intrinsicContentSize.height).isActive = true
        let refreshRow = NSStackView(views: [publicCount, NSView(), button("Enter Invite Code…", #selector(enterInvite)),
                                              button("Refresh", #selector(refreshDirectory))])
        publicGames = hostList
        emptyGames = settingsColumn("No public games right now", [
            label("Host a game or use a friend’s invitation."), button("Host Game", #selector(showHost))])
        lobbyJoiningViews = [refreshRow, hostList, emptyGames]
        directAddress.addItems(withObjectValues: defaults.stringArray(forKey: prefix + "recentDirectAddresses") ?? [])
        directAddress.stringValue = defaults.string(forKey: prefix + "lastDirectAddress") ?? ""
        directPort.stringValue = defaults.string(forKey: prefix + "lastDirectPort") ?? "27888"
        directCode.placeholderString = "123-456"
        standaloneDNS = defaults.bool(forKey: prefix + "lastDirectDNS")
        standaloneAddresses[standaloneDNS ? 1 : 0] = directAddress.stringValue
        standaloneAddressField = directAddress
        standalonePortField = directPort
        standaloneCodeField = directCode
        for field in [directAddress as NSTextField, directPort, directCode] {
            field.delegate = self
            field.isAutomaticTextCompletionEnabled = false
        }
        let addressMode = NSSegmentedControl(labels: ["IP Address", "DNS Name"], trackingMode: .selectOne,
                                             target: self, action: #selector(standaloneAddressMode(_:)))
        addressMode.selectedSegment = standaloneDNS ? 1 : 0
        standaloneAddressMode(addressMode)
        let portGroup = fieldGroup("UDP port", directPort)
        portGroup.widthAnchor.constraint(equalToConstant: 115).isActive = true
        let addressRow = NSStackView(views: [fieldGroup("Host address", directAddress), portGroup])
        addressMode.controlSize = .large
        addressMode.setAccessibilityLabel("Host address type")
        addressRow.spacing = 16
        for field in [directAddress as NSTextField, directPort, directCode, name] {
            field.controlSize = .large
            field.font = .systemFont(ofSize: 15)
        }
        directCode.font = .monospacedDigitSystemFont(ofSize: 17, weight: .medium)
        directCode.setAccessibilityLabel("Six-digit game or watch code")
        directPort.setAccessibilityLabel("UDP port")
        directAddress.setAccessibilityLabel("Host address")
        name.placeholderString = "How other players see you"
        let codeGroup = fieldGroup("Six-digit game or watch code", directCode)
        let connection = settingsColumn("Connection details", [addressMode, addressRow, codeGroup])
        let identity = settingsColumn("Player name", [name, profileHint])
        let form = NSStackView(views: [connection, identity])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 16
        for section in form.arrangedSubviews {
            section.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
        }
        directFields = form
        tab("Join Game", [joinHeading, joiningMode, refreshRow, hostList, emptyGames, directFields])
        let relayHeader = NSStackView(views: [heading("Relays"), NSView(), relayCount])
        let relayList = makeDirectoryTable(relayTable, columns: [("name", "Relay / Region", 220),
                                                               ("operator", "Operator", 180), ("health", "Status", 140)])
        tab("Relays", [relayHeader, relayList,
                       NSStackView(views: [button("Refresh", #selector(refreshDirectory)), button("Use Selected Relay", #selector(useSelectedRelay))]),
                       NSStackView(views: [button("Add Your Relay…", #selector(addRelay)), button("Remove Saved Relay", #selector(removeSavedRelay)), button("Register a Relay…", #selector(registerRelay))])])
        let saveProfile = button("Save Profile", #selector(savePlayerProfile))
        (saveProfile as? NXDesignButton)?.primary = true
        hostName.controlSize = .large
        profileStatus.textColor = .systemGreen
        tab("Profile", [heading("Profile"), fieldGroup("Player name", hostName),
                        label("Other players see this name when you host, join or spectate."),
                        NSStackView(views: [profileStatus, NSView(), saveProfile])])
        keepUncompressed.state = defaults.bool(forKey: prefix + "keepUncompressed") ? .on : .off
        keepUncompressed.target = self; keepUncompressed.action = #selector(saveROMCachePreference)
        let connectionSettings = settingsColumn("Connection", [
            fieldGroup("Lobby server", endpoint), fieldGroup("Connection preference", route),
            fieldGroup("STUN service", stunProvider), fieldGroup("Custom STUN server", customSTUN),
            label("Direct play is tried first. A relay carries gameplay only when a direct connection is unavailable."),
            button("Check Network…", #selector(checkNetwork)), networkResult])
        let loadingSettings = settingsColumn("Game Loading", [keepUncompressed,
            label("Keep an extracted copy for faster netplay loading. This uses additional disk space; original ROMs and saves stay unchanged."),
            fieldGroup("Input response", label("Rollback · no added input delay")),
            button("Controls…", #selector(openControls)),
            label("STUN discovers connection routes. The selected provider sees your public network address. Changes apply to the next connection.")])
        let settingsGroups = NSStackView(views: [connectionSettings, loadingSettings])
        settingsGroups.orientation = .horizontal; settingsGroups.alignment = .top
        settingsGroups.spacing = 20; settingsGroups.distribution = .fillEqually
        tab("Settings", [settingsGroups, saveButton])
        chooseButton = button("Choose Game…", #selector(chooseGame))
        copyWatchButton = button("Copy Watch Code", #selector(copyWatchInvite))
        copyButton = button("Copy Invite", #selector(copyInvite))
        leaveButton = button("Leave Room", #selector(leaveRoom))
        launchButton = button("Create Room", #selector(primaryRoomAction))
        gameLabel.font = .boldSystemFont(ofSize: 26)
        gameLabel.maximumNumberOfLines = 2
        gameLabel.lineBreakMode = .byTruncatingTail
        gameSubtitle.textColor = NXDesign.secondary
        gameValidation.font = .systemFont(ofSize: 12)
        gameValidation.maximumNumberOfLines = 2
        gameValidation.lineBreakMode = .byTruncatingTail
        chooseButton.font = .systemFont(ofSize: 13, weight: .medium)
        let details = NSStackView(views: [gameLabel, gameSubtitle, gameValidation, chooseButton])
        gameLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        gameSubtitle.maximumNumberOfLines = 1
        gameSubtitle.lineBreakMode = .byTruncatingTail
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 4
        details.translatesAutoresizingMaskIntoConstraints = false
        let top = NXNetworkBanner()
        top.addSubview(details)
        NSLayoutConstraint.activate([
            top.heightAnchor.constraint(equalToConstant: 148),
            details.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            details.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 22),
            details.widthAnchor.constraint(equalTo: top.widthAnchor, multiplier: 0.56),
            gameLabel.widthAnchor.constraint(equalTo: details.widthAnchor),
            gameValidation.widthAnchor.constraint(equalTo: details.widthAnchor),
            details.topAnchor.constraint(greaterThanOrEqualTo: top.topAnchor, constant: 8)
        ])
        transferProgress.isHidden = true; transferProgress.style = .bar; transferProgress.minValue = 0; transferProgress.maxValue = 100
        status.textColor = .secondaryLabelColor
        status.stringValue = "You’ll start the game from the lobby."
        hero = top
        hostingMode.selectedSegment = 0
        let directChoice = choice("Direct Connect", "Share your address and six-digit code.", symbol: "link", index: 0)
        let publicChoice = choice("Public Game", "Anyone browsing public games.", symbol: "globe", index: 1)
        let choices = NSStackView(views: [directChoice, publicChoice])
        choices.distribution = .fillEqually
        hostSettingsButton = button("Hosting Settings…", #selector(editHosting))
        let summary = NSStackView(views: [hostSummary, NSView(), hostSettingsButton])
        let resumeActions = NSStackView(views: [resumeGameButton, newGameButton, NSView(), button("Hosting Help…", #selector(showHostingHelp))])
        tab("Host Game", [heading("Who can join?"), choices, NXContentSurface(content: summary), resumeActions, resumeLabel])
        let hostTab = tabs.tabViewItems.last!; tabs.removeTabViewItem(hostTab); tabs.insertTabViewItem(hostTab, at: 0)
        lobbyHeading.font = .boldSystemFont(ofSize: 19)
        lobbyPlayers.font = .systemFont(ofSize: 15, weight: .medium)
        roomStatus.isSelectable = true
        exportButton = button("Export Multiplayer Save…", #selector(saveMultiplayerGame))
        let invites = NSStackView(views: [copyButton, copyWatchButton])
        invites.orientation = .vertical
        let sharing = NSStackView(views: [roomStatus, NSView(), invites])
        roomStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let lobbyActions = NSStackView(views: [exportButton, NSView(), updateButton])
        tab("Lobby", [lobbyHeading, NXContentSurface(content: lobbyPlayers), NXContentSurface(content: sharing), lobbyActions, romMatch])
        tabs.tabViewType = .noTabsNoBorder
        navigation.segmentStyle = .rounded; navigation.controlSize = .large
        navigation.target = self; navigation.action = #selector(selectSection); navigation.selectedSegment = 0
        tabs.selectTabViewItem(at: 0)
        if let primary = launchButton {
            if #available(macOS 26.0, *) { primary.bezelStyle = .glass } else { primary.bezelStyle = .rounded }
            primary.controlSize = .large; primary.font = .boldSystemFont(ofSize: 15)
            primary.heightAnchor.constraint(equalToConstant: 44).isActive = true
            primary.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
            (primary as? NXDesignButton)?.primary = true
        }
        downloadButton = button("Download Game…", #selector(downloadGame))

        spectateButton = button("Spectate", #selector(spectateListed))
        directDownloadButton = button("Download & Join…", #selector(downloadAndJoinDirect))
        directDownloadButton.toolTip = "Use the player code to download a missing game if the host allows it. A matching local game is used automatically."
        let actions = NSStackView(views: [leaveButton, spectateButton, downloadButton, cancelTransferButton, NSView(), directDownloadButton, launchButton])
        actionBar = actions
        actions.spacing = 10
        designNavigation = ["Host Game", "Join Game", "Relays", "Profile", "Settings"].enumerated().map { index, title in
            let button = NXDesignButton(title: title, target: nil, action: nil)
            button.tabStyle = true; button.filledTab = true; button.selected = index == 0
            let symbol = ["plus.circle", "person.2", "network", "person.crop.circle", "gearshape"][index]
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.handler = { [weak self, weak button] in
                guard let self else { return }
                self.navigation.selectedSegment = index
                self.panel.makeFirstResponder(button)
                self.selectSection()
            }
            button.target = button; button.action = #selector(NXDesignButton.invoke)
            return button
        }
        let navigationSurface = NSStackView(views: designNavigation)
        navigationSurface.spacing = 4
        navigationSurface.translatesAutoresizingMaskIntoConstraints = false
        navigationRow.addSubview(navigationSurface)
        NSLayoutConstraint.activate([navigationSurface.centerXAnchor.constraint(equalTo: navigationRow.centerXAnchor),
            navigationSurface.topAnchor.constraint(equalTo: navigationRow.topAnchor),
            navigationSurface.bottomAnchor.constraint(equalTo: navigationRow.bottomAnchor)])
        status.maximumNumberOfLines = 3
        status.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [navigationRow, top, tabs, transferProgress, status, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView!.addSubview(stack)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            if view !== tabs { view.setContentHuggingPriority(.required, for: .vertical) }
        }
        tabs.heightAnchor.constraint(greaterThanOrEqualToConstant: 144).isActive = true
        tabs.setContentHuggingPriority(.defaultLow, for: .vertical)
        tabs.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 24),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor, constant: -18)])
        NXDesign.apply(to: panel)
        updateSelectedGame()
        refreshControls()
    }
    private func heading(_ text: String) -> NSTextField {
        let field = label(text)
        field.font = .boldSystemFont(ofSize: 19)
        return field
    }

    private func choice(_ title: String, _ detail: String, symbol: String, index: Int) -> NSButton {
        let control = NXHostChoice(title: title, target: self, action: #selector(selectHostMode(_:)))
        control.tag = index
        control.isBordered = false
        control.wantsLayer = true
        control.layer?.cornerRadius = 14
        control.layer?.borderWidth = 1.5
        control.heightAnchor.constraint(equalToConstant: 98).isActive = true
        control.setAccessibilityLabel(title + ". " + detail)
        control.imagePosition = .imageLeading
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 22, weight: .medium))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.paragraphSpacing = 3
        let text = NSMutableAttributedString(string: title, attributes: [
            .font: NSFont.boldSystemFont(ofSize: 16), .foregroundColor: NXDesign.foreground])
        text.append(NSAttributedString(string: "\n" + detail, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NXDesign.secondary]))
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        control.attributedTitle = text
        hostChoices.append(control)
        return control
    }

    @objc private func selectHostMode(_ sender: NSButton) {
        guard room == nil, !busy else { return }
        hostingMode.selectedSegment = sender.tag
        if !directHosting { publicRoom.state = .on; refreshDirectory() }
        refreshControls()
    }

    @objc private func openControls() {
        guard panel.attachedSheet == nil else { return }
        let editor = PrefControlsController()
        let done = NXDesignButton(title: "Done", target: self, action: #selector(closeControls(_:)))
        done.primary = true
        done.keyEquivalent = "\u{1b}"
        editor.doneButton = done
        _ = editor.view
        if let system = selectedROM?.game?.system?.systemIdentifier {
            editor.preparePane(with: Notification(name: PreferencesWindowController.openPaneNotificationName, userInfo: [
                PreferencesWindowController.userInfoPanelNameKey: "Controls",
                PreferencesWindowController.userInfoSystemIdentifierKey: system]))
        }
        let sheet = NSWindow(contentViewController: editor)
        sheet.title = "Controls"
        sheet.styleMask = [.titled]
        sheet.setContentSize(editor.viewSize)
        NXDesign.apply(to: sheet)
        panel.beginSheet(sheet)
    }

    @objc private func closeControls(_ sender: NSButton) {
        if let sheet = sender.window, sheet.sheetParent === panel { panel.endSheet(sheet) }
    }

    @objc private func selectSection() {
        if navigation.selectedSegment == 0 && standalonePublicAddress == nil { refreshStandaloneAddress() }
        if navigation.selectedSegment == 3 {
            hostName.stringValue = name.stringValue
            profileStatus.stringValue = ""
        }
        refreshControls()
        if (navigation.selectedSegment == 2 || (navigation.selectedSegment == 1 && joiningMode.selectedSegment == 0)) && !busy { refreshDirectory() }
    }

    @objc private func savePlayerProfile() {
        let value = hostName.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 24 else {
            profileStatus.textColor = .systemOrange
            profileStatus.stringValue = "Enter a player name of 1–24 characters."
            return
        }
        name.stringValue = value
        hostName.stringValue = value
        defaults.set(value, forKey: prefix + "displayName")
        profileStatus.textColor = .systemGreen
        profileStatus.stringValue = "Profile saved"
        refreshControls()
    }

    private func refreshJoinIdentity() {
        let player = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        joinProfileButton?.title = player.isEmpty ? "Set Player Name…" : "Playing as " + player
        let downloads = directHosting ? directShareROM.state : shareROM.state
        let enabled = directHosting ? directSpectators : spectators.state == .on
        let spectatorCount = directHosting ? directSpectatorLimit : spectatorLimit.indexOfSelectedItem + 1
        let watching = enabled ? "Up to \(spectatorCount) \(spectatorCount == 1 ? "spectator" : "spectators")" : "Spectators off"
        let identity = player.isEmpty ? "Set your player name in Profile" : "Hosting as " + player
        let access = !directHosting && protectedRoom.state == .on ? " · Password required" : ""
        hostSummary.stringValue = identity + "\nDownloads " + (downloads == .on ? "on" : "off") + " · " + watching + access
    }

    // Use draft controls so Cancel leaves the live host configuration intact.
    @objc private func editHosting() {
        guard !busy, room == nil || room?["role"] as? String == "host" else { return }
        let direct = directHosting
        let sheet = NSAlert()
        sheet.messageText = "Hosting Settings"
        sheet.informativeText = direct ? "Direct Connect uses two players and a six-digit code. Share it privately." :
            "Public games are listed in the directory. Share any password separately."
        let downloads = NSButton(checkboxWithTitle: "Allow game downloads", target: nil, action: nil)
        downloads.state = direct ? directShareROM.state : shareROM.state
        let secret = NSSecureTextField(string: password.stringValue)
        secret.placeholderString = "Leave blank for open access"
        let watch = NSButton(checkboxWithTitle: "Allow spectators", target: self, action: #selector(toggleWatchLimit(_:)))
        watch.state = direct ? (directSpectators ? .on : .off) : spectators.state
        let limit = NSPopUpButton()
        limit.addItems(withTitles: spectatorLimit.itemTitles)
        limit.selectItem(at: direct ? directSpectatorLimit - 1 : spectatorLimit.indexOfSelectedItem)
        limit.isEnabled = watch.state == .on
        draftLimit = limit
        let count = NSPopUpButton()
        count.addItems(withTitles: playerLimit.itemTitles)
        count.selectItem(at: playerLimit.indexOfSelectedItem)
        count.isEnabled = playerLimit.isEnabled
        let port = NSTextField(string: hostPort.stringValue)
        let roomName = NSTextField(string: title.stringValue)
        roomName.placeholderString = "Use game name"
        let relay = NSPopUpButton()
        relay.menu = relayPicker.menu?.copy() as? NSMenu
        relay.selectItem(at: relayPicker.indexOfSelectedItem)
        var fields: [NSView] = []
        if direct {
            fields += [fieldGroup("UDP port", port), watch, fieldGroup("Spectator limit", limit),
                       label("Share the separate watch code from the lobby. Spectators need a matching local game.")]
        } else {
            if room == nil {
                fields += [fieldGroup("Room name", roomName), fieldGroup("Lobby password (optional)", secret),
                           fieldGroup("Relay Fallback", relay), fieldGroup("Players", count)]
            }
            fields += [watch, fieldGroup("Spectator limit", limit)]
        }
        fields += [downloads, label(direct ? "Players with the code can download directly from you." :
                                    "Transfers require your approval. Spectators need a local copy.")]
        let form = NSStackView(views: fields)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 10
        form.widthAnchor.constraint(equalToConstant: 390).isActive = true
        for field in fields { field.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true }
        form.frame.size = form.fittingSize
        sheet.accessoryView = form
        sheet.addButton(withTitle: "Save Settings")
        sheet.addButton(withTitle: "Cancel")
        let originalRoom = room?["id"] as? String
        sheet.beginSheetModal(for: panel) { [weak self] answer in
            guard let self, answer == .alertFirstButtonReturn, originalRoom == self.room?["id"] as? String else { return }
            if direct {
                guard let number = Int(port.stringValue), (1024...65535).contains(number) else {
                    self.status.stringValue = "Enter a UDP port from 1024 to 65535."
                    return
                }
                self.hostPort.stringValue = String(number)
                self.directShareROM.state = downloads.state
                self.directSpectators = watch.state == .on
                self.directSpectatorLimit = limit.indexOfSelectedItem + 1
            } else {
                if self.room == nil {
                    guard secret.stringValue.count <= 128 else {
                        self.status.stringValue = "Use a password of at most 128 characters."
                        return
                    }
                    self.password.stringValue = secret.stringValue
                    self.protectedRoom.state = secret.stringValue.isEmpty ? .off : .on
                    self.title.stringValue = roomName.stringValue
                    self.playerLimit.selectItem(at: count.indexOfSelectedItem)
                    let relayID = relay.selectedItem?.representedObject as? String
                    let item = self.relayPicker.itemArray.first { ($0.representedObject as? String) == relayID }
                    self.relayPicker.select(item ?? self.relayPicker.itemArray.first)
                    self.selectRelay()
                }
                self.shareROM.state = downloads.state
                self.spectators.state = watch.state
                self.spectatorLimit.selectItem(at: limit.indexOfSelectedItem)
                self.defaults.set(watch.state == .on, forKey: self.prefix + "spectators")
                self.defaults.set(limit.indexOfSelectedItem + 1, forKey: self.prefix + "spectatorLimit")
            }
            let key = direct ? "directDownloads" : "publicDownloads"
            self.defaults.set(downloads.state == .on, forKey: self.prefix + key)
            self.optionsChanged()
            if originalRoom != nil { self.updateHost() }
        }
    }
    private weak var draftLimit: NSPopUpButton?
    @objc private func toggleWatchLimit(_ sender: NSButton) { draftLimit?.isEnabled = sender.state == .on }

    @objc private func enterInvite() {
        guard !busy, room == nil else { return }
        guard (try? displayName()) != nil else { showProfile(); return }
        let sheet = NSAlert()
        sheet.messageText = "Join by Invite Code"
        invite.stringValue = ""
        joinPassword.stringValue = ""
        joinRole.selectItem(at: 0)
        let form = NSStackView(views: [fieldGroup("Invite code", invite), fieldGroup("Lobby password (if required)", joinPassword),
                                       fieldGroup("Join as", joinRole)])
        form.orientation = .vertical
        form.widthAnchor.constraint(equalToConstant: 330).isActive = true
        for field in form.arrangedSubviews { field.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true }
        form.frame.size = form.fittingSize
        sheet.accessoryView = form
        sheet.addButton(withTitle: "Join Lobby")
        sheet.addButton(withTitle: "Cancel")
        sheet.beginSheetModal(for: panel) { [weak self] response in
            guard let self else { return }
            defer {
                self.invite.stringValue = ""
                self.joinPassword.stringValue = ""
                self.joinRole.selectItem(at: 0)
                self.refreshControls()
            }
            guard response == .alertFirstButtonReturn else { return }
            guard self.invite.stringValue.range(of: "^[A-Za-z0-9]{4}-?[A-Za-z0-9]{4}$", options: .regularExpression) != nil else {
                self.status.stringValue = "Enter the eight-character invite code."
                return
            }
            self.joinInvite()
        }
    }

    @objc private func joiningModeChanged() {
        refreshControls()
        status.stringValue = ""
        if joiningMode.selectedSegment == 0 { refreshDirectory() }
    }
    @objc private func optionsChanged() { refreshControls() }
    private func refreshControls() {
        guard panel != nil, actionBar != nil else { return }
        if room != nil { hostingMode.selectedSegment = standaloneConfiguration == nil ? 1 : 0 }
        hostingMode.isEnabled = !busy && room == nil && gameProcess == nil
        joiningMode.isEnabled = !busy && room == nil && gameProcess == nil
        for control in hostChoices {
            let selected = control.tag == hostingMode.selectedSegment
            control.isEnabled = hostingMode.isEnabled
            control.contentTintColor = selected ? NXDesign.accent : NXDesign.secondary
            control.layer?.borderColor = (selected ? NXDesign.accent : NXDesign.border).cgColor
            control.layer?.backgroundColor = (selected ? NXDesign.accent.withAlphaComponent(0.13) : NXDesign.sidebar).cgColor
            (control as? NXHostChoice)?.chosen = selected
            control.setAccessibilitySelected(selected)
        }
        let directJoin = joiningMode.selectedSegment == 1
        for field in [directAddress as NSTextField, directCode, directPort] { field.isEnabled = !busy && room == nil }
        for view in lobbyJoiningViews { view.isHidden = directJoin }
        directFields.isHidden = !directJoin
        joinProfileButton.isHidden = directJoin
        publicGames.isHidden = directJoin || listedRooms.isEmpty
        emptyGames.isHidden = directJoin || !listedRooms.isEmpty || directoryRefreshing || !catalogMessage.isEmpty
        publicCount.stringValue = directoryRefreshing ? "Refreshing…" : listedRooms.isEmpty ? "No open games" : "\(listedRooms.count) open games"
        relayCount.stringValue = "\(relays.count) registered relay" + (relays.count == 1 ? "" : "s")
        updatePageLayout()
        chooseButton.isHidden = room != nil
        if !hero.isHidden { refreshGameHeader() }
        roomStatus.isHidden = roomStatus.stringValue.isEmpty
        romMatch.isHidden = romMatch.stringValue.isEmpty
        for button in operationButtons { button.isEnabled = !busy }
        shareROM.isEnabled = !busy && gameProcess == nil
        directShareROM.isEnabled = !busy && room == nil && gameProcess == nil
        resumeGameButton.isEnabled = !busy && room == nil && gameProcess == nil
        resumeLabel.isHidden = resumeURL == nil
        newGameButton.isHidden = resumeURL == nil
        newGameButton.isEnabled = !busy && room == nil && resumeURL != nil
        let isHost = room?["role"] as? String == "host"
        let waitingForPlayer = isHost && (room?["occupancy"] as? Int ?? 0) < selectedPlayerCount
        let waitingForHost = room != nil && !isHost && room?["state"] as? String != "playing"
        let transferState = (room?["rom_request"] as? [String: Any])?["status"] as? String
        let transferPending = transferProcess != nil || room?["state"] as? String == "transferring" || transferState == "pending" || transferState == "approved"
        let creatingRoom = room == nil && navigation.selectedSegment == 0
        let joiningRoom = room == nil && navigation.selectedSegment == 1
        let selectedHost = listedRooms.indices.contains(roomList.selectedRow) ? listedRooms[roomList.selectedRow] : nil
        let needsProfile = (try? displayName()) == nil
        spectateButton.isHidden = !joiningRoom || directJoin || selectedHost?["allow_spectators"] as? Bool != true
        spectateButton.isEnabled = !busy && !needsProfile
        launchButton.title = creatingRoom ? (directHosting ? "Open Direct Lobby →" : "Open Public Lobby →") :
            joiningRoom ? "Join Lobby →" : gameConnected ? "Connected" : (gameLaunching || gameProcess != nil) ? "Connecting…" :
            waitingForHost ? "Waiting for host…" : isHost ? "Start Game" : "Retry Connection"
        let inlineProfile = joiningRoom && directJoin
        if (creatingRoom || joiningRoom) && needsProfile && !inlineProfile { launchButton.title = "Set Player Name…" }
        leaveButton.isHidden = room == nil
        leaveButton.title = isHost ? "Close Lobby" : "Leave Lobby"
        playerLimit.isEnabled = !busy && room == nil && gameProcess == nil && selectedROM?.game?.system?.systemIdentifier == "openemu.system.snes"
        relayPicker.isEnabled = !busy && room == nil && gameProcess == nil
        launchButton.isEnabled = !busy && gameProcess == nil && (creatingRoom ? (needsProfile || selectedROM != nil) : joiningRoom ? (needsProfile || directJoin || selectedHost != nil) : room != nil && (standaloneConfiguration != nil || (!waitingForPlayer && !waitingForHost)) && !transferPending && verifiedSHA != nil)
        if inlineProfile {
            let tooLong = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).count > 24
            profileHint.stringValue = tooLong ? "Use up to 24 characters for your player name." : "This name is saved in your Network Play profile."
            profileHint.textColor = tooLong ? .systemOrange : NXDesign.secondary
            if needsProfile || tooLong { launchButton.isEnabled = false }
        }
        let awaitingAutoJoin = room?["role"] as? String == "guest" && standaloneConfiguration == nil &&
            (guestLaunch.sessionID == nil || guestLaunch.pending != nil)
        launchButton.isHidden = room == nil ? navigation.selectedSegment > 1 : (waitingForHost || awaitingAutoJoin || gameProcess != nil || verifiedSHA == nil)
        if room?["role"] as? String == "spectator", gameProcess == nil { launchButton.title = "Watch Game" }
        if standaloneConfiguration != nil, gameProcess != nil {
            launchButton.isHidden = !isHost || gameConnected || directStartSent
            launchButton.title = "Start Game"
            launchButton.isEnabled = directReady && !busy && !directStartSent && isHost
        }
        directDownloadButton.isHidden = !inlineProfile || transferPending
        directDownloadButton.isEnabled = inlineProfile && !transferPending && launchButton.isEnabled
        launchButton.keyEquivalent = launchButton.isEnabled && !launchButton.isHidden ? "\r" : ""
        launchButton.toolTip = waitingForPlayer && !directReady ? "Waiting for all selected players to join before starting." : nil
        if inlineProfile && needsProfile { launchButton.toolTip = "Enter a player name to join." }
        updateConnectPulse(launchButton.isEnabled && room != nil && !gameConnected)
        copyWatchButton.isHidden = !isHost || standaloneConfiguration?["watch_code"] == nil
        copyWatchButton.isEnabled = !busy
        copyButton.isHidden = room?["role"] as? String != "host"
        copyButton.isEnabled = !busy && room?["role"] as? String == "host" && (room?["invite_code"] is String || standaloneConfiguration != nil)
        leaveButton.isEnabled = !busy && room != nil
        updateButton.isHidden = standaloneConfiguration != nil || !isHost || gameProcess != nil
        updateButton.isEnabled = standaloneConfiguration == nil && !busy && isHost
        downloadButton.isHidden = room == nil || isHost || room?["role"] as? String == "spectator" || verifiedSHA != nil || room?["allow_downloads"] as? Bool != true
        downloadButton.isEnabled = !busy && !transferPending && room?["state"] as? String != "playing"
        exportButton.isHidden = currentAutosaveURL == nil
        exportButton.isEnabled = !busy && currentAutosaveURL.map { FileManager.default.fileExists(atPath: $0.path) } == true
        chooseButton.isEnabled = !busy && room == nil; saveButton.isEnabled = !busy && room == nil
        endpoint.isEnabled = !busy && room == nil; name.isEnabled = !busy && room == nil; hostName.isEnabled = name.isEnabled
        refreshJoinIdentity()
        let editable = !busy && standaloneConfiguration == nil && (room == nil || isHost)
        for control in [publicRoom, protectedRoom, spectators, shareROM] { control.isEnabled = editable }
        title.isEnabled = editable && (room?["occupancy"] as? Int ?? 1) < 2
        password.isEnabled = editable && protectedRoom.state == .on && (room?["occupancy"] as? Int ?? 1) < 2
        spectatorLimit.isEnabled = editable && spectators.state == .on
        publicRoom.isEnabled = editable && (room?["occupancy"] as? Int ?? 1) < 2
        protectedRoom.isEnabled = publicRoom.isEnabled
    }
    private func updateConnectPulse(_ ready: Bool) {
        let animate = ready && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        guard animate != connectPulseActive else { return }
        connectPulseActive = animate; launchButton.wantsLayer = true
        launchButton.layer?.removeAnimation(forKey: "connectReady")
        if animate {
            // Animate the native glass rendering, never a rectangular backing fill.
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.72
            pulse.toValue = 1.0
            pulse.duration = 1.2
            pulse.autoreverses = true; pulse.repeatCount = .infinity
            launchButton.layer?.add(pulse, forKey: "connectReady")
        }
    }
    private func updatePageLayout() {
        let active = room != nil
        for button in designNavigation { button.isEnabled = !busy && !active }
        let index = active ? 5 : navigation.selectedSegment
        for (position, button) in designNavigation.enumerated() {
            button.selected = position == index
            button.setAccessibilitySelected(button.selected)
        }
        if let focused = panel.firstResponder as? NXDesignButton,
           designNavigation.contains(focused), !focused.selected {
            panel.makeFirstResponder(active ? nil : designNavigation[index])
        }
        if tabs.selectedTabViewItem !== tabs.tabViewItem(at: index) {
            tabs.selectTabViewItem(at: index)
            if !active && !busy {
                status.stringValue = index == 0 ? "You’ll start the game from the lobby." : ""
            }
        }
        navigationRow.isHidden = active
        hero.isHidden = !active && index != 0
        actionBar.isHidden = !active && index > 1
        let publicLobby = room?["visibility"] as? String == "public"
        let lobbyTitle = standaloneConfiguration != nil ? "Direct Lobby" : publicLobby ? "Public Lobby" : "Game Lobby"
        panel.nxCenteredTitle(active ? lobbyTitle : "Network Play")
        guard let room else { return }
        let count = standaloneConfiguration != nil && (gameConnected || directReady || directPlayerStatus.hasPrefix("Players connected: 2/2")) ? 2 : room["occupancy"] as? Int ?? 1
        let capacity = min(5, max(2, room["capacity"] as? Int ?? 2))
        let names = room["player_names"] as? [[String: Any]] ?? []
        let localSlot = room["player_slot"] as? Int ?? (room["role"] as? String == "host" ? 0 : 1)
        let spectator = room["role"] as? String == "spectator"
        let latency = liveRTT >= 0 ? "   ·   \(liveRTT) ms" : ""
        let audience = standaloneConfiguration != nil
            ? (spectator ? "   ·   Watching" : "")
            : room["allow_spectators"] as? Bool == true ? "   ·   \(room["spectators"] as? Int ?? 0) watching" : "   ·   Spectators off"
        lobbyHeading.stringValue = "Players · \(count)/\(capacity)" + latency + audience
        if standaloneConfiguration != nil && !directPlayerStatus.isEmpty {
            lobbyPlayers.stringValue = directPlayerStatus.components(separatedBy: "\n").dropFirst().joined(separator: "\n\n")
            return
        }
        var rows = (0..<capacity).map { slot -> String in
            let player = names.first { $0["slot"] as? Int == slot }?["name"] as? String
            let role = slot == 0 ? "Host" : "Player \(slot + 1)"
            if !spectator && slot == localSlot { return "\(name.stringValue)   ·   You · \(role)" }
            if let player { return "\(player)   ·   \(role)" }
            if standaloneConfiguration != nil && (slot == 0 || gameConnected) { return role }
            return "＋   Waiting for player \(slot + 1)…"
        }
        if spectator { rows.append("\(name.stringValue)   ·   You · Spectator") }
        lobbyPlayers.stringValue = rows.joined(separator: "\n\n")
    }

    @objc private func primaryRoomAction() {
        if standaloneConfiguration != nil, gameProcess != nil {
            guard directReady, !directStartSent, room?["role"] as? String == "host", let networkInput else { return }
            directStartSent = true
            networkInput.startDirectGame()
            refreshControls()
            return
        }
        if room != nil { launchGame(); return }
        if (try? displayName()) == nil { showProfile(); return }
        if navigation.selectedSegment == 0 {
            if directHosting { hostStandalone() } else { createRoom() }
        } else if joiningMode.selectedSegment == 1 { joinStandalone() }
        else { joinListed() }
    }
    private func fail(_ message: String) -> NSError { NSError(domain: "NetworkPlay", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    private func baseURL() throws -> URL {
        guard var parts = URLComponents(string: endpoint.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", parts.scheme == "https" || (parts.scheme == "http" && Self.isLANHost(host)) else {
            throw fail("Use HTTPS for Internet lobbies, or a numeric private LAN address for the development lobby.")
        }
        if host == "localhost" { parts.host = "127.0.0.1" }
        parts.path = ""; guard let url = parts.url else { throw fail("Check the lobby address.") }; return url
    }
    private static func isLANHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" { return true }
        let components = host.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 4 else { return false }
        let parts = components.compactMap { UInt8($0) }
        return parts.count == 4 && (parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1])))
    }
    @objc private func launchGame() {
        guard #available(macOS 14.0, *) else { status.stringValue = "This Network Play preview requires macOS 14 or newer."; return }
        guard !busy, gameProcess == nil, let base = activeEndpoint, let id = room?["id"] as? String,
              let rom = selectedROM, !rom.isDeleted, rom.url != nil else { status.stringValue = "Choose your library game and join a room first."; return }
        if standaloneConfiguration == nil && room?["role"] as? String == "host" && (room?["occupancy"] as? Int ?? 1) < selectedPlayerCount {
            status.stringValue = "Share your invite and wait for the second player to join, then choose Start Game."; return
        }
        gameLaunching = true
        perform {
            defer { self.gameLaunching = false }
            let expected = (self.room?["compatibility"] as? [String: Any])?["rom_sha256"] as? String
            _ = try await self.identity(expectedSHA: expected)
            let url = try await self.preparedROM(rom).url
            let process = Process(), input = Pipe(), output = Pipe()
            process.environment = try self.runtimeEnvironment(for: rom.game?.system?.systemIdentifier)
            let launchID = UUID()
            let diagnostics = FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenEmu-NX-NetworkPlay-" + launchID.uuidString + ".json")
            process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NetworkPlay/NetworkPlay.app/Contents/MacOS/emu-live")
            process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
            var config: [String: Any] = ["endpoint": base.absoluteString, "room_id": id, "token": self.memberToken,
                                       "rom": url.path, "rollback": true, "connection": ["automatic", "direct", "relay"][self.route.indexOfSelectedItem], "audio_report": diagnostics.path, "delay": self.delay.indexOfSelectedItem + 1]
            if self.standaloneConfiguration == nil, let servers = try self.selectedSTUN() { config["stun_servers"] = servers }
            config["room_events_url"]=Bundle.main.object(forInfoDictionaryKey:"NXRoomEventsURL") as? String
            if self.standaloneConfiguration == nil && self.route.indexOfSelectedItem != 1 && !(self.room?["relay_id"] as? String ?? "").isEmpty {
                // Request room-scoped relay credentials once before play.
                // Direct-only play does not request relay access.
                config["relay_network"] = try await self.authorizeRelay(base, roomID: id)
            }
            if let direct=self.standaloneConfiguration {
                config.merge(direct){_,new in new}
                config.removeValue(forKey:"connection");config.removeValue(forKey:"stun_servers")
            }
            config["allow_rom_transfer"] = self.standaloneConfiguration != nil ? self.directShareROM.state == .on : self.shareROM.state == .on
            config["game_name"] = rom.game?.displayName ?? "Host game"
            config["system_identifier"] = rom.game?.system?.systemIdentifier ?? ""
            if self.room?["role"] as? String == "host" || self.standaloneConfiguration?["standalone_role"] as? String == "host" {
                self.addDownloadMetadata(rom,to:&config)
            }
            self.currentAutosaveURL = nil
            if self.room?["role"] as? String == "host" {
                let folder = URL.oeApplicationSupportDirectory.appendingPathComponent("Multiplayer Sessions/Autosaves", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let autosave = self.newMultiplayerSaveURL(in: folder)
                self.currentAutosaveURL = autosave; config["autosave_path"] = autosave.path
                if let resume = self.resumeURL { config["resume_path"] = resume.path }
            }
            guard let system = rom.game?.system?.plugin?.controller else { throw CocoaError(.fileReadUnknown) }
            let managed = self.standaloneConfiguration != nil
            config["managed_lobby"] = managed
            let controls = try NetworkInputResponder(system: system, managedLobby: managed)
            self.directReady = false
            self.directStartSent = false
            self.directPlayerStatus = ""
            var launched = false
            defer { if !launched { controls.stop() } }
            config["input_state_path"] = controls.inputURL.path
            var bytes = try JSONSerialization.data(withJSONObject: config); bytes.append(10)
            process.terminationHandler = { [weak self] task in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let lines = String(data: data, encoding: .utf8)?.split(separator: "\n") ?? []
                let result = lines.last.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
                let saveError = NetworkPlayProgress.read(diagnostics)?.saveError ?? ""
                let finalError = result?["error"] as? String ?? (saveError.isEmpty ? nil : saveError)
                let message = finalError ?? "Network game ended."
                try? FileManager.default.removeItem(at: diagnostics)
                Task { @MainActor in
                    guard let self, self.gameProcess === task else { return }
                    self.cancelProgress()
                    self.networkInput?.stop(); self.networkInput = nil
                    self.gameProcess = nil; self.gameStopping = false; self.gameConnected = false
                    self.directReady = false; self.directStartSent = false; self.directPlayerStatus = ""
                    self.lastGameError = finalError ?? self.lastGameError
                    self.gameMessage = self.lastGameError ?? message
                    self.status.stringValue = self.gameMessage!; self.refreshControls()
                }
            }
            self.gameMessage = nil; self.gameStopping = false; self.lastGameError = nil; self.gameConnected = false
            try process.run(); self.gameProcess = process
            self.networkInput = controls; launched = true
            input.fileHandleForWriting.write(bytes); try? input.fileHandleForWriting.close()
            self.gameMessage = managed ? "Waiting for the other player…" : "Opening network game. Waiting for the other player…"
            self.status.stringValue = self.gameMessage!
            self.monitorProgress(at: diagnostics, id: launchID)
        }
    }
    private func cancelProgress() {
        progressTask?.cancel(); progressTask = nil; progressID = nil
        if let progressURL { try? FileManager.default.removeItem(at: progressURL) }
        progressURL = nil
    }
    private func monitorProgress(at url: URL, id: UUID) {
        cancelProgress()
        progressID = id; progressURL = url; lastSavedFrame = 0
        progressTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let progress = NetworkPlayProgress.read(url)
                guard !Task.isCancelled else { return }
                if let progress {
                    await self?.applyProgress(progress, id: id)
                }
                do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
            }
        }
    }
    private func applyProgress(_ progress: NetworkPlayProgress, id: UUID) {
        guard progressID == id, gameProcess != nil else { return }
        liveRoute = progress.networkRoute; liveRTT = progress.networkRTT
        if standaloneConfiguration != nil {
            directPlayerStatus = progress.connectionPlayers
            directReady = progress.lobbyReady
        }
        let connected = progress.confirmed > 0 || progress.videoFrames > 0
        if connected && !gameConnected {
            gameConnected = true
            refreshControls()
        }
        let message: String
        if progress.total > 0 && progress.resumed < progress.total {
            let percent = Int(min(100, Double(progress.resumed) / Double(progress.total) * 100))
            message = "Loading saved multiplayer game: \(percent)%…"
        } else if progress.confirmed > 0 || progress.videoFrames > 0 {
            message = room?["role"] as? String == "spectator"
                ? "Watching live. Spectators are read-only." : "Network game is running."
        } else if progress.total > 0 {
            message = "Saved game loaded. Waiting for the other player…"
        } else {
            message = standaloneConfiguration != nil && !progress.connectionStage.isEmpty ? progress.connectionStage : "Waiting for the other player to start…"
        }
        if !progress.saveError.isEmpty { lastGameError = "Multiplayer autosave failed: " + progress.saveError }
        let connectionMessage = directReady ? (directStartSent ? "Starting game…" : "Both players are ready. Choose Start Game.") : progress.lobbyReconnecting ? message + " Reconnecting to lobby…" : message
        gameMessage = progress.saveError.isEmpty ? connectionMessage : connectionMessage + " Multiplayer autosave failed: " + progress.saveError
        status.stringValue = gameMessage!
        if standaloneConfiguration != nil {renderRoom()}
        // The file is written before the completed-frame counter advances.
        // Refresh immediately, rather than waiting for the lobby heartbeat.
        if progress.saved != lastSavedFrame {
            lastSavedFrame = progress.saved
            refreshControls()
        }
    }
    @objc private func chooseMultiplayerSave() {
        guard room == nil, gameProcess == nil else { return }
        let browser = NXMultiplayerSavesViewController()
        let window = NSWindow()
        browser.onClose = { [weak self, weak window] in
            if let window { self?.panel.endSheet(window) }
        }
        window.contentViewController = browser
        window.styleMask = [.titled, .closable, .resizable]
        window.nxCenteredTitle("Multiplayer Saves")
        window.setContentSize(NSSize(width: 760, height: 520))
        window.minSize = NSSize(width: 620, height: 360)
        browser.onResume = { [weak self, weak window] url in
            if let window { self?.panel.endSheet(window) }
            self?.selectMultiplayerSave(url)
        }
        panel.beginSheet(window)
    }
    static func isActiveMultiplayerSave(_ url: URL) -> Bool {
        shared.gameProcess != nil && shared.currentAutosaveURL?.standardizedFileURL == url.standardizedFileURL
    }
    private func newMultiplayerSaveURL(in folder: URL) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let game = selectedROM?.game?.displayName ?? "Multiplayer Game"
        let safeGame = String(game.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-").prefix(90))
        let stem = "\(safeGame) — \(formatter.string(from: Date())) — \(selectedPlayerCount) players"
        var result = folder.appendingPathComponent(stem).appendingPathExtension("emuxsave")
        var suffix = 2
        while FileManager.default.fileExists(atPath: result.path) {
            result = folder.appendingPathComponent("\(stem) (\(suffix))").appendingPathExtension("emuxsave")
            suffix += 1
        }
        return result
    }
    static func resumeSavedSession(_ url: URL, game: OEDBGame? = nil) {
        if let game {
            guard shared.prepareLibraryGameForHosting(game) else { return }
        } else { shared.show(0) }
        shared.selectMultiplayerSave(url)
    }
    private func selectMultiplayerSave(_ url: URL) {
        guard room == nil, gameProcess == nil else {
            let alert = NSAlert(); alert.messageText = "Leave the current room before resuming a saved session."
            alert.runModal(); return
        }
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 14_000_512 else { throw fail("This is not a supported multiplayer save.") }
            let header = try Data(contentsOf: url).prefix(12)
            if header.count == 12, header.prefix(8) == Data("EMUXJNL1".utf8), header[8] == 2, (3...5).contains(Int(header[10])) {
                playerLimit.selectItem(at: Int(header[10]) - 2)
            } else { playerLimit.selectItem(at: 0) }
            resumeURL = url; resumeLabel.stringValue = "Resume: " + url.lastPathComponent
            status.stringValue = selectedROM == nil
                ? "Choose the matching library game, then create a room. All players verify the saved game before starting."
                : "Saved session selected for \(selectedROM?.game?.displayName ?? "the selected game"). Create a room to resume; all players verify the saved game before starting."
            refreshControls()
        } catch { status.stringValue = error.localizedDescription }
    }
    @objc private func clearMultiplayerSave() {
        resumeURL = nil; resumeLabel.stringValue = ""; refreshControls()
    }
    @objc private func saveMultiplayerGame() {
        guard let source = currentAutosaveURL else { return }
        do {
            let values = try source.resourceValues(forKeys: [.fileSizeKey])
            guard let size = values.fileSize, size > 0, size <= 14_000_512 else { throw fail("A confirmed multiplayer save is not ready yet.") }
            // The runtime atomically replaces this file; capture one complete
            // version before showing the destination panel.
            let data = try Data(contentsOf: source)
            guard data.count <= 14_000_512, data.prefix(8) == Data("EMUXJNL1".utf8) else { throw fail("The multiplayer save could not be read.") }
            let chooser = NSSavePanel(); chooser.title = "Save Multiplayer Game"
            chooser.allowedFileTypes = ["emuxsave"]; chooser.nameFieldStringValue = source.lastPathComponent
            chooser.directoryURL = URL.oeApplicationSupportDirectory.appendingPathComponent("Multiplayer Sessions", isDirectory: true)
            guard chooser.runModal() == .OK, let destination = chooser.url else { return }
            try data.write(to: destination, options: .atomic)
            status.stringValue = "Multiplayer game saved. Resume it from Host Game when everyone returns."
        } catch { status.stringValue = error.localizedDescription }
    }
    private func displayName() throws -> String {
        let value = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 32 else { throw fail("Enter a player name of 1–32 characters before creating or joining a room.") }; return value
    }
    private func authorizeRelay(_ base: URL, roomID: String) async throws -> [String: Any] {
        let result = try await api(base, "POST", "v1/rooms/" + roomID + "/relay-access", [:], token: memberToken)
        guard let network = result["network"] as? [String: Any],
              let servers = network["turn_servers"] as? [String], servers.count <= 4 else {
            throw fail("The lobby returned invalid relay connection settings.")
        }
        if servers.isEmpty {
            guard route.indexOfSelectedItem == 0 else { throw fail("This lobby has no relay available. Choose Automatic or Direct only.") }
            return network
        }
        guard let username = network["turn_username"] as? String, !username.isEmpty, username.utf8.count <= 512,
              let password = network["turn_password"] as? String, !password.isEmpty, password.utf8.count <= 512 else {
            throw fail("The relay returned incomplete connection credentials.")
        }
        return network
    }
    private func api(_ base: URL, _ method: String, _ path: String, _ body: [String: Any]? = nil, token: String = "") async throws -> [String: Any] {
        let url = base.appendingPathComponent(path)
        var request = URLRequest(url: url); request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if base.scheme == "http", !["localhost", "127.0.0.1", "::1"].contains(base.host ?? "") {
            throw fail("Internet lobbies require HTTPS. Local development is limited to this Mac.")
        }
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await session.data(for: request)
        guard data.count <= 128*1024, let response = response as? HTTPURLResponse,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw fail("The lobby sent an invalid response.") }
        guard (200..<300).contains(response.statusCode) else {
            let code = object["error"] as? String ?? "unavailable"
            let messages = ["not_found": "This relay needs an update to support automatic game matching.", "invalid_invite_code": "Enter the eight-character invite code, such as ABCD-EFGH.", "join_denied": "The room password is incorrect.", "room_unavailable": "Room not found on this lobby server. Check that both Macs use the same server in Settings and that the invite is current.",
                            "room_full": "Both player slots are occupied. Ask the host about watching.", "spectators_full": "All watcher slots are occupied.",
                            "spectators_disabled": "The host is not allowing spectators.", "incompatible_session": "The room compatibility does not match. Verify the game SHA-256 and install the same OpenEmu-NX build on both Macs.",
                            "rate_limited": "Too many attempts. Please wait a minute and try again.", "unauthorized": "Your room membership has expired.",
                            "downloads_disabled": "The host has disabled game downloads for this room.", "invalid_password": "Use a password of at most 128 characters.", "rom_transfer_pending": "Wait for the ROM transfer and import to finish before starting the game.", "rom_request_before_start": "The host has already opened the game connection. Leave and rejoin a fresh room, then request the ROM before starting.", "stale_rom_request": "This ROM request is no longer active.", "player_required": "Only players can request a ROM.", "host_required": "Only the host can change this room.",
                            "relay_unavailable": "This lobby has no relay available. Choose Automatic or Direct only."]
            throw NSError(domain: "NetworkPlayLobby", code: response.statusCode, userInfo: [NSLocalizedDescriptionKey: messages[code] ?? "The lobby could not complete this request (\(code))."])
        }
        return object
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        // Commit the field editor before disabling controls; otherwise AppKit can
        // discard the room name/password still being edited when a button fires.
        guard panel.makeFirstResponder(nil) else { return }
        busy = true; operationError = nil; status.stringValue = "Contacting lobby…"; refreshControls()
        Task { @MainActor in
            defer {
                self.busy = false
                self.refreshControls()
                if let id = self.closeAfterTransfer {
                    self.closeAfterTransfer = nil
                    if self.room?["id"] as? String == id { self.disconnectLobby(closeWindow: true) }
                } else if self.retryWindowClose {
                    self.retryWindowClose = false
                    self.panel.performClose(nil)
                }
            }
            do { try await operation() } catch {
                if self.closeAfterTransfer != nil { return }
                self.operationError = error.localizedDescription
                self.status.stringValue = error.localizedDescription
                let alert = NSAlert()
                alert.messageText = "Network Play could not complete the request"
                alert.informativeText = error.localizedDescription
                alert.addButton(withTitle: "OK")
                await alert.beginSheetModal(for: self.panel)
            }
        }
    }
    @objc static func hostLibraryGame(_ game: OEDBGame) {
        _ = shared.prepareLibraryGameForHosting(game)
    }
    static func browseMultiplayerSaves() {
        shared.show(0)
        shared.chooseMultiplayerSave()
    }
    @objc static func resumeLibraryGame(_ game: OEDBGame) {
        guard shared.prepareLibraryGameForHosting(game) else { return }
        shared.chooseMultiplayerSave()
    }
    @discardableResult
    private func prepareLibraryGameForHosting(_ game: OEDBGame) -> Bool {
        show(0)
        guard !busy, room == nil, gameProcess == nil else {
            status.stringValue = "Leave your current room before hosting another game."
            return false
        }
        guard let rom = game.defaultROM else {
            status.stringValue = "This game has no available ROM. Locate its file in your library first."
            return false
        }
        // A detail-page action must not carry another game's resume file into
        // the new room. The normal Host form remains responsible for options.
        if selectedROM?.objectID != rom.objectID { clearMultiplayerSave() }
        selectedROM = rom
        defaults.set(rom.objectID.uriRepresentation().absoluteString, forKey: prefix + "romID")
        updateSelectedGame()
        refreshControls()
        status.stringValue = "Choose who can join, then open the lobby to get your code."
        return true
    }
    private func updateSelectedGame() {
        let revision = UUID(); selectionRevision = revision
        guard let rom = selectedROM else { gameValidation.stringValue = ""; refreshGameHeader(); return }
        refreshGameHeader()
        gameValidation.textColor = .systemOrange
        gameValidation.stringValue = ""
        let system = rom.game?.system?.systemIdentifier ?? ""
        guard ["openemu.system.snes", "openemu.system.nes", "openemu.system.sg", "openemu.system.gba"].contains(system) else {
            gameValidation.stringValue = "! Experimental — this system needs a netplay core adapter"
            gameValidation.isHidden = false
            return
        }
        guard let source = rom.url else { return }
        let archiveIndex = rom.archiveFileIndex?.intValue
        Task { @MainActor [weak self] in
            let prepared = try? await NetworkROMPreparation.shared.prepare(source: source, index: archiveIndex, retainedRoot: nil)
            let sha = prepared?.sha256
            guard let self, self.selectionRevision == revision else { return }
            struct Catalog: Decodable { let games: [Entry] }
            struct Entry: Decodable { let rom_sha256: String; let runtime_profile: String; let status: String; let notes: String }
            let catalog = Bundle.main.url(forResource: "NetplayCompatibility", withExtension: "json")
                .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Catalog.self, from: $0) }
            if system == "openemu.system.snes", let entry = catalog?.games.first(where: { $0.rom_sha256 == sha && $0.runtime_profile == "snes9x-1.63-general-v2-abi1" && $0.status == "tested" }) {
                self.gameValidation.stringValue = "✓ Tested — " + entry.notes
                self.gameValidation.textColor = .secondaryLabelColor
                self.gameValidation.isHidden = false
            } else {
                self.gameValidation.stringValue = ""
            }
        }
    }
    private func refreshGameHeader() {
        guard let game = selectedROM?.game else {
            gameSubtitle.stringValue = ""
            gameLabel.stringValue = room?["game"] as? String ?? "Choose a game from your library."
            gameValidation.isHidden = true
            return
        }
        gameValidation.isHidden = gameValidation.stringValue.isEmpty
        let players = room?["capacity"] as? Int ?? (directHosting ? 2 : selectedPlayerCount)
        gameSubtitle.stringValue = "\(game.system?.name ?? "Game") · \(players) players"
        gameLabel.stringValue = game.displayName
    }
    @objc private func chooseGame() {
        guard let context = OELibraryDatabase.default?.mainThreadContext else {
            status.stringValue = "Finish opening your OpenEmu library first."; return
        }
        do {
            let request = NSFetchRequest<OEDBRom>(entityName: OEDBRom.entityName)
            let games = try context.fetch(request).filter { !$0.isDeleted && $0.game != nil }
            let browser = NetworkPlayLibraryBrowser(roms: games, selected: selectedROM)
            libraryBrowser = browser
            browser.present(on: panel) { [weak self] rom in
                guard let self else { return }
                self.libraryBrowser = nil
                guard let rom else { return }
                self.selectedROM = rom
                self.updateSelectedGame()
                self.defaults.set(rom.objectID.uriRepresentation().absoluteString, forKey: self.prefix + "romID")
                self.status.stringValue = "Library game selected. Compatibility is checked when creating or joining a room."
            }
        } catch { status.stringValue = "Could not read your library: " + error.localizedDescription }
    }
    @objc private func saveROMCachePreference() {
        defaults.set(keepUncompressed.state == .on, forKey: prefix + "keepUncompressed")
    }
    private func preparedROM(_ rom: OEDBRom) async throws -> NetworkROMPreparation.Prepared {
        guard let source = rom.url else { throw fail("The library ROM is missing.") }
        let index = rom.archiveFileIndex?.intValue
        let retained = keepUncompressed.state == .on
            ? URL.oeApplicationSupportDirectory.appendingPathComponent("Netplay ROM Cache", isDirectory: true) : nil
        if index != nil { status.stringValue = "Preparing compressed ROM for netplay…" }
        return try await NetworkROMPreparation.shared.prepare(source: source, index: index, retainedRoot: retained)
    }
    private func networkSystem(for profile: String) throws -> String {
        guard let system = NetworkPlayCore.system(forProfile: profile) else {
            throw fail("The host’s game uses a system or core this Mac cannot play online.")
        }
        return system
    }
    private func matchLibraryGame(expectedSHA: String, profile: String, allowTransfer: Bool = false, downloadIfMissing: Bool = false) async throws -> Bool {
        let system = try networkSystem(for: profile)
        guard let context = OELibraryDatabase.default?.mainThreadContext else { throw fail("Open your game library first.") }
        let request = NSFetchRequest<OEDBRom>(entityName: OEDBRom.entityName)
        let games = try context.fetch(request).filter {
            !$0.isDeleted && $0.game != nil && $0.url != nil
                && $0.game?.system?.systemIdentifier == system
        }
        status.stringValue = "Finding the host’s game in your library by extracted ROM SHA-256…"
        var match: Int?
        for (index, rom) in games.enumerated() {
            try Task.checkCancellation()
            if let prepared = try? await preparedROM(rom), prepared.sha256 == expectedSHA {
                match = index; break
            }
        }
        var chosen: OEDBRom?
        if let match { chosen = games[match] }
        else if downloadIfMissing && allowTransfer {
            // The direct join button already chose the source. Consent is still required.
            return false
        } else {
            let alert = NSAlert(); alert.messageText = "Game Required"
            alert.informativeText = allowTransfer
                ? "No matching game was found. Download the host’s copy or choose a library game to verify."
                : "No matching game was found. Downloads require a player code and permission from the host. Choose a library game or import the matching copy first."
            if allowTransfer { alert.addButton(withTitle: "Download Game…") }
            alert.addButton(withTitle: "Choose Library Game…")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            let answer = alert.runModal()
            if allowTransfer && answer == .alertFirstButtonReturn {
                selectedROM = nil; verifiedSHA = nil; refreshGameHeader()
                return false
            }
            guard answer == (allowTransfer ? .alertSecondButtonReturn : .alertFirstButtonReturn) else { throw fail("Join cancelled. Import the matching game and try again. Expected SHA-256: \(expectedSHA)") }
            let allGames = try context.fetch(request).filter { !$0.isDeleted && $0.game != nil }
            let browser = NetworkPlayLibraryBrowser(roms: allGames, selected: selectedROM)
            libraryBrowser = browser
            chosen = await withCheckedContinuation { continuation in
                browser.present(on: panel) { rom in continuation.resume(returning: rom) }
            }
            libraryBrowser = nil
            guard let rom = chosen else { throw fail("Join cancelled.") }
            let actual = try await preparedROM(rom).sha256
            guard actual == expectedSHA else {
                let mismatch = NSAlert(); mismatch.messageText = "Game SHA-256 does not match"
                mismatch.informativeText = "Host: \(expectedSHA)\nYour file: \(actual)\n\nThese are different game files. Choose the same revision as the host."
                mismatch.runModal()
                throw fail("Game SHA-256 mismatch. Host: \(expectedSHA). Your file: \(actual).")
            }
        }
        guard let rom = chosen, !rom.isDeleted else { throw fail("The library game is no longer available.") }
        selectedROM = rom
        verifiedSHA = expectedSHA
        romMatch.stringValue = "✓ ROM matches the host — SHA-256 verified."
        updateSelectedGame()
        defaults.set(rom.objectID.uriRepresentation().absoluteString, forKey: prefix + "romID")
        status.stringValue = "Matching game selected; SHA-256 verified. Joining…"
        return true
    }
    private func runtimeEnvironment(for selectedSystem: String?) throws -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        // Only trusted local metadata selects executable code; never use a remote plugin path.
        for key in ["NX_NETPLAY_BACKEND", "NX_NETPLAY_CORE", "NX_NETPLAY_SYSTEM", "NX_NETPLAY_VIEW", "NX_NETPLAY_PLAYERS"] { environment.removeValue(forKey: key) }
        let profile = (room?["compatibility"] as? [String: Any])?["profile"] as? String ?? ""
        let system = try selectedSystem ?? networkSystem(for: profile)
        if let coreName = NetworkPlayCore.name(for: system) {
            if system == "openemu.system.snes" {
                environment["NX_NETPLAY_BACKEND"] = coreName.lowercased()
                environment["NX_NETPLAY_PLAYERS"] = String(selectedPlayerCount)
                return environment
            }
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NetworkPlay/Cores/\(coreName).oecoreplugin")
            let core = FileManager.default.fileExists(atPath: bundled.path) ? bundled : URL.oeApplicationSupportDirectory.appendingPathComponent("Cores/\(coreName).oecoreplugin")
            guard let bundle = Bundle(url: core), bundle.bundleIdentifier == "org.openemu.\(coreName)",
                  let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
                throw fail("Install the \(coreName) core in Settings → Cores to use experimental netplay.")
            }
            environment["NX_NETPLAY_BACKEND"] = "openemu"
            environment["NX_NETPLAY_CORE"] = core.path
            environment["NX_NETPLAY_SYSTEM"] = system
            return environment
        }
        throw fail("Experimental netplay for this system still needs a compatible core adapter. Local play remains available.")
    }
    private func identity(expectedSHA: String? = nil) async throws -> [String: Any] {
        guard let rom = selectedROM, !rom.isDeleted, rom.managedObjectContext != nil,
              rom.url != nil else { throw fail("Choose an imported game from your OpenEmu library first.") }
        let runtimeEnvironment = try runtimeEnvironment(for: rom.game?.system?.systemIdentifier)
        let gameURL = try await preparedROM(rom).url
        let expected = expectedSHA?.lowercased()
        if let expected {
            // Report a different file as a SHA mismatch before the runtime's
            // supported-game gate can turn it into an unrelated error.
            let actual = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.hashFile(at: gameURL, hashFunction: .sha256)
            }.value
            guard actual == expected else {
                throw fail("Game SHA-256 mismatch. Host: \(expected). Your file: \(actual). Choose the same game revision as the host.")
            }
        }
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NetworkPlay/emu-identity")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw fail("This build is missing Network Play runtime support.") }
        let process = Process(); process.environment = runtimeEnvironment; let pipe = Pipe(); process.executableURL = helper; process.arguments = [gameURL.path]
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { task in
                let result = pipe.fileHandleForReading.readDataToEndOfFile()
                if task.terminationStatus == 0 { continuation.resume(returning: result) }
                else {
                    // Termination handlers run off the main thread. Check again
                    // if the file changed while the identity helper was reading.
                    let message: String
                    if let expected,
                       let actual = try? FileManager.default.hashFile(at: gameURL, hashFunction: .sha256),
                       actual != expected {
                        message = "Game SHA-256 mismatch. Host: \(expected). Your file: \(actual). Choose the same game revision as the host."
                    } else {
                        message = "The network runtime could not load this game. Check that it is a valid ROM for the selected system and that its core is installed."
                    }
                    continuation.resume(throwing: NSError(domain: "NetworkPlay", code: 2, userInfo: [NSLocalizedDescriptionKey: message]))
                }
            }
            do { try process.run() } catch { process.terminationHandler = nil; continuation.resume(throwing: error) }
        }
        guard let output = String(data: data, encoding: .utf8),
              let line = output.split(separator: "\n").last(where: { $0.hasPrefix("{\"protocol\"") }),
              let result = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { throw fail("Could not check game compatibility.") }
        if let expected {
            guard let actual = result["rom_sha256"] as? String else { throw fail("Could not verify the game file SHA-256.") }
            guard actual.lowercased() == expected else {
                throw fail("Game SHA-256 mismatch. Host: \(expected). Your file: \(actual). Choose the same game revision as the host.")
            }
        }
        return result
    }
    private func hostOptions(newRoom: Bool) throws -> [String: Any] {
        var result: [String: Any] = ["allow_downloads": shareROM.state == .on, "allow_spectators": spectators.state == .on, "spectator_limit": spectatorLimit.indexOfSelectedItem + 1]
        if newRoom { result["capacity"] = selectedPlayerCount; result["game"] = selectedROM?.game?.displayName ?? "Network game" }
        if newRoom {
            let enteredName = title.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let gameName = selectedROM?.game?.displayName.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let roomName = enteredName.isEmpty ? String((gameName.isEmpty ? "Game with friends" : gameName + " with friends").prefix(64)) : enteredName
            title.stringValue = roomName
            defaults.set(roomName, forKey: prefix + "roomName")
            result["title"] = roomName
            result["visibility"] = publicRoom.state == .on ? "public" : "unlisted"
            if protectedRoom.state == .off { result["password"] = "" }
            else if !password.stringValue.isEmpty { result["password"] = password.stringValue }
            else if newRoom { throw fail("Enter a password, or turn off Require a room password.") }
        }
        return result
    }
    @objc private func createRoom() {
        guard room == nil, gameProcess == nil else { return }
        perform {
            let base = try self.baseURL(); let username = try self.displayName()
            var body = try self.hostOptions(newRoom: true)
            let selected = self.selectedFallbackRelay
            body["relay_opt_in"] = selected != nil
            if let custom = selected?["broker_endpoint"] {
                body["relay_endpoint"] = custom
            } else {
                body["relay_id"] = selected?["id"] ?? ""
            }
            body["username"] = username; let compatibility = try await self.identity(); body["compatibility"] = compatibility
            self.verifiedSHA = compatibility["rom_sha256"] as? String
            self.romMatch.stringValue = "✓ Host game verified. Players must match its SHA-256."
            let response = try await self.api(base, "POST", "v1/rooms", body)
            try self.admit(response, tokenKey: "owner_token", base: base)
            self.password.stringValue = ""
            self.protectedRoom.state = .off
        }
    }
    private static func displayInvite(_ value:String)->String {NXDeviceLink.inviteCode(value)}
    private func formatEntry(_ field:NSTextField,_ formatter:(String)->String){
        let editor=field.currentEditor(),raw=editor?.string ?? field.stringValue,formatted=formatter(editor?.string ?? field.stringValue)
        guard raw != formatted else{return}
        let range=editor?.selectedRange ?? NSRange(location:(raw as NSString).length,length:0)
        func position(_ offset:Int)->Int {min((formatted as NSString).length,(formatter((raw as NSString).substring(to:min(offset,(raw as NSString).length))) as NSString).length)}
        let start=position(range.location),end=position(NSMaxRange(range));field.stringValue=formatted
        if let editor{editor.string=formatted;editor.selectedRange=NSRange(location:start,length:max(0,end-start))}
    }
    @objc private func standaloneAddressMode(_ sender:NSSegmentedControl){
        guard let field=standaloneAddressField else{return}
        standaloneAddresses[standaloneDNS ? 1:0]=field.stringValue
        standaloneDNS=sender.selectedSegment==1
        field.stringValue=standaloneAddresses[standaloneDNS ? 1:0]
        field.placeholderString=standaloneDNS ? "Host DNS name, e.g. games.example.com":"Host IP address, e.g. 192.168.1.10"
        formatEntry(field,standaloneDNS ? NXDeviceLink.dnsInput:NXDeviceLink.ipInput)
    }
    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if field === title {
            defaults.set(field.stringValue, forKey: prefix + "roomName")
            optionsChanged(); return
        }
        if field === password { optionsChanged(); return }
        if field === hostName { profileStatus.stringValue = ""; return }
        if field === name {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            // Do not rewrite the active field editor or persist an incomplete edit.
            if (1...24).contains(value.count), (field.currentEditor() as? NSTextView)?.hasMarkedText() != true {
                hostName.stringValue = value
                defaults.set(value, forKey: prefix + "displayName")
            }
            refreshControls()
            return
        }
        if field === standaloneCodeField {formatEntry(field,Self.displayDirectCode);return}
        if field === standaloneAddressField {formatEntry(field,standaloneDNS ? NXDeviceLink.dnsInput:NXDeviceLink.ipInput);return}
        if field === standalonePortField {formatEntry(field,NXDeviceLink.portInput);return}
        guard field === invite else { return }
        formatEntry(field,Self.displayInvite)
        let formatted = field.stringValue
        if !formatted.isEmpty { roomList.deselectAll(nil) }
        refreshControls()
    }
    @objc private func joinInvite() {
        guard !busy, room == nil, gameProcess == nil else { return }
        // ICE prioritizes direct host/STUN candidates; TURN is the fallback.
        route.selectItem(at: 0)
        join(locator: ["invite_code": invite.stringValue], secret: joinPassword.stringValue, role: joinRole.indexOfSelectedItem)
    }
    @objc private func joinListed() { joinSelection(spectating: false) }
    @objc private func spectateListed() { joinSelection(spectating: true) }
    private func joinSelection(spectating: Bool) {
        guard !busy, room == nil, listedRooms.indices.contains(roomList.selectedRow) else { return }
        if (try? displayName()) == nil { showProfile(); return }
        let listing = listedRooms[roomList.selectedRow]
        guard let id = listing["id"] as? String, !spectating || listing["allow_spectators"] as? Bool == true else { return }
        let base = (listing["relay_endpoint"] as? String).flatMap(URL.init(string:))
        var secret = ""
        if listing["requires_password"] as? Bool == true {
            let prompt = NSAlert()
            prompt.messageText = "Lobby password"
            let input = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
            prompt.accessoryView = input
            prompt.addButton(withTitle: spectating ? "Spectate" : "Join Lobby")
            prompt.addButton(withTitle: "Cancel")
            guard prompt.runModal() == .alertFirstButtonReturn else { return }
            secret = input.stringValue
        }
        join(locator: ["room_id": id], secret: secret, role: spectating ? 1 : 0, lobby: base)
    }
    private func join(locator: [String: Any], secret: String, role: Int, lobby: URL? = nil) {
        guard room == nil, gameProcess == nil else { return }
        perform {
            let base = try lobby ?? self.baseURL()
            var lookup = locator; lookup["password"] = secret
            let resolved = try await self.api(base, "POST", "v1/resolve", lookup)
            guard let target = resolved["room"] as? [String: Any],
                  let compatibility = target["compatibility"] as? [String: Any],
                  let expected = compatibility["rom_sha256"] as? String,
                  expected.range(of: "^[a-fA-F0-9]{64}$", options: .regularExpression) != nil else {
                throw self.fail("The host did not provide a valid game SHA-256.")
            }
            self.joiningPlayerCount = target["capacity"] as? Int ?? 2
            defer { self.joiningPlayerCount = nil }
            let haveROM = try await self.matchLibraryGame(expectedSHA: expected.lowercased(), profile: compatibility["profile"] as? String ?? "", allowTransfer: role == 0 && target["allow_downloads"] as? Bool == true)
            var body = locator
            body["username"] = try self.displayName(); body["password"] = secret; body["role"] = role == 0 ? "player" : "spectator"
            body["compatibility"] = haveROM ? try await self.identity(expectedSHA: expected) : compatibility
            let response = try await self.api(base, "POST", "v1/join", body)
            self.joinPassword.stringValue = ""
            try self.admit(response, tokenKey: "member_token", base: base)
            if !haveROM {
                self.romMatch.stringValue = "! No matching ROM in your library. Download the game before connecting."
                self.status.stringValue = "Request the game from the host to continue."
                let admittedID = self.room?["id"] as? String
                DispatchQueue.main.async { [weak self] in
                    guard let self, let admittedID, self.room?["id"] as? String == admittedID else { return }
                    self.downloadGame()
                }
            }
        }
    }
    @objc private func downloadGame() {
        guard !busy, let base = activeEndpoint, let compatibility = room?["compatibility"] as? [String: Any],
              let expected = compatibility["rom_sha256"] as? String, room?["allow_downloads"] as? Bool == true else { return }
        guard let originalID = room?["id"] as? String else { return }
        let consent = NSAlert(); consent.messageText = "Download this game from the host?"
        consent.informativeText = "Only accept if you own the game and are authorized to receive this copy. The host must approve. The file is verified by SHA-256 and imported into your library without replacing your ROMs or saves."
        consent.addButton(withTitle: "I Own the Game — Request Download"); consent.addButton(withTitle: "Cancel")
        guard consent.runModal() == .alertFirstButtonReturn else { return }
        perform {
            guard let id = self.room?["id"] as? String, id == originalID else { throw self.fail("Lobby unavailable.") }
            try await self.receiveROM(expectedSHA: expected.lowercased(), source: .lobby(base, id))
            _ = try await self.identity(expectedSHA: expected)
            self.romMatch.stringValue = "✓ Download complete — SHA-256 matches the host."
            self.status.stringValue = "Game imported. Waiting for the host to start."
        }
    }
    @objc private func cancelROMTransfer() { transferProcess?.terminate() }
    private struct DirectDownload {
        let address: String
        let port: Int
        let code: String
        let game: String
        let profile: String
    }

    private enum DownloadSource {
        case lobby(URL, String)
        case direct(DirectDownload)
    }

    private func receiveROM(expectedSHA: String, source: DownloadSource) async throws {
        guard let database = OELibraryDatabase.default else { throw fail("Library unavailable.") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NX-ROM-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let title: String
        let profile: String
        switch source {
        case .lobby:
            title = room?["game"] as? String ?? "Network Game"
            profile = (room?["compatibility"] as? [String: Any])?["profile"] as? String ?? ""
        case .direct(let request):
            title = request.game
            profile = request.profile
        }
        let safeTitle = String(title.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || " -_".unicodeScalars.contains($0) }.prefix(100))
        guard let fileExtension = NetworkPlayCore.fileExtension(for: try networkSystem(for: profile)) else {
            throw fail("Downloads are not available for this system.")
        }
        let destination = directory.appendingPathComponent((safeTitle.isEmpty ? "Network Game" : safeTitle) + fileExtension)
        var importURL = destination
        if !UserDefaults.standard.bool(forKey: OECopyToLibraryKey) {
            // In-place libraries need a user-selected permanent source, just as
            // a normal local import does. Never retain a temporary download URL.
            let save = NSSavePanel()
            save.title = "Save Downloaded ROM"
            save.message = "Your library keeps ROMs in their original locations. Choose where to keep this game."
            save.directoryURL = database.romsFolderURL
            save.nameFieldStringValue = destination.lastPathComponent
            guard await save.beginSheetModal(for: panel) == .OK, let url = save.url else { throw fail("ROM transfer cancelled.") }
            guard !FileManager.default.fileExists(atPath: url.path) else { throw fail("Choose a new filename; downloads never replace existing ROMs.") }
            importURL = url
        }
        let progressURL = directory.appendingPathComponent("transfer-progress.json")
        var launch: [String: Any] = ["rom_transfer_progress": progressURL.path, "receive_rom": destination.path,
                                     "expected_rom_sha256": expectedSHA, "headless": true]
        let process = Process(), input = Pipe(), output = Pipe()
        switch source {
        case let .lobby(base, id):
            status.stringValue = "Requesting permission from the host…"
            _ = try await api(base, "POST", "v1/rooms/\(id)/rom-request", [:], token: memberToken)
            launch["endpoint"] = base.absoluteString
            launch["room_id"] = id
            launch["token"] = memberToken
            launch["require_rom_approval"] = true
            launch["connection"] = "direct"
            if let servers = try selectedSTUN() { launch["stun_servers"] = servers }
            launch["room_events_url"] = Bundle.main.object(forInfoDictionaryKey: "NXRoomEventsURL") as? String
            process.environment = try runtimeEnvironment(for: selectedROM?.game?.system?.systemIdentifier)
            status.stringValue = "Waiting for host approval…"
        case .direct(let request):
            launch["direct_probe"] = true
            launch["direct_address"] = request.address
            launch["direct_port"] = request.port
            launch["connection_key"] = request.code
            status.stringValue = "Downloading directly from the host…"
        }
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NetworkPlay/NetworkPlay.app/Contents/MacOS/emu-live")
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        transferProcess = process
        cancelTransferButton.isHidden = false
        transferProgress.isHidden = false; transferProgress.isIndeterminate = true; transferProgress.startAnimation(nil)
        let monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let data = try? Data(contentsOf: progressURL), data.count < 4096,
                   let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let self {
                    let received = report["received"] as? Double ?? 0, total = report["total"] as? Double ?? 0
                    self.transferProgress.isIndeterminate = total <= 0
                    if total > 0 {
                        self.transferProgress.stopAnimation(nil); self.transferProgress.doubleValue = received / total * 100
                        self.status.stringValue = "Downloading ROM: \(Int(received / total * 100))% — \(Int(received / 1024)) / \(Int(total / 1024)) KB"
                    } else { self.status.stringValue = report["phase"] as? String ?? "Waiting for host approval…" }
                }
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { break }
            }
        }
        defer { monitor.cancel(); transferProgress.stopAnimation(nil); transferProgress.isHidden = true; transferProcess = nil; cancelTransferButton.isHidden = true }
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: launch) + Data([10]))
        try input.fileHandleForWriting.close()
        let result = await Task.detached(priority: .utility) { () -> (Int32, Data) in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, data)
        }.value
        guard result.0 == 0 else {
            let response = try? JSONSerialization.jsonObject(with: result.1) as? [String: Any]
            throw fail(response?["error"] as? String ?? "ROM transfer failed. Ask the host to allow ROM downloads, then try again.")
        }
        monitor.cancel(); status.stringValue = "Download complete. Verifying SHA-256…"
        let actual = try await Task.detached(priority: .utility) { try FileManager.default.hashFile(at: destination, hashFunction: .sha256) }.value
        guard actual == expectedSHA else { throw fail("Received ROM SHA-256 does not match the host. The file was not imported.") }
        if importURL != destination { try FileManager.default.copyItem(at: destination, to: importURL) }
        status.stringValue = "SHA-256 verified. Importing the received game…"
        let romID: NSManagedObjectID? = await withCheckedContinuation { continuation in
            let started = database.importer.importItem(at: importURL) { id in continuation.resume(returning: id) }
            if !started { continuation.resume(returning: nil) }
        }
        guard let romID, let rom = try database.mainThreadContext.existingObject(with: romID) as? OEDBRom else {
            throw fail("The ROM passed verification but could not be imported. Please retry the transfer or import your local copy.")
        }
        selectedROM = rom
        if rom.game?.boxImage == nil { rom.game?.requestInfoSync() }
        verifiedSHA = expectedSHA
        romMatch.stringValue = "✓ ROM matches the host — SHA-256 verified."
        updateSelectedGame()
        defaults.set(rom.objectID.uriRepresentation().absoluteString, forKey: prefix + "romID")
        if case let .lobby(base, id) = source {
            _ = try await api(base, "POST", "v1/rooms/\(id)/rom-request", ["complete": true], token: memberToken)
        }
    }

    private func admit(_ response: [String: Any], tokenKey: String, base: URL) throws {
        guard let room = response["room"] as? [String: Any], let token = response[tokenKey] as? String, room["id"] is String else { throw fail("The lobby returned an incomplete room.") }
        guestLaunch = NXGuestLaunch()
        gameMessage = nil; self.room = room; memberToken = token; activeEndpoint = base; renderRoom()
        roomHeartbeatNanoseconds = UInt64(min(60,max(10,response["heartbeat_seconds"] as? Int ?? 20))) * 1_000_000_000
        startRoomEvents(response["events_url"] as? String)
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: self?.roomEventsConnected == true && self?.waitingGuest != true ? (self?.roomHeartbeatNanoseconds ?? 20_000_000_000) : 3_000_000_000) } catch { return }
                guard let self, self.room != nil else { return }
                self.roomSocket?.sendPing { _ in }
                if !self.busy { await self.heartbeat() }
            }
        }
    }
    private func startRoomEvents(_ address: String?) {
        stopRoomEvents()
        // Never send membership credentials to a URL supplied by an arbitrary lobby.
        guard let address, address == Bundle.main.object(forInfoDictionaryKey: "NXRoomEventsURL") as? String,
              let url = URL(string: address), url.scheme == "wss",
              let id = room?["id"] as? String else { return }
        let token = memberToken
        roomEventsTask = Task { @MainActor [weak self] in
            var backoff: UInt64 = 1
            while !Task.isCancelled {
                guard let self, self.room?["id"] as? String == id, self.memberToken == token else { return }
                var request = URLRequest(url: url)
                request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
                request.setValue(id, forHTTPHeaderField: "X-NX-Room-ID")
                let socket = self.session.webSocketTask(with: request)
                self.roomSocket = socket; socket.maximumMessageSize = 4096; socket.resume()
                do {
                    // Snapshot after subscribing closes the subscribe/snapshot race.
                    try await socket.send(.string("{\"action\":\"ping\"}"))
                    self.roomEventsConnected = true
                    await self.heartbeat()
                    while !Task.isCancelled {
                        let message = try await socket.receive()
                        let data: Data
                        switch message {
                        case .string(let text): data = Data(text.utf8)
                        case .data(let bytes): data = bytes
                        @unknown default: continue
                        }
                        guard let event = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                              event["room_id"] as? String == id, event["type"] as? String != "signal_available" else { continue }
                        if event["type"] as? String == "signal_available" {continue}
                        backoff = 1
                        // Fetch the authenticated view; events never contain room secrets.
                        await self.heartbeat()
                    }
                } catch { /* Heartbeat polling covers reconnects and service outages. */ }
                self.roomEventsConnected = false
                socket.cancel(with: .goingAway, reason: nil)
                guard !Task.isCancelled else { return }
                do { try await Task.sleep(nanoseconds: backoff * 1_000_000_000) } catch { return }
                backoff = min(backoff * 2, 30)
            }
        }
    }
    private func stopRoomEvents() {
        roomEventsTask?.cancel(); roomEventsTask = nil
        roomSocket?.cancel(with: .goingAway, reason: nil); roomSocket = nil
        roomEventsConnected = false
    }
    private func renderRoom() {
        guard let room else { roomStatus.stringValue = ""; return }
        if let direct=standaloneConfiguration {
            let addresses=room["role"] as? String == "host" ? standaloneAddressInfo.stringValue : "Host address: \(direct["direct_address"] ?? "")"
            roomStatus.stringValue="Direct Connect · \(room["role"] as? String ?? "")\nGame: \(room["title"] as? String ?? "")\n\(addresses)\nUDP port: \(direct["direct_port"] ?? "") · Game code: \(Self.displayDirectCode(direct["connection_key"] as? String ?? ""))"
            if room["role"] as? String == "host" {
                roomStatus.stringValue += directShareROM.state == .on ? " · Downloads on" : " · Downloads off"
            }
            if let watch = direct["watch_code"] as? String {
                roomStatus.stringValue += "\nWatch code: \(Self.displayDirectCode(watch))"
            } else if room["role"] as? String == "spectator" {
                roomStatus.stringValue = roomStatus.stringValue.replacingOccurrences(of: "Game code:", with: "Watch code:")
            }
            status.stringValue=gameMessage ?? "Opening direct connection…"
            copyButton.title="Copy Connection Details";refreshControls();return
        }
        copyButton.title="Copy Invite"
        let role = room["role"] as? String ?? "member"
        roomStatus.stringValue = "\(room["title"] as? String ?? "Room") · \(role.capitalized)\nPlayers connected: \(room["occupancy"] as? Int ?? 1)/\(room["capacity"] as? Int ?? 2) · Spectators: \(room["spectators"] as? Int ?? 0)/\(room["spectator_limit"] as? Int ?? 0)"
        if let code = room["invite_code"] as? String {
            roomStatus.stringValue = (room["visibility"] as? String == "public" ? "Listed in Public Games" : "Invite only")
            roomStatus.stringValue += room["requires_password"] as? Bool == true ? " · Share the password separately." : ""
            roomStatus.stringValue += "\nInvite code   \(Self.displayInvite(code))"
        }
        if let remaining = room["lifetime_remaining_seconds"] as? Int, remaining <= 900 {
            let minutes = max(0, Int(ceil(Double(remaining) / 60)))
            roomStatus.stringValue += "\nSession ends in \(minutes) minute\(minutes == 1 ? "" : "s"). Save and start a new room to continue."
        }
        if role == "guest", guestLaunch.sessionID != nil, guestLaunch.pending == nil, gameProcess == nil, !gameLaunching {
            status.stringValue = gameMessage ?? "The game is still running. Retry the connection or leave the lobby."
            refreshControls()
            return
        }
        let preparing = guestLaunch.sessionID == nil ? "Waiting for game session details…" : "Preparing to join the game…"
        status.stringValue = gameMessage ?? (gameProcess == nil ? (role == "host" ? ((room["occupancy"] as? Int ?? 1) < selectedPlayerCount ? "You are hosting. Share your invite; waiting for all selected players." : "Players are in the room. Choose Start Game.") : (room["state"] as? String == "playing" ? preparing : "You have joined the room. Waiting for the host to start the game.")) : "Network game window is open. Spectators are read-only.")
        refreshControls()
    }
    private var waitingGuest: Bool {
        standaloneConfiguration == nil && room?["role"] as? String == "guest" &&
        gameProcess == nil && (guestLaunch.sessionID == nil || guestLaunch.pending != nil)
    }

    private func connectReadyGuest() {
        guard let id = guestLaunch.pending, !busy, !gameLaunching, gameProcess == nil,
              transferProcess == nil, standaloneConfiguration == nil, panel.attachedSheet == nil,
              let sha = (room?["compatibility"] as? [String:Any])?["rom_sha256"] as? String,
              verifiedSHA == sha.lowercased(), selectedROM?.url != nil,
              guestLaunch.claim(id) else { return }
        gameMessage = nil
        launchGame()
    }

    private func heartbeat() async {
        guard standaloneConfiguration == nil, !heartbeatInFlight, let base = activeEndpoint, let id = room?["id"] as? String else { return }
        let token = memberToken
        heartbeatInFlight = true
        defer { heartbeatInFlight = false }
        do {
            var result = try await api(base, "POST", "v1/rooms/\(id)/heartbeat", [:], token: token)
            if NXGuestLaunch.needsSessionLookup(result) {
                result = try await api(base, "GET", "v1/rooms/\(id)/session", token: token)
            }
            guard room?["id"] as? String == id, memberToken == token, !busy else { return }
            if let current = result["room"] as? [String: Any] {
                room = current
                guestLaunch.update(result)
                renderRoom()
                offerROMRequest()
                connectReadyGuest()
            }
        } catch {
            guard room?["id"] as? String == id, memberToken == token, !busy else { return }
            let failure = error as NSError
            if failure.domain == "NetworkPlayLobby" && [401,404].contains(failure.code) { clearRoom() }
            status.stringValue = "Room update failed: " + error.localizedDescription
        }
    }
    private func addDownloadMetadata(_ rom:OEDBRom,to config:inout [String:Any]) {
        if let summary=rom.game?.gameDescription {
            config["game_summary"]=String(decoding:summary.utf8.prefix(8000),as:UTF8.self)
        }
        guard let url=rom.game?.boxImage?.imageURL,let image=NSImage(contentsOf:url),
              image.size.width>0,image.size.height>0 else{return}
        for edge in [320,200,128] {
            let scale=CGFloat(edge)/max(image.size.width,image.size.height)
            let size=NSSize(width:max(1,round(image.size.width*scale)),height:max(1,round(image.size.height*scale)))
            guard let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width),pixelsHigh:Int(size.height),bitsPerSample:8,samplesPerPixel:3,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
                  let context=NSGraphicsContext(bitmapImageRep:bitmap) else{continue}
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current=context
            context.imageInterpolation = .high
            image.draw(in:NSRect(origin:.zero,size:size))
            NSGraphicsContext.restoreGraphicsState()
            if let data=bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.8]),data.count<=24576 {
                config["game_artwork"]=data.base64EncodedString()
                break
            }
        }
    }
    private func sendRequestedROM(base: URL, roomID: String) async throws {
        guard let selectedROM else { throw fail("Choose the host’s game first.") }
        let rom = try await preparedROM(selectedROM).url
        let progressDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: progressDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: progressDirectory) }
        let progressURL = progressDirectory.appendingPathComponent("upload.json")
        var config: [String: Any] = ["endpoint": base.absoluteString, "room_id": roomID, "token": memberToken,
                                    "rom_transfer_progress": progressURL.path, "rom": rom.path, "serve_rom": true, "headless": true, "allow_rom_transfer": true,
                                    "connection": "automatic", "rollback": true, "delay": 3]
        config["system_identifier"] = selectedROM.game?.system?.systemIdentifier ?? ""
        addDownloadMetadata(selectedROM,to:&config)
        if let servers = try selectedSTUN() { config["stun_servers"] = servers }
        config["connection"]="direct"
        config["room_events_url"]=Bundle.main.object(forInfoDictionaryKey:"NXRoomEventsURL") as? String
        if base.scheme == "http", ["127.0.0.1", "localhost"].contains(base.host ?? "") { config["local_test_mode"] = true }
        let process = Process(), input = Pipe(), output = Pipe()
        process.environment = try runtimeEnvironment(for: selectedROM.game?.system?.systemIdentifier)
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NetworkPlay/NetworkPlay.app/Contents/MacOS/emu-live")
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        transferProcess = process; cancelTransferButton.isHidden = false
        transferProgress.isHidden = false; transferProgress.isIndeterminate = true; transferProgress.startAnimation(nil)
        let monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let self, let data = try? Data(contentsOf: progressURL), data.count < 4096,
                   let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let sent = report["received"] as? Double, let total = report["total"] as? Double,
                   total > 0, sent >= 0, sent <= total {
                    self.transferProgress.stopAnimation(nil); self.transferProgress.isIndeterminate = false
                    self.transferProgress.doubleValue = sent / total * 100
                    self.status.stringValue = sent == total ? "Upload sent. Waiting for the player to verify and import the game…" :
                        "Uploading ROM: \(Int(sent / total * 100))% — \(Int(sent / 1024)) / \(Int(total / 1024)) KB"
                }
                do { try await Task.sleep(nanoseconds: 200_000_000) } catch { break }
            }
        }
        defer { monitor.cancel() }
        defer { transferProcess = nil; cancelTransferButton.isHidden = true; transferProgress.stopAnimation(nil); transferProgress.isHidden = true }
        status.stringValue = "Waiting for a direct connection to the player…"
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: config) + Data([10])); try input.fileHandleForWriting.close()
        let result = await Task.detached(priority: .utility) { () -> (Int32, Data) in
            let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit(); return (process.terminationStatus, data)
        }.value
        guard result.0 == 0 else {
            let lines = String(data: result.1, encoding: .utf8)?.split(separator: "\n") ?? []
            let response = lines.last.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            throw fail(response?["error"] as? String ?? "ROM transfer cancelled or failed.")
        }
        let current = try await api(base, "GET", "v1/rooms/\(roomID)", nil, token: memberToken)
        if let value = current["room"] as? [String: Any] { room = value; renderRoom() }
        status.stringValue = "ROM received and imported by the player. You can now Start Game."
    }
    private func offerROMRequest() {
        guard room?["role"] as? String == "host", !busy, gameProcess == nil,
              let request = room?["rom_request"] as? [String: Any], request["status"] as? String == "pending",
              let requestID = request["id"] as? String, !promptedROMRequests.contains(requestID),
              panel.attachedSheet == nil, let base = activeEndpoint, let roomID = room?["id"] as? String else { return }
        promptedROMRequests.insert(requestID)
        let alert = NSAlert(); alert.messageText = "Send this ROM to the player?"
        alert.informativeText = "\(request["username"] as? String ?? "Player 2") needs \(selectedROM?.game?.displayName ?? "the selected game") and has confirmed ownership. Send only if you are authorized to share this copy. The ROM is transferred and imported before you start the game. No game window opens during the transfer."
        alert.addButton(withTitle: "Send ROM"); alert.addButton(withTitle: "Decline")
        alert.beginSheetModal(for: panel) { [weak self] answer in
            guard let self, self.room?["id"] as? String == roomID else { return }
            let allow = answer == .alertFirstButtonReturn
            self.perform {
                _ = try await self.api(base, "POST", "v1/rooms/\(roomID)/rom-request", ["id": requestID, "allow": allow], token: self.memberToken)
                if allow {
                    self.shareROM.state = .on
                    self.status.stringValue = "ROM request approved. Opening the transfer connection…"
                    try await self.sendRequestedROM(base: base, roomID: roomID)
                } else { self.status.stringValue = "ROM request declined. The player has been notified." }
            }
        }
    }
    private func makeDirectoryTable(_ table: NSTableView, columns: [(String, String, CGFloat)]) -> NSScrollView {
        for (key, name, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(key))
            column.title = name; column.width = width; column.minWidth = width; table.addTableColumn(column)
        }
        table.delegate = self; table.dataSource = self; table.rowHeight = 48
        table.usesAlternatingRowBackgroundColors = true; table.allowsEmptySelection = true
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        // Let the list yield space to the admission controls. The tab's bottom
        // constraint keeps every button inside its parent's hit-testing bounds.
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        return scroll
    }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === roomList ? listedRooms.count : relays.count }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if panel.attachedSheet == nil, notification.object as? NSTableView === roomList, roomList.selectedRow >= 0 { invite.stringValue = "" }
        refreshControls()
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let key = tableColumn?.identifier.rawValue else { return nil }
        let text: String
        if tableView === roomList {
            guard listedRooms.indices.contains(row) else { return nil }
            let item = listedRooms[row]
            switch key {
            case "game": text = "\(item["title"] as? String ?? "Game")\nHost: \(item["host_name"] as? String ?? "Player")"
            case "relay": text = item["relay_name"] as? String ?? "Relay"
            case "players": text = "\(item["occupancy"] as? Int ?? 0)/\(item["capacity"] as? Int ?? 2)"
            default: text = (item["requires_password"] as? Bool == true ? "Password" : "Open") + (item["allow_spectators"] as? Bool == true ? " · Watch" : "")
            }
        } else {
            guard relays.indices.contains(row) else { return nil }
            let relay = relays[row]
            switch key {
            case "name": text = "\(relay["name"] ?? "Relay")\n\(relay["region"] ?? "")"
            case "operator": text = relay["operator"] ?? ""
            default: text = relayStatus[relay["endpoint"] ?? ""] ?? "Not checked"
            }
        }
        let cell = NSTableCellView(); let field = NSTextField(labelWithString: text)
        field.maximumNumberOfLines = 2; field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(field); cell.textField = field
        NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6), field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }
    private func rebuildRelayPicker() {
        if !defaults.bool(forKey: prefix + "explicitRelayV2") {
            defaults.set("", forKey: prefix + "relayID")
            defaults.set(true, forKey: prefix + "explicitRelayV2")
        }
        let selected = defaults.string(forKey: prefix + "relayID") ?? ""
        let personal = defaults.array(forKey: prefix + "personalRelays") as? [[String:String]] ?? []
        for item in personal where !relays.contains(where: { $0["id"] == item["id"] }) {
            relays.append(item)
        }
        relays.removeAll { ($0["id"] ?? "").isEmpty }
        relayPicker.removeAllItems()
        relayPicker.addItem(withTitle: "None")
        for relay in relays {
            let title = "\(relay["name"] ?? "Relay") · \(relay["region"] ?? "")"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = relay["id"]
            relayPicker.menu?.addItem(item)
            if relay["id"] == selected { relayPicker.select(item) }
        }
        relayTable.reloadData()
    }
    private var selectedFallbackRelay: [String: String]? {
        guard let id = relayPicker.selectedItem?.representedObject as? String else { return nil }
        return relays.first { $0["id"] == id }
    }
    @objc private func selectRelay() {
        guard room == nil else { return }
        let id = selectedFallbackRelay?["id"] ?? ""
        defaults.set(id, forKey: prefix + "relayID")
        status.stringValue = id.isEmpty ? "Relay fallback is off." : "Your chosen relay is an optional gameplay fallback. Files always transfer directly."
    }
    @objc private func useSelectedRelay() {
        guard !busy, room == nil, gameProcess == nil, relays.indices.contains(relayTable.selectedRow),
              let id = relays[relayTable.selectedRow]["id"],
              let item = relayPicker.itemArray.first(where: { ($0.representedObject as? String) == id }) else { return }
        relayPicker.select(item)
        selectRelay()
    }
    @objc private func addRelay() {
        guard room == nil else {status.stringValue="Leave the room before changing relay services.";return}
        let dialog=NSAlert();dialog.messageText="Add Your Relay"
        dialog.informativeText="Enter the HTTPS address of an OpenEmu-NX relay service you trust. It is saved on this Mac; registration is optional. File transfers never use it."
        let field=NSTextField(string:"");field.placeholderString="https://relay.example.com"
        field.frame=NSRect(x:0,y:0,width:380,height:28);dialog.accessoryView=field
        dialog.addButton(withTitle:"Add Relay");dialog.addButton(withTitle:"Cancel")
        guard dialog.runModal() == .alertFirstButtonReturn else{return}
        guard var origin=URLComponents(string:field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)),origin.scheme == "https",let host=origin.host,host.contains("."),origin.user == nil,origin.password == nil,origin.query == nil,origin.fragment == nil,["","/"].contains(origin.path),field.stringValue.count<=280 else {status.stringValue="Enter an HTTPS relay origin, such as https://relay.example.com.";return}
        origin.path="";guard let value=origin.string else{return}
        var personal=defaults.array(forKey:prefix + "personalRelays") as? [[String:String]] ?? []
        guard personal.count<16 else{status.stringValue="Up to 16 personal relays can be saved.";return}
        let item=["id":"custom:"+value,"name":host,"region":"Personal relay","operator":"User added","broker_endpoint":value]
        personal.removeAll{$0["id"]==item["id"]};personal.append(item)
        defaults.set(personal,forKey:prefix + "personalRelays");defaults.set(true,forKey:prefix + "explicitRelayV2");defaults.set(item["id"],forKey:prefix + "relayID")
        relays.removeAll{$0["id"]==item["id"]};relays.append(item);rebuildRelayPicker();selectRelay()
    }
    private func discoverDirectHost(address:String,port:Int,code:String) async throws -> [String:Any] {
        let process=Process(),input=Pipe(),output=Pipe()
        process.executableURL=Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NetworkPlay/emu-live")
        process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:["direct_probe":true,"direct_address":address,"direct_port":port,"connection_key":code])+Data([10]))
        try input.fileHandleForWriting.close()
        let result=await Task.detached(priority:.utility){let data=output.fileHandleForReading.readDataToEndOfFile();process.waitUntilExit();return (process.terminationStatus,data)}.value
        guard result.1.count<=131072,let object=try JSONSerialization.jsonObject(with:result.1) as? [String:Any] else{throw fail("Invalid direct host response.")}
        guard result.0==0 else{throw fail(object["error"] as? String ?? "Could not contact the direct host.")}
        return object
    }
    @objc private func removeSavedRelay(){
        guard room == nil,gameProcess == nil,relays.indices.contains(relayTable.selectedRow) else{return}
        let id=relays[relayTable.selectedRow]["id"] ?? ""
        guard id.hasPrefix("custom:") else{status.stringValue="Only your saved relays can be removed. Set Relay Fallback to None in Host Game to disable it.";return}
        var personal=defaults.array(forKey:prefix+"personalRelays") as? [[String:String]] ?? []
        personal.removeAll{$0["id"]==id};defaults.set(personal,forKey:prefix+"personalRelays")
        if defaults.string(forKey:prefix+"relayID")==id{defaults.set("",forKey:prefix+"relayID")}
        relays.removeAll{$0["id"]==id};rebuildRelayPicker();status.stringValue="Saved relay removed from this Mac."
    }
    @objc private func registerRelay() { if let url = directoryURL { NSWorkspace.shared.open(url) } }
    @objc private func refreshDirectory() {
        guard !directoryRefreshing else { return }
        directoryRefreshing = true
        refreshControls()
        Task { @MainActor in
            defer { self.directoryRefreshing = false; self.refreshControls() }
            self.catalogMessage = ""
            var refreshedRooms: [[String: Any]] = []
            do {
                let base = try self.baseURL()
                let result = try await self.api(base, "GET", "v1/relays")
                guard result["schema"] as? Int == 2, let items = result["relays"] as? [[String: Any]], items.count <= 100 else { throw self.fail("Invalid relay directory.") }
                self.relays = (self.defaults.array(forKey:self.prefix + "personalRelays") as? [[String:String]] ?? []) + items.compactMap { item in
                    guard let id = item["id"] as? String, let name = item["name"] as? String,
                          let region = item["region"] as? String, let operatorName = item["operator"] as? String else { return nil }
                    return ["id": id, "name": name, "region": region, "operator": operatorName, "endpoint": base.absoluteString]
                }
                self.rebuildRelayPicker()
                let listing = try await self.api(base, "GET", "v1/rooms")
                guard let rooms = listing["rooms"] as? [[String: Any]], rooms.count <= 1024 else { throw self.fail("Invalid room list.") }
                for var room in rooms where room["visibility"] as? String == "public" {
                    room["relay_endpoint"] = base.absoluteString
                    refreshedRooms.append(room)
                }
                self.relayStatus = [base.absoluteString: "Registered"]
            } catch {
                self.catalogMessage = "Catalog refresh failed: " + error.localizedDescription
                if self.room == nil && !self.busy && self.operationError == nil && (self.navigation.selectedSegment == 2 || (self.navigation.selectedSegment == 1 && self.joiningMode.selectedSegment == 0)) { self.status.stringValue = self.catalogMessage }
                return
            }
            let selected = self.listedRooms.indices.contains(self.roomList.selectedRow) ? self.listedRooms[self.roomList.selectedRow] : nil
            self.listedRooms = refreshedRooms
            self.relayTable.reloadData(); self.roomList.reloadData()
            if let selected, let index = refreshedRooms.firstIndex(where: { $0["id"] as? String == selected["id"] as? String && $0["relay_endpoint"] as? String == selected["relay_endpoint"] as? String }) {
                self.roomList.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            }
            if !refreshedRooms.isEmpty && self.roomList.selectedRow < 0 && self.invite.stringValue.isEmpty {
                self.roomList.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
            let offline = self.relayStatus.values.filter { $0 == "Unreachable" }.count
            if self.room == nil && !self.busy && self.operationError == nil && self.navigation.selectedSegment == 1 && self.joiningMode.selectedSegment == 0 { self.status.stringValue = self.catalogMessage + "\(self.listedRooms.count) public game(s) across \(self.relays.count) relay(s)." + (offline > 0 ? " \(offline) relay(s) could not be reached." : "") + " Choose Refresh to update the list." }
        }
    }
    @objc private func updateHost() {
        guard standaloneConfiguration == nil else{return}
        guard let base = activeEndpoint, let id = room?["id"] as? String else { return }
        perform {
            let options = try self.hostOptions(newRoom: false); self.password.stringValue = ""
            let result = try await self.api(base, "POST", "v1/rooms/\(id)/settings", options, token: self.memberToken)
            self.room = result["room"] as? [String: Any]; self.renderRoom()
        }
    }
    private var standaloneLocalAddress:String {
        var list:UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list)==0 else{return "Unavailable"};defer{freeifaddrs(list)}
        var p=list
        while let item=p {defer{p=item.pointee.ifa_next}
            guard let a=item.pointee.ifa_addr,a.pointee.sa_family==UInt8(AF_INET),item.pointee.ifa_flags & UInt32(IFF_LOOPBACK)==0 else{continue}
            var name=[CChar](repeating:0,count:Int(NI_MAXHOST))
            if getnameinfo(a,socklen_t(a.pointee.sa_len),&name,socklen_t(name.count),nil,0,NI_NUMERICHOST)==0{return String(cString:name)}
        };return "Unavailable"
    }
    @objc private func showHostingHelp(){
        let help=NSAlert();help.messageText="Host without the lobby or relay"
        help.informativeText="Choose a game and Direct Connect. Share the public IP, UDP port and six-digit game code with your friend. Use the local IP on the same network. On the host router, forward only that UDP port to the host device if Internet joining fails. Double NAT or carrier-grade NAT may need an ISP change or lobby-assisted play. Do not disable the firewall. A public-IP lookup does not prove the port can receive connections. The full guide ships in docs/HOSTING.md with this feature release."
        help.addButton(withTitle:"OK");help.addButton(withTitle:"Project on GitHub")
        if help.runModal() == .alertSecondButtonReturn {NSWorkspace.shared.open(URL(string:"https://github.com/csilvertooth/OpenEmu-NX")!)}
    }
    @objc private func hostStandalone(){configureStandalone(host:true)}
    @objc private func joinStandalone(){configureStandalone(host:false)}
    private func renderStandaloneAddress(){
        let publicIP=standalonePublicAddress ?? (standaloneAddressLookup ? "Detecting…":"Unavailable")
        standaloneAddressInfo.stringValue="Public IP: " + publicIP + "\nLocal IP: " + standaloneLocalAddress
        if standaloneConfiguration != nil { renderRoom() }
    }
    @objc private func refreshStandaloneAddress(){
        guard !standaloneAddressLookup else{return}
        standaloneAddressLookup=true;renderStandaloneAddress()
        Task {
            defer{standaloneAddressLookup=false;renderStandaloneAddress()}
            var request=URLRequest(url:URL(string:"https://checkip.amazonaws.com")!);request.timeoutInterval=5
            do {let (data,response)=try await session.data(for:request)
                guard (response as? HTTPURLResponse)?.statusCode==200,data.count<=64,let ip=String(data:data,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines) else{throw fail("Address lookup unavailable")}
                var address=in_addr();guard ip.withCString({inet_pton(AF_INET,$0,&address)})==1 else{throw fail("Invalid address")}
                standalonePublicAddress=ip
            }catch{standalonePublicAddress="Unavailable — LAN play still works"}
        }
    }
    nonisolated static func displayDirectCode(_ input:String)->String {NXDeviceLink.directCode(input)}
    nonisolated static func newDirectCode()->String {displayDirectCode(String(format:"%06u",arc4random_uniform(1_000_000)))}
    @objc private func downloadAndJoinDirect() {
        guard navigation.selectedSegment == 1, joiningMode.selectedSegment == 1 else { return }
        configureStandalone(host: false, downloadIfMissing: true)
    }
    private func configureStandalone(host:Bool, downloadIfMissing: Bool = false){
        guard !busy,room == nil,gameProcess == nil,(!host || selectedROM != nil) else{status.stringValue="Choose a library game and leave the current room first.";return}
        let secret = (host ? Self.newDirectCode() : directCode.stringValue)
            .replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hostAddress = host ? "" : directAddress.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let udpPort = Int(host ? hostPort.stringValue : directPort.stringValue),
              (1024...65535).contains(udpPort), secret.count == 6, secret.allSatisfy({ $0.isASCII && $0.isNumber }),
              host || NXDeviceLink.validAddress(hostAddress, dns: standaloneDNS) else {
            status.stringValue = "Enter a valid IP address or DNS name, UDP port (1024–65535) and six-digit game code."
            return
        }
        if host && selectedPlayerCount > 2 && resumeURL != nil {
            status.stringValue = "This save requires more than two players. Choose Public Game to resume."
            return
        }
        if host && standalonePublicAddress == nil { refreshStandaloneAddress() }
        playerLimit.selectItem(at: 0)
        self.perform {
            _ = try self.displayName()
            var hostIdentity:[String:Any]?
            var role = host ? "host" : "guest"
            if !host {
                self.status.stringValue="Contacting host and identifying its game…"
                let manifest=try await self.discoverDirectHost(address:hostAddress,port:udpPort,code:secret)
                guard let compatibility = manifest["compatibility"] as? [String: Any],
                      let sha = compatibility["rom_sha256"] as? String, NXIncrementalSaveBackup.validHash(sha),
                      let profile = compatibility["profile"] as? String else { throw self.fail("The host returned invalid game information.") }
                // Older hosts can leave the system out; the profile then decides.
                if let system = manifest["system"] as? String, !system.isEmpty, try self.networkSystem(for: profile) != system {
                    throw self.fail("The host’s system does not match its game core.")
                }
                if manifest["spectator"] as? Bool == true { role = "spectator" }
                let allowTransfer = role == "guest" && manifest["allow_downloads"] as? Bool == true
                if downloadIfMissing && !allowTransfer {
                    throw self.fail(role == "spectator"
                        ? "Watch codes cannot download games. Ask the host for a player code, or use Join Lobby with a matching local copy."
                        : "The host has downloads turned off. Ask them to enable Allow game downloads in Direct Connect hosting settings and reopen the lobby.")
                }
                let haveGame = try await self.matchLibraryGame(expectedSHA: sha, profile: profile,
                                                               allowTransfer: allowTransfer, downloadIfMissing: downloadIfMissing)
                if !haveGame {
                    let game = String((manifest["game"] as? String ?? "Network Game").prefix(200))
                    let consent = NSAlert()
                    consent.messageText = "Download \(game) from the host?"
                    consent.informativeText = "Only continue if you own the game and are authorized to receive it. The file is verified before import and existing games and saves are preserved."
                    consent.addButton(withTitle: "I Own the Game — Download")
                    consent.addButton(withTitle: "Cancel")
                    guard allowTransfer, consent.runModal() == .alertFirstButtonReturn else {
                        self.status.stringValue = "Download cancelled."
                        return
                    }
                    let download = DirectDownload(address: hostAddress, port: udpPort, code: secret, game: game, profile: profile)
                    try await self.receiveROM(expectedSHA: sha, source: .direct(download))
                }
                hostIdentity=compatibility
                self.defaults.set(hostAddress,forKey:self.prefix+"lastDirectAddress");self.defaults.set(String(udpPort),forKey:self.prefix+"lastDirectPort");self.defaults.set(self.standaloneDNS,forKey:self.prefix+"lastDirectDNS")
                let previous=self.defaults.stringArray(forKey:self.prefix+"recentDirectAddresses") ?? []
                self.defaults.set(Array(([hostAddress]+previous.filter{$0 != hostAddress}).prefix(8)),forKey:self.prefix+"recentDirectAddresses")
            }
            let identity=try await self.identity(expectedSHA:hostIdentity?["rom_sha256"] as? String)
            if let hostIdentity,!NSDictionary(dictionary:identity).isEqual(to:hostIdentity){throw self.fail("The matching game was found, but the host’s core or initial state differs. Use compatible builds.")}
            self.verifiedSHA=identity["rom_sha256"] as? String
            self.directPlayerStatus=""
            self.standaloneConfiguration=["player_name":try self.displayName(),"direct_local_address":self.standaloneLocalAddress,"direct_public_address":self.standalonePublicAddress ?? "Unavailable","standalone":true,"standalone_role":role,"direct_address":hostAddress,"direct_port":udpPort,"connection_key":secret,"compatibility":identity]
            if host && self.directSpectators {
                var watchCode: String
                repeat { watchCode = Self.newDirectCode().replacingOccurrences(of: "-", with: "") } while watchCode == secret
                self.standaloneConfiguration?["watch_code"] = watchCode
                self.standaloneConfiguration?["spectator_limit"] = self.directSpectatorLimit
            }
            self.room=["id":UUID().uuidString,"role":role,"title":self.selectedROM?.game?.displayName ?? "Standalone", "capacity":2,"occupancy":1,"state":"playing","compatibility":identity]
            self.activeEndpoint=URL(string:"http://127.0.0.1")!;self.memberToken="";self.renderRoom()
            DispatchQueue.main.async{[weak self] in self?.launchGame()}
        }
    }
    @objc private func copyWatchInvite() {
        guard let direct = standaloneConfiguration, let code = direct["watch_code"] as? String,
              room?["role"] as? String == "host" else { return }
        let invite = "\(standaloneAddressInfo.stringValue)\nUDP port: \(direct["direct_port"] ?? "")\nWatch code: \(Self.displayDirectCode(code))\nChoose Join Game → Direct Connect and enter the watch code."
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(invite, forType: .string)
        status.stringValue = "Watch details copied. Spectators need a matching local game."
    }
    @objc private func copyInvite() {
        if let direct=standaloneConfiguration {
            NSPasteboard.general.clearContents();NSPasteboard.general.setString("\(standaloneAddressInfo.stringValue)\nUDP port: \(direct["direct_port"] ?? "")\nGame code: \(Self.displayDirectCode(direct["connection_key"] as? String ?? ""))",forType:.string)
            status.stringValue="Connection details copied. Share privately.";return
        }
        guard room?["role"] as? String == "host", let code = room?["invite_code"] as? String else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Self.displayInvite(code), forType: .string)
        status.stringValue = "Invite copied. Share the room password separately."
    }
    private var retryWindowClose = false
    private var closeAfterTransfer: String?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === panel else { return true }
        guard sender.attachedSheet == nil, closeAfterTransfer == nil else { return false }
        // Creation and joining can finish after the user presses Command-W.
        // Recheck membership when the pending operation completes.
        if busy && transferProcess == nil {
            retryWindowClose = true
            return false
        }
        guard let id = room?["id"] as? String else { return !busy }
        let hosting = room?["role"] as? String == "host"
        let alert = NSAlert()
        alert.messageText = hosting ? "Close this lobby?" : "Leave this lobby?"
        var detail = hosting ? "Closing the lobby disconnects everyone." : "You’ll disconnect from this lobby."
        if transferProcess != nil { detail += " The current transfer will stop." }
        if gameConnected { detail += " The current network game will end." }
        alert.informativeText = detail
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let confirm = alert.addButton(withTitle: hosting ? "Close Lobby" : "Leave Lobby")
        confirm.hasDestructiveAction = true
        alert.beginSheetModal(for: sender) { [weak self] answer in
            guard let self, answer == .alertSecondButtonReturn, self.room?["id"] as? String == id else { return }
            if self.busy, let transfer = self.transferProcess {
                self.closeAfterTransfer = id
                if transfer.isRunning { self.cancelROMTransfer() }
            } else {
                self.disconnectLobby(closeWindow: true)
            }
        }
        return false
    }

    @objc private func leaveRoom() { disconnectLobby(closeWindow: false) }

    private func disconnectLobby(closeWindow: Bool) {
        guard !busy, let base = activeEndpoint, let id = room?["id"] as? String else { return }
        let token = memberToken
        let suffix = room?["role"] as? String == "host" ? "" : "/membership"
        perform {
            self.heartbeatTask?.cancel(); self.heartbeatTask = nil; self.stopRoomEvents()
            if let process = self.gameProcess {
                self.gameStopping = true; self.cancelProgress()
                self.gameMessage = "Leaving room and finishing the multiplayer save…"
                self.status.stringValue = self.gameMessage!
                process.terminate()
                // Keep the process identity until its handler has captured final
                // save errors. No new connection can start during this cleanup.
                while self.gameProcess === process {
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            }
            var confirmed = true
            var message = "Left the room."
            do { if self.standaloneConfiguration == nil {_ = try await self.api(base, "DELETE", "v1/rooms/\(id)\(suffix)", [:], token: token)} }
            catch {
                confirmed = false
                message = "Disconnected from this Mac. The lobby could not confirm removal; the room membership will expire automatically."
            }
            let finalError = self.lastGameError
            self.clearRoom()
            if let finalError { message += " Game reported: " + finalError }
            self.gameMessage = message; self.status.stringValue = message
            if closeWindow {
                if !confirmed || finalError != nil {
                    let warning = NSAlert()
                    warning.messageText = confirmed ? "Game ended with an error" : "Lobby disconnect unconfirmed"
                    warning.informativeText = message
                    warning.addButton(withTitle: "OK")
                    await warning.beginSheetModal(for: self.panel)
                }
                self.panel.close()
            }
        }
    }
    private func clearRoom() {
        cancelProgress()
        // If the lobby disappears, still wait for graceful helper termination
        // before enabling another connection. Its handler clears gameProcess.
        if let process = gameProcess { gameStopping = true; process.terminate() }
        heartbeatTask?.cancel(); heartbeatTask = nil; stopRoomEvents()
        liveRoute = "connecting"; liveRTT = -1
        guestLaunch = NXGuestLaunch()
        room = nil; memberToken = ""; activeEndpoint = nil; standaloneConfiguration=nil
        verifiedSHA = nil; romMatch.stringValue = ""
        directCode.stringValue = ""
        renderRoom(); refreshControls()
    }
    private func selectedSTUN() throws -> [String]? {
        switch stunProvider.indexOfSelectedItem {
        case 0: return ["stun.cloudflare.com:3478"]
        case 2: return nil
        default:
            let value = customSTUN.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard NXSTUNProbe.server(value) != nil else {
                throw NSError(domain: "NetworkCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enter a STUN hostname and port, such as stun.example.com:3478."])
            }
            return [value]
        }
    }

    @objc private func checkNetwork() {
        guard !networkCheckRunning else { return }
        do {
            let servers = try selectedSTUN(), base = try baseURL()
            networkCheckRunning = true
            networkResult.stringValue = "Checking lobby and UDP reachability…"
            Task { @MainActor in
                defer { networkCheckRunning = false }
                var results: [String] = []
                do {
                    _ = try await api(base, "GET", "/health")
                    results.append("Lobby: reachable.")
                } catch {
                    results.append("Lobby: unavailable. Check your Internet connection and lobby address.")
                }
                if let server = servers?.first {
                    let reachable = await NXSTUNProbe.check(server)
                    results.append(reachable ? "STUN: UDP reachable." : "STUN: no valid UDP response. Try another STUN server; check whether your VPN, router or network policy blocks outbound UDP.")
                } else {
                    results.append("STUN: lobby settings are supplied when connecting. Select Cloudflare or Custom to run a standalone UDP check.")
                }
                if gameConnected && liveRoute == "direct" {
                    results.append("Direct play: confirmed with the current player (\(liveRTT) ms round trip).")
                } else if gameConnected && liveRoute == "relay" {
                    results.append("Current game: relayed (\(liveRTT) ms round trip). Relay use alone does not prove direct play is impossible, especially in Relay only mode.")
                } else {
                    results.append("Direct play: not yet verified. Connect both players using Automatic; a STUN response alone cannot prove a direct path.")
                }
                results.append("If Automatic cannot connect directly: check both networks for double NAT, or ask your ISP about carrier-grade NAT and public IPv4/IPv6 access. Keep Automatic enabled to use the relay when needed. Keep your firewall enabled.")
                networkResult.stringValue = results.prefix(2).joined(separator: " ")
                let alert = NSAlert()
                alert.messageText = "Network Check"
                let details = NSTextField(wrappingLabelWithString: results.joined(separator: "\n\n"))
                details.font = .systemFont(ofSize: 13)
                details.preferredMaxLayoutWidth = 620
                details.frame = NSRect(x: 0, y: 0, width: 620, height: 270)
                alert.accessoryView = details
                alert.addButton(withTitle: "Done")
                _ = await alert.beginSheetModal(for: panel)
            }
        } catch { networkResult.stringValue = error.localizedDescription }
    }

    @objc private func saveDefaults() {
        do {
            _ = try selectedSTUN()
            let base = try baseURL()
            defaults.set(stunProvider.indexOfSelectedItem, forKey: prefix + "stunProvider")
            defaults.set(customSTUN.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: prefix + "customSTUN")
            defaults.set(base.absoluteString, forKey: prefix + "endpoint")
            defaults.set(route.indexOfSelectedItem, forKey: prefix + "route"); defaults.set(delay.indexOfSelectedItem + 1, forKey: prefix + "delay")
            defaults.set(publicRoom.state == .on, forKey: prefix + "public"); defaults.set(protectedRoom.state == .on, forKey: prefix + "passwordRequired")
            defaults.set(spectators.state == .on, forKey: prefix + "spectators"); defaults.set(spectatorLimit.indexOfSelectedItem + 1, forKey: prefix + "spectatorLimit")
            rebuildRelayPicker()
            status.stringValue = "Defaults saved. Passwords and room access tokens stay out of saved preferences."
        } catch { status.stringValue = error.localizedDescription }
    }
}

/// Browse systems, games and the current selection without launching or importing.
@MainActor
private final class NetworkPlayLibraryBrowser: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let roms: [OEDBRom]
    private var systems: [OEDBSystem] = []
    private var visible: [OEDBRom] = []
    private let rail = NSTableView()
    private let games = NSTableView()
    private let search = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private let artwork = NSImageView()
    private let gameTitle = NSTextField(wrappingLabelWithString: "")
    private let consoleName = NSTextField(labelWithString: "")
    private let history = NSTextField(labelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")

    private func makeDetailsColumn() -> NSView {
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artwork.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        gameTitle.font = .boldSystemFont(ofSize: 16)
        consoleName.textColor = NXDesign.accent
        consoleName.font = .systemFont(ofSize: 12, weight: .semibold)
        history.font = .systemFont(ofSize: 12)
        history.textColor = NXDesign.secondary
        summary.font = .systemFont(ofSize: 12)
        gameTitle.maximumNumberOfLines = 2
        summary.maximumNumberOfLines = 4
        let info = NSStackView(views: [artwork, gameTitle, consoleName, history, summary, NSView()])
        info.orientation = .vertical
        info.alignment = .leading
        info.spacing = 7
        info.distribution = .fill
        for item in info.arrangedSubviews {
            item.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            item.widthAnchor.constraint(equalTo: info.widthAnchor).isActive = true
            if let field = item as? NSTextField {
                field.preferredMaxLayoutWidth = 210
                field.lineBreakMode = .byTruncatingTail
                field.setContentHuggingPriority(.required, for: .vertical)
            }
        }
        let column = NXContentSurface(content: info, inset: 14)
        column.widthAnchor.constraint(equalToConstant: 238).isActive = true
        artwork.heightAnchor.constraint(equalTo: column.heightAnchor, multiplier: 0.43).isActive = true
        return column
    }

    private func updateDetails() {
        let rom = visible.indices.contains(games.selectedRow) ? visible[games.selectedRow] : nil
        choose.isEnabled = rom != nil
        let game = rom?.game
        let cover = game?.boxImage?.imageURL.flatMap { NSImage(contentsOf: $0) }
        artwork.image = cover ?? NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: "No artwork")
        artwork.imageScaling = cover == nil ? .scaleNone : .scaleProportionallyUpOrDown
        artwork.setAccessibilityLabel(cover == nil ? "No artwork" : "Cover for " + (game?.displayName ?? "game"))
        gameTitle.stringValue = game?.displayName ?? (visible.isEmpty ? "No games" : "Select a game")
        consoleName.stringValue = game?.system?.name ?? ""
        history.stringValue = game?.lastPlayed.map { "Last played " + DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .none) } ?? (game == nil ? "" : "Not played yet")
        let description = game?.gameDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        summary.stringValue = description.isEmpty ? (rom?.fileName ?? "") : description
        for field in [gameTitle, consoleName, history, summary] {
            field.toolTip = field.stringValue
            field.isHidden = field.stringValue.isEmpty
        }
    }

    private let choose = NXDesignButton(title: "Choose Game", target: nil, action: nil)
    private let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 560),
                                 styleMask: [.titled], backing: .buffered, defer: false)
    private var completion: ((OEDBRom?) -> Void)?
    private var initial: OEDBRom?
    init(roms: [OEDBRom], selected: OEDBRom?) {
        self.roms = roms; initial = selected
        super.init()
        systems = Array(Set(roms.compactMap { $0.game?.system })).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        sheet.title = "Choose from Your Library"; sheet.isReleasedWhenClosed = false
        search.placeholderString = "Search games in selected system"; search.delegate = self
        search.setAccessibilityLabel("Search library games")
        rail.setAccessibilityLabel("Library systems"); games.setAccessibilityLabel("Imported games")
        for table in [rail, games] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name")); column.title = ""
            table.addTableColumn(column); table.headerView = nil; table.rowHeight = 32
            table.delegate = self; table.dataSource = self; table.allowsMultipleSelection = false
            table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        }
        rail.style = .sourceList; games.style = .plain; games.usesAlternatingRowBackgroundColors = true
        games.target = self; games.doubleAction = #selector(confirm)
        func scroll(_ table: NSTableView) -> NSScrollView {
            let view = NSScrollView(); view.documentView = table; view.hasVerticalScroller = true
            view.autohidesScrollers = true; view.borderType = .bezelBorder; return view
        }
        let sidebar = scroll(rail), list = scroll(games)
        let details = makeDetailsColumn()
        let columns = NSStackView(views: [sidebar, list, details]); columns.orientation = .horizontal; columns.spacing = 12; columns.alignment = .top
        sidebar.widthAnchor.constraint(equalToConstant: 190).isActive = true
        sidebar.heightAnchor.constraint(equalTo: columns.heightAnchor).isActive = true
        list.heightAnchor.constraint(equalTo: columns.heightAnchor).isActive = true
        details.heightAnchor.constraint(equalTo: columns.heightAnchor).isActive = true
        list.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        columns.distribution = .fill
        let heading = NSTextField(labelWithString: "Your Library"); heading.font = .boldSystemFont(ofSize: 20)
        let note = NSTextField(wrappingLabelWithString: "Browse your imported games by system. Untested games are marked ! in Network Play. The exact file hash is checked before joining.")
        note.textColor = .secondaryLabelColor
        choose.target = self; choose.action = #selector(confirm); choose.bezelStyle = .rounded
        let cancel = NXDesignButton(title: "Cancel", target: self, action: #selector(cancelSelection)); cancel.bezelStyle = .rounded; cancel.keyEquivalent = "\u{1b}"
        let actions = NSStackView(views: [cancel, choose]); actions.orientation = .horizontal
        let stack = NSStackView(views: [heading, search, columns, count, note, actions])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = false
        sheet.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: sheet.contentView!.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: sheet.contentView!.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: sheet.contentView!.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: sheet.contentView!.bottomAnchor, constant: -20),
            search.widthAnchor.constraint(equalTo: stack.widthAnchor), columns.widthAnchor.constraint(equalTo: stack.widthAnchor),
            note.widthAnchor.constraint(equalTo: stack.widthAnchor), columns.heightAnchor.constraint(greaterThanOrEqualToConstant: 300)])
    }
    func present(on parent: NSWindow, completion: @escaping (OEDBRom?) -> Void) {
        self.completion = completion
        prepareBrowser()
        parent.beginSheet(sheet)
    }
    #if DEBUG
    func captureBrowser(in directory: URL) throws {
        prepareBrowser()
        try sheet.writeReviewImage("game-browser", in: directory)
        if visible.count > 1 {
            let other = games.selectedRow == 0 ? 1 : 0
            games.selectRowIndexes(IndexSet(integer: other), byExtendingSelection: false)
            guard gameTitle.stringValue == visible[other].game?.displayName, choose.isEnabled else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        search.stringValue = UUID().uuidString
        reloadGames()
        guard visible.isEmpty, !choose.isEnabled, consoleName.stringValue.isEmpty, summary.stringValue.isEmpty else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
    #endif
    private func prepareBrowser() {
        let systemIndex = initial.flatMap { rom in systems.firstIndex { $0 == rom.game?.system } }.map { $0 + 1 } ?? 0
        rail.selectRowIndexes(IndexSet(integer: systemIndex), byExtendingSelection: false)
        reloadGames()
        if let initial, let index = visible.firstIndex(of: initial) { games.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false); games.scrollRowToVisible(index) }
        choose.primary = true
        NXDesign.apply(to: sheet)
        updateDetails()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { tableView === rail ? systems.count + 1 : visible.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let value: String
        if tableView === rail { value = row == 0 ? "All Systems" : systems[row-1].name }
        else {
            let rom = visible[row]; let title = rom.game?.gameTitle ?? rom.game?.name ?? "Untitled game"
            let system = rail.selectedRow <= 0 ? "  ·  " + (rom.game?.system?.name ?? "Unknown system") : ""
            value = title + system + ((rom.game?.roms.count ?? 0) > 1 ? "  ·  " + (rom.fileName ?? "ROM") : "")
        }
        let cell = NSTableCellView()
        let field = NSTextField(labelWithString: value)
        field.lineBreakMode = .byTruncatingTail; field.toolTip = value
        field.maximumNumberOfLines = 1; field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field); cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if notification.object as? NSTableView === rail { reloadGames() }
        else { updateDetails() }
    }
    func controlTextDidChange(_ obj: Notification) { reloadGames() }
    private func reloadGames() {
        let selected = visible.indices.contains(games.selectedRow) ? visible[games.selectedRow] : nil
        let system = rail.selectedRow > 0 ? systems[rail.selectedRow-1] : nil
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        visible = roms.filter { rom in
            (system == nil || rom.game?.system == system) && (query.isEmpty || (rom.game?.gameTitle ?? rom.game?.name ?? "").localizedStandardContains(query))
        }.sorted { ($0.game?.gameTitle ?? $0.game?.name ?? "").localizedStandardCompare($1.game?.gameTitle ?? $1.game?.name ?? "") == .orderedAscending }
        games.reloadData(); games.deselectAll(nil)
        if let selected, let index = visible.firstIndex(of: selected) { games.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        updateDetails()
        count.stringValue = visible.isEmpty ? (roms.isEmpty ? "Your library is empty. Import games in OpenEmu first." : "No games match this search.") : "\(visible.count) imported game(s)"
    }
    @objc private func confirm() {
        guard visible.indices.contains(games.selectedRow) else { return }
        finish(visible[games.selectedRow])
    }
    @objc private func cancelSelection() { finish(nil) }
    private func finish(_ rom: OEDBRom?) {
        sheet.sheetParent?.endSheet(sheet); sheet.orderOut(nil)
        let callback = completion; completion = nil; callback?(rom)
    }
}

// MARK: - Bounded UDP STUN check (no room or gameplay mutations)
private final class NXSTUNProbe: @unchecked Sendable {
    // All mutable state is confined to this serial queue.
    private let queue = DispatchQueue(label: "net.openemu.nx.stun-check")
    private var finished = false
    private var connection: NWConnection?
    private var completion: ((Bool) -> Void)?
    private let transaction = (0..<12).map { _ in UInt8.random(in: 0...255) }

    static func server(_ value: String) -> (String, UInt16)? {
        guard value.range(of: "^[A-Za-z0-9.-]{1,253}:[0-9]{1,5}$", options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: ":")
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0 else { return nil }
        return (String(parts[0]), port)
    }

    static func validResponse(_ data: Data, transaction: [UInt8]) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 20, bytes.count <= 2048, transaction.count == 12,
              bytes[0] == 1, bytes[1] == 1,
              Array(bytes[4..<8]) == [0x21, 0x12, 0xa4, 0x42],
              Array(bytes[8..<20]) == transaction else { return false }
        let size = Int(bytes[2]) * 256 + Int(bytes[3])
        guard size % 4 == 0, size + 20 == bytes.count else { return false }
        var offset = 20, mapped = false
        while offset < bytes.count {
            guard offset + 4 <= bytes.count else { return false }
            let type = Int(bytes[offset]) * 256 + Int(bytes[offset+1])
            let length = Int(bytes[offset+2]) * 256 + Int(bytes[offset+3])
            offset += 4
            guard offset + length <= bytes.count else { return false }
            if type == 0x20 {
                guard length >= 4, bytes[offset] == 0 else { return false }
                let family = bytes[offset+1]
                guard (family == 1 && length == 8) || (family == 2 && length == 20) else { return false }
                mapped = true
            }
            offset += (length + 3) & ~3
        }
        return mapped && offset == bytes.count
    }

    static func check(_ address: String) async -> Bool {
        guard let (host, port) = server(address) else { return false }
        return await withCheckedContinuation { continuation in
            let probe = NXSTUNProbe()
            probe.queue.async {
                probe.completion = { continuation.resume(returning: $0) }
                let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .udp)
                probe.connection = connection
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        probe.receive()
                        probe.send()
                        for delay in [1.0, 2.5] {
                            probe.queue.asyncAfter(deadline: .now() + delay) { probe.send() }
                        }
                    case .failed: probe.finish(false)
                    default: break
                    }
                }
                probe.queue.asyncAfter(deadline: .now() + 5) { probe.finish(false) }
                connection.start(queue: probe.queue)
            }
        }
    }

    private func send() {
        guard !finished else { return }
        let request = Data([0, 1, 0, 0, 0x21, 0x12, 0xa4, 0x42] + transaction)
        connection?.send(content: request, completion: .contentProcessed { [self] error in
            if error != nil { finish(false) }
        })
    }
    private func receive() {
        connection?.receiveMessage { [self] data, _, _, error in
            guard !finished else { return }
            if let data, Self.validResponse(data, transaction: transaction) { finish(true) }
            else if error != nil { finish(false) }
            else { receive() }
        }
    }
    private func finish(_ result: Bool) {
        guard !finished else { return }
        finished = true
        connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil
        let callback = completion; completion = nil
        callback?(result)
    }
}

private final class NXNetworkDocumentView: NSView {
    override var isFlipped: Bool { true }
}
