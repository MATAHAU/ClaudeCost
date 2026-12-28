import Foundation
import SwiftUI
import WidgetKit
import ServiceManagement
import CostCore

/// Počíta dnešnú spotrebu, sťahuje kurz a limity, zapisuje snapshot pre widget.
@MainActor
final class Engine: ObservableObject {
    // MARK: Stav pre UI
    @Published private(set) var snapshot: Snapshot?
    @Published private(set) var lastError: String?
    /// Cookie chýba alebo ju claude.ai odmietlo.
    @Published private(set) var needsLogin = false
    @Published private(set) var organizations: [ClaudeOrg] = []
    @Published var hasSessionKey: Bool = Keychain.load() != nil
    /// Denné súčty – appka si ich drží sama, lebo Claude Code maže logy staršie ako ~30 dní.
    @Published private(set) var history = History()
    @Published private(set) var historyBusy = false
    /// Cenník stiahnutý z oficiálnej stránky; nil, kým sa prvýkrát nestiahol.
    @Published private(set) var onlinePrices: OnlinePrices?
    @Published private(set) var pricesError: String?
    @Published private(set) var pricesBusy = false

    // MARK: Nastavenia (bez tajomstiev)
    @AppStorage("orgUUID") var orgUUID: String = ""
    @AppStorage("orgName") var orgName: String = ""
    /// Prefixy ciest projektov (cwd), ktoré sa nemajú rátať – napr. súkromné projekty. Jeden na riadok.
    @AppStorage("excludedPaths") var excludedPaths: String = ""
    /// Ďalšie config priečinky Claude Code (napr. ~/.claude-bart). Jeden na riadok.
    @AppStorage("extraConfigDirs") var extraConfigDirs: String = ""
    /// Sťahovať cenník automaticky (raz denne a keď sa objaví model bez ceny).
    @AppStorage("autoPrices") var autoPrices: Bool = true
    @AppStorage("fxCache") private var fxCache: Data = Data()

    private let scanQueue = DispatchQueue(label: "sk.bart.claudecost.scan", qos: .utility)
    private let scanner = LogScanner(projectRoots: [])
    private var limits: AccountLimits?
    private var limitsError: String?
    private var fx: FXRate?
    private var timers: [Timer] = []
    private var lastWidgetPayload: String = ""
    private var liveDay: String = ""
    private var pricesAttemptedAt: Date?

    /// ~/Library/Application Support/ClaudeCost – snapshot.json pre widget aj voliteľný pricing.json
    static var appSupport: URL { Snapshot.sharedDirectory }
    static var sharedDir: URL { Snapshot.sharedDirectory }

    init() {
        fx = try? JSONDecoder.iso.decode(FXRate.self, from: fxCache)
        snapshot = Snapshot.read(from: Self.sharedDir)
        history = History.read(from: Self.appSupport) ?? History()
        onlinePrices = OnlinePrices.read(from: Self.appSupport)
        start()
    }

    var menuTitle: String {
        guard let s = snapshot else { return "Claude –" }
        if let e = s.eur { return Fmt.money(e, currency: "EUR") }
        return Fmt.money(s.claudeCode.usd, currency: "USD")
    }

    func start() {
        timers.forEach { $0.invalidate() }
        let scanT = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshClaudeCode() }
        }
        let limitsT = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshLimits() }
        }
        let fxT = Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshFX(force: false)
                await self?.refreshPrices(force: false)
            }
        }
        timers = [scanT, limitsT, fxT]
        DistributedNotificationCenter.default().addObserver(
            forName: BrowserBridge.sessionKeyChanged, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                Keychain.invalidateCache()
                await self?.sessionKeyChanged()
            }
        }
        // po presune alebo aktualizácii appky obnoví cestu a súbory rozšírenia
        if BrowserBridge.isPrepared { try? BrowserBridge.prepare() }
        Task {
            await refreshAll()
            await backfillHistory(rebuild: false)
            await repriceHistory()
        }
    }

    func refreshAll() async {
        await refreshFX(force: false)
        await refreshLimits()
        await refreshPrices(force: false)
        await refreshClaudeCode()
    }

    // MARK: Claude Code

    private func configDirs() -> [URL] {
        let extra = extraConfigDirs.split(whereSeparator: \.isNewline)
            .map { ($0 as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0) }
        var seen = Set<String>()
        return (LogScanner.defaultConfigDirs() + extra).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private func excludedList() -> [String] {
        excludedPaths.split(whereSeparator: \.isNewline)
            .map { ($0 as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static var customPricesURL: URL { appSupport.appendingPathComponent("pricing.json") }
    var hasCustomPrices: Bool { FileManager.default.fileExists(atPath: Self.customPricesURL.path) }

    private func loadPrices() -> PriceTable {
        PriceTable.load(overrideURL: Self.customPricesURL, online: onlinePrices?.table)
    }

    // MARK: Cenník

    /// Stiahne cenník z oficiálnej stránky. Pri chybe ostáva posledný platný.
    func refreshPrices(force: Bool) async {
        guard !pricesBusy else { return }
        if !force {
            guard autoPrices else { return }
            if let p = onlinePrices, Date().timeIntervalSince(p.fetchedAt) < 24 * 3600,
               snapshot?.claudeCode.unpricedModels.isEmpty ?? true { return }
            // najviac raz za hodinu, aj keď model na stránke ešte nie je alebo sťahovanie zlyháva
            if let t = pricesAttemptedAt, Date().timeIntervalSince(t) < 3600 { return }
        }
        pricesBusy = true
        pricesAttemptedAt = Date()
        do {
            let p = try await PricePage.fetch()
            onlinePrices = p
            try p.write(to: Self.appSupport)
            pricesError = nil
        } catch {
            pricesError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        pricesBusy = false
        await refreshClaudeCode()
        await repriceHistory()
    }

    /// Doplní cenu dňom, v ktorých bol model bez ceny a cenník ho už pozná. Ostatné dni sa nemenia,
    /// takže neskoršia zmena cien neprepíše históriu.
    private func repriceHistory() async {
        guard !historyBusy else { return }
        let prices = loadPrices()
        let today = Fmt.dayString(Date())
        let days = history.daysToReprice(with: prices).subtracting([today])
        guard let first = days.min(), let since = Fmt.date(fromDay: first) else { return }
        historyBusy = true
        defer { historyBusy = false }
        let roots = configDirs()
        let excluded = excludedList()
        let results: [String: DailySummary] = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let s = LogScanner(projectRoots: roots, excludedPathPrefixes: excluded)
                cont.resume(returning: s.scanByDay(since: since, prices: prices))
            }
        }
        for d in days {
            if let s = results[d] { history.merge(day: d, summary: s, usdPerEUR: nil) }
        }
        saveHistory()
        if let s = snapshot { publish(summary: s.claudeCode, priceSource: s.priceSource) }
    }

    func refreshClaudeCode() async {
        let roots = configDirs()
        let excluded = excludedList()
        let prices = loadPrices()
        let scanner = self.scanner
        let summary: DailySummary = await withCheckedContinuation { cont in
            scanQueue.async {
                if scanner.projectRoots != roots || scanner.excludedPathPrefixes != excluded {
                    scanner.projectRoots = roots
                    scanner.excludedPathPrefixes = excluded
                    scanner.reset()
                }
                cont.resume(returning: scanner.scan(prices: prices))
            }
        }
        let today = Fmt.dayString(Date())
        if !liveDay.isEmpty && liveDay != today {
            // nový deň: dopočítať včerajšok z logov (posledné minúty pred polnocou)
            Task { await backfillHistory(rebuild: false) }
        }
        liveDay = today
        if summary.requests > 0 || history.days[today] != nil {
            history.merge(day: today, summary: summary, usdPerEUR: fx?.usdPerEUR, overwrite: true)
            saveHistory()
        }
        publish(summary: summary, priceSource: prices.source)
        if !summary.unpricedModels.isEmpty { Task { await refreshPrices(force: false) } }
    }

    // MARK: História

    /// Dopočíta denné súčty z logov. Bez `rebuild` len doplní/navýši dni od posledného záznamu
    /// (pri prvom spustení posledných 45 dní). S `rebuild` prepočíta posledných 45 dní nanovo –
    /// napr. po zmene vylúčených ciest.
    func backfillHistory(rebuild: Bool) async {
        guard !historyBusy else { return }
        historyBusy = true
        defer { historyBusy = false }

        let cal = Calendar.current
        let now = Date()
        let today = Fmt.dayString(now)
        var days = 45
        if !rebuild, let last = history.days.keys.filter({ $0 < today }).max(), let d = Fmt.date(fromDay: last) {
            let diff = cal.dateComponents([.day], from: d, to: cal.startOfDay(for: now)).day ?? 45
            days = min(45, max(2, diff + 1))
        }
        let since = cal.date(byAdding: .day, value: -days, to: cal.startOfDay(for: now)) ?? now
        let roots = configDirs()
        let excluded = excludedList()
        let prices = loadPrices()
        let results: [String: DailySummary] = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let s = LogScanner(projectRoots: roots, excludedPathPrefixes: excluded)
                cont.resume(returning: s.scanByDay(since: since, prices: prices))
            }
        }
        let rates = (try? await ECB.fetchHistory()) ?? [:]
        let rateFor: (String) -> Double? = { ECB.rate(for: $0, in: rates) }
        if rebuild {
            history.replace(with: results, rates: rateFor, keep: [today])
        } else {
            for (d, s) in results where d != today {
                history.merge(day: d, summary: s, usdPerEUR: rateFor(d))
            }
        }
        saveHistory()
        if let s = snapshot { publish(summary: s.claudeCode, priceSource: s.priceSource) }
    }

    private func saveHistory() {
        do { try history.write(to: Self.appSupport) }
        catch { lastError = "Uloženie histórie zlyhalo: \(error.localizedDescription)" }
    }

    /// Kurz na prepočet dní, pri ktorých sa kurz neuložil.
    var fallbackUSDPerEUR: Double? { fx?.usdPerEUR }

    // MARK: Kurz ECB

    func refreshFX(force: Bool) async {
        if !force, let f = fx, Date().timeIntervalSince(f.fetchedAt) < 6 * 3600 { return }
        do {
            let r = try await ECB.fetch()
            fx = r
            fxCache = (try? JSONEncoder.iso.encode(r)) ?? Data()
        } catch {
            // ponecháme posledný známy kurz
        }
    }

    // MARK: Limity claude.ai

    func refreshLimits() async {
        guard let key = Keychain.load(), !key.isEmpty else {
            limits = nil
            limitsError = nil
            hasSessionKey = false
            needsLogin = true
            return
        }
        hasSessionKey = true
        do {
            let client = ClaudeAIClient(sessionKey: key)
            if orgUUID.isEmpty {
                if organizations.isEmpty { await loadOrganizations() }
                guard let best = bestOrg() else { throw ClaudeAIError.badResponse }
                orgUUID = best.uuid
                orgName = best.name
            }
            limits = try await client.limits(orgUUID: orgUUID)
            limitsError = nil
            needsLogin = false
        } catch {
            needsLogin = (error as? ClaudeAIError) == .unauthorized
            limitsError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        if let s = snapshot { publish(summary: s.claudeCode, priceSource: s.priceSource) }
    }

    func saveSessionKey(_ raw: String) async {
        var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.hasPrefix("sessionKey=") { v.removeFirst("sessionKey=".count) }
        guard !v.isEmpty else { return }
        Keychain.save(v)
        await sessionKeyChanged()
    }

    /// Načíta organizácie a limity s novou cookie. Ak v nej je doteraz vybraná organizácia, ostáva vybraná.
    private func sessionKeyChanged() async {
        hasSessionKey = true
        let previous = orgUUID
        orgUUID = ""
        await loadOrganizations()
        if let o = organizations.first(where: { $0.uuid == previous }) {
            orgUUID = o.uuid
            orgName = o.name
        }
        await refreshLimits()
    }

    func removeSessionKey() {
        Keychain.delete()
        hasSessionKey = false
        needsLogin = true
        orgUUID = ""
        orgName = ""
        organizations = []
        limits = nil
        limitsError = nil
        if let s = snapshot { publish(summary: s.claudeCode, priceSource: s.priceSource) }
    }

    /// Výsledok skúšobného načítania limitov pre každú organizáciu (uuid -> popis), aby sa dalo rozlíšiť,
    /// ktorá je Team predplatné (má limity) a ktorá napr. API/Console organizácia s rovnakým menom.
    @Published private(set) var orgProbe: [String: String] = [:]
    private var orgsWithLimits = Set<String>()

    func loadOrganizations() async {
        guard let key = Keychain.load() else { return }
        let client = ClaudeAIClient(sessionKey: key)
        do {
            let orgs = try await client.organizations()
            var probe: [String: String] = [:]
            var withLimits = Set<String>()
            for o in orgs {
                do {
                    let l = try await client.limits(orgUUID: o.uuid)
                    var parts: [String] = []
                    if let w = l.fiveHour { parts.append("5 h \(Int(w.utilization.rounded())) %") }
                    if let w = l.sevenDay { parts.append("týž. \(Int(w.utilization.rounded())) %") }
                    probe[o.uuid] = parts.isEmpty ? "limity bez údajov" : parts.joined(separator: " · ")
                    if l.fiveHour != nil || l.sevenDay != nil { withLimits.insert(o.uuid) }
                } catch {
                    probe[o.uuid] = "bez limitov"
                }
            }
            organizations = orgs
            orgProbe = probe
            orgsWithLimits = withLimits
            lastError = nil
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Prvá organizácia, ktorá má limity; prednosť má tá s capability "chat" (predplatné claude.ai).
    private func bestOrg() -> ClaudeOrg? {
        let withLimits = organizations.filter { orgsWithLimits.contains($0.uuid) }
        return withLimits.first(where: { $0.capabilities.contains("chat") }) ?? withLimits.first ?? organizations.first
    }

    /// Popis do výberu organizácie: meno, skrátené ID (rozlíši rovnaké mená), capabilities a výsledok skúšky.
    func orgLabel(_ o: ClaudeOrg) -> String {
        var s = "\(o.name) · \(o.uuid.prefix(8))"
        if !o.capabilities.isEmpty { s += " · \(o.capabilities.joined(separator: ", "))" }
        if let p = orgProbe[o.uuid] { s += " – \(p)" }
        return s
    }

    func selectOrg(_ uuid: String) {
        guard let o = organizations.first(where: { $0.uuid == uuid }) else { return }
        orgUUID = o.uuid
        orgName = o.name
        Task { await refreshLimits() }
    }

    // MARK: Spustenie pri prihlásení

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                lastError = "Spustenie pri prihlásení: \(error.localizedDescription)"
            }
            objectWillChange.send()
        }
    }

    // MARK: Zápis pre widget

    private func publish(summary: DailySummary, priceSource: String) {
        let now = Date()
        let snap = Snapshot(generatedAt: now, day: Fmt.dayString(now), claudeCode: summary, fx: fx,
                            limits: limits, limitsError: limitsError,
                            orgName: orgName.isEmpty ? nil : orgName, priceSource: priceSource,
                            history: history.summary(fallbackUSDPerEUR: fx?.usdPerEUR))
        snapshot = snap
        do {
            try snap.write(to: Self.sharedDir)
            lastError = nil
        } catch {
            lastError = "Zápis pre widget zlyhal: \(error.localizedDescription)"
        }
        // widget obnovujeme len pri viditeľnej zmene (WidgetKit má rozpočet na obnovy)
        let payload = [
            String(format: "%.2f", snap.eur ?? summary.usd),
            String(format: "%.0f", limits?.fiveHour?.utilization ?? -1),
            String(format: "%.0f", limits?.sevenDay?.utilization ?? -1),
            snap.day, limitsError ?? "",
            String(format: "%.0f", snap.history?.months.first?.usd ?? 0),
            String(snap.history?.days.count ?? 0),
        ].joined(separator: "|")
        if payload != lastWidgetPayload {
            lastWidgetPayload = payload
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}

extension JSONDecoder {
    static let iso: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

extension JSONEncoder {
    static let iso: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
}
