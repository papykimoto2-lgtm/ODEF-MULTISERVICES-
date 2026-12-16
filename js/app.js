import { CFG } from './config.js';
import { createBackend } from './backend.js';
import { MODULES, byCode } from './modules.js';
import { unreadCount } from './services/notifications.js';

const SERVICES = {
  cockpit: ['📊 Cockpit DG', 'Vue consolidée : résultat, trésorerie, alertes.', 3],
  parties: ['👥 Tiers', 'Clients, fournisseurs, prospects : fiche unique partagée.'],
  documents: ['🗂️ Documents', 'Contrats, devis, factures, photos, plans.'],
  approvals: ['✅ Validations', 'Demandes soumises à seuil d\'approbation.'],
  notifications: ['🔔 Notifications', 'Alertes et rappels.'],
  facturation: ['🧾 Facturation', 'Factures clients et fournisseurs, avoirs, règlements.', 2],
  tresorerie: ['💰 Trésorerie', 'Caisse, banque, mobile money, prévisions.', 2],
  crm: ['🤝 CRM', 'Prospects, pipeline commercial, relances, analyse.'],
  rh: ['🧑‍💼 Ressources humaines', 'Personnel, présences, congés, états de paie.'],
  compta: ['📒 Comptabilité', 'SYSCOHADA : journaux, grand livre, balance, analytique.', 2],
  historique: ['🕘 Historique', 'Journal d\'audit : qui, quoi, quand, avant/après, motif.', 3],
  acces: ['🔐 Utilisateurs & profils', 'Profils de poste, modules, périmètre, affectations.', 3]
};
const RANK = { owner: 4, admin: 3, manager: 2, user: 1 };
const allowedService = (k) => state.hasAny && (RANK[state.profile.role] || 1) >= (SERVICES[k][2] || 1);

const $ = (s) => document.querySelector(s);
const el = (tag, props = {}, ...kids) => {
  const n = Object.assign(document.createElement(tag), props);
  kids.forEach((k) => n.append(k));
  return n;
};
const sb = createBackend(CFG);

const state = { uid: null, bell: 0, profile: null, tenant: null, allowed: new Set(), levels: new Map(), fails: 0, lockUntil: 0 };

function show(view) {
  ['#login', '#hub', '#module', '#service'].forEach((id) => { $(id).hidden = id !== view; });
}

function renderLogin(msg = '') {
  show('#login');
  $('#login-msg').textContent = msg;
}

async function loadSession() {
  const { data: { session } } = await sb.auth.getSession();
  if (!session) return renderLogin();
  const [p, t, tm, um, ma] = await Promise.all([
    sb.from('profiles').select('full_name, role, active, tenant_id').eq('id', session.user.id).single(),
    sb.from('tenants').select('name').single(),
    sb.from('tenant_modules').select('module_code').eq('enabled', true),
    sb.from('user_modules').select('module_code, level').eq('user_id', session.user.id),
    sb.rpc('my_access')
  ]);
  if (p.error || !p.data?.active) { await sb.auth.signOut(); return renderLogin(p.error ? 'Profil inaccessible (' + String(p.error.message || p.error.code || 'réseau').slice(0, 80) + ').' : 'Compte inactif ou introuvable.'); }
  state.profile = p.data;
  state.uid = session.user.id;
  state.tenant = t.data;
  const enabled = new Set((tm.data || []).map((r) => r.module_code));
  const mine = new Set((um.data || []).map((r) => r.module_code));
  state.levels = new Map((um.data || []).map((r) => [r.module_code, r.level]));
  const admin = ['owner', 'admin'].includes(p.data.role);
  state.admin = admin;
  state.access = ma.data || { perms: [], scope: 'all' };
  state.acctWrite = admin || (state.access.perms || []).includes('compta.write');
  state.allowed = new Set([...enabled].filter((c) => admin || mine.has(c)));
  state.canWrite = admin || [...state.levels.values()].some((l) => l === 'write' || l === 'admin');
  state.hasAny = admin || mine.size > 0 || state.acctWrite;
  refreshBell();
  clearInterval(state.timer);
  state.timer = setInterval(refreshBell, 60000);
  route();
}

async function refreshBell() {
  if (!state.profile) return;
  state.bell = await unreadCount(sb);
  document.querySelectorAll('[data-bell]').forEach((b) => { b.textContent = state.bell ? `🔔 ${state.bell}` : '🔔'; b.classList.toggle('alert', state.bell > 0); });
}

function ctx() {
  return { sb, uid: state.uid, tenantId: state.profile.tenant_id, role: state.profile.role, admin: state.admin, acctWrite: state.acctWrite, canWrite: state.canWrite, refreshBell,
    modules: MODULES.filter((m) => state.allowed.has(m.code)) };
}

function renderService(name) {
  if (!SERVICES[name] || !allowedService(name)) { location.hash = '#/'; return; }
  show('#service');
  $('#s-title').textContent = SERVICES[name][0];
  $('#s-desc').textContent = SERVICES[name][1];
  const box = $('#s-body');
  box.replaceChildren();
  import(`./services/${name}.js`).then((mod) => mod.mount(box, ctx()));
  refreshBell();
}

function renderHub() {
  show('#hub');
  $('#who').textContent = `${state.profile.full_name || 'Utilisateur'} · ${state.profile.role}`;
  $('#tenant-name').textContent = state.tenant?.name || CFG.COMPANY;
  const grid = $('#grid');
  grid.replaceChildren(...MODULES.map((m) => {
    const ok = state.allowed.has(m.code);
    const card = el('a', { className: 'card' + (ok ? '' : ' off'), href: ok ? (m.app || `#/m/${m.code}`) : '#/' , role: 'listitem' },
      el('span', { className: 'ico', textContent: m.icon }),
      el('strong', { textContent: m.label }),
      el('small', { textContent: m.desc }));
    if (!ok) card.setAttribute('aria-disabled', 'true');
    return card;
  }));
  $('#services').replaceChildren(...Object.entries(SERVICES).filter(([k]) => allowedService(k)).map(([k, [t, d]]) => el('a', { className: 'card sm', href: `#/s/${k}` }, el('strong', { textContent: t }), el('small', { textContent: d }))));
  $('#services').hidden = !state.hasAny;
  $('#svc-title').hidden = !state.hasAny;
  const q = $('#search');
  q.oninput = () => {
    const v = q.value.trim().toLowerCase();
    [...grid.children].forEach((c) => { c.hidden = v && !c.textContent.toLowerCase().includes(v); });
  };
}

function renderModule(code) {
  const m = byCode(code);
  if (!m || !state.allowed.has(code)) { location.hash = '#/'; return; }
  show('#module');
  $('#m-title').textContent = `${m.icon} ${m.label}`;
  $('#m-desc').textContent = m.desc;
  const box = $('#m-body');
  box.replaceChildren();
  const level = state.admin ? 'admin' : state.levels.get(code) || 'read';
  import(`./modules/${code}.js`).then((mod) => mod.mount(box, { sb, level }), () => {
    $('#m-feat-title').hidden = false;
    $('#m-features').replaceChildren(...m.features.map((f) => el('li', { textContent: f })));
  });
  $('#m-feat-title').hidden = true;
  $('#m-features').replaceChildren();
  sb.rpc('log_action', { p_action: 'open_module', p_module: code });
}

function route() {
  if (!state.profile) return;
  const m = location.hash.match(/^#\/m\/([a-z_]+)$/);
  const sv = location.hash.match(/^#\/s\/([a-z_]+)$/);
  m ? renderModule(m[1]) : sv ? renderService(sv[1]) : renderHub();
}

$('#login-form').addEventListener('submit', async (e) => {
  e.preventDefault();
  if (!sb) return renderLogin('Configurer js/config.js (URL et clé publique Supabase).');
  if (Date.now() < state.lockUntil) return renderLogin('Trop de tentatives. Patientez 60 s.');
  const f = new FormData(e.target);
  const { error } = await sb.auth.signInWithPassword({ email: String(f.get('email')).trim(), password: String(f.get('password')) });
  if (error) {
    if (++state.fails >= 5) { state.lockUntil = Date.now() + 60000; state.fails = 0; }
    return renderLogin(error.message?.includes('Domaine') ? error.message : 'Identifiants invalides.');
  }
  state.fails = 0;
  e.target.reset();
  loadSession();
});

document.querySelectorAll('[data-logout]').forEach((b) => b.addEventListener('click', async () => {
  await sb?.auth.signOut(); clearInterval(state.timer); Object.assign(state, { uid: null, profile: null, tenant: null, allowed: new Set(), levels: new Map(), admin: false }); renderLogin();
}));
window.addEventListener('hashchange', route);
$('#foot').textContent = `📍 ${CFG.ADDRESS} · WhatsApp ${CFG.WHATSAPP} · Tél ${CFG.PHONE}`;

if ('serviceWorker' in navigator) navigator.serviceWorker.register('sw.js');
sb ? loadSession() : renderLogin('Configurer js/config.js (URL et clé publique Supabase).');

document.getElementById('pw-toggle')?.addEventListener('click', (e) => {
  const i = e.currentTarget.parentElement.querySelector('input'), show = i.type === 'password';
  i.type = show ? 'text' : 'password'; e.currentTarget.textContent = show ? 'Masquer' : 'Afficher';
  e.currentTarget.ariaLabel = show ? 'Masquer le mot de passe' : 'Afficher le mot de passe'; e.currentTarget.ariaPressed = String(show);
});
