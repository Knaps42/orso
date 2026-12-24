import { test } from 'node:test';
import assert from 'node:assert/strict';
import { valider, agreger } from '../lib/valider.js';

const bon = () => ({ id_anonyme: '3f2b8c1e-9a4d-4c2b-8e1f-0a1b2c3d4e5f', version: '0.91', puce: 'apple', macos: 15,
  evenements: [{ type: 'latence', n: 3, duree_ms: 2400, cause: 'action' }, { type: 'outil_echec', n: 1, cause: 'terminal' }, { type: 'echo', n: 2 }] });

test('lot valide', () => { assert.equal(valider(bon()).ok, true); });
test('texte libre refusé partout', () => {
  for (const f of [(l) => { l.evenements[0].cause = 'mon mot de passe'; }, (l) => { l.evenements[0].detail = 'x'; },
    (l) => { l.note = 'x'; }, (l) => { l.version = 'Jean Dupont'; }, (l) => { l.evenements[2].type = 'bonjour'; },
    (l) => { l.evenements[1].cause = 'action'; }, (l) => { l.evenements[2].duree_ms = 5; }, (l) => { l.macos = '15.2'; },
    (l) => { l.puce = 'm3'; }, (l) => { l.id_anonyme = 'abc'; }, (l) => { l.evenements = []; },
    (l) => { l.evenements.push({ type: 'echo', n: 1 }); }, (l) => { l.evenements[0].n = 0; }]) {
    const l = bon(); f(l); assert.equal(valider(l).ok, false, JSON.stringify(l));
  }
});
test('agrégat', () => {
  const a = agreger('2026-12-24', [{ ...bon(), jour: '2026-12-24' }, { ...bon(), jour: '2026-12-24', puce: 'intel' }]);
  assert.equal(a.par_type.latence, 6); assert.equal(a.installations, 1); assert.equal(a.latences_medianes_ms.latence, 2400);
  assert.equal(a.par_puce.intel, 6);
});
