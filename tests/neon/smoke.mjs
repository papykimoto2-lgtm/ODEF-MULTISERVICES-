// Tests de fumée Neon : Auth, Data API, RPC, écriture, isolation inter-tenant, refus sans jeton.
// Env : AUTH, REST, A_EMAIL, A_PW, B_EMAIL, B_PW, B_TENANT (uuid du tenant B), A_TENANT. Origin : http://localhost:3000
if (process.env.HTTPS_PROXY) { try { const u = await import('undici'); u.setGlobalDispatcher(new u.ProxyAgent(process.env.HTTPS_PROXY)); } catch { /* undici absent : fetch direct */ } }
const { AUTH, REST, A_EMAIL, A_PW, B_EMAIL, B_PW, B_TENANT, A_TENANT } = process.env;
if (!AUTH || !REST || !A_EMAIL || !A_PW || !B_EMAIL || !B_PW || !A_TENANT || !B_TENANT) { console.log('SKIP : variables absentes (AUTH, REST, A_*, B_*)'); process.exit(0); } const O = { origin: 'http://localhost:3000' };
let ok = 0, ko = 0; const t = (name, cond, extra = '') => { cond ? ok++ : ko++; console.log(`${cond ? 'OK  ' : 'FAIL'} ${name}${extra ? ' — ' + extra : ''}`); };
async function login(email, pw) {
  const r = await fetch(AUTH + '/sign-in/email', { method: 'POST', headers: { 'content-type': 'application/json', ...O }, body: JSON.stringify({ email, password: pw }) });
  if (!r.ok) return { status: r.status };
  const ck = r.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ');
  const j = await (await fetch(AUTH + '/token', { headers: { cookie: ck, ...O } })).json();
  return { status: 200, jwt: j.token };
}
const api = (jwt, path, init = {}) => fetch(REST + path, { ...init, headers: { 'content-type': 'application/json', ...(jwt ? { authorization: 'Bearer ' + jwt } : {}), prefer: 'return=representation', ...(init.headers || {}) } });
const js = async (r) => { try { return await r.json(); } catch { return null; } };

// Neon Auth
const bad = await login(A_EMAIL, 'mauvais-mot-de-passe'); t('Auth : mot de passe erroné refusé', bad.status >= 400, 'HTTP ' + bad.status);
const A = await login(A_EMAIL, A_PW); t('Auth : connexion A + JWT', A.status === 200 && A.jwt?.split('.').length === 3);
const B = await login(B_EMAIL, B_PW); t('Auth : connexion B + JWT', B.status === 200 && !!B.jwt);
const claims = JSON.parse(Buffer.from(A.jwt.split('.')[1], 'base64url')); t('JWT : role=authenticated, sub présent', claims.role === 'authenticated' && /^[0-9a-f-]{36}$/.test(claims.sub));
// Refus sans jeton
let r = await api(null, '/profiles'); t('Sans jeton : /profiles refusé', r.status === 401, 'HTTP ' + r.status + ' ' + (await js(r))?.code);
r = await api(null, '/rpc/my_access', { method: 'POST', body: '{}' }); t('Sans jeton : RPC refusée', r.status === 401);
r = await api('xxx.yyy.zzz', '/profiles'); t('Jeton invalide refusé', r.status === 401, 'HTTP ' + r.status);
r = await api(A.jwt.slice(0, -4) + 'AAAA', '/profiles'); t('Jeton à signature altérée refusé', r.status === 401, 'HTTP ' + r.status);
// Lecture / RPC
let d = await js(await api(A.jwt, '/profiles?select=role,tenant_id')); t('A : ne voit que les profils de son tenant (dont owner)', Array.isArray(d) && d.length >= 1 && d.some((r) => r.role === 'owner') && d.every((r) => r.tenant_id === A_TENANT), JSON.stringify(d));
d = await js(await api(A.jwt, '/rpc/my_access', { method: 'POST', body: '{}' })); t('RPC my_access', d?.role === 'owner' && d?.scope === 'all');
// Écriture
const name = 'Smoke ' + Date.now();
r = await api(A.jwt, '/btp_projects', { method: 'POST', body: JSON.stringify({ name, status: 'en_cours', budget: 500000 }) }); d = await js(r);
t('Écriture : A crée un chantier (tenant forcé)', r.status === 201 && d?.[0]?.tenant_id === A_TENANT, d?.[0]?.code);
const pid = d?.[0]?.id;
r = await api(A.jwt, `/btp_projects?id=eq.${pid}`, { method: 'PATCH', body: JSON.stringify({ status: 'termine' }) }); t('Écriture : A modifie son chantier', r.status === 200);
// Isolation inter-tenant
d = await js(await api(A.jwt, '/btp_projects?select=id,tenant_id')); t('Isolation : A ne voit que son tenant', d.every((x) => x.tenant_id === A_TENANT) && d.length >= 1, d.length + ' ligne(s)');
d = await js(await api(B.jwt, '/btp_projects?select=id,tenant_id,name')); t('Isolation : B ne voit pas les chantiers de A', d.every((x) => x.tenant_id === B_TENANT) && !d.some((x) => x.id === pid), d.length + ' ligne(s)');
d = await js(await api(A.jwt, `/btp_projects?tenant_id=eq.${B_TENANT}&select=id`)); t('Isolation : filtre explicite sur tenant B → 0 ligne', d.length === 0);
d = await js(await api(B.jwt, `/btp_projects?id=eq.${pid}&select=id`)); t('Isolation : B lit le chantier de A par id → 0 ligne', d.length === 0);
r = await api(A.jwt, '/btp_projects', { method: 'POST', body: JSON.stringify({ name: 'Intrusion', tenant_id: B_TENANT }) }); t('Isolation : A écrit dans le tenant B refusé', r.status >= 400, 'HTTP ' + r.status);
r = await api(B.jwt, `/btp_projects?id=eq.${pid}`, { method: 'PATCH', body: JSON.stringify({ name: 'Piraté' }) }); d = await js(r); t('Isolation : B modifie le chantier de A → 0 ligne', Array.isArray(d) ? d.length === 0 : r.status >= 400);
r = await api(B.jwt, `/btp_projects?id=eq.${pid}`, { method: 'DELETE' }); d = await js(r); t('Isolation : B supprime le chantier de A → 0 ligne', Array.isArray(d) ? d.length === 0 : r.status >= 400);
r = await api(B.jwt, '/rpc/btp_set_member', { method: 'POST', body: JSON.stringify({ p_project: pid, p_user: claims.sub, p_on: true }) }); t('Isolation : RPC sur chantier de A par B refusée', r.status >= 400, (await js(r))?.message);
d = await js(await api(B.jwt, '/audit_log?select=id,tenant_id')); t('Isolation : journal d\'audit de B sans lignes de A', d.every((x) => x.tenant_id === B_TENANT));
// Sécurité des privilèges
r = await api(A.jwt, `/profiles?id=eq.${claims.sub}`, { method: 'PATCH', body: JSON.stringify({ role: 'user' }) }); t('Privilèges : modification directe de profiles.role refusée', r.status === 403 || r.status === 401, 'HTTP ' + r.status);
r = await api(A.jwt, '/audit_log?id=gt.0', { method: 'PATCH', body: JSON.stringify({ reason: 'x' }) }); t('Journal : modification refusée', r.status >= 400, 'HTTP ' + r.status);
r = await api(A.jwt, '/user_modules', { method: 'POST', body: JSON.stringify({ user_id: claims.sub, module_code: 'btp', level: 'admin' }) }); t('Privilèges : insertion directe user_modules refusée', r.status >= 400, 'HTTP ' + r.status);
await api(A.jwt, `/btp_projects?id=eq.${pid}`, { method: 'DELETE' });
console.log(`\nRésultat : ${ok} OK, ${ko} FAIL`); process.exit(ko ? 1 : 0);
