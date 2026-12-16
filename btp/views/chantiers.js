import { el, num, fmt, field, select, toast, downloadCsv } from '../../js/ui.js';
import { KINDS, STATUS, badge, label, meter, pct, empty, today } from './common.js';

export async function render(ctx) {
  const { sb, canWrite, fail, query } = ctx;
  const { data, error } = await sb.from('btp_project_summary').select('*').order('created_at', { ascending: false }).limit(500);
  if (error) throw error;
  const { data: phs } = await sb.from('btp_phases').select('project_id, end_date, progress').limit(3000);
  const t = today();
  const lateIds = new Set((phs || []).filter((x) => x.end_date && x.end_date < t && num(x.progress) < 100).map((x) => x.project_id));
  let filter = query.get('s') || 'actifs';
  const q = el('input', { type: 'search', placeholder: 'Rechercher code, nom, client, adresse…', ariaLabel: 'Rechercher' });
  const chips = el('div', { className: 'chips' });
  const list = el('div', { className: 'cards' });
  const FILTERS = [['actifs', 'Actifs'], ['tous', 'Tous'], ...STATUS.filter((s) => s[0] !== 'en_cours')];
  const draw = () => {
    const v = q.value.trim().toLowerCase();
    const rows = data.filter((p) => (filter === 'tous' || (filter === 'actifs' ? ['devis', 'en_cours', 'suspendu'].includes(p.status) : p.status === filter))
      && (!v || `${p.code} ${p.name} ${p.client_name || ''} ${p.site_address || ''}`.toLowerCase().includes(v)));
    chips.replaceChildren(...FILTERS.map(([k, l]) => el('button', { type: 'button', className: 'chip' + (filter === k ? ' on' : ''), textContent: `${l} (${data.filter((p) => k === 'tous' || (k === 'actifs' ? ['devis', 'en_cours', 'suspendu'].includes(p.status) : p.status === k)).length})`, onclick: () => { filter = k; draw(); } })));
    list.replaceChildren(...(rows.length ? rows.map((p) => {
      const over = num(p.budget) > 0 && num(p.spent) > num(p.budget);
      return el('a', { className: 'card-p', href: `#/chantier/${p.id}` },
        el('div', { className: 'row-h' }, el('strong', { textContent: `${p.code} · ${p.name}` }), badge(STATUS, p.status)),
        el('small', { className: 'muted', textContent: `${p.client_name || '—'} · ${label(KINDS, p.kind)}${p.site_address ? ' · ' + p.site_address : ''}` }),
        el('div', { className: 'two' }, el('div', {}, el('small', { textContent: 'Avancement ' + p.progress + ' %' }), meter(p.progress, 100, false)),
          el('div', {}, el('small', { textContent: `Budget ${pct(p.spent, p.budget)} %` }), meter(p.spent, p.budget))),
        el('small', { className: over ? 'bad' : 'muted', textContent: `${fmt(p.spent)} / ${fmt(p.budget)}${over ? ' — dépassement' : ''}${lateIds.has(p.id) ? ' · ⚠ phase en retard' : ''}` }));
    }) : [empty('Aucun chantier ne correspond.', '🔎')]));
  };
  q.oninput = draw;
  draw();

  const wrap = el('div', { className: 'page' },
    el('header', { className: 'page-h' }, el('h1', { textContent: 'Chantiers' }),
      el('div', { className: 'hactions' },
        el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Code', 'Nom', 'Client', 'Statut', 'Budget', 'Dépensé', 'Avancement %'], ...data.map((p) => [p.code, p.name, p.client_name || '', label(STATUS, p.status), p.budget, p.spent, p.progress])], 'chantiers.csv') }),
        canWrite && el('button', { textContent: '+ Nouveau chantier', onclick: () => form() }))),
    q, chips, list);

  function form() {
    const f = {
      name: el('input', { required: true, minLength: 2, maxLength: 160 }), client_name: el('input', { maxLength: 160 }), client_phone: el('input', { type: 'tel', maxLength: 30 }),
      site_address: el('input', { maxLength: 300 }), kind: select(KINDS, 'villa'), budget: el('input', { type: 'number', min: 0, step: 1, value: 0 }), start_date: el('input', { type: 'date' }), end_date: el('input', { type: 'date' })
    };
    const dlg = el('div', { className: 'modal', role: 'dialog', ariaModal: 'true' }, el('form', { className: 'form sheet', onsubmit: async (e) => {
      e.preventDefault();
      const row = Object.fromEntries(Object.entries(f).map(([k, n]) => [k, n.value.trim() || null]));
      row.budget = num(f.budget.value);
      const { data: r, error: er } = await sb.from('btp_projects').insert(row).select('id').single();
      if (er) return fail(er);
      toast('Chantier créé');
      dlg.remove();
      location.hash = `#/chantier/${r.id}`;
    } }, el('h2', { textContent: 'Nouveau chantier' }), field('Nom du chantier', f.name), field('Client', f.client_name), field('Téléphone', f.client_phone), field('Adresse du site', f.site_address),
      el('div', { className: 'grid3' }, field('Type', f.kind), field('Budget (F CFA)', f.budget), field('Début', f.start_date), field('Fin prévue', f.end_date)),
      el('div', { className: 'actions' }, el('button', { type: 'submit', textContent: 'Créer le chantier' }), el('button', { type: 'button', className: 'ghost', textContent: 'Annuler', onclick: () => dlg.remove() }))));
    document.body.append(dlg);
    f.name.focus();
  }
  if (query.get('new') && canWrite) setTimeout(form, 0);
  return wrap;
}
