import { el, num, field, select, toast, today } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const inp = (o) => el('input', o);
const money = (v) => (v == null ? '—' : Number(v).toLocaleString('fr-FR') + ' F');
const ST = { ouvert: ['Ouvert', 'warn'], en_douane: ['En douane', 'warn'], dedouane: ['Dédouané', 'ok'], livre: ['Livré', 'ok'], clos: ['Clos', 'muted'], bloque: ['Bloqué', 'bad'], annule: ['Annulé', 'muted'] };
const EVT = { arrivee_frontiere: 'Arrivée frontière', depot_declaration: 'Dépôt déclaration', bon_a_enlever: 'Bon à enlever', sortie_frontiere: 'Sortie frontière', livraison: 'Livraison', blocage: 'Blocage', deblocage: 'Déblocage', cloture: 'Clôture', annulation: 'Annulation' };
const FEE = { droits_douane: 'Droits de douane', taxes: 'Taxes', frais_transit: 'Frais de transit', frais_frontiere: 'Frais de frontière', amende: 'Amende', surestaries: 'Surestaries', autre: 'Autre' };
const NEXT = { ouvert: ['arrivee_frontiere', 'depot_declaration', 'blocage', 'annulation'], en_douane: ['bon_a_enlever', 'blocage'], dedouane: ['sortie_frontiere', 'livraison', 'blocage'], livre: ['cloture'], bloque: ['deblocage', 'annulation'], clos: [], annule: [] };
const tag = (s) => el('span', { className: 'badge b-' + ST[s][1], textContent: ST[s][0] });

export async function render(ctx, id) {
  const { sb, canWrite, admin, level, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const write = canWrite && level !== 'read';
  const list = await sb.from('trp_transit_summary').select('*').order('created_at', { ascending: false }).limit(200);
  if (list.error) throw list.error;
  const cur = list.data.find((f) => f.id === id);

  if (cur) {
    const [docs, ev, fees, types] = await Promise.all([
      sb.from('trp_transit_docs').select('*, trp_transit_doc_types(label,required)').eq('file_id', cur.id).order('updated_at'),
      sb.from('trp_transit_events').select('*').eq('file_id', cur.id).order('at'),
      sb.from('trp_transit_fees').select('*').eq('file_id', cur.id).order('created_at'),
      sb.from('trp_transit_doc_types').select('id,label').eq('active', true).order('label')]);
    for (const r of [docs, ev, fees, types]) if (r.error) throw r.error;
    const open = !['clos', 'annule'].includes(cur.status);
    const advance = (k) => { const need = ['blocage', 'annulation'].includes(k); const n = need ? prompt('Motif') : null; if (need && !n) return; run(sb.rpc('trp_transit_advance', { p_file: cur.id, p_kind: k, p_note: n }), EVT[k]); };
    const dec = inp({ maxLength: 60, value: cur.declaration_no || '', placeholder: 'N° déclaration', ariaLabel: 'Déclaration' }), man = inp({ maxLength: 60, value: cur.manifest_no || '', placeholder: 'N° manifeste', ariaLabel: 'Manifeste' });
    const dt = select(types.data.map((t) => [t.id, t.label]), types.data[0]?.id), dref = inp({ maxLength: 80, placeholder: 'Référence', ariaLabel: 'Référence' }), dexp = inp({ type: 'date', ariaLabel: 'Expiration' }), dst = select([['recu', 'Reçue'], ['valide', 'Validée'], ['rejete', 'Rejetée']], 'valide');
    const fk = select(Object.entries(FEE), 'droits_douane'), fa = inp({ type: 'number', min: 1, step: 1, required: true, placeholder: 'Montant', ariaLabel: 'Montant' }), fp = select([['societe', 'Payé par la société'], ['client', 'Pour le client']], 'societe');
    const fr = inp({ type: 'checkbox', ariaLabel: 'Refacturable' });
    return el('div', {}, el('a', { href: '#/transit', textContent: '← Dossiers' }),
      el('div', { className: 'kpis' }, kpi('Dossier', cur.number), kpi('Statut', ST[cur.status][0]), kpi('Pièces exigées', `${cur.docs_valid}/${cur.docs_required}`, { tone: cur.docs_valid < cur.docs_required ? 'warn' : 'ok' }),
        kpi('Frais impayés', money(cur.fees_unpaid), { tone: Number(cur.fees_unpaid) ? 'warn' : 'ok' }), kpi('Heures frontière', cur.border_hours == null ? '—' : cur.border_hours + ' h')),
      el('p', { textContent: `${cur.direction} · ${cur.origin_country} → ${cur.destination_country} · ${cur.goods_desc}${cur.border_post ? ' · poste ' + cur.border_post : ''}` }),
      write && open && el('div', { className: 'actions' }, ...NEXT[cur.status].map((k) => el('button', { type: 'button', className: ['blocage', 'annulation'].includes(k) ? 'danger' : '', textContent: EVT[k], onclick: () => advance(k) }))),
      write && open && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_transit_set_refs', { p_file: cur.id, p_declaration: dec.value, p_manifest: man.value }), 'Références enregistrées'); } }, dec, man, el('button', { type: 'submit', textContent: 'Enregistrer' })),
      section('Pièces', write && open && types.data.length > 0 && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
        run(sb.rpc('trp_transit_doc_set', { p_file: cur.id, p_type: dt.value, p_reference: dref.value || null, p_issued: null, p_expires: dexp.value || null, p_status: dst.value }), 'Pièce enregistrée'); } }, dt, dref, dexp, dst, el('button', { type: 'submit', textContent: 'Enregistrer' })),
        docs.data.length ? table(['Pièce', 'Exigée', 'Référence', 'Expiration', 'Statut'], docs.data.map((d) => el('tr', {}, el('td', { textContent: d.trp_transit_doc_types.label }), el('td', { textContent: d.trp_transit_doc_types.required ? 'Oui' : 'Non' }),
          el('td', { textContent: d.reference || '—' }), el('td', { textContent: d.expires_on || '—' }), el('td', { textContent: d.status })))) : empty('Aucune pièce.', '📎')),
      section('Frais', write && open && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_transit_fee_add', { p_file: cur.id, p_kind: fk.value, p_amount: num(fa.value), p_payer: fp.value, p_reinvoice: fr.checked, p_note: null }), 'Frais ajouté'); } },
        fk, fa, fp, el('label', {}, fr, ' Refacturable'), el('button', { type: 'submit', textContent: 'Ajouter' })),
        fees.data.length ? table(['Frais', 'Montant', 'Payeur', 'Refacturable', 'Payé le', ''], fees.data.map((x) => el('tr', {}, el('td', { textContent: FEE[x.kind] }), el('td', { textContent: money(x.amount) }), el('td', { textContent: x.payer }),
          el('td', { textContent: x.reinvoice ? 'Oui' : 'Non' }), el('td', { textContent: x.paid_on || '—' }), el('td', {}, write && !x.paid_on && el('button', { type: 'button', textContent: 'Marquer payé', onclick: () => run(sb.rpc('trp_transit_fee_pay', { p_fee: x.id, p_on: today() }), 'Frais payé') }))))) : empty('Aucun frais.', '💶')),
      section('Journal', ev.data.length ? table(['Date', 'Événement', 'Statut', 'Note'], ev.data.map((e) => el('tr', {}, el('td', { textContent: new Date(e.at).toLocaleString('fr-FR') }), el('td', { textContent: EVT[e.kind] }), el('td', { textContent: e.status_after }), el('td', { textContent: e.note || '' })))) : empty('Aucun événement.')));
  }

  const [cs, tr] = await Promise.all([sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500), sb.from('trp_trips').select('id,number,origin,destination').in('status', ['planifie', 'en_cours']).order('trip_date').limit(100)]);
  for (const r of [cs, tr]) if (r.error) throw r.error;
  const f = { dir: select([['import', 'Import'], ['export', 'Export'], ['transit', 'Transit']], 'import'), o: inp({ minLength: 2, maxLength: 60, required: true, placeholder: 'Pays d’origine', ariaLabel: 'Origine' }), d: inp({ minLength: 2, maxLength: 60, required: true, placeholder: 'Pays de destination', ariaLabel: 'Destination' }),
    g: inp({ minLength: 3, maxLength: 300, required: true, placeholder: 'Marchandise', ariaLabel: 'Marchandise' }), c: select([['', '— Client —'], ...cs.data.map((c) => [c.id, c.name])], ''), t: select([['', '— Voyage —'], ...tr.data.map((t) => [t.id, `${t.number || ''} ${t.origin} → ${t.destination}`.trim()])], ''),
    b: inp({ maxLength: 120, placeholder: 'Poste frontière', ariaLabel: 'Poste' }), v: inp({ type: 'number', min: 0, step: 1, placeholder: 'Valeur marchandise (F)', ariaLabel: 'Valeur' }) };
  const form = write && el('form', { className: 'form', onsubmit: async (e) => { e.preventDefault();
    const { data, error } = await sb.rpc('trp_transit_open', { p_direction: f.dir.value, p_origin: f.o.value, p_dest: f.d.value, p_goods: f.g.value, p_customer: f.c.value || null, p_order: null, p_trip: f.t.value || null, p_border: f.b.value || null, p_office: null, p_regime: null, p_value: f.v.value === '' ? null : num(f.v.value) });
    if (error) return fail(error); location.hash = '#/transit/' + data; } },
    el('div', { className: 'grid3' }, field('Sens', f.dir), field('Origine', f.o), field('Destination', f.d)), el('div', { className: 'grid3' }, field('Marchandise', f.g), field('Client', f.c), field('Voyage', f.t)), el('div', { className: 'grid3' }, field('Poste frontière', f.b), field('Valeur', f.v)),
    el('button', { type: 'submit', textContent: 'Ouvrir le dossier' }));
  const seed = admin && el('button', { type: 'button', className: 'ghost', textContent: 'Créer le jeu de pièces de départ (indicatif)', onclick: () => run(sb.rpc('trp_transit_seed_doctypes'), 'Pièces créées') });
  const act = list.data.filter((x) => !['clos', 'annule'].includes(x.status));
  return el('div', {},
    el('div', { className: 'kpis' }, kpi('Dossiers en cours', String(act.length)), kpi('Bloqués', String(act.filter((x) => x.status === 'bloque').length), { tone: act.some((x) => x.status === 'bloque') ? 'bad' : 'ok' }),
      kpi('Frais impayés', money(act.reduce((s, x) => s + Number(x.fees_unpaid), 0)))),
    section('Dossiers de transit', form, seed, list.data.length ? table(['N°', 'Sens', 'Trajet', 'Marchandise', 'Pièces', 'Frais impayés', 'Statut'], list.data.map((x) => el('tr', {},
      el('td', {}, el('a', { href: '#/transit/' + x.id, textContent: x.number })), el('td', { textContent: x.direction }), el('td', { textContent: `${x.origin_country} → ${x.destination_country}` }), el('td', { textContent: x.goods_desc }),
      el('td', { textContent: `${x.docs_valid}/${x.docs_required}` }), el('td', { textContent: money(x.fees_unpaid) }), el('td', {}, tag(x.status))))) : empty('Aucun dossier de transit.', '🛂')));
}
