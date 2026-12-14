#!/bin/bash
# Run the import gate on a serial worker with deterministic dialog and installer responses.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "$PWD/build/import-cores.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
{
cat <<'SWIFT'
import Foundation
import CoreFoundation

final class Context { func save() throws {} }
struct Database { let mainThreadContext = Context() }
struct ImportOperation {
    let sourceURL = URL(fileURLWithPath: "/test.zip")
    let isCancelled = false
}
final class OEDBSystem {
    let name: String
    var isEnabled = false
    init(_ name: String) { self.name = name }
    static let systems = ["nes": OEDBSystem("NES"), "snes": OEDBSystem("SNES"), "other": OEDBSystem("Other")]
    static func system(for id: String, in context: Context) -> OEDBSystem? { systems[id] }
}
struct OECorePlugin {
    static var installed: Set<String> = ["snes"]
    static func corePlugins(forSystemIdentifier id: String) -> [Self] { installed.contains(id) ? [Self()] : [] }
}
struct NSApp { static func presentError(_ error: Error) { fatalError() } }
final class NSAlert {
    static var prompts = 0
    static var accept = false
    var messageText = "", informativeText = "", keyEquivalent = ""
    @discardableResult func addButton(withTitle title: String) -> NSAlert { self }
    enum Result { case alertFirstButtonReturn, skip }
    @discardableResult func runModal() -> Result {
        precondition(Thread.isMainThread)
        Self.prompts += 1
        return Self.accept ? .alertFirstButtonReturn : .skip
    }
}
struct CoreDownload {
    let bundleIdentifier: String
    var name: String { bundleIdentifier }
    let systemIdentifiers = ["nes", "other"]
    let canBeInstalled = true
    var appcastItem: Int? = 1
}
final class CoreUpdater {
    static let shared = CoreUpdater()
    let coreList = [CoreDownload(bundleIdentifier: "Alternate"), CoreDownload(bundleIdentifier: "Nestopia")]
    var installs = 0
    func checkForNewCores() { fatalError() }
    func isLoadingDownloads(for id: String) -> Bool { false }
    func installCore(choosingFrom choices: [CoreDownload], message: String, completionHandler: (OECorePlugin?, Error?) -> Void) {
        precondition(Thread.isMainThread && choices.map { $0.name } == ["Nestopia", "Alternate"])
        let core = choices[1]
        installs += 1
        OECorePlugin.installed.formUnion(core.systemIdentifiers)
        completionHandler(OECorePlugin(), nil)
    }
SWIFT
sed -n '/^    func downloads(/,/^    }$/p' OpenEmu/CoreUpdater.swift
cat <<'SWIFT'
}
final class Importer {
    let database = Database()
    private var skippedSystems = Set<String>()
SWIFT
sed -n '/^    func prepareSystem(/,/^    private func completionHandler(/ { /private func completionHandler(/!p; }' OpenEmu/ROMImporter.swift
cat <<'SWIFT'
}
UserDefaults.standard.register(defaults: ["defaultCore.nes": "NESTOPIA"])
let importer = Importer()
let operation = ImportOperation()
DispatchQueue.global().async {
    for _ in 0..<3 { precondition(!importer.prepareSystem("snes", for: operation)) }
    precondition(NSAlert.prompts == 1 && !OEDBSystem.systems["snes"]!.isEnabled)
    for _ in 0..<30 { precondition(importer.prepareSystem("nes", for: operation)) }
    precondition(CoreUpdater.shared.installs == 1 && OEDBSystem.systems["nes"]!.isEnabled)
    precondition(!OEDBSystem.systems["other"]!.isEnabled && NSAlert.prompts == 1)
    NSAlert.accept = true
    precondition(Importer().prepareSystem("snes", for: operation))
    precondition(NSAlert.prompts == 2 && OEDBSystem.systems["snes"]!.isEnabled)
    print("Passed — skip once, mixed batch, preferred first, alternate install once, sibling stays disabled, enable installed core")
    exit(0)
}
RunLoop.main.run(until: Date().addingTimeInterval(15))
fatalError("Import worker stalled")
SWIFT
} > "$scratch/check.swift"
swift -module-cache-path "$scratch/cache" "$scratch/check.swift"
