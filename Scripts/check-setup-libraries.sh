#!/bin/bash
# Exercise the wizard and catalog decisions against the built Mac database model.
set -euo pipefail
cd "$(dirname "$0")/.."
model="${1:?Pass the built app path}/Contents/Resources/OEDatabase.momd"
test -d "$model"
scratch=$(mktemp -d "$PWD/build/setup-libraries.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
{
cat <<'SWIFT'
import CoreData
import Foundation

struct Item { let version = "2"; let isSupported = true }
struct Feed { let items = [Item()] }
struct SUStandardVersionComparator {
    static let `default` = Self()
    func compareVersion(_ a: String, toVersion b: String) -> ComparisonResult { a.compare(b) }
}
final class CoreDownload {
    let bundleIdentifier: String
    let systemIdentifiers: [String]
    let canBeInstalled: Bool
    var appcastItem: Item? = Item()
    var hasUpdate = false
    var started = false
    var isDownloading = false
    var version: String { canBeInstalled ? "" : "1" }
    func start() { started = true }
    init(_ id: String, _ systems: [String], installed: Bool = false) {
        bundleIdentifier = id
        systemIdentifiers = systems
        canBeInstalled = !installed
    }
}
final class CoreUpdater {
    static let shared = CoreUpdater()
    var coreList = [CoreDownload("Bundled", ["snes"], installed: true),
                    CoreDownload("Multi", ["gc", "wii"]), CoreDownload("Other", ["ds"]),
                    CoreDownload("Alternate", ["gc"])]
    let autoInstall = true
    func refresh(_ existing: CoreDownload) {
        let appcast = Feed()
SWIFT
sed -n '/if existing.canBeInstalled {/,/self.updateCoreList()/ { /self.updateCoreList()/!p; }' OpenEmu/CoreUpdater.swift
cat <<'SWIFT'
    }
}
SWIFT
sed -n '/^enum NetworkPlayCore {/,/^}/p' OpenEmu/NetworkPlayController.swift
cat <<'SWIFT'
struct Wizard {
    var choices: [String: Set<String>]
    var confirmedCores = [String: [CoreDownload]]()
SWIFT
sed -n '/    private static func isPreferred(_ core:/,/    private func advance()/ { /    private func advance()/!p; }' OpenEmu/SetupAssistant.swift
cat <<'SWIFT'
    var identifiers: Set<String> { Set(selectedCores.keys) }
    mutating func confirm() -> Int {
        confirmedCores = selectedCores
        return downloads.count
    }
    func firstCore(_ system: String) -> String? { consoleGroups[system]?.first?.bundleIdentifier }
    func save(to prefs: UserDefaults) { Self.saveCorePreferences(selectedCores, defaults: prefs) }
}
extension Notification.Name {
    static let OEDBSystemAvailabilityDidChange = Notification.Name("availability")
}
@objc(SetupTestSystem) final class System: NSManagedObject {
    @NSManaged var enabled: NSNumber?
    @NSManaged var systemIdentifier: String
    var isEnabled: Bool { enabled?.boolValue == true }
    class func allSystems(in context: NSManagedObjectContext) -> [System] {
        try! context.fetch(NSFetchRequest<System>(entityName: "System"))
    }
SWIFT
sed -n '/    class func applySetupSelection(/,/^    }/p' OpenEmu/OEDBSystem.swift
cat <<'SWIFT'
}
let updater = CoreUpdater.shared
updater.coreList.forEach(updater.refresh)
precondition(updater.coreList.map(\.started) == [true, false, false, false])
precondition(updater.coreList.map(\.hasUpdate) == [true, false, false, false])
var wizard = Wizard(choices: [:])
precondition(wizard.identifiers.isEmpty)
wizard.choices["gc"] = ["multi"]
precondition(wizard.identifiers == ["gc"])
wizard.choices["wii"] = ["multi"]
precondition(wizard.identifiers == ["gc", "wii"] && wizard.confirm() == 1)
wizard.choices["gc"] = ["alternate"]
precondition(wizard.confirm() == 2)
wizard.choices["gc"] = ["multi"]
let model = NSManagedObjectModel(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))!.copy() as! NSManagedObjectModel
model.entitiesByName["System"]!.managedObjectClassName = NSStringFromClass(System.self)
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
try coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = coordinator
for id in ["snes", "gc", "wii", "ds"] {
    let system = NSEntityDescription.insertNewObject(forEntityName: "System", into: context) as! System
    system.systemIdentifier = id
    precondition(system.isEnabled)
}
try System.applySetupSelection(wizard.identifiers, in: context)
context.reset()
let enabled = System.allSystems(in: context).filter(\.isEnabled).map(\.systemIdentifier)
precondition(Set(enabled) == ["gc", "wii"])
// Verify one real multi-system entry against the complete local catalog.
let feed = try XMLDocument(contentsOf: URL(fileURLWithPath: "oecores.xml"))
let catalog = try feed.nodes(forXPath: "/cores/core/systems/system/@id").compactMap { $0.stringValue }
let dolphin = try feed.nodes(forXPath: "/cores/core[@name='Dolphin']/systems/system/@id").compactMap { $0.stringValue }
for id in Set(catalog) {
    let system = NSEntityDescription.insertNewObject(forEntityName: "System", into: context) as! System
    system.systemIdentifier = id
}
try System.applySetupSelection(Set(dolphin), in: context)
context.reset()
let actual = System.allSystems(in: context).filter(\.isEnabled).map(\.systemIdentifier)
precondition(Set(actual) == ["openemu.system.gc", "openemu.system.wii"])
print("PASS: only GameCube and Wii enabled across \(Set(catalog).count) catalog systems for Dolphin")
print("PASS: catalog refresh, shared systems, selection changes, saved library flags")

// Read the actual staged plugins, including the IDs used to exclude upstream updates.
enum Bundled {
SWIFT
sed -n '/    static let appCoreURLs:/,/    override public class var pluginExtension:/ { /    override public class var pluginExtension:/!p; }' OpenEmuKit/Source/OECorePlugin.swift | sed 's/Bundle.main.builtInPlugInsURL/Bundle(path: CommandLine.arguments[2])!.builtInPlugInsURL/'
cat <<'SWIFT'
}
precondition(Bundled.updatesWithApp("org.openemu.Flycast"))
precondition(Bundled.updatesWithApp("org.openemu.snes9x"))
precondition(!Bundled.updatesWithApp("org.openemu.BSNES"))
updater.coreList = Bundled.appCoreURLs.map { id, url in
    let systems = Bundle(url: url)!.object(forInfoDictionaryKey: "OESystemIdentifiers") as! [String]
    return CoreDownload(id, systems, installed: true)
}
let bsnes = try feed.nodes(forXPath: "/cores/core[@name='BSNES']/systems/system/@id").compactMap { $0.stringValue }
updater.coreList.append(CoreDownload("org.openemu.BSNES", bsnes))
wizard = Wizard(choices: [:])
precondition(wizard.identifiers.isEmpty)
wizard.choices["openemu.system.dc"] = ["org.openemu.flycast"]
precondition(wizard.identifiers == ["openemu.system.dc"])
wizard.choices.removeAll()
updater.coreList.reverse()
precondition(wizard.firstCore("openemu.system.snes")?.lowercased() == "org.openemu.snes9x")
wizard.choices["openemu.system.snes"] = ["org.openemu.bsnes"]
try System.applySetupSelection(wizard.identifiers, in: context)
context.reset()
precondition(System.allSystems(in: context).filter(\.isEnabled).map(\.systemIdentifier) == ["openemu.system.snes"])
let suite = "test.NX.setup." + UUID().uuidString
let prefs = UserDefaults(suiteName: suite)!
defer { prefs.removePersistentDomain(forName: suite) }
let key = "defaultCore.openemu.system.snes"
prefs.register(defaults: [key: "org.openemu.SNES9x"])
wizard.save(to: prefs)
precondition(prefs.string(forKey: key) == "org.openemu.BSNES")
let catalogCores = try feed.nodes(forXPath: "/cores/core") as! [XMLElement]
updater.coreList = try catalogCores.reversed().map { node in
    CoreDownload(node.attribute(forName: "id")!.stringValue!,
                 try node.nodes(forXPath: "systems/system/@id").compactMap { $0.stringValue })
}
wizard.choices.removeAll()
for id in Set(catalog) { precondition(wizard.firstCore(id) != nil) }
for id in NetworkPlayCore.consoles {
    let expected = "org.openemu." + NetworkPlayCore.name(for: id)!.lowercased()
    precondition(wizard.firstCore(id)?.lowercased() == expected)
    wizard.choices[id] = [expected]
}
precondition(wizard.identifiers == Set(NetworkPlayCore.consoles))
precondition(wizard.confirm() == 4)
print("PASS: all console groups, preferred cores first, no extra consoles from shared cores")
print("PASS: bundled Flycast and SNES9x start unchecked, BSNES alone enables SNES and becomes its default")
SWIFT
} > "$scratch/check.swift"
swift "$scratch/check.swift" "$model" "$(cd "$1" && pwd)"
