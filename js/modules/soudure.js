import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';

const KIND = [['portail', 'Portail'], ['grille', 'Grille'], ['charpente', 'Charpente'], ['escalier', 'Escalier'], ['garde_corps', 'Garde-corps'], ['autre', 'Autre']];
const ST = { devis: 'Devis', accepte: 'Accepté', en_fabrication: 'En fabrication', termine: 'Terminé', livre: 'Livré', annule: 'Annulé' };
const NEXT = { devis: ['accepte', 'Accepter le devis'], accepte: ['en_fabrication', 'Lancer la fabrication'], en_fabrication: ['termine', 'Marquer terminé'], termine: ['livre', 'Livrer'] };

export async function mount(root, { sb, level, tab = 'cmd', hideTabs = false }) {
  const canWrite = level === 'write' || level === 'admin';
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' }); root.replaceChildren(tabs, body); tabs.hidden = hideTabs;
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { data, error } = await p; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), after()); };
  const go = (k) => !hideTabs && tabs.replaceChildren(...[['cmd', 'Commandes', orders], ['atl', 'Atelier', workshop]].map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const clients = async () => (await sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500)).data || [];
  const projects = async () => (await sb.from('btp_projects').select('id,code,name').order('created_at', { ascending: false }).limit(200)).data || [];
  const kpi = (l, v, bad) => el('div', { className: 'kpi' + (bad ? ' bad' : '') }, el('small', { textContent: l }), el('b', { textContent: v }));

  async function orders() {
    go('cmd'); const { data, error } = await sb.from('sou_order_view').select('*').order('created_at', { ascending: false }).limit(200); if (error) return fail(error);
    const cl = new Map((await clients()).map((c) => [c.id, c.name]));
    const open = data.filter((o) => ['accepte', 'en_fabrication'].includes(o.status));
    body.replaceChildren(
      el('div', { className: 'kpis' }, kpi('En cours', String(open.length)), kpi('En retard', String(data.filter((o) => o.late).length), data.some((o) => o.late)),
        kpi('Carnet de commandes', fmt(open.reduce((s, o) => s + num(o.price), 0)))),
      el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Commande', onclick: () => form(null) })),
      el('div', { className: 'list' }, data.map((o) => el('button', { className: 'row' + (o.late ? ' lowrow' : ''), onclick: () => view(o) },
        el('strong', { textContent: `${o.number} · ${o.title} · ${o.customer_id ? cl.get(o.customer_id) || 'Client' : 'Chantier interne'}` }),
        el('small', { textContent: `${ST[o.status]} · ${fmt(o.price)}${o.due_date ? ' · échéance ' + o.due_date : ''}${o.late ? ' · ⚠ retard' : ''}${['en_fabrication', 'termine', 'livre'].includes(o.status) ? ' · marge ' + fmt(o.margin) : ''}` })))),
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['N°', 'Titre', 'Statut', 'Prix', 'Coût matière', 'Coût MO', 'Marge', 'Échéance'], ...data.map((o) => [o.number, o.title, o.status, o.price, o.mat_cost, o.labor_cost, o.margin, o.due_date ?? ''])], 'soudure.csv') }));
  }

  async function form(o) {
    const [cs, ps] = await Promise.all([clients(), projects()]);
    const f = { cust: select([['', '— Fabrication interne (BTP) —'], ...cs.map((x) => [x.id, x.name])], o?.customer_id || ''), proj: select([['', '— Chantier —'], ...ps.map((p) => [p.id, `${p.code || ''} ${p.name}`])], o?.project_id || ''),
      kind: select(KIND, o?.kind || 'autre'), title: el('input', { value: o?.title || '', required: true, minLength: 2, maxLength: 160 }), price: el('input', { type: 'number', min: 0, step: 1000, value: o?.price || 0 }),
      due: el('input', { type: 'date', value: o?.due_date || '' }), desc: el('textarea', { rows: 3, maxLength: 2000, value: o?.description || '' }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      if (!f.cust.value && !f.proj.value) return fail({ message: 'Client ou chantier interne obligatoire' });
      const row = { customer_id: f.cust.value || null, project_id: f.proj.value || null, kind: f.kind.value, title: f.title.value.trim(), price: num(f.price.value), due_date: f.due.value || null, description: f.desc.value.trim() || null };
      act(o ? sb.from('sou_orders').update(row).eq('id', o.id) : sb.from('sou_orders').insert(row), 'Enregistré', orders); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Commandes', onclick: orders }), el('h2', { textContent: o ? 'Modifier ' + o.number : 'Nouvelle commande' }),
      el('div', { className: 'grid3' }, field('Client', f.cust), field('Chantier (BTP)', f.proj), field('Type', f.kind)), el('div', { className: 'grid3' }, field('Désignation', f.title), field('Prix convenu (HT)', f.price), field('Échéance', f.due)),
      field('Description / dimensions', f.desc), el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  async function view(o) {
    const [{ data: cons }, { data: lab }, { data: prods }] = await Promise.all([
      sb.from('sou_consumptions').select('*').eq('order_id', o.id).order('created_at'), sb.from('sou_labor').select('*').eq('order_id', o.id).order('work_date'),
      o.status === 'en_fabrication' ? sb.from('mat_products').select('id,ref,name,unit,stock_qty,avg_cost').eq('active', true).order('ref').limit(500) : { data: [] }]);
    const pn = new Map((prods || []).map((p) => [p.id, p]));
    const c = { p: select((prods || []).map((p) => [p.id, `${p.ref} · ${p.name} (${p.stock_qty} ${p.unit})`]), ''), q: el('input', { type: 'number', min: 0.001, step: 0.001, value: 1, required: true }), n: el('input', { maxLength: 300 }) };
    const l = { d: el('input', { type: 'date', value: today(), max: today() }), h: el('input', { type: 'number', min: 0.5, max: 24, step: 0.5, value: 8, required: true }), r: el('input', { type: 'number', min: 0, step: 100, value: 2500, required: true }), w: el('input', { maxLength: 120 }) };
    const nx = NEXT[o.status];
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Commandes', onclick: orders }), el('h2', { textContent: `${o.number} · ${o.title}` }),
      el('p', { textContent: `${ST[o.status]} · prix ${fmt(o.price)} · matière ${fmt(o.mat_cost)} · main d'œuvre ${fmt(o.labor_cost)} · marge ${fmt(o.margin)}` }), o.description && el('p', { className: 'muted', textContent: o.description }),
      canWrite && el('div', { className: 'actions' }, nx && el('button', { textContent: nx[1], onclick: () => act(sb.rpc('sou_set_status', { p_id: o.id, p_to: nx[0] }), 'Statut mis à jour', orders) }),
        ['devis', 'accepte'].includes(o.status) && el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => form(o) }),
        ['devis', 'accepte'].includes(o.status) && el('button', { className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler cette commande ?') && act(sb.rpc('sou_set_status', { p_id: o.id, p_to: 'annule' }), 'Annulée', orders) }),
        ['termine', 'livre'].includes(o.status) && o.customer_id && !o.invoice_id && el('button', { textContent: 'Créer la facture (brouillon, compta)', onclick: () => act(sb.rpc('sou_invoice_order', { p_id: o.id }), 'Facture créée dans Facturation', orders) })),
      o.invoice_id && el('p', { className: 'muted', textContent: 'Facturé (voir Facturation).' }),
      !o.customer_id && o.status === 'livre' && el('p', { className: 'muted', textContent: 'Fabrication interne : charge imputée au chantier BTP, transfert analytique enregistré (hors grand livre).' }),
      canWrite && o.status === 'en_fabrication' && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('sou_consume', { p_order: o.id, p_product: c.p.value, p_qty: num(c.q.value), p_note: c.n.value.trim() }), (v) => 'Sortie de stock : ' + fmt(v), orders); } },
        el('h3', { textContent: 'Consommer de la matière (stock CMUP)' }), el('div', { className: 'grid3' }, field('Produit', c.p), field('Quantité', c.q), field('Note', c.n)), el('button', { type: 'submit', textContent: 'Sortir du stock' })),
      canWrite && o.status === 'en_fabrication' && el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.rpc('sou_log_labor', { p_order: o.id, p_date: l.d.value, p_hours: num(l.h.value), p_rate: num(l.r.value), p_worker: l.w.value.trim() }), (v) => 'Main d\'œuvre : ' + fmt(v), orders); } },
        el('h3', { textContent: 'Saisir la main d\'œuvre' }), el('div', { className: 'grid3' }, field('Date', l.d), field('Heures', l.h), field('Coût horaire', l.r)), field('Soudeur', l.w), el('button', { type: 'submit', textContent: 'Enregistrer' })),
      el('h3', { textContent: 'Matières consommées' }), table(['Produit', 'Qté', 'Coût unit.', 'Montant'], (cons || []).map((x) => [pn.get(x.product_id)?.name || x.product_id.slice(0, 8), x.qty, fmt(x.unit_cost), fmt(x.amount)])),
      el('h3', { textContent: 'Main d\'œuvre' }), table(['Date', 'Heures', 'Coût horaire', 'Montant', 'Soudeur'], (lab || []).map((x) => [x.work_date, x.hours, fmt(x.hourly_cost), fmt(x.amount), x.worker || ''])));
  }
  const table = (h, rows) => el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...h.map((x) => el('th', { textContent: x })))), el('tbody', {}, rows.map((r) => el('tr', {}, ...r.map((v) => el('td', { textContent: String(v) })))))));

  async function workshop() {
    go('atl'); const { data, error } = await sb.from('sou_order_view').select('*').in('status', ['accepte', 'en_fabrication']).order('due_date', { nullsFirst: false }).limit(100); if (error) return fail(error);
    body.replaceChildren(el('p', { className: 'muted', textContent: 'Commandes à fabriquer, par échéance.' }), el('div', { className: 'list' }, data.length ? data.map((o) => el('button', { className: 'row' + (o.late ? ' lowrow' : ''), onclick: () => view(o) },
      el('strong', { textContent: `${o.number} · ${o.title}` }), el('small', { textContent: `${ST[o.status]}${o.due_date ? ' · échéance ' + o.due_date : ' · sans échéance'}${o.late ? ' · ⚠ retard' : ''}` }))) : [el('small', { textContent: 'Aucune commande en cours.' })]));
  }
  ({ cmd: orders, atl: workshop }[tab] || orders)();
}
