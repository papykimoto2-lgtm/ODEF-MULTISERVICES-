# Démo locale ODEF

Pile complète en local (PostgreSQL 16 + PostgREST + passerelle Node) avec les migrations 0001→0010 et des données fictives.
**Démo uniquement** : secrets fixes, écoute sur `127.0.0.1`, stockage de documents non fourni.

```bash
cd local
docker compose up --build        # première fois ~2 min
# puis http://localhost:8080
docker compose down -v           # tout effacer / repartir de zéro
```

| Compte | Rôle | Mot de passe |
|---|---|---|
| direction@odef.demo | owner (tout, cockpit DG, paie) | `Demo-Odef-2026` |
| manager@odef.demo | manager (modules en écriture, pas de compta/paie) | `Demo-Odef-2026` |
| commercial@odef.demo | user (lecture BTP/Matériaux, ses propres prospects) | `Demo-Odef-2026` |

La passerelle sert l'application, remplace `js/config.js` à la volée (URL + clé anon locale), gère la connexion (limitation : 5 échecs → 1 min) et relaie `/rest/v1` vers PostgREST. Les règles RLS sont celles de la production.
Non couvert : Storage (documents), Realtime, SSO ImmoSuite (Edge Function).
