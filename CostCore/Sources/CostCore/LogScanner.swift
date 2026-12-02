import Foundation

/// Jedna odpoveď modelu nájdená v logu Claude Code.
public struct UsageRecord: Equatable, Sendable {
    public var model: String
    public var timestamp: Date
    public var usage: TokenUsage
    public var fast: Bool
    public var cwd: String?
}

public struct ModelSummary: Codable, Equatable, Sendable {
    public var model: String
    public var usd: Double
    public var tokens: TokenUsage
    public var requests: Int
}

public struct DailySummary: Codable, Equatable, Sendable {
    public var usd: Double
    public var tokens: TokenUsage
    public var requests: Int
    public var byModel: [ModelSummary]
    /// Modely, ktoré cenník nepozná (tokeny sú započítané v `tokens`, ale nie v `usd`).
    public var unpricedModels: [String]
}

/// Inkrementálne číta JSONL logy Claude Code (~/.claude/projects/**/*.jsonl) a počíta dnešnú spotrebu.
/// Nie je thread-safe; volaj z jednej sériovej fronty.
public final class LogScanner {
    public var projectRoots: [URL]
    public var excludedPathPrefixes: [String]
    public var calendar: Calendar

    private struct FileState { var offset: UInt64 }
    private var files: [String: FileState] = [:]
    private var records: [String: UsageRecord] = [:]
    /// Začiatok okna, od ktorého sa záznamy držia v pamäti.
    private var dayStart: Date?

    public init(projectRoots: [URL], excludedPathPrefixes: [String] = [], calendar: Calendar = .current) {
        self.projectRoots = projectRoots
        self.excludedPathPrefixes = excludedPathPrefixes
        self.calendar = calendar
    }

    /// Predvolené umiestnenia logov: $CLAUDE_CONFIG_DIR (aj viac oddelených čiarkou), ~/.claude, ~/.config/claude.
    public static func defaultConfigDirs(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                         env: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        var dirs: [URL] = []
        if let v = env["CLAUDE_CONFIG_DIR"], !v.isEmpty {
            dirs += v.split(separator: ",").map { URL(fileURLWithPath: String($0).trimmingCharacters(in: .whitespaces)) }
        }
        dirs.append(home.appendingPathComponent(".claude"))
        dirs.append(home.appendingPathComponent(".config/claude"))
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    public func reset() {
        files.removeAll()
        records.removeAll()
    }

    /// Prečíta nové riadky a vráti súhrn za deň obsahujúci `now`.
    public func scan(now: Date = Date(), prices: PriceTable) -> DailySummary {
        let start = calendar.startOfDay(for: now)
        ingestFiles(windowStart: start)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? now
        return summarize(records.values.filter { $0.timestamp >= start && $0.timestamp < end }, prices: prices)
    }

    /// Prečíta všetky logy od začiatku dňa `since` a vráti súhrny po dňoch (kľúč yyyy-MM-dd, miestny čas).
    /// Na históriu používaj samostatnú inštanciu – zmena okna vynuluje stav.
    public func scanByDay(since: Date, prices: PriceTable) -> [String: DailySummary] {
        let start = calendar.startOfDay(for: since)
        ingestFiles(windowStart: start)
        var groups: [String: [UsageRecord]] = [:]
        for r in records.values where r.timestamp >= start {
            groups[Fmt.dayString(r.timestamp, calendar: calendar), default: []].append(r)
        }
        return groups.mapValues { summarize($0, prices: prices) }.filter { $0.value.requests > 0 }
    }

    private func ingestFiles(windowStart start: Date) {
        if dayStart != start {
            reset()
            dayStart = start
        }
        let fm = FileManager.default
        for root in projectRoots {
            let projects = root.lastPathComponent == "projects" ? root : root.appendingPathComponent("projects")
            guard let en = fm.enumerator(at: projects,
                                         includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in en where url.pathExtension == "jsonl" {
                guard let rv = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey]),
                      rv.isRegularFile == true,
                      let mtime = rv.contentModificationDate, mtime >= start else { continue }
                readNewLines(url: url, size: UInt64(rv.fileSize ?? 0), dayStart: start)
            }
        }
    }

    // MARK: - Čítanie

    private func readNewLines(url: URL, size: UInt64, dayStart: Date) {
        let key = url.path
        var state = files[key] ?? FileState(offset: 0)
        if size < state.offset { state.offset = 0 } // súbor bol skrátený/prepísaný
        guard size > state.offset, let fh = try? FileHandle(forReadingFrom: url) else {
            files[key] = state
            return
        }
        defer { try? fh.close() }
        do {
            try fh.seek(toOffset: state.offset)
            guard let data = try fh.readToEnd(), !data.isEmpty else { return }
            // spracuj iba kompletné riadky; zvyšok prečítame nabudúce
            guard let lastNL = data.lastIndex(of: 0x0A) else { return }
            let complete = data[data.startIndex...lastNL]
            for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
                ingest(line: Data(line), dayStart: dayStart)
            }
            state.offset += UInt64(complete.count)
            files[key] = state
        } catch {
            files[key] = state
        }
    }

    private static let usageMarker = Data("\"usage\"".utf8)

    func ingest(line: Data, dayStart: Date) {
        guard line.range(of: Self.usageMarker) != nil,
              let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let msg = obj["message"] as? [String: Any],
              let usage = msg["usage"] as? [String: Any],
              let model = msg["model"] as? String, model != "<synthetic>",
              let tsString = obj["timestamp"] as? String,
              let ts = Self.parseDate(tsString), ts >= dayStart else { return }
        if (obj["isApiErrorMessage"] as? Bool) == true { return }

        var u = TokenUsage()
        u.input = Self.int(usage["input_tokens"])
        u.output = Self.int(usage["output_tokens"])
        u.cacheRead = Self.int(usage["cache_read_input_tokens"])
        let creationTotal = Self.int(usage["cache_creation_input_tokens"])
        if let cc = usage["cache_creation"] as? [String: Any] {
            u.cacheWrite5m = Self.int(cc["ephemeral_5m_input_tokens"])
            u.cacheWrite1h = Self.int(cc["ephemeral_1h_input_tokens"])
            let rest = creationTotal - u.cacheWrite5m - u.cacheWrite1h
            if rest > 0 { u.cacheWrite5m += rest }
        } else {
            u.cacheWrite5m = creationTotal
        }
        let speed = (usage["speed"] as? String) ?? (obj["speed"] as? String)
        let rec = UsageRecord(model: model, timestamp: ts, usage: u, fast: speed == "fast", cwd: obj["cwd"] as? String)

        // Claude Code zapisuje jednu odpoveď do viacerých riadkov (po content blokoch) s rovnakým usage.
        let msgId = msg["id"] as? String
        let reqId = obj["requestId"] as? String
        let dedupKey: String
        if let m = msgId, let r = reqId { dedupKey = r + ":" + m }
        else if let m = msgId { dedupKey = "m:" + m }
        else if let uuid = obj["uuid"] as? String { dedupKey = "u:" + uuid }
        else { dedupKey = "x:" + String(line.hashValue) }

        if let prev = records[dedupKey], prev.usage.output >= rec.usage.output { return }
        records[dedupKey] = rec
    }

    private func summarize<S: Sequence>(_ recs: S, prices: PriceTable) -> DailySummary where S.Element == UsageRecord {
        var byModel: [String: ModelSummary] = [:]
        var unpriced = Set<String>()
        var total = TokenUsage()
        var usd = 0.0
        var count = 0
        for r in recs {
            if let cwd = r.cwd, excludedPathPrefixes.contains(where: { !$0.isEmpty && cwd.hasPrefix($0) }) { continue }
            count += 1
            total = total + r.usage
            let key = PriceTable.normalize(r.model)
            var ms = byModel[key] ?? ModelSummary(model: key, usd: 0, tokens: TokenUsage(), requests: 0)
            ms.tokens = ms.tokens + r.usage
            ms.requests += 1
            if let rule = prices.rule(for: r.model) {
                let c = rule.costUSD(r.usage, fast: r.fast)
                ms.usd += c
                usd += c
            } else {
                unpriced.insert(key)
            }
            byModel[key] = ms
        }
        return DailySummary(usd: usd, tokens: total, requests: count,
                            byModel: byModel.values.sorted { $0.usd > $1.usd },
                            unpricedModels: unpriced.sorted())
    }

    // MARK: - Pomocné

    private static func int(_ v: Any?) -> Int {
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d) }
        if let n = v as? NSNumber { return n.intValue }
        return 0
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parseDate(_ s: String) -> Date? {
        if let d = isoFrac.date(from: s) ?? iso.date(from: s) { return d }
        // mikrosekundy (".123456") niektoré verzie formattera nezvládnu -> zahodiť zlomky sekúnd
        if let dot = s.firstIndex(of: ".") {
            var end = s.index(after: dot)
            while end < s.endIndex, s[end].isNumber { end = s.index(after: end) }
            return iso.date(from: String(s[..<dot]) + String(s[end...]))
        }
        return nil
    }
}
