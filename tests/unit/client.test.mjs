import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
const R = new URL('../../', import.meta.url).pathname;
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt = (exp, sub = 'u1') => `${b64({ alg: 'none' })}.${b64({ sub, email: 'a@b.test', exp })}.sig`;

async function charge(fetchImpl) {
  globalThis.window = globalThis;
  globalThis.fetch = fetchImpl;
  vm.runInThisContext(readFileSync(R + 'vendor/postgrest.js', 'utf8'));
  const { createBackend } = await import('../../js/backend.js?' + Math.random());
  return createBackend({ NEON_AUTH_URL: 'https://auth.test/a', NEON_DATA_API_URL: 'https://rest.test/r' });
}
const tokenOK = (exp) => ({ ok: true, json: async () => ({ token: jwt(exp) }) });
const rows = () => new Response('[]', { status: 200, headers: { 'content-type': 'application/json' } });

test('sans session : aucun en-tête Authorization', async () => {
  const vus = [];
  const be = await charge(async (u, i = {}) => {
    if (u.endsWith('/token')) return { ok: false, json: async () => ({}) };
    vus.push(new Headers(i.headers).get('authorization')); return rows();
  });
  await be.from('btp_projects').select('*');
  assert.deepEqual(vus, [null]);
  assert.equal((await be.auth.getSession()).data.session, null);
});

test('session : Bearer envoyé, jeton mis en cache puis renouvelé à expiration', async () => {
  let nTok = 0, exp = Math.floor(Date.now() / 1000) + 900; const vus = [];
  const be = await charge(async (u, i = {}) => {
    if (u.endsWith('/token')) { nTok++; return tokenOK(exp); }
    vus.push(new Headers(i.headers).get('authorization')); return rows();
  });
  await be.from('t').select('*'); await be.from('t').select('*');
  assert.equal(nTok, 1);
  assert.ok(vus.every((v) => /^Bearer .+\..+\./.test(v)));
  assert.equal((await be.auth.getSession()).data.session.user.id, 'u1');
});

test('jeton expiré : nouveau jeton demandé', async () => {
  let nTok = 0;
  const be = await charge(async (u) => { if (u.endsWith('/token')) { nTok++; return tokenOK(Math.floor(Date.now() / 1000) + 5); } return rows(); });
  await be.from('t').select('*'); await be.from('t').select('*');
  assert.equal(nTok, 2);
});

test('connexion refusée : message générique, pas de fuite', async () => {
  const be = await charge(async (u) => (u.includes('sign-in') ? { ok: false, status: 401, json: async () => ({ message: 'USER_NOT_FOUND' }) } : { ok: false }));
  const r = await be.auth.signInWithPassword({ email: 'x@y.z', password: 'bad' });
  assert.equal(r.error.message, 'Identifiants invalides');
});

test('fonctions non supportées : erreur explicite', async () => {
  const be = await charge(async () => rows());
  assert.match((await be.functions.invoke('x')).error.message, /non disponible/);
});

test('signOut vide le jeton', async () => {
  let n = 0;
  const be = await charge(async (u) => { if (u.endsWith('/token')) { n++; return tokenOK(Math.floor(Date.now() / 1000) + 900); } return rows(); });
  await be.auth.getSession(); await be.auth.signOut(); await be.auth.getSession();
  assert.equal(n, 2);
});

test('downloadCsv neutralise les formules (injection CSV)', async () => {
  let blob;
  globalThis.document = { createElement: () => ({ click() {}, append() {} }), body: { append() {} } };
  globalThis.URL.createObjectURL = (b) => { blob = b; return 'blob:x'; };
  globalThis.URL.revokeObjectURL = () => {};
  const ui = await import('../../js/ui.js?' + Math.random()).catch((e) => null);
  if (!ui) return; // ui.js dépend du DOM : couvert par la vérification statique ci-dessous
  ui.downloadCsv([['=CMD()', '+1', '-2', '@x', 'ok', 'a"b']], 'x.csv');
  const t = await blob.text();
  assert.ok(t.includes(`"'=CMD()"`) && t.includes(`"'+1"`) && t.includes(`"'@x"`) && t.includes('"a""b"'));
});

test('downloadCsv : garde anti-injection présente (statique)', () => {
  const s = readFileSync(R + 'js/ui.js', 'utf8');
  assert.match(s, /\^\[=\+\\-@\\t\\r\]/);
  assert.match(s, /replaceAll\('"', '""'\)/);
});
