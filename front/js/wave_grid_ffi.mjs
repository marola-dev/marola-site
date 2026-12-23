// Why this file exists: a wave forecast brings crest ticks and a per-cell popup, which MapLibre has no
// layer for. The grid and its travel are one custom layer (wave_particles_ffi.mjs) under the labels;
// the ticks are a GeoJSON line layer; the popup is DOM built from JSON, never an HTML string, so the
// strict CSP holds (MIP-0093 §5.3).
import { createWaveFieldLayer, wrapColumn } from "./wave_particles_ffi.mjs";

const COMPASS = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"];
const TICK_LAYER = "wave-ticks";
const DOT_LAYER = "wave-dots";
const FIELD_LAYER = "wave-field";

const compass = (deg) => COMPASS[Math.round((((deg % 360) + 360) % 360) / 22.5) % 16];
const number = (v, digits, labels) => Number(v).toFixed(digits).replace(".", labels.decimal || ".");
const metres = (cm, labels) => number(cm / 100, 1, labels) + " " + labels.height;
const signed = (cm, digits, labels) => (cm >= 0 ? "+" : "") + number(cm / 100, digits, labels) + " " + labels.height;

function beforeLabels(map) {
  const first = map.getStyle().layers.find((l) => l.type === "symbol");
  return first ? first.id : undefined;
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
      // Grid-sized ticks become long lines at local zooms, where the moving crests carry direction.
      paint: { "line-color": "#0B0D12", "line-width": 0.8,
        "line-opacity": ["interpolate", ["linear"], ["zoom"], 7, 0.12, 9, 0] },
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
    if ((!field.periodic && (i < 0 || i >= g.nx)) || j < 0 || j >= g.ny) return null;
    return j * g.nx + (field.periodic ? wrapColumn(i, g.nx) : i);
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
  if (popup.about) box.appendChild(paragraph(popup.about, "wave-tip-about"));
  box.appendChild(paragraph(popup.note, "wave-tip-note"));
  const source = document.createElement("p");
  source.className = "wave-tip-source";
  source.appendChild(document.createTextNode(popup.source + " "));
  const link = document.createElement("a");
  link.href = popup.source_url;
  link.target = "_blank";
  link.rel = "noopener";
  link.textContent = popup.source_name || popup.title;
  source.appendChild(link);
  box.appendChild(source);
  if (popup.disclaimer) box.appendChild(paragraph(popup.disclaimer, "wave-tip-note"));
  return box;
}

let current = null, showPeriod = false;

// Switch the existing texture without fetching or serializing the global grid again.
export function selectPeriod(period) {
  showPeriod = period;
  current?.setPeriod(period);
}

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
  let field = null, popup = null, layer = null;
  return {
    onClick(e) {
      if (!field || !field.grid) return;
      const n = pick(field, e.lngLat.lng, e.lngLat.lat);
      if (n === null) return;
      const node = tip(field, n);
      if (!node) return;
      if (popup) popup.remove();
      popup = new lib.Popup({ closeButton: true, closeOnClick: true, className: "wave-tip" })
        .setLngLat([e.lngLat.lng, e.lngLat.lat]).setDOMContent(node).addTo(map);
    },
    remove() {
      drop(map, FIELD_LAYER);
      layer = null;
      updateVectors(map, null);
      if (popup) popup.remove();
      popup = null;
      field = null;
    },
    setPeriod(period) {
      layer?.setPeriod(period);
      map.triggerRepaint();
    },
    setField(next) {
      field = next;
      if (field.w) {
        if (!layer) {
          layer = createWaveFieldLayer(map, FIELD_LAYER);
          map.addLayer(layer, beforeLabels(map));
        }
        layer.setPeriod(showPeriod);
        layer.setField(field);
      }
      updateVectors(map, field);
      map.triggerRepaint();
    },
  };
}
