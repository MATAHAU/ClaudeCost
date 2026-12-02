import SwiftUI
import CostCore

/// História Claude Code: vľavo mesiace, vpravo dni vybraného mesiaca.
struct HistoryView: View {
    @EnvironmentObject var engine: Engine
    @State private var selectedMonth: String = Fmt.monthString(Date())

    private var rate: Double? { engine.fallbackUSDPerEUR }

    var body: some View {
        let months = engine.history.months(fallbackUSDPerEUR: rate)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                List(selection: Binding<String?>(get: { selectedMonth }, set: { if let v = $0 { selectedMonth = v } })) {
                    Section("Po mesiacoch") {
                        if months.isEmpty {
                            Text("Zatiaľ žiadne dáta").foregroundStyle(.secondary)
                        }
                        ForEach(months, id: \.month) { m in
                            MonthRow(m: m).tag(m.month)
                        }
                    }
                }
                .listStyle(.sidebar)
                .frame(width: 270)

                Divider()

                DaysList(month: selectedMonth, days: engine.history.days(inMonth: selectedMonth), rate: rate,
                         total: months.first { $0.month == selectedMonth })
            }
            Divider()
            HStack {
                Text("Eurá = API cena Claude Code (USD) / kurz ECB daného dňa. Claude Code maže logy staršie ako ~30 dní – staršie dni sú uložené v appke.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if engine.historyBusy { ProgressView().controlSize(.small) }
                Button("Prepočítať 45 dní") { Task { await engine.backfillHistory(rebuild: true) } }
                    .disabled(engine.historyBusy)
                    .help("Prepočíta posledných 45 dní z logov nanovo (napr. po zmene vylúčených ciest).")
            }
            .padding(10)
        }
        .frame(minWidth: 720, minHeight: 460)
    }
}

private struct MonthRow: View {
    let m: MonthTotal

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(Fmt.monthName(m.month).capitalized)
                Text(Fmt.relativeMonth(m.month)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(m.eur.map { Fmt.money($0, currency: "EUR") } ?? Fmt.money(m.usd, currency: "USD"))
                    .monospacedDigit()
                Text("\(m.activeDays) dní · \(Fmt.tokens(m.tokens.total))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

private struct DaysList: View {
    let month: String
    let days: [DayRecord]
    let rate: Double?
    let total: MonthTotal?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(Fmt.monthName(month).capitalized).font(.title2.weight(.semibold))
                Text(Fmt.relativeMonth(month)).foregroundStyle(.secondary)
                Spacer()
                if let t = total {
                    Text(t.eur.map { Fmt.money($0, currency: "EUR") } ?? Fmt.money(t.usd, currency: "USD"))
                        .font(.title2.weight(.semibold)).monospacedDigit()
                }
            }
            .padding(12)

            if days.isEmpty {
                Text("V tomto mesiaci nie sú žiadne záznamy.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(days) {
                    TableColumn("Deň") { d in
                        HStack(spacing: 6) {
                            if let rel = Fmt.relativeDay(d.day) { Text(rel).fontWeight(.semibold) }
                            Text(Fmt.weekdayDate(d.day)).foregroundStyle(Fmt.relativeDay(d.day) == nil ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary)
                        }
                    }
                    .width(min: 170, ideal: 200)
                    TableColumn("Suma") { d in
                        Text(d.eur(fallbackUSDPerEUR: rate).map { Fmt.money($0, currency: "EUR") } ?? Fmt.money(d.summary.usd, currency: "USD"))
                            .monospacedDigit()
                    }
                    .width(min: 80, ideal: 90)
                    TableColumn("USD") { d in
                        Text(Fmt.money(d.summary.usd, currency: "USD")).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(min: 70, ideal: 80)
                    TableColumn("Tokeny") { d in
                        Text(Fmt.tokens(d.summary.tokens.total)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .width(min: 70, ideal: 80)
                    TableColumn("Modely") { d in
                        Text(d.summary.byModel.prefix(3).map { Fmt.modelName($0.model) }.joined(separator: ", "))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }
}

extension DayRecord: Identifiable {
    public var id: String { day }
}
