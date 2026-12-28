import AppKit
import CostCore

/// Prepojenie s rozšírením v Chrome. Chrome spustí túto istú binárku ako pomocný proces (native messaging host)
/// a pošle jej cookie; proces ju overí, uloží do Keychainu a bežiacej appke dá len vedieť, že sa zmenila.
enum BrowserBridge {
    static let hostName = "sk.bart.claudecost"
    /// ID vyplýva z verejného kľúča "key" v BrowserExtension/manifest.json.
    static let extensionOrigin = "chrome-extension://nfklehclhnmplbgcbaofnemnokgkdpoa/"
    static let sessionKeyChanged = Notification.Name("sk.bart.claudecost.sessionKeyChanged")

    // MARK: Inštalácia

    static var extensionDir: URL { Snapshot.sharedDirectory.appendingPathComponent("BrowserExtension") }
    private static var chromeDir: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Google/Chrome")
    }
    private static var hostManifest: URL { chromeDir.appendingPathComponent("NativeMessagingHosts/\(hostName).json") }
    static var isPrepared: Bool { FileManager.default.fileExists(atPath: hostManifest.path) }

    /// Skopíruje rozšírenie na stále miesto a povie Chromu, kde je appka. Chrome pustí k appke len toto rozšírenie.
    static func prepare() throws {
        let fm = FileManager.default
        guard let source = Bundle.main.url(forResource: "BrowserExtension", withExtension: nil),
              let executable = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
        try fm.createDirectory(at: extensionDir, withIntermediateDirectories: true)
        for file in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            try Data(contentsOf: file).write(to: extensionDir.appendingPathComponent(file.lastPathComponent), options: .atomic)
        }
        let manifest: [String: Any] = [
            "name": hostName, "description": "ClaudeCost", "type": "stdio",
            "path": executable.path, "allowed_origins": [extensionOrigin],
        ]
        try fm.createDirectory(at: hostManifest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes])
            .write(to: hostManifest, options: .atomic)
    }

    /// Otvorí stránku v Chrome (rozšírenie je tam), inak v predvolenom prehliadači.
    static func openInChrome(_ url: URL) {
        if let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            NSWorkspace.shared.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Pomocný proces

    static func isHostLaunch(_ arguments: [String]) -> Bool {
        arguments.dropFirst().contains { $0.hasPrefix("chrome-extension://") }
    }

    static func runHost(_ arguments: [String]) -> Never {
        Task.detached {
            let reply = arguments.contains(extensionOrigin) ? await handleMessage()
                : NativeMessaging.Reply(ok: false, error: "Neznáme rozšírenie.")
            let json = (try? JSONEncoder().encode(reply)) ?? Data("{}".utf8)
            try? FileHandle.standardOutput.write(contentsOf: NativeMessaging.frame(json))
            exit(0)
        }
        dispatchMain()
    }

    private static func handleMessage() async -> NativeMessaging.Reply {
        guard let msg = NativeMessaging.readMessage(from: .standardInput),
              let key = NativeMessaging.sessionKey(fromMessage: msg) else {
            return .init(ok: false, error: "Rozšírenie poslalo neplatnú správu.")
        }
        do {
            // neplatná cookie nesmie prepísať uloženú
            let orgs = try await ClaudeAIClient(sessionKey: key).organizations()
            guard !orgs.isEmpty else { return .init(ok: false, error: "Účet nemá žiadnu organizáciu.") }
            guard Keychain.save(key) else { return .init(ok: false, error: "Uloženie do Keychainu zlyhalo.") }
            DistributedNotificationCenter.default().postNotificationName(sessionKeyChanged, object: nil, userInfo: nil,
                                                                         deliverImmediately: true)
            return .init(ok: true, organizations: orgs.map(\.name))
        } catch {
            return .init(ok: false, error: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription,
                         loginNeeded: (error as? ClaudeAIError) == .unauthorized)
        }
    }
}
