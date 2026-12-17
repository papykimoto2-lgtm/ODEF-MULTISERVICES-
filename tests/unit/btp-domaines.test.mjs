import test from 'node:test';
import assert from 'node:assert/strict';

test('la vue Domaines BTP est importable sans erreur de syntaxe', async () => {
  const view = await import('../../btp/views/domaines.js');
  assert.equal(typeof view.render, 'function');
});
