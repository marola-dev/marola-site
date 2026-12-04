// Why this file exists: the trails, the sea mask and the wave grid are textures the map has to draw
// inside its own layer stack, under the labels and with MapLibre's projection of a tilted or turned
// map. One small WebGL program does that for all three; WebGL has no Elm binding (ADR 0007).

const QUAD = new Float32Array([0, 0, 1, 0, 0, 1, 1, 1]);
// (0,0) of a canvas is its top-left corner, which in clip space is (-1, 1).
const SCREEN = new Float32Array([2, 0, 0, 0, 0, -2, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1]);
const VS = "#version 300 es\nin vec2 a_uv; uniform mat4 u_matrix; uniform vec4 u_box; out vec2 v_screen; out vec2 v_merc;" +
  "void main() { vec2 p = mix(u_box.xy, u_box.zw, a_uv); gl_Position = u_matrix * vec4(p, 0.0, 1.0);" +
  " v_screen = gl_Position.xy / gl_Position.w * 0.5 + 0.5; v_merc = p; }";
// A grid is even in latitude and the map is Mercator, so the row of a fragment is solved per pixel.
// highp: mediump cannot hold a longitude on a phone's GPU.
const FS = "#version 300 es\nprecision highp float; uniform sampler2D u_tex; uniform sampler2D u_mask;" +
  "uniform vec4 u_grid; uniform vec2 u_edge; uniform float u_field; uniform float u_periodic; uniform float u_masked; uniform float u_opacity;" +
  "in vec2 v_screen; in vec2 v_merc; out vec4 o;" +
  "void main() { vec2 s = vec2(v_screen.x, 1.0 - v_screen.y);" +
  " float lon = 360.0 * v_merc.x - 180.0; float lat = degrees(atan(sinh(3.14159265 * (1.0 - 2.0 * v_merc.y))));" +
  " vec2 g = vec2((lon - u_grid.x) / u_grid.z, (u_grid.y - lat) / u_grid.w);" +
  " vec4 c = texture(u_tex, mix(s, g, u_field));" +
  " vec2 soft = smoothstep(vec2(0.0), u_edge, g) * smoothstep(vec2(0.0), u_edge, 1.0 - g);" +
  " float a = c.a * mix(1.0, mix(soft.x, 1.0, u_periodic) * soft.y, u_field) * u_opacity * (u_masked > 0.5 ? texture(u_mask, s).a : 1.0); o = vec4(c.rgb * a, a); }";

function program(gl) {
  const shader = (type, src) => {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error("overlay shader: " + gl.getShaderInfoLog(s));
    return s;
  };
  const p = gl.createProgram();
  gl.attachShader(p, shader(gl.VERTEX_SHADER, VS));
  gl.attachShader(p, shader(gl.FRAGMENT_SHADER, FS));
  gl.linkProgram(p);
  if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error("overlay program: " + gl.getProgramInfoLog(p));
  return p;
}

/** A canvas as a texture: allocated once, uploaded when its pixels changed. */
export function createCanvasTexture(gl, canvas) {
  const tex = gl.createTexture();
  const bind = () => {
    gl.bindTexture(gl.TEXTURE_2D, tex);
    for (const k of ["TEXTURE_MIN_FILTER", "TEXTURE_MAG_FILTER"]) gl.texParameteri(gl.TEXTURE_2D, gl[k], gl.LINEAR);
    for (const k of ["TEXTURE_WRAP_S", "TEXTURE_WRAP_T"]) gl.texParameteri(gl.TEXTURE_2D, gl[k], gl.CLAMP_TO_EDGE);
  };
  bind();
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, canvas.width, canvas.height, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
  let w = canvas.width, h = canvas.height;
  return {
    tex,
    update() {
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
      bind();
      if (canvas.width !== w || canvas.height !== h) {
        w = canvas.width; h = canvas.height;
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
      } else gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, 0, gl.RGBA, gl.UNSIGNED_BYTE, canvas);
    },
    dispose() { gl.deleteTexture(tex); },
  };
}

/** One program for every quad this page draws over the map: a texture in screen pixels, or a grid
 * texture in mercator space (`matrix`, `box`, `grid`, `edge`), cut to `mask` when there is one. */
export function createOverlay(gl) {
  const prog = program(gl), buffer = gl.createBuffer(), uniforms = {};
  const at = (name) => (name in uniforms ? uniforms[name] : (uniforms[name] = gl.getUniformLocation(prog, name)));
  const uv = gl.getAttribLocation(prog, "a_uv");
  gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
  gl.bufferData(gl.ARRAY_BUFFER, QUAD, gl.STATIC_DRAW);
  return {
    dispose() { gl.deleteProgram(prog); gl.deleteBuffer(buffer); },
    draw(o) {
      gl.useProgram(prog);
      gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
      gl.enableVertexAttribArray(uv);
      gl.vertexAttribPointer(uv, 2, gl.FLOAT, false, 0, 0);
      gl.uniformMatrix4fv(at("u_matrix"), false, o.matrix || SCREEN);
      gl.uniform4fv(at("u_box"), o.box || [0, 0, 1, 1]);
      gl.uniform4fv(at("u_grid"), o.grid || [0, 0, 1, 1]);
      gl.uniform2fv(at("u_edge"), o.edge || [0, 0]);
      gl.uniform1f(at("u_field"), o.grid ? 1 : 0);
      gl.uniform1f(at("u_periodic"), o.periodic ? 1 : 0);
      gl.uniform1f(at("u_masked"), o.masked ? 1 : 0);
      gl.uniform1f(at("u_opacity"), o.opacity === undefined ? 1 : o.opacity);
      gl.activeTexture(gl.TEXTURE0);
      gl.bindTexture(gl.TEXTURE_2D, o.tex);
      gl.activeTexture(gl.TEXTURE1);
      gl.bindTexture(gl.TEXTURE_2D, o.mask ? o.mask.tex : null);
      gl.uniform1i(at("u_tex"), 0);
      gl.uniform1i(at("u_mask"), 1);
      gl.enable(gl.BLEND);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      const depth = gl.getParameter(gl.DEPTH_TEST);
      gl.disable(gl.DEPTH_TEST);
      gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
      if (depth) gl.enable(gl.DEPTH_TEST);
      gl.disableVertexAttribArray(uv);
    },
  };
}
