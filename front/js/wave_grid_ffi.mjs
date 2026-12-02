// Why this file exists: a wave forecast is a grid texture, crest ticks and a per-cell popup, which
// MapLibre has no layer for. Elm decodes and normalises the artifact; this custom layer uploads it
// once and draws it every frame. The difference field uses the same path (MIP-0093 §5.3).
import { program, rampPixels, texture } from "./flow_layer_ffi.mjs";

const V = "#version 300 es\n";
const FIELD_VS = V + "in vec2 a_pos; uniform mat4 u_matrix; uniform vec4 u_box; out vec2 v_uv;" +
  "void main() { v_uv = vec2(a_pos.x, 1.0 - a_pos.y); gl_Position = u_matrix * vec4(mix(u_box.xy, u_box.zw, a_pos), 0.0, 1.0); }";
const FIELD_FS = V + "precision mediump float; uniform sampler2D u_field; uniform sampler2D u_ramp;" +
  "uniform float u_opacity; in vec2 v_uv; out vec4 o;" +
  "void main() { vec4 f = texture(u_field, v_uv); vec3 c = texture(u_ramp, vec2(f.r, 0.5)).rgb;" +
  " float a = f.a * u_opacity; o = vec4(c * a, a); }";

const COMPASS = ["N", "NNE", "NE", "ENE", "E", "ESE", "SE", "SSE", "S", "SSW", "SW", "WSW", "W", "WNW", "NW", "NNW"];
const TICK_LAYER = "wave-ticks";
const DOT_LAYER = "wave-dots";

const compass = (deg) => COMPASS[Math.round((((deg % 360) + 360) % 360) / 22.5) % 16];
const number = (v, digits, labels) => Number(v).toFixed(digits).replace(".", labels.decimal || ".");
const metres = (cm, labels) => number(cm / 100, 1, labels) + " " + labels.height;
const signed = (cm, digits, labels) => (cm >= 0 ? "+" : "") + number(cm / 100, digits, labels) + " " + labels.height;

function fieldPixel(field, n) {
  const value = field.kind === "wave-diff" ? field.d_cm[n] : field.hs_cm[n];
  if (value === null || value === undefined) return null;
  return field.kind === "wave-diff"
    ? 0.5 + 0.5 * Math.max(-1, Math.min(1, value / field.max_cm))
    : Math.max(0, Math.min(1, value / 100 / field.max_m));
}

function upload(gl, field, textures) {
  const w = field.w, h = field.h, px = new Uint8Array(w * h * 4);
  for (let n = 0; n < w * h; n++) {
    const t = fieldPixel(field, n);
    if (t === null) continue;
    px[n * 4] = Math.round(t * 255);
    px[n * 4 + 3] = 255;
  }
  for (const t of [textures.field, textures.ramp]) if (t) gl.deleteTexture(t);
  textures.field = texture(gl, w, h, px);
  textures.ramp = texture(gl, 256, 1, rampPixels(field.ramp));
  return textures;
}

function addSource(map, id, data, layer) {
  if (!map.getSource(id)) map.addSource(id, { type: "geojson", data });
  if (!map.getLayer(id)) map.addLayer(layer);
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
      paint: { "line-color": "#0B0D12", "line-width": 1.2, "line-opacity": 0.55 },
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
      current.setField(null);
      if (map.getLayer("wave-field")) map.removeLayer("wave-field");
    }
    current = null;
    return;
  }
  if (!current || !map.getLayer("wave-field")) {
    current = createWaveLayer(map, lib);
    map.addLayer(current, map.getLayer("trails-line") ? "trails-line" : undefined);
    map.on("click", current.onClick);
  }
  current.setField(field);
}

export function createWaveLayer(map, lib) {
  let gl = null, field = null, dirty = false, popup = null;
  let fieldProg = null, quad = null;
  const textures = { field: null, ramp: null };

  function draw(m) {
    gl.useProgram(fieldProg);
    gl.bindBuffer(gl.ARRAY_BUFFER, quad);
    const a = gl.getAttribLocation(fieldProg, "a_pos");
    gl.enableVertexAttribArray(a);
    gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    gl.uniformMatrix4fv(gl.getUniformLocation(fieldProg, "u_matrix"), false, m);
    gl.uniform4f(gl.getUniformLocation(fieldProg, "u_box"), field.x0, field.y0, field.x1, field.y1);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, textures.field);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, textures.ramp);
    gl.uniform1i(gl.getUniformLocation(fieldProg, "u_field"), 0);
    gl.uniform1i(gl.getUniformLocation(fieldProg, "u_ramp"), 1);
    gl.uniform1f(gl.getUniformLocation(fieldProg, "u_opacity"), 0.72);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    gl.disableVertexAttribArray(a);
  }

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
    id: "wave-field", type: "custom", renderingMode: "2d", onClick,
    onAdd(_map, context) {
      gl = context;
      fieldProg = program(gl, FIELD_VS, FIELD_FS);
      quad = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, quad);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);
    },
    onRemove() {
      updateVectors(map, null);
      if (popup) popup.remove();
      popup = null;
      if (!gl) return;
      gl.deleteProgram(fieldProg);
      gl.deleteBuffer(quad);
      for (const t of [textures.field, textures.ramp]) if (t) gl.deleteTexture(t);
      field = gl = null;
    },
    setField(next) {
      field = next;
      dirty = true;
      if (map) {
        updateVectors(map, field);
        map.triggerRepaint();
      }
    },
    render(_gl, options) {
      if (!field || !gl) return;
      if (dirty) { upload(gl, field, textures); dirty = false; }
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      draw(options.defaultProjectionData.mainMatrix);
    },
  };
}
