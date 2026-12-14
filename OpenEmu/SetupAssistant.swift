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

final class SetupAssistant: NSViewController {
    static let hasFinishedKey = "setupAssistantFinished"
    static let highlights = [
        ("rectangle.grid.2x2", "A new library experience", "Browse cover art and game details, search by console, or switch to list view."),
        ("clock.arrow.circlepath", "Multiplayer saves", "Resume a session or find it in Finder. Autosave names include the game, date, time and player count."),
        ("gamecontroller", "More ways to play together", "Try GBA link play and SNES multitap. Network Play tries a direct connection first and falls back to a relay. Compatibility varies by game and core.")
    ]
    static var releaseNotes: String {
        highlights.map { "\($0.1)\n\($0.2)" }.joined(separator: "\n\n") +
        "\n\nNetwork Play is experimental. ROMs and BIOS files are not included."
    }

    var completionBlock: (() -> Void)?
    private enum Step: Int { case welcome, cores, highlights }
    private var step = Step.welcome
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    private let sidebar = NXDesignBackground(color: NXDesign.sidebar)
    private let heading = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(wrappingLabelWithString: "")
    private let next = NXDesignButton(frame: .zero)
    private let back = NXDesignButton(frame: .zero)
    private let retry = NXDesignButton(frame: .zero)
    private var steps = [NSTextField]()
    private var observation: NSKeyValueObservation?
    private var choices = [String: Set<String>]()
    private var confirmedCores = [String: [CoreDownload]]()
    private final class CoreCheck: NSButton {
        var systemID = ""
    }
    private var loading = false
    private var unavailable = false
    private let scroll = NSScrollView()
    private final class Rows: NSView { override var isFlipped: Bool { true } }
    private let rows = Rows()

    private func label(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular,
                       color: NSColor = NXDesign.foreground) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        return field
    }

    override func loadView() {
        view = NXDesignBackground(color: NXDesign.background)
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        view.appearance = NSAppearance(named: .darkAqua)
        for item in [sidebar, heading, subtitle, scroll, back, retry, next] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 84).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 84).isActive = true
        let brand = label("OpenEmu-NX", size: 22, weight: .bold)
        let stack = NSStackView(views: [icon, brand, label("Version " + version, size: 14, color: NXDesign.secondary)])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(stack)
        stack.setCustomSpacing(42, after: stack.arrangedSubviews.last!)
        for name in ["Welcome", "Emulator cores", "What’s new"] {
            let field = label(name, size: 16, weight: .semibold)
            steps.append(field)
            stack.addArrangedSubview(field)
            stack.setCustomSpacing(22, after: field)
        }
        heading.font = .systemFont(ofSize: 30, weight: .bold)
        heading.textColor = NXDesign.foreground
        subtitle.font = .systemFont(ofSize: 15)
        subtitle.textColor = NXDesign.secondary
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = rows
        for button in [back, next, retry] {
            button.target = button
            button.action = #selector(NXDesignButton.invoke)
        }
        back.title = "Back"
        back.handler = { [weak self] in self?.show(self?.step == .cores ? .welcome : .cores) }
        retry.title = "Retry"
        retry.handler = { [weak self] in self?.fetch() }
        next.primary = true
        next.keyEquivalent = "\r"
        next.handler = { [weak self] in self?.advance() }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: view.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 244),
            stack.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 32),
            stack.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 56),
            heading.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 44),
            heading.topAnchor.constraint(equalTo: view.topAnchor, constant: 60),
            subtitle.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            subtitle.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -44),
            subtitle.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: subtitle.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: subtitle.bottomAnchor, constant: 22),
            scroll.bottomAnchor.constraint(equalTo: next.topAnchor, constant: -18),
            next.trailingAnchor.constraint(equalTo: subtitle.trailingAnchor),
            next.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -30),
            back.leadingAnchor.constraint(equalTo: heading.leadingAnchor),
            back.centerYAnchor.constraint(equalTo: next.centerYAnchor),
            retry.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: 12),
            retry.centerYAnchor.constraint(equalTo: next.centerYAnchor)
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        show(.welcome)
        observation = CoreUpdater.shared.observe(\.coreList, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        fetch()
    }

    private func fetch() {
        loading = true
        unavailable = false
        refresh()
        CoreUpdater.shared.checkForNewCores { [weak self] error in
            self?.loading = false
            self?.unavailable = error != nil
            self?.refresh()
        }
    }

    private func refresh() {
        if step == .cores { show(.cores) }
    }

    // One plugin may support several consoles. Each console gets its own checkbox.
    private static func isPreferred(_ core: CoreDownload, for system: String) -> Bool {
        guard let name = NetworkPlayCore.name(for: system) else { return false }
        return core.bundleIdentifier.caseInsensitiveCompare("org.openemu." + name) == .orderedSame
    }

    private var consoleGroups: [String: [CoreDownload]] {
        var groups = [String: [CoreDownload]]()
        for core in CoreUpdater.shared.coreList {
            for system in Set(core.systemIdentifiers) {
                if Self.isPreferred(core, for: system) {
                    groups[system, default: []].insert(core, at: 0)
                } else {
                    groups[system, default: []].append(core)
                }
            }
        }
        return groups
    }

    private var selectedCores: [String: [CoreDownload]] {
        var selected = [String: [CoreDownload]]()
        for (system, cores) in consoleGroups {
            for core in cores where choices[system]?.contains(core.bundleIdentifier.lowercased()) == true {
                if !core.canBeInstalled || core.appcastItem != nil {
                    selected[system, default: []].append(core)
                }
            }
        }
        return selected
    }

    private var downloads: [CoreDownload] {
        var seen = Set<String>()
        return confirmedCores.values.flatMap { $0 }.filter {
            $0.canBeInstalled && !$0.isDownloading && seen.insert($0.bundleIdentifier.lowercased()).inserted
        }
    }

    static func saveCorePreferences(_ selected: [String: [CoreDownload]], defaults: UserDefaults) {
        for (system, candidates) in selected {
            let key = "defaultCore." + system
            if let preferred = defaults.string(forKey: key),
               candidates.contains(where: { $0.bundleIdentifier.caseInsensitiveCompare(preferred) == .orderedSame }) {
                continue
            }
            defaults.set(candidates.first?.bundleIdentifier, forKey: key)
        }
    }

    private func advance() {
        switch step {
        case .welcome: show(.cores)
        case .cores:
            confirmedCores = selectedCores
            guard !confirmedCores.isEmpty else { return }
            show(.highlights)
        case .highlights:
            guard let context = OELibraryDatabase.default?.mainThreadContext else { return }
            let selected = confirmedCores
            let identifiers = Set(selected.keys)
            do {
                try OEDBSystem.applySetupSelection(identifiers, in: context)
            } catch {
                NSApp.presentError(error)
                return
            }
            Self.saveCorePreferences(selected, defaults: .standard)
            for core in downloads {
                CoreUpdater.shared.installCoreInBackgroundUserInitiated(core)
            }
            UserDefaults.standard.set(true, forKey: Self.hasFinishedKey)
            completionBlock?()
        }
    }

    private func show(_ newStep: Step) {
        let changed = step != newStep
        step = newStep
        for (index, field) in steps.enumerated() {
            let name = ["Welcome", "Emulator cores", "What’s new"][index]
            field.stringValue = (index < step.rawValue ? "✓" : "0\(index + 1)") + "    " + name
            field.textColor = index == step.rawValue ? NXDesign.accent : NXDesign.secondary
        }
        back.isHidden = step == .welcome
        retry.isHidden = step != .cores || loading
        switch step {
        case .welcome:
            heading.stringValue = "Welcome to OpenEmu-NX"
            subtitle.stringValue = "Set up your library and choose the systems you want to play."
            next.title = "Choose Cores"
        case .cores:
            heading.stringValue = "Choose cores by console"
            subtitle.stringValue = unavailable ? "The catalog is offline. Retry or continue with installed cores." :
                loading ? "Checking for cores… You can also add them later in Settings → Cores." :
                "Choose at least one core. Only checked consoles appear in your library. Network Play includes its own copy of each required core."
            next.title = "Continue"
        case .highlights:
            heading.stringValue = "What’s new in " + version
            subtitle.stringValue = "Network Play is experimental. ROMs and BIOS files are not included."
            next.title = !downloads.isEmpty ? "Install & Open Library" : "Open Library"
        }
        next.isEnabled = step != .cores || !selectedCores.isEmpty
        next.invalidateIntrinsicContentSize()
        rows.subviews.forEach { $0.removeFromSuperview() }
        if step == .cores {
            addConsoleRows()
        } else {
            let features = step == .highlights ? Self.highlights : [
                ("cpu", "Choose your systems", "A core runs games for a particular console. Install only the ones you need, or add them later in Settings → Cores."),
                ("square.and.arrow.down", "Add your games", "Drag your game files into the library. Some systems also need a BIOS file. Games and BIOS files are not included."),
                ("gamecontroller", "Connect a controller", "Use your keyboard or connect a controller. Customize the buttons in Settings → Controls.")
            ]
            for (symbol, title, detail) in features {
                let image = NSImageView()
                image.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                image.symbolConfiguration = .init(pointSize: 24, weight: .medium)
                image.contentTintColor = NXDesign.accent
                addRow(image, label(title, size: 17, weight: .semibold), detail)
            }
        }
        layoutRows()
        if changed { rows.scroll(.zero) }
    }

    private func addConsoleRows() {
        let groups = consoleGroups
        let systems = groups.keys.compactMap { OESystemPlugin.systemPlugin(forIdentifier: $0) }.filter { $0.controller != nil }.sorted {
            let order = NetworkPlayCore.consoles
            let lhs = order.firstIndex(of: $0.systemIdentifier) ?? order.count
            let rhs = order.firstIndex(of: $1.systemIdentifier) ?? order.count
            return lhs == rhs ? $0.systemName.localizedStandardCompare($1.systemName) == .orderedAscending : lhs < rhs
        }
        for system in systems {
            let id = system.systemIdentifier
            let row = Rows()
            let icon = NSImageView(image: system.systemIcon)
            icon.imageScaling = .scaleProportionallyUpOrDown
            row.addSubview(icon)
            row.addSubview(label(system.systemName, size: 15, weight: .semibold))
            let options = NSStackView()
            options.orientation = .vertical
            options.alignment = .leading
            options.spacing = 8
            for core in groups[id] ?? [] {
                let preferred = Self.isPreferred(core, for: id)
                let available = core.canBeInstalled && core.appcastItem != nil && !core.isDownloading
                let check = CoreCheck(frame: .zero)
                check.setButtonType(.switch)
                check.title = core.name
                check.target = self
                check.action = #selector(toggle(_:))
                check.systemID = id
                check.identifier = NSUserInterfaceItemIdentifier(core.bundleIdentifier)
                check.isEnabled = !core.canBeInstalled || available
                check.state = choices[id]?.contains(core.bundleIdentifier.lowercased()) == true ? .on : .off
                check.font = .systemFont(ofSize: 14, weight: preferred ? .semibold : .regular)
                let status = OECorePlugin.updatesWithApp(core.bundleIdentifier) ? "Included" :
                    core.isDownloading ? "Downloading" : !core.canBeInstalled ? "Installed" : available ? "" : "Unavailable"
                let line = NSStackView(views: [check])
                if !status.isEmpty {
                    line.addArrangedSubview(label(status, size: 12, color: NXDesign.secondary))
                }
                options.addArrangedSubview(line)
                let note = preferred ? "Preferred · Required for multiplayer" : ""
                if preferred {
                    options.setCustomSpacing(3, after: line)
                    let hint = label(note, size: 13, weight: .medium, color: NXDesign.accent)
                    hint.setAccessibilityElement(false)
                    options.addArrangedSubview(hint)
                }
                check.setAccessibilityLabel([system.systemName, core.name, status, note].filter { !$0.isEmpty }.joined(separator: ", "))
            }
            row.addSubview(options)
            row.addSubview(NXDesignBackground(color: NXDesign.border))
            rows.addSubview(row)
        }
    }

    @objc private func toggle(_ check: CoreCheck) {
        guard let key = check.identifier?.rawValue.lowercased() else { return }
        if check.state == .on {
            choices[check.systemID, default: []].insert(key)
        } else {
            choices[check.systemID]?.remove(key)
        }
        next.isEnabled = !selectedCores.isEmpty
    }

    private func addRow(_ icon: NSImageView?, _ title: NSView, _ text: String) {
        let row = Rows()
        row.addSubview(title)
        row.addSubview(label(text, size: 14, color: NXDesign.secondary))
        if let icon { row.addSubview(icon) }
        rows.addSubview(row)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        layoutRows()
    }

    private func layoutRows() {
        let width = max(200, scroll.contentSize.width)
        var y: CGFloat = 0
        for row in rows.subviews {
            if step == .cores {
                let column = floor(width * 0.43)
                let title = row.subviews[1] as! NSTextField
                let titleWidth = column - 54
                let titleHeight = ceil(title.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: titleWidth, height: 1000)).height)
                let options = row.subviews[2]
                let height = max(26, titleHeight, ceil(options.fittingSize.height))
                row.frame = NSRect(x: 0, y: y, width: width, height: height + 26)
                row.subviews[0].frame = NSRect(x: 0, y: 10, width: 26, height: 26)
                title.frame = NSRect(x: 36, y: 14, width: titleWidth, height: titleHeight)
                options.frame = NSRect(x: column, y: 14, width: width - column - 18, height: options.fittingSize.height)
                row.subviews[3].frame = NSRect(x: 0, y: height + 25, width: width - 18, height: 1)
                y += row.frame.height
                continue
            }
            let x: CGFloat = 50
            let detail = row.subviews[1] as! NSTextField
            let height = ceil(detail.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: width - x - 18, height: 1000)).height)
            row.frame = NSRect(x: 0, y: y, width: width, height: height + 58)
            row.subviews[0].frame = NSRect(x: x, y: 4, width: width - x, height: 23)
            detail.frame = NSRect(x: x, y: 31, width: width - x - 18, height: height)
            if row.subviews.count == 3 { row.subviews[2].frame = NSRect(x: 0, y: 4, width: 34, height: 32) }
            y += row.frame.height
        }
        rows.frame.size = NSSize(width: width, height: y)
    }
}
