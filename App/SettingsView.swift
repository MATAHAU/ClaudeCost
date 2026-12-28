import SwiftUI
import CostCore

struct SettingsView: View {
    @EnvironmentObject var engine: Engine
    @State private var keyInput = ""
    @State private var busy = false
    @State private var bridgeError: String?

    var body: some View {
        Form {
            Section("Firemný účet na claude.ai (limity)") {
                Text("Limity sa čítajú z neoficiálneho endpointu stránky claude.ai/settings/usage. Appka si uloží iba session cookie, a to do Keychainu.")
                    .font(.caption).foregroundStyle(.secondary)
                if engine.hasSessionKey {
                    HStack {
                        Label("Cookie je uložená v Keychaine", systemImage: "checkmark.seal")
                        Spacer()
                        Button("Odstrániť", role: .destructive) { engine.removeSessionKey() }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Prihlásenie cez Chrome (aj SSO a passkey)").font(.callout.weight(.medium))
                    Text("1. Pripravte rozšírenie, otvorí sa jeho priečinok vo Finderi.\n2. V Chrome otvorte chrome://extensions, zapnite **Developer mode** a priečinok **BrowserExtension** tam potiahnite.\n3. Prihláste sa do claude.ai firemným účtom a kliknite na rozšírenie ClaudeCost.\nKroky 1 a 2 stačí raz. Keď prihlásenie vyprší, zopakujte krok 3.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Pripraviť rozšírenie") {
                            do {
                                try BrowserBridge.prepare()
                                bridgeError = nil
                                NSWorkspace.shared.activateFileViewerSelecting([BrowserBridge.extensionDir])
                            } catch { bridgeError = error.localizedDescription }
                        }
                        Button("Otvoriť claude.ai v Chrome") { BrowserBridge.openInChrome(ClaudeAIClient.site) }
                    }
                    if let e = bridgeError { Text(e).font(.caption).foregroundStyle(.red) }
                }
                DisclosureGroup("Vložiť cookie ručne") {
                    Text("Hodnota cookie **sessionKey** z prehliadača: DevTools → Application → Cookies → claude.ai. Je to ekvivalent prihlásenia, nikomu ju neposielajte.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        SecureField("sessionKey", text: $keyInput)
                        Button("Uložiť") {
                            busy = true
                            let v = keyInput
                            keyInput = ""
                            Task { await engine.saveSessionKey(v); busy = false }
                        }
                        .disabled(keyInput.isEmpty || busy)
                    }
                }
                if !engine.organizations.isEmpty {
                    Picker("Organizácia", selection: Binding(get: { engine.orgUUID }, set: { engine.selectOrg($0) })) {
                        ForEach(engine.organizations) { o in Text(engine.orgLabel(o)).tag(o.uuid) }
                    }
                    Text("Vyberte organizáciu, pri ktorej sú vidieť limity (5 h / týždeň) – to je firemné Team predplatné. Ostatné sú typicky API/Console alebo osobná organizácia.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Znova overiť organizácie") { Task { await engine.loadOrganizations() } }
                } else if engine.hasSessionKey {
                    HStack {
                        Text("Organizácia: \(engine.orgName.isEmpty ? "–" : engine.orgName)")
                        Spacer()
                        Button("Zmeniť…") { Task { await engine.loadOrganizations() } }
                    }
                }
            }

            Section("Claude Code (výpočet v eurách)") {
                Text("Číta lokálne logy ~/.claude a ~/.config/claude. Ak používate CLAUDE_CONFIG_DIR (napr. ~/.claude-bart), pridajte priečinok sem.")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Ďalšie config priečinky") {
                    TextEditor(text: $engine.extraConfigDirs).frame(height: 44).font(.system(.body, design: .monospaced))
                }
                Text("Logy nehovoria, ktorým účtom bola session prihlásená. Ak v Claude Code robíte aj súkromné veci, vylúčte ich podľa cesty projektu (jeden prefix na riadok, napr. ~/Developer/private).")
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent("Vylúčené cesty") {
                    TextEditor(text: $engine.excludedPaths).frame(height: 44).font(.system(.body, design: .monospaced))
                }
                HStack {
                    Button("Prepočítať dnešok") { Task { await engine.refreshClaudeCode() } }
                    Button("Prepočítať aj históriu (45 dní)") { Task { await engine.backfillHistory(rebuild: true) } }
                        .disabled(engine.historyBusy)
                }
                Text("Po zmene priečinkov alebo vylúčených ciest prepočítajte aj históriu. Dni staršie ako logy Claude Code (~30 dní) sa nezmenia.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Cenník") {
                Toggle("Aktualizovať automaticky (raz denne)", isOn: $engine.autoPrices)
                HStack {
                    Text("Platí: \(engine.snapshot?.priceSource ?? "–")")
                    Spacer()
                    Button(engine.pricesBusy ? "Sťahujem…" : "Aktualizovať teraz") { Task { await engine.refreshPrices(force: true) } }
                        .disabled(engine.pricesBusy)
                }
                if let e = engine.pricesError {
                    Text(e).font(.caption).foregroundStyle(.red)
                }
                if engine.hasCustomPrices {
                    Text("Používa sa váš súbor pricing.json. Stiahnutý cenník sa použije, až keď ho odstránite.")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("Ceny sa čítajú z oficiálnej stránky platform.claude.com. Dni, v ktorých bol model bez ceny, sa potom dopočítajú z logov. Vlastné ceny: ~/Library/Application Support/ClaudeCost/pricing.json.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Všeobecné") {
                Toggle("Spúšťať pri prihlásení", isOn: Binding(get: { engine.launchAtLogin }, set: { engine.launchAtLogin = $0 }))
                Text("Eurá = API cena v USD / denný kurz ECB. Pri Team predplatnom to nie je reálna platba, ale hodnota podľa API cenníka.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 600)
    }
}
