import XCTest
@testable import CostCore

final class PricingTests: XCTestCase {
    let t = PriceTable.builtIn

    func testRuleMatching() {
        XCTAssertEqual(t.rule(for: "claude-opus-5-5")?.prefix, "claude-opus-5-5")
        XCTAssertEqual(t.rule(for: "claude-opus-5-5-20260922")?.prefix, "claude-opus-5-5")
        XCTAssertEqual(t.rule(for: "claude-opus-5-20260724")?.prefix, "claude-opus-5")
        XCTAssertEqual(t.rule(for: "claude-opus-5")?.prefix, "claude-opus-5")
        XCTAssertEqual(t.rule(for: "claude-sonnet-4-5-20250929")?.prefix, "claude-sonnet-4-5")
        XCTAssertEqual(t.rule(for: "claude-haiku-4-5-20251001")?.prefix, "claude-haiku-4-5")
        XCTAssertEqual(t.rule(for: "claude-opus-4-1-20250805")?.prefix, "claude-opus-4-1")
        XCTAssertEqual(t.rule(for: "claude-opus-4-20250514")?.prefix, "claude-opus-4")
        XCTAssertEqual(t.rule(for: "claude-fable-5-2")?.prefix, "claude-fable-5-2")
        XCTAssertEqual(t.rule(for: "claude-opus-5-5[1m]")?.prefix, "claude-opus-5-5")
        XCTAssertEqual(t.rule(for: "us.anthropic.claude-sonnet-5-5-v1:0")?.prefix, "claude-sonnet-5-5")
        // neznáma minor verzia sa nesmie potichu naceniť ako staršia
        XCTAssertNil(t.rule(for: "claude-opus-5-7"))
        XCTAssertNil(t.rule(for: "gpt-5"))
    }

    func testOpus55Cost() {
        let r = t.rule(for: "claude-opus-5-5")!
        let u = TokenUsage(input: 1_000_000, output: 1_000_000, cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000, cacheRead: 1_000_000)
        let all: Double = 37.20 // 4 + 20 + 5 + 8 + 0.20
        XCTAssertEqual(r.costUSD(u), all, accuracy: 1e-9)
        XCTAssertEqual(r.costUSD(u, fast: true), 2 * all, accuracy: 1e-9)
    }

    func testOpus56AndSonnet56Cost() {
        let u = TokenUsage(input: 1_000_000, output: 1_000_000, cacheWrite5m: 1_000_000, cacheWrite1h: 1_000_000, cacheRead: 1_000_000)
        let opus = t.rule(for: "claude-opus-5-6[1m]")!
        XCTAssertEqual(opus.prefix, "claude-opus-5-6")
        XCTAssertEqual(opus.costUSD(u), 37.20, accuracy: 1e-9)             // 4 + 20 + 5 + 8 + 0.20
        XCTAssertEqual(opus.costUSD(u, fast: true), 74.40, accuracy: 1e-9)
        let sonnet = t.rule(for: "claude-sonnet-5-6")!
        XCTAssertEqual(sonnet.prefix, "claude-sonnet-5-6")
        XCTAssertEqual(sonnet.costUSD(u), 18.60, accuracy: 1e-9)           // 2 + 10 + 2.5 + 4 + 0.10
    }

    func testHaiku55LongPrompt() {
        let r = t.rule(for: "claude-haiku-5-5")!
        let short = TokenUsage(input: 50_000, output: 1_000_000, cacheRead: 50_000)          // = 100 000, nie nad prahom
        let shortExpected: Double = 0.005 + 0.5 + 0.0005 // input 0,05M×0,10 + output 1M×0,50 + read 0,05M×0,01
        XCTAssertEqual(r.costUSD(short), shortExpected, accuracy: 1e-9)
        let long = TokenUsage(input: 50_001, output: 1_000_000, cacheRead: 50_000)
        let longExpected: Double = 0.0250005 + 2.5 + 0.0025 // input 0,050001M×0,50 + output 1M×2,50 + read 0,05M×0,05
        XCTAssertEqual(r.costUSD(long), longExpected, accuracy: 1e-9)
    }

    func testOverrideFallback() {
        XCTAssertEqual(PriceTable.load(overrideURL: URL(fileURLWithPath: "/nonexistent.json")).source, t.source)
    }
}

final class PricePageTests: XCTestCase {
    /// Výrez z platform.claude.com/docs/en/about-claude/pricing.md (28. 12. 2026) + vymyslený Opus 6.
    static let page = """
    ## Model pricing

    | Model | Base input tokens | 5m cache writes | 1h cache writes | Cache hits and refreshes | Output tokens |
    | :---- | :---- | :---- | :---- | :---- | :---- |
    | Claude Opus 6 | $6 / MTok | $7.50 / MTok | $12 / MTok | $0.30 / MTok<sup>2</sup> | $30 / MTok |
    | Claude Mythos 5.2 ([limited availability](https://support.claude.com/articles/14604842)) | $8 / MTok | $10 / MTok | $16 / MTok | $0.20 / MTok<sup>1</sup> | $40 / MTok |
    | Claude Opus 5.6 | $4 / MTok | $5 / MTok | $8 / MTok | $0.20 / MTok<sup>2</sup> | $20 / MTok |
    | Claude Opus 4.1 ([retired, except on Claude Models on Google Cloud (Google managed) and Bedrock](https://platform.claude.com/x)) | $15 / MTok | $18.75 / MTok | $30 / MTok | $1.50 / MTok | $75 / MTok |
    | Claude Sonnet 5 | $2 / MTok<sup>3</sup> | $2.50 / MTok | $4 / MTok | $0.20 / MTok | $10 / MTok<sup>3</sup> |
    | Claude Haiku 5.5 (for prompts up to 100,000 tokens) | $0.10 / MTok | $0.125 / MTok | $0.20 / MTok | $0.01 / MTok | $0.50 / MTok |
    | Claude Haiku 5.5 (for prompts over 100,000 tokens) | $0.50 / MTok | $0.625 / MTok | $1 / MTok | $0.05 / MTok | $2.50 / MTok |

    ### Fast mode pricing

    | Model | Input | Output |
    | ----- | ----- | ----- |
    | Claude Opus 5.6 | $8 USD / MTok | $40 USD / MTok |

    ### Batch processing

    | Model | Batch input | Batch output |
    | :---- | :---- | :---- |
    | Claude Opus 5.6 | $2 / MTok | $10 / MTok |
    """

    func testParse() throws {
        let t = try PricePage.parse(Self.page)
        XCTAssertEqual(t.rules.map(\.prefix), ["claude-opus-6", "claude-mythos-5-2", "claude-opus-5-6", "claude-opus-4-1",
                                               "claude-sonnet-5", "claude-haiku-5-5"])
        for prefix in ["claude-opus-5-6", "claude-opus-4-1", "claude-sonnet-5", "claude-haiku-5-5"] {
            XCTAssertEqual(t.rules.first { $0.prefix == prefix }, PriceTable.builtIn.rules.first { $0.prefix == prefix })
        }
        XCTAssertNil(t.rule(for: "claude-opus-6")?.fastMultiplier)
    }

    func testMergeWithBuiltIn() throws {
        let t = PriceTable.load(overrideURL: nil, online: try PricePage.parse(Self.page))
        XCTAssertEqual(t.rule(for: "claude-opus-6")?.price.output, 30)          // nový model bez buildu
        XCTAssertEqual(t.rule(for: "claude-sonnet-4-6")?.price.output, 15)      // na stránke nie je -> vstavaný
        XCTAssertEqual(Set(t.rules.map(\.prefix)).count, t.rules.count)
    }

    func testRejectsUnusableRowsAndPages() throws {
        // nečitateľná, nezmyselná a podmienená cena sa neprevezmú
        for bad in ["| Claude Opus 6 | Contact sales | $7.50 / MTok | $12 / MTok | $0.30 / MTok | $30 / MTok |",
                    "| Claude Opus 6 | $6 / MTok | $7.50 / MTok | $12 / MTok | $30 / MTok | $0.30 / MTok |",
                    "| Claude Opus 6 (through January 31) | $6 / MTok | $7.50 / MTok | $12 / MTok | $0.30 / MTok | $30 / MTok |"] {
            let lines = Self.page.components(separatedBy: "\n").map { $0.hasPrefix("| Claude Opus 6 |") ? bad : $0 }
            XCTAssertNil(try PricePage.parse(lines.joined(separator: "\n")).rule(for: "claude-opus-6"), bad)
        }
        XCTAssertThrowsError(try PricePage.parse("<html>nič</html>"))
        XCTAssertThrowsError(try PricePage.parse(Self.page.replacingOccurrences(of: "Base input tokens", with: "Tokens")))
    }

    func testStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("prices-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try OnlinePrices(fetchedAt: Date(), table: try PricePage.parse(Self.page)).write(to: dir)
        XCTAssertEqual(OnlinePrices.read(from: dir)?.table.rules, try PricePage.parse(Self.page).rules)
    }

    func testDaysToReprice() {
        var h = History()
        for (day, model) in [("2026-12-22", "claude-opus-5-6"), ("2026-12-23", "claude-opus-9")] {
            h.merge(day: day, summary: DailySummary(usd: 0, tokens: TokenUsage(output: 1), requests: 1, byModel: [],
                                                    unpricedModels: [model]), usdPerEUR: 1.1)
        }
        XCTAssertEqual(h.daysToReprice(with: .builtIn), ["2026-12-22"])
    }
}

final class ScannerTests: XCTestCase {
    var dir: URL!
    var cal = Calendar(identifier: .gregorian)

    override func setUpWithError() throws {
        cal.timeZone = TimeZone(identifier: "Europe/Bratislava")!
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("cc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("projects/-Users-miso-Developer-x"),
                                                withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func line(ts: String, model: String = "claude-opus-5-5", msg: String, req: String, input: Int = 10, output: Int,
              c5: Int = 0, c1: Int = 0, read: Int = 0, cwd: String = "/Users/miso/Developer/x", speed: String? = nil) -> String {
        let speedJSON = speed.map { ",\"speed\":\"\($0)\"" } ?? ""
        return """
        {"type":"assistant","timestamp":"\(ts)","requestId":"\(req)","cwd":"\(cwd)","uuid":"\(UUID().uuidString)","message":{"id":"\(msg)","model":"\(model)","role":"assistant","content":[{"type":"text","text":"ahoj"}],"usage":{"input_tokens":\(input),"output_tokens":\(output),"cache_creation_input_tokens":\(c5 + c1),"cache_read_input_tokens":\(read),"cache_creation":{"ephemeral_5m_input_tokens":\(c5),"ephemeral_1h_input_tokens":\(c1)}\(speedJSON)}}}
        """
    }

    func write(_ lines: [String], name: String = "s.jsonl", append: Bool = false) throws {
        let url = dir.appendingPathComponent("projects/-Users-miso-Developer-x/\(name)")
        let text = lines.joined(separator: "\n") + "\n"
        if append, let fh = try? FileHandle(forWritingTo: url) {
            fh.seekToEndOfFile()
            fh.write(Data(text.utf8))
            fh.closeFile()
        } else {
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func testDedupeTodayAndIncremental() throws {
        // 1. 12. 2026 10:00 v Bratislave = 09:00Z
        let now = ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")!
        try write([
            line(ts: "2026-11-30T22:59:00.000Z", msg: "old", req: "r0", output: 1_000_000), // 23:59 včera lokálne
            line(ts: "2026-11-30T23:01:00.000Z", msg: "m1", req: "r1", output: 100),        // 00:01 dnes
            line(ts: "2026-11-30T23:01:01.000Z", msg: "m1", req: "r1", output: 1_000),      // ten istý request, ďalší blok
            line(ts: "2026-12-01T08:00:00.000Z", msg: "m2", req: "r2", input: 0, output: 0, c1: 1_000_000),
            "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":\"usage\"}}",
            line(ts: "2026-12-01T08:00:00.000Z", model: "<synthetic>", msg: "m3", req: "r3", output: 999_999),
        ])
        let s = LogScanner(projectRoots: [dir], calendar: cal)
        var sum = s.scan(now: now, prices: .builtIn)
        XCTAssertEqual(sum.requests, 2)
        XCTAssertEqual(sum.tokens.output, 1_000)
        XCTAssertEqual(sum.tokens.cacheWrite1h, 1_000_000)
        let firstExpected: Double = 0.02004 + 8 // (10×4 + 1000×20)/1M + 1M×8 (1h cache write)
        XCTAssertEqual(sum.usd, firstExpected, accuracy: 1e-9)

        // pripíšeme neúplný riadok – nesmie sa započítať, kým nie je dokončený
        let url = dir.appendingPathComponent("projects/-Users-miso-Developer-x/s.jsonl")
        let partial = line(ts: "2026-12-01T08:30:00.000Z", msg: "m4", req: "r4", input: 0, output: 1_000_000)
        let fh = try FileHandle(forWritingTo: url)
        fh.seekToEndOfFile()
        fh.write(Data(partial.prefix(60).utf8))
        sum = s.scan(now: now, prices: .builtIn)
        XCTAssertEqual(sum.requests, 2)
        fh.write(Data((partial.dropFirst(60) + "\n").utf8))
        fh.closeFile()
        sum = s.scan(now: now, prices: .builtIn)
        XCTAssertEqual(sum.requests, 3)
        XCTAssertEqual(sum.usd, firstExpected + 20, accuracy: 1e-9)
    }

    func testExcludeAndUnpricedAndFast() throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")!
        try write([
            line(ts: "2026-12-01T07:00:00Z", msg: "a", req: "a", input: 0, output: 1_000_000, cwd: "/Users/miso/Private/blog"),
            line(ts: "2026-12-01T07:00:00Z", model: "claude-opus-9", msg: "b", req: "b", input: 0, output: 5),
            line(ts: "2026-12-01T07:00:00Z", msg: "c", req: "c", input: 0, output: 1_000_000, speed: "fast"),
        ])
        let s = LogScanner(projectRoots: [dir], excludedPathPrefixes: ["/Users/miso/Private"], calendar: cal)
        let sum = s.scan(now: now, prices: .builtIn)
        XCTAssertEqual(sum.requests, 2)
        XCTAssertEqual(sum.unpricedModels, ["claude-opus-9"])
        XCTAssertEqual(sum.usd, 40, accuracy: 1e-9)
    }

    func testDayRolloverResets() throws {
        try write([line(ts: "2026-12-01T07:00:00Z", msg: "a", req: "a", input: 0, output: 1_000_000)])
        let s = LogScanner(projectRoots: [dir], calendar: cal)
        XCTAssertEqual(s.scan(now: ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")!, prices: .builtIn).requests, 1)
        XCTAssertEqual(s.scan(now: ISO8601DateFormatter().date(from: "2026-12-02T09:00:00Z")!, prices: .builtIn).requests, 0)
    }
}

final class ParsingTests: XCTestCase {
    func testECB() {
        let xml = """
        <gesmes:Envelope><Cube><Cube time='2026-11-30'><Cube currency='USD' rate='1.1523'/><Cube currency='JPY' rate='170.1'/></Cube></Cube></gesmes:Envelope>
        """
        let r = ECB.parse(xml)
        XCTAssertEqual(r?.usdPerEUR, 1.1523)
        XCTAssertEqual(r?.date, "2026-11-30")
        XCTAssertEqual(r!.eur(fromUSD: 11.523), 10, accuracy: 1e-9)
        XCTAssertNil(ECB.parse("<x/>"))
    }

    func testLimits() throws {
        let json = """
        {"five_hour":{"utilization":34.0,"resets_at":"2026-12-01T12:00:00.123456+00:00"},
         "seven_day":{"utilization":61,"resets_at":"2026-12-04T08:00:00Z"},
         "seven_day_opus":null,"seven_day_sonnet":{"utilization":5,"resets_at":null},"extra_usage":null}
        """
        let l = try ClaudeAIClient.parseLimits(Data(json.utf8))
        XCTAssertEqual(l.fiveHour?.utilization, 34)
        XCTAssertEqual(l.sevenDay?.utilization, 61)
        XCTAssertNotNil(l.sevenDay?.resetsAt)
        XCTAssertEqual(l.otherWeekly.keys.sorted(), ["seven_day_sonnet"])
        XCTAssertThrowsError(try ClaudeAIClient.parseLimits(Data("{}".utf8)))
    }

    func testNativeMessaging() throws {
        let json = Data(#"{"sessionKey":"sk-ant-sid01-abc_DEF"}"#.utf8)
        let pipe = Pipe()
        try pipe.fileHandleForWriting.write(contentsOf: NativeMessaging.frame(json))
        try pipe.fileHandleForWriting.close()
        XCTAssertEqual(NativeMessaging.frame(json).prefix(4), Data([UInt8(json.count), 0, 0, 0]))
        XCTAssertEqual(NativeMessaging.readMessage(from: pipe.fileHandleForReading), json)
        XCTAssertNil(NativeMessaging.readMessage(from: pipe.fileHandleForReading)) // koniec vstupu
        XCTAssertEqual(NativeMessaging.sessionKey(fromMessage: json), "sk-ant-sid01-abc_DEF")
        for bad in [#"{"sessionKey":""}"#, #"{"sessionKey":"a; b=c"}"#, #"{"sessionKey":"a\r\nX: y"}"#, #"{"sessionKey":1}"#, "[]", "x"] {
            XCTAssertNil(NativeMessaging.sessionKey(fromMessage: Data(bad.utf8)), bad)
        }
        let big = Pipe()
        try big.fileHandleForWriting.write(contentsOf: Data([0xFF, 0xFF, 0xFF, 0x7F]))
        try big.fileHandleForWriting.close()
        XCTAssertNil(NativeMessaging.readMessage(from: big.fileHandleForReading))
    }

    func testOrgs() throws {
        let json = #"[{"uuid":"a-1","name":"bart.sk","capabilities":["chat","raven"]},{"name":"x"}]"#
        let o = try ClaudeAIClient.parseOrganizations(Data(json.utf8))
        XCTAssertEqual(o.map(\.name), ["bart.sk"])
    }

    func testFormatting() {
        XCTAssertEqual(Fmt.modelName("claude-opus-5-5"), "Opus 5.5")
        XCTAssertEqual(Fmt.modelName("claude-haiku-4-5-20251001"), "Haiku 4.5")
        XCTAssertEqual(Fmt.modelName("claude-opus-4-20250514"), "Opus 4")
    }

    func testSnapshotRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snap-\(UUID().uuidString)")
        try Snapshot.placeholder.write(to: dir)
        let back = Snapshot.read(from: dir)
        XCTAssertEqual(back?.claudeCode, Snapshot.placeholder.claudeCode)
        try? FileManager.default.removeItem(at: dir)
    }
}

final class HistoryTests: XCTestCase {
    var cal = Calendar(identifier: .gregorian)

    override func setUp() { cal.timeZone = TimeZone(identifier: "Europe/Bratislava")! }

    func summary(usd: Double, output: Int) -> DailySummary {
        DailySummary(usd: usd, tokens: TokenUsage(output: output), requests: 1, byModel: [], unpricedModels: [])
    }

    func testScanByDay() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hist-\(UUID().uuidString)")
        let proj = dir.appendingPathComponent("projects/-p")
        try FileManager.default.createDirectory(at: proj, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func l(_ ts: String, _ id: String) -> String {
            #"{"timestamp":"\#(ts)","requestId":"\#(id)","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":0,"output_tokens":1000000}}}"#
        }
        let text = [l("2026-11-29T10:00:00Z", "a"), l("2026-11-30T22:30:00Z", "b"), l("2026-11-30T23:30:00Z", "c"),
                    l("2026-12-01T08:00:00Z", "d")].joined(separator: "\n") + "\n"
        try text.write(to: proj.appendingPathComponent("s.jsonl"), atomically: true, encoding: .utf8)
        let s = LogScanner(projectRoots: [dir], calendar: cal)
        let since = ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!
        let byDay = s.scanByDay(since: since, prices: .builtIn)
        // 22:30Z 30. 11. = 23:30 lokálne 30. 11.; 23:30Z = 00:30 lokálne 1. 12.
        XCTAssertEqual(byDay.keys.sorted(), ["2026-11-29", "2026-11-30", "2026-12-01"])
        XCTAssertEqual(byDay["2026-12-01"]?.requests, 2)
        XCTAssertEqual(byDay["2026-12-01"]?.usd ?? 0, 40, accuracy: 1e-9)
    }

    func testMergeDoesNotShrinkUnlessOverwrite() {
        var h = History()
        h.merge(day: "2026-11-10", summary: summary(usd: 10, output: 1000), usdPerEUR: 1.1)
        h.merge(day: "2026-11-10", summary: summary(usd: 4, output: 400), usdPerEUR: nil)
        XCTAssertEqual(h.days["2026-11-10"]?.summary.usd, 10)
        h.merge(day: "2026-11-10", summary: summary(usd: 12, output: 1200), usdPerEUR: nil)
        XCTAssertEqual(h.days["2026-11-10"]?.summary.usd, 12)
        XCTAssertEqual(h.days["2026-11-10"]?.usdPerEUR, 1.1) // kurz zostáva
        h.merge(day: "2026-11-10", summary: summary(usd: 3, output: 300), usdPerEUR: nil, overwrite: true)
        XCTAssertEqual(h.days["2026-11-10"]?.summary.usd, 3)
    }

    func testReplaceAndMonths() {
        var h = History()
        h.merge(day: "2026-10-05", summary: summary(usd: 22, output: 1), usdPerEUR: 1.1)
        h.merge(day: "2026-11-20", summary: summary(usd: 11, output: 1), usdPerEUR: 1.1)
        h.merge(day: "2026-11-21", summary: summary(usd: 5, output: 1), usdPerEUR: nil)
        h.merge(day: "2026-12-01", summary: summary(usd: 1, output: 1), usdPerEUR: 1.0)
        // prepočet: najstarší deň v logoch je 20. 11. (len navýšiť), 21. 11. už nemá záznamy, dnešok sa nechá
        h.merge(day: "2026-10-31", summary: summary(usd: 7, output: 1), usdPerEUR: 1.1)
        h.replace(with: ["2026-11-20": summary(usd: 1, output: 0), "2026-11-25": summary(usd: 2.2, output: 1)],
                  rates: { _ in 1.1 }, keep: ["2026-12-01"])
        XCTAssertNil(h.days["2026-11-21"])
        XCTAssertEqual(h.days["2026-11-20"]?.summary.usd, 11) // hraničný deň sa neznížil
        XCTAssertNotNil(h.days["2026-10-31"])                  // staršie ako logy – nezmenené
        h.replace(with: [:], rates: { _ in nil })
        XCTAssertEqual(h.days.count, 5)                         // bez logov sa nič nemaže
        XCTAssertNotNil(h.days["2026-12-01"])
        let m = h.months(fallbackUSDPerEUR: nil)
        XCTAssertEqual(m.map(\.month), ["2026-12", "2026-11", "2026-10"])
        XCTAssertEqual(m[1].usd, 13.2, accuracy: 1e-9) // 11 + 2,2
        XCTAssertEqual(m[1].eur ?? 0, 12, accuracy: 1e-9)
        XCTAssertEqual(m[1].activeDays, 2)
        XCTAssertEqual(h.days(inMonth: "2026-11").map(\.day), ["2026-11-25", "2026-11-20"])
    }

    func testMonthEurMissing() {
        var h = History()
        h.merge(day: "2026-11-20", summary: summary(usd: 11, output: 1), usdPerEUR: nil)
        XCTAssertNil(h.months(fallbackUSDPerEUR: nil).first?.eur)
        XCTAssertEqual(h.months(fallbackUSDPerEUR: 1.1).first?.eur ?? 0, 10, accuracy: 1e-9)
    }

    func testECBHistory() {
        let xml = """
        <Cube><Cube time="2026-11-30"><Cube currency="USD" rate="1.15"/></Cube><Cube time="2026-11-27"><Cube currency="JPY" rate="170"/><Cube currency="USD" rate="1.12"/></Cube></Cube>
        """
        let m = ECB.parseHistory(xml)
        XCTAssertEqual(m, ["2026-11-30": 1.15, "2026-11-27": 1.12])
        XCTAssertEqual(ECB.rate(for: "2026-11-29", in: m), 1.12) // víkend -> piatok
        XCTAssertEqual(ECB.rate(for: "2026-12-01", in: m), 1.15)
        XCTAssertNil(ECB.rate(for: "2026-11-01", in: m))
    }

    func testRelativeLabels() {
        let now = ISO8601DateFormatter().date(from: "2026-12-01T09:00:00Z")!
        XCTAssertEqual(Fmt.relativeDay("2026-12-01", now: now, calendar: cal), "Dnes")
        XCTAssertEqual(Fmt.relativeDay("2026-11-30", now: now, calendar: cal), "Včera")
        XCTAssertNil(Fmt.relativeDay("2026-11-29", now: now, calendar: cal))
        XCTAssertEqual(Fmt.relativeMonth("2026-12", now: now, calendar: cal), "tento mesiac")
        XCTAssertEqual(Fmt.relativeMonth("2026-11", now: now, calendar: cal), "minulý mesiac")
        XCTAssertEqual(Fmt.relativeMonth("2026-09", now: now, calendar: cal), "pred 3 mesiacmi")
        XCTAssertEqual(Fmt.relativeMonth("2025-12", now: now, calendar: cal), "pred 12 mesiacmi")
    }
}
