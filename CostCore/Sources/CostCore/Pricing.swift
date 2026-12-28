import Foundation

/// Ceny v USD za milión tokenov (MTok).
public struct ModelPrice: Codable, Equatable, Sendable {
    public var input: Double
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double
    public var output: Double

    public init(input: Double, cacheWrite5m: Double, cacheWrite1h: Double, cacheRead: Double, output: Double) {
        self.input = input
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
        self.output = output
    }

    public func scaled(_ f: Double) -> ModelPrice {
        ModelPrice(input: input * f, cacheWrite5m: cacheWrite5m * f, cacheWrite1h: cacheWrite1h * f,
                   cacheRead: cacheRead * f, output: output * f)
    }
}

/// Cenové pravidlo pre rodinu modelov (prefix model ID).
public struct PriceRule: Codable, Equatable, Sendable {
    /// Prefix model ID po normalizácii, napr. "claude-opus-5-5".
    public var prefix: String
    public var price: ModelPrice
    /// Vyššia cena pre prompty nad prahom (Haiku 5.5: > 100 000 tokenov vstupu vrátane cache).
    public var longPrompt: ModelPrice?
    public var longPromptThreshold: Int?
    /// Násobok pre fast mode (usage.speed == "fast"); nil = fast mode nie je.
    public var fastMultiplier: Double?

    public init(prefix: String, price: ModelPrice, longPrompt: ModelPrice? = nil,
                longPromptThreshold: Int? = nil, fastMultiplier: Double? = nil) {
        self.prefix = prefix
        self.price = price
        self.longPrompt = longPrompt
        self.longPromptThreshold = longPromptThreshold
        self.fastMultiplier = fastMultiplier
    }
}

public struct PriceTable: Codable, Sendable {
    public var source: String
    public var rules: [PriceRule]

    public init(source: String, rules: [PriceRule]) {
        self.source = source
        self.rules = rules
    }

    /// Normalizuje model ID: malé písmená, bez "anthropic." / "us." prefixov a bez "@"/"-v1:0" sufixov.
    public static func normalize(_ model: String) -> String {
        var m = model.lowercased()
        for p in ["anthropic/", "anthropic.", "us.anthropic.", "eu.anthropic.", "global.anthropic."] where m.hasPrefix(p) {
            m.removeFirst(p.count)
        }
        if let at = m.firstIndex(of: "@") { m = String(m[..<at]) }
        if let v = m.range(of: "-v1") { m = String(m[..<v.lowerBound]) }
        // claude-opus-4.5 -> claude-opus-4-5
        m = m.replacingOccurrences(of: ".", with: "-")
        // odstrániť [1m] a podobné sufixy z Claude Code
        if let br = m.firstIndex(of: "[") { m = String(m[..<br]) }
        return m
    }

    /// Nájde pravidlo s najdlhším zhodným prefixom; prefix musí končiť na hranici segmentu.
    public func rule(for model: String) -> PriceRule? {
        let m = Self.normalize(model)
        var best: PriceRule?
        for r in rules {
            guard m == r.prefix || m.hasPrefix(r.prefix + "-") else { continue }
            // "claude-opus-5" nesmie chytiť "claude-opus-5-5": dlhší prefix vyhrá.
            if best == nil || r.prefix.count > best!.prefix.count { best = r }
        }
        // ochrana: "claude-opus-5-20260724" (dátum) je OK, ale "claude-opus-5-5..." musí mať vlastné pravidlo
        if let b = best, m.hasPrefix(b.prefix + "-") {
            let rest = m.dropFirst(b.prefix.count + 1)
            let firstSeg = rest.split(separator: "-").first.map(String.init) ?? ""
            // jednociferný segment = minor verzia, ktorú tabuľka nepozná -> nepriraďovať potichu
            if firstSeg.count <= 2, Int(firstSeg) != nil { return nil }
        }
        return best
    }

    /// Oficiálny cenník Claude API (platform.claude.com/docs/en/about-claude/pricing), stav 28. 12. 2026, USD/MTok.
    public static let builtIn: PriceTable = {
        func p(_ i: Double, _ w5: Double, _ w1: Double, _ r: Double, _ o: Double) -> ModelPrice {
            ModelPrice(input: i, cacheWrite5m: w5, cacheWrite1h: w1, cacheRead: r, output: o)
        }
        let fable52 = p(8, 10, 16, 0.20, 40)
        let fable51 = p(10, 12.5, 20, 0.25, 50)
        let fable5 = p(10, 12.5, 20, 1, 50)
        let opus55 = p(4, 5, 8, 0.20, 20)
        let opus45to5 = p(5, 6.25, 10, 0.50, 25)
        let opusOld = p(15, 18.75, 30, 1.50, 75)
        let sonnet55 = p(2, 2.5, 4, 0.10, 10)
        let sonnet4x = p(3, 3.75, 6, 0.30, 15)
        return PriceTable(source: "Claude API cenník, 28. 12. 2026", rules: [
            PriceRule(prefix: "claude-fable-5-2", price: fable52, fastMultiplier: 2),
            PriceRule(prefix: "claude-mythos-5-2", price: fable52, fastMultiplier: 2),
            PriceRule(prefix: "claude-fable-5-1", price: fable51),
            PriceRule(prefix: "claude-mythos-5-1", price: fable51),
            PriceRule(prefix: "claude-fable-5", price: fable5),
            PriceRule(prefix: "claude-mythos-5", price: fable5),
            PriceRule(prefix: "claude-opus-5-6", price: opus55, fastMultiplier: 2),
            PriceRule(prefix: "claude-opus-5-5", price: opus55, fastMultiplier: 2),
            PriceRule(prefix: "claude-opus-5", price: opus45to5, fastMultiplier: 2),
            PriceRule(prefix: "claude-opus-4-8", price: opus45to5),
            PriceRule(prefix: "claude-opus-4-7", price: opus45to5),
            PriceRule(prefix: "claude-opus-4-6", price: opus45to5),
            PriceRule(prefix: "claude-opus-4-5", price: opus45to5),
            PriceRule(prefix: "claude-opus-4-1", price: opusOld),
            PriceRule(prefix: "claude-opus-4", price: opusOld),
            PriceRule(prefix: "claude-sonnet-5-6", price: sonnet55),
            PriceRule(prefix: "claude-sonnet-5-5", price: sonnet55),
            PriceRule(prefix: "claude-sonnet-5", price: p(2, 2.5, 4, 0.20, 10)),
            PriceRule(prefix: "claude-sonnet-4-6", price: sonnet4x),
            PriceRule(prefix: "claude-sonnet-4-5", price: sonnet4x),
            PriceRule(prefix: "claude-sonnet-4", price: sonnet4x),
            PriceRule(prefix: "claude-haiku-5-5", price: p(0.10, 0.125, 0.20, 0.01, 0.50),
                      longPrompt: p(0.50, 0.625, 1, 0.05, 2.50), longPromptThreshold: 100_000),
            PriceRule(prefix: "claude-haiku-4-5", price: p(1, 1.25, 2, 0.10, 5)),
        ])
    }()

    /// Poradie: vlastný pricing.json (platí celý), potom stiahnutý cenník doplnený o vstavaný, inak vstavaný.
    public static func load(overrideURL: URL?, online: PriceTable? = nil) -> PriceTable {
        if let url = overrideURL, let data = try? Data(contentsOf: url),
           let t = try? JSONDecoder().decode(PriceTable.self, from: data) { return t }
        return online.map(builtIn.updated(with:)) ?? builtIn
    }

    /// Pravidlá z `newer` majú prednosť; modely, ktoré v ňom nie sú (napr. zmizli zo stránky), ostanú.
    public func updated(with newer: PriceTable) -> PriceTable {
        let known = Set(newer.rules.map(\.prefix))
        return PriceTable(source: newer.source, rules: newer.rules + rules.filter { !known.contains($0.prefix) })
    }
}

public struct TokenUsage: Codable, Equatable, Sendable {
    public var input: Int = 0
    public var output: Int = 0
    public var cacheWrite5m: Int = 0
    public var cacheWrite1h: Int = 0
    public var cacheRead: Int = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public var promptTokens: Int { input + cacheWrite5m + cacheWrite1h + cacheRead }
    public var total: Int { promptTokens + output }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output,
                   cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
                   cacheRead: a.cacheRead + b.cacheRead)
    }
}

public extension PriceRule {
    /// Cena jednej požiadavky v USD.
    func costUSD(_ u: TokenUsage, fast: Bool = false) -> Double {
        var pr = price
        if let lp = longPrompt, let th = longPromptThreshold, u.promptTokens > th { pr = lp }
        if fast, let f = fastMultiplier { pr = pr.scaled(f) }
        let perTok = 1.0 / 1_000_000
        return (Double(u.input) * pr.input
            + Double(u.cacheWrite5m) * pr.cacheWrite5m
            + Double(u.cacheWrite1h) * pr.cacheWrite1h
            + Double(u.cacheRead) * pr.cacheRead
            + Double(u.output) * pr.output) * perTok
    }
}
