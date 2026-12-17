# Intégration ImmoSuite (J7) — même projet Supabase

## État des phases
| Phase | Contenu | État |
|---|---|---|
| A — Lien | Tuile Immobilier, URL ImmoSuite par client (Comptabilité → Paramètres) | ✅ livré |
| B — Indicateurs | `immo_kpi()` (lots, ventes, encaissements, baux, loyers), module Immobilier, bloc cockpit DG | ✅ livré, testé sur PostgreSQL |
| C — SSO | Fonction `sso-immosuite` + porte RLS `immo_gate()` + `immo_secure_tables()` | 🟡 base et fonction prêtes ; patch ImmoSuite à appliquer ; fonction non déployée ni testée de bout en bout (Deno absent ici : seule la signature JWT est testée) |
| D — Services partagés | Tiers, fournisseurs, compta immo ↔ SYSCOHADA | ❌ non fait |

## Constats vérifiés dans ImmoSuite (commit de7cc99)
- Clé anon d'un projet tiers **codée en dur** (`index.html`, champ `cfg-key`) : à retirer dans la copie ODEF.
- ImmoSuite sait déjà présenter un jeton de session à PostgREST : `STAFF` / `sbAuth()` (jeton émis par l'Edge Function `staff-login`, absente du dépôt). Le pont SSO réutilise ce mécanisme.
- Le SQL correctif généré par ImmoSuite crée des politiques `using (true)` pour `anon` : **ouvert à tout porteur de la clé anon**, qui est publique. Dans un projet partagé avec le HUB, c'est inacceptable → `immo_secure_tables()`.
- Les données sont dans `pi_*(id text, data jsonb, updated_at)`. Le HUB ne lit jamais ces tables en direct.

## Installation (ordre impératif)
1. Appliquer `supabase/dist/all_0001_0032.sql`.
2. **Ne pas** brancher ImmoSuite sur ce projet avant l'étape 5.
3. Déployer la fonction : `supabase functions deploy sso-immosuite`. Secrets : `SUPABASE_JWT_SECRET`, `ALLOWED_ORIGINS` (URL du HUB). Si le projet utilise des clés JWT asymétriques, le secret historique peut être indisponible : à vérifier avant.
4. Dans la copie ODEF d'ImmoSuite : configurer l'URL/clé du projet ODEF (jamais celles d'un autre client) et ajouter, après `staffCharger()` :
```js
(function () {
  var m = /[#&]sso=([^&]+)/.exec(location.hash); if (!m) return;
  try {
    var t = decodeURIComponent(m[1]), p = JSON.parse(atob(t.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')));
    STAFF = { token: t, expire: p.exp * 1000 - 60000, user: { id: p.sub, level: p.immo_level } };
    localStorage.setItem('sb_staff', JSON.stringify(STAFF));
    history.replaceState(null, '', location.pathname + location.search);
  } catch (e) {}
})();
```
5. Créer les tables `pi_*` (ImmoSuite → Cloud/Sync → diagnostic), puis dans le SQL Editor : `select public.immo_secure_tables();` (idempotent, à relancer après chaque nouvelle table). Supprime les politiques ouvertes, conserve les politiques scopées des portails clients, ajoute la porte SSO.
6. Contrôle : avec la clé anon seule, `select count(*) from pi_users` doit renvoyer 0.
7. Renseigner l'URL ImmoSuite dans les paramètres du HUB.

## Contrat du jeton
`app = 'immosuite'`, `immo_level ∈ read|write|admin` (déduit du niveau du module `immo` dans le HUB), `role = 'authenticated'`, durée 1 h, transmis dans le fragment d'URL (jamais envoyé au serveur). Lecture : tout niveau. Écriture : `write` ou `admin`.

## Limites connues
- Le jeton ouvre l'accès aux **données** ; l'écran de connexion applicatif d'ImmoSuite (`pi_users`) n'est pas court-circuité.
- Les indicateurs supposent les champs `statut`, `prix`, `date_vente`, `montant`, `date`, `loyer` : à valider sur des données réelles ODEF.
- Montants texte avec séparateurs non numériques (ex. « 15 000 F ») comptés à 0.
- Indicateurs immo **non consolidés** avec la comptabilité du HUB (phase D).
