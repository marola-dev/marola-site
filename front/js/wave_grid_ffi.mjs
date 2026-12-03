// Why this file exists: a wave forecast is a grid image, crest ticks and a per-cell popup, which
// MapLibre has no layer for. The canvas source keeps the field visible without a custom WebGL
// program; wave_particles_ffi.mjs animates the travel as a GeoJSON layer under the labels (MIP-0093 §5.3).
import { rampPixels } from "./flow_layer_ffi.mjs";
import { createWaveParticles } from "./wave_particles_ffi.mjs";

const COMPASS = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"];
const TICK_LAYER = "wave-ticks";
const DOT_LAYER = "wave-dots";
const FIELD_LAYER = "wave-field";

const compass = (deg) => COMPASS[Math.round((((deg % 360) + 360) % 360) / 22.5) % 16];
const number = (v, digits, labels) => Number(v).toFixed(digits).replace(".", labels.decimal || ".");
const metres = (cm, labels) => number(cm / 100, 1, labels) + " " + labels.height;
const signed = (cm, digits, labels) => (cm >= 0 ? "+" : "") + number(cm / 100, digits, labels) + " " + labels.height;

function valueAt(field, n) {
  if (field.kind === "wave-diff") {
    const d = field.d_cm[n];
    if (d === null || d === undefined) return null;
    return 0.5 + 0.5 * Math.max(-1, Math.min(1, d / field.max_cm));
  }
  const hs = field.hs_cm[n];
  if (hs === null || hs === undefined) return null;
  return Math.max(0, Math.min(1, hs / 100 / field.max_m));
}

function paintField(field, canvas) {
  const w = field.w, h = field.h;
  canvas.width = w;
  canvas.height = h;
  const ctx = canvas.getContext("2d"), img = ctx.createImageData(w, h), ramp = rampPixels(field.ramp);
  for (let n = 0; n < w * h; n++) {
    const t = valueAt(field, n);
    if (t === null) continue;
    const r = Math.round(t * 255) * 4;
    const alpha = field.kind === "wave-diff" ? Math.min(255, Math.round(Math.abs(t - 0.5) * 2 * 255 * 1.6)) : 255;
    // The artifact is south to north; a canvas is top to bottom.
    const i = n % w, j = Math.floor(n / w), p = ((h - 1 - j) * w + i) * 4;
    img.data[p] = ramp[r];
    img.data[p + 1] = ramp[r + 1];
    img.data[p + 2] = ramp[r + 2];
    img.data[p + 3] = alpha;
  }
  ctx.putImageData(img, 0, 0);
}

// ImageSource coordinates: top-left, top-right, bottom-right, bottom-left, in lon/lat.
function coordinates(field) {
  const g = field.grid;
  if (!g || g.type !== "structured") return null;
  const west = g.lon0 - g.dx / 2, east = g.lon0 + (g.nx - 0.5) * g.dx;
  const south = g.lat0 - g.dy / 2, north = g.lat0 + (g.ny - 0.5) * g.dy;
  return [[west, north], [east, north], [east, south], [west, south]];
}

function beforeLabels(map) {
  const first = map.getStyle().layers.find((l) => l.type === "symbol");
  return first ? first.id : undefined;
}

function drawField(map, field, canvas) {
  const coords = coordinates(field);
  if (!coords) return false;
  paintField(field, canvas);
  if (!map.getSource(FIELD_LAYER)) {
    map.addSource(FIELD_LAYER, { type: "canvas", canvas, coordinates: coords, animate: false });
    map.addLayer({
      id: FIELD_LAYER, type: "raster", source: FIELD_LAYER,
      paint: { "raster-opacity": field.kind === "wave-diff" ? 0.85 : 0.62, "raster-fade-duration": 0, "raster-resampling": "linear" },
    }, beforeLabels(map));
  }
  if (field.kind === "wave-diff") map.setPaintProperty(FIELD_LAYER, "raster-opacity", 0.85);
  else map.setPaintProperty(FIELD_LAYER, "raster-opacity", 0.62);
  map.getSource(FIELD_LAYER).play();
  return true;
}

function addSource(map, id, data, layer) {
  if (!map.getSource(id)) map.addSource(id, { type: "geojson", data });
  if (!map.getLayer(id)) map.addLayer(layer, beforeLabels(map));
  else map.getSource(id).setData(data);
}

function drop(map, id) {
  if (map.getLayer(id)) map.removeLayer(id);
  if (map.getSource(id)) map.removeSource(id);
}

function features(rows, make) {
  return { type: "FeatureCollection", features: rows.filter(Boolean).map(make) };
}

function updateVectors(map, field) {
  drop(map, TICK_LAYER);
  drop(map, DOT_LAYER);
  if (!field) return;
  if (field.ticks && field.ticks.length) {
    const data = features(field.ticks, (t) => ({
      type: "Feature",
      properties: {},
      geometry: { type: "LineString", coordinates: [[t[0], t[1]], [t[2], t[3]]] },
    }));
    addSource(map, TICK_LAYER, data, {
      id: TICK_LAYER, type: "line", source: TICK_LAYER,
      layout: { "line-cap": "round" },
      paint: { "line-color": "#0B0D12", "line-width": 0.8, "line-opacity": 0.1 },
    });
  }
  if (field.dots && field.dots.length) {
    const data = features(field.dots, (d) => ({
      type: "Feature",
      properties: { c: d.c },
      geometry: { type: "Point", coordinates: [d.lon, d.lat] },
    }));
    addSource(map, DOT_LAYER, data, {
      id: DOT_LAYER, type: "circle", source: DOT_LAYER,
      paint: { "circle-color": ["get", "c"], "circle-radius": 3, "circle-opacity": 0.8 },
    });
  }
}

function pick(field, lon, lat) {
  const g = field.grid;
  if (g.type === "structured") {
    const i = Math.round((lon - g.lon0) / g.dx), j = Math.round((lat - g.lat0) / g.dy);
    if (i < 0 || j < 0 || i >= g.nx || j >= g.ny) return null;
    return j * g.nx + i;
  }
  let best = null, distance = Infinity;
  for (let n = 0; n < g.lon.length; n++) {
    const d = (g.lon[n] - lon) ** 2 + (g.lat[n] - lat) ** 2;
    if (d < distance) { distance = d; best = n; }
  }
  return best;
}

function paragraph(text, className) {
  const p = document.createElement("p");
  if (className) p.className = className;
  p.textContent = text;
  return p;
}

function tip(field, n) {
  const labels = field.labels, popup = field.popup;
  const box = document.createElement("div");
  box.className = "wave-tip";
  box.appendChild(paragraph(popup.title, "wave-tip-head"));
  if (field.kind === "wave-diff") {
    const a = field.a_cm[n], b = field.b_cm[n], d = field.d_cm[n];
    if (a === null || b === null) return null;
    box.appendChild(paragraph(metres(a, labels) + " vs " + metres(b, labels) + " → " + signed(d, 2, labels), "wave-tip-read"));
    const da = field.a_dir[n], db = field.b_dir[n];
    if (da !== null && db !== null) {
      const gap = Math.min(Math.abs(da - db), 360 - Math.abs(da - db));
      box.appendChild(paragraph(compass(da) + " vs " + compass(db) + ", " + number(gap, 0, labels) + "°", "wave-tip-read"));
    }
  } else {
    const hs = field.hs_cm[n], tp = field.tp_s[n], dir = field.dir_deg[n];
    if (hs === null) return null;
    const parts = [metres(hs, labels)];
    if (tp !== null) parts.push(number(tp, 0, labels) + " " + labels.period);
    if (dir !== null) parts.push(labels.from + " " + compass(dir));
    box.appendChild(paragraph(parts.join(" · "), "wave-tip-read"));
  }
  box.appendChild(paragraph(popup.note, "wave-tip-note"));
  const source = document.createElement("p");
  source.className = "wave-tip-source";
  source.appendChild(document.createTextNode(popup.source + " "));
  const link = document.createElement("a");
  link.href = popup.source_url;
  link.target = "_blank";
  link.rel = "noopener";
  link.textContent = popup.title;
  source.appendChild(link);
  box.appendChild(source);
  if (popup.disclaimer) box.appendChild(paragraph(popup.disclaimer, "wave-tip-note"));
  return box;
}

let current = null;

export function applyWave(map, lib, json) {
  const field = JSON.parse(json);
  if (!field) {
    if (current) {
      map.off("click", current.onClick);
      current.remove();
      current = null;
    }
    return;
  }
  if (!current) {
    current = createWaveLayer(map, lib);
    map.on("click", current.onClick);
  }
  current.setField(field);
}

export function createWaveLayer(map, lib) {
  let field = null, particles = null, popup = null;
  const canvas = document.createElement("canvas");

  function onClick(e) {
    if (!field || !field.grid) return;
    const n = pick(field, e.lngLat.lng, e.lngLat.lat);
    if (n === null) return;
    const node = tip(field, n);
    if (!node) return;
    if (popup) popup.remove();
    popup = new lib.Popup({ closeButton: true, closeOnClick: true, className: "wave-tip" })
      .setLngLat([e.lngLat.lng, e.lngLat.lat]).setDOMContent(node).addTo(map);
  }

  return {
    onClick,
    remove() {
      if (particles) particles.remove();
      particles = null;
      drop(map, FIELD_LAYER);
      updateVectors(map, null);
      if (popup) popup.remove();
      popup = null;
      field = null;
    },
    setField(next) {
      field = next;
      const drawn = drawField(map, field, canvas);
      if (drawn) {
        if (!particles) particles = createWaveParticles(map, field);
        else particles.setField(field);
      } else if (particles) {
        particles.remove();
        particles = null;
      }
      updateVectors(map, field);
      map.triggerRepaint();
    },
  };
}
