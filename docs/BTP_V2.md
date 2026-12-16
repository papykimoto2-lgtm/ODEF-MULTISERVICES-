# BTP v2 (J10)

Périmètre : travaux pour clients tiers. Déboursé sec détaillé, métré et bibliothèque d'ouvrages restent dans ImmoSuite.

| Bloc | Règle |
|---|---|
| Devis → chantier | `btp_accept_quote` : devis « envoyé/accepté », budget = débours, marché = prix HT, client lié si la fiche tiers existe (nom exact unique) |
| Marché / phases | `btp_set_contract` (admin), `btp_set_phase_amounts` : somme ≤ marché ; verrouillés dès qu'une situation existe |
| Situation | `btp_create_situation` (cumul % par phase, jamais en recul), 1 brouillon max par chantier |
| Validation | `btp_validate_situation` : rang ≥ 2, validateur ≠ auteur sauf propriétaire ; met à jour l'avancement des phases |
| Facturation | `btp_invoice_situation` : facture brouillon, ligne HT complète au compte **705** ; client obligatoire ; droit comptabilité |
| Retenue de garantie | Taux par défaut du tenant (`tenant_settings.btp_retention_rate`, 5 au démarrage, 0–20, modifiable par admin) + surcharge par chantier (admin). Taux figé dans chaque situation. |
| Sous-traitance | Contrat brouillon → actif (responsable ; plafond = budget chantier) ; paiement ≤ reste du contrat ; chaque paiement crée une dépense `sous_traitance` |
| Journal | 1 entrée par chantier et par jour ; modification par l'auteur ou un responsable |
| Planning | Dates par phase ; phase en retard (fin dépassée, < 100 %) → alerte cockpit |
| Réception | `btp_receive_project` (responsable) : exige 100 % ; réserves via `btp_add_reserve` / `btp_lift_reserve` ; statut pv_signe / reserves / levee ; date de levée de retenue saisie |
| Rentabilité | `btp_finance_view` : marché, facturé HT, retenue tenue, dépensé, marge réelle (facturé − dépensé), marge prévue (marché − max(budget, dépensé)) |

## Traitement comptable de la retenue
La facture porte le HT complet de la situation (produit 705, TVA 4431, client 411). La retenue reste à encaisser : le client règle le net, le solde de la facture correspond à la retenue jusqu'à sa levée. **Pas de reclassement en 4117 (clients — retenues de garantie)** : à valider avec l'expert-comptable avant mise en production.

## Limites
- Pas de photos au journal (Storage non branché), pas d'avenants au marché, pas de révision de prix.
- Paiements sous-traitants : dépense analytique, pas d'écriture comptable fournisseur ni circuit d'approbation.
- Taux 0–20 % : borne de cohérence, pas une règle légale.
