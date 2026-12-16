import { test } from 'node:test';
import assert from 'node:assert/strict';
import { parseDxf, decodeText } from '../../btp/plans/dxf.js';
import { flatten, measure, bbox, polyArea, polyLength, guessFactor } from '../../btp/plans/geo.js';
import { quantity, layerPoste, blockPoste, pdfLayerPoste } from '../../btp/plans/postes.js';
import { vectorParse } from '../../btp/plans/pdf.js';
import { fromDatabase } from '../../btp/plans/dwg.js';

const dxf = (...rows) => rows.flat(Infinity).join('\n') + '\n';
const g = (c, v) => [String(c), String(v)];
const line = (layer, x1, y1, x2, y2) => [g(0, 'LINE'), g(8, layer), g(10, x1), g(20, y1), g(11, x2), g(21, y2)];
const lw = (layer, closed, pts) => [g(0, 'LWPOLYLINE'), g(8, layer), g(90, pts.length), g(70, closed ? 1 : 0), ...pts.flatMap(([x, y]) => [g(10, x), g(20, y)])];
const ins = (layer, name, x, y) => [g(0, 'INSERT'), g(8, layer), g(2, name), g(10, x), g(20, y)];
const FILE = (units, blocks, ents) => dxf(g(0, 'SECTION'), g(2, 'HEADER'), g(9, '$INSUNITS'), g(70, units), g(0, 'ENDSEC'), g(0, 'SECTION'), g(2, 'BLOCKS'), blocks, g(0, 'ENDSEC'), g(0, 'SECTION'), g(2, 'ENTITIES'), ents, g(0, 'ENDSEC'), g(0, 'EOF'));
const BLK = (name, ents) => [g(0, 'BLOCK'), g(8, '0'), g(2, name), g(10, 0), g(20, 0), ents, g(0, 'ENDBLK')];

// Plan 10 m × 8 m dessiné en millimètres : murs (4 lignes), cloison 5 m, pièce 4 m × 3 m, 2 lavabos dont un dans un bloc imbriqué
const plan = FILE(4,
  [BLK('Lavabo', [line('0', 0, 0, 500, 0)]), BLK('Salle', [ins('0', 'Lavabo', 100, 100)])],
  [line('MUR', 0, 0, 10000, 0), line('MUR', 10000, 0, 10000, 8000), line('MUR', 10000, 8000, 0, 8000), line('MUR', 0, 8000, 0, 0),
    line('CLOISON', 2000, 0, 2000, 5000), lw('PIECE', true, [[0, 0], [4000, 0], [4000, 3000], [0, 3000]]),
    ins('SANITAIRE', 'Lavabo', 1000, 1000), ins('SANITAIRE', 'Salle', 3000, 3000)]);

test('DXF : unités, calques, longueurs et surfaces', () => {
  const p = parseDxf(plan); assert.equal(p.insunitsFactor, 0.001);
  const { ents, inserts } = flatten(p); const f = p.insunitsFactor;
  const by = Object.fromEntries(measure(ents, inserts).map((s) => [s.layer, s]));
  assert.equal(Math.round(by.MUR.length * f * 1000) / 1000, 36);
  assert.equal(by.CLOISON.length * f, 5);
  assert.equal(by.PIECE.area * f * f, 12);
  assert.equal(by.PIECE.length * f, 14);
  assert.equal(quantity('mur', by.MUR, f, 2.8), 100.8);          // 36 ml × 2,8 m
  assert.equal(quantity('mur_double', by.MUR, f, 2.8), 50.4);
  assert.equal(quantity('dalle', by.PIECE, f, 2.8), 12);
});

test('DXF : blocs imbriqués comptés (INSERT dans INSERT) et calque 0 hérité', () => {
  const p = parseDxf(plan); const { inserts, ents } = flatten(p);
  assert.equal(inserts.filter((i) => i.name === 'Lavabo').length, 2);   // 1 direct + 1 dans « Salle »
  assert.equal(inserts.find((i) => i.name === 'Salle').layer, 'SANITAIRE');
  assert.ok(ents.some((e) => e.layer === 'SANITAIRE' && e.t === 'line'), 'géométrie du bloc rattachée au calque de l\'INSERT');
  const s = measure(ents, inserts).find((x) => x.layer === 'SANITAIRE');
  assert.equal(s.nInsert, 3);
  assert.equal(quantity('equip_lavabo', s, 0.001, 2.8, 1), 2);       // 3 INSERT − 1 « Salle » déjà classé à part
});

test('DXF : espace papier ignoré, DXF binaire refusé, fichier absurde refusé', () => {
  const paper = dxf(g(0, 'SECTION'), g(2, 'ENTITIES'), [g(0, 'LINE'), g(8, 'A'), g(67, 1), g(10, 0), g(20, 0), g(11, 9), g(21, 9)], line('A', 0, 0, 1, 0), g(0, 'ENDSEC'));
  assert.equal(parseDxf(paper).entities.length, 1);
  assert.throws(() => parseDxf('AutoCAD Binary DXF\r\n\x1a\x00'), /binaire/);
  assert.throws(() => parseDxf('bonjour\nle monde\n'), /illisible/);
});

test('DXF : cercle, arc, polyligne avec bulge, hachure avec trou', () => {
  const t = dxf(g(0, 'SECTION'), g(2, 'ENTITIES'),
    [g(0, 'CIRCLE'), g(8, 'C'), g(10, 0), g(20, 0), g(40, 1)],
    [g(0, 'ARC'), g(8, 'A'), g(10, 0), g(20, 0), g(40, 2), g(50, 0), g(51, 90)],
    [g(0, 'LWPOLYLINE'), g(8, 'B'), g(90, 2), g(70, 1), g(10, 0), g(20, 0), g(42, 1), g(10, 2), g(20, 0)],   // demi-cercle : bulge 1
    [g(0, 'HATCH'), g(8, 'H'), g(91, 2), g(92, 3), g(93, 4), g(10, 0), g(20, 0), g(10, 4), g(20, 0), g(10, 4), g(20, 4), g(10, 0), g(20, 4), g(92, 3), g(93, 4), g(10, 1), g(20, 1), g(10, 2), g(20, 1), g(10, 2), g(20, 2), g(10, 1), g(20, 2)],
    g(0, 'ENDSEC'));
  const { ents, inserts } = flatten(parseDxf(t)); const by = Object.fromEntries(measure(ents, inserts).map((s) => [s.layer, s]));
  assert.ok(Math.abs(by.C.length - 2 * Math.PI) < 1e-9 && Math.abs(by.C.area - Math.PI) < 1e-9);
  assert.ok(Math.abs(by.A.length - Math.PI) < 1e-9);                  // quart de cercle r = 2
  assert.ok(Math.abs(by.B.length - (Math.PI + 2)) < 1e-9, 'demi-cercle (π) + corde de fermeture (2)');
  assert.ok(Math.abs(by.B.area - Math.PI / 2) < 1e-9);
  assert.equal(by.H.area, 15);                                         // 16 − 1
});

test('Géométrie : aire/longueur, emprise, unité devinée', () => {
  assert.equal(polyArea([{ x: 0, y: 0 }, { x: 3, y: 0 }, { x: 3, y: 2 }, { x: 0, y: 2 }]), 6);
  assert.equal(polyLength([{ x: 0, y: 0 }, { x: 3, y: 0 }, { x: 3, y: 4 }], false), 7);
  const bb = bbox(flatten(parseDxf(plan)).ents); assert.deepEqual([bb.x1, bb.y1, bb.x2, bb.y2], [0, 0, 10000, 8000]);
  assert.equal(guessFactor(bb), 0.001); assert.equal(guessFactor({ x1: 0, y1: 0, x2: 30, y2: 20 }), 1); assert.equal(guessFactor({ x1: 0, y1: 0, x2: 3000, y2: 2000 }), 0.001);
});

test('Boucle de blocs circulaires : pas de plantage', () => {
  const p = { entities: [{ t: 'insert', layer: 'X', name: 'A', x: 0, y: 0 }], blocks: { A: [{ t: 'insert', layer: '0', name: 'B', x: 1, y: 0 }], B: [{ t: 'insert', layer: '0', name: 'A', x: 1, y: 0 }, { t: 'line', layer: '0', pts: [{ x: 0, y: 0 }, { x: 1, y: 0 }] }] } };
  const r = flatten(p); assert.ok(r.skipped >= 1); assert.equal(r.ents.length, 1);
});

test('Correspondances calque / bloc / style PDF', () => {
  assert.equal(layerPoste('A-MUR-PORTEUR'), 'mur'); assert.equal(layerPoste('COTATIONS'), 'ignorer'); assert.equal(layerPoste('Cloisons_RDC'), 'cloison'); assert.equal(layerPoste('XYZ'), 'ignorer');
  assert.equal(blockPoste('WC_suspendu'), 'equip_wc'); assert.equal(blockPoste('Lavabo_double'), 'equip_lavabo'); assert.equal(blockPoste('Chaise'), 'ignorer');
  const all = { 'Trait 2pt · 0,0,0': 40, 'Trait 0.5pt · 0,0,0': 60, 'Trait 0.25pt · 0,0,0': 30, 'Trait 1pt · 0,0,0': 500 };
  assert.equal(pdfLayerPoste('Trait 2pt · 0,0,0', all), 'mur_double'); assert.equal(pdfLayerPoste('Trait 0.5pt · 0,0,0', all), 'cloison');
  assert.equal(pdfLayerPoste('Trait 0.25pt · 0,0,0', all), 'ignorer'); assert.equal(pdfLayerPoste('Trait 1pt · 0,0,0', all), 'ignorer', 'hachure : > 100 segments');
});

test('PDF vectoriel : tracés regroupés par épaisseur, matrice appliquée', () => {
  const OPS = { save: 1, restore: 2, transform: 3, setLineWidth: 4, setStrokeRGBColor: 5, setStrokeGray: 6, constructPath: 7, stroke: 8, closeStroke: 9, fillStroke: 10, eoFillStroke: 11, closeFillStroke: 12, closeEOFillStroke: 13, fill: 14, eoFill: 15, endPath: 16, moveTo: 20, lineTo: 21, curveTo: 22, rectangle: 23, closePath: 24 };
  const fnArray = [OPS.save, OPS.transform, OPS.setLineWidth, OPS.constructPath, OPS.stroke, OPS.constructPath, OPS.fill, OPS.restore];
  const argsArray = [[], [2, 0, 0, 2, 10, 10], [1.5], [[OPS.moveTo, OPS.lineTo], [0, 0, 100, 0]], [], [[OPS.rectangle], [0, 0, 5, 5]], [], []];
  const r = vectorParse({ fnArray, argsArray }, OPS);
  assert.equal(r.entities.length, 2); const l = r.entities[0];
  assert.deepEqual(l.pts, [{ x: 10, y: 10 }, { x: 210, y: 10 }]); assert.equal(l.layer, 'Trait 1.5pt · 0,0,0');
  assert.equal(r.entities[1].layer, 'Remplissage 1.5pt · 0,0,0'); assert.equal(Object.keys(r.layers).length, 2);
});

test('DWG : base LibreDWG → entités normalisées + blocs', () => {
  const db = { header: { INSUNITS: 6 }, entities: [
    { type: 'LINE', layer: 'MUR', startPoint: { x: 0, y: 0 }, endPoint: { x: 4, y: 3 } },
    { type: 'LWPOLYLINE', layer: 'PIECE', flag: 1, vertices: [{ x: 0, y: 0 }, { x: 2, y: 0 }, { x: 2, y: 2 }, { x: 0, y: 2 }] },
    { type: 'INSERT', layer: 'SAN', name: 'WC', insertionPoint: { x: 1, y: 1 }, xScale: 1, yScale: 1, rotation: 0 },
    { type: 'SPLINE', layer: 'X' }],
  tables: { BLOCK_RECORD: { entries: [{ name: 'WC', entities: [{ type: 'LINE', layer: '0', startPoint: { x: 0, y: 0 }, endPoint: { x: 1, y: 0 } }] }] } } };
  const p = fromDatabase(db); assert.equal(p.insunitsFactor, 1); assert.equal(p.entities.length, 3);
  const { ents, inserts } = flatten(p); const by = Object.fromEntries(measure(ents, inserts).map((s) => [s.layer, s]));
  assert.equal(by.MUR.length, 5); assert.equal(by.PIECE.area, 4); assert.equal(by.SAN.nInsert, 1); assert.equal(by.SAN.length, 1);
});

test('Encodage : UTF-8 puis repli windows-1252', () => {
  assert.equal(decodeText(new TextEncoder().encode('Fenêtre')), 'Fenêtre');
  assert.equal(decodeText(Uint8Array.from([0x46, 0x65, 0x6e, 0xea, 0x74, 0x72, 0x65])), 'Fenêtre');
});
