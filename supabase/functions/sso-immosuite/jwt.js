// JWT HS256 minimal (Web Crypto) — identique sous Deno et Node ≥ 20.
const enc = new TextEncoder();
const b64u = (bytes) => btoa(String.fromCharCode(...new Uint8Array(bytes))).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
const b64uJson = (o) => b64u(enc.encode(JSON.stringify(o)));

export async function signHS256(payload, secret) {
  if (!secret || secret.length < 32) throw new Error('secret JWT absent ou trop court');
  const data = `${b64uJson({ alg: 'HS256', typ: 'JWT' })}.${b64uJson(payload)}`;
  const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return `${data}.${b64u(await crypto.subtle.sign('HMAC', key, enc.encode(data)))}`;
}

// Claims attendus par les politiques RLS pi_* (voir 0008_immosuite.sql : immo_gate)
export function immoClaims(userId, level, now = Math.floor(Date.now() / 1000), ttl = 3600) {
  if (!['read', 'write', 'admin'].includes(level)) throw new Error('niveau invalide');
  return { iss: 'odef-sso', aud: 'authenticated', role: 'authenticated', sub: userId, app: 'immosuite', immo_level: level, iat: now, exp: now + ttl };
}
