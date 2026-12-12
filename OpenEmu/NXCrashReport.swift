// SPDX-License-Identifier: BSD-3-Clause
import AppKit

/// Extract a small diagnostic summary. Never serialize the original report, paths,
/// registers, exception messages, incident IDs, or arbitrary dispatch queue labels.
struct NXCrashReport {
    let summary: String
    static let product = "net.azimuthsystems.OpenEmuNX"
    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)

    static func read(_ url: URL, bundle: String? = nil) -> NXCrashReport? {
        guard url.pathExtension.lowercased() == "ips",
              let attr = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attr.isRegularFile == true, attr.isSymbolicLink != true,
              let size = attr.fileSize, size <= 32 * 1024 * 1024,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return parse(data, bundle: bundle)
    }

    static func parse(_ data: Data, bundle: String? = nil) -> NXCrashReport? {
        typealias Object = [String: Any]
        guard let split = data.firstIndex(of: 10),
              let header = try? JSONSerialization.jsonObject(with: data[..<split]) as? Object,
              header["bug_type"] as? String == "309",
              let body = try? JSONSerialization.jsonObject(with: data[(split + 1)...]) as? Object,
              let info = body["bundleInfo"] as? Object,
              let id = info["CFBundleIdentifier"] as? String,
              [product, product + ".debug"].contains(id), bundle == nil || id == bundle,
              (header["bundleID"] as? String ?? id) == id,
              body["procName"] as? String == "OpenEmu",
              let threads = body["threads"] as? [Object],
              let index = body["faultingThread"] as? Int ?? threads.firstIndex(where: { $0["triggered"] as? Bool == true }),
              threads.indices.contains(index),
              let frames = threads[index]["frames"] as? [Object], !frames.isEmpty,
              let images = body["usedImages"] as? [Object] else { return nil }
        func token(_ raw: Any?) -> String {
            guard let s = raw as? String, s.count <= 96,
                  s.range(of: #"^[A-Za-z0-9_.+(), -]+$"#, options: .regularExpression) != nil else { return "unknown" }
            return s
        }
        let exception = body["exception"] as? Object
        let system = body["osVersion"] as? Object
        let importer = (threads[index]["queue"] as? String)?.hasSuffix("OEROMImporter") == true
        var lines = [
            id == product ? "OpenEmu-NX for Mac" : "OpenEmu-NX for Mac (development)",
            "Version \(token(info["CFBundleShortVersionString"])) (\(token(info["CFBundleVersion"])))",
            "\(token(system?["train"])) (\(token(system?["build"]))) · \(token(body["cpuType"])) · \(token(body["modelCode"]))",
            "\(token(exception?["type"])) (\(token(exception?["signal"])))",
            "Thread \(index) crashed" + (importer ? " · OEROMImporter" : "")
        ]
        for (number, frame) in frames.prefix(64).enumerated() {
            guard let image = frame["imageIndex"] as? Int, images.indices.contains(image),
                  let offset = frame["imageOffset"] as? UInt64 else { continue }
            let binary = images[image]
            let uuid = UUID(uuidString: binary["uuid"] as? String ?? "")?.uuidString ?? "unknown"
            lines.append("\(number)  \(token(binary["name"])) + 0x\(String(offset, radix: 16))  [\(uuid)]")
        }
        guard lines.count > 5 else { return nil }
        return NXCrashReport(summary: lines.joined(separator: "\n"))
    }

    static func latest(in folder: URL, bundle: String, since: Date) -> (Date, NXCrashReport)? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []
        let recent = files.compactMap { url -> (Date, URL)? in
            guard url.lastPathComponent.hasPrefix("OpenEmu-"), url.pathExtension == "ips",
                  let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  date > since else { return nil }
            return (date, url)
        }.sorted { $0.0 > $1.0 }
        for (date, file) in recent {
            if let report = read(file, bundle: bundle) { return (date, report) }
        }
        return nil
    }
}

@MainActor
enum NXCrashReporter {
    private static let seen = "NXLastReviewedCrashDate"
    private static var reviewing = false
    private static var endpoint: URL? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["NX_LOCAL_CRASH_REVIEW"] == "1" {
            return URL(string: "http://127.0.0.1:9843/v1/reports")
        }
        #endif
        guard let value = Bundle.main.object(forInfoDictionaryKey: "NXCrashReportURL") as? String,
              let url = URL(string: value), url.scheme == "https", url.host != nil else { return nil }
        return url
    }

    static func checkOnLaunch() {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let since = max(UserDefaults.standard.object(forKey: seen) as? Date ?? .distantPast,
                        Date().addingTimeInterval(-7 * 86400))
        Task {
            for delay in [2, 15] {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                let match = await Task.detached(priority: .utility) {
                    NXCrashReport.latest(in: NXCrashReport.directory, bundle: id, since: since)
                }.value
                guard let (date, report) = match, !reviewing, NSApp.modalWindow == nil else { continue }
                UserDefaults.standard.set(date, forKey: seen)
                review(report)
                return
            }
        }
    }

    static func chooseFile() {
        let panel = NSOpenPanel()
        panel.directoryURL = NXCrashReport.directory
        panel.message = "Choose an OpenEmu-NX .ips crash report."
        guard panel.runModal() == .OK, let file = panel.url else { return }
        guard let report = NXCrashReport.read(file) else {
            notify("Can’t read this report", "Choose an OpenEmu-NX Mac crash report (.ips) up to 32 MB with a crashed thread.")
            return
        }
        review(report)
    }

    private static func notify(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    private static func review(_ report: NXCrashReport, notes: String = "") {
        guard !reviewing else { return }
        reviewing = true
        defer { reviewing = false }
        let url = endpoint
        let alert = NSAlert()
        alert.messageText = "OpenEmu-NX crashed. Share a report?"
        alert.informativeText = url == nil
            ? "Sending is unavailable in this build. You can save this summary to share privately. Nothing is sent."
            : (url?.host == "127.0.0.1"
               ? "Local review only. Send this summary and your note to the test receiver on this Mac."
               : "Send only this summary and your note to the OpenEmu-NX team’s private Linear workspace.")
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 295))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 85, width: 500, height: 210))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        text.isEditable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.string = report.summary
        scroll.documentView = text
        view.addSubview(scroll)
        let note = NSTextField(frame: NSRect(x: 0, y: 42, width: 500, height: 26))
        note.placeholderString = "What were you doing? (optional)"
        note.stringValue = notes
        view.addSubview(note)
        let hint = NSTextField(labelWithString: "Leave out personal details, passwords and file paths.")
        hint.frame = NSRect(x: 0, y: 10, width: 500, height: 22)
        view.addSubview(hint)
        alert.accessoryView = view
        let send = alert.addButton(withTitle: "Send Report")
        send.isEnabled = url != nil
        send.keyEquivalent = ""
        alert.addButton(withTitle: "Save Report…")
        let cancel = alert.addButton(withTitle: "Don’t Send")
        cancel.keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = note
        let choice = alert.runModal()
        let comment = note.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if choice == .alertThirdButtonReturn { return }
        if comment.utf8.count > 2000 {
            notify("Please shorten the note", "The note can contain up to 2,000 bytes.")
            DispatchQueue.main.async { review(report, notes: comment) }
            return
        }
        let body = report.summary + (comment.isEmpty ? "" : "\n\nUser note\n" + comment)
        if choice == .alertSecondButtonReturn {
            let save = NSSavePanel()
            save.nameFieldStringValue = "OpenEmu-NX-report.txt"
            guard save.runModal() == .OK, let file = save.url else { return }
            do { try body.write(to: file, atomically: true, encoding: .utf8) }
            catch { notify("Couldn’t save report", error.localizedDescription) }
        } else if choice == .alertFirstButtonReturn, let url {
            Task {
                do {
                    let result = try await NXCrashDelivery.send(body, to: url)
                    notify(result == "preview" ? "Local review complete" : "Report sent",
                           result == "preview" ? "No Linear issue was created." : "Thank you. Reference \(result)")
                } catch {
                    notify("Delivery unconfirmed", "You can save a copy or retry. The app won’t retry automatically.")
                    review(report, notes: comment)
                }
            }
        }
    }
}

final class NXCrashDelivery: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ body: String, to url: URL) async throws -> String {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["report": body])
        let session = URLSession(configuration: .ephemeral, delegate: NXCrashDelivery(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let result = try JSONDecoder().decode([String:String].self, from: data)["reference"],
              (result == "preview" && url.host == "127.0.0.1") ||
                result.range(of: #"^EMU-[0-9]+$"#, options: .regularExpression) != nil else {
            throw URLError(.badServerResponse)
        }
        return result
    }
}
