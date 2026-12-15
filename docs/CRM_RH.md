# CRM & RH (J9)

## CRM
- Pipeline configurable (`crm_stages`, 9 étapes par défaut). Initialisation : `select public.seed_crm(id) from public.tenants;` (SQL editor) ou ouverture du CRM par un admin (`crm_init`).
- Visibilité : un utilisateur voit ses prospects ; responsables (manager+) voient tout. Changement d'étape uniquement via `crm_move_lead` (journal `crm_stage_log`). « Contrat signé » crée la fiche client (Tiers).
- Messages : WhatsApp (`wa.me`) et email (`mailto:`) avec modèles ; chaque message est consigné (`crm_activities`) et placé dans `crm_outbox` (statut `queued`). **Point d'extension** : une Edge Function pourra lire `queued`, appeler l'API officielle WhatsApp Business / email, puis passer le statut à `sent`/`failed`. Aucun envoi automatique tant qu'aucun connecteur n'est branché.

## RH
- Droits : employé (user) = ses congés seulement ; manager = personnel, présences, congés (décision, jamais les siens) ; admin/owner = rémunération, évaluations, paie ; owner = paramètres de paie.
- Paie : **aucun taux légal préchargé** (CNPS, ITS…). Le propriétaire saisit les paramètres puis les valide (`hr_settings.params_validated`) ; sans cela, la génération est refusée. Retenues légales (ITS, etc.) à saisir comme éléments `retenue_legale` validés par l'expert paie.
- Calcul : brut = base + heures sup. (base / heures mensuelles × coef.) + primes/indemnités ; net = brut − cotisations salariales (taux paramétré) − retenues légales saisies − retenues/avances. Net négatif refusé.
- Contrôle interne : le validateur de la paie ≠ générateur (sauf propriétaire) ; paie validée = éléments et présences du mois verrouillés.
- **Non fait** : écritures comptables de paie (661/421/431/447…), prorata d'absences non payées, solde de congés acquis, bulletin imprimable. À valider avec l'expert-comptable / paie avant implémentation.
