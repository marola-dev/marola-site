// Why this file exists: the travel of a wave field is an animation MapLibre has no layer for. Particles
// carry short crests across the field's direction of travel (trails_ffi.mjs); one
// custom layer draws the trails and the height grid under the labels (overlay_ffi.mjs), both cut to the
// base map's water so neither crosses an island (MIP-0093 §5.3).
import { createCanvasTexture, createOverlay } from "./overlay_ffi.mjs";
import { createParticles, createSeaMask, createTrails, followView, pixelRatio, reducedMotion } from "./trails_ffi.mjs";
import { rampPixels, texture } from "./flow_layer_ffi.mjs";

// One seed per jittered screen cell. A land cell stays empty, so partially
// loaded tiles cannot concentrate every crest in the first patch of water.
function screenSeed(map, mask, index, count) {
  const { clientWidth: w, clientHeight: h } = map.getCanvas();
  const cols = Math.max(1, Math.round(Math.sqrt(count * w / Math.max(1, h))));
  const x = (index % cols + Math.random()) * w / cols;
  const y = (Math.floor(index / cols) + Math.random()) * h / Math.ceil(count / cols);
  return mask.water(x, y) ? map.unproject([x, y]) : null;
}

function drawCrest(bands, [x, y], [prevX, prevY], gain, speed, life) {
  const dx = x - prevX, dy = y - prevY, distance = Math.hypot(dx, dy);
  if (distance < 0.001) return;
  const u = dx / distance, v = dy / distance;
  // Stable variation within the packet. Period controls spacing and travel.
  const half = (5 + 10 * speed) * (0.65 + (life % 17) / 23);
  const bend = half * 0.14, gap = 2.5 + 5 * speed;
  const level = Math.min(7, Math.floor(gain * 9));
  if (!level) return;
  const front = (band, cx, cy, length) => bands[band].push(
    cx + v * length - u * bend, cy - u * length - v * bend,
    cx + u * bend, cy + v * bend, cx - v * length - u * bend, cy + u * length - v * bend);
  front(level, x, y, half);
  if (level > 3) front(level - 3, x - u * gap, y - v * gap, half * 0.78);
}

const STYLE = { crest: drawCrest, width: 1.15, alpha: 0.86, color: "#f0fbff" };
export const wrapColumn = (i, width) => ((i % width) + width) % width;

// Budget in CSS pixels. A high-DPI phone should never get a desktop particle count.
export function waveBudget(width, coarse, cores, memory) {
  const low = cores <= 4 || memory <= 4;
  if (low || coarse || width < 760) {
    return { density: low ? 1250 : 800, max: low ? 180 : 340, fps: 24, scale: 1.25 };
  }
  return { density: 390, max: 3200, fps: 45, scale: 2 };
}

const FLOOR = 20; // cm: below it there is no travel to show

function valueAt(field, n, period) {
  if (field.kind === "wave-diff") {
    const d = field.d_cm[n];
    return d === null || d === undefined ? null : 0.5 + 0.5 * Math.max(-1, Math.min(1, d / field.max_cm));
  }
  if (period) {
    const tp = field.tp_s[n];
    return Number.isFinite(tp) && tp > 0 ? Math.min(1, tp / 20) : null;
  }
  const hs = field.hs_cm[n];
  return hs === null || hs === undefined ? null : Math.max(0, Math.min(1, hs / 100 / field.max_m));
}

// The field as a texture: each cell's ramp colour, north row first. A cell without a reading takes its
// neighbours' colour and keeps no alpha, so the filter does not fade the field near a coast.
export function fieldPixels(field, period = false) {
  const w = field.w, h = field.h, cells = w * h, px = new Uint8Array(cells * 4), ramp = rampPixels(field.ramp), has = new Uint8Array(cells);
  const at = (n) => ((h - 1 - Math.floor(n / w)) * w + (n % w)) * 4;
  for (let n = 0; n < cells; n++) {
    const t = valueAt(field, n, period);
    if (t === null) continue;
    const r = Math.round(t * 255) * 4, i = at(n);
    px[i] = ramp[r]; px[i + 1] = ramp[r + 1]; px[i + 2] = ramp[r + 2];
    px[i + 3] = field.kind === "wave-diff" ? Math.min(255, Math.round(Math.abs(t - 0.5) * 2 * 255 * 1.6)) : 255;
    has[n] = 1;
  }
  // Only the immediately adjacent transparent cells contribute to a filtered coast pixel.
  for (let n = 0; n < cells; n++) {
    if (has[n]) continue;
    const x = n % w, row = n - x;
    const left = field.periodic ? row + wrapColumn(x - 1, w) : x ? n - 1 : -1;
    const right = field.periodic ? row + wrapColumn(x + 1, w) : x < w - 1 ? n + 1 : -1;
    const near = [left, right, n - w, n + w].filter((m) => m >= 0 && m < cells && has[m]);
    if (!near.length) continue;
    const i = at(n);
    for (let c = 0; c < 3; c++) px[i + c] = near.reduce((sum, m) => sum + px[at(m) + c], 0) / near.length;
  }
  return px;
}

// Bilinear over the four cells around a point; a cell without a reading drops out of the mean.
function sampler(field) {
  const g = field.grid, w = g.nx;
  const cell = (i, j) => {
    if ((!field.periodic && (i < 0 || i >= w)) || j < 0 || j >= g.ny) return null;
    const n = j * w + (field.periodic ? wrapColumn(i, w) : i);
    return field.hs_cm[n] == null || !Number.isFinite(field.dir_deg[n]) ? null : { hs: field.hs_cm[n], dir: field.dir_deg[n], tp: field.tp_s?.[n] };
  };
  return (lon, lat) => {
    const fx = (lon - g.lon0) / g.dx, fy = (lat - g.lat0) / g.dy;
    if ((!field.periodic && (fx < -0.5 || fx > w - 0.5)) || fy < -0.5 || fy > g.ny - 0.5) return null;
    const i = Math.floor(fx), j = Math.floor(fy), tx = fx - i, ty = fy - j;
    const corners = [[cell(i, j), (1 - tx) * (1 - ty)], [cell(i + 1, j), tx * (1 - ty)], [cell(i, j + 1), (1 - tx) * ty], [cell(i + 1, j + 1), tx * ty]];
    let weight = 0, hs = 0, east = 0, north = 0, period = 0, periodWeight = 0;
    for (const [c, k] of corners) {
      if (!c || c.hs < FLOOR) continue;
      const rad = ((c.dir + 180) * Math.PI) / 180; // `dir` is where the waves come from
      if (c.tp > 0) { period += k * c.tp; periodWeight += k; }
      weight += k; hs += c.hs * k; east += Math.sin(rad) * k; north += Math.cos(rad) * k;
    }
    if (weight < 0.02) return null;
    const norm = Math.hypot(east, north);
    if (norm < weight * 0.1) return null;
    // Visual speed is normalized, not a prediction of arrival time.
    const speed = periodWeight ? Math.max(0, Math.min(1, (period / periodWeight - 3) / 15)) : 0.35;
    const strength = Math.min(1, 0.65 + hs / weight / 500);
    return { east: east / norm, north: north / norm, speed, weight: strength * Math.min(1, weight * 1.5) };
  };
}

function gridBox(field) {
  const g = field.grid;
  return [field.periodic ? -180 : g.lon0 - g.dx / 2, g.lat0 - g.dy / 2,
    field.periodic ? 180 : g.lon0 + (g.nx - 0.5) * g.dx, g.lat0 + (g.ny - 0.5) * g.dy];
}

/** The custom layer of a structured field: the height grid and its travel. */
export function createWaveFieldLayer(map, id) {
  const still = reducedMotion();
  let field = null, gl = null, overlay = null, gridTex = null, trailTex = null, maskTex = null;
  let trails = null, mask = null, particles = null, dirty = true, fresh = true, last = 0, unfollow = null;
  let timer = null, budget, period = false;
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
      clearTimeout(timer);
      if (unfollow) unfollow();
      for (const t of [trailTex, maskTex]) if (t) t.dispose();
      if (gridTex) gl.deleteTexture(gridTex);
      overlay.dispose();
      field = particles = overlay = gl = null;
    },
    setPeriod(next) {
      if (period !== next) { period = next; dirty = true; }
    },
    setField(next) {
      field = next;
      dirty = fresh = true;
      particles = null;
      if (trails) trails.clear();
    },
    render(g, options) {
      if (!field || !field.w || !gl) return;
      const c = map.getCanvas(), w = c.clientWidth, h = c.clientHeight, now = performance.now();
      const next = waveBudget(w, !!window.matchMedia?.("(pointer: coarse)").matches,
        navigator.hardwareConcurrency, navigator.deviceMemory);
      if (next.max !== budget?.max) { particles = null; fresh = true; }
      budget = next;
      const ratio = Math.min(budget.scale, pixelRatio(w, h));
      if (trails.size(w, h, ratio)) fresh = true;
      if (mask.size(w, h, ratio)) fresh = true;
      if (mask.refresh(now) && (still || !last)) fresh = true;
      if (mask.changed) { maskTex.update(); mask.changed = false; }
      if (dirty) {
        if (gridTex) gl.deleteTexture(gridTex);
        gridTex = texture(gl, field.w, field.h, fieldPixels(field, period));
        if (field.periodic) gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
        dirty = false;
      }
      // A difference has no travel of its own: only the two forecasts do.
      const travel = field.kind !== "wave-diff";
      if (travel && !particles) {
        particles = createParticles(map, trails, {
          density: budget.density, max: budget.max, trail: 1, px: 0.88, life: [90, 175],
          seed: (i, count) => screenSeed(map, mask, i, count),
          box: () => gridBox(field), sample: sampler(field), water: mask.water,
        });
      }
      const interval = 1000 / budget.fps;
      if (travel && (fresh || (!still && !document.hidden && now - last >= interval - 1))) {
        const redraw = fresh;
        if (redraw) { particles.reset(); fresh = false; }
        if (still) {
          if (redraw) particles.step(1, 0.9);
        } else particles.step(Math.min(2.5, (now - last) / (1000 / 60) || 1), 1);
        trailTex.update();
        last = now;
      }
      const k = field.grid;
      overlay.draw({ tex: gridTex, matrix: options.defaultProjectionData.mainMatrix, box: [field.x0, field.y0, field.x1, field.y1],
        grid: [k.lon0 - k.dx / 2, k.lat0 + (k.ny - 0.5) * k.dy, k.dx * k.nx, k.dy * k.ny], edge: [1 / field.w, 1 / field.h],
        opacity: field.kind === "wave-diff" ? 0.85 : 0.96, periodic: field.periodic, mask: maskTex, masked: true });
      if (travel) overlay.draw({ tex: trailTex.tex, mask: maskTex, masked: true });
      if (travel && !still && !document.hidden && timer === null) {
        timer = setTimeout(() => {
          timer = null;
          if (gl && !document.hidden) map.triggerRepaint();
        }, Math.max(0, interval - (performance.now() - last) - 5));
      }
    },
  };
}
