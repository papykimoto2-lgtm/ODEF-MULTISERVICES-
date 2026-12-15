// Passerelle locale : fichiers statiques + auth (mots de passe) + proxy PostgREST. DÉMO LOCALE UNIQUEMENT.
import http from 'node:http';
import { createHmac, randomBytes, timingSafeEqual } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { join, normalize, extname } from 'node:path';
import pg from 'pg';

const { JWT_SECRET, DATABASE_URL, REST_URL = 'http://rest:3000', APP_DIR = '/app', PORT = 8080 } = process.env;
if (!JWT_SECRET || JWT_SECRET.length < 32) throw new Error('JWT_SECRET (32+ caractères) requis');
const db = new pg.Pool({ connectionString: DATABASE_URL, max: 4 });
const b64 = (o) => Buffer.from(typeof o === 'string' ? o : JSON.stringify(o)).toString('base64url');
const sign = (p) => { const h = b64({ alg: 'HS256', typ: 'JWT' }), b = b64(p); return `${h}.${b}.${createHmac('sha256', JWT_SECRET).update(`${h}.${b}`).digest('base64url')}`; };
const verify = (t) => { const [h, b, s] = String(t).split('.'); if (!s) return null; const e = createHmac('sha256', JWT_SECRET).update(`${h}.${b}`).digest(); const g = Buffer.from(s, 'base64url');
  if (g.length !== e.length || !timingSafeEqual(g, e)) return null; const p = JSON.parse(Buffer.from(b, 'base64url')); return p.exp > Date.now() / 1000 ? p : null; };
const ANON = sign({ role: 'anon', iss: 'odef-local', exp: 4102444800 });
const refresh = new Map(); const fails = new Map();
const userObj = (u) => ({ id: u.id, aud: 'authenticated', role: 'authenticated', email: u.email, app_metadata: { provider: 'email' }, user_metadata: {}, created_at: u.created_at });
function session(u) {
  const now = Math.floor(Date.now() / 1000); const rt = randomBytes(24).toString('base64url'); refresh.set(rt, u.id);
  return { access_token: sign({ aud: 'authenticated', role: 'authenticated', sub: u.id, email: u.email, iat: now, exp: now + 3600, app_metadata: { provider: 'email' }, user_metadata: {} }), token_type: 'bearer', expires_in: 3600, expires_at: now + 3600, refresh_token: rt, user: userObj(u) };
}
const send = (res, code, obj, extra = {}) => { res.writeHead(code, { 'content-type': 'application/json', 'cache-control': 'no-store', ...extra }); res.end(obj === undefined ? '' : JSON.stringify(obj)); };
const readBody = (req) => new Promise((ok, ko) => { const c = []; let n = 0; req.on('data', (d) => { n += d.length; if (n > 1e6) { ko(new Error('trop gros')); req.destroy(); } else c.push(d); }); req.on('end', () => ok(Buffer.concat(c))); req.on('error', ko); });
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css', '.json': 'application/json', '.webmanifest': 'application/manifest+json', '.svg': 'image/svg+xml', '.png': 'image/png', '.ico': 'image/x-icon' };
const SEC = { 'x-content-type-options': 'nosniff', 'referrer-policy': 'same-origin', 'x-frame-options': 'DENY' };

async function auth(req, res, path, url) {
  if (path === '/auth/v1/token' && req.method === 'POST') {
    const body = JSON.parse((await readBody(req)).toString() || '{}'); const grant = url.searchParams.get('grant_type');
    if (grant === 'password') {
      const email = String(body.email || '').trim().toLowerCase(); const f = fails.get(email) || { n: 0, until: 0 };
      if (f.until > Date.now()) return send(res, 429, { error: 'over_request_rate_limit', error_description: 'Trop de tentatives, patientez une minute.', msg: 'Trop de tentatives, patientez une minute.' });
      const { rows } = await db.query('select id, email, created_at from auth.users where lower(email) = $1 and encrypted_password = extensions.crypt($2, encrypted_password)', [email, String(body.password || '')]);
      if (!rows[0]) { f.n++; if (f.n >= 5) { f.until = Date.now() + 60000; f.n = 0; } fails.set(email, f); return send(res, 400, { error: 'invalid_grant', error_description: 'Invalid login credentials', msg: 'Invalid login credentials' }); }
      fails.delete(email); return send(res, 200, session(rows[0]));
    }
    if (grant === 'refresh_token') {
      const id = refresh.get(body.refresh_token); refresh.delete(body.refresh_token); if (!id) return send(res, 400, { error: 'invalid_grant', error_description: 'Invalid Refresh Token', msg: 'Invalid Refresh Token' });
      const { rows } = await db.query('select id, email, created_at from auth.users where id = $1', [id]); return rows[0] ? send(res, 200, session(rows[0])) : send(res, 400, { error: 'invalid_grant', msg: 'Invalid Refresh Token' });
    }
    return send(res, 400, { error: 'unsupported_grant_type', msg: 'unsupported' });
  }
  if (path === '/auth/v1/user' && req.method === 'GET') {
    const p = verify((req.headers.authorization || '').replace(/^Bearer /i, '')); if (!p?.sub) return send(res, 401, { msg: 'invalid JWT', error: 'invalid_token' });
    const { rows } = await db.query('select id, email, created_at from auth.users where id = $1', [p.sub]); return rows[0] ? send(res, 200, userObj(rows[0])) : send(res, 401, { msg: 'user not found' });
  }
  if (path === '/auth/v1/logout') { res.writeHead(204); return res.end(); }
  return send(res, 404, { msg: 'non pris en charge en démo locale' });
}

function rest(req, res, path) {
  const url = new URL(REST_URL); const hdr = { ...req.headers, host: url.host }; delete hdr.apikey; delete hdr.connection;
  const p = http.request({ hostname: url.hostname, port: url.port, path: path.replace(/^\/rest\/v1/, '') || '/', method: req.method, headers: hdr }, (r) => { res.writeHead(r.statusCode, r.headers); r.pipe(res); });
  p.on('error', () => send(res, 502, { message: 'PostgREST indisponible' })); req.pipe(p);
}

async function staticFile(res, path) {
  let rel = decodeURIComponent(path === '/' ? '/index.html' : path); const f = normalize(join(APP_DIR, rel));
  if (!f.startsWith(APP_DIR + '/') || /(^|\/)(local|supabase|docs|\.git)(\/|$)/.test(f.slice(APP_DIR.length))) { res.writeHead(404); return res.end(); }
  try { const d = await readFile(f); res.writeHead(200, { 'content-type': MIME[extname(f)] || 'application/octet-stream', 'cache-control': 'no-cache', ...SEC }); res.end(d); } catch { res.writeHead(404); res.end('Introuvable'); }
}

http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://x'); const path = url.pathname;
    if (path === '/js/config.js') { const src = (await readFile(join(APP_DIR, 'js/config.js'), 'utf8')).replace("SUPABASE_URL: ''", `SUPABASE_URL: location.origin`).replace("SUPABASE_ANON_KEY: ''", `SUPABASE_ANON_KEY: '${ANON}'`);
      res.writeHead(200, { 'content-type': MIME['.js'], 'cache-control': 'no-store', ...SEC }); return res.end(src); }
    if (path.startsWith('/auth/v1/')) return await auth(req, res, path, url);
    if (path.startsWith('/rest/v1/') || path === '/rest/v1') return rest(req, res, path + url.search);
    if (path.startsWith('/storage/v1/')) return send(res, 501, { message: 'Stockage non disponible en démo locale' });
    if (req.method !== 'GET' && req.method !== 'HEAD') { res.writeHead(405); return res.end(); }
    return await staticFile(res, path);
  } catch (e) { console.error(e); send(res, 500, { message: 'Erreur interne' }); }
}).listen(PORT, () => console.log(`ODEF démo locale : http://localhost:${PORT}`));
