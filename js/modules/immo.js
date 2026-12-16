import { el, num, fmt, field, toast, select } from '../ui.js';

const iso = (d) => d.toISOString().slice(0, 10);
const periods = () => {
  const n = new Date(), y = n.getFullYear(), m = n.getMonth(), q = Math.floor(m / 3) * 3, d = (a, b, c) => iso(new Date(Date.UTC(a, b, c)));
  return { mois: [d(y, m, 1), d(y, m + 1, 0), 'Ce mois'], trim: [d(y, q, 1), d(y, q + 3, 0), 'Ce trimestre'], annee: [d(y, 0, 1), d(y, 11, 31), 'Cette année'] };
};

export async function mount(root, { sb }) {
  const P = periods(); const sel = select(Object.entries(P).map(([k, v]) => [k, v[2]]), 'annee'); const out = el('div');
  const { data: cfg } = await sb.from('tenant_settings').select('immosuite_url').single();
  const url = cfg?.immosuite_url || '';

  // Ouverture d'ImmoSuite : jeton SSO court dans le fragment d'URL (jamais envoyé au serveur). Repli : lien simple.
  async function openImmo() {
    const w = window.open('', '_blank');
    if (!w) return toast('Pop-up bloquée : autorise-la pour ce site', true);
    w.opener = null;
    let token = null;
    try { const { data, error } = await sb.functions.invoke('sso-immosuite', { body: {} }); if (!error && data?.token) token = data.token; } catch { /* repli */ }
    if (!token) toast('Connexion unique indisponible : connecte-toi dans ImmoSuite.');
    w.location.href = token ? `${url}#sso=${encodeURIComponent(token)}` : url;
  }

  async function load() {
    const [from, to] = P[sel.value];
    const { data: k, error } = await sb.rpc('immo_kpi', { p_from: from, p_to: to });
    if (error) { out.replaceChildren(el('p', { className: 'err', textContent: error.message })); return; }
    if (!k?.available) { out.replaceChildren(el('p', { className: 'muted', textContent: 'ImmoSuite pas encore branché sur ce projet : les tables pi_* sont absentes. Voir docs/IMMOSUITE_INTEGRATION.md.' })); return; }
    const t = (l, v, sub) => el('div', { className: 'kpi' }, el('small', { textContent: l }), el('b', { textContent: typeof v === 'number' && !l.includes('Lots') && !l.includes('Ventes') && !l.includes('Baux') ? fmt(v) : String(v) }), sub && el('small', { textContent: sub }));
    out.replaceChildren(
      el('div', { className: 'kpis' }, t('Lots disponibles', num(k.lots_disponibles), `valeur ${fmt(k.stock_valeur)}`), t('Lots vendus', num(k.lots_vendus), `sur ${num(k.lots_total)}`), t('Ventes (période)', num(k.ventes_periode)), t('CA vendu (période)', num(k.ca_vendu)),
        t('Encaissements (période)', num(k.encaissements), `${num(k.versements_nb)} versement(s)`), t('Baux actifs', num(k.baux_actifs)), t('Loyer mensuel actif', num(k.loyer_mensuel))),
      el('p', { className: 'muted', textContent: 'Indicateurs lus dans ImmoSuite (lecture seule). Non consolidés avec la comptabilité SYSCOHADA du HUB.' }));
  }
  sel.onchange = load;
  root.replaceChildren(
    el('div', { className: 'bar-top' }, field('Période', sel),
      url ? el('button', { textContent: 'Ouvrir ImmoSuite ↗', onclick: openImmo }) : el('span', { className: 'muted', textContent: 'URL ImmoSuite non configurée (Comptabilité → Paramètres).' })), out);
  load();
}
