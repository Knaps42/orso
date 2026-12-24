// Validation stricte d'un lot d'irritants anonymes. Tout ce qui n'est pas prévu est refusé.
import liste from '../liste_blanche.json' with { type: 'json' };

export const MAX_OCTETS = 16 * 1024;
export const MAX_EVENEMENTS = 200;

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const VERSION = /^(?:\d{1,4}(?:\.\d{1,4}){0,3}|inconnue)$/;
const CLES_LOT = ['id_anonyme', 'version', 'puce', 'macos', 'evenements'];
const CLES_EVT = new Set(['type', 'n', 'duree_ms', 'cause']);

const causes = {};
for (const [type, l] of Object.entries(liste.types)) {
  causes[type] = new Set(l.flatMap((c) => (c === '@outils' ? liste.outils : [c])));
}
const avecDuree = new Set(liste.avec_duree);

const entier = (x, min, max) => Number.isInteger(x) && x >= min && x <= max;

/** Renvoie { ok: true, lot } (lot reconstruit champ par champ) ou { ok: false, raison }. */
export function valider(lot) {
  if (lot === null || typeof lot !== 'object' || Array.isArray(lot)) return { ok: false, raison: 'lot' };
  const cles = Object.keys(lot);
  if (cles.length !== CLES_LOT.length || !CLES_LOT.every((c) => cles.includes(c))) return { ok: false, raison: 'champs' };
  if (typeof lot.id_anonyme !== 'string' || !UUID.test(lot.id_anonyme)) return { ok: false, raison: 'id_anonyme' };
  if (typeof lot.version !== 'string' || !VERSION.test(lot.version)) return { ok: false, raison: 'version' };
  if (lot.puce !== 'intel' && lot.puce !== 'apple') return { ok: false, raison: 'puce' };
  if (!entier(lot.macos, 10, 99)) return { ok: false, raison: 'macos' };
  const ev = lot.evenements;
  if (!Array.isArray(ev) || ev.length < 1 || ev.length > MAX_EVENEMENTS) return { ok: false, raison: 'evenements' };
  const vus = new Set();
  const propres = [];
  for (const e of ev) {
    if (e === null || typeof e !== 'object' || Array.isArray(e)) return { ok: false, raison: 'evenement' };
    if (!Object.keys(e).every((k) => CLES_EVT.has(k))) return { ok: false, raison: 'champ_evenement' };
    if (typeof e.type !== 'string' || !Object.hasOwn(causes, e.type)) return { ok: false, raison: 'type' };
    if (!entier(e.n, 1, 100000)) return { ok: false, raison: 'n' };
    const p = { type: e.type, n: e.n };
    if (e.duree_ms !== undefined) {
      if (!avecDuree.has(e.type) || !entier(e.duree_ms, 0, 3600000)) return { ok: false, raison: 'duree_ms' };
      p.duree_ms = e.duree_ms;
    }
    if (e.cause !== undefined) {
      if (typeof e.cause !== 'string' || !causes[e.type].has(e.cause)) return { ok: false, raison: 'cause' };
      p.cause = e.cause;
    }
    const cle = p.type + '|' + (p.cause ?? '');
    if (vus.has(cle)) return { ok: false, raison: 'doublon' };
    vus.add(cle);
    propres.push(p);
  }
  return { ok: true, lot: { id_anonyme: lot.id_anonyme, version: lot.version, puce: lot.puce, macos: lot.macos, evenements: propres } };
}

const mediane = (l) => {
  if (!l.length) return null;
  const t = [...l].sort((a, b) => a - b), m = t.length >> 1;
  return t.length % 2 ? t[m] : Math.round((t[m - 1] + t[m]) / 2);
};

/** Agrégat d'une journée de lots (déjà validés à l'écriture). */
export function agreger(jour, lots) {
  const r = { jour, lots: lots.length, installations: new Set(lots.map((l) => l.id_anonyme)).size,
              par_type: {}, par_cause: {}, par_version: {}, par_puce: {}, par_macos: {}, latences_medianes_ms: {} };
  const durees = {};
  const plus = (o, k, n) => { o[k] = (o[k] ?? 0) + n; };
  for (const l of lots) {
    let total = 0;
    for (const e of l.evenements ?? []) {
      total += e.n;
      plus(r.par_type, e.type, e.n);
      if (e.cause) plus(r.par_cause, e.type + ':' + e.cause, e.n);
      if (Number.isInteger(e.duree_ms)) (durees[e.type] ??= []).push(e.duree_ms);
    }
    plus(r.par_version, l.version, total);
    plus(r.par_puce, l.puce, total);
    plus(r.par_macos, String(l.macos), total);
  }
  for (const [t, l] of Object.entries(durees)) r.latences_medianes_ms[t] = mediane(l);
  return r;
}
