import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';

test('la vue Domaines BTP passe le parseur JavaScript', () => {
  const file = new URL('../../btp/views/domaines.js', import.meta.url);
  const result = spawnSync(process.execPath, ['--check', file.pathname], { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr || result.stdout);
});
