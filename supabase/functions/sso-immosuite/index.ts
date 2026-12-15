// Edge Function sso-immosuite — pont SSO HUB → ImmoSuite (même projet Supabase).
// Déploiement : supabase functions deploy sso-immosuite   (verify_jwt activé : session HUB obligatoire)
// Secrets : SUPABASE_JWT_SECRET (secret JWT du projet), ALLOWED_ORIGINS (origines du HUB, séparées par des virgules).
// SUPABASE_URL et SUPABASE_ANON_KEY sont fournis par la plateforme. Aucune clé n'est exposée au client.
import { immoClaims, signHS256 } from './jwt.js';

const SB_URL = Deno.env.get('SUPABASE_URL')!;
const ANON = Deno.env.get('SUPABASE_ANON_KEY')!;
const SECRET = Deno.env.get('SUPABASE_JWT_SECRET') ?? '';
const ORIGINS = (Deno.env.get('ALLOWED_ORIGINS') ?? '').split(',').map((s) => s.trim()).filter(Boolean);
const TTL = 3600;

const cors = (origin: string | null) => (origin && ORIGINS.includes(origin)
  ? { 'Access-Control-Allow-Origin': origin, 'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info', 'Access-Control-Allow-Methods': 'POST, OPTIONS', Vary: 'Origin' }
  : { Vary: 'Origin' });
const reply = (o: unknown, s: number, origin: string | null) => new Response(JSON.stringify(o), { status: s, headers: { ...cors(origin), 'Content-Type': 'application/json', 'Cache-Control': 'no-store' } });

// Appel PostgREST avec le jeton de l'utilisateur : les droits sont ceux de la base, pas ceux de la fonction.
const rpc = async (name: string, args: unknown, token: string) => {
  const r = await fetch(`${SB_URL}/rest/v1/rpc/${name}`, { method: 'POST', headers: { apikey: ANON, Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify(args) });
  return r.ok ? await r.json() : null;
};

Deno.serve(async (req) => {
  const origin = req.headers.get('origin');
  if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: cors(origin) });
  if (req.method !== 'POST') return reply({ error: 'méthode' }, 405, origin);
  if (origin && !ORIGINS.includes(origin)) return reply({ error: 'origine refusée' }, 403, origin);
  const token = (req.headers.get('authorization') ?? '').replace(/^Bearer\s+/i, '');
  if (!token) return reply({ error: 'session requise' }, 401, origin);
  try {
    const u = await fetch(`${SB_URL}/auth/v1/user`, { headers: { apikey: ANON, Authorization: `Bearer ${token}` } });
    if (!u.ok) return reply({ error: 'session invalide' }, 401, origin);
    const user = await u.json();
    let level: string | null = null;
    for (const need of ['admin', 'write', 'read']) {
      if ((await rpc('has_module', { m: 'immo', need }, token)) === true) { level = need; break; }
    }
    if (!level) return reply({ error: 'accès Immobilier refusé' }, 403, origin);
    const jwt = await signHS256(immoClaims(user.id, level, Math.floor(Date.now() / 1000), TTL), SECRET);
    return reply({ token: jwt, expires_in: TTL, user: { id: user.id, level } }, 200, origin);
  } catch (_e) {
    return reply({ error: 'erreur serveur' }, 500, origin);
  }
});
