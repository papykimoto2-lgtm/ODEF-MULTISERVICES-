import { el, num, fmt, field, toast, downloadCsv, select, today, tidy } from '../ui.js';

const ORDER_ST = { brouillon: 'Brouillon', en_validation: 'En validation', commande: 'Commandée', recu_partiel: 'Reçue partiellement', recu: 'Reçue', annule: 'Annulée' };
const SALE_ST = { brouillon: 'Brouillon', en_validation: 'En validation', confirme: 'Confirmée (réservée)', livre: 'Livrée', annule: 'Annulée' };
const CHAN = [['comptoir', 'Comptoir'], ['livraison', 'Livraison'], ['chantier_interne', 'Chantier interne']];
const MOVE = { entree_achat: 'Achat', sortie_vente: 'Vente', sortie_chantier: 'Chantier', retour_client: 'Retour client', retour_fournisseur: 'Retour fourn.', inventaire: 'Inventaire', ajustement: 'Ajustement' };
const q3 = (n) => new Intl.NumberFormat('fr-FR', { maximumFractionDigits: 3 }).format(num(n));

export async function mount(root, { sb, level, tab = 'stock', hideTabs = false }) {
  const canWrite = level === 'write' || level === 'admin';
  const body = tidy(el('div'));
  const tabs = el('nav', { className: 'tabs' });
  root.replaceChildren(tabs, body);
  const fail = (e) => toast(e?.message || 'Erreur', true);
  tabs.hidden = hideTabs;
  const go = (k) => !hideTabs && tabs.replaceChildren(...[['stock', 'Stock', stockView], ['orders', 'Achats', ordersView], ['sales', 'Ventes', salesView]].map(([id, l, fn]) =>
    el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const products = async () => (await sb.from('mat_product_view').select('*').eq('active', true).order('ref').limit(500)).data || [];
  const parties = async (role) => (await sb.from('parties').select('id,name').contains('roles', [role]).eq('active', true).order('name').limit(500)).data || [];
  const act = async (promise, ok, after) => { const { data, error } = await promise; error ? fail(error) : (toast(typeof ok === 'function' ? ok(data) : ok), after()); };

  // ---------- Stock ----------
  async function stockView() {
    go('stock');
    const list = await products();
    const low = list.filter((p) => p.low);
    const value = list.reduce((s, p) => s + num(p.stock_value), 0);
    const q = el('input', { type: 'search', placeholder: 'Référence, désignation…' });
    const onlyLow = el('input', { type: 'checkbox' });
    const out = el('div', { className: 'list' });
    const draw = () => {
      const v = q.value.trim().toLowerCase();
      out.replaceChildren(...list.filter((p) => (!onlyLow.checked || p.low) && (!v || `${p.ref} ${p.name}`.toLowerCase().includes(v))).map((p) =>
        el('button', { className: 'row' + (p.low ? ' lowrow' : ''), onclick: () => productView(p) },
          el('strong', { textContent: `${p.ref} · ${p.name}` }),
          el('small', { textContent: `Stock ${q3(p.stock_qty)} ${p.unit} (libre ${q3(p.available)}) · CMUP ${fmt(p.avg_cost)} · vente ${fmt(p.sale_price)}${p.low ? ' · ⚠ seuil' : ''}` }))));
    };
    q.oninput = onlyLow.onchange = draw;
    body.replaceChildren(
      el('div', { className: 'kpis' },
        el('div', { className: 'kpi' }, el('small', { textContent: 'Valeur du stock (CMUP)' }), el('b', { textContent: fmt(value) })),
        el('div', { className: 'kpi' }, el('small', { textContent: 'Références' }), el('b', { textContent: String(list.length) })),
        el('div', { className: 'kpi' + (low.length ? ' bad' : '') }, el('small', { textContent: 'Sous le seuil' }), el('b', { textContent: String(low.length) }))),
      el('div', { className: 'bar-top' }, q, canWrite && el('button', { textContent: '+ Produit', onclick: () => productForm(null) })),
      el('label', { className: 'chk' }, onlyLow, 'Alertes seulement'), out,
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Réf', 'Désignation', 'Unité', 'Stock', 'Réservé', 'CMUP', 'Valeur', 'Prix vente'],
        ...list.map((p) => [p.ref, p.name, p.unit, p.stock_qty, p.reserved_qty, p.avg_cost, p.stock_value, p.sale_price])], 'stock.csv') }));
    draw();
  }

  async function productForm(p) {
    const cats = (await sb.from('mat_categories').select('*').order('name')).data || [];
    const sup = await parties('fournisseur');
    const f = {
      ref: el('input', { value: p?.ref || '', required: true, maxLength: 40 }), name: el('input', { value: p?.name || '', required: true, minLength: 2, maxLength: 160 }),
      category_id: select([['', '— Catégorie —'], ...cats.map((c) => [c.id, c.name])], p?.category_id || ''), unit: el('input', { value: p?.unit || 'u', maxLength: 12, required: true }),
      sale_price: el('input', { type: 'number', min: 0, step: 1, value: p?.sale_price ?? 0 }), wholesale_price: el('input', { type: 'number', min: 0, step: 1, value: p?.wholesale_price ?? 0 }),
      alert_threshold: el('input', { type: 'number', min: 0, step: 'any', value: p?.alert_threshold ?? 0 }),
      supplier_id: select([['', '— Fournisseur habituel —'], ...sup.map((s) => [s.id, s.name])], p?.supplier_id || '')
    };
    Object.values(f).forEach((n) => { n.disabled = !canWrite; });
    body.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      const row = { ref: f.ref.value.trim(), name: f.name.value.trim(), category_id: f.category_id.value || null, unit: f.unit.value.trim(), sale_price: num(f.sale_price.value),
        wholesale_price: num(f.wholesale_price.value), alert_threshold: num(f.alert_threshold.value), supplier_id: f.supplier_id.value || null };
      const r = p ? sb.from('mat_products').update(row).eq('id', p.id) : sb.from('mat_products').insert(row);
      act(r, 'Produit enregistré', stockView);
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Stock', onclick: stockView }),
      el('h2', { textContent: p ? p.name : 'Nouveau produit' }),
      el('div', { className: 'grid3' }, field('Référence', f.ref), field('Unité', f.unit), field('Catégorie', f.category_id)), field('Désignation', f.name),
      el('div', { className: 'grid3' }, field('Prix de vente détail (F)', f.sale_price), field('Prix grossiste (F)', f.wholesale_price), field('Seuil d\'alerte', f.alert_threshold)),
      field('Fournisseur habituel', f.supplier_id), canWrite && el('button', { type: 'submit', textContent: 'Enregistrer' }),
      canWrite && !p && el('button', { type: 'button', className: 'ghost', textContent: '+ Catégorie', onclick: async () => {
        const n = prompt('Nom de la catégorie :'); if (!n?.trim()) return;
        act(sb.from('mat_categories').insert({ name: n.trim() }), 'Catégorie ajoutée', () => productForm(p)); } })));
  }

  async function productView(p) {
    const { data, error } = await sb.from('mat_movements').select('*').eq('product_id', p.id).order('created_at', { ascending: false }).limit(50);
    if (error) return fail(error);
    body.replaceChildren(
      el('button', { className: 'ghost', textContent: '← Stock', onclick: stockView }),
      el('h2', { textContent: `${p.ref} · ${p.name}` }),
      el('div', { className: 'kpis' },
        el('div', { className: 'kpi' }, el('small', { textContent: 'Stock' }), el('b', { textContent: `${q3(p.stock_qty)} ${p.unit}` })),
        el('div', { className: 'kpi' }, el('small', { textContent: 'Réservé' }), el('b', { textContent: q3(p.reserved_qty) })),
        el('div', { className: 'kpi' }, el('small', { textContent: 'CMUP' }), el('b', { textContent: fmt(p.avg_cost) })),
        el('div', { className: 'kpi' }, el('small', { textContent: 'Valeur' }), el('b', { textContent: fmt(p.stock_value) }))),
      el('div', { className: 'actions' },
        canWrite && el('button', { textContent: 'Modifier', onclick: () => productForm(p) }),
        canWrite && el('button', { className: 'ghost', textContent: 'Inventaire (comptage)', onclick: async () => {
          const c = prompt(`Quantité comptée pour ${p.ref} (${p.unit}) :`, String(p.stock_qty)); if (c === null || c.trim() === '' || !(num(c) >= 0)) return;
          const n = prompt('Motif / note :') || null;
          act(sb.rpc('mat_request_adjustment', { p_product: p.id, p_counted: num(c), p_note: n }), (r) => r === 'applied' ? 'Ajustement appliqué' : 'Ajustement soumis à validation', stockView);
        } })),
      el('h3', { textContent: 'Mouvements' }),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Type', 'Qté', 'Coût', 'Stock après', 'Note'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, data.map((m) => el('tr', {}, el('td', { textContent: m.created_at.slice(0, 16).replace('T', ' ') }), el('td', { textContent: MOVE[m.kind] || m.kind }),
          el('td', { className: 'r', textContent: q3(m.qty) }), el('td', { className: 'r', textContent: fmt(m.unit_cost) }), el('td', { className: 'r', textContent: q3(m.stock_after) }),
          el('td', { textContent: m.note || '' })))))));
  }

  // ---------- éditeur de lignes (achats / ventes) ----------
  function linesEditor(prods, lines, { priceLabel, priceOf, editable, onChange }) {
    const tbody = el('tbody'); const rows = [];
    const add = (l) => {
      const r = { prod: select([['', '— Produit —'], ...prods.map((x) => [x.id, `${x.ref} · ${x.name}`])], l.product_id || ''),
        qty: el('input', { type: 'number', min: 0, step: 'any', value: l.qty ?? 1 }), price: el('input', { type: 'number', min: 0, step: 'any', value: l.price ?? 0 }), tot: el('td', { className: 'r' }) };
      [r.prod, r.qty, r.price].forEach((n) => { n.disabled = !editable; n.oninput = n.onchange = () => { recalc(); onChange?.(); }; });
      r.prod.onchange = () => { const x = prods.find((p) => p.id === r.prod.value); if (x && !num(r.price.value)) r.price.value = priceOf(x); recalc(); onChange?.(); };
      const del = el('button', { type: 'button', className: 'ghost sm', textContent: '✕', 'aria-label': 'Retirer', disabled: !editable, onclick: () => { rows.splice(rows.indexOf(r), 1); tr.remove(); recalc(); onChange?.(); } });
      const tr = el('tr', {}, el('td', {}, r.prod), el('td', {}, r.qty), el('td', {}, r.price), r.tot, el('td', {}, del)); rows.push(r); tbody.append(tr);
    };
    const recalc = () => rows.forEach((r) => { r.tot.textContent = fmt(num(r.qty.value) * num(r.price.value)); });
    lines.forEach(add); recalc();
    const sum = () => rows.reduce((s, r) => s + num(r.qty.value) * num(r.price.value), 0);
    const data = () => rows.filter((r) => r.prod.value).map((r) => ({ product_id: r.prod.value, qty: num(r.qty.value), [priceLabel.key]: num(r.price.value) }));
    const node = el('div', {}, el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Produit', 'Qté', priceLabel.text, 'Total', ''].map((h) => el('th', { textContent: h })))), tbody)),
      editable && el('button', { type: 'button', className: 'ghost', textContent: '+ Ligne', onclick: () => add({ qty: 1, price: 0 }) }));
    return { node, sum, data, count: () => rows.length };
  }

  // ---------- Achats ----------
  async function ordersView() {
    go('orders');
    const { data, error } = await sb.from('mat_order_summary').select('*').order('created_at', { ascending: false }).limit(200);
    if (error) return fail(error);
    const sup = new Map((await parties('fournisseur')).map((s) => [s.id, s.name]));
    body.replaceChildren(el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Commande', onclick: () => orderEditor(null) })),
      el('div', { className: 'list' }, ...(data.length ? data.map((o) => el('button', { className: 'row', onclick: () => orderEditor(o.id) },
        el('strong', { textContent: `${o.number} · ${sup.get(o.supplier_id) || 'Fournisseur'}` }), el('small', { textContent: `${ORDER_ST[o.status]} · ${fmt(o.total)} · ${o.order_date}` }))) : [el('p', { textContent: 'Aucune commande.' })])));
  }

  async function orderEditor(id) {
    const [prods, sup] = await Promise.all([products(), parties('fournisseur')]);
    let o = { status: 'brouillon', supplier_id: '', order_date: today(), notes: '', number: 'Nouvelle' }; let lines = [{ qty: 1, price: 0 }];
    if (id) {
      const [a, b] = await Promise.all([sb.from('mat_orders').select('*').eq('id', id).single(), sb.from('mat_order_lines').select('*').eq('order_id', id)]);
      if (a.error || b.error) return fail(a.error || b.error);
      o = a.data; var rec = b.data; lines = b.data.map((l) => ({ product_id: l.product_id, qty: l.qty_ordered, price: l.unit_cost }));
    }
    const editable = canWrite && o.status === 'brouillon';
    const f = { supplier: select([['', '— Fournisseur —'], ...sup.map((s) => [s.id, s.name])], o.supplier_id || ''), date: el('input', { type: 'date', value: o.order_date }), notes: el('textarea', { rows: 2, maxLength: 1000, value: o.notes || '' }) };
    Object.values(f).forEach((n) => { n.disabled = !editable; });
    const total = el('div', { className: 'totals' });
    const ed = linesEditor(prods, lines, { priceLabel: { text: 'Coût unit. (F)', key: 'unit_cost' }, priceOf: (p) => Math.round(num(p.avg_cost)), editable, onChange: () => total.replaceChildren(el('div', {}, el('span', { textContent: 'Total HT' }), el('b', { textContent: fmt(ed.sum()) }))) });
    total.replaceChildren(el('div', {}, el('span', { textContent: 'Total HT' }), el('b', { textContent: fmt(ed.sum()) })));
    const recv = id && canWrite && ['commande', 'recu_partiel'].includes(o.status) ? receiveBox(o, rec, prods) : null;
    body.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      if (!ed.count() || !f.supplier.value) return fail({ message: 'Fournisseur et au moins une ligne requis' });
      act(sb.rpc('mat_save_order', { p_order: { id: id || '', supplier_id: f.supplier.value, order_date: f.date.value, notes: f.notes.value.trim() }, p_lines: ed.data() }), 'Brouillon enregistré', ordersView);
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Achats', onclick: ordersView }),
      el('h2', { textContent: `${o.number} · ${ORDER_ST[o.status]}` }),
      el('div', { className: 'grid3' }, field('Fournisseur', f.supplier), field('Date', f.date)), ed.node, total, field('Notes', f.notes),
      el('div', { className: 'actions' },
        editable && el('button', { type: 'submit', textContent: 'Enregistrer' }),
        editable && id && el('button', { type: 'button', textContent: 'Confirmer la commande', onclick: () => act(sb.rpc('mat_confirm_order', { p_id: id }), (r) => r === 'commande' ? 'Commande confirmée' : 'Soumise à validation', ordersView) }),
        canWrite && id && ['brouillon', 'en_validation', 'commande'].includes(o.status) && el('button', { type: 'button', className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler cette commande ?') && act(sb.rpc('mat_cancel_order', { p_id: id }), 'Commande annulée', ordersView) }))),
      recv);
  }

  function receiveBox(o, lines, prods) {
    const nm = new Map(prods.map((p) => [p.id, `${p.ref} · ${p.name}`]));
    const inputs = lines.map((l) => ({ l, i: el('input', { type: 'number', min: 0, max: num(l.qty_ordered) - num(l.qty_received), step: 'any', value: num(l.qty_ordered) - num(l.qty_received) }) }));
    return el('div', { className: 'form' }, el('h3', { textContent: 'Réception' }),
      ...inputs.map(({ l, i }) => el('label', {}, `${nm.get(l.product_id) || ''} — commandé ${q3(l.qty_ordered)}, déjà reçu ${q3(l.qty_received)}`, i)),
      el('button', { type: 'button', textContent: 'Valider la réception', onclick: () => act(sb.rpc('mat_receive', { p_order: o.id, p_lines: inputs.map(({ l, i }) => ({ line_id: l.id, qty: num(i.value) })) }), 'Réception enregistrée', ordersView) }));
  }

  // ---------- Ventes ----------
  async function salesView() {
    go('sales');
    const { data, error } = await sb.from('mat_sale_summary').select('*').order('created_at', { ascending: false }).limit(200);
    if (error) return fail(error);
    body.replaceChildren(el('div', { className: 'bar-top' }, el('span'), canWrite && el('button', { textContent: '+ Vente', onclick: () => saleEditor(null) })),
      el('div', { className: 'list' }, ...(data.length ? data.map((s) => el('button', { className: 'row', onclick: () => saleEditor(s.id) },
        el('strong', { textContent: `${s.number} · ${CHAN.find((c) => c[0] === s.channel)[1]}${s.delivery_number ? ' · ' + s.delivery_number : ''}` }),
        el('small', { textContent: `${SALE_ST[s.status]} · ${fmt(s.total)} · ${s.created_at.slice(0, 10)}` }))) : [el('p', { textContent: 'Aucune vente.' })])));
  }

  async function saleEditor(id) {
    const [prods, cust, pj] = await Promise.all([products(), parties('client'), sb.from('btp_projects').select('id,code,name').in('status', ['devis', 'en_cours']).order('created_at', { ascending: false }).limit(200)]);
    let s = { status: 'brouillon', channel: 'comptoir', tier: 'detail', customer_id: '', project_id: '', discount: 0, delivery_address: '', notes: '', number: 'Nouvelle' }; let lines = [{ qty: 1, price: 0 }];
    if (id) {
      const [a, b] = await Promise.all([sb.from('mat_sales').select('*').eq('id', id).single(), sb.from('mat_sale_lines').select('*').eq('sale_id', id)]);
      if (a.error || b.error) return fail(a.error || b.error);
      s = a.data; lines = b.data.map((l) => ({ product_id: l.product_id, qty: l.qty, price: l.unit_price }));
    }
    const editable = canWrite && s.status === 'brouillon';
    const f = { channel: select(CHAN, s.channel), tier: select([['detail', 'Détail'], ['gros', 'Grossiste']], s.tier),
      customer: select([['', '— Client comptoir —'], ...cust.map((c) => [c.id, c.name])], s.customer_id || ''),
      project: select([['', '— Chantier —'], ...(pj.data || []).map((p) => [p.id, `${p.code} ${p.name}`])], s.project_id || ''),
      discount: el('input', { type: 'number', min: 0, step: 1, value: s.discount }), addr: el('input', { maxLength: 300, value: s.delivery_address || '' }), notes: el('textarea', { rows: 2, maxLength: 1000, value: s.notes || '' }) };
    Object.values(f).forEach((n) => { n.disabled = !editable; });
    const priceOf = (p) => (f.channel.value === 'chantier_interne' ? Math.round(num(p.avg_cost)) : f.tier.value === 'gros' && num(p.wholesale_price) ? p.wholesale_price : p.sale_price);
    const total = el('div', { className: 'totals' });
    const paint = () => total.replaceChildren(el('div', {}, el('span', { textContent: 'Sous-total' }), el('b', { textContent: fmt(ed.sum()) })),
      el('div', {}, el('span', { textContent: 'Remise' }), el('b', { textContent: '− ' + fmt(f.discount.value) })), el('div', {}, el('span', { textContent: 'Net à payer' }), el('b', { textContent: fmt(ed.sum() - num(f.discount.value)) })));
    const ed = linesEditor(prods, lines, { priceLabel: { text: 'Prix unit. (F)', key: 'unit_price' }, priceOf, editable, onChange: paint });
    f.discount.oninput = paint; paint();
    const toggle = () => { const ci = f.channel.value === 'chantier_interne'; f.project.parentElement.hidden = !ci; f.addr.parentElement.hidden = f.channel.value === 'comptoir'; f.customer.parentElement.hidden = ci; };
    const projL = field('Chantier (interne)', f.project), addrL = field('Adresse de livraison', f.addr), custL = field('Client', f.customer);
    f.channel.onchange = toggle;
    const DV = { aucune: 'Aucun transport demandé', demandee: 'Transport demandé — en attente de chiffrage', confirmee: 'Transport confirmé — à planifier', planifiee: 'Transport planifié', en_cours: 'Livraison en cours', livree: 'Livrée par le transport', refusee: 'Transport refusé' };
    const transportLine = el('p', { className: 'muted' });
    const canShip = id && ['livraison', 'chantier_interne'].includes(s.channel) && ['confirme', 'livre'].includes(s.status);
    if (canShip) sb.rpc('ops_sales_delivery', { p_ids: [id] }).then(({ data }) => { const d = data?.[0]; transportLine.textContent = d ? `🚚 ${DV[d.state] || d.state}${d.order_number ? ' · ' + d.order_number : ''}${d.trips ? ` · ${d.delivered_trips}/${d.trips} voyage(s) livré(s)` : ''}` : ''; });
    body.replaceChildren(el('form', { className: 'form', onsubmit: async (e) => {
      e.preventDefault();
      if (!ed.count()) return fail({ message: 'Ajouter au moins une ligne' });
      const ci = f.channel.value === 'chantier_interne';
      act(sb.rpc('mat_save_sale', { p_sale: { id: id || '', channel: f.channel.value, tier: f.tier.value, customer_id: ci ? '' : f.customer.value, project_id: ci ? f.project.value : '',
        discount: num(f.discount.value), delivery_address: f.addr.value.trim(), notes: f.notes.value.trim() }, p_lines: ed.data() }), 'Brouillon enregistré', salesView);
    } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Ventes', onclick: salesView }),
      el('h2', { textContent: `${s.number} · ${SALE_ST[s.status]}${s.delivery_number ? ' · ' + s.delivery_number : ''}` }), transportLine,
      el('div', { className: 'grid3' }, field('Canal', f.channel), field('Tarif', f.tier)), custL, projL, addrL, ed.node,
      el('div', { className: 'grid3' }, field('Remise (F)', f.discount)), total, field('Notes', f.notes),
      el('div', { className: 'actions' },
        editable && el('button', { type: 'submit', textContent: 'Enregistrer' }),
        editable && id && el('button', { type: 'button', textContent: 'Confirmer', onclick: () => act(sb.rpc('mat_confirm_sale', { p_id: id }), (r) => ({ livre: 'Vente livrée', confirme: 'Stock réservé', en_validation: 'Remise soumise à validation' })[r] || 'OK', salesView) }),
        canWrite && id && s.status === 'confirme' && ['livraison', 'chantier_interne'].includes(s.channel) && el('button', { type: 'button', className: 'ghost', textContent: 'Demander un transport', onclick: () => act(sb.rpc('ops_sale_request_transport', { p_sale: id }), 'Demande de transport envoyée', salesView) }),
        canWrite && id && s.status === 'confirme' && el('button', { type: 'button', textContent: 'Marquer livrée (sortie de stock)', onclick: () => act(sb.rpc('mat_deliver_sale', { p_id: id }), 'Livraison enregistrée', salesView) }),
        canWrite && id && ['brouillon', 'en_validation', 'confirme'].includes(s.status) && el('button', { type: 'button', className: 'danger', textContent: 'Annuler', onclick: () => confirm('Annuler cette vente ?') && act(sb.rpc('mat_cancel_sale', { p_id: id }), 'Vente annulée', salesView) }),
        id && el('button', { type: 'button', className: 'ghost', textContent: 'Imprimer', onclick: () => print() }))));
    toggle();
  }

  ({ stock: stockView, orders: ordersView, sales: salesView }[tab] || stockView)();
}
