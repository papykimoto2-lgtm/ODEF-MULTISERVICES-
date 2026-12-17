import { el, num, field, select, toast, today } from '../../js/ui.js';
import { kpi, section, empty, table } from '../../btp/views/common.js';

const inp = (o) => el('input', o);
const money = (v) => (v == null ? '—' : Number(v).toLocaleString('fr-FR') + ' F');
const BASIS = { voyage: 'Forfait voyage', tonne: 'Par tonne', km: 'Par km', tonne_km: 'Par tonne-km' };
const tag = (t, tone) => el('span', { className: 'badge b-' + tone, textContent: t });

export async function render(ctx, id) {
  const { sb, canWrite, admin, level, fail } = ctx;
  const run = async (p, ok) => { const { error } = await p; error ? fail(error) : (toast(ok), ctx.reload()); };
  const [ct, fp, cs] = await Promise.all([
    sb.from('trp_contract_view').select('*').order('created_at', { ascending: false }).limit(200),
    sb.from('trp_fuel_prices').select('*').order('effective_date', { ascending: false }).limit(12),
    sb.from('parties').select('id,name').contains('roles', ['client']).eq('active', true).order('name').limit(500)]);
  for (const r of [ct, fp, cs]) if (r.error) throw r.error;
  const cur = ct.data.find((c) => c.id === id);
  const write = canWrite && level !== 'read';

  if (cur) {
    const ln = await sb.from('trp_rate_lines').select('*').eq('contract_id', cur.id).order('id');
    if (ln.error) throw ln.error;
    const f = { o: inp({ maxLength: 120, placeholder: 'Origine (vide = toutes)', ariaLabel: 'Origine' }), d: inp({ maxLength: 120, placeholder: 'Destination (vide = toutes)', ariaLabel: 'Destination' }),
      b: select(Object.entries(BASIS), 'tonne'), p: inp({ type: 'number', min: 0.01, step: 'any', required: true, placeholder: 'Prix unitaire', ariaLabel: 'Prix' }), m: inp({ type: 'number', min: 0, step: 1, placeholder: 'Minimum de perception', ariaLabel: 'Minimum' }) };
    const editable = cur.status === 'brouillon' && write;
    const form = editable && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault();
      run(sb.rpc('trp_rate_save', { p_contract: cur.id, p_origin: f.o.value || null, p_destination: f.d.value || null, p_basis: f.b.value, p_price: num(f.p.value), p_min: f.m.value === '' ? 0 : num(f.m.value), p_kind: null }), 'Ligne ajoutée'); } },
      f.o, f.d, f.b, f.p, f.m, el('button', { type: 'submit', textContent: 'Ajouter' }));
    const q = { o: inp({ placeholder: 'Origine', ariaLabel: 'Origine' }), d: inp({ placeholder: 'Destination', ariaLabel: 'Destination' }), t: inp({ type: 'number', min: 0, step: 'any', placeholder: 'Tonnes' }), k: inp({ type: 'number', min: 0, step: 'any', placeholder: 'Km' }), out: el('output', { textContent: '' }) };
    const sim = cur.status === 'actif' && el('form', { className: 'inline wrap', onsubmit: async (e) => { e.preventDefault();
      const { data, error } = await sb.rpc('trp_contract_quote', { p_customer: cur.customer_id, p_origin: q.o.value, p_destination: q.d.value, p_tonnes: q.t.value === '' ? null : num(q.t.value), p_km: q.k.value === '' ? null : num(q.k.value) });
      q.out.textContent = error ? error.message : `Base ${money(data.base)}${data.minimum_applied ? ' (minimum)' : ''} + carburant ${money(data.fuel_surcharge)} (${data.fuel_pct} %) = ${money(data.total)}`; } },
      q.o, q.d, q.t, q.k, el('button', { type: 'submit', textContent: 'Simuler' }), q.out);
    return el('div', {}, el('a', { href: '#/tarifs', textContent: '← Contrats' }),
      el('div', { className: 'kpis' }, kpi('Contrat', cur.number || 'Brouillon'), kpi('Client', cur.customer_name), kpi('Période', `${cur.valid_from} → ${cur.valid_to}`), kpi('Indexation carburant', cur.fuel_share > 0 ? `${Math.round(cur.fuel_share * 100)} % (base ${cur.fuel_base} F/L)` : 'Aucune')),
      section('Grille tarifaire', form, ln.data.length ? table(['Origine', 'Destination', 'Base', 'Prix unitaire', 'Minimum', ''], ln.data.map((l) => el('tr', {},
        el('td', { textContent: l.origin || '— toutes —' }), el('td', { textContent: l.destination || '— toutes —' }), el('td', { textContent: BASIS[l.basis] }), el('td', { textContent: money(l.unit_price) }), el('td', { textContent: money(l.min_charge) }),
        el('td', {}, editable && el('button', { type: 'button', textContent: 'Retirer', onclick: () => run(sb.rpc('trp_rate_delete', { p_id: l.id }), 'Ligne retirée') }))))) : empty('Aucune ligne.', '📋')),
      cur.status === 'brouillon' && admin && el('button', { type: 'button', textContent: 'Activer le contrat', onclick: () => run(sb.rpc('trp_contract_activate', { p_id: cur.id }), 'Contrat activé') }),
      cur.status === 'actif' && admin && el('button', { type: 'button', textContent: 'Clore le contrat', onclick: () => { const n = prompt('Motif de clôture'); if (n) run(sb.rpc('trp_contract_close', { p_id: cur.id, p_note: n }), 'Contrat clos'); } }),
      sim && section('Simulateur', sim));
  }

  const f = { c: select(cs.data.map((c) => [c.id, c.name]), cs.data[0]?.id), l: inp({ maxLength: 160, required: true, minLength: 3, placeholder: 'Libellé du contrat', ariaLabel: 'Libellé' }), a: inp({ type: 'date', value: today(), required: true }), b: inp({ type: 'date', required: true }),
    fb: inp({ type: 'number', min: 0.01, step: 'any', placeholder: 'Gasoil de référence (F/L)', ariaLabel: 'Indice de base' }), fs: inp({ type: 'number', min: 0, max: 100, step: 1, value: 0, ariaLabel: 'Part indexée (%)' }) };
  const form = write && el('form', { className: 'form', onsubmit: async (e) => { e.preventDefault();
    const { data, error } = await sb.rpc('trp_contract_save', { p_id: null, p_customer: f.c.value, p_label: f.l.value, p_from: f.a.value, p_to: f.b.value, p_fuel_base: f.fb.value === '' ? null : num(f.fb.value), p_fuel_share: num(f.fs.value) / 100 });
    if (error) return fail(error); location.hash = '#/tarifs/' + data; } },
    el('div', { className: 'grid3' }, field('Client', f.c), field('Libellé', f.l), field('Début', f.a)), el('div', { className: 'grid3' }, field('Fin', f.b), field('Indice de base (F/L)', f.fb), field('Part indexée (%)', f.fs)),
    el('button', { type: 'submit', textContent: 'Créer le contrat (brouillon)' }));
  const fu = { d: inp({ type: 'date', value: today(), max: today(), required: true }), p: inp({ type: 'number', min: 0.01, step: 'any', required: true, placeholder: 'Prix du gasoil (F/L)', ariaLabel: 'Prix' }), s: inp({ maxLength: 200, required: true, minLength: 3, placeholder: 'Source du relevé', ariaLabel: 'Source' }) };
  const fuelForm = admin && el('form', { className: 'inline wrap', onsubmit: (e) => { e.preventDefault(); run(sb.rpc('trp_fuel_price_set', { p_date: fu.d.value, p_price: num(fu.p.value), p_source: fu.s.value }), 'Indice enregistré'); } },
    fu.d, fu.p, fu.s, el('button', { type: 'submit', textContent: 'Enregistrer' }));
  const ST = { brouillon: 'warn', actif: 'ok', clos: 'muted' };
  return el('div', {},
    el('div', { className: 'kpis' }, kpi('Contrats actifs', String(ct.data.filter((c) => c.status === 'actif').length)), kpi('Brouillons', String(ct.data.filter((c) => c.status === 'brouillon').length)),
      kpi('Gasoil (dernier indice)', fp.data[0] ? fp.data[0].price + ' F/L' : '—', { sub: fp.data[0]?.effective_date || 'À renseigner' })),
    section('Contrats clients', form, ct.data.length ? table(['N°', 'Client', 'Libellé', 'Période', 'Lignes', 'Statut'], ct.data.map((c) => el('tr', {},
      el('td', {}, el('a', { href: '#/tarifs/' + c.id, textContent: c.number || 'Brouillon' })), el('td', { textContent: c.customer_name }), el('td', { textContent: c.label }), el('td', { textContent: `${c.valid_from} → ${c.valid_to}` }),
      el('td', { textContent: c.lines_count }), el('td', {}, tag(c.status, ST[c.status]))))) : empty('Aucun contrat.', '📑')),
    section('Indice carburant', fuelForm, fp.data.length ? table(['Date', 'Prix (F/L)', 'Source'], fp.data.map((x) => el('tr', {}, el('td', { textContent: x.effective_date }), el('td', { textContent: x.price }), el('td', { textContent: x.source })))) : empty('Aucun indice saisi.', '⛽')));
}
