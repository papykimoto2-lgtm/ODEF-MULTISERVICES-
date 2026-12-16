# Traçabilité (J12)

- `audit_log` : `old_values` / `new_values` (champs réellement modifiés, textes tronqués à 300), `reason`. Modification interdite (trigger). Mises à jour sans changement ignorées.
- Motif : `set_config('app.reason', …, true)` dans les RPC ; lu par `audit_row`.
- **Passerelle de validation** `gate_approval` : l'action sensible n'a lieu qu'avec une demande approuvée, non consommée, du même demandeur (< 7 jours). Sinon la RPC renvoie `null` et crée la demande ; après approbation, refaire la même action. Sous le seuil : automatique.
  - `acct_credit_note(facture, motif)` → `annulation_facture` (motif ≥ 5 car., un seul avoir par facture)
  - `acct_cash_operation` décaissement → `depense_exceptionnelle`
  - `acct_cash_transfer` → `transfert_financier` (motif obligatoire)
- `acct_reverse` : motif ≥ 5 caractères, journalisé (`REVERSE_ENTRY`).
- `audit_search` (rang ≥ 3) + service « Historique » : filtres, avant/après, export CSV.
