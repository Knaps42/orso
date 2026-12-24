// Service de remontée anonyme des irritants d'Orso.
// POST : un lot de comptes anonymes (voir docs/REMONTEE_ANONYME.md), validé strictement, rangé dans le Blob privé
//        sous irritants/AAAA-MM-JJ/<uuid aléatoire>.json. Ni l'adresse IP ni aucun en-tête ne sont lus ni gardés.
// GET  : ?jour=AAAA-MM-JJ avec « Authorization: Bearer <RETOURS_JETON> » → agrégat de la journée.
import { put, list, get } from '@vercel/blob';
import { randomUUID, createHash, timingSafeEqual } from 'node:crypto';
import { valider, agreger, MAX_OCTETS } from '../lib/valider.js';

const json = (status, corps) => new Response(JSON.stringify(corps), {
  status, headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' },
});

async function lireBorne(request) {
  if (!request.body) return '';
  const lecteur = request.body.getReader();
  const morceaux = [];
  let taille = 0;
  for (;;) {
    const { done, value } = await lecteur.read();
    if (done) break;
    taille += value.byteLength;
    if (taille > MAX_OCTETS) { await lecteur.cancel(); return null; }
    morceaux.push(value);
  }
  return new TextDecoder('utf-8', { fatal: true }).decode(Buffer.concat(morceaux));
}

export async function POST(request) {
  // le seul en-tête lu : le type de contenu (rien n'est gardé)
  if (!(request.headers.get('content-type') ?? '').toLowerCase().startsWith('application/json')) return json(415, { erreur: 'type' });
  let texte;
  try { texte = await lireBorne(request); } catch { return json(400, { erreur: 'encodage' }); }
  if (texte === null) return json(413, { erreur: 'trop_gros' });
  let brut;
  try { brut = JSON.parse(texte); } catch { return json(400, { erreur: 'json' }); }
  const v = valider(brut);
  if (!v.ok) return json(400, { erreur: v.raison });
  const jour = new Date().toISOString().slice(0, 10);
  try {
    await put(`irritants/${jour}/${randomUUID()}.json`, JSON.stringify({ jour, ...v.lot }), {
      access: 'private', contentType: 'application/json', addRandomSuffix: false,
    });
  } catch {
    return json(503, { erreur: 'stockage' });
  }
  return json(200, { ok: true });
}

function autorise(request) {
  const attendu = process.env.RETOURS_JETON;
  const h = request.headers.get('authorization') ?? '';
  if (!attendu || !h.startsWith('Bearer ')) return false;
  const a = createHash('sha256').update(h.slice(7)).digest(), b = createHash('sha256').update(attendu).digest();
  return timingSafeEqual(a, b);
}

export async function GET(request) {
  if (!autorise(request)) return json(401, { erreur: 'jeton' });
  const jour = new URL(request.url).searchParams.get('jour') ?? '';
  if (!/^\d{4}-\d{2}-\d{2}$/.test(jour)) return json(400, { erreur: 'jour' });
  const lots = [];
  let cursor;
  do {
    const page = await list({ prefix: `irritants/${jour}/`, cursor, limit: 1000 });
    for (const b of page.blobs) {
      const r = await get(b.pathname, { access: 'private' });
      if (r?.statusCode !== 200) continue;
      try { lots.push(JSON.parse(await new Response(r.stream).text())); } catch { /* lot illisible : ignoré */ }
    }
    cursor = page.hasMore ? page.cursor : undefined;
  } while (cursor);
  return json(200, agreger(jour, lots));
}
