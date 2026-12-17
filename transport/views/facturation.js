import { el, toast } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const money = (v) => (v == null ? '—' : Number(v).toLocaleString('fr-FR') + ' F');

export async function render(ctx) {
  const { sb, canWrite, admin, fail } = ctx;
  const [q, ev] = await Promise.all([
    sb.from('trp_billing_queue').select('*').order('trip_date', { ascending: true }).limit(500),
    sb.from('trp_billing_events').select('kind,invoice_id,trip_ids,note,at').order('at', { ascending: false }).limit(30)]);
  for (const r of [q, ev]) if (r.error) throw r.error;
  const can = canWrite && admin;
  const sel = new Set();
  let cust = null;
  const btn = el('button', { type: 'button', textContent: 'Facturer la sélection', disabled: true });
  const info = el('small', { textContent: 'Sélectionnez des voyages d’un seul client.' });
  const sync = () => { btn.disabled = !sel.size; info.textContent = sel.size ? `${sel.size} voyage(s) — ${money(q.data.filter((r) => sel.has(r.trip_id)).reduce((s, r) => s + Number(r.price), 0))} HT` : 'Sélectionnez des voyages d’un seul client.'; };
  btn.onclick = async () => {
    btn.disabled = true;
    const { error } = await sb.rpc('trp_invoice_trips', { p_ids: [...sel] });
    if (error) { fail(error); btn.disabled = false; } else { toast('Facture brouillon créée (pôle Finance)'); ctx.reload(); }
  };
  const rows = q.data.map((r) => el('tr', {},
    el('td', {}, can && el('input', { type: 'checkbox', ariaLabel: 'Sélectionner ' + r.number, onchange: (e) => {
      if (e.target.checked) { if (cust && cust !== r.customer_id) { e.target.checked = false; return toast('Un seul client par facture'); } cust = r.customer_id; sel.add(r.trip_id); }
      else { sel.delete(r.trip_id); if (!sel.size) cust = null; }
      sync(); } })),
    el('td', { textContent: r.number || '—' }), el('td', { textContent: r.trip_date }), el('td', { textContent: r.customer_name || '—' }),
    el('td', { textContent: `${r.origin} → ${r.destination}` }), el('td', { textContent: r.sale_number ? 'Vente ' + r.sale_number : r.order_number || '—' }),
    el('td', { className: 'num', textContent: money(r.price) }), el('td', { className: 'num', textContent: r.days_waiting + ' j' })));
  const total = q.data.reduce((s, r) => s + Number(r.price), 0);
  return el('div', {},
    el('div', { className: 'kpis' }, kpi('Voyages à facturer', String(q.data.length), { tone: q.data.length ? 'warn' : 'ok' }), kpi('Montant HT en attente', money(total)),
      kpi('Plus ancien', q.data.length ? Math.max(...q.data.map((r) => r.days_waiting)) + ' j' : '—')),
    section('File de facturation', q.data.length ? el('div', {}, table(['', 'N°', 'Date', 'Client', 'Trajet', 'Origine', 'Prix HT', 'Attente'], rows),
      can ? el('div', { className: 'inline wrap' }, btn, info) : el('small', { textContent: 'Facturation réservée aux comptables (admin / propriétaire).' })) : empty('Aucun voyage livré en attente de facturation.', '✅')),
    section('Journal de facturation', ev.data.length ? table(['Date', 'Événement', 'Voyages', 'Note'], ev.data.map((e) => el('tr', {},
      el('td', { textContent: new Date(e.at).toLocaleString('fr-FR') }), el('td', { textContent: e.kind === 'facture' ? 'Facture créée' : 'Voyages libérés' }),
      el('td', { textContent: String(e.trip_ids.length) }), el('td', { textContent: e.note || '' })))) : empty('Aucun événement.')));
}
