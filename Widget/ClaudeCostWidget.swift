import WidgetKit
import SwiftUI
import CostCore

struct CostEntry: TimelineEntry {
    let date: Date
    let snap: Snapshot?
}

struct Provider: TimelineProvider {
    func load() -> Snapshot? { Snapshot.read(from: Snapshot.sharedDirectory) }

    func placeholder(in context: Context) -> CostEntry { CostEntry(date: Date(), snap: .placeholder) }

    func getSnapshot(in context: Context, completion: @escaping (CostEntry) -> Void) {
        completion(CostEntry(date: Date(), snap: load() ?? (context.isPreview ? .placeholder : nil)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CostEntry>) -> Void) {
        // Host app volá reloadAllTimelines pri každej zmene; toto je len poistka.
        let now = Date()
        let next = min(now.addingTimeInterval(15 * 60),
                       Calendar.current.startOfDay(for: now).addingTimeInterval(86_400 + 60))
        completion(Timeline(entries: [CostEntry(date: now, snap: load())], policy: .after(next)))
    }
}

// MARK: - Views

struct CostWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: CostEntry

    var body: some View {
        Group {
            if let s = entry.snap {
                switch family {
                case .systemSmall: SmallView(s: s, now: entry.date)
                case .systemLarge: LargeView(s: s, now: entry.date)
                default: MediumView(s: s, now: entry.date)
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "eurosign.circle").font(.title)
                    Text("Spustite appku ClaudeCost").font(.caption).multilineTextAlignment(.center)
                }
                .foregroundStyle(.secondary)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

private extension Snapshot {
    /// Snapshot zo včera (appka nebežala po polnoci) -> dnes je 0.
    func isToday(_ now: Date) -> Bool { day == Fmt.dayString(now) }
    func isStale(_ now: Date) -> Bool { now.timeIntervalSince(generatedAt) > 30 * 60 }

    func money(eur: Double?, usd: Double) -> String {
        eur.map { Fmt.money($0, currency: "EUR") } ?? Fmt.money(usd, currency: "USD")
    }

    /// Súčet aktuálneho mesiaca (vrátane dneška) ako text.
    func monthTotal(_ now: Date) -> String? {
        guard let m = history?.months.first(where: { $0.month == Fmt.monthString(now) }) else { return nil }
        return money(eur: m.eur, usd: m.usd)
    }

    func amountText(_ now: Date) -> String {
        let usd = isToday(now) ? claudeCode.usd : 0
        if let fx { return Fmt.money(fx.eur(fromUSD: usd), currency: "EUR") }
        return Fmt.money(usd, currency: "USD")
    }
}

struct SmallView: View {
    let s: Snapshot
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: "sparkle")
                Text("Claude dnes")
                Spacer(minLength: 0)
                if s.isStale(now) { Image(systemName: "clock.badge.exclamationmark").foregroundStyle(.orange) }
            }
            .font(.caption2).foregroundStyle(.secondary)

            Text(s.amountText(now))
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
            Text("Claude Code · API ekv.").font(.caption2).foregroundStyle(.secondary)

            Spacer(minLength: 2)
            if let l = s.limits {
                if let w = l.fiveHour { MiniBar(title: "5 h", value: w.utilization) }
                if let w = l.sevenDay { MiniBar(title: "týž.", value: w.utilization) }
            } else if s.limitsError != nil {
                Text("Limity: chyba").font(.caption2).foregroundStyle(.orange)
            }
        }
    }
}

struct MediumView: View {
    let s: Snapshot
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Claude Code dnes").font(.caption).foregroundStyle(.secondary)
                Text(s.amountText(now))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                Text(s.isToday(now) ? "\(Fmt.tokens(s.claudeCode.tokens.total)) tokenov" : "zatiaľ nič")
                    .font(.caption).foregroundStyle(.secondary)
                if let m = s.monthTotal(now) {
                    Text("Mesiac: \(m)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if s.isToday(now) {
                    ForEach(s.claudeCode.byModel.prefix(2), id: \.model) { m in
                        HStack {
                            Text(Fmt.modelName(m.model))
                            Spacer()
                            Text(s.fx.map { Fmt.money($0.eur(fromUSD: m.usd), currency: "EUR") } ?? Fmt.money(m.usd, currency: "USD"))
                                .monospacedDigit()
                        }
                        .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 6) {
                Text("Limity \(s.orgName ?? "účtu")").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let l = s.limits {
                    if let w = l.fiveHour { LimitBar(title: "5 h", w: w) }
                    if let w = l.sevenDay { LimitBar(title: "Týždeň", w: w) }
                } else {
                    Text(s.limitsError ?? "Nenastavené").font(.caption2).foregroundStyle(.orange).lineLimit(3)
                }
                Spacer(minLength: 0)
                Text(s.generatedAt, style: .time).font(.caption2).foregroundStyle(s.isStale(now) ? .orange : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct LargeView: View {
    let s: Snapshot
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Code dnes").font(.caption).foregroundStyle(.secondary)
                    Text(s.amountText(now))
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit().minimumScaleFactor(0.5).lineLimit(1)
                }
                Spacer()
                if let l = s.limits {
                    VStack(alignment: .trailing, spacing: 4) {
                        if let w = l.fiveHour { MiniBar(title: "5 h", value: w.utilization).frame(width: 140) }
                        if let w = l.sevenDay { MiniBar(title: "týž.", value: w.utilization).frame(width: 140) }
                    }
                }
            }

            Divider()
            Text("Posledné dni").font(.caption).foregroundStyle(.secondary)
            let days = (s.history?.days ?? []).filter { $0.day < Fmt.dayString(now) }.prefix(7)
            if days.isEmpty {
                Text("História sa zbiera…").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(Array(days), id: \.day) { d in
                HStack {
                    Text(Fmt.relativeDay(d.day, now: now) ?? "")
                        .fontWeight(.semibold).frame(width: 40, alignment: .leading)
                    Text(Fmt.weekdayDate(d.day)).foregroundStyle(.secondary)
                    Spacer()
                    Text(s.money(eur: d.eur(fallbackUSDPerEUR: s.fx?.usdPerEUR), usd: d.summary.usd)).monospacedDigit()
                }
                .font(.caption)
            }

            Divider()
            Text("Po mesiacoch").font(.caption).foregroundStyle(.secondary)
            ForEach(Array((s.history?.months ?? []).prefix(3)), id: \.month) { m in
                HStack {
                    Text(Fmt.relativeMonth(m.month, now: now).capitalized)
                    Text(Fmt.monthName(m.month)).foregroundStyle(.secondary)
                    Spacer()
                    Text(s.money(eur: m.eur, usd: m.usd)).monospacedDigit()
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
    }
}

struct MiniBar: View {
    let title: String
    let value: Double
    var body: some View {
        HStack(spacing: 4) {
            Text(title).frame(width: 26, alignment: .leading)
            ProgressView(value: min(value, 100), total: 100).tint(color(value))
            Text("\(Int(value.rounded()))%").monospacedDigit().frame(width: 32, alignment: .trailing)
        }
        .font(.caption2)
    }
}

struct LimitBar: View {
    let title: String
    let w: LimitWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text("\(Int(w.utilization.rounded())) %").monospacedDigit()
            }
            .font(.caption)
            ProgressView(value: min(w.utilization, 100), total: 100).tint(color(w.utilization))
            if let r = w.resetsAt {
                Text("reset \(r, style: .relative)").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

private func color(_ v: Double) -> Color { v >= 90 ? .red : v >= 70 ? .orange : .accentColor }

// MARK: - Widget

struct ClaudeCostWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ClaudeCostWidget", provider: Provider()) { entry in
            CostWidgetView(entry: entry)
        }
        .configurationDisplayName("Claude – dnešná spotreba")
        .description("Claude Code v eurách (API ekvivalent), história a limity firemného účtu.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct ClaudeCostWidgetBundle: WidgetBundle {
    var body: some Widget { ClaudeCostWidget() }
}
