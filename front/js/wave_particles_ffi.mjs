// Why this file exists: the travel of a wave field is an animation MapLibre has no layer for. Particles
// carry short crests across the field's direction of travel (trails_ffi.mjs); one
// custom layer draws the trails and the height grid under the labels (overlay_ffi.mjs), both cut to the
// base map's water so neither crosses an island (MIP-0093 §5.3).
import { createCanvasTexture, createOverlay } from "./overlay_ffi.mjs";
import { createParticles, createSeaMask, createTrails, followView, pixelRatio, reducedMotion } from "./trails_ffi.mjs";
import { rampPixels, texture } from "./flow_layer_ffi.mjs";

function drawCrest(bands, [x, y], [prevX, prevY], gain, speed) {
  const dx = x - prevX, dy = y - prevY, distance = Math.hypot(dx, dy);
  if (distance < 0.001) return;
  const half = 2.8 + 5 * speed;
  const sideX = -dy * half / distance, sideY = dx * half / distance;
  // The middle leads the tips, making the direction legible even in a still frame.
  const backX = dx * half * 0.28 / distance, backY = dy * half * 0.28 / distance;
  bands[Math.min(bands.length - 1, Math.floor(gain * bands.length))].push(
    x - sideX - backX, y - sideY - backY, x + backX, y + backY, x + sideX - backX, y + sideY - backY,
  );
  // A fainter trailing crest makes the travel direction visible between frames.
  const wake = Math.floor(gain * 4);
  if (wake > 0) {
    const u = x - 2.7 * backX, v = y - 2.7 * backY;
    bands[wake].push(u - sideX * 0.7 - backX, v - sideY * 0.7 - backY,
      u + backX, v + backY, u + sideX * 0.7 - backX, v + sideY * 0.7 - backY);
  }
}

const STYLE = { crest: drawCrest, width: 1.05, alpha: 0.96, color: "#f0fbff" };
export const wrapColumn = (i, width) => ((i % width) + width) % width;

// Budget in CSS pixels. A high-DPI phone should never get a desktop particle count.
export function waveBudget(width, coarse, cores, memory) {
  const low = cores <= 4 || memory <= 4;
  if (low || coarse || width < 760) {
    return { density: low ? 2300 : 1650, max: low ? 140 : 240, fps: 24, scale: 1.25 };
  }
  return { density: 840, max: 1500, fps: 45, scale: 2 };
}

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
    return field.hs_cm[n] == null || !Number.isFinite(field.dir_deg[n]) ? null : { hs: field.hs_cm[n], dir: field.dir_deg[n] };
  };
  return (lon, lat) => {
    const fx = (lon - g.lon0) / g.dx, fy = (lat - g.lat0) / g.dy;
    if ((!field.periodic && (fx < -0.5 || fx > w - 0.5)) || fy < -0.5 || fy > g.ny - 0.5) return null;
    const i = Math.floor(fx), j = Math.floor(fy), tx = fx - i, ty = fy - j;
    const corners = [[cell(i, j), (1 - tx) * (1 - ty)], [cell(i + 1, j), tx * (1 - ty)], [cell(i, j + 1), (1 - tx) * ty], [cell(i + 1, j + 1), tx * ty]];
    let weight = 0, hs = 0, east = 0, north = 0;
    for (const [c, k] of corners) {
      if (!c || c.hs < FLOOR) continue;
      const rad = ((c.dir + 180) * Math.PI) / 180; // `dir` is where the waves come from
      weight += k; hs += c.hs * k; east += Math.sin(rad) * k; north += Math.cos(rad) * k;
    }
    if (weight < 0.02) return null;
    const norm = Math.hypot(east, north);
    if (norm < weight * 0.1) return null;
    const speed = Math.max(0, Math.min(1, (hs / weight - FLOOR) / Math.max(1, field.max_m * 100 - FLOOR)));
    return { east: east / norm, north: north / norm, speed, weight: Math.min(1, weight * 1.5) };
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
  let timer = null, budget;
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
      if (mask.refresh(now) && still) fresh = true;
      if (mask.changed) { maskTex.update(); mask.changed = false; }
      if (dirty) {
        if (gridTex) gl.deleteTexture(gridTex);
        gridTex = texture(gl, field.w, field.h, fieldPixels(field));
        if (field.periodic) gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT);
        dirty = false;
        fresh = true;
      }
      // A difference has no travel of its own: only the two forecasts do.
      const travel = field.kind !== "wave-diff";
      if (travel && !particles) {
        particles = createParticles(map, trails, {
          density: budget.density, max: budget.max, trail: 1, px: 1.3, life: [105, 185],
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
        opacity: field.kind === "wave-diff" ? 0.85 : 0.64, periodic: field.periodic, mask: maskTex, masked: true });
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
