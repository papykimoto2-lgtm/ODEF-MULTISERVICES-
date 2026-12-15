const V='odef-hub-v1',F=['./','index.html','css/hub.css','js/app.js','js/config.js','js/modules.js','js/ui.js','js/services/parties.js','js/services/documents.js','js/services/approvals.js','js/services/notifications.js','js/services/facturation.js','js/services/tresorerie.js','js/services/compta.js','js/services/cockpit.js','js/modules/btp.js','js/modules/materiaux.js','js/modules/engins.js','js/modules/transport.js','js/modules/immo.js','vendor/supabase.js'];
self.addEventListener('install',e=>e.waitUntil(caches.open(V).then(c=>c.addAll(F))));
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==V).map(x=>caches.delete(x))))));
self.addEventListener('fetch',e=>{const u=new URL(e.request.url);if(e.request.method!=='GET'||u.origin!==location.origin)return;
  e.respondWith(fetch(e.request).then(r=>{const c=r.clone();caches.open(V).then(x=>x.put(e.request,c));return r}).catch(()=>caches.match(e.request)))});
