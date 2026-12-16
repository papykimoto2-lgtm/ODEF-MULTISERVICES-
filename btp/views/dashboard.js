import { el, num, fmt } from '../../js/ui.js';
import { kpi, meter, bars, section, empty, badge, STATUS, CATS, label, today, pct } from './common.js';

export async function render({ sb, canWrite, tenant, fail }) {
  const since = new Date(Date.now() - 365 * 864e5).toISOString().slice(0, 10);
  const [pj, fv, ph, qs, rs, ex] = await Promise.all([
    sb.from('btp_project_summary').select('*').limit(500),
    sb.from('btp_finance_view').select('*').limit(500),
    sb.from('btp_phases').select('id, project_id, name, end_date, progress').limit(3000),
    sb.from('btp_quote_summary').select('*').limit(500),
    sb.from('btp_reserves').select('id, project_id, label, due_date, status').eq('status', 'ouverte').limit(500),
    sb.from('btp_expenses').select('category, amount').gte('spent_on', since).limit(10000)
  ]);
  const bad = [pj, fv, ph, qs, rs, ex].find((r) => r.error);
  if (bad) throw bad.error;
  const fin = new Map(fv.data.map((f) => [f.project_id, f]));
  const active = pj.data.filter((p) => p.status === 'en_cours');
  const sum = (arr, f) => arr.reduce((s, x) => s + num(f(x)), 0);
  const fa = (p) => fin.get(p.id) || {};
  const name = new Map(pj.data.map((p) => [p.id, `${p.code} · ${p.name}`]));
  const t = today();

  const over = active.filter((p) => num(p.budget) > 0 && num(p.spent) > num(p.budget));
  const late = ph.data.filter((x) => x.end_date && x.end_date < t && num(x.progress) < 100 && active.some((p) => p.id === x.project_id));
  const resLate = rs.data.filter((r) => r.due_date && r.due_date < t);
  const toInvoice = pj.data.filter((p) => num(fa(p).sit_to_invoice) > 0);
  const quotesOpen = qs.data.filter((q) => q.status === 'envoye');
  const expired = quotesOpen.filter((q) => q.valid_until && q.valid_until < t);
  const qHt = (q) => num(q.debourse) * num(q.coef);

  const alerts = [
    ...over.map((p) => ['danger', `Budget dépassé : ${p.code} · ${p.name} (${fmt(p.spent)} / ${fmt(p.budget)})`, `#/chantier/${p.id}`]),
    ...[...new Set(late.map((x) => x.project_id))].map((id) => ['warn', `Phases en retard : ${name.get(id)} (${late.filter((x) => x.project_id === id).map((x) => x.name).join(', ')})`, `#/chantier/${id}/plan`]),
    ...toInvoice.map((p) => ['info', `Situation(s) à facturer : ${p.code} · ${p.name}`, `#/chantier/${p.id}/sit`]),
    ...resLate.map((r) => ['warn', `Réserve échue : ${r.label} — ${name.get(r.project_id) || ''}`, `#/chantier/${r.project_id}/rec`]),
    ...expired.map((q) => ['warn', `Devis expiré : ${q.number} · ${q.client_name}`, `#/devis/${q.id}`])
  ];

  const byCat = CATS.map(([c, l]) => [l, ex.data.filter((x) => x.category === c).reduce((s, x) => s + num(x.amount), 0)]).filter((r) => r[1] > 0);
  const top = [...active].sort((a, b) => num(b.budget) - num(a.budget)).slice(0, 6);

  return el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('div', {}, el('h1', { textContent: 'Tableau de bord BTP' }), el('p', { className: 'muted', textContent: tenant })),
      canWrite && el('a', { className: 'btnlink', href: '#/chantiers?new=1', textContent: '+ Nouveau chantier' })),
    el('div', { className: 'kpis' },
      kpi('Chantiers en cours', String(active.length), { href: '#/chantiers', sub: `${pj.data.length} au total` }),
      kpi('Marchés en cours (HT)', fmt(sum(active, (p) => fa(p).contract_amount))),
      kpi('Facturé HT', fmt(sum(pj.data, (p) => fa(p).billed_ht))),
      kpi('Dépensé', fmt(sum(active, (p) => p.spent)), { sub: `budget ${fmt(sum(active, (p) => p.budget))}` }),
      kpi('Marge réelle', fmt(sum(active, (p) => fa(p).margin_actual)), { tone: sum(active, (p) => fa(p).margin_actual) < 0 ? 'bad' : 'good' }),
      kpi('Retenues tenues', fmt(sum(pj.data, (p) => fa(p).retention_held))),
      kpi('Devis en attente', String(quotesOpen.length), { href: '#/devis', sub: fmt(quotesOpen.reduce((s, q) => s + qHt(q), 0)) + ' HT' }),
      kpi('Réserves ouvertes', String(rs.data.length), { tone: resLate.length ? 'bad' : '' })),
    section(`Alertes (${alerts.length})`, alerts.length
      ? el('ul', { className: 'alerts' }, alerts.slice(0, 12).map(([lv, txt, href]) => el('li', { className: 'al-' + lv }, el('a', { href, textContent: txt }))))
      : empty('Rien à signaler.', '✅')),
    el('div', { className: 'cols' },
      section('Budget vs dépensé — chantiers en cours', top.length ? el('div', {}, ...top.map((p) => el('a', { className: 'mini', href: `#/chantier/${p.id}` },
        el('div', { className: 'mini-h' }, el('b', { textContent: `${p.code} · ${p.name}` }), el('small', { textContent: `${pct(p.spent, p.budget)} %` })), meter(p.spent, p.budget),
        el('small', { className: 'muted', textContent: `${fmt(p.spent)} / ${fmt(p.budget)} · avancement ${p.progress} %` })))) : empty('Aucun chantier en cours.', '🏗️')),
      section('Dépenses 12 mois par catégorie', byCat.length ? bars(byCat) : empty('Aucune dépense.', '🧾'))),
    section('Derniers chantiers', pj.data.length ? el('div', { className: 'list' }, [...pj.data].sort((a, b) => String(b.created_at).localeCompare(String(a.created_at))).slice(0, 5).map((p) =>
      el('a', { className: 'row', href: `#/chantier/${p.id}` }, el('div', { className: 'row-h' }, el('strong', { textContent: `${p.code} · ${p.name}` }), badge(STATUS, p.status)),
        el('small', { textContent: `${p.client_name || '—'} · ${label(STATUS, p.status)}` })))) : empty('Créez votre premier chantier.', '🚧')));
}
