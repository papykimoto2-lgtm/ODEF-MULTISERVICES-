# Facture électronique — point d'extension

Aucun standard fiscal implémenté. Le socle fournit une file d'envoi neutre.

## Activation
`tenant_settings.einvoice_enabled = true` (Comptabilité → Paramètres). Chaque facture/avoir **émis** crée une ligne dans `acct_einvoice_outbox`, dans la même transaction que l'écriture comptable.

## Table `acct_einvoice_outbox`
| Colonne | Rôle |
|---|---|
| `invoice_id` | unique : une ligne par facture |
| `status` | `pending` → `sent` → `accepted` / `rejected` / `error` |
| `payload` | JSON `odef.einvoice.v1` (vendeur, acheteur, lignes, totaux HT/TVA/TTC), généré par `acct_einvoice_payload()` |
| `response` | réponse brute de la plateforme |
| `attempts` | compteur de tentatives |

Lecture : admins et propriétaires (RLS). Écriture : service role uniquement (aucun droit INSERT/UPDATE/DELETE côté client).

## Connecteur (à écrire une fois la plateforme choisie)
1. Edge Function planifiée (cron 1 min), clé `service_role` en secret serveur.
2. `select … from acct_einvoice_outbox where status in ('pending','error') and attempts < 5 order by created_at limit 20 for update skip locked`.
3. Transformer `payload` vers le format de la plateforme, appeler l'API, stocker `response`.
4. Mettre à jour `status`, `attempts`, `updated_at` ; refléter `acct_invoices.einvoice_status` / `einvoice_ref`.
5. Journaliser les rejets dans `audit_log`, notifier les managers.

## Contraintes
- Facture émise immuable : correction par avoir (`acct_credit_note`).
- Numérotation sans trou (`acct_counters`).
- Payload versionné : ajouter une version, ne pas modifier `v1`.
