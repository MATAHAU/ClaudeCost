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
