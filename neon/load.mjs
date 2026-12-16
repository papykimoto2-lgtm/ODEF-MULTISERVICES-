// Usage : NEON_URL='postgresql://…' npm i @neondatabase/serverless ws https-proxy-agent && node neon/load.mjs neon/01_platform_neon.sql supabase/dist/all_0001_0022.sql
// Chaque fichier s'exécute dans une transaction. Ne jamais committer l'URL de connexion.
import { Client, neonConfig } from '@neondatabase/serverless';
import ws from 'ws'; import fs from 'fs';
if (process.env.HTTPS_PROXY) { const { HttpsProxyAgent } = await import('https-proxy-agent'); const agent = new HttpsProxyAgent(process.env.HTTPS_PROXY); neonConfig.webSocketConstructor = class extends ws { constructor(a, p) { super(a, p, { agent }); } }; } else neonConfig.webSocketConstructor = ws;
const c = new Client(process.env.NEON_URL); await c.connect();
for (const f of process.argv.slice(2)) {
  try { await c.query('begin;\n' + fs.readFileSync(f, 'utf8').replaceAll('references auth.users(id) on delete cascade', '') + '\ncommit;'); console.log('OK', f); }
  catch (e) { await c.query('rollback').catch(() => {}); console.error('ERR', f, e.message); process.exit(1); }
}
await c.end();
