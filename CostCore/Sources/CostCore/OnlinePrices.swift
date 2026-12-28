import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum PricePageError: Error, LocalizedError, Equatable {
    case http(Int)
    case badFormat

    public var errorDescription: String? {
        switch self {
        case .http(let c): return "Stránka s cenníkom vrátila HTTP \(c)."
        case .badFormat: return "Stránka s cenníkom má neočakávaný formát. Platí posledný známy cenník."
        }
    }
}

/// Cenník stiahnutý z oficiálnej stránky, uložený v ~/Library/Application Support/ClaudeCost/prices-online.json.
public struct OnlinePrices: Codable, Sendable {
    public static let fileName = "prices-online.json"
    public var fetchedAt: Date
    public var table: PriceTable

    public init(fetchedAt: Date, table: PriceTable) {
        self.fetchedAt = fetchedAt
        self.table = table
    }

    public func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Snapshot.encoder().encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(from dir: URL) -> OnlinePrices? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? Snapshot.decoder().decode(OnlinePrices.self, from: data)
    }
}

/// Číta oficiálnu stránku s cenami (verzia v Markdowne).
public enum PricePage {
    public static let url = URL(string: "https://platform.claude.com/docs/en/about-claude/pricing.md")!
    /// Menej modelov znamená, že sa tabuľka nenašla celá.
    static let minimumModels = 5

    public static func fetch(session: URLSession = .shared, now: Date = Date()) async throws -> OnlinePrices {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.httpShouldHandleCookies = false
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw PricePageError.http(code) }
        guard let s = String(data: data, encoding: .utf8) else { throw PricePageError.badFormat }
        return OnlinePrices(fetchedAt: now, table: try parse(s, now: now))
    }

    /// Riadky, ktorým nerozumie, vynechá: model potom platí podľa vstavaného cenníka alebo sa ukáže ako „Bez ceny“.
    public static func parse(_ markdown: String, now: Date = Date()) throws -> PriceTable {
        let tables = self.tables(in: markdown)
        guard let main = tables.first(where: { columns($0[0], ["base input", "5m cache", "1h cache", "cache hits", "output"]) != nil }),
              let col = columns(main[0], ["base input", "5m cache", "1h cache", "cache hits", "output"]) else {
            throw PricePageError.badFormat
        }

        var base: [String: ModelPrice] = [:]
        var long: [String: ModelPrice] = [:]
        var upTo: [String: Int] = [:]
        var over: [String: Int] = [:]
        var rejected = Set<String>()
        var order: [String] = []
        for row in main.dropFirst() {
            guard let m = model(row[0]) else { continue }
            let v = col.compactMap { $0 < row.count ? usd(row[$0]) : nil }
            guard v.count == 5 else { rejected.insert(m.prefix); continue }
            let p = ModelPrice(input: v[0], cacheWrite5m: v[1], cacheWrite1h: v[2], cacheRead: v[3], output: v[4])
            guard isPlausible(p) else { rejected.insert(m.prefix); continue }
            switch m.tier {
            case .over(let n):
                if long.updateValue(p, forKey: m.prefix) != nil { rejected.insert(m.prefix) }
                over[m.prefix] = n
            case .all, .upTo:
                if base.updateValue(p, forKey: m.prefix) != nil { rejected.insert(m.prefix) }
                if case .upTo(let n) = m.tier { upTo[m.prefix] = n }
                order.append(m.prefix)
            case .unknown:
                rejected.insert(m.prefix)
            }
        }

        // Fast mode: tabuľka len so stĺpcami Model | Input | Output.
        var fast: [String: Double]?
        if let t = tables.first(where: { $0[0].map { $0.lowercased() } == ["model", "input", "output"] }) {
            var f: [String: Double] = [:]
            for row in t.dropFirst() where row.count == 3 {
                guard let m = model(row[0]), let i = usd(row[1]), let b = base[m.prefix], i >= b.input else { continue }
                f[m.prefix] = i / b.input
            }
            if !f.isEmpty { fast = f }
        }

        let rules: [PriceRule] = order.compactMap { prefix in
            guard !rejected.contains(prefix), let p = base[prefix], upTo[prefix] == over[prefix] else { return nil }
            let mult = fast.map { $0[prefix] } ?? PriceTable.builtIn.rules.first { $0.prefix == prefix }?.fastMultiplier
            return PriceRule(prefix: prefix, price: p, longPrompt: long[prefix],
                             longPromptThreshold: over[prefix], fastMultiplier: mult)
        }
        guard rules.count >= minimumModels else { throw PricePageError.badFormat }
        let f = DateFormatter()
        f.locale = Locale(identifier: "sk_SK")
        f.dateFormat = "d. M. yyyy"
        return PriceTable(source: "Claude API cenník, stiahnutý \(f.string(from: now))", rules: rules)
    }

    // MARK: - Pomocné

    enum Tier: Equatable { case all, upTo(Int), over(Int), unknown }

    /// "Claude Opus 5.6" -> claude-opus-5-6. Poznámka s odkazom "([retired](…))" cenu nemení,
    /// iná poznámka v zátvorke (napr. dočasná cena) áno, preto je `unknown`.
    static func model(_ cell: String) -> (prefix: String, tier: Tier)? {
        guard let m = cell.wholeMatch(of: #/Claude ([A-Za-z]+) (\d+(?:\.\d+)?)(.*)/#) else { return nil }
        let prefix = "claude-\(m.1.lowercased())-\(m.2.replacingOccurrences(of: ".", with: "-"))"
        let rest = m.3.trimmingCharacters(in: .whitespaces)
        if rest.isEmpty || rest.hasPrefix("([") { return (prefix, .all) }
        if let t = rest.wholeMatch(of: #/\(for prompts (up to|over) ([\d,]+) tokens\)/#),
           let n = Int(t.2.replacingOccurrences(of: ",", with: "")) {
            return (prefix, t.1 == "over" ? .over(n) : .upTo(n))
        }
        return (prefix, .unknown)
    }

    /// "$0.20 / MTok<sup>2</sup>" alebo "$16 USD / MTok"
    static func usd(_ cell: String) -> Double? {
        cell.wholeMatch(of: #/\$(\d+(?:\.\d+)?)(?: USD)? / MTok(?:<sup>.*</sup>)?/#).flatMap { Double($0.1) }
    }

    static func isPlausible(_ p: ModelPrice) -> Bool {
        p.cacheRead > 0 && p.cacheRead <= p.input && p.input <= p.cacheWrite5m
            && p.cacheWrite5m <= p.cacheWrite1h && p.input <= p.output && p.output <= 1_000
    }

    private static func columns(_ header: [String], _ names: [String]) -> [Int]? {
        let idx = names.compactMap { n in header.firstIndex { $0.lowercased().hasPrefix(n) } }
        return idx.count == names.count ? idx : nil
    }

    /// Všetky Markdown tabuľky ako riadky buniek, bez oddeľovacieho riadka.
    private static func tables(in markdown: String) -> [[[String]]] {
        var out: [[[String]]] = []
        var current: [[String]] = []
        for raw in markdown.components(separatedBy: .newlines) + [""] {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("|"), line.hasSuffix("|"), line.count > 1 {
                let cells = line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                if !cells.allSatisfy({ !$0.isEmpty && $0.allSatisfy { "-:".contains($0) } }) { current.append(cells) }
            } else if !current.isEmpty {
                out.append(current)
                current = []
            }
        }
        return out
    }
}
