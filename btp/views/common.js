import { el, num, fmt } from '../../js/ui.js';

export const KINDS = [['villa', 'Villa'], ['magasin', 'Magasin'], ['immeuble', 'Immeuble'], ['renovation', 'Rénovation'], ['autre', 'Autre']];
export const STATUS = [['devis', 'Devis'], ['en_cours', 'En cours'], ['suspendu', 'Suspendu'], ['termine', 'Terminé'], ['annule', 'Annulé']];
export const CATS = [['materiaux', 'Matériaux'], ['main_oeuvre', 'Main-d\'œuvre'], ['sous_traitance', 'Sous-traitance'], ['transport', 'Transport'], ['engins', 'Engins'], ['divers', 'Divers']];
export const QSTATUS = [['brouillon', 'Brouillon'], ['envoye', 'Envoyé'], ['accepte', 'Accepté'], ['refuse', 'Refusé']];
export const label = (list, v) => (list.find((x) => x[0] === v) || [, v])[1];
export const badge = (list, v) => el('span', { className: 'badge b-' + v, textContent: label(list, v) });
export const pct = (a, b) => (num(b) > 0 ? Math.round((num(a) / num(b)) * 100) : 0);
export const today = () => new Date().toISOString().slice(0, 10);

export const kpi = (l, v, { tone = '', sub = '', href = '' } = {}) =>
  el(href ? 'a' : 'div', { className: 'kpi ' + tone, ...(href ? { href } : {}) }, el('small', { textContent: l }), el('b', { textContent: v }), sub && el('small', { className: 'sub', textContent: sub }));

export const meter = (value, max, over = num(value) > num(max) && num(max) > 0) =>
  el('div', { className: 'bar' + (over ? ' over' : '') }, el('i', { style: `width:${Math.min(100, pct(value, max))}%` }));

export const empty = (msg, icon = '📭') => el('div', { className: 'empty' }, el('span', { textContent: icon }), el('p', { textContent: msg }));
export const section = (title, ...kids) => el('section', { className: 'panel' }, title && el('h3', { textContent: title }), ...kids);

// Barres horizontales SVG (aucune dépendance) : rows = [[libellé, valeur, valeur2?]]
export function bars(rows, { max, color = '#0f3d5e', color2 = '#f59e0b' } = {}) {
  const NS = 'http://www.w3.org/2000/svg';
  const m = max || Math.max(1, ...rows.flatMap((r) => [num(r[1]), num(r[2])]));
  const root = el('div', { className: 'bars' });
  rows.forEach(([l, v, v2]) => {
    root.append(el('div', { className: 'brow' }, el('span', { className: 'bl', textContent: l }),
      el('div', { className: 'bt' }, el('i', { style: `width:${Math.min(100, (num(v) / m) * 100)}%;background:${color}` }), v2 != null && el('i', { className: 'b2', style: `width:${Math.min(100, (num(v2) / m) * 100)}%;background:${color2}` })),
      el('span', { className: 'bv', textContent: fmt(v) })));
  });
  return root;
}

export function table(headers, rows, { cls = '' } = {}) {
  return el('div', { className: 'table-wrap' }, el('table', { className: cls },
    el('thead', {}, el('tr', {}, ...headers.map((h) => el('th', { textContent: h })))), el('tbody', {}, rows)));
}
