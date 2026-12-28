import Foundation

/// Súčet za jeden deň, ako ho appka uložila.
public struct DayRecord: Codable, Equatable, Sendable {
    /// yyyy-MM-dd, miestny čas
    public var day: String
    public var summary: DailySummary
    /// Kurz ECB platný v ten deň (USD za 1 EUR); nil, ak nebol známy.
    public var usdPerEUR: Double?

    public init(day: String, summary: DailySummary, usdPerEUR: Double?) {
        self.day = day
        self.summary = summary
        self.usdPerEUR = usdPerEUR
    }

    public func eur(fallbackUSDPerEUR: Double?) -> Double? {
        (usdPerEUR ?? fallbackUSDPerEUR).map { summary.usd / $0 }
    }
}

public struct MonthTotal: Codable, Equatable, Sendable {
    /// yyyy-MM
    public var month: String
    public var usd: Double
    /// nil, ak pre niektorý deň chýba kurz a nie je ani záložný
    public var eur: Double?
    public var tokens: TokenUsage
    public var requests: Int
    public var activeDays: Int
}

/// Zhrnutie histórie pre widget a menu (posledné dni + mesiace).
public struct HistorySummary: Codable, Equatable, Sendable {
    /// Posledných max. 31 dní s aktivitou, od najnovšieho.
    public var days: [DayRecord]
    /// Mesiace od najnovšieho (max. 24).
    public var months: [MonthTotal]
}

/// Trvalá história denných súčtov (~/Library/Application Support/ClaudeCost/history.json).
/// Claude Code maže logy staršie ako ~30 dní, preto si appka súčty drží sama.
public struct History: Codable, Sendable {
    public static let fileName = "history.json"
    public var days: [String: DayRecord] = [:]

    public init() {}

    /// Vloží súčet dňa. Bez `overwrite` sa existujúci záznam nezníži – ak časť logov už Claude Code zmazal,
    /// nový prepočet by bol menší ako pôvodný.
    public mutating func merge(day: String, summary: DailySummary, usdPerEUR: Double?, overwrite: Bool = false) {
        if let old = days[day], !overwrite, old.summary.tokens.total > summary.tokens.total {
            if old.usdPerEUR == nil, let r = usdPerEUR { days[day]?.usdPerEUR = r }
            return
        }
        days[day] = DayRecord(day: day, summary: summary, usdPerEUR: usdPerEUR ?? days[day]?.usdPerEUR)
    }

    /// Nahradí dni výsledkami prepočtu z logov. Rozsah určujú samotné logy: dni pred najstarším nájdeným dňom
    /// sa nemenia (logy už Claude Code zmazal), najstarší deň sa len navýši (jeho logy môžu byť neúplné)
    /// a novšie dni bez záznamov sa odstránia. Dni v `keep` (napr. dnešok zo živého scannera) sa nechajú.
    public mutating func replace(with results: [String: DailySummary], rates: (String) -> Double?, keep: Set<String> = []) {
        guard let earliest = results.keys.min() else { return }
        for d in days.keys where d > earliest && results[d] == nil && !keep.contains(d) {
            days.removeValue(forKey: d)
        }
        for (d, s) in results where !keep.contains(d) {
            if d == earliest {
                merge(day: d, summary: s, usdPerEUR: rates(d))
            } else {
                days[d] = DayRecord(day: d, summary: s, usdPerEUR: rates(d) ?? days[d]?.usdPerEUR)
            }
        }
    }

    /// Dni, v ktorých bol model bez ceny a `prices` ho už pozná.
    public func daysToReprice(with prices: PriceTable) -> Set<String> {
        Set(days.values.filter { $0.summary.unpricedModels.contains { prices.rule(for: $0) != nil } }.map(\.day))
    }

    public func days(inMonth month: String) -> [DayRecord] {
        days.values.filter { $0.day.hasPrefix(month + "-") }.sorted { $0.day > $1.day }
    }

    public func months(fallbackUSDPerEUR: Double?) -> [MonthTotal] {
        var out: [String: MonthTotal] = [:]
        var eurMissing = Set<String>()
        for d in days.values {
            let key = String(d.day.prefix(7))
            var t = out[key] ?? MonthTotal(month: key, usd: 0, eur: 0, tokens: TokenUsage(), requests: 0, activeDays: 0)
            t.usd += d.summary.usd
            t.tokens = t.tokens + d.summary.tokens
            t.requests += d.summary.requests
            t.activeDays += 1
            if let e = d.eur(fallbackUSDPerEUR: fallbackUSDPerEUR) { t.eur = (t.eur ?? 0) + e } else { eurMissing.insert(key) }
            out[key] = t
        }
        for k in eurMissing { out[k]?.eur = nil }
        return out.values.sorted { $0.month > $1.month }
    }

    public func summary(fallbackUSDPerEUR: Double?) -> HistorySummary {
        HistorySummary(days: Array(days.values.sorted { $0.day > $1.day }.prefix(31)),
                       months: Array(months(fallbackUSDPerEUR: fallbackUSDPerEUR).prefix(24)))
    }

    public func write(to dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Snapshot.encoder().encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }

    public static func read(from dir: URL) -> History? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(fileName)) else { return nil }
        return try? Snapshot.decoder().decode(History.self, from: data)
    }
}

// MARK: - Popisy dní a mesiacov

public extension Fmt {
    static func date(fromDay day: String, calendar: Calendar = .current) -> Date? {
        let p = day.split(separator: "-").compactMap { Int($0) }
        guard p.count >= 2 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p.count > 2 ? p[2] : 1))
    }

    /// "utorok 1. 12."
    static func weekdayDate(_ day: String, calendar: Calendar = .current) -> String {
        guard let d = date(fromDay: day, calendar: calendar) else { return day }
        let f = DateFormatter()
        f.locale = Locale(identifier: "sk_SK")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "EEEE d. M."
        return f.string(from: d)
    }

    /// "Dnes", "Včera" alebo nil
    static func relativeDay(_ day: String, now: Date = Date(), calendar: Calendar = .current) -> String? {
        if day == dayString(now, calendar: calendar) { return "Dnes" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), day == dayString(y, calendar: calendar) { return "Včera" }
        return nil
    }

    /// "december 2026"
    static func monthName(_ month: String, calendar: Calendar = .current) -> String {
        guard let d = date(fromDay: month, calendar: calendar) else { return month }
        let f = DateFormatter()
        f.locale = Locale(identifier: "sk_SK")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "LLLL yyyy"
        return f.string(from: d)
    }

    /// "tento mesiac", "minulý mesiac", "pred 2 mesiacmi", ...
    static func relativeMonth(_ month: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        let p = month.split(separator: "-").compactMap { Int($0) }
        let c = calendar.dateComponents([.year, .month], from: now)
        guard p.count >= 2, let y = c.year, let m = c.month else { return month }
        let diff = (y - p[0]) * 12 + (m - p[1])
        switch diff {
        case 0: return "tento mesiac"
        case 1: return "minulý mesiac"
        case let n where n > 1: return "pred \(n) mesiacmi"
        default: return ""
        }
    }

    static func monthString(_ date: Date, calendar: Calendar = .current) -> String {
        String(dayString(date, calendar: calendar).prefix(7))
    }
}
