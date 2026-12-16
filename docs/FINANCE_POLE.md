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
