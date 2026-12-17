// Capture de preuves côté appareil : photo réduite, signature manuscrite, empreinte SHA-256. Navigateur uniquement.
export const MAX_BYTES = 400000;

const b64 = (bytes) => { let s = ''; for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode(...bytes.subarray(i, i + 0x8000)); return btoa(s); };
export async function sha256Hex(bytes) { const d = await crypto.subtle.digest('SHA-256', bytes); return [...new Uint8Array(d)].map((x) => x.toString(16).padStart(2, '0')).join(''); }

async function pack(blob, kind) {
  const bytes = new Uint8Array(await blob.arrayBuffer());
  if (bytes.length > MAX_BYTES) throw new Error('Image trop volumineuse (400 Ko max)');
  return { proof_kind: kind, mime: blob.type, data: b64(bytes), sha256: await sha256Hex(bytes) };
}

// Photo : réduction à 1280 px max, JPEG qualité décroissante jusqu'à tenir sous la limite
export async function photoProof(file) {
  const bmp = await createImageBitmap(file);
  const k = Math.min(1, 1280 / Math.max(bmp.width, bmp.height));
  const c = document.createElement('canvas'); c.width = Math.round(bmp.width * k); c.height = Math.round(bmp.height * k);
  c.getContext('2d').drawImage(bmp, 0, 0, c.width, c.height);
  for (const q of [0.7, 0.55, 0.4, 0.3]) {
    const blob = await new Promise((r) => c.toBlob(r, 'image/jpeg', q));
    if (blob && blob.size <= MAX_BYTES) return pack(blob, 'photo');
  }
  throw new Error('Photo trop volumineuse');
}

// Pavé de signature (souris ou doigt). Retourne { canvas, isEmpty(), clear(), proof() }
export function signaturePad(w = 360, h = 140) {
  const canvas = document.createElement('canvas'); canvas.width = w; canvas.height = h; canvas.className = 'sigpad';
  const g = canvas.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0, 0, w, h); g.lineWidth = 2.2; g.lineCap = 'round'; g.strokeStyle = '#0d3b5e';
  let down = false, dirty = false;
  const pt = (e) => { const r = canvas.getBoundingClientRect(); return [(e.clientX - r.left) * (w / r.width), (e.clientY - r.top) * (h / r.height)]; };
  canvas.addEventListener('pointerdown', (e) => { down = true; canvas.setPointerCapture(e.pointerId); const [x, y] = pt(e); g.beginPath(); g.moveTo(x, y); e.preventDefault(); });
  canvas.addEventListener('pointermove', (e) => { if (!down) return; const [x, y] = pt(e); g.lineTo(x, y); g.stroke(); dirty = true; e.preventDefault(); });
  const up = () => { down = false; };
  canvas.addEventListener('pointerup', up); canvas.addEventListener('pointercancel', up);
  return {
    canvas, isEmpty: () => !dirty,
    clear() { g.fillStyle = '#fff'; g.fillRect(0, 0, w, h); dirty = false; },
    async proof() { const blob = await new Promise((r) => canvas.toBlob(r, 'image/png')); return pack(blob, 'signature'); }
  };
}
