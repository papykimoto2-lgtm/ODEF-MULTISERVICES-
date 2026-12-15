export const el = (t, p = {}, ...k) => {
  const n = Object.assign(document.createElement(t), p);
  k.flat().forEach((x) => x != null && x !== false && n.append(x));
  return n;
};
export const num = (v) => { const n = Number(v); return Number.isFinite(n) ? n : 0; };
export const fmt = (n) => new Intl.NumberFormat('fr-FR', { maximumFractionDigits: 0 }).format(num(n)) + ' F';
export const field = (label, input) => el('label', {}, label, input);
export const today = () => new Date().toISOString().slice(0, 10);
export function toast(msg, err = false) {
  const t = el('div', { className: 'toast' + (err ? ' err' : ''), textContent: msg, role: 'status' });
  document.body.append(t);
  setTimeout(() => t.remove(), 3500);
}
const safe = (v) => { const s = String(v ?? ''); return /^[=+\-@\t\r]/.test(s) ? "'" + s : s; };
export function downloadCsv(rows, name) {
  const body = rows.map((r) => r.map((c) => '"' + safe(c).replaceAll('"', '""') + '"').join(';')).join('\r\n');
  const a = el('a', { href: URL.createObjectURL(new Blob(['﻿' + body], { type: 'text/csv;charset=utf-8' })), download: name });
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}
export const select = (opts, value) => {
  const s = el('select');
  opts.forEach(([v, l]) => s.append(el('option', { value: v, textContent: l, selected: v === value })));
  return s;
};

// Évite l'affichage de « false » quand un enfant conditionnel est absent dans replaceChildren
export const tidy = (n) => { const o = n.replaceChildren.bind(n); n.replaceChildren = (...k) => o(...k.flat().filter((x) => x != null && x !== false)); return n; };
