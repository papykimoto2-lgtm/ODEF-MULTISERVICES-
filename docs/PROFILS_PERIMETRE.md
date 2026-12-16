# Profils de poste et périmètre (J11)

Niveau hiérarchique (`profiles.role`) : owner 4 > admin 3 > manager 2 > user 1. Un **profil de poste** fixe niveau, modules, périmètre et permissions fines.

| Profil | Niveau | Périmètre | Modules |
|---|---|---|---|
| Admin général, DG, DAF | admin | tout | tous (admin) |
| Resp. commercial/BTP/immo/transport/engins/matériaux/soudure/froid | manager | tout | module propre |
| Comptable | manager + `compta.write` | tout | compta (lecture + écriture) |
| Gestionnaire de stock | user | tout | matériaux (écriture) |
| Chef de chantier | user | affecté | btp (écriture) |
| Chauffeur | user | affecté | transport (écriture) |
| Technicien | user | affecté | froid (écriture) |
| Commercial | user | tout | lecture |

## Périmètre « affecté »
- BTP : `btp_project_members` (RPC `btp_set_member`). Voit ses chantiers seulement ; pas de devis, situations, sous-traitants, tiers.
- Transport : `trp_drivers.user_id` (RPC `trp_link_driver`). Voit ses missions/véhicule ; ne modifie que statut, km, frais.
- Froid : `fro_interventions.technician_id` (RPC `fro_assign_technician`). Démarre, ajoute pièces, clôture.
- Saisies propres (dépenses, journal, frais) : modifiables par leur auteur uniquement.
- Appliqué en base : RLS (lecture) + trigger `scope_guard` (écriture, y compris via RPC).

## Gestion des accès
RPC `assign_job_profile`, `set_user_active`, `set_user_modules` (motif obligatoire, journal `audit_log.meta` from/to/reason). Interdits : se modifier soi-même, agir sur un niveau ≥ au sien, attribuer un profil de niveau ≥ au sien (hors owner).
`profiles` n'est plus modifiable par les clients hors `full_name` (corrige une élévation de privilèges de 0001). UI : service « Utilisateurs & profils ».
