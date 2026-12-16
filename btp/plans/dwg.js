// DWG : lecture par LibreDWG (WebAssembly, chargé à la demande depuis vendor/). Le DWG est converti en entités normalisées, comme le DXF.
// Limite connue : HATCH non converti ; blocs : champ des entités testé sous plusieurs noms (comme l'import ImmoSuite).

export async function parseDwg(buf) {
  const mod = await import(new URL('../../vendor/libredwg-web.js', import.meta.url).href);
  const lib = await mod.LibreDwg.create();
  const dwg = lib.dwg_read_data(new Uint8Array(buf), mod.Dwg_File_Type.DWG);
  if (!dwg) throw new Error('DWG illisible (version non prise en charge ?)');
  let db; try { db = lib.convert(dwg); } finally { try { lib.dwg_free(dwg); } catch { /* ignore */ } }
  if (!db?.entities) throw new Error('DWG vide ou illisible');
  return fromDatabase(db);
}

export function fromDatabase(db) {
  const norm = (e) => {
    const layer = e.layer || '0', P = (p) => ({ x: p?.x || 0, y: p?.y || 0 });
    switch (e.type) {
      case 'LINE': return { t: 'line', layer, pts: [P(e.startPoint), P(e.endPoint)] };
      case 'LWPOLYLINE': case 'POLYLINE': { const v = e.vertices || []; if (v.length < 2) return null; const b = v.map((x) => x.bulge || 0); return { t: 'poly', layer, pts: v.map(P), bulges: b.some(Boolean) ? b : undefined, closed: !!((e.flag || 0) & 1) }; }
      case 'CIRCLE': return { t: 'circle', layer, c: P(e.center), r: e.radius };
      case 'ARC': return { t: 'arc', layer, c: P(e.center), r: e.radius, a0: e.startAngle, a1: e.endAngle }; // radians (convention LibreDWG)
      case 'INSERT': return { t: 'insert', layer, name: e.name || '', x: e.insertionPoint?.x || 0, y: e.insertionPoint?.y || 0, sx: e.xScale ?? 1, sy: e.yScale ?? 1, rot: e.rotation || 0 };
      default: return null;
    }
  };
  const blocks = {};
  for (const br of db.tables?.BLOCK_RECORD?.entries || []) {
    const list = br.entities || br.entries || br.block || br.geometries;
    if (Array.isArray(list) && list.length) blocks[br.name] = list.map(norm).filter(Boolean);
  }
  const entities = db.entities.map(norm).filter(Boolean);
  const u = db.header?.INSUNITS ?? db.header?.$INSUNITS;
  return { entities, blocks, insunitsFactor: u != null ? (({ 1: 0.0254, 2: 0.3048, 4: 0.001, 5: 0.01, 6: 1, 7: 1000, 10: 0.9144, 14: 0.1, 15: 10, 16: 100 })[u] ?? null) : null };
}
