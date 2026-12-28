import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Využitie limitov účtu na claude.ai (spoločné pre chat, desktop apku, Cowork aj Claude Code).
/// Zdroj: neoficiálny interný endpoint, ktorý používa stránka claude.ai/settings/usage. Môže sa kedykoľvek zmeniť.
public struct LimitWindow: Codable, Equatable, Sendable {
    /// 0–100 %
    public var utilization: Double
    public var resetsAt: Date?
}

public struct AccountLimits: Codable, Equatable, Sendable {
    public var fiveHour: LimitWindow?
    public var sevenDay: LimitWindow?
    /// Ďalšie týždenné okná (napr. seven_day_opus, seven_day_sonnet), ak ich účet má.
    public var otherWeekly: [String: LimitWindow]
    public var fetchedAt: Date
}

public struct ClaudeOrg: Codable, Equatable, Sendable, Identifiable {
    public var id: String { uuid }
    public var uuid: String
    public var name: String
    public var capabilities: [String]
}

public enum ClaudeAIError: Error, LocalizedError, Equatable {
    case notConfigured
    case unauthorized
    case blocked(Int)
    case http(Int)
    case badResponse

    public var errorDescription: String? {
        switch self {
        case .notConfigured: return "Chýba prihlásenie do claude.ai."
        case .unauthorized: return "Prihlásenie do claude.ai vypršalo – prihláste sa znova."
        case .blocked(let c): return "claude.ai požiadavku zablokovalo (HTTP \(c)). Skúste neskôr alebo sa prihláste znova."
        case .http(let c): return "claude.ai vrátilo HTTP \(c)."
        case .badResponse: return "Neočakávaný formát odpovede z claude.ai (endpoint sa mohol zmeniť)."
        }
    }
}

public struct ClaudeAIClient {
    public static let site = URL(string: "https://claude.ai/")!
    public static let base = URL(string: "https://claude.ai/api/")!
    let sessionKey: String
    let session: URLSession

    public init(sessionKey: String, session: URLSession = .shared) {
        self.sessionKey = sessionKey
        self.session = session
    }

    func request(_ path: String) -> URLRequest {
        var r = URLRequest(url: Self.base.appendingPathComponent(path))
        r.timeoutInterval = 20
        r.setValue("sessionKey=\(sessionKey)", forHTTPHeaderField: "Cookie")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("web_claude_ai", forHTTPHeaderField: "anthropic-client-platform")
        r.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                   forHTTPHeaderField: "User-Agent")
        return r
    }

    func get(_ path: String) async throws -> Data {
        let (data, resp) = try await session.data(for: request(path))
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        switch code {
        case 200: return data
        case 401: throw ClaudeAIError.unauthorized
        case 403:
            // 403 vracia claude.ai pri neplatnej session aj Cloudflare pri bot ochrane
            if let s = String(data: data, encoding: .utf8), s.contains("account_session_invalid") || s.contains("permission_error") {
                throw ClaudeAIError.unauthorized
            }
            throw ClaudeAIError.blocked(code)
        case 429, 503: throw ClaudeAIError.blocked(code)
        default: throw ClaudeAIError.http(code)
        }
    }

    public func organizations() async throws -> [ClaudeOrg] {
        try Self.parseOrganizations(try await get("organizations"))
    }

    public func limits(orgUUID: String) async throws -> AccountLimits {
        try Self.parseLimits(try await get("organizations/\(orgUUID)/usage"))
    }

    // MARK: - Parsovanie (testovateľné)

    public static func parseOrganizations(_ data: Data) throws -> [ClaudeOrg] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw ClaudeAIError.badResponse
        }
        return arr.compactMap { o in
            guard let uuid = o["uuid"] as? String else { return nil }
            return ClaudeOrg(uuid: uuid, name: (o["name"] as? String) ?? uuid,
                             capabilities: (o["capabilities"] as? [String]) ?? [])
        }
    }

    public static func parseLimits(_ data: Data, now: Date = Date()) throws -> AccountLimits {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ClaudeAIError.badResponse
        }
        func window(_ v: Any?) -> LimitWindow? {
            guard let d = v as? [String: Any] else { return nil }
            let util: Double
            if let x = d["utilization"] as? Double { util = x }
            else if let x = d["utilization"] as? Int { util = Double(x) }
            else if let x = d["utilization"] as? NSNumber { util = x.doubleValue }
            else { return nil }
            let reset = (d["resets_at"] as? String).flatMap(LogScanner.parseDate)
            return LimitWindow(utilization: util, resetsAt: reset)
        }
        var other: [String: LimitWindow] = [:]
        for (k, v) in obj where k.hasPrefix("seven_day_") {
            if let w = window(v) { other[k] = w }
        }
        let five = window(obj["five_hour"])
        let seven = window(obj["seven_day"])
        if five == nil && seven == nil && other.isEmpty { throw ClaudeAIError.badResponse }
        return AccountLimits(fiveHour: five, sevenDay: seven, otherWeekly: other, fetchedAt: now)
    }
}
