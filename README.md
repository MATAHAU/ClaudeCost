# ClaudeCost – dnešná spotreba Claude na ploche Macu

Natívny macOS widget (WidgetKit) + malá appka v menu bare.

**Čo ukazuje**

| Údaj | Zdroj | Presnosť |
|---|---|---|
| Claude Code dnes v € | lokálne logy `~/.claude/projects/**/*.jsonl` × oficiálny cenník Claude API ÷ denný kurz ECB | presný API ekvivalent (nie reálna platba – Team je paušál) |
| Limity 5 h / týždeň v % | `claude.ai/api/organizations/{org}/usage` (to isté, čo stránka Settings → Usage) | zahŕňa chat, desktop apku, Cowork aj Claude Code; **neoficiálny endpoint** |

Chat na claude.ai, desktop apka a Cowork v eurách nie sú: Team plán na to nemá API (Analytics API je len pre Enterprise).

## História

Appka si ukladá denné súčty do `~/Library/Application Support/ClaudeCost/history.json`. Claude Code totiž
maže logy staršie ako ~30 dní (`cleanupPeriodDays` v `~/.claude/settings.json`).

- Pri prvom spustení dopočíta posledných 45 dní z logov, ktoré sú ešte na disku. Potom priebežne dopĺňa.
- Kurz pre každý deň sa berie z ECB (`eurofxref-hist-90d.xml`) a ukladá sa k dňu. Staršie dni sa preto
  neprepočítavajú dnešným kurzom.
- Menu: včera / tento mesiac / minulý mesiac + tlačidlo **História…** (mesiace vľavo, dni vybraného
  mesiaca s dňom v týždni vpravo).
- Widget: stredný ukazuje aj súčet mesiaca, veľký posledných 7 dní a 3 mesiace.
- Po zmene vylúčených ciest: Nastavenia → **Prepočítať aj históriu**. Dni staršie ako logy sa nezmenia.

## Inštalácia

Potrebujete Xcode 16+ a macOS 14+. Stačí bezplatný Apple ID účet (Personal Team) – platený Developer Program netreba.

```bash
brew install xcodegen
cd ClaudeCost
make install TEAM=VAS_TEAM_ID       # zbuilduje Release a nakopíruje do /Applications (TEAM je voliteľný)
```

Alebo cez Xcode: `xcodegen generate && open ClaudeCost.xcodeproj`, v oboch targetoch nastavte *Signing → Team* a dajte Run.

Potom:
1. V menu bare sa objaví suma. Klik → **Nastavenia…**
2. Firemný účet (funguje aj SSO a passkey, prihlasujete sa v bežnom Chrome): Nastavenia → **Pripraviť rozšírenie**, v Chrome
   `chrome://extensions` → zapnúť *Developer mode* → potiahnuť tam priečinok `BrowserExtension`. Potom sa prihláste do claude.ai
   a kliknite na rozšírenie ClaudeCost. Keď prihlásenie vyprší, stačí zopakovať posledný krok. Cookie `sessionKey` sa dá
   v Nastaveniach vložiť aj ručne.
3. Zapnite *Spúšťať pri prihlásení*.
4. Plocha → pravý klik → **Upraviť widgety** → „Claude – dnešná spotreba“ (malý alebo stredný).

## Dva účty v Claude Code

Logy Claude Code neobsahujú, pod ktorým účtom bola session. Ak v Claude Code používate aj súkromný Pro účet:
- s oddeleným `CLAUDE_CONFIG_DIR` (napr. `~/.claude-private`) – jednoducho ho **nepridávajte** do Nastavení; appka číta len `~/.claude`, `~/.config/claude` a priečinky, ktoré pridáte,
- s jedným `~/.claude` a prepínaním `/login` – vylúčte súkromné projekty v Nastaveniach podľa cesty (`Vylúčené cesty`).

## Výpočet

- Deduplikácia: jedna odpoveď = `requestId + message.id` (Claude Code ju zapisuje do viacerých riadkov).
- Vstavané ceny (USD/MTok, stav 28. 12. 2026): input, cache write 5 min / 1 h, cache read, output podľa modelu; Haiku 5.5 s vyššou cenou nad 100k tokenov promptu; fast mode 2× (ak log obsahuje `speed: "fast"`).
- Cenník sa sťahuje raz denne (a keď sa objaví model bez ceny) z `platform.claude.com/docs/en/about-claude/pricing.md`,
  ručne cez Nastavenia → **Cenník → Aktualizovať teraz**. Nový model teda nevyžaduje nový build. Pri výpadku alebo zmene
  formátu stránky platí posledný stiahnutý cenník, inak vstavaný.
- Neznámy model sa nenaceňuje odhadom – v menu sa ukáže ako „Bez ceny“. Keď sa jeho cena objaví v cenníku, dotknuté dni sa
  dopočítajú z logov; ostatné dni sa neprepisujú.
- Vlastné ceny: `~/Library/Application Support/ClaudeCost/pricing.json` (formát `PriceTable` v
  `CostCore/Sources/CostCore/Pricing.swift`) má prednosť pred stiahnutým aj vstavaným cenníkom.
- „Dnes“ = od polnoci miestneho času. Kurz: ECB eurofxref-daily (obnova každých 6 h, inak posledný známy).
- Obnova: logy každú minútu, limity každých 5 min. Widget sa prekreslí, keď sa suma alebo % zmení.

## Štruktúra

```
CostCore/   Swift package – parser logov, cenník, kurz ECB, klient claude.ai (+ testy: make test)
App/        menu bar appka (nesandboxovaná, aby mohla čítať ~/.claude), Keychain, Nastavenia
Widget/     WidgetKit extension (sandbox; malý, stredný, veľký), číta ~/Library/Application Support/ClaudeCost/snapshot.json
            cez sandbox výnimku home-relative-path.read-only (namiesto App Group)
BrowserExtension/  rozšírenie pre Chrome: po kliknutí pošle cookie `sessionKey` z claude.ai appke cez native messaging;
            appka ju overí a uloží do Keychainu. Iné cookies ani stránky nečíta.
project.yml XcodeGen definícia projektu
```

## Známe obmedzenia

- Endpoint pre limity je interný a neoficiálny; pri zmene na strane claude.ai prestane fungovať (Claude Code v € funguje ďalej).
- Claude Code maže session súbory staršie ako 30 dní – na dnešný súčet to nemá vplyv.
- Session cookie je ekvivalent prihlásenia. Pri podozrení na únik sa na claude.ai odhláste zo všetkých zariadení.
