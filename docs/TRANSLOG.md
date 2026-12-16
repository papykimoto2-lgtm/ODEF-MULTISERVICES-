# ODEF TRANSLOG — feuille de route (pôle Transport & Logistique)

| N° | Module du cahier des charges | État |
|---|---|---|
| 01 | Commandes de transport (demande → devis → confirmation) | **fait (J25)** — migration 0021 |
| 02/05 | Planification & dispatching (affectation + contrôles) | **fait en base (J25)** : charge, assurance, visite technique, permis, double affectation ; moteur de proposition à venir |
| 03/04 | Flotte, conducteurs | existant (J19) ; catégories extensibles, statuts détaillés, équipages à venir |
| 07 | Missions : documents horodatés (bons, lettre de voiture) | partiel (bon de livraison) |
| 14/15 | Facturation, rentabilité par voyage | existant (facturation au voyage, marge) |
| 06 | Géolocalisation, géofencing (adaptateurs multi-fournisseurs) | à venir |
| 08/09/10 | Entrepôts, dernier kilomètre, carburant | à venir (entrepôts liés au pôle Matériaux) |
| 11–13 | Maintenance, péages/frais, transporteurs partenaires | à venir |
| 16–18 | Incidents/litiges, documents, IA | à venir |

## Commandes (J25)
- Canaux : commercial, portail, téléphone, WhatsApp, autre pôle, import/API (saisie ; intégrations externes à brancher via adaptateurs).
- Statuts : demande → devis → confirmée → planifiée → exécutée ; refusée / annulée (motif obligatoire).
- Devis : carburant + péages + manutention + autres + retour à vide, marge %, prix arrondi à 500 F supérieurs. Confirmation = rang manager.
- Points multiples de chargement/livraison (figés après confirmation). Numéro `CDT-AA-0001`.
- Planification : un voyage par affectation, prix porté par le premier voyage. Charge supérieure à la capacité : refus, dérogation réservée à l'administration. Contrôle informatique indicatif : la vérification physique et réglementaire reste de la responsabilité du transporteur.
