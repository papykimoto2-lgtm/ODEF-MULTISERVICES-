// Concurrence réelle sur une branche Neon DE TEST : 2 connexions indépendantes + 1 observateur.
// Usage : NEON_URL=<url de la branche de test> node tests/neon/concurrency.mjs
// Dépendances (hors dépôt) : @neondatabase/serverless ws https-proxy-agent ; HTTPS_PROXY si requis.
// Preuve : A insère puis dort ; B démarre pendant ce temps ; l'observateur doit voir B BLOQUÉ (wait_event_type=Lock),
//          puis B est refusé après le COMMIT de A. Refuse de tourner sur la branche nommée « production ».
import { Client, neonConfig } from '@neondatabase/serverless'; import ws from 'ws';
if (process.env.HTTPS_PROXY) { const { HttpsProxyAgent } = await import('https-proxy-agent'); const a = new HttpsProxyAgent(process.env.HTTPS_PROXY); neonConfig.webSocketConstructor = class extends ws { constructor(u, p) { super(u, p, { agent: a }); } }; } else neonConfig.webSocketConstructor = ws;
const url = process.env.NEON_URL; if (!url) throw new Error('NEON_URL requis');
const T = '49275210-1127-4fd8-b281-2422606ca501', D = 9, sleep = ms => new Promise(r => setTimeout(r, ms));
const mk = async () => { const c = new Client(url); await c.connect(); return c; };
const [A, B, O] = [await mk(), await mk(), await mk()];
const one = async (c, q, p) => (await c.query(q, p)).rows;
const V = (await one(O, "select id from public.trp_vehicles where tenant_id=$1 and plate='9996 ZZ 99'", [T]))[0]?.id;
const C = (await one(O, "select id from public.parties where tenant_id=$1 and name='Client Conc'", [T]))[0]?.id;
if (!V || !C) { console.log('FAIL fixtures absentes'); process.exit(2); }
const ts = async c => (await one(c, "select to_char(clock_timestamp(),'HH24:MI:SS.MS') t, pg_backend_pid() pid"))[0];
const ins = (c, label) => c.query("insert into public.trp_trips(tenant_id,vehicle_id,customer_id,trip_date,origin,destination,cargo,price) values ($1,$2,$3,current_date+$4::int,'Abidjan',$5,'Sacs',1)", [T, V, C, D, 'Neon-' + label]);
const log = {};
const runA = (async () => { await A.query('begin'); log.A = { pid: (await ts(A)).pid, start: (await ts(A)).t }; await ins(A, 'A'); log.A.insere = (await ts(A)).t; await sleep(8000); await A.query('commit'); log.A.commit = (await ts(A)).t; })();
await sleep(2000);
const runB = (async () => { await B.query('begin'); log.B = { pid: (await ts(B)).pid, start: (await ts(B)).t }; try { await ins(B, 'B'); log.B.resultat = 'ACCEPTE'; await B.query('commit'); } catch (e) { log.B.resultat = 'REFUSE: ' + e.message; await B.query('rollback'); } log.B.fin = (await ts(B)).t; })();
await sleep(3000);
const obs = await one(O, "select pid, state, wait_event_type, wait_event from pg_stat_activity where datname=current_database() and pid in ($1,$2) order by pid", [log.A.pid, log.B.pid]);
console.log('observateur pendant le sommeil de A :', JSON.stringify(obs));
await Promise.all([runA, runB]);
console.log(JSON.stringify(log, null, 1));
const n = (await one(O, "select count(*)::int n from public.trp_trips where vehicle_id=$1 and trip_date=current_date+$2::int", [V, D]))[0].n;
const bloque = obs.some(r => r.pid === log.B.pid && r.wait_event_type === 'Lock');
const apres = log.B.fin >= log.A.commit;   // B ne se termine qu'après le COMMIT de A (même jour : comparaison lexicographique HH24:MI:SS.MS)
console.log(`voyages=${n} ; B bloqué (Lock)=${bloque} ; B terminé après commit de A=${apres} ; B ${log.B.resultat}`);
const ok = n === 1 && bloque && apres && log.B.resultat.startsWith('REFUSE');
console.log(ok ? 'PASS concurrence Neon : chevauchement prouvé, 1 seul voyage' : 'FAIL concurrence Neon');
await Promise.all([A.end(), B.end(), O.end()]); process.exit(ok ? 0 : 1);
