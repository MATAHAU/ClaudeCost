import SwiftUI
import AppKit
import CostCore

@main
enum EntryPoint {
    @MainActor static func main() {
        // Chrome spúšťa tú istú binárku ako pomocný proces pre rozšírenie, vtedy sa appka neotvára
        if BrowserBridge.isHostLaunch(CommandLine.arguments) { BrowserBridge.runHost(CommandLine.arguments) }
        ClaudeCostApp.main()
    }
}

struct ClaudeCostApp: App {
    @StateObject private var engine = Engine()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(engine)
        } label: {
            Text(engine.menuTitle).monospacedDigit()
        }
        .menuBarExtraStyle(.window)
    }
}

/// Pomocné okná (Nastavenia, História) cez AppKit. SwiftUI `Settings`/`SettingsLink` v appke bez Docku
/// (LSUIElement) okno často neotvorí alebo ho nechá za ostatnými oknami.
@MainActor
final class AuxWindow {
    static let settings = AuxWindow(title: "ClaudeCost – Nastavenia", resizable: false)
    static let history = AuxWindow(title: "ClaudeCost – História", resizable: true)
    private static var all: [AuxWindow] { [settings, history] }

    let title: String
    let resizable: Bool
    private var window: NSWindow?
    private var closeObserver: NSObjectProtocol?

    init(title: String, resizable: Bool) {
        self.title = title
        self.resizable = resizable
    }

    func show<V: View>(_ content: @autoclosure () -> V) {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: content()))
            w.title = title
            w.styleMask = resizable ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
            // po zatvorení posledného okna sa appka vráti do režimu „len menu bar“ (bez ikony v Docku)
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    let othersVisible = AuxWindow.all.contains { $0 !== self && ($0.window?.isVisible ?? false) }
                    if !othersVisible { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
        // Appka bez Docku (accessory) nemôže na novších macOS prevziať popredie.
        // Kým je okno otvorené, prepneme ju na bežnú appku; počkáme, kým sa zavrie panel z menu baru.
        DispatchQueue.main.async { [weak self] in
            guard let w = self?.window else { return }
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
            w.makeKeyAndOrderFront(nil)
            w.orderFrontRegardless()
        }
    }
}

struct MenuView: View {
    @EnvironmentObject var engine: Engine

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let s = engine.snapshot {
                header(s)
                Divider()
                limits(s)
                Divider()
                models(s)
                if let h = s.history, !h.days.isEmpty {
                    Divider()
                    historyStrip(s, h)
                }
                if !s.claudeCode.unpricedModels.isEmpty {
                    Text("Bez ceny (Nastavenia → Cenník): \(s.claudeCode.unpricedModels.joined(separator: ", "))")
                        .font(.caption).foregroundStyle(.orange)
                }
            } else {
                Text("Načítavam…").foregroundStyle(.secondary)
            }
            if let e = engine.lastError {
                Text(e).font(.caption).foregroundStyle(.red)
            }
            Divider()
            HStack {
                Button("Obnoviť") { Task { await engine.refreshAll() } }
                Button("História…") { AuxWindow.history.show(HistoryView().environmentObject(engine)) }
                Button("Nastavenia…") { AuxWindow.settings.show(SettingsView().environmentObject(engine)) }
                Spacer()
                Button("Ukončiť") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 330)
    }

    /// Včera / tento mesiac / minulý mesiac
    @ViewBuilder private func historyStrip(_ s: Snapshot, _ h: HistorySummary) -> some View {
        let rate = s.fx?.usdPerEUR
        let now = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now).map { Fmt.dayString($0) } ?? ""
        let yRec = h.days.first { $0.day == yesterday }
        let thisMonth = Fmt.monthString(now)
        let lastMonth = Calendar.current.date(byAdding: .month, value: -1, to: now).map { Fmt.monthString($0) } ?? ""
        HStack(alignment: .top) {
            HistoryCell(title: "Včera", value: money(yRec?.eur(fallbackUSDPerEUR: rate), usd: yRec?.summary.usd ?? 0))
            Spacer()
            HistoryCell(title: "Tento mesiac", value: monthMoney(h.months.first { $0.month == thisMonth }))
            Spacer()
            HistoryCell(title: "Minulý mesiac", value: monthMoney(h.months.first { $0.month == lastMonth }))
        }
    }

    private func money(_ eur: Double?, usd: Double) -> String {
        eur.map { Fmt.money($0, currency: "EUR") } ?? Fmt.money(usd, currency: "USD")
    }

    private func monthMoney(_ m: MonthTotal?) -> String {
        guard let m else { return "–" }
        return money(m.eur, usd: m.usd)
    }

    @ViewBuilder private func header(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Claude Code dnes · API ekvivalent").font(.caption).foregroundStyle(.secondary)
            Text(s.eur.map { Fmt.money($0, currency: "EUR") } ?? Fmt.money(s.claudeCode.usd, currency: "USD"))
                .font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
            HStack(spacing: 6) {
                Text(Fmt.money(s.claudeCode.usd, currency: "USD"))
                if let fx = s.fx { Text("· kurz ECB \(String(format: "%.4f", fx.usdPerEUR)) (\(fx.date))") }
                else { Text("· kurz ECB nedostupný") }
            }
            .font(.caption).foregroundStyle(.secondary)
            Text("\(Fmt.tokens(s.claudeCode.tokens.total)) tokenov · \(s.claudeCode.requests) odpovedí")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func limits(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Limity účtu\(s.orgName.map { " \($0)" } ?? "") (chat, desktop, Cowork, Code)")
                .font(.caption).foregroundStyle(.secondary)
            if let l = s.limits {
                if let w = l.fiveHour { LimitRow(title: "5 h", window: w) }
                if let w = l.sevenDay { LimitRow(title: "Týždeň", window: w) }
                ForEach(l.otherWeekly.keys.sorted(), id: \.self) { k in
                    LimitRow(title: k.replacingOccurrences(of: "seven_day_", with: "Týž. "), window: l.otherWeekly[k]!)
                }
            }
            if let e = s.limitsError {
                Text(e).font(.caption).foregroundStyle(.orange)
            } else if s.limits == nil {
                Text(engine.hasSessionKey ? "Načítavam…" : "Nenastavené – prihláste sa do claude.ai.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if engine.needsLogin {
                if BrowserBridge.isPrepared {
                    Button("Otvoriť claude.ai v Chrome") { BrowserBridge.openInChrome(ClaudeAIClient.site) }
                    Text("Po prihlásení kliknite v Chrome na rozšírenie ClaudeCost.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Nastaviť prihlásenie…") { AuxWindow.settings.show(SettingsView().environmentObject(engine)) }
                }
            }
        }
    }

    @ViewBuilder private func models(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(s.claudeCode.byModel, id: \.model) { m in
                HStack {
                    Text(Fmt.modelName(m.model))
                    Spacer()
                    Text(Fmt.tokens(m.tokens.total)).foregroundStyle(.secondary)
                    Text(s.fx.map { Fmt.money($0.eur(fromUSD: m.usd), currency: "EUR") } ?? Fmt.money(m.usd, currency: "USD"))
                        .frame(width: 80, alignment: .trailing)
                }
                .font(.callout).monospacedDigit()
            }
            if s.claudeCode.byModel.isEmpty {
                Text("Dnes zatiaľ žiadne použitie Claude Code.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct LimitRow: View {
    let title: String
    let window: LimitWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(window.utilization.rounded())) %").monospacedDigit()
                if let r = window.resetsAt {
                    Text("reset \(r, format: .relative(presentation: .named))").foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            ProgressView(value: min(window.utilization, 100), total: 100)
                .tint(window.utilization >= 90 ? Color.red : window.utilization >= 70 ? Color.orange : Color.accentColor)
        }
    }
}

struct HistoryCell: View {
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.callout.weight(.medium)).monospacedDigit()
        }
    }
}
