# Audit ODEF J1–J26

Méthode : inventaire du dépôt (migrations 0001–0023, vues, services, tests). Statuts : ✅ opérationnel (schéma + UI + test SQL) · 🟡 partiel · ⛔ non développé.
Limite : « opérationnel » = vérifié en local/CI et E2E Neon ponctuel. Aucun de ces points n'est validé sur la production.

## Socle
| Fonction | Statut | Note |
|---|---|---|
| Hub, auth, tenants, modules, rôles, périmètres (RLS) | ✅ | 0001, 0012 ; t15, t17 |
| Journal d'audit, traçabilité, historique | ✅ | 0013, 0014 ; t16 |
| Clients/fournisseurs communs (`parties`) | ✅ | 0003 |
| Approbations (seuils par rang) | ✅ | `gate_approval` |
| Notifications | 🟡 | Table + UI ; pas d'envoi externe (e-mail/SMS/WhatsApp) |
| Pièces jointes / stockage documentaire sécurisé | 🟡 | `documents` ; politiques Storage à recetter |
| Export PDF/Excel | 🟡 | CSV + impression navigateur ; pas de PDF/XLSX serveur |
| Sauvegarde / restauration | ⛔ | Procédure à définir et tester (Neon PITR à documenter) |

## Pôles
| Pôle | Statut | Livré | Reste |
|---|---|---|---|
| BTP | 🟡 | Chantiers, devis, bibliothèque, ingénierie, contrats, avenants/OS/DPGF, devis sur plans DXF/DWG/PDF | Situations de travaux, métrés, sous-traitants, rentabilité, planning/chemin critique, HSE, qualité |
| Immobilier | 🟡 | Schéma d'intégration 0008, doc d'intégration | Raccordement ImmoSuite réel, tests d'échange |
| Transport (TRANSLOG) | 🟡 | Commandes, devis, voyages, flotte, conducteurs, équipages, documents de mission, alertes | GPS/géofencing, carburant, péages, maintenance, entrepôts, dernier km, partenaires, incidents, app conducteur |
| Engins | 🟡 | 4 tables, contrats, heures, entretien, facturation | Planning/disponibilité, maintenance préventive, fiche détaillée |
| Matériaux | 🟡 | 8 tables, stock, ventes | Achats/fournisseurs complets, multi-dépôts, transferts inter-pôles, marges |
| Soudure | 🟡 | 3 tables, vues de base | Études, nomenclatures, matières, ordres de fabrication, suivi production |
| Froid & clim | 🟡 | 4 tables, vues de base | Contrats d'entretien, parc équipements, techniciens, pièces |

## Transversal
| Fonction | Statut | Note |
|---|---|---|
| Comptabilité SYSCOHADA par pôle (caisse, OD, FEC, balance) | ✅ | 0005, 0016–0018 ; t19–t21 |
| Consolidation 7 pôles / états financiers | 🟡 | Cockpit DG ; états complets (bilan, compte de résultat, TAFIRE) à finaliser et valider avec l'expert-comptable |
| Facturation & recouvrement | 🟡 | `facturation.js` ; relances automatiques absentes |
| Trésorerie, prévisions | 🟡 | `tresorerie.js` ; pas de prévision |
| CRM, RH | 🟡 | 0010 ; paie non couverte |
| Commandes/stocks inter-pôles | 🟡 | Charges internes (`ops_internal_charge`) ; pas de commande inter-pôles ni transfert de stock |
| IA / assistant direction | ⛔ | Non commencé |
| PWA hors-ligne | 🟡 | SW réseau-d'abord ; pas de file d'attente hors-ligne |

## Sécurité et production
| Point | Statut |
|---|---|
| RLS + fonctions SECURITY DEFINER durcies, REVOKE anon (t17) | ✅ |
| CSP stricte, pas de secret client | ✅ |
| Neon | ⚠ Une seule branche existait : `production`. 0020–0022 (0022 d'avant audit) y ont été appliquées pendant le développement, avec des données E2E (tenant `autre-test`). 0023 et le correctif d'audit 0022 ne sont **pas** sur `production`. Snapshot `avant-j27-production`. Branche `test-j27` (copie) : delta d'audit + 0023 appliqués, smoke SQL OK. |
| Smoke Neon (`neon-smoke`) | 🟡 smoke SQL manuel sur `test-j27` (habilitation, conflits de date, double véhicule, REVOKE anon) ; concurrence 2 sessions non testée sur Neon ; job CI jamais exécuté |
| Recette par profil métier | ⛔ |
| Licence GPL-3.0 `libredwg-web` | ⚠ décision juridique en attente |

## Constat
Volume de schéma : 95 tables ; tests SQL t14–t26 + 29 tests unitaires. Risque principal : écart entre le dépôt et la base Neon réellement déployée.

## Ordre recommandé
1. Valider J27, resynchroniser la branche Neon de test, exécuter le smoke Neon.
2. Appliquer 0020–0023 en production après accord explicite.
3. Recette par profil.
4. Pôles : Matériaux/Engins/Soudure/Froid (profondeur métier), puis inter-pôles, puis consolidation comptable, puis IA.
