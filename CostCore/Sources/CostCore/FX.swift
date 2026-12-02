import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Kurz EUR/USD z denného referenčného kurzu ECB.
public struct FXRate: Codable, Equatable, Sendable {
    /// Koľko USD stojí 1 EUR (ECB publikuje práve toto).
    public var usdPerEUR: Double
    /// Dátum kurzu podľa ECB (yyyy-MM-dd).
    public var date: String
    public var fetchedAt: Date

    public func eur(fromUSD usd: Double) -> Double { usd / usdPerEUR }
}

public enum ECB {
    public static let dailyURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!

    /// Vytiahne z XML `time='YYYY-MM-DD'` a `currency='USD' rate='1.xxxx'`.
    public static func parse(_ xml: String, now: Date = Date()) -> FXRate? {
        func attr(_ name: String, after anchor: String.Index?) -> (String, String.Index)? {
            let start = anchor ?? xml.startIndex
            for q in ["'", "\""] {
                if let r = xml.range(of: "\(name)=\(q)", range: start..<xml.endIndex),
                   let end = xml.range(of: q, range: r.upperBound..<xml.endIndex) {
                    return (String(xml[r.upperBound..<end.lowerBound]), end.upperBound)
                }
            }
            return nil
        }
        let date = attr("time", after: nil)?.0 ?? ""
        var cursor: String.Index? = nil
        while let (cur, idx) = attr("currency", after: cursor) {
            if cur == "USD", let (rateStr, _) = attr("rate", after: idx), let rate = Double(rateStr), rate > 0 {
                return FXRate(usdPerEUR: rate, date: date, fetchedAt: now)
            }
            cursor = idx
        }
        return nil
    }

    /// Denné kurzy za posledných ~90 dní (na spätné dopočítanie histórie).
    public static let history90dURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-hist-90d.xml")!

    /// Z XML s viacerými `<Cube time=...>` vráti mapu deň (yyyy-MM-dd) -> USD za 1 EUR.
    public static func parseHistory(_ xml: String) -> [String: Double] {
        var out: [String: Double] = [:]
        for segment in xml.components(separatedBy: "time=").dropFirst() {
            if let r = parse("time=" + segment), !r.date.isEmpty { out[r.date] = r.usdPerEUR }
        }
        return out
    }

    /// Kurz platný pre daný deň: posledný zverejnený v ten deň alebo skôr (víkendy, sviatky).
    public static func rate(for day: String, in map: [String: Double]) -> Double? {
        map.keys.filter { $0 <= day }.max().flatMap { map[$0] }
    }

    public static func fetchHistory(session: URLSession = .shared) async throws -> [String: Double] {
        var req = URLRequest(url: history90dURL)
        req.timeoutInterval = 30
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let s = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotParseResponse)
        }
        let map = parseHistory(s)
        if map.isEmpty { throw URLError(.cannotParseResponse) }
        return map
    }

    public static func fetch(session: URLSession = .shared) async throws -> FXRate {
        var req = URLRequest(url: dailyURL)
        req.timeoutInterval = 20
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let s = String(data: data, encoding: .utf8), let rate = parse(s) else {
            throw URLError(.cannotParseResponse)
        }
        return rate
    }
}
