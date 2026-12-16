// Lecteur DXF (ASCII) : LINE, LWPOLYLINE, POLYLINE, CIRCLE, ARC, HATCH, INSERT + blocs. Sans dépendance.
import { INSUNITS } from './geo.js';

export function decodeText(buf) {
  const u8 = buf instanceof Uint8Array ? buf : new Uint8Array(buf);
  try { return new TextDecoder('utf-8', { fatal: true }).decode(u8); } catch { return new TextDecoder('windows-1252').decode(u8); }
}

const rad = (d) => (d * Math.PI) / 180;

export function parseDxf(text) {
  if (/^AutoCAD Binary DXF/.test(text)) throw new Error('DXF binaire non pris en charge : réexporter en DXF ASCII (ou fournir le DWG)');
  const lines = text.split(/\r\n|\n|\r/);
  const g = []; // paires [code, valeur]
  for (let i = 0; i + 1 < lines.length; i += 2) g.push([parseInt(lines[i], 10), lines[i + 1].trim()]);
  if (!g.length || g.every((p) => Number.isNaN(p[0]))) throw new Error('Fichier DXF illisible');
  let insunits = null, section = '', curBlock = null;
  const entities = [], blocks = {};
  let i = 0;
  const readEntity = () => {
    const type = g[i][1].toUpperCase(); i++;
    const props = [];
    while (i < g.length && g[i][0] !== 0) props.push(g[i++]);
    return { type, props };
  };
  const first = (props, code, d) => { const p = props.find((x) => x[0] === code); return p ? p[1] : d; };
  const fnum = (props, code, d = 0) => { const p = props.find((x) => x[0] === code); return p ? parseFloat(p[1]) : d; };
  const target = () => (curBlock ? blocks[curBlock] : entities);
  while (i < g.length) {
    const [code, val] = g[i];
    if (code === 0 && val === 'SECTION') { i++; section = g[i]?.[1] || ''; i++; continue; }
    if (code === 0 && val === 'ENDSEC') { section = ''; i++; continue; }
    if (section === 'HEADER') { if (code === 9 && val === '$INSUNITS') { insunits = parseInt(g[i + 1]?.[1], 10); } i++; continue; }
    if (section === 'BLOCKS' && code === 0 && val === 'BLOCK') { i++; const b = readEntity0(); curBlock = b; blocks[b] ||= []; continue; }
    if (section === 'BLOCKS' && code === 0 && val === 'ENDBLK') { curBlock = null; i++; continue; }
    if ((section === 'ENTITIES' || section === 'BLOCKS') && code === 0) {
      const { type, props } = readEntity();
      if (first(props, 67, '0') === '1') continue; // espace papier : ignoré
      const layer = first(props, 8, '0');
      if (type === 'LINE') target().push({ t: 'line', layer, pts: [{ x: fnum(props, 10), y: fnum(props, 20) }, { x: fnum(props, 11), y: fnum(props, 21) }] });
      else if (type === 'LWPOLYLINE') {
        const pts = [], bulges = []; let any = false;
        for (const [c, v] of props) { if (c === 10) { pts.push({ x: parseFloat(v), y: 0 }); bulges.push(0); } else if (c === 20 && pts.length) pts.at(-1).y = parseFloat(v); else if (c === 42 && pts.length) { bulges[pts.length - 1] = parseFloat(v); any = true; } }
        if (pts.length >= 2) target().push({ t: 'poly', layer, pts, bulges: any ? bulges : undefined, closed: (parseInt(first(props, 70, '0'), 10) & 1) === 1 });
      } else if (type === 'POLYLINE') {
        const closed = (parseInt(first(props, 70, '0'), 10) & 1) === 1, pts = [];
        while (i < g.length && !(g[i][0] === 0 && g[i][1] === 'SEQEND')) {
          if (g[i][0] === 0 && g[i][1] === 'VERTEX') { const v = readEntity(); if ((parseInt(first(v.props, 70, '0'), 10) & 16) === 0) pts.push({ x: fnum(v.props, 10), y: fnum(v.props, 20) }); } else i++;
        }
        if (pts.length >= 2) target().push({ t: 'poly', layer, pts, closed });
      } else if (type === 'CIRCLE') target().push({ t: 'circle', layer, c: { x: fnum(props, 10), y: fnum(props, 20) }, r: fnum(props, 40) });
      else if (type === 'ARC') target().push({ t: 'arc', layer, c: { x: fnum(props, 10), y: fnum(props, 20) }, r: fnum(props, 40), a0: rad(fnum(props, 50)), a1: rad(fnum(props, 51)) });
      else if (type === 'INSERT') target().push({ t: 'insert', layer, name: first(props, 2, ''), x: fnum(props, 10), y: fnum(props, 20), sx: fnum(props, 41, 1), sy: fnum(props, 42, 1), rot: rad(fnum(props, 50)) });
      else if (type === 'HATCH') {
        const loops = []; let cur = null, mode = 'none', edges = 0;
        for (const [c, v] of props) {
          if (c === 92) { cur = []; loops.push(cur); mode = (parseInt(v, 10) & 2) ? 'poly' : 'edge'; }
          else if (c === 10 && cur && mode === 'poly') cur.push({ x: parseFloat(v), y: 0 });
          else if (c === 20 && cur && mode === 'poly' && cur.length) cur.at(-1).y = parseFloat(v);
          else if (mode === 'edge' && cur && c === 10) { cur.push({ x: parseFloat(v), y: 0 }); edges++; }
          else if (mode === 'edge' && cur && c === 20 && cur.length) cur.at(-1).y = parseFloat(v);
        }
        const ok = loops.filter((l) => l.length >= 3);
        if (ok.length) target().push({ t: 'hatch', layer, loops: ok });
      }
      continue;
    }
    i++;
  }
  function readEntity0() { // nom du bloc : code 2 dans les propriétés de BLOCK
    let name = ''; while (i < g.length && g[i][0] !== 0) { if (g[i][0] === 2 && !name) name = g[i][1]; i++; } return name;
  }
  return { entities, blocks, insunitsFactor: insunits != null && INSUNITS[insunits] ? INSUNITS[insunits] : null };
}
