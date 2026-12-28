import Foundation

/// Protokol Chrome native messaging: 4 bajty dĺžky (little endian na Macu) + JSON v UTF-8.
public enum NativeMessaging {
    /// Od rozšírenia čakáme jedinú krátku správu.
    static let maxLength = 64 * 1024

    public struct Reply: Codable, Equatable, Sendable {
        public var ok: Bool
        public var organizations: [String]
        public var error: String?
        /// Rozšírenie má ponúknuť otvorenie claude.ai.
        public var loginNeeded: Bool

        public init(ok: Bool, organizations: [String] = [], error: String? = nil, loginNeeded: Bool = false) {
            self.ok = ok
            self.organizations = organizations
            self.error = error
            self.loginNeeded = loginNeeded
        }
    }

    public static func readMessage(from handle: FileHandle) -> Data? {
        guard let head = readExactly(4, from: handle) else { return nil }
        let length = head.enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
        guard length > 0, length <= maxLength else { return nil }
        return readExactly(length, from: handle)
    }

    public static func frame(_ json: Data) -> Data {
        let n = UInt32(json.count)
        return Data((0..<4).map { UInt8(truncatingIfNeeded: n >> (8 * $0)) }) + json
    }

    /// Hodnota ide do hlavičky Cookie, preto len viditeľné ASCII znaky bez oddeľovačov.
    public static func sessionKey(fromMessage json: Data) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let v = obj["sessionKey"] as? String, (1...4096).contains(v.utf8.count),
              v.utf8.allSatisfy({ (0x21...0x7E).contains($0) && !";,\"\\".utf8.contains($0) }) else { return nil }
        return v
    }

    private static func readExactly(_ count: Int, from handle: FileHandle) -> Data? {
        var out = Data()
        while out.count < count {
            guard let part = try? handle.read(upToCount: count - out.count), !part.isEmpty else { return nil }
            out.append(part)
        }
        return out
    }
}
