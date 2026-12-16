# ODEF BTP Engineering — couverture du cahier des charges

| Module | État | Où |
|---|---|---|
| 01 Bureau d'études : documents, indices, statuts, historique | **J15** | `btp_documents`, `btp_doc_revisions` (immuables), onglet Documents |
| 01 Métrés : formules, révisions, justification | **J15** | `btp_measures` (n×L×l×h, révision, validation) |
| 01 Bibliothèque d'ouvrages (sans dosage imposé, validation technique) | **J15** (SQL + `btp_work_from_library`) ; écran à venir | `btp_lib_items`, `btp_lib_components` |
| 02 Devis / DQE / BPU, Montant = Qté × PU, décomposition | **J15** | `btp_lots`, `btp_works`, `btp_dqe_summary` |
| 02 Avenants, ordres de service, DPGF | fait (J24) | migration 0020 |
| 03 Planification : phases, Gantt | J14 ; dépendances/chemin critique à venir | `btp_phases` |
| 03 Imprévus (cause, responsable, coût, délai, mesure, validation direction) | **J15** | `btp_incidents`, `btp_incident_decide` |
| 04 Chantiers, journal, réception | J10/J14 | — |
| 05 Quantités réalisées + preuve + avancement physique | **J15** | `btp_work_progress` |
| 06–08 Achats, stocks, main-d'œuvre | modules Matériaux/RH existants ; liaison chantier à venir | — |
| 09 Engins, 10 Sous-traitance | J6 / J10 | — |
| 11 Caisse + validation + comptabilité du pôle | **J16** | onglet Finance (`js/finance/pole.js`, `pole_*`) |
| 12 Contrôle de gestion (coût à terminaison) | à venir | — |
| 13 Qualité, 14 HSE | à venir | — |
| 15 Situations / facturation | J10 | — |
| 16 IA | à venir (assistive, jamais décisionnelle) | — |

Règles appliquées : aucune révision écrasée ni supprimée ; métré validé figé (nouvelle révision) ; quantité réalisée sans justification refusée ; décisions (validation, approbation, imprévu) par procédure serveur avec niveau requis ; audit sur toutes les tables ; RLS par chantier.

## Bibliothèque d'ouvrages (J22, migration 0019)

- Écran `#/bibliotheque` : ouvrages types, composants (matériaux, main-d'œuvre, matériel, sous-traitance), déboursé sec unitaire calculé.
- Validation technique (responsable+) : l'élément est ensuite figé côté serveur (trigger `btp_lib_lock`). Évolution = `btp_lib_duplicate` (copie non validée, code unique).
- DQE : « Depuis la bibliothèque » appelle `btp_work_from_library` (déboursés recalculés par le serveur ; seuls les éléments validés sont acceptés).

## 02 — Avenants, OS, DPGF (J24)
- Avenant : brouillon → soumis (rang 2) → approuvé/refusé (rang 3). Approuvé = marché et date de fin révisés par procédure. Plus-value : validation selon seuil (`depense_exceptionnelle`). Refus : motif obligatoire.
- OS numérotés, non modifiables ni supprimables ; accusé de réception unique. Démarrage/arrêt/reprise pilotent le statut du chantier ; modification exige un avenant approuvé.
- DPGF : vue `btp_dpgf` par lot, export CSV/PDF, écart avec marché révisé.
