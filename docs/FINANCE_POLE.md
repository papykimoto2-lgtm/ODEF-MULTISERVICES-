# Finance par pôle (J16)

Chaque application métier embarque **Caisse · Validations · Comptabilité** via un noyau unique `js/finance/pole.js` (`render(ctx, pôle, onglet, base)`), sans dupliquer le moteur du hub (`acct_*`, `approvals`, `gate_approval`).

| Besoin | Mécanisme |
|---|---|
| Caisse / banque / mobile money du pôle | `acct_cash_accounts.pole` ; `pole_cash_create` (admin), `pole_caisses`, `pole_cash_moves` |
| Opération | `pole_cash_operation` : entrée directe ; sortie > seuil → demande de validation, puis re-saisie identique (consommée une fois) |
| Validation hiérarchique | règles `approval_rules` (défaut : 100 k responsable · 1 M admin · 5 M propriétaire) ; seuil propre au pôle : `pole_set_threshold` ; `decide_approval` (pas d'auto-validation) |
| Comptabilité SYSCOHADA | écritures équilibrées par `acct_post` avec `pole` ; lecture responsables : `pole_ledger`, `pole_balance`, `pole_result` |
| Droits | caissier (`user` + module en écriture) : saisit ; responsable : valide et lit la compta ; admin : crée caisses et seuils |

Brancher un nouveau pôle : ajouter l'entrée `#/finance` dans sa navigation et appeler `render(ctx, '<code module>', tab, '#/finance')`.

## OD et export FEC (J21, migration 0018)

- `pole_od_post(pôle, date, libellé, réf, lignes)` : journal OD, rang responsable ou plus, équilibre vérifié, imputation forcée au pôle, comptes 52/53/54/57/58 interdits (mouvements de caisse via `pole_cash_operation`), tiers obligatoire sur 40/41, validation `depense_exceptionnelle` selon le montant (re-saisie identique après approbation). Correction = contre-passation.
- `pole_fec(pôle, du, au)` : 18 colonnes FEC, direction uniquement. Extrait du pôle, pas le FEC légal de la société.
- À-nouveaux et affectation du résultat : non fournis au niveau pôle. Ils relèvent de la clôture de l'exercice de la société (comptabilité générale) et attendent la validation de l'expert-comptable.
