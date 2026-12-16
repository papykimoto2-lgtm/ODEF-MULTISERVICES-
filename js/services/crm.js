import { el, num, fmt, field, toast, select, today, downloadCsv, tidy } from '../ui.js';

const SRC = [['whatsapp', 'WhatsApp'], ['facebook', 'Facebook'], ['instagram', 'Instagram'], ['linkedin', 'LinkedIn'], ['terrain', 'Terrain'], ['recommandation', 'Recommandation'], ['site', 'Site web'], ['appel', 'Appel'], ['autre', 'Autre']];
const ACT = [['appel', 'Appel'], ['whatsapp', 'WhatsApp'], ['email', 'Email'], ['visite', 'Visite'], ['note', 'Note'], ['rappel', 'Rappel']];
const RANK = { owner: 4, admin: 3, manager: 2, user: 1 };
const waNum = (p) => { const d = String(p || '').replace(/\D/g, ''); return d.length === 10 ? '225' + d : d; };
const fill = (t, l) => String(t).replaceAll('{{nom}}', l.name || '').replaceAll('{{entreprise}}', l.company || '');

export async function mount(root, { sb, uid, role }) {
  const rank = RANK[role] || 1;
  const body = tidy(el('div')); const tabs = el('nav', { className: 'tabs' }); root.replaceChildren(tabs, body);
  const fail = (e) => toast(e?.message || 'Erreur', true);
  const act = async (p, ok, after) => { const { error } = await p; error ? fail(error) : (toast(ok), after()); };
  const go = (k) => tabs.replaceChildren(...[['pipe', 'Pipeline', pipeline], rank >= 2 && ['ana', 'Analyse', analyse], rank >= 2 && ['tpl', 'Modèles', templates]].filter(Boolean).map(([id, l, fn]) => el('button', { className: 'tab' + (id === k ? ' on' : ''), textContent: l, onclick: fn })));
  const kpi = (l, v, bad) => el('div', { className: 'kpi' + (bad ? ' bad' : '') }, el('small', { textContent: l }), el('b', { textContent: v }));
  const stages = async () => {
    let r = await sb.from('crm_stages').select('*').eq('active', true).order('sort');
    if (!(r.data || []).length && rank >= 3) { await sb.rpc('crm_init'); r = await sb.from('crm_stages').select('*').eq('active', true).order('sort'); }
    return r.data || [];
  };

  async function pipeline() {
    go('pipe'); const st = await stages(); if (!st.length) { body.replaceChildren(el('p', { className: 'muted', textContent: 'Pipeline non initialisé : demandez à un administrateur.' })); return; }
    const { data, error } = await sb.from('crm_lead_view').select('*').order('created_at', { ascending: false }).limit(500); if (error) return fail(error);
    const q = el('input', { type: 'search', placeholder: 'Rechercher…', maxLength: 60 });
    const draw = () => {
      const f = q.value.trim().toLowerCase(); const rows = data.filter((l) => !f || `${l.name} ${l.company || ''} ${l.phone || ''}`.toLowerCase().includes(f));
      list.replaceChildren(...st.map((s) => { const ls = rows.filter((l) => l.stage_id === s.id);
        return el('details', { open: ls.length > 0 && !['won', 'lost'].includes(s.kind) }, el('summary', { textContent: `${s.label} · ${ls.length} · ${fmt(ls.reduce((a, l) => a + num(l.est_amount), 0))}` }),
          el('div', { className: 'list' }, ls.map((l) => el('button', { className: 'row' + (l.overdue ? ' lowrow' : ''), onclick: () => lead(l) },
            el('strong', { textContent: `${l.name}${l.company ? ' · ' + l.company : ''}` }), el('small', { textContent: `${l.pole} · ${fmt(l.est_amount)} · ${l.owner_name || '—'}${l.next_action_date ? ' · relance ' + l.next_action_date : ''}${l.overdue ? ' ⚠' : ''}` }))))); }));
    };
    const list = el('div'); q.oninput = draw;
    body.replaceChildren(el('div', { className: 'kpis' }, kpi('Opportunités ouvertes', String(data.filter((l) => ['open', 'quote'].includes(l.stage_kind)).length)), kpi('Relances en retard', String(data.filter((l) => l.overdue).length), data.some((l) => l.overdue)),
      kpi('Pipeline', fmt(data.filter((l) => ['open', 'quote'].includes(l.stage_kind)).reduce((a, l) => a + num(l.est_amount), 0)))),
      el('div', { className: 'bar-top' }, q, el('button', { textContent: '+ Prospect', onclick: () => leadForm(null) })), list,
      el('button', { className: 'ghost', textContent: 'Exporter CSV', onclick: () => downloadCsv([['Nom', 'Entreprise', 'Téléphone', 'Activité', 'Étape', 'Montant', 'Responsable', 'Relance'], ...data.map((l) => [l.name, l.company ?? '', l.phone ?? '', l.pole, l.stage_label, l.est_amount, l.owner_name ?? '', l.next_action_date ?? ''])], 'prospects.csv') })); draw();
  }

  async function leadForm(l) {
    const { data: mods } = await sb.from('tenant_modules').select('module_code'); const { data: users } = rank >= 2 ? await sb.from('profiles').select('id,full_name,role').eq('active', true) : { data: [] };
    const f = { name: el('input', { value: l?.name || '', required: true, minLength: 2, maxLength: 160 }), co: el('input', { value: l?.company || '', maxLength: 160 }), ph: el('input', { value: l?.phone || '', maxLength: 30, inputMode: 'tel' }), wa: el('input', { value: l?.whatsapp || '', maxLength: 30, inputMode: 'tel' }),
      em: el('input', { type: 'email', value: l?.email || '', maxLength: 160 }), src: select(SRC, l?.source || 'autre'), pole: select((mods || []).map((m) => [m.module_code, m.module_code]), l?.pole || ''), need: el('textarea', { rows: 3, maxLength: 1000, value: l?.need || '' }),
      amt: el('input', { type: 'number', min: 0, step: 10000, value: l?.est_amount || 0 }), na: el('input', { value: l?.next_action || '', maxLength: 300 }), nd: el('input', { type: 'date', value: l?.next_action_date || '' }),
      own: rank >= 2 ? select((users || []).map((u) => [u.id, u.full_name || u.role]), l?.owner_id || uid) : null };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault();
      const row = { name: f.name.value.trim(), company: f.co.value.trim() || null, phone: f.ph.value.trim() || null, whatsapp: f.wa.value.trim() || null, email: f.em.value.trim() || null, source: f.src.value, pole: f.pole.value, need: f.need.value.trim() || null,
        est_amount: num(f.amt.value), next_action: f.na.value.trim() || null, next_action_date: f.nd.value || null }; if (f.own) row.owner_id = f.own.value;
      act(l ? sb.from('crm_leads').update(row).eq('id', l.id) : sb.from('crm_leads').insert(row), 'Enregistré', pipeline); } },
      el('button', { type: 'button', className: 'ghost', textContent: '← Pipeline', onclick: pipeline }), el('h2', { textContent: l ? 'Modifier le prospect' : 'Nouveau prospect' }),
      el('div', { className: 'grid3' }, field('Nom', f.name), field('Entreprise', f.co), field('Origine', f.src)), el('div', { className: 'grid3' }, field('Téléphone', f.ph), field('WhatsApp', f.wa), field('Email', f.em)),
      el('div', { className: 'grid3' }, field('Activité concernée', f.pole), field('Montant estimé', f.amt), f.own && field('Responsable', f.own)), field('Besoin exprimé', f.need), el('div', { className: 'grid3' }, field('Prochaine action', f.na), field('Date de relance', f.nd)),
      el('button', { type: 'submit', textContent: 'Enregistrer' })));
  }

  async function lead(l) {
    const [st, { data: acts }, { data: tpls }] = await Promise.all([stages(), sb.from('crm_activities').select('*').eq('lead_id', l.id).order('created_at', { ascending: false }).limit(100), sb.from('crm_templates').select('*').eq('active', true).order('name')]);
    const sel = select(st.map((s) => [s.code, s.label]), st.find((s) => s.id === l.stage_id)?.code || '');
    const a = { k: select(ACT, 'appel'), s: el('input', { required: true, minLength: 2, maxLength: 1000, placeholder: 'Résumé de l\'échange' }) };
    const tp = select([['', '— Modèle de message —'], ...(tpls || []).map((t) => [t.id, `${t.name} (${t.channel})`])], ''); const msg = el('textarea', { rows: 3, maxLength: 2000, placeholder: 'Message personnalisé' });
    tp.onchange = () => { const t = (tpls || []).find((x) => x.id === tp.value); if (t) msg.value = fill(t.body, l); };
    const send = async (ch) => {
      if (msg.value.trim().length < 2) return fail({ message: 'Message vide' });
      const { error } = await sb.rpc('crm_enqueue', { p_lead: l.id, p_channel: ch, p_subject: null, p_body: msg.value.trim() }); if (error) return fail(error);
      const url = ch === 'whatsapp' ? `https://wa.me/${waNum(l.whatsapp || l.phone)}?text=${encodeURIComponent(msg.value.trim())}` : `mailto:${encodeURIComponent(l.email)}?body=${encodeURIComponent(msg.value.trim())}`;
      window.open(url, '_blank', 'noopener'); toast('Message préparé'); lead(l);
    };
    body.replaceChildren(el('button', { className: 'ghost', textContent: '← Pipeline', onclick: pipeline }), el('h2', { textContent: `${l.name}${l.company ? ' · ' + l.company : ''}` }),
      el('p', { textContent: `${l.stage_label} · ${l.pole} · ${fmt(l.est_amount)} · ${l.owner_name || '—'} · ${l.source}` }), el('p', { className: 'muted', textContent: [l.phone, l.whatsapp, l.email].filter(Boolean).join(' · ') }), l.need && el('p', { textContent: l.need }),
      l.next_action && el('p', { className: l.overdue ? 'bad' : '', textContent: `Prochaine action : ${l.next_action}${l.next_action_date ? ' (' + l.next_action_date + ')' : ''}${l.overdue ? ' ⚠' : ''}` }), l.lost_reason && el('p', { textContent: 'Motif de perte : ' + l.lost_reason }),
      el('div', { className: 'actions' }, sel, el('button', { textContent: 'Changer l\'étape', onclick: () => { const lost = st.find((s) => s.code === sel.value)?.kind === 'lost'; const reason = lost ? prompt('Motif de perte ?') : null; if (lost && !reason) return;
        act(sb.rpc('crm_move_lead', { p_id: l.id, p_stage: sel.value, p_reason: reason }), 'Étape mise à jour', pipeline); } }), el('button', { className: 'ghost', textContent: 'Modifier', onclick: () => leadForm(l) })),
      l.party_id && el('p', { className: 'muted', textContent: 'Fiche client créée (voir Tiers).' }),
      el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.from('crm_activities').insert({ lead_id: l.id, kind: a.k.value, summary: a.s.value.trim() }), 'Échange enregistré', () => lead(l)); } },
        el('h3', { textContent: 'Journal des échanges' }), el('div', { className: 'grid3' }, field('Type', a.k), field('Résumé', a.s)), el('button', { type: 'submit', textContent: 'Ajouter' })),
      el('div', { className: 'form' }, el('h3', { textContent: 'Message' }), tp, msg, el('div', { className: 'actions' }, el('button', { textContent: 'Envoyer par WhatsApp', onclick: () => send('whatsapp') }), el('button', { className: 'ghost', textContent: 'Envoyer par email', onclick: () => send('email') })),
        el('small', { className: 'muted', textContent: 'Ouvre WhatsApp/votre messagerie avec le texte et le consigne dans le journal. Un connecteur API officiel pourra envoyer automatiquement via la file crm_outbox.' })),
      el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...['Date', 'Type', 'Résumé'].map((h) => el('th', { textContent: h })))),
        el('tbody', {}, (acts || []).map((x) => el('tr', {}, el('td', { textContent: x.created_at.slice(0, 16).replace('T', ' ') }), el('td', { textContent: x.kind }), el('td', { textContent: x.summary })))))));
  }

  async function analyse() {
    go('ana'); const from = el('input', { type: 'date', value: new Date(Date.now() - 90 * 864e5).toISOString().slice(0, 10) }), to = el('input', { type: 'date', value: today() }); const out = el('div');
    const run = async () => { const { data: s, error } = await sb.rpc('crm_stats', { p_from: from.value, p_to: to.value }); if (error) return fail(error);
      out.replaceChildren(el('div', { className: 'kpis' }, kpi('Prospects', String(s.leads)), kpi('Devis émis', String(s.quotes)), kpi('Gagnés', String(s.won)), kpi('Perdus', String(s.lost)), kpi('Conversion', s.conversion + ' %'), kpi('CA commercial', fmt(s.revenue)), kpi('Pipeline ouvert', fmt(s.pipeline))),
        el('h3', { textContent: 'Par activité' }), tbl(['Activité', 'Prospects', 'Gagnés'], s.by_pole.map((x) => [x.pole, x.leads, x.won])), el('h3', { textContent: 'Par commercial' }), tbl(['Commercial', 'Prospects', 'Gagnés', 'CA'], s.by_owner.map((x) => [x.owner, x.leads, x.won, fmt(x.amount)]))); };
    body.replaceChildren(el('div', { className: 'actions' }, field('Du', from), field('Au', to), el('button', { textContent: 'Analyser', onclick: run })), out); run();
  }
  const tbl = (h, rows) => el('div', { className: 'table-wrap' }, el('table', {}, el('thead', {}, el('tr', {}, ...h.map((x) => el('th', { textContent: x })))), el('tbody', {}, rows.map((r) => el('tr', {}, ...r.map((v) => el('td', { textContent: String(v) })))))));

  async function templates() {
    go('tpl'); const { data } = await sb.from('crm_templates').select('*').order('name');
    const f = { n: el('input', { required: true, minLength: 2, maxLength: 80 }), c: select([['whatsapp', 'WhatsApp'], ['email', 'Email']], 'whatsapp'), b: el('textarea', { rows: 3, required: true, minLength: 2, maxLength: 2000, placeholder: 'Bonjour {{nom}}, …' }) };
    body.replaceChildren(el('form', { className: 'form', onsubmit: (e) => { e.preventDefault(); act(sb.from('crm_templates').insert({ name: f.n.value.trim(), channel: f.c.value, body: f.b.value.trim() }), 'Modèle ajouté', templates); } },
      el('h3', { textContent: 'Nouveau modèle ({{nom}}, {{entreprise}})' }), el('div', { className: 'grid3' }, field('Nom', f.n), field('Canal', f.c)), field('Texte', f.b), el('button', { type: 'submit', textContent: 'Ajouter' })),
      el('div', { className: 'list' }, (data || []).map((t) => el('div', { className: 'row' }, el('strong', { textContent: `${t.name} · ${t.channel}${t.active ? '' : ' (inactif)'}` }), el('small', { textContent: t.body }),
        el('button', { className: 'ghost sm', textContent: t.active ? 'Désactiver' : 'Activer', onclick: () => act(sb.from('crm_templates').update({ active: !t.active }).eq('id', t.id), 'Mis à jour', templates) })))));
  }
  pipeline();
}
