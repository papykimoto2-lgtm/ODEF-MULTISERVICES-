import { CFG } from '../js/config.js';
import { createBackend } from '../js/backend.js';
import { el, toast } from '../js/ui.js';

const $ = (s) => document.querySelector(s);
const sb = createBackend(CFG);
const NAV = [['#/', '📊', 'Tableau de bord'], ['#/chantiers', '🏗️', 'Chantiers'], ['#/devis', '📝', 'Devis'], ['#/finance', '💰', 'Finance']];
const state = { ctx: null, token: 0 };

const msg = (t, link) => { $('#boot').hidden = false; $('#shell').hidden = true; $('#bottom').hidden = true; $('#boot').replaceChildren(el('p', { textContent: t }), link && el('a', { className: 'btnlink', href: link[0], textContent: link[1] })); };

async function start() {
  if (!sb) return msg('Backend non configuré.', ['../', 'Retour au hub']);
  const { data: { session } } = await sb.auth.getSession();
  if (!session) return msg('Session expirée.', ['../', 'Se connecter au hub']);
  const [p, t, tm, um] = await Promise.all([
    sb.from('profiles').select('full_name, role, active, tenant_id').eq('id', session.user.id).single(),
    sb.from('tenants').select('name').single(),
    sb.from('tenant_modules').select('module_code').eq('enabled', true),
    sb.from('user_modules').select('module_code, level').eq('user_id', session.user.id)
  ]);
  if (p.error || !p.data?.active) return msg('Profil inaccessible.', ['../', 'Retour au hub']);
  const admin = ['owner', 'admin'].includes(p.data.role);
  const enabled = new Set((tm.data || []).map((r) => r.module_code));
  const lvl = (um.data || []).find((r) => r.module_code === 'btp')?.level;
  if (!enabled.has('btp') || (!admin && !lvl)) return msg('Accès au module BTP non autorisé.', ['../', 'Retour au hub']);
  const level = admin ? 'admin' : lvl;
  state.ctx = { sb, level, canWrite: level === 'write' || level === 'admin', admin: level === 'admin', uid: session.user.id, role: p.data.role, tenant: t.data?.name || CFG.COMPANY, fail: (e) => toast(e?.message || 'Erreur', true), reload: () => window.dispatchEvent(new Event('hashchange')) };
  $('#tenant').textContent = state.ctx.tenant;
  $('#who').textContent = `${p.data.full_name || 'Utilisateur'} · ${p.data.role}`;
  $('#boot').hidden = true; $('#shell').hidden = false; $('#bottom').hidden = false;
  route();
}

function drawNav(h) {
  const on = (href) => (href === '#/' ? h === '#/' || h === '' : h.startsWith(href));
  const mk = (cls) => NAV.map(([href, ico, l]) => el('a', { className: cls + (on(href) ? ' on' : ''), href, ariaCurrent: on(href) ? 'page' : null }, el('span', { textContent: ico }), el('b', { textContent: l })));
  $('#nav').replaceChildren(...mk('navlink'));
  $('#bottom').replaceChildren(...mk('bnav'));
}

export async function route() {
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
    let view;
    if (parts[0] === 'chantiers' || parts[0] === 'chantier') {
      view = parts[0] === 'chantier' && parts[1] ? (await import('./views/chantier.js')).render(state.ctx, parts[1], parts[2] || 'synth') : (await import('./views/chantiers.js')).render(state.ctx);
    } else if (parts[0] === 'finance') {
      view = (await import('../js/finance/pole.js')).render(state.ctx, 'btp', parts[1] || 'caisse', '#/finance');
    } else if (parts[0] === 'devis') {
      view = (await import('./views/devis.js')).render(state.ctx, parts[1] || null);
    } else {
      view = (await import('./views/dashboard.js')).render(state.ctx);
    }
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

$('#logout').addEventListener('click', async () => { await sb?.auth.signOut(); location.href = '../'; });
window.addEventListener('hashchange', route);
if ('serviceWorker' in navigator) navigator.serviceWorker.register('../sw.js');
start();
