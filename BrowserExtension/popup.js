// Prečíta jedinú cookie (sessionKey z claude.ai) a pošle ju appke ClaudeCost cez native messaging.
const HOST = "sk.bart.claudecost";
const statusEl = document.getElementById("status");
const openEl = document.getElementById("open");

function show(text, offerLogin = false) {
  statusEl.textContent = text;
  openEl.hidden = !offerLogin;
}

openEl.addEventListener("click", () => chrome.tabs.create({ url: "https://claude.ai/" }));

async function run() {
  const cookie = await chrome.cookies.get({ url: "https://claude.ai/", name: "sessionKey" });
  if (!cookie) return show("V tomto prehliadači nie ste prihlásený do claude.ai. Prihláste sa a kliknite znova.", true);
  let reply;
  try {
    reply = await chrome.runtime.sendNativeMessage(HOST, { sessionKey: cookie.value });
  } catch (e) {
    return show(`Appka ClaudeCost neodpovedá. V jej Nastaveniach zvoľte „Pripraviť rozšírenie“. (${e.message})`);
  }
  if (reply?.ok) show(`Hotovo. Prihlásenie je v appke ClaudeCost (${reply.organizations.join(", ")}).`);
  else show(reply?.error ?? "Neznáma chyba.", Boolean(reply?.loginNeeded));
}

run().catch((e) => show(`Chyba: ${e.message}`));
