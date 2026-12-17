# Feuille de route — ODEF ERP HUB
Réf. cahier des charges v1.0 (sections entre parenthèses). Document reçu tronqué à §15.1 : §15.2→fin à fournir.

## Principes d'architecture (décisions)
- **Pôles** = codes `modules` (`btp`,`immo`,`transport`,`engins`,`materiaux`,`soudure`,`froid`) ↔ affichage `ODEF-BTP`… (§2.1).
- **Tiers partagés** : table `parties` (client/fournisseur/prospect/employé) uniques, utilisées par tous les pôles — pas de doublons (§11, §12.5).
- **Analytique obligatoire** : chaque écriture porte `pole`, `project_id?`, `asset_id?` (véhicule/engin), `cost_center` (§12.3).
- **Consolidation sans double compte** : flag `is_internal` + `counterparty_pole` sur factures/écritures ; vue consolidée les exclut (§3.4, §8.7).
- **Comptabilité SYSCOHADA** : plan OHADA, écritures équilibrées par trigger, périodes verrouillables, journal immuable (§12.2).
- **Validations** : table `approval_rules` (seuils paramétrables) + `approvals` (§12.6).
- **RLS partout**, audit sur toute écriture sensible, aucun secret client.

## Jalons
| Jalon | Contenu | Sections | État |
|---|---|---|---|
| J0 | Hub, auth, rôles, modules, audit | 2, 15 | ✅ main |
| J1 | BTP v1 : chantiers, dépenses, devis | 4.2–4.5 | ✅ PR #1 |
| J2 | **Socle transverse** : `parties`, documents (Storage+RLS), notifications, validations | 11, 12.6, 14 | à faire |
| J3 | Matériaux : catalogue, stock, achats, ventes, mouvements | 8 | à faire |
| J4 | Compta & trésorerie SYSCOHADA + analytique + facturation | 12 | à faire |
| J5 | Cockpit DG : KPI consolidés, alertes, comparatifs | 3 | à faire |
| J6 | Transport + Engins (parc, missions, contrats, maintenance, rentabilité) | 6, 7 | à faire |
| J7 | Immobilier : intégration ImmoSuite (phases A→D) | 5 | audit ✅ |
| J8 | Soudure/Métal + Froid | 9, 10 | à faire |
| J9 | CRM/pipeline + RH/paie | 11, 13 | à faire |
| J10 | BTP v2 : situations, sous-traitants, planning, journal, réception, demandes de ressources | 4.4–4.6 | à faire |

## Chaînes inter-pôles à garantir (tests d'intégration)
1. Vente matériaux avec livraison : réservation stock → bon préparation → mission transport → BL → facture → écriture (§8.6).
2. Chantier BTP demande matériaux/camion/engin/fabrication → sortie stock → imputation chantier → transfert analytique interne neutralisé (§4.6, §8.7).
3. Devis accepté → chantier (§4.3).

## Points à trancher (client)
1. Projet Supabase ODEF : unique pour HUB + ImmoSuite ?
2. Facturation électronique : norme/plateforme DGI à cibler (§12.2).
3. Méthode de valorisation du stock : CMUP ou FIFO (§8.4).
4. Seuils de validation initiaux (§12.6).
5. Paie : barèmes CNPS / ITS à valider avec le comptable (§13.3).
