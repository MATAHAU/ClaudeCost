import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// To, čo host app zapíše a widget zobrazí.
public struct Snapshot: Codable, Equatable, Sendable {
    public static let fileName = "snapshot.json"

    /// Skutočný domovský priečinok používateľa. V sandboxe widgetu vracia
    /// `FileManager.homeDirectoryForCurrentUser` cestu do kontajnera, preto ideme cez getpwuid.
    public static var realHome: URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Spoločný priečinok appky a widgetu: ~/Library/Application Support/ClaudeCost/
    /// Widget má naň sandbox výnimku `temporary-exception.files.home-relative-path.read-only`,
    /// takže netreba App Group ani platený Apple Developer účet.
    public static var sharedDirectory: URL {
        realHome.appendingPathComponent("Library/Application Support/ClaudeCost", isDirectory: true)
    }

    public var generatedAt: Date
    /// Deň, ku ktorému sa čísla vzťahujú (yyyy-MM-dd, lokálny čas).
    public var day: String
    public var claudeCode: DailySummary
    public var fx: FXRate?
    public var limits: AccountLimits?
    public var limitsError: String?
    public var orgName: String?
    public var priceSource: String
    /// Posledné dni a mesačné súčty (nil v starších verziách snapshotu).
    public var history: HistorySummary?

    public init(generatedAt: Date, day: String, claudeCode: DailySummary, fx: FXRate?, limits: AccountLimits?,
                limitsError: String?, orgName: String?, priceSource: String, history: HistorySummary? = nil) {
        self.generatedAt = generatedAt
        self.day = day
        self.claudeCode = claudeCode
        self.fx = fx
        self.limits = limits
        self.limitsError = limitsError
        self.orgName = orgName
        self.priceSource = priceSource
        self.history = history
    }

    public var eur: Double? { fx.map { $0.eur(fromUSD: claudeCode.usd) } }

    public static let placeholder = Snapshot(
        generatedAt: Date(), day: "",
        claudeCode: DailySummary(usd: 12.34, tokens: TokenUsage(input: 40_000, output: 180_000, cacheWrite5m: 900_000, cacheRead: 9_000_000),
                                 requests: 312,
                                 byModel: [ModelSummary(model: "claude-opus-5-5", usd: 11.9, tokens: TokenUsage(output: 170_000), requests: 290),
                                           ModelSummary(model: "claude-haiku-5-5", usd: 0.44, tokens: TokenUsage(output: 10_000), requests: 22)],
                                 unpricedModels: []),
        fx: FXRate(usdPerEUR: 1.15, date: "", fetchedAt: Date()),
        limits: AccountLimits(fiveHour: LimitWindow(utilization: 34, resetsAt: Date().addingTimeInterval(7200)),
                              sevenDay: LimitWindow(utilization: 61, resetsAt: Date().addingTimeInterval(3 * 86400)),
                              otherWeekly: [:], fetchedAt: Date()),
        limitsError: nil, orgName: "bart.sk", priceSource: "")

    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try Self.encoder().encode(self)
        try data.write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(from dir: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? decoder().decode(Snapshot.self, from: data)
    }
}

public enum Fmt {
    public static func money(_ v: Double, currency: String) -> String {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = currency
        f.locale = Locale(identifier: "sk_SK")
        f.maximumFractionDigits = v < 10 ? 2 : (v < 1000 ? 1 : 0)
        f.minimumFractionDigits = f.maximumFractionDigits
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.2f %@", v, currency)
    }

    /// 1 234 -> "1,2 tis.", 3 400 000 -> "3,4 mil."
    public static func tokens(_ n: Int) -> String {
        let d = Double(n)
        func one(_ x: Double) -> String {
            let f = NumberFormatter()
            f.locale = Locale(identifier: "sk_SK")
            f.maximumFractionDigits = x < 10 ? 1 : 0
            return f.string(from: NSNumber(value: x)) ?? "\(x)"
        }
        switch d {
        case 1_000_000_000...: return one(d / 1_000_000_000) + " mld."
        case 1_000_000...: return one(d / 1_000_000) + " mil."
        case 1_000...: return one(d / 1_000) + " tis."
        default: return "\(n)"
        }
    }

    /// "claude-opus-5-5" -> "Opus 5.5"
    public static func modelName(_ id: String) -> String {
        let parts = id.split(separator: "-").map(String.init)
        guard parts.count >= 3, parts[0] == "claude" else { return id }
        let family = parts[1].prefix(1).uppercased() + parts[1].dropFirst()
        let version = parts.dropFirst(2).prefix { $0.count <= 2 && Int($0) != nil }.joined(separator: ".")
        return version.isEmpty ? family : "\(family) \(version)"
    }

    public static func dayString(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
