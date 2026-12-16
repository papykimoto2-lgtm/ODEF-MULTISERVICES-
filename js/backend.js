// Fabrique du client de données : Neon (Data API + Neon Auth) si configuré, sinon Supabase.
// Seules des URLs publiques sont utilisées : aucun secret côté client.
const NOT_SUPPORTED = { data: null, error: { message: 'Fonction non disponible sur ce backend' } };

function neonClient({ NEON_AUTH_URL: AUTH, NEON_DATA_API_URL: REST }) {
  let jwt = null, exp = 0;
  const post = (path, body) => fetch(AUTH + path, { method: 'POST', credentials: 'include', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body ?? {}) });
  // Jeton JWT court (≈15 min) renouvelé à partir de la session (cookie Neon Auth)
  async function token() {
    if (jwt && Date.now() < exp - 30000) return jwt;
    const r = await fetch(AUTH + '/token', { credentials: 'include' });
    if (!r.ok) { jwt = null; return null; }
    const t = (await r.json()).token;
    if (!t) { jwt = null; return null; }
    jwt = t;
    try { exp = JSON.parse(atob(t.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))).exp * 1000; } catch { exp = Date.now() + 60000; }
    return jwt;
  }
  const authedFetch = async (url, init = {}) => {
    const t = await token();
    const h = new Headers(init.headers);
    if (t) h.set('authorization', 'Bearer ' + t);
    return fetch(url, { ...init, headers: h });
  };
  const pg = new window.PostgrestClient(REST, { fetch: authedFetch });
  const userOf = (t) => { const p = JSON.parse(atob(t.split('.')[1].replace(/-/g, '+').replace(/_/g, '/'))); return { id: p.sub, email: p.email }; };
  return {
    from: (t) => pg.from(t),
    rpc: (f, a, o) => pg.rpc(f, a, o),
    auth: {
      async getSession() { const t = await token(); return { data: { session: t ? { user: userOf(t) } : null }, error: null }; },
      async signInWithPassword({ email, password }) {
        const r = await post('/sign-in/email', { email, password });
        if (!r.ok) return { data: null, error: { message: r.status === 403 ? 'Domaine non autorisé (Neon Auth) : utilisez l\'adresse de production.' : 'Identifiants invalides' } };
        jwt = null; await token();
        return { data: {}, error: null };
      },
      async signOut() { try { await post('/sign-out'); } catch { /* déjà déconnecté */ } jwt = null; return { error: null }; }
    },
    storage: { from: () => ({ createSignedUrl: async () => NOT_SUPPORTED, remove: async () => NOT_SUPPORTED, upload: async () => NOT_SUPPORTED }) },
    functions: { invoke: async () => NOT_SUPPORTED }
  };
}

export function createBackend(CFG) {
  if (CFG.NEON_AUTH_URL && CFG.NEON_DATA_API_URL) return neonClient(CFG);
  if (CFG.SUPABASE_URL && CFG.SUPABASE_ANON_KEY) return window.supabase.createClient(CFG.SUPABASE_URL, CFG.SUPABASE_ANON_KEY, { auth: { persistSession: true, autoRefreshToken: true } });
  return null;
}
