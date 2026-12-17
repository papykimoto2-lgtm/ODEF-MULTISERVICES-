// File d'opérations hors ligne : persistance locale, ordre garanti, rejeu idempotent (op_id) côté serveur.
// Aucune donnée secrète : seulement les opérations métier en attente. Stockage injectable (IndexedDB en production, mémoire en test).

export function memStore() {
  const m = new Map();
  return { async get(k) { return m.get(k); }, async put(k, v) { m.set(k, v); }, async del(k) { m.delete(k); }, async all() { return [...m.values()]; } };
}

export function idbStore(name = 'odef-offline', table = 'ops') {
  const open = () => new Promise((res, rej) => {
    const r = indexedDB.open(name, 1);
    r.onupgradeneeded = () => { for (const t of ['ops', 'kv']) if (!r.result.objectStoreNames.contains(t)) r.result.createObjectStore(t); };
    r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error);
  });
  const tx = async (mode, fn) => { const db = await open(); return new Promise((res, rej) => { const t = db.transaction(table, mode); const out = fn(t.objectStore(table)); t.oncomplete = () => { db.close(); res(out.result); }; t.onerror = () => rej(t.error); }); };
  return {
    get: (k) => tx('readonly', (s) => s.get(k)),
    put: (k, v) => tx('readwrite', (s) => s.put(v, k)),
    del: (k) => tx('readwrite', (s) => s.delete(k)),
    all: () => tx('readonly', (s) => s.getAll())
  };
}

const uuid = () => (globalThis.crypto?.randomUUID ? crypto.randomUUID() : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => { const r = (Math.random() * 16) | 0; return (c === 'x' ? r : (r & 3) | 8).toString(16); }));
const size = (o) => JSON.stringify(o).length;

export function createQueue(store, { now = () => Date.now(), maxBatch = 50, maxBytes = 1_500_000 } = {}) {
  let offset = 0;        // décalage horloge serveur − appareil, en ms
  let seq = 0;
  return {
    setServerTime(iso) { const t = Date.parse(iso); if (Number.isFinite(t)) offset = t - now(); },
    offsetMs: () => offset,
    stamp() { return new Date(now() + offset).toISOString(); },
    async enqueue(op) {
      const all = await store.all();
      seq = Math.max(seq, ...all.map((o) => o.seq || 0)) + 1;
      const rec = { ...op, op_id: uuid(), client_at: new Date(now() + offset).toISOString(), seq, state: 'pending' };
      await store.put(rec.op_id, rec);
      return rec;
    },
    async list() { return (await store.all()).sort((a, b) => a.seq - b.seq); },
    async pending() { return (await this.list()).filter((o) => o.state === 'pending'); },
    async rejected() { return (await this.list()).filter((o) => o.state === 'rejected'); },
    async dismiss(opId) { await store.del(opId); },
    // Envoie les opérations en attente par lots, dans l'ordre. Une erreur réseau arrête l'envoi sans rien perdre.
    async flush(send) {
      const out = { applied: 0, rejected: 0, duplicates: 0, failed: false, error: null };
      for (;;) {
        const todo = await this.pending();
        if (!todo.length) return out;
        const batch = []; let bytes = 0;
        for (const o of todo) { const b = size(o); if (batch.length && (batch.length >= maxBatch || bytes + b > maxBytes)) break; batch.push(o); bytes += b; }
        let res;
        try { res = await send(batch.map(({ seq: _s, state: _t, error: _e, ...wire }) => wire)); }
        catch (e) { out.failed = true; out.error = e?.message || String(e); return out; }
        if (res?.server_time) this.setServerTime(res.server_time);
        const byId = new Map((res?.results || []).map((r) => [r.op_id, r]));
        let progressed = false;
        for (const o of batch) {
          const r = byId.get(o.op_id); if (!r) continue;
          progressed = true;
          if (r.duplicate) out.duplicates++;
          if (r.status === 'applied') { await store.del(o.op_id); out.applied++; }
          else { await store.put(o.op_id, { ...o, state: 'rejected', error: r.error || 'rejeté' }); out.rejected++; }
        }
        if (!progressed) { out.failed = true; out.error = 'réponse de synchronisation incomplète'; return out; }
      }
    }
  };
}

// Instantané de lecture (dernier état connu) pour l'affichage hors ligne
export function snapshots(kv) {
  return { async save(key, data) { await kv.put(key, { at: new Date().toISOString(), data }); }, async load(key) { return (await kv.get(key)) || null; } };
}

// Affichage optimiste : applique les opérations en attente (non rejetées) sur le dernier état connu. Ne modifie pas l'entrée.
export function overlay(model, ops) {
  const tours = model.tours.map((t) => ({ ...t, local: false })); const stops = model.stops.map((s) => ({ ...s, local: false }));
  for (const o of ops) {
    if (o.state === 'rejected') continue;
    if (o.kind === 'depart') { const t = tours.find((x) => x.id === o.tour); if (t && t.status === 'chargee') { t.status = 'en_cours'; t.local = true; } }
    else if (o.kind === 'deliver' || o.kind === 'fail') {
      const s = stops.find((x) => x.id === o.stop);
      if (s && s.status === 'a_livrer') { s.status = o.kind === 'deliver' ? 'livre' : 'echec'; s.receiver = o.receiver || s.receiver; s.fail_reason = o.reason || s.fail_reason; s.local = true; }
    }
  }
  return { tours, stops };
}
