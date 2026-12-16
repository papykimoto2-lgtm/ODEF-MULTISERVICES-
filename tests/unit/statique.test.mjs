import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, existsSync, statSync } from 'node:fs';
import { join } from 'node:path';
const R = new URL('../../', import.meta.url).pathname;
const rd = (p) => readFileSync(join(R, p), 'utf8');
const walk = (d, o = []) => { for (const f of readdirSync(join(R, d))) { const p = d + '/' + f; statSync(join(R, p)).isDirectory() ? walk(p, o) : o.push(p); } return o; };

test('aucun secret dans le code livré', () => {
  const fichiers = [...walk('js'), ...walk('btp'), ...walk('materiaux'), ...walk('transport'), ...walk('engins'), ...walk('soudure'), ...walk('froid'), ...walk('css'), 'index.html', 'sw.js', 'manifest.webmanifest', 'vercel.json', ...walk('neon'), ...walk('tests'), ...walk('docs'), ...walk('.github')];
  const motifs = [/service_role/i, /sb_secret_/, /eyJ[A-Za-z0-9_-]{20,}\.[A-Za-z0-9_-]{20,}\./, /postgres(ql)?:\/\/[^\s:@]+:[^\s@]+@/, /npg_[A-Za-z0-9]{8,}/, /-----BEGIN [A-Z ]*PRIVATE KEY-----/];
  for (const f of fichiers) {
    const t = rd(f);
    for (const m of motifs) {
      if (f.startsWith('tests/unit/') && f.endsWith('statique.test.mjs')) continue;
      if (f.endsWith('.sql') || f.startsWith('docs/')) { if (m.source === 'service_role') continue; }
      assert.ok(!m.test(t), `${f} : motif interdit ${m}`);
    }
  }
});

test('JS client : aucune référence à service_role', () => {
  for (const f of walk('js')) assert.ok(!/service_role/i.test(rd(f)), f);
});

test('CSP stricte (pas de unsafe-inline/eval, base-uri none)', () => {
  const csp = /Content-Security-Policy" content="([^"]+)"/.exec(rd('index.html'))?.[1];
  assert.ok(csp, 'CSP absente');
  assert.ok(!/unsafe-(inline|eval)/.test(csp));
  assert.match(csp, /default-src 'self'/);
  assert.match(csp, /base-uri 'none'/);
  assert.match(csp, /script-src 'self'(;|$)/);
});

test('en-têtes HTTP de sécurité (vercel.json)', () => {
  const h = Object.fromEntries(JSON.parse(rd('vercel.json')).headers[0].headers.map((x) => [x.key, x.value]));
  for (const k of ['X-Content-Type-Options', 'X-Frame-Options', 'Referrer-Policy', 'Strict-Transport-Security', 'Permissions-Policy']) assert.ok(h[k], k);
});

test('sw.js : tous les fichiers pré-cachés existent', () => {
  const F = [...rd('sw.js').matchAll(/F=\[([^\]]+)\]/g)][0][1].match(/'([^']+)'/g).map((s) => s.slice(1, -1));
  for (const f of F) if (f !== './') assert.ok(existsSync(join(R, f)), 'manquant : ' + f);
});

test('sw.js : couvre tous les modules JS', () => {
  const sw = rd('sw.js');
  for (const f of [...walk('js'), ...walk('btp'), ...walk('materiaux'), ...walk('transport'), ...walk('engins'), ...walk('soudure'), ...walk('froid')]) assert.ok(sw.includes("'" + f + "'"), 'non pré-caché : ' + f);
});

test('dist == concaténation des migrations', () => {
  const mig = readdirSync(join(R, 'supabase/migrations')).filter((f) => /^0\d+.*\.sql$/.test(f)).sort();
  const dist = readdirSync(join(R, 'supabase/dist')).filter((f) => f.startsWith('all_'));
  assert.equal(dist.length, 1, 'un seul dist attendu : ' + dist);
  const n = mig.at(-1).slice(0, 4);
  assert.equal(dist[0], `all_0001_${n}.sql`);
  assert.equal(rd('supabase/dist/' + dist[0]), mig.map((f) => rd('supabase/migrations/' + f)).join(''));
});

test('migrations : numérotation continue', () => {
  const n = readdirSync(join(R, 'supabase/migrations')).filter((f) => /^\d{4}_/.test(f)).map((f) => +f.slice(0, 4)).sort((a, b) => a - b);
  n.forEach((v, i) => assert.equal(v, i + 1));
});

test('migrations : toute table créée active RLS', () => {
  const sql = readdirSync(join(R, 'supabase/migrations')).sort().map((f) => rd('supabase/migrations/' + f)).join('\n');
  const tables = [...sql.matchAll(/create table (?:if not exists )?(?:public\.)?([a-z_0-9]+)/gi)].map((m) => m[1]);
  assert.ok(tables.length >= 79, 'tables : ' + tables.length);
  const manque = [...new Set(tables)].filter((t) => !new RegExp(`alter table (?:public\\.)?${t}\\s+enable row level security|'${t}'`, 'i').test(sql));
  assert.deepEqual(manque, [], 'sans RLS explicite : ' + manque);
});

test('modules : chaque module routé a son fichier', () => {
  const app = rd('js/app.js') + rd('js/modules.js');
  for (const m of app.matchAll(/modules\/([a-z_0-9]+)\.js/g)) assert.ok(existsSync(join(R, `js/modules/${m[1]}.js`)), m[1]);
});

test('config : seules des clés publiques', () => {
  const c = rd('js/config.js');
  assert.ok(!/SECRET|PASSWORD|PRIVATE/i.test(c.replace(/Jamais de service_role ici\./, '')));
  assert.match(c, /SUPABASE_ANON_KEY: ''/);
});
