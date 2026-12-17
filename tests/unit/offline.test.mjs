import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createQueue, memStore, snapshots } from '../../js/offline.js';

const ok = (batch, dup = new Set()) => ({ server_time: new Date().toISOString(), results: batch.map((o) => ({ op_id: o.op_id, status: 'applied', duplicate: dup.has(o.op_id) })) });

test('file : ordre conservé, identifiants uniques, horodatage', async () => {
  const q = createQueue(memStore());
  const a = await q.enqueue({ kind: 'depart', tour: 't1' }); const b = await q.enqueue({ kind: 'deliver', stop: 's1' });
  assert.notEqual(a.op_id, b.op_id); assert.ok(a.seq < b.seq); assert.match(a.client_at, /^\d{4}-\d\d-\d\dT/);
  assert.deepEqual((await q.pending()).map((o) => o.kind), ['depart', 'deliver']);
});

test('envoi : appliqué = retiré, ordre respecté, champs internes non transmis', async () => {
  const q = createQueue(memStore()); let seen;
  await q.enqueue({ kind: 'depart' }); await q.enqueue({ kind: 'deliver' });
  const r = await q.flush(async (b) => { seen = b; return ok(b); });
  assert.deepEqual(seen.map((o) => o.kind), ['depart', 'deliver']); assert.ok(!('seq' in seen[0]) && !('state' in seen[0]));
  assert.equal(r.applied, 2); assert.equal((await q.list()).length, 0);
});

test('envoi : erreur réseau = rien perdu, reprise possible', async () => {
  const q = createQueue(memStore()); await q.enqueue({ kind: 'depart' }); await q.enqueue({ kind: 'deliver' });
  const r = await q.flush(async () => { throw new Error('Failed to fetch'); });
  assert.equal(r.failed, true); assert.equal((await q.pending()).length, 2);
  const r2 = await q.flush(async (b) => ok(b)); assert.equal(r2.applied, 2); assert.equal((await q.list()).length, 0);
});

test('envoi : rejet conservé et marqué, jamais renvoyé ; les suivantes passent', async () => {
  const q = createQueue(memStore()); const a = await q.enqueue({ kind: 'deliver' }); await q.enqueue({ kind: 'position' });
  let calls = 0;
  const r = await q.flush(async (b) => { calls++; return { results: b.map((o) => (o.op_id === a.op_id ? { op_id: o.op_id, status: 'rejected', error: 'arrêt déjà livre' } : { op_id: o.op_id, status: 'applied' })) }; });
  assert.equal(r.rejected, 1); assert.equal(r.applied, 1); assert.equal(calls, 1);
  const rej = await q.rejected(); assert.equal(rej.length, 1); assert.equal(rej[0].error, 'arrêt déjà livre');
  assert.equal((await q.pending()).length, 0);
  await q.dismiss(a.op_id); assert.equal((await q.list()).length, 0);
});

test('envoi : doublons côté serveur comptés et retirés', async () => {
  const q = createQueue(memStore()); const a = await q.enqueue({ kind: 'depart' });
  const r = await q.flush(async (b) => ok(b, new Set([a.op_id])));
  assert.equal(r.duplicates, 1); assert.equal((await q.list()).length, 0);
});

test('envoi : découpage en lots (nombre et taille)', async () => {
  const q = createQueue(memStore(), { maxBatch: 2 }); for (let i = 0; i < 5; i++) await q.enqueue({ kind: 'position' });
  const sizes = []; await q.flush(async (b) => { sizes.push(b.length); return ok(b); }); assert.deepEqual(sizes, [2, 2, 1]);
  const q2 = createQueue(memStore(), { maxBytes: 600 }); for (let i = 0; i < 3; i++) await q2.enqueue({ kind: 'proof', data: 'x'.repeat(300) });
  const s2 = []; await q2.flush(async (b) => { s2.push(b.length); return ok(b); }); assert.ok(s2.length >= 3 && s2.every((n) => n === 1));
});

test('envoi : réponse incomplète = arrêt sans boucle infinie', async () => {
  const q = createQueue(memStore()); await q.enqueue({ kind: 'depart' });
  const r = await q.flush(async () => ({ results: [] })); assert.equal(r.failed, true); assert.equal((await q.pending()).length, 1);
});

test('horloge : décalage serveur appliqué aux nouvelles opérations', async () => {
  let t = 1_000_000; const q = createQueue(memStore(), { now: () => t });
  q.setServerTime(new Date(t + 3_600_000).toISOString());
  assert.equal(q.offsetMs(), 3_600_000);
  const o = await q.enqueue({ kind: 'position' }); assert.equal(Date.parse(o.client_at), t + 3_600_000);
});

test('instantané : sauvegarde et relecture', async () => {
  const s = snapshots(memStore()); assert.equal(await s.load('x'), null);
  await s.save('x', { a: 1 }); const v = await s.load('x'); assert.deepEqual(v.data, { a: 1 }); assert.ok(v.at);
});

import { overlay } from '../../js/offline.js';
test('affichage optimiste : départ, livraison, échec ; rejets ignorés ; entrée intacte', () => {
  const m = { tours: [{ id: 't', status: 'chargee' }], stops: [{ id: 'a', status: 'a_livrer' }, { id: 'b', status: 'a_livrer' }, { id: 'c', status: 'a_livrer' }] };
  const v = overlay(m, [{ kind: 'depart', tour: 't' }, { kind: 'deliver', stop: 'a', receiver: 'M. Koffi' }, { kind: 'fail', stop: 'b', reason: 'absent' }, { kind: 'deliver', stop: 'c', state: 'rejected' }]);
  assert.equal(v.tours[0].status, 'en_cours'); assert.deepEqual(v.stops.map((s) => s.status), ['livre', 'echec', 'a_livrer']);
  assert.ok(v.stops[0].local && !v.stops[2].local); assert.equal(m.stops[0].status, 'a_livrer');
});
