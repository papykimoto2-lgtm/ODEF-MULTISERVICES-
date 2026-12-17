// Coquille commune des applications métier : session, droits du module, navigation, routage par hash.
import { CFG } from '../config.js';
import { createBackend } from '../backend.js';
import { el, toast } from '../ui.js';

const $ = (s) => document.querySelector(s);
const sb = createBackend(CFG);
const state = { ctx: null, token: 0, app: null };

const msg = (t, link) => { $('#boot').hidden = false; $('#shell').hidden = true; $('#bottom').hidden = true; $('#boot').replaceChildren(el('p', { textContent: t }), link && el('a', { className: 'btnlink', href: link[0], textContent: link[1] })); };

export async function boot(app) {
  state.app = app;
  document.title = app.title;
  $('#brand-ico').textContent = app.icon; $('#brand-name').textContent = app.name;
  $('#logout').addEventListener('click', async () => { await sb?.auth.signOut(); try { localStorage.removeItem(CK()); } catch { /* ignoré */ } location.href = '../'; });
  window.addEventListener('hashchange', route);
  if ('serviceWorker' in navigator) navigator.serviceWorker.register('../sw.js');
  await start();
}

const CK = () => 'odef.shell.' + state.app.module;
const netErr = (e) => !navigator.onLine || /fetch|network|load failed/i.test(e?.message || '');
const cached = () => { try { return JSON.parse(localStorage.getItem(CK()) || 'null'); } catch { return null; } };

async function start() {
  if (!sb) return msg('Backend non configuré.', ['../', 'Retour au hub']);
  let session = null;
  try { session = (await sb.auth.getSession()).data.session; } catch { /* hors ligne */ }
  const mem = cached();
  let uid, who, role, tenantName, level, offline = false;
  if (!session && mem && !navigator.onLine) { ({ uid, who, role, tenantName, level } = mem); offline = true; }
  else {
    if (!session) return msg('Session expirée.', ['../', 'Se connecter au hub']);
    const [p, t, tm, um] = await Promise.all([
      sb.from('profiles').select('full_name, role, active, tenant_id').eq('id', session.user.id).single(),
      sb.from('tenants').select('name').single(),
      sb.from('tenant_modules').select('module_code').eq('enabled', true),
      sb.from('user_modules').select('module_code, level').eq('user_id', session.user.id)
    ]);
    if (p.error && netErr(p.error) && mem?.uid === session.user.id) { ({ uid, who, role, tenantName, level } = mem); offline = true; }
    else {
      if (p.error || !p.data?.active) return msg('Profil inaccessible.', ['../', 'Retour au hub']);
      const admin = ['owner', 'admin'].includes(p.data.role);
      const enabled = new Set((tm.data || []).map((r) => r.module_code));
      const lvl = (um.data || []).find((r) => r.module_code === state.app.module)?.level;
      if (!enabled.has(state.app.module) || (!admin && !lvl)) return msg('Accès au module non autorisé.', ['../', 'Retour au hub']);
      level = admin ? 'admin' : lvl; uid = session.user.id; role = p.data.role; tenantName = t.data?.name || CFG.COMPANY; who = p.data.full_name || 'Utilisateur';
      try { localStorage.setItem(CK(), JSON.stringify({ uid, who, role, tenantName, level })); } catch { /* quota */ }   // affichage seulement : les droits restent portés par RLS
    }
  }
  state.ctx = { sb, level, canWrite: level === 'write' || level === 'admin', admin: level === 'admin', uid, role, offline, tenant: tenantName, fail: (e) => toast(e?.message || 'Erreur', true), reload: () => window.dispatchEvent(new Event('hashchange')) };
  $('#tenant').textContent = state.ctx.tenant;
  $('#who').textContent = `${who} · ${role}${offline ? ' · hors ligne' : ''}`;
  $('#boot').hidden = true; $('#shell').hidden = false; $('#bottom').hidden = false;
  route();
}

function drawNav(h) {
  const on = (href) => (href === '#/' ? h === '#/' || h === '' : h.startsWith(href));
  const mk = (cls) => state.app.nav.map(([href, ico, l]) => el('a', { className: cls + (on(href) ? ' on' : ''), href, ariaCurrent: on(href) ? 'page' : null }, el('span', { textContent: ico }), el('b', { textContent: l })));
  $('#nav').replaceChildren(...mk('navlink'));
  $('#bottom').replaceChildren(...mk('bnav'));
}

async function route() {
  if (!state.ctx) return;
  const h = location.hash || '#/';
  drawNav(h);
  const main = $('#main');
  const my = ++state.token;
  main.replaceChildren(el('div', { className: 'skeleton' }));
  const [path, query] = h.replace(/^#\/?/, '').split('?');
  state.ctx.query = new URLSearchParams(query || '');
  const parts = path.split('/');
  try {
    const view = state.app.route(state.ctx, parts);
    const node = await view;
    if (my !== state.token) return;
    main.replaceChildren(node);
    main.focus({ preventScroll: true });
    scrollTo(0, 0);
  } catch (e) {
    if (my !== state.token) return;
    main.replaceChildren(el('div', { className: 'empty' }, el('span', { textContent: '⚠️' }), el('p', { textContent: e?.message || 'Erreur de chargement' }), el('button', { className: 'ghost', textContent: 'Réessayer', onclick: route })));
  }
}
