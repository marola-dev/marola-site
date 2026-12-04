// Why this file exists: MapLibre has no particle layer, so the wind animation (ported from
// site/static/flow.js) is a raw WebGL CustomLayerInterface that maplibre_ffi.mjs adds. Elm builds the
// field (FlowData.elm); this layer draws it, and its particles trace tapered streamlines (trails_ffi.mjs).
//
// Matrix: render() uses options.defaultProjectionData.mainMatrix, which the d.ts documents as the
// plain projection matrix for custom layers. Checked in vendored maplibre-gl.mjs: the mercator
// getProjectionDataForCustomLayer takes the tile 0/0/0 position matrix (viewProj * scale(worldSize
// / 8192)) and scales x and y by 8192, so mainMatrix = viewProj * scale(worldSize): mercator 0..1
// world coordinates to clip space, which is what Flow.elm's grid uses. modelViewProjectionMatrix
// is the unscaled viewProj (world pixels), so it is not used. Globe projection is never enabled.
// MapLibre 6 hands over a WebGL2 context, so the shaders are GLSL ES 3.00.

import { createCanvasTexture, createOverlay } from "./overlay_ffi.mjs";
import { createParticles, createTrails, followView, pixelRatio, reducedMotion } from "./trails_ffi.mjs";

const STYLE = {
  px: 2.35, density: 1080, max: 700, trail: 21, life: [85, 150],
  trailStyle: { width: 0.92, alpha: 0.86, color: "#eef6ff", headColor: "#ffffff" },
};
const V = "#version 300 es\n";
const FIELD_VS = V + "in vec2 a_pos; uniform mat4 u_matrix; uniform vec4 u_box; out vec2 v_uv;" +
  "void main() { v_uv = a_pos; gl_Position = u_matrix * vec4(mix(u_box.xy, u_box.zw, a_pos), 0.0, 1.0); }";
// the box's own edge fades too, or a far-off beach leaves a visible rectangle
const FIELD_FS = V + "precision highp float; uniform sampler2D u_field; uniform sampler2D u_ramp;" +
  "uniform float u_opacity; uniform vec4 u_box; uniform vec2 u_latitudes; in vec2 v_uv; out vec4 o;" +
  "void main() { vec2 uv = v_uv;" +
  " if (u_latitudes.y > u_latitudes.x) {" +
  "  float y = mix(u_box.y, u_box.w, v_uv.y);" +
  "  float lat = degrees(2.0 * atan(exp((1.0 - 2.0 * y) * radians(180.0)))) - 90.0;" +
  "  uv.y = (u_latitudes.y - lat) / (u_latitudes.y - u_latitudes.x);" +
  " } vec4 f = texture(u_field, uv); vec3 c = texture(u_ramp, vec2(f.r, 0.5)).rgb;" +
  " vec2 e = smoothstep(0.0, 0.15, v_uv) * smoothstep(0.0, 0.15, 1.0 - v_uv);" +
  " float a = f.a * e.x * e.y * u_opacity; o = vec4(c * a, a); }";

const mercX = (lon) => (lon + 180) / 360;
const mercY = (lat) => {
  const s = Math.sin((lat * Math.PI) / 180);
  return Math.min(1, Math.max(0, 0.5 - Math.log((1 + s) / (1 - s)) / (4 * Math.PI)));
};
const lonOf = (x) => x * 360 - 180;
const latOf = (y) => (360 / Math.PI) * Math.atan(Math.exp((1 - 2 * y) * Math.PI)) - 90;

// Bilinear sample at a mercator point: [u, v, m, a], or null outside the field.
function sample(f, x, y) {
  const gx = ((x - f.x0) / (f.x1 - f.x0)) * f.w - 0.5;
  const row = f.north > f.south ? (f.north - latOf(y)) / (f.north - f.south) : (y - f.y0) / (f.y1 - f.y0);
  const gy = row * f.h - 0.5;
  if (!(gx >= -0.5 && gy >= -0.5 && gx <= f.w - 0.5 && gy <= f.h - 0.5)) return null;
  const i0 = Math.max(0, Math.min(f.w - 1, Math.floor(gx))), j0 = Math.max(0, Math.min(f.h - 1, Math.floor(gy)));
  const i1 = Math.min(f.w - 1, i0 + 1), j1 = Math.min(f.h - 1, j0 + 1);
  const tx = Math.max(0, Math.min(1, gx - i0)), ty = Math.max(0, Math.min(1, gy - j0));
  const at = (arr) => {
    const a = arr[j0 * f.w + i0] * (1 - tx) + arr[j0 * f.w + i1] * tx;
    const b = arr[j1 * f.w + i0] * (1 - tx) + arr[j1 * f.w + i1] * tx;
    return a * (1 - ty) + b * ty;
  };
  return [at(f.u), at(f.v), at(f.m), at(f.a)];
}

function hexRgb(hex) {
  const m = /^#?([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(String(hex).trim());
  return m ? [parseInt(m[1], 16), parseInt(m[2], 16), parseInt(m[3], 16)] : [140, 140, 140];
}

// Evenly spaced stops to 256 RGBA texels; no ramp means flat grey.
export function rampPixels(stops) {
  const rgb = (stops && stops.length ? stops : ["#8c8c8c"]).map(hexRgb);
  if (rgb.length < 2) rgb.push(rgb[0]);
  const out = new Uint8Array(256 * 4);
  for (let i = 0; i < 256; i++) {
    const t = (i / 255) * (rgb.length - 1), k = Math.min(rgb.length - 2, Math.floor(t)), f = t - k;
    for (let c = 0; c < 3; c++) out[i * 4 + c] = Math.round(rgb[k][c] * (1 - f) + rgb[k + 1][c] * f);
    out[i * 4 + 3] = 255;
  }
  return out;
}

function program(gl, vs, fs) {
  const shader = (type, src) => {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error("flow shader: " + gl.getShaderInfoLog(s));
    return s;
  };
  const p = gl.createProgram();
  gl.attachShader(p, shader(gl.VERTEX_SHADER, vs));
  gl.attachShader(p, shader(gl.FRAGMENT_SHADER, fs));
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error("flow program: " + gl.getProgramInfoLog(p));
  return p;
}

export function texture(gl, w, h, pixels) {
  const t = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, t);
  gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
  gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
  gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, w, h, 0, gl.RGBA, gl.UNSIGNED_BYTE, pixels);
  for (const [name, value] of [["MIN_FILTER", gl.LINEAR], ["MAG_FILTER", gl.LINEAR],
    ["WRAP_S", gl.CLAMP_TO_EDGE], ["WRAP_T", gl.CLAMP_TO_EDGE]]) gl.texParameteri(gl.TEXTURE_2D, gl["TEXTURE_" + name], value);
  return t;
}

export function createFlowLayer(id) {
  const still = reducedMotion();
  let map = null, gl = null, field = null, dirty = true, last = 0, fresh = true;
  let fieldProg, quad, fieldTex, rampTex, overlay, trailTex, unfollow;
  let trails = null, particles = null;
  const onVisible = () => { if (!document.hidden && map) map.triggerRepaint(); };
  const loc = (p, name) => gl.getUniformLocation(p, name);

  // The wind at a point: where it blows to, its speed as a share of the top of the ramp, and its confidence weight.
  function at(lon, lat) {
    const s = sample(field, mercX(lon), mercY(lat)), mag = s ? Math.hypot(s[0], s[1]) : 0;
    if (!s || s[3] < 0.08 || mag < 1e-3) return null;
    return { east: s[0] / mag, north: s[1] / mag, speed: s[2], weight: Math.min(1, s[3] * 1.35) };
  }

  function upload() {
    const cells = field.w * field.h, px = new Uint8Array(cells * 4);
    for (let n = 0; n < cells; n++) { px[n * 4] = Math.round(field.m[n] * 255); px[n * 4 + 3] = Math.round(field.a[n] * 255); }
    for (const t of [fieldTex, rampTex]) if (t) gl.deleteTexture(t);
    fieldTex = texture(gl, field.w, field.h, px);
    rampTex = texture(gl, 256, 1, rampPixels(field.ramp));
    dirty = false;
    fresh = true;
  }

  function drawField(m) {
    gl.useProgram(fieldProg);
    gl.bindBuffer(gl.ARRAY_BUFFER, quad);
    const a = gl.getAttribLocation(fieldProg, "a_pos");
    gl.enableVertexAttribArray(a);
    gl.vertexAttribPointer(a, 2, gl.FLOAT, false, 0, 0);
    gl.uniformMatrix4fv(loc(fieldProg, "u_matrix"), false, m);
    gl.uniform4f(loc(fieldProg, "u_box"), field.x0, field.y0, field.x1, field.y1);
    gl.uniform2f(loc(fieldProg, "u_latitudes"), field.south ?? 0, field.north ?? 0);
    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, fieldTex);
    gl.activeTexture(gl.TEXTURE1);
    gl.bindTexture(gl.TEXTURE_2D, rampTex);
    gl.uniform1i(loc(fieldProg, "u_field"), 0);
    gl.uniform1i(loc(fieldProg, "u_ramp"), 1);
    gl.uniform1f(loc(fieldProg, "u_opacity"), 0.65);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
    gl.disableVertexAttribArray(a);
  }

  return {
    id, type: "custom", renderingMode: "2d",
    onAdd(m, g) {
      map = m; gl = g;
      fieldProg = program(gl, FIELD_VS, FIELD_FS);
      overlay = createOverlay(g);
      trails = createTrails(STYLE.trailStyle);
      trailTex = createCanvasTexture(g, trails.canvas);
      quad = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, quad);
      gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]), gl.STATIC_DRAW);
      dirty = true;
      unfollow = followView(map, () => ({ trails, particles, reset: () => { fresh = true; } }));
      document.addEventListener("visibilitychange", onVisible);
    },
    onRemove() {
      document.removeEventListener("visibilitychange", onVisible);
      if (unfollow) unfollow();
      if (!gl) return;
      overlay.dispose();
      trailTex.dispose();
      gl.deleteProgram(fieldProg);
      gl.deleteBuffer(quad);
      for (const t of [fieldTex, rampTex]) if (t) gl.deleteTexture(t);
      fieldTex = rampTex = particles = trails = map = gl = null;
    },
    setField(f) {
      field = f; dirty = true; particles = null;
      if (trails) trails.clear();
      if (map) map.triggerRepaint();
    },
    render(g, options) {
      if (!field || !gl) return;
      if (dirty) upload();
      const m = options.defaultProjectionData.mainMatrix, now = performance.now(), c = map.getCanvas();
      if (trails.size(c.clientWidth, c.clientHeight, pixelRatio(c.clientWidth, c.clientHeight))) fresh = true;
      if (!particles) {
        particles = createParticles(map, trails, {
          px: STYLE.px, density: STYLE.density, max: STYLE.max, trail: STYLE.trail, life: STYLE.life,
          box: () => [lonOf(field.x0), latOf(field.y1), lonOf(field.x1), latOf(field.y0)], sample: at,
        });
      }
      const redraw = fresh;
      if (redraw) { particles.reset(); fresh = false; }
      if (still) {
        if (redraw) particles.step(1, 0.9);
      } else particles.step(Math.min(2.5, (now - last) / (1000 / 60) || 1), 1);
      last = now;
      trailTex.update();
      gl.enable(gl.BLEND); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      drawField(m);
      overlay.draw({ tex: trailTex.tex });
      if (!still && !document.hidden) map.triggerRepaint();
    },
  };
}
