// Why this file exists: the travel of a wave field is an animation MapLibre has no layer for. Particles
// follow the field's direction with a bright leading crest and a tapering wake (trails_ffi.mjs); one
// custom layer draws the trails and the height grid under the labels (overlay_ffi.mjs), both cut to the
// base map's water so neither crosses an island (MIP-0093 §5.3).
import { createCanvasTexture, createOverlay } from "./overlay_ffi.mjs";
import { createParticles, createSeaMask, createTrails, followView, pixelRatio, reducedMotion } from "./trails_ffi.mjs";
import { rampPixels, texture } from "./flow_layer_ffi.mjs";

const STYLE = { width: 1.55, alpha: 0.94, color: "#ebfaff", headColor: "#ffffff" };
const FLOOR = 20; // cm: below it there is no travel to show

function valueAt(field, n) {
  if (field.kind === "wave-diff") {
    const d = field.d_cm[n];
    return d === null || d === undefined ? null : 0.5 + 0.5 * Math.max(-1, Math.min(1, d / field.max_cm));
  }
  const hs = field.hs_cm[n];
  return hs === null || hs === undefined ? null : Math.max(0, Math.min(1, hs / 100 / field.max_m));
}

// The field as a texture: each cell's ramp colour, north row first. A cell without a reading takes its
// neighbours' colour and keeps no alpha, so the filter does not fade the field near a coast.
export function fieldPixels(field) {
  const w = field.w, h = field.h, cells = w * h, px = new Uint8Array(cells * 4), ramp = rampPixels(field.ramp), has = new Uint8Array(cells);
  const at = (n) => ((h - 1 - Math.floor(n / w)) * w + (n % w)) * 4;
  for (let n = 0; n < cells; n++) {
    const t = valueAt(field, n);
    if (t === null) continue;
    const r = Math.round(t * 255) * 4, i = at(n);
    px[i] = ramp[r]; px[i + 1] = ramp[r + 1]; px[i + 2] = ramp[r + 2];
    px[i + 3] = field.kind === "wave-diff" ? Math.min(255, Math.round(Math.abs(t - 0.5) * 2 * 255 * 1.6)) : 255;
    has[n] = 1;
  }
  for (let grew = true; grew;) {
    grew = false;
    for (let n = 0; n < cells; n++) {
      if (has[n]) continue;
      const near = [n % w ? n - 1 : -1, n % w < w - 1 ? n + 1 : -1, n - w, n + w].filter((m) => m >= 0 && m < cells && has[m]);
      if (!near.length) continue;
      const i = at(n);
      for (let c = 0; c < 3; c++) px[i + c] = near.reduce((sum, m) => sum + px[at(m) + c], 0) / near.length;
      has[n] = 1;
      grew = true;
    }
  }
  return px;
}

// Bilinear over the four cells around a point; a cell without a reading drops out of the mean.
function sampler(field) {
  const g = field.grid, w = g.nx, cells = field.hs_cm.length;
  const cell = (i, j) => {
    const n = j * w + i;
    return n < 0 || n >= cells || field.hs_cm[n] == null ? null : { hs: field.hs_cm[n], dir: field.dir_deg[n] };
  };
  return (lon, lat) => {
    const fx = (lon - g.lon0) / g.dx, fy = (lat - g.lat0) / g.dy, i = Math.floor(fx), j = Math.floor(fy), tx = fx - i, ty = fy - j;
    const corners = [[cell(i, j), (1 - tx) * (1 - ty)], [cell(i + 1, j), tx * (1 - ty)], [cell(i, j + 1), (1 - tx) * ty], [cell(i + 1, j + 1), tx * ty]];
    let weight = 0, hs = 0, east = 0, north = 0;
    for (const [c, k] of corners) {
      if (!c || c.hs < FLOOR) continue;
      const rad = ((c.dir + 180) * Math.PI) / 180; // `dir` is where the waves come from
      weight += k; hs += c.hs * k; east += Math.sin(rad) * k; north += Math.cos(rad) * k;
    }
    if (weight < 0.02) return null;
    const speed = Math.max(0, Math.min(1, (hs / weight - FLOOR) / (field.max_m * 100 - FLOOR))), norm = Math.hypot(east, north) || 1;
    return { east: east / norm, north: north / norm, speed, bucket: speed < 0.34 ? 0 : speed < 0.67 ? 1 : 2 };
  };
}

function gridBox(field) {
  const g = field.grid;
  return [g.lon0 - g.dx / 2, g.lat0 - g.dy / 2, g.lon0 + (g.nx - 0.5) * g.dx, g.lat0 + (g.ny - 0.5) * g.dy];
}

/** The custom layer of a structured field: the height grid and its travel. */
export function createWaveFieldLayer(map, id) {
  const still = reducedMotion();
  let field = null, gl = null, overlay = null, gridTex = null, trailTex = null, maskTex = null;
  let trails = null, mask = null, particles = null, dirty = true, fresh = true, last = 0, unfollow = null;
  const parts = () => ({ trails, mask, particles, reset: () => { fresh = true; } });
  return {
    id, type: "custom", renderingMode: "2d",
    onAdd(m, g) {
      gl = g;
      overlay = createOverlay(g);
      trails = createTrails(STYLE);
      mask = createSeaMask(map, "water", "earth");
      trailTex = createCanvasTexture(g, trails.canvas);
      maskTex = createCanvasTexture(g, mask.canvas);
      unfollow = followView(map, parts);
    },
    onRemove() {
      if (unfollow) unfollow();
      for (const t of [trailTex, maskTex]) if (t) t.dispose();
      if (gridTex) gl.deleteTexture(gridTex);
      overlay.dispose();
      field = particles = overlay = gl = null;
    },
    setField(next) {
      field = next;
      dirty = fresh = true;
      particles = null;
      if (trails) trails.clear();
    },
    render(g, options) {
      if (!field || !field.w || !gl) return;
      const c = map.getCanvas(), w = c.clientWidth, h = c.clientHeight, now = Date.now(), ratio = pixelRatio(w, h);
      if (trails.size(w, h, ratio)) fresh = true;
      if (mask.size(w, h, ratio)) fresh = true;
      mask.refresh(now);
      if (mask.changed) { maskTex.update(); mask.changed = false; }
      if (dirty) {
        if (gridTex) gl.deleteTexture(gridTex);
        gridTex = texture(gl, field.w, field.h, fieldPixels(field));
        dirty = false;
        fresh = true;
      }
      // A difference has no travel of its own: only the two forecasts do.
      const travel = field.kind !== "wave-diff";
      if (travel && !particles) {
        particles = createParticles(map, trails, {
          density: 820, max: 720, trail: 24, px: 1.5, life: [65, 130],
          box: () => gridBox(field), sample: sampler(field), water: mask.water,
        });
        particles.reset();
      }
      if (travel) {
        if (still) {
          if (fresh) { particles.step(1, 1, 0.9); fresh = false; }
        } else particles.step(Math.min(2.5, (now - last) / (1000 / 60) || 1), 1, 1);
        trailTex.update();
      }
      last = now;
      const k = field.grid;
      overlay.draw({ tex: gridTex, matrix: options.defaultProjectionData.mainMatrix, box: [field.x0, field.y0, field.x1, field.y1],
        grid: [k.lon0 - k.dx / 2, k.lat0 + (k.ny - 0.5) * k.dy, k.dx * k.nx, k.dy * k.ny], edge: [1 / field.w, 1 / field.h],
        opacity: field.kind === "wave-diff" ? 0.85 : 0.64, mask: maskTex, masked: true });
      if (travel) overlay.draw({ tex: trailTex.tex, mask: maskTex, masked: true });
      if (travel && !still && !document.hidden) map.triggerRepaint();
    },
  };
}
