#!/usr/bin/env node
/** front_check: smoke test of the BUILT Elm page in dist (run `scripts/site_build.sh --fixtures` first).
 * No browser, no network, no dependencies: a DOM that has only the members Elm's virtual-dom, ports.js and the two FFI
 * files touch, a MapLibre stub that records every call, and an XMLHttpRequest (elm/http's) that serves dist. Each scenario runs in a child
 * node process because the bundle keeps state.
 *
 * Not checked here:
 *  - the board JSON-Schema validator and the frozen schema-1 board (the Elm decoder tests and board-schema.sh own that)
 *  - the wind/wave flow layer (flow.js) and its particles: the compiled client ships them disabled, WebGL has no stub here
 *  - Spotify's player inside its iframe (the playlist scenario covers the iframe's url, the toggle and the CSP's frame-src)
 *  - the aspect-by-aspect tooltip numbers (MIP-0009 section 3), note codes, sea lore and score-note folds, SOS numbers
 *  - data-i18n attributes, the pseudo-locale gate, the lowercase house style
 *  - Mapbox token handling and the composite coastline layer (the client draws the site's own tiles, no token)
 *  - the static pages: section nav, donations, members, contact, favicon, page heads/JSON-LD
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const { pathToFileURL } = require('url');

const ROOT = path.resolve(__dirname, '..');
// FRONT_CHECK_DIST points the test at another build, e.g. a patched copy.
const DIST = process.env.FRONT_CHECK_DIST || path.join(ROOT, 'dist');
const distJson = (rel) => JSON.parse(fs.readFileSync(path.join(DIST, rel), 'utf8'));
const read = (p) => fs.readFileSync(path.join(ROOT, p), 'utf8');
const NOT_CHECKED = ['board schema validation', 'flow layer (wind/waves/particles)', 'Spotify player', 'tooltip aspect numbers, note codes, folds, SOS',
  'data-i18n attributes and the pseudo-locale', 'Mapbox token and composite coastline', 'static pages (nav, donate, members, contact, heads)'];

let fails = 0, total = 0;
function ok(cond, label, detail) {
  total++;
  if (cond) console.log('  ok   ' + label);
  else { console.log('  FAIL ' + label + (detail ? ' (' + detail + ')' : '')); fails++; }
}

// ---- static checks: index.html, csp.txt, FFI sources, compiled output --------------------------------------
function walk(dir, skip, out = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (skip(p) || e.isSymbolicLink()) continue;
    if (e.isDirectory()) walk(p, skip, out); else out.push(p);
  }
  return out;
}
const bundle = () => fs.readdirSync(path.join(DIST, 'assets')).filter((f) => /^index-[\w-]+\.js$/.test(f)).map((f) => path.join(DIST, 'assets', f));
function staticChecks() {
  const html = fs.readFileSync(path.join(DIST, 'index.html'), 'utf8');
  const scripts = [...html.matchAll(/<script\b([^>]*)>/g)].map((m) => m[1]);
  ok(scripts.length === 2, 'index.html has the ld+json block and the boot script', scripts.length);
  ok(scripts.every((a) => /\bsrc=/.test(a) || /type="application\/ld\+json"/.test(a)), 'every <script> is src= or ld+json (no inline code)');
  ok(/<script type="module" crossorigin src="\.\/assets\/index-[\w-]+\.js"><\/script>/.test(html) && bundle().length === 1, 'the page boots through one <script type=module src=./assets/index-*.js>');
  ok(!/\sstyle\s*=/i.test(html) && !/<style\b/i.test(html), 'index.html has no style= attribute and no <style>');
  ok(!/\son[a-z]+\s*=\s*["']/i.test(html), 'index.html has no inline event handler');
  const meta = /http-equiv="Content-Security-Policy" content="([^"]*)"/.exec(html);
  const csp = meta ? meta[1] : '';
  ok(/(^|; )script-src 'self'(;|$)/.test(csp) && /(^|; )default-src 'self'(;|$)/.test(csp), "the CSP meta has default-src and script-src 'self'", csp);
  // csp.txt is the server's header (marola-server csp); a <meta> cannot carry frame-ancestors.
  const header = fs.readFileSync(path.join(DIST, 'csp.txt'), 'utf8').trim();
  ok(csp === header.replace("; frame-ancestors 'none'", ''), 'the CSP meta equals csp.txt minus frame-ancestors', header);
  ok(!/unsafe-inline|unsafe-eval/.test(csp), "the CSP has no 'unsafe-inline' or 'unsafe-eval'");
  const tokens = csp.split(/[\s;]+/);
  ok(!tokens.includes('https:') && !tokens.includes('*'), 'the CSP has no bare https: or *');
  const directive = (name) => (csp.split('; ').find((d) => d.startsWith(name + ' ')) || '').slice(name.length + 1);
  ok(directive('connect-src') === "'self' https://gibs.earthdata.nasa.gov", 'connect-src is the origin and NASA GIBS, no map host', directive('connect-src'));
  ok(directive('img-src') === "'self' data: blob: https://gibs.earthdata.nasa.gov", 'img-src is the origin, data:, blob: and NASA GIBS', directive('img-src'));
  const origins = [...new Set(csp.match(/https:\/\/[^\s;]+/g) || [])].sort();
  ok(origins.join() === 'https://gibs.earthdata.nasa.gov,https://open.spotify.com', 'the CSP names two origins: NASA GIBS and the Spotify player', origins.join());

  // The base map is the site's own: one style, its glyphs and one PMTiles file, all under the origin.
  const styleText = fs.readFileSync(path.join(DIST, 'map/style.json'), 'utf8');
  const style = JSON.parse(styleText);
  ok(!/https?:/.test(styleText), 'the map style names no host');
  ok(Object.keys(style.sources).length === 1 && style.sources.basemap.url === 'pmtiles:///tiles/marola.pmtiles', 'its one source is the PMTiles file under /tiles/', JSON.stringify(style.sources));
  ok(style.glyphs === '/map/fonts/{fontstack}/{range}.pbf' && !('sprite' in style) && !styleText.includes('icon-image'), 'its glyphs are local and it needs no sprite');
  const stacks = new Set();
  JSON.stringify(style.layers, (k, v) => { if (typeof v === 'string' && /^noto-/.test(v)) stacks.add(v); return v; });
  ok(stacks.size >= 2 && [...stacks].every((f) => ['0-255', '256-511'].every((r) => fs.existsSync(path.join(DIST, 'map/fonts', f, r + '.pbf')))), 'every font stack the style names has its Latin glyphs in dist', [...stacks].join());
  ok(style.layers.every((l) => l.type === 'background' || l.source === 'basemap'), 'every layer reads that source');
  ok(style.layers.some((l) => l.type === 'symbol') && style.layers.findIndex((l) => l.type === 'symbol') > style.layers.findIndex((l) => l.id === 'water'), 'the labels come after the fills, where the satellite layer is inserted');
  ok(style.layers.some((l) => l.id === 'landuse_beach') && style.layers.some((l) => l.id === 'pois_beach'), 'the style draws the sand and names the beaches');
  ok(fs.existsSync(path.join(DIST, 'vendor/pmtiles/pmtiles.mjs')) && fs.existsSync(path.join(DIST, 'vendor/pmtiles/LICENSE.pmtiles')), 'the PMTiles library is vendored with its licence');

  const words = [['innerHTML', /innerHTML/], ['outerHTML', /outerHTML/], ['setHTML', /setHTML/], ['insertAdjacentHTML', /insertAdjacentHTML/],
    ['document.write', /document\.write/], ['eval(', /\beval\(/], ['new Function', /new Function/]];
  for (const f of ['maplibre_ffi.mjs', 'flow_layer_ffi.mjs', 'overlay_ffi.mjs', 'trails_ffi.mjs', 'waterways_layer_ffi.mjs', 'wave_grid_ffi.mjs', 'wave_particles_ffi.mjs']) {
    const src = read('front/js/' + f);
    ok(src.split('\n').length - 1 < 250, f + ' is under 250 lines', src.split('\n').length - 1);
    for (const [w, re] of words) ok(!re.test(src), f + ' never uses ' + w);
  }
  const tree = walk(path.join(ROOT, 'front/src'), () => false).concat(walk(path.join(ROOT, 'front/js'), () => false), path.join(ROOT, 'front/ports.js'));
  const text = tree.map((p) => fs.readFileSync(p, 'utf8')).join('\n');
  ok(tree.length > 40, 'the source scan saw the Elm sources', tree.length);
  for (const [w, re] of words) ok(!re.test(text), 'front/ never uses ' + w);
  // Elm's runtime names innerHTML only to refuse it (virtual-dom turns an innerHTML property into a no-op).
  const compiled = bundle().map((p) => fs.readFileSync(p, 'utf8')).join('\n');
  for (const [w, re] of words.filter(([w]) => w !== 'innerHTML' && w !== 'outerHTML')) ok(!re.test(compiled), 'the bundle never uses ' + w);
  const all = compiled + html;
  ok(!/pk\.eyJ[\w-]+/.test(all), 'no Mapbox public token in the built output');
  ok(!/api\.mapbox\.com|access_token/i.test(all), 'no Mapbox API host or access_token in the built output');
}

// ---- the DOM stub: only what Elm's virtual-dom, ports.js and the FFI touch ----------------------------------------------
class Node_ {
  constructor(nodeType) { this.nodeType = nodeType; this.parentNode = null; this.childNodes = []; this.listeners = {}; }
  get firstChild() { return this.childNodes[0] || null; }
  get nextSibling() { const p = this.parentNode; return p ? p.childNodes[p.childNodes.indexOf(this) + 1] || null : null; }
  get textContent() { return this.nodeType === 1 || this.nodeType === 11 ? this.childNodes.map((c) => c.textContent).join('') : this.data; }
  // A browser replaces a node's children when textContent is assigned (the wave popup builds text this way).
  set textContent(value) { this.childNodes = []; if (value !== '') this.appendChild(new Text_(String(value))); }
  // Strict like a browser: a reference that is not a child throws, so a reconciler bug cannot pass quietly.
  insertBefore(n, ref) {
    if (n.nodeType === 11) { for (const c of [...n.childNodes]) this.insertBefore(c, ref); return n; }
    if (n.parentNode) n.parentNode.removeChild(n);
    const i = ref ? this.childNodes.indexOf(ref) : this.childNodes.length;
    if (i < 0) throw new Error('insertBefore: reference is not a child');
    this.childNodes.splice(i, 0, n); n.parentNode = this; return n;
  }
  appendChild(n) { return this.insertBefore(n, null); }
  removeChild(n) {
    const i = this.childNodes.indexOf(n);
    if (i < 0) throw new Error('removeChild: not a child');
    this.childNodes.splice(i, 1); n.parentNode = null; return n;
  }
  remove() { if (this.parentNode) this.parentNode.removeChild(this); }
  replaceChild(n, old) { this.insertBefore(n, old); this.removeChild(old); return old; }
  addEventListener(t, f) { (this.listeners[t] ||= []).push(f); }
  removeEventListener(t, f) { this.listeners[t] = (this.listeners[t] || []).filter((x) => x !== f); }
  dispatchEvent(ev) {
    Object.defineProperty(ev, 'target', { value: this, configurable: true });
    for (let n = this; n; n = n.parentNode) {
      Object.defineProperty(ev, 'currentTarget', { value: n, configurable: true });
      for (const f of [...(n.listeners[ev.type] || [])]) f.call(n, ev);
      if (!ev.bubbles || ev.cancelBubble) break;
    }
    return !ev.defaultPrevented;
  }
}
class Text_ extends Node_ {
  constructor(data, type = 3) { super(type); this.data = data; }
  get length() { return this.data.length; }
  replaceData(offset, count, text) { this.data = this.data.slice(0, offset) + text + this.data.slice(offset + count); }
}
class Fragment_ extends Node_ { constructor() { super(11); } }
class HTMLElement_ extends Node_ {
  constructor(ns, tag) { super(1); this.namespaceURI = ns; this.localName = tag; this.attrs = new Map(); this.style = {}; }
  get tagName() { return this.localName.toUpperCase(); }
  // Elm reads the start node's attributes once, to diff its first view against them.
  get attributes() { return [...this.attrs].map(([name, value]) => ({ name, value })); }
  getAttribute(n) { return this.attrs.has(n) ? this.attrs.get(n) : null; }
  setAttribute(n, v) { this.attrs.set(n, String(v)); }
  removeAttribute(n) { this.attrs.delete(n); }
  hasAttribute(n) { return this.attrs.has(n); }
  // `disabled` is a reflected property in a browser: Elm sets the property, the page reads the attribute.
  get disabled() { return this.attrs.has('disabled'); }
  set disabled(on) { if (on) this.attrs.set('disabled', ''); else this.attrs.delete('disabled'); }
  focus() { document.activeElement = this; }
  // The trail, mask and wave canvases ask for a 2D context in onAdd, which the stub never calls.
  getContext() {
    return {
      setTransform() {}, clearRect() {}, beginPath() {}, closePath() {}, moveTo() {}, lineTo() {}, stroke() {},
      arc() {}, fill() {}, putImageData() {}, drawImage() {},
      createImageData: (w, h) => ({ data: new Uint8ClampedArray(w * h * 4), width: w, height: h }),
    };
  }
  toDataURL() { return 'data:image/png;base64,'; }
}
const HTML_NS = 'http://www.w3.org/1999/xhtml';
const body = new HTMLElement_(HTML_NS, 'body');
const app = new HTMLElement_(HTML_NS, 'div');
app.setAttribute('id', 'app');
body.appendChild(app);

// A selector subset: tag, #id, .class, [attr], [attr=value], descendant spaces. Enough for the view's markup.
function matches(el, compound) {
  const m = /^([\w-]*)((?:[#.][\w-]+|\[[^\]]+\])*)$/.exec(compound);
  if (!m) throw new Error('selector not supported: ' + compound);
  if (m[1] && el.localName !== m[1]) return false;
  for (const part of m[2].match(/[#.][\w-]+|\[[^\]]+\]/g) || []) {
    if (part[0] === '#') { if (el.getAttribute('id') !== part.slice(1)) return false; }
    else if (part[0] === '.') { if (!cls(el).includes(part.slice(1))) return false; }
    else {
      const eq = part.indexOf('='), k = part.slice(1, eq < 0 ? -1 : eq), a = el.getAttribute(k);
      if (a === null || (eq >= 0 && a !== part.slice(eq + 1, -1))) return false;
    }
  }
  return true;
}
function query(root, sel) {
  const chain = sel.trim().split(/\s+(?![^[]*\])/), out = [];
  const hit = (el) => {
    if (!matches(el, chain[chain.length - 1])) return false;
    let i = chain.length - 2;
    for (let a = el.parentNode; a && i >= 0; a = a.parentNode) if (a.nodeType === 1 && matches(a, chain[i])) i--;
    return i < 0;
  };
  (function visit(n) { for (const c of n.childNodes) if (c.nodeType === 1) { if (hit(c)) out.push(c); visit(c); } })(root);
  return out;
}
const cls = (el) => (el.getAttribute('class') || '').split(/\s+/);
const $ = (sel, root = app) => query(root, sel)[0] || null;
const $$ = (sel, root = app) => query(root, sel);
const shown = (el) => !!el && !el.hasAttribute('hidden');

const documentListeners = {};
const document = {
  body, documentElement: { lang: 'pt-BR' }, title: '', activeElement: null,
  createElement: (t) => new HTMLElement_(HTML_NS, t), createElementNS: (ns, t) => new HTMLElement_(ns, t),
  createTextNode: (d) => new Text_(d), createComment: (d) => new Text_(d, 8), createDocumentFragment: () => new Fragment_(),
  querySelector: (s) => query(body, s)[0] || null, getElementById: (id) => query(body, '#' + id)[0] || null,
  // Browser.Events (the Escape key of the scorecard) subscribes on document.
  addEventListener: (t, f) => { (documentListeners[t] ||= []).push(f); },
  removeEventListener: (t, f) => { documentListeners[t] = (documentListeners[t] || []).filter((x) => x !== f); },
  dispatchEvent: (ev) => { for (const f of [...(documentListeners[ev.type] || [])]) f(ev); return true; },
};
// Real Event objects, so Elm's decoders see what a browser sends; fire() routes them through the stub's bubbling.
function fire(el, type, props = {}) {
  const ev = Object.assign(new Event(type, { bubbles: type !== 'pointerenter' && type !== 'pointerleave', cancelable: true }), props);
  el.dispatchEvent(ev);
  return ev;
}
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(pred, label) {
  for (let i = 0; i < 600; i++) { if (pred()) return; await sleep(5); }
  throw new Error('timed out waiting for ' + label);
}
const click = async (el) => { fire(el, 'click'); await sleep(40); };

// ---- the MapLibre stub: every call recorded; the data: module below re-exports it ------------------------------
const ml = { maps: [], markers: [], popups: [], controls: [], workerUrl: null, mode: 'load', protocols: {}, protocolOpts: null };
class Emitter {
  constructor() { this.handlers = []; }
  on(ev, a, b) { this.handlers.push({ ev, layer: b ? a : null, fn: b || a }); return this; }
  once(ev, fn) { return this.on(ev, fn); }
  off(ev, fn) { this.handlers = this.handlers.filter((h) => h.fn !== fn); return this; }
  emit(ev, payload) { for (const h of [...this.handlers]) if (h.ev === ev) h.fn(payload); }
}
class MapStub extends Emitter {
  constructor(opts) {
    super();
    // The style's symbol layer lets the wave checks assert that the overlays sit below labels.
    Object.assign(this, { opts, calls: [], sources: {}, layers: [{ id: 'labels', type: 'symbol' }], images: [], loaded: false, hits: [], container: new HTMLElement_(HTML_NS, 'div'), waterPointCount: 0 });
    ml.maps.push(this);
    // The FFI wires its handlers right after the constructor, so events go out on the next tick, as MapLibre's do.
    // A tile the sparse file does not hold is an error MapLibre reports and the page must ignore, before load too.
    // 'error' is the tiles file missing: MapLibre reports the source and then fires load all the same.
    setTimeout(() => {
      this.emit('error', { error: new Error('Tile not found.'), tile: {}, sourceId: 'basemap' });
      if (ml.mode === 'error') this.emit('error', { error: new Error('Bad response code: 404'), sourceId: 'basemap' });
      this.loaded = true; this.emit('load');
    }, 0);
  }
  rec(name, ...args) { this.calls.push({ name, args }); }
  addControl(c) { this.rec('addControl', c); }
  addSource(id, spec) { this.rec('addSource', id, spec); this.sources[id] = { spec, data: spec.data, setData: (d) => { this.rec('setData', id, d); this.sources[id].data = d; }, updateImage: (d) => { this.rec('updateImage', id, d); this.sources[id].spec = { ...this.sources[id].spec, ...d }; }, play: () => {}, pause: () => {} }; }
  addLayer(l, before) { this.rec('addLayer', l, before); const i = before ? this.layers.findIndex((x) => x.id === before) : -1; if (i < 0) this.layers.push(l); else this.layers.splice(i, 0, l); }
  getSource(id) { return this.sources[id]; }
  getLayer(id) { return this.layers.find((l) => l.id === id); }
  removeLayer(id) { this.rec('removeLayer', id); this.layers = this.layers.filter((l) => l.id !== id); }
  removeSource(id) { this.rec('removeSource', id); delete this.sources[id]; }
  getStyle() { return { layers: this.layers }; }
  getCanvas() { return { style: {}, clientWidth: 1280, clientHeight: 800 }; }
  hasImage(id) { return this.images.includes(id); }
  addImage(id, image) { this.rec('addImage', id, image); this.images.push(id); }
  getContainer() { return this.container; }
  getZoom() { return 10; }
  getBounds() { return { getWest: () => -50, getEast: () => -40, getSouth: () => -31, getNorth: () => -20 }; }
  project(ll) { return { x: 640 + (ll[0] + 48.5) * 100, y: 400 - (ll[1] + 27.6) * 100 }; }
  queryRenderedFeatures(point, opts) { this.rec('queryRenderedFeatures', point, opts); return this.hits; }
  setLayoutProperty(...a) { this.rec('setLayoutProperty', ...a); }
  setPaintProperty(...a) { this.rec('setPaintProperty', ...a); }
  setFilter(...a) { this.rec('setFilter', ...a); }
  jumpTo(...a) { this.rec('jumpTo', ...a); }
  panTo(...a) { this.rec('panTo', ...a); }
  fitBounds(...a) { this.rec('fitBounds', ...a); }
  setMinZoom(...a) { this.rec('setMinZoom', ...a); }
  triggerRepaint() { this.rec('triggerRepaint'); }
  remove() { this.rec('remove'); }
}
class MarkerStub {
  constructor(opts) { this.opts = opts; this.el = opts.element; this.removed = false; ml.markers.push(this); }
  setLngLat(ll) { this.lngLat = ll; return this; }
  addTo(map) { this.map = map; return this; }
  remove() { this.removed = true; return this; }
}
class PopupStub {
  constructor(opts) { this.opts = opts; this.open = false; ml.popups.push(this); }
  setLngLat(ll) { this.lngLat = ll; return this; }
  setDOMContent(node) { this.content = node; return this; }
  addTo() { this.open = true; return this; }
  remove() { this.open = false; return this; }
}
globalThis.__ml = { Map: MapStub, Marker: MarkerStub, Popup: PopupStub,
  AttributionControl: class { constructor(o) { this.kind = 'attribution'; this.opts = o; ml.controls.push(this); } },
  NavigationControl: class { constructor(o) { this.kind = 'navigation'; this.opts = o; ml.controls.push(this); } },
  setWorkerUrl: (u) => { ml.workerUrl = u; }, addProtocol: (name, fn) => { ml.protocols[name] = fn; },
  Protocol: class { constructor(o) { ml.protocolOpts = o; this.tile = () => {}; } } };
// The loader hook runs on its own thread, so the module it serves only re-exports what this thread built.
const STUB_MODULE = 'const m = globalThis.__ml; export const { Map, Marker, Popup, AttributionControl, NavigationControl, setWorkerUrl, addProtocol } = m;';
const PMTILES_MODULE = 'export const Protocol = globalThis.__ml.Protocol;';
const stubUrl = (code) => JSON.stringify('data:text/javascript,' + encodeURIComponent(code));
const HOOK = `export async function resolve(s, c, next) { if (s === '/vendor/maplibre/maplibre-gl.mjs') return { url: ${stubUrl(STUB_MODULE)}, shortCircuit: true }; if (s === '/vendor/pmtiles/pmtiles.mjs') return { url: ${stubUrl(PMTILES_MODULE)}, shortCircuit: true }; return next(s, c); }`;

// ---- browser globals per scenario ----------------------------------------------------------------------------
const BASE = 'http://127.0.0.1:8000/';
const fetched = [], raw = [], urls = [], store = new Map();
function installGlobals(search, overrides) {
  const def = (k, value) => Object.defineProperty(globalThis, k, { value, configurable: true, writable: true });
  def('document', document); def('HTMLElement', HTMLElement_);
  def('window', { requestAnimationFrame: (f) => setTimeout(f, 0), innerWidth: 1280, innerHeight: 800, alert: (t) => { ml.alerts = (ml.alerts || []).concat(t); },
    addEventListener: () => {}, removeEventListener: () => {} });
  def('requestAnimationFrame', (f) => setTimeout(f, 0));
  def('cancelAnimationFrame', (id) => clearTimeout(id));
  def('navigator', { languages: ['pt-BR'] });
  def('location', { href: BASE + search, pathname: '/', search });
  def('history', { replaceState: (_s, _t, url) => urls.push(url) });
  def('localStorage', { getItem: (k) => (store.has(k) ? store.get(k) : null), setItem: (k, v) => store.set(k, String(v)) });
  def('matchMedia', () => ({ matches: true }));
  // elm/http's transport: open, send, then one "load" with the status, the headers and the text.
  const serve = (target) => {
    raw.push(target);
    const url = new URL(target, BASE);
    fetched.push(url);
    const rel = decodeURIComponent(url.pathname.slice(1));
    const hit = overrides[rel];
    const frontFile = path.join(__dirname, '..', 'front', 'public', rel);
    const file = path.join(DIST, rel);
    if (hit === undefined && rel.startsWith('data/water/') && fs.existsSync(frontFile)) {
      return { url, status: 200, body: fs.readFileSync(frontFile, 'utf8') };
    }
    if (hit === 404 || (hit === undefined && !(file.startsWith(DIST) && fs.existsSync(file) && fs.statSync(file).isFile()))) return { url, status: 404, body: '' };
    return { url, status: 200, body: hit === undefined ? fs.readFileSync(file, 'utf8') : JSON.stringify(hit) };
  };
  def('XMLHttpRequest', class {
    constructor() { this.on = {}; this.status = 0; this.statusText = ''; this.response = null; this.head = ''; }
    addEventListener(kind, fn) { this.on[kind] = fn; }
    open(_method, url) { this.target = url; }
    setRequestHeader() {}
    getAllResponseHeaders() { return this.head; }
    send() {
      setTimeout(() => {
        const r = serve(this.target);
        Object.assign(this, { status: r.status, response: r.body, responseText: r.body, responseURL: String(r.url) });
        this.head = r.status === 200 ? 'content-type: application/json\r\n' : '';
        if (this.on.load) this.on.load();
      }, 0);
    }
  });
}
const lastUrl = () => new URL(urls[urls.length - 1], BASE);
const live = () => ml.markers.filter((m) => !m.removed);
const waterMarkers = () => ml.markers.filter((m) => [m.el, m.el.firstChild].some((n) => n && cls(n).includes('wpoint')));
const beachMarkers = () => live().filter((m) => cls(m.el).includes('wave'));
const markerOf = (name) => live().find((m) => m.el.getAttribute('aria-label') === name);
const rows = () => $$('li[data-name]').map((li) => li.getAttribute('data-name'));
const latestFilter = (map, id) => map.calls.filter((c) => c.name === 'setFilter' && c.args[0] === id).pop();
const trailFile = (area) => distJson(`data/trails/${area}.json`);
const routesOf = (t) => t.bairros.flatMap((b) => b.trails);
const trailCollection = (map) => map.sources.trails && map.sources.trails.data;
const dayFile = (area) => 'data/' + area + '/' + distJson(`data/${area}/latest.json`).days[0].file;
const bandOf = (b) => (b.water.unfit || b.best.score <= 0 ? 'c0' : b.best.score >= 70 ? 'c70' : b.best.score >= 40 ? 'c40' : 'c1');

async function openTrailPanel() { await click($('button[data-panel=trails]')); }

// ---- scenarios ---------------------------------------------------------------------------------------------------
async function floripa() {
  const board = distJson(dayFile('floripa')), map = ml.maps[0];
  const byScore = [...board.beaches].sort((a, b) => b.best.score - a.best.score);
  ok(ml.maps.length === 1 && map.opts.style === '/map/style.json', "the map starts on the site's own style", map.opts.style);
  ok(typeof ml.protocols.pmtiles === 'function' && ml.protocolOpts && ml.protocolOpts.errorOnMissingTile === true, 'pmtiles:// is registered, and a missing tile is an error (so its ancestor is drawn)');
  const attribution = ml.controls.find((c) => c.kind === 'attribution');
  const credits = attribution ? attribution.opts.customAttribution : [];
  ok(credits.some((a) => a.includes('© OpenStreetMap') && a.includes('https://www.openstreetmap.org/copyright')), 'the attribution credits OpenStreetMap with its copyright link');
  ok(credits.some((a) => a.includes('Protomaps') && a.includes('https://protomaps.com')), 'and Protomaps', credits.join());
  ok(credits.some((a) => a.includes('MapLibre') && a.includes('https://maplibre.org')) && credits.length === 3, 'and MapLibre, and nobody else', credits.join());
  ok(ml.controls.some((c) => c.kind === 'navigation') && map.opts.attributionControl === false, 'navigation control added, default attribution off');
  // Closing the emergency panel gives focus back to its button (Browser.Dom.focus, after the next frame).
  await click($('#sos'));
  await click($('#sos-close'));
  await sleep(40);
  ok(document.activeElement && document.activeElement.getAttribute('id') === 'sos', 'closing the emergency panel focuses its button again', document.activeElement && document.activeElement.getAttribute('id'));
  ok(ml.workerUrl === '/vendor/maplibre/maplibre-gl-worker.mjs', 'the worker is the vendored one', ml.workerUrl);
  ok(map.calls.some((c) => c.name === 'fitBounds'), 'the first board fits the map to the beaches');
  ok(document.documentElement.lang === 'pt-BR' && $('a[href=news.html]').textContent === 'notícias', 'default language is pt-BR');
  ok($('#watermark .lnt') && $('#watermark .lnt').getAttribute('role') === 'img' && $('#watermark .lnt').getAttribute('aria-label') === 'Leave No Trace, Proud Partner (marola é parceira oficial)' && $('#watermark svg').getAttribute('aria-hidden') === 'true', 'the map carries the watermark: the Leave No Trace logo with its name, the eye hidden from screen readers');
  ok(beachMarkers().length === 2 && live().length === 3, 'two beach markers and the place pin are shown before selecting water', live().length);
  ok(fetched.some((u) => u.pathname === '/data/water/floripa.json'), 'the page fetched Florianópolis water data');
  ok(beachMarkers().every((m) => cls(m.el).includes('wave')), 'beach marker nodes carry class wave');
  const pins = () => live().filter((m) => cls(m.el).includes('pin') || cls(m.el).includes('dive') || cls(m.el).includes('women'));
  const pinLabels = () => pins().map((m) => $('.pin-label', m.el).textContent).sort().join('|');
  ok(pins().length === 1 && pinLabels() === 'Ilha do Campeche', 'the place pin is on the plain map; the dive sites wait for the scuba layer', pinLabels());
  const scuba = () => $('button[data-toggle=scuba]');
  await click(scuba());
  ok(scuba().getAttribute('aria-pressed') === 'true' && live().length === 4 && pins().length === 2 && live().filter((m) => cls(m.el).includes('dive')).length === 2, 'the scuba layer shows only the two dive sites', live().length);
  ok($('#flowkeys').textContent.includes('pontos de mergulho'), 'the scuba key names the dive sites', $('#flowkeys').textContent);
  await click($('button[lang=en]'));
  ok(pinLabels() === ['Arvoredo Island', 'Xavier Island'].sort().join('|'), 'the dive labels follow the page language', pinLabels());
  await click($('button[lang=pt-BR]'));
  await click(scuba());
  ok(scuba().getAttribute('aria-pressed') === 'false' && live().length === 3, 'pressing scuba again is the plain map', live().length);
  const best = markerOf(byScore[0].name);
  ok(best && $('circle.dot', best.el).getAttribute('class') === 'dot f-' + bandOf(byScore[0]), 'the best beach dot has its band class', byScore[0].best.score);
  ok(markerOf(byScore[1].name) && $('circle.dot', markerOf(byScore[1].name).el).getAttribute('class') === 'dot f-' + bandOf(byScore[1]), 'the unfit beach dot is f-c0');
  fire(best.el, 'pointerenter');
  const tip = ml.popups[ml.popups.length - 1];
  ok(tip && tip.open && tip.opts.className === 'aspects', 'hovering a marker opens a popup with the aspects class');
  ok($('.head', tip.content) && $('.head', tip.content).textContent.startsWith(byScore[0].name), 'the tooltip .head starts with the beach name');
  ok($('.grid', tip.content), 'the tooltip has a .grid of readings');
  fire(best.el, 'pointerleave');
  ok(!tip.open, 'leaving the marker closes the popup');

  ok(!shown($('aside#list')) && $('#toggle-list').getAttribute('aria-expanded') === 'false', 'the list starts hidden');
  await click($('#toggle-list'));
  ok(shown($('aside#list')) && $('#toggle-list').getAttribute('aria-expanded') === 'true', 'the list button shows aside#list');
  ok(JSON.stringify(rows()) === JSON.stringify(byScore.map((b) => b.name)), 'list rows are in score order, best first', rows().join('|'));
  ok(!shown($('#card')), 'no card before a pick');
  await click($$('li[data-name]')[0]);
  ok(shown($('#card')) && $('#card h2').textContent === byScore[0].name, 'a list row opens the card of that beach');
  ok(lastUrl().searchParams.get('beach') === byScore[0].name, 'the URL carries beach=', lastUrl().search);
  ok(cls(markerOf(byScore[0].name).el).includes('selected'), 'the picked beach marker is drawn selected');
  ok(map.calls.some((c) => c.name === 'panTo'), 'picking from the list pans the map');
  await click($('#card .close'));
  ok(!shown($('#card')) && !lastUrl().searchParams.has('beach'), 'the close button hides the card and drops beach= from the URL');
  fire(markerOf(byScore[1].name).el, 'click');
  await sleep(40);
  ok(shown($('#card')) && $('#card h2').textContent === byScore[1].name, 'a marker click picks the beach', 'card h2 ' + ($('#card h2') && $('#card h2').textContent) + ', url ' + lastUrl().search);
  map.emit('click', { point: { x: 1, y: 1 } });
  await sleep(40);
  ok(!shown($('#card')), 'a click on the empty map closes the card');

  const layers = $$('button[data-layer]');
  ok(layers.length === 9, 'nine layer buttons: alerts, water, clouds, wind, the four wave entries and platforms', layers.length);
  const enabled = layers.filter((b) => !b.hasAttribute('disabled'));
  ok(enabled.length === 9 && enabled.map((b) => b.getAttribute('data-layer')).join() === 'alerts,water,clouds,wind,waves-ww3,waves-gfs,waves-diff,waves-scores,platforms', 'the nine layers are enabled; scuba is its own toggle');
  ok(layers.every((b) => b.getAttribute('aria-pressed') === 'false'), 'no layer starts pressed');
  const before = live().length;
  await click(enabled[1]);
  ok($('button[data-layer=water]').getAttribute('aria-pressed') === 'true', 'pressing water sets aria-pressed');
  ok(lastUrl().searchParams.get('layer') === 'water', 'the URL carries layer=water');
  ok(cls($('main')).includes('layer-water'), 'main gets class layer-water');
  ok(before === 3 && live().length === 89, 'the water layer adds the distinct IMA/SC sampling points', live().length);
  await click(scuba());
  ok(live().length === 90, 'water and scuba are on together', live().length);
  ok($('#flowkeys').textContent.includes('pontos de mergulho'), 'the key keeps both the water file and the dive sites', $('#flowkeys').textContent);
  await click(scuba());
  ok(live().length === 89, 'turning scuba off keeps the water layer', live().length);

  const wf = map.sources.waterways && map.sources.waterways.data;
  const wfeats = (wf && wf.features) || [];
  const wpts = wfeats.flatMap((f) => f.geometry.coordinates.flat());
  ok(wf && wf.type === 'FeatureCollection' && wfeats.length === 4 && wfeats.every((f) => f.geometry.type === 'MultiLineString'), 'the two rivers reach the map, a river and its channels each', wfeats.length);
  ok(wpts.length > 2000 && wpts.every((c) => Math.abs(c[0]) > 34 && Math.abs(c[1]) < 21), 'every line is [lon, lat], and long', wpts.length);
  const wlat = wpts.map((c) => c[1]), wlon = wpts.map((c) => c[0]);
  ok(Math.min(...wlat) < -20.3 && Math.max(...wlat) > -8.6 && Math.min(...wlon) < -46.5 && Math.max(...wlon) > -36.5, 'it runs from the Serra da Canastra to the sea at Sergipe', [Math.min(...wlat), Math.max(...wlat), Math.min(...wlon), Math.max(...wlon)].join());
  ok(String(wfeats[0].properties.tip).includes('Rio São Francisco') && String(wfeats[0].properties.tip).includes('rio'), 'its tooltip names the water and its kind', wfeats[0].properties.tip);
  ok(String(wfeats[2].properties.tip).includes('Rio Amazonas') && String(wfeats[2].properties.tip).includes('rio'), 'the Amazon keeps its place after the São Francisco', wfeats[2].properties.tip);
  ok(['waterways-casing', 'waterways-line', 'waterways-hit'].every((id) => map.layers.some((l) => l.id === id && l.source === 'waterways')), 'the water has a casing, a line and a hit line, on its own source');
  ok(!map.calls.some((c) => c.name === 'setLayoutProperty' && String(c.args[0]).startsWith('waterways')), 'no toggle and no sync reaches the water: it is in every view');
  map.emit('mousemove', { features: [{ properties: wfeats[0].properties }], lngLat: { lng: -45, lat: -18 } });
  const wpopup = ml.popups.filter((p) => p.open).pop();
  ok(wpopup && wpopup.content.textContent.includes('Rio São Francisco'), 'hovering the river opens its name', wpopup && wpopup.content.textContent);

  const feats = trailCollection(map).features, file = trailFile('floripa');
  ok(feats.length === routesOf(file).filter((r) => r.lines.some((l) => l.length > 1)).length && feats.length > 0, 'floripa trails reach the map as features', feats.length);
  ok(map.layers.findIndex((l) => l.id === 'waterways-line') < map.layers.findIndex((l) => l.id === 'trails-line'), 'the river draws under the trails', map.layers.map((l) => l.id).join());
  await openTrailPanel();
  ok($$('[data-trail]').length === routesOf(file).length && $('.trail-foot').textContent.includes(String(file.ibge_municipality)), 'floripa panel lists its routes and the IBGE code');

  const hosts = new Set(fetched.map((u) => u.host));
  ok([...hosts].every((h) => h === '127.0.0.1:8000' || h === 'gibs.earthdata.nasa.gov'), 'every request stays on the origin or NASA GIBS', [...hosts].join());
  const paths = fetched.map((u) => u.pathname);
  ok(['/data/areas.json', '/i18n/en.json', '/i18n/pt-BR.json', '/i18n/ja.json', '/i18n/zh-Hant.json', '/data/floripa/latest.json', '/data/trails/floripa.json', '/data/waterways/sao-francisco.json', '/data/waterways/amazonas.json', '/alerts.json', '/waves/latest.json'].every((p) => paths.includes(p)), 'the page fetched the four catalogs, areas, latest, trails, the rivers and the alerts snapshot');
  ok(!JSON.stringify({ ...map.opts, container: null }).includes('pk.'), 'no token in the map options');
}

async function english() {
  ok(document.documentElement.lang === 'en', '?lang=en starts in English');
  ok($('a[href=news.html]').textContent === 'news' && $('button[lang=en]').getAttribute('aria-pressed') === 'true', 'English nav text and EN pressed');
  ok($('#watermark .lnt').getAttribute('aria-label') === 'Leave No Trace, Proud Partner (marola is an official partner)', 'the logo\'s name in English');
  await click($('button[lang=pt-BR]'));
  ok($('a[href=news.html]').textContent === 'notícias', 'pressing PT-BR flips the nav to notícias');
  ok(store.get('marola.lang') === 'pt-BR', 'the choice is stored in localStorage marola.lang', store.get('marola.lang'));
  ok(lastUrl().searchParams.get('lang') === 'pt-BR' && document.documentElement.lang === 'pt-BR', 'the URL and <html lang> follow');
  await click($('button[lang=ja]'));
  ok($('a[href=news.html]').textContent === 'ニュース' && document.documentElement.lang === 'ja', 'JA switches the nav to ニュース and <html lang>');
  await click($('button[lang=zh-Hant]'));
  ok($('a[href=news.html]').textContent === '消息' && document.documentElement.lang === 'zh-Hant', 'zh-Hant switches the nav to 消息 and <html lang>');
  ok(store.get('marola.lang') === 'zh-Hant', 'the stored choice follows');
}

async function layerWater() {
  ok($('button[data-layer=water]').getAttribute('aria-pressed') === 'true', '?layer=water starts pressed');
  ok(cls($('main')).includes('layer-water') && live().length === 89, '?layer=water draws the sampling points from the start', live().length);
}

async function layerWind() {
  const map = ml.maps[0];
  ok($('button[data-layer=wind]').getAttribute('aria-pressed') === 'true', '?layer=wind starts pressed');
  await until(() => map.getLayer('flow'), 'the wind flow layer');
  ok(!!map.getLayer('flow'), 'the wind field reaches the map as a custom layer');
  ok(fetched.some((url) => url.pathname === '/wind/latest.json'), 'wind requests the GFS grid');
  ok($('#flowkeys').textContent.includes('NOAA GFS') && $('#flowkeys').textContent.includes('km/h'), 'the wind key names NOAA GFS and km/h', $('#flowkeys').textContent);
  const field = map.getLayer('flow');
  const steps = $$('#wind-valid option');
  ok(steps.length === 24 && steps[0].textContent === '2026-12-04 09:00 UTC' && steps[23].textContent === '2026-12-05 08:00 UTC', 'all 24 valid hours are selectable across midnight', steps.length);
  const fields = [];
  const setField = field.setField;
  field.setField = (data) => { fields.push(data); setField(data); };
  const selector = $('#wind-valid');
  selector.value = '10';
  fire(selector, 'change');
  await until(() => fields.length > 0, 'GFS wind to update when its valid hour changes');
  const gfs = fields.at(-1);
  ok(gfs && gfs.w === 3 && gfs.h === 3 && gfs.u[0] === 10.8 && gfs.v[0] === 18 && gfs.v[3] === -10.8,
    'GFS vectors use kilometres per hour and the texture starts at the north-west corner', JSON.stringify(gfs));
  ok(lastUrl().searchParams.get('layer') === 'wind', 'the URL keeps the wind layer');
}

async function windMissing() {
  const map = ml.maps[0];
  ok(!map.getLayer('flow') && $('#flowkeys').textContent.includes('sem rodada publicada'),
    'an unavailable GFS forecast leaves the Wind layer empty without showing beach estimates', $('#flowkeys').textContent);
}

async function layerClouds() {
  ok($('button[data-layer=clouds]').getAttribute('aria-pressed') === 'true', '?layer=clouds starts pressed');
  const map = ml.maps[0];
  ok(map.sources.gibs && [].concat(map.sources.gibs.spec.tiles).join().includes('VIIRS_NOAA20_CorrectedReflectance_TrueColor'), 'the satellite layer adds the NASA GIBS raster', JSON.stringify(map.sources.gibs && map.sources.gibs.spec));
  ok(map.layers.some((l) => l.id === 'gibs' && l.type === 'raster'), 'the satellite is a raster layer over the base map');
  ok($('#flowkeys').textContent.includes('VIIRS'), 'the key names the satellite source', $('#flowkeys').textContent);
}

async function rio() {
  const map = ml.maps[0], file = trailFile('rio'), routes = routesOf(file);
  const feats = trailCollection(map).features;
  ok(map.sources.trails.spec.promoteId === 'id' && trailCollection(map).type === 'FeatureCollection', 'trails go in as a FeatureCollection with promoteId');
  ok(feats.length === 113 && routes.filter((r) => r.lines.some((l) => l.length > 1)).length === 113, 'rio: 113 features', feats.length);
  ok(feats.every((f) => JSON.stringify(Object.keys(f.properties).sort()) === '["color","id","tip"]'), 'each feature has properties id, color, tip');
  ok(feats.every((f) => /^#[0-9a-f]{6}$/.test(f.properties.color) && typeof f.properties.id === 'number' && JSON.parse(f.properties.tip)), 'ids are numbers, colours hex, tips parse');
  ok(!shown($('#trails-panel')), 'the trails panel starts hidden');
  await openTrailPanel();
  ok(shown($('#trails-panel')) && !shown($('aside#list')), 'the panel button shows #trails-panel');
  ok($$('[data-trail]').length === 113 && $$('.trail-group').length === 17, 'rio panel: 113 buttons in 17 groups');
  ok($('.trail-foot').textContent.includes('3304557'), 'the panel footer names IBGE 3304557');
  const k = routes.findIndex((r) => r.osm_ways.length > 1);
  await click($(`button[data-trail=${k}]`));
  const card = $('#card');
  ok(shown(card) && card.getAttribute('class').includes('trail-card') && $('h2', card).textContent === routes[k].name, 'a trail button opens its card');
  const links = $$('a', card).filter((a) => a.getAttribute('href').startsWith('https://www.openstreetmap.org/way/'));
  ok(links.map((a) => a.getAttribute('href')).join() === routes[k].osm_ways.map((w) => 'https://www.openstreetmap.org/way/' + w).join(), 'the card links each OSM way');
  ok(links.every((a) => a.getAttribute('rel') === 'noopener' && a.getAttribute('target') === '_blank'), 'way links are rel=noopener');
  ok(JSON.stringify(latestFilter(map, 'trails-selected').args[1]) === JSON.stringify(['==', ['get', 'id'], k]), 'the map is told the selected trail', k);
  ok(map.calls.some((c) => c.name === 'fitBounds' && c.args[1].maxZoom === 15), 'picking a trail fits the map to it');
  const j = routes.findIndex((r, i) => i !== k && r.lines.some((l) => l.length > 1));
  map.hits = [{ properties: { id: j } }];
  map.emit('click', { point: { x: 3, y: 4 } });
  await sleep(40);
  ok($('#card h2').textContent === routes[j].name && latestFilter(map, 'trails-selected').args[1][2] === j, 'a map trail event selects that trail');
  await click($('#card .close'));
  ok(!shown($('#card')), 'closing the trail card hides it');
}

async function salvador() {
  const file = trailFile('salvador'), map = ml.maps[0];
  ok(trailCollection(map).features.length === 0, 'salvador: zero trail features');
  await openTrailPanel();
  ok(shown($('#trails-panel')) && $$('[data-trail]').length === 0, 'salvador panel lists no trail');
  ok($('.trail-note') && $('.trail-note').textContent === file.note, 'the panel shows the note of data/trails/salvador.json');
}

function fallbackBoard() {
  const board = distJson(dayFile('floripa'));
  // A hostile name must stay text everywhere the client puts it.
  board.beaches[1].name = '<img src=x onerror=alert(1)><script>boom()</script>';
  board.trails = [{ name: 'Trilha de teste', length_km: 1.2, difficulty: 'hiking', surface: null, near_beach: null, near_lake: null,
    geometry: [[-27.6, -48.5], [-27.61, -48.51], [-27.62, -48.52]] }];
  return board;
}
async function boardTrails() {
  const map = ml.maps[0], feats = trailCollection(map).features, bad = fallbackBoard().beaches[1].name;
  ok(fetched.some((u) => u.pathname === '/data/trails/floripa.json'), 'the trails file was asked for (and answered 404)');
  ok(feats.length === 1 && feats[0].properties.id === 0 && feats[0].geometry.coordinates[0].length === 3, 'a 404 falls back to the board trails', feats.length);
  await openTrailPanel();
  ok($$('[data-trail]').length === 1 && $$('.trail-group').length === 1, 'the fallback panel lists the board trail');
  const tree = [app, ...live().map((m) => m.el), ...ml.popups.map((p) => p.content).filter(Boolean)];
  const inject = () => tree.some((r) => $$('script', r).length + $$('img', r).length > 0);
  ok(!inject(), 'no <script> or <img> element exists in the page or the markers');
  ok(rows().includes(bad) && $$('li[data-name]').some((li) => li.textContent.includes(bad)), 'the hostile name is listed as literal text');
  ok(markerOf(bad) && markerOf(bad).el.getAttribute('aria-label') === bad, 'the hostile name is a marker label');
  fire(markerOf(bad).el, 'pointerenter');
  const tip = ml.popups[ml.popups.length - 1];
  ok($$('script', tip.content).length + $$('img', tip.content).length === 0 && $('.head', tip.content).textContent.startsWith(bad), 'its tooltip holds the name as text');
  await click($$('li[data-name]').find((li) => li.getAttribute('data-name') === bad));
  const h2 = $('#card h2');
  ok(h2.textContent === bad && h2.childNodes.every((n) => n.nodeType === 3), 'its card title is a single text node');
  ok(!inject() && $$('script').length === 0, 'still no injected element after the card');
}

async function styleFail() {
  await sleep(60);
  ok(shown($('#map-note')) && $('#map-note').textContent === distJson('i18n/pt-BR.json')['map.failed'], 'a missing tiles file shows #map-note with the pt-BR map.failed text, and the load that follows does not undo it');
  ok(!$('#flow') && $$('button[data-layer]').length === 0, 'the layer rail is not rendered');
  ok(shown($('aside#list')) && rows().length === 2, 'the beach list opens by itself');
  ok(ml.markers.length === 0 && !ml.maps[0].calls.some((c) => c.name === 'addSource'), 'nothing is drawn on the failed map');
}

// The slider is a range input whose value is a property, not an attribute: Elm sets it and the page reads it back.
async function slider() {
  const hour = $('#hour'), label = () => $('#hour-label').textContent, best = label();
  hour.value = '0'; fire(hour, 'input'); await sleep(40);
  ok(label() !== best, 'moving the slider to an hour changes its label', label());
  hour.value = '-1'; fire(hour, 'input'); await sleep(40);
  ok(label() === best, 'the slider back at -1 reads as it did before', label());
}

async function storageThrows() {
  ok(document.documentElement.lang === 'en', 'a storage that throws does not stop the page: ?lang=en starts in English');
  await click($('button[lang=pt-BR]'));
  ok($('a[href=news.html]').textContent === 'notícias' && document.documentElement.lang === 'pt-BR', 'picking PT-BR works when the storage throws');
}

async function nearDenied() {
  await click($('#near'));
  const text = distJson('i18n/pt-BR.json')['near.denied'];
  ok(ml.alerts && ml.alerts.length === 1 && ml.alerts[0] === text, 'a location that cannot be read is told with one alert', JSON.stringify(ml.alerts));
  ok($('#near').getAttribute('aria-pressed') === 'false', 'the near button stays off');
}

async function embed() {
  ok(!$('.top') && !$('.bar') && !$('.footer'), 'an embed has no nav, tool row or footer');
  ok($('.embed') && $('.embedbar') && $('.embedbar button[lang=pt-BR]'), 'the embed strip carries the language switch');
  ok($('#map') && $('#watermark') && $('#sos') && $$('button[data-layer]').length === 9, 'the map, the watermark, the layer rail and the emergency button stay');
  ok($$('a[href=news.html]').length === 0, 'no site navigation leaks into the embed');
}

async function complexoLagunar() {
  const map = ml.maps[0];
  const areas = distJson('data/areas.json');
  const cl = (areas.areas || areas).find((a) => a.id === 'complexo-lagunar');
  ok(cl && cl.pin && cl.pin.name === 'Instituto Canto das Águas SC', 'areas.json pins the area to the Instituto Canto das Águas SC', JSON.stringify(cl && cl.pin));
  ok(map.opts.center[0] === -48.7973 && map.opts.center[1] === -28.3287 && map.opts.zoom === 9, 'the map enters at the pin and the area zoom', JSON.stringify(map.opts.center.concat(map.opts.zoom)));
  const fits = map.calls.filter((c) => c.name === 'fitBounds');
  ok(fits.length === 1 && JSON.stringify(fits[0].args[0]) === JSON.stringify([[-48.95, -28.63], [-48.61, -28.07]]) && fits[0].args[1].maxZoom === 12, 'the camera frames the lagoon bounds, and the beaches never refit it', JSON.stringify(fits));
  const pin = live().find((m) => cls(m.el).includes('pin'));
  ok(pin && $('.pin-label', pin.el).textContent === 'Instituto Canto das Águas SC' && $('.pin-dot', pin.el), 'the pin is drawn on the map, named');
  ok(pin && pin.el.getAttribute('href') === 'https://cantodasaguas.org/' && pin.el.getAttribute('target') === '_blank' && pin.el.getAttribute('rel') === 'noopener', "the pin is a link to the institute's site, in a new tab", pin && [pin.el.getAttribute('href'), pin.el.getAttribute('target')].join(' '));
  fire(pin.el, 'pointerenter');
  const pinTip = ml.popups[ml.popups.length - 1];
  ok(pinTip && pinTip.open && pinTip.content.textContent.includes('Taquaraçatuba'), 'hovering a pin shows its description, not its name again', pinTip && pinTip.content.textContent);
  ok(pinTip && pinTip.opts.anchor === 'top', 'the pin description opens below the pin, clear of the label above', pinTip && pinTip.opts.anchor);
  fire(pin.el, 'pointerleave');
  const feats = trailCollection(map).features, file = trailFile('complexo-lagunar');
  ok(feats.length === routesOf(file).filter((r) => r.lines.some((l) => l.length > 1)).length && feats.length > 0, 'the lagoon complex trails reach the map', feats.length);
  const water = distJson('data/water/complexo-lagunar.json');
  ok(water.points.length === 32 && water.points.some((p) => p.condition === 'improper'), "the area's own water file carries the current IMA/SC points, beaches and lagoons", water.points.length);
  ok(cls($('main')).includes('layer-water') && $('button[data-layer=water]').getAttribute('aria-pressed') === 'true', 'the area opens on its own layer: water');
  const points = live().filter((m) => [m.el, m.el.firstChild].some((n) => n && cls(n).includes('wpoint')));
  ok(points.length === 32, "every IMA/SC point is drawn: the board's and the file's unmatched points", points.length);
  ok(new Set(points.map((m) => m.lngLat.join(','))).size === 32, 'each place is drawn once');
  await click($('button[data-layer=water]'));
  ok(!cls($('main')).includes('layer-water') && live().filter((m) => [m.el, m.el.firstChild].some((n) => n && cls(n).includes('wpoint'))).length === 0, 'pressing the layer again is the plain map');
}

async function parana() {
  const map = ml.maps[0];
  const areas = distJson('data/areas.json');
  const pr = (areas.areas || areas).find((a) => a.id === 'parana');
  ok(pr && pr.pin && pr.pin.name === 'Ilha do Mel' && !pr.pin.url, 'areas.json pins Paraná at Ilha do Mel', JSON.stringify(pr && pr.pin));
  ok(map.opts.center[0] === -48.3107 && map.opts.center[1] === -25.5345 && map.opts.zoom === 9, 'the map enters at the island, then frames the Litoral', JSON.stringify(map.opts.center.concat(map.opts.zoom)));
  const fits = map.calls.filter((c) => c.name === 'fitBounds');
  ok(fits.length === 1 && JSON.stringify(fits[0].args[0]) === JSON.stringify([[-49.1, -25.95], [-48, -25.15]]) && fits[0].args[1].maxZoom === 12, 'the camera frames the Litoral, and the beaches never refit it', JSON.stringify(fits));
  const pin = live().find((m) => cls(m.el).includes('pin'));
  ok(pin && $('.pin-label', pin.el).textContent === 'Ilha do Mel' && !pin.el.getAttribute('href'), 'the island is named on the map, with no link');
  const feats = trailCollection(map).features, file = trailFile('parana');
  ok(file.bairros.length === 18 && routesOf(file).length === 247, 'the Paraná file groups 247 routes in 18 regions', `${file.bairros.length} groups, ${routesOf(file).length} routes`);
  ok(feats.length === routesOf(file).filter((r) => r.lines.some((l) => l.length > 1)).length && feats.length > 0, 'the Paraná trails reach the map', feats.length);
  await openTrailPanel();
  ok($$('[data-trail]').length === routesOf(file).length && $('.trail-foot').textContent.includes('4118204'), 'the panel lists every route and the IBGE code');
  const water = distJson('data/water/parana.json');
  ok(water.points.length === 76 && water.points.filter((p) => p.condition === 'improper').length === 22, "the area's own IAT/PR file carries 76 points, 22 of them improper", `${water.points.length} points, ${water.points.filter((p) => p.condition === 'improper').length} improper`);
  ok(cls($('main')).includes('layer-water') && $('button[data-layer=water]').getAttribute('aria-pressed') === 'true', 'the area opens on its own layer: water');
  const points = live().filter((m) => [m.el, m.el.firstChild].some((n) => n && cls(n).includes('wpoint')));
  ok(points.length === 76, "every IAT/PR point is drawn once, the board's twelve among the file's seventy-six", points.length);
  ok($('#flowkeys').textContent.includes('IAT/PR'), 'the water key names the agency', $('#flowkeys').textContent);
  ok($('a[href=https://www.iat.pr.gov.br/Pagina/Balneabilidade]'), 'the footer links IAT/PR', $$('#footer a').map((a) => a.getAttribute('href')).join(','));
  await click($('button[data-toggle=scuba]'));
  const prPin = live().find((m) => cls(m.el).includes('pin'));
  ok(prPin && $('.pin-label', prPin.el).textContent === 'Ilha do Mel' && live().filter((m) => cls(m.el).includes('dive')).length === 0, 'an area without dive sites keeps its place pin on the scuba layer', prPin && $('.pin-label', prPin.el).textContent);
  const prOption = $$('#area option').find((o) => o.getAttribute('value') === 'parana');
  ok(prOption && prOption.textContent === 'PR', 'the picker shows PR', JSON.stringify($$('#area option').map((o) => [o.getAttribute('value'), o.textContent])));
}

async function minasGerais() {
  const map = ml.maps[0];
  const areas = distJson('data/areas.json');
  const mg = (areas.areas || areas).find((a) => a.id === 'minas-gerais');
  ok(mg && mg.pin && mg.pin.name === 'Wberdiver' && mg.pin.url === 'https://www.instagram.com/wberdiver/', 'areas.json pins Minas Gerais at Wberdiver', JSON.stringify(mg && mg.pin));
  ok(mg && mg.pins && mg.pins.some((p) => p.name === 'Nascente do Rio São Francisco' && p.lat === -20.2429 && p.lon === -46.4465), 'areas.json also pins the source of the São Francisco', JSON.stringify(mg && mg.pins));
  ok(map.opts.center[0] === -48.2495 && map.opts.center[1] === -18.9537 && map.opts.zoom === 6, 'the map enters at Uberlândia, then frames Minas Gerais', JSON.stringify(map.opts.center.concat(map.opts.zoom)));
  const fits = map.calls.filter((c) => c.name === 'fitBounds');
  ok(fits.length === 1 && JSON.stringify(fits[0].args[0]) === JSON.stringify([[-51.05, -22.92], [-39.85, -14.23]]) && fits[0].args[1].maxZoom === 12, 'the camera frames Minas Gerais, and the beaches never refit it', JSON.stringify(fits));
  const pin = live().find((m) => cls(m.el).includes('pin'));
  ok(pin && $('.pin-label', pin.el).textContent === 'Wberdiver' && pin.el.getAttribute('href') === 'https://www.instagram.com/wberdiver/' && pin.el.getAttribute('target') === '_blank', 'the dive school is pinned and links to its Instagram', pin && pin.el.getAttribute('href'));
  const mgPins = live().filter((m) => cls(m.el).includes('pin'));
  ok(mgPins.length === 2 && $('.pin-label', mgPins[1].el).textContent === 'Nascente do Rio São Francisco' && !mgPins[1].el.getAttribute('href'), 'the source is pinned as well, with no link', mgPins.map((m) => $('.pin-label', m.el).textContent).join(', '));
  ok(cls(mgPins[1].el).includes('label-below'), 'the source label sits below its dot, clear of the region pins');
  const mgRegions = ['Serra da Canastra', 'Capitólio', 'Lapinha da Serra', 'Ibitipoca'];
  const mgPeaks = live().filter((m) => cls(m.el).includes('peak'));
  ok(mgPeaks.length === 4 && mgRegions.every((n, i) => mgPeaks[i].el.getAttribute('aria-label') === n), 'the four MG regions are pinned, with the name in the tooltip', mgPeaks.map((m) => m.el.getAttribute('aria-label')).join(', '));
  ok(mg && mg.pins && mg.pins.some((p) => p.name === 'Ponte Velha do Rio Araguari' && p.kind === 'dive' && p.lat === -18.7594 && p.lon === -48.2628), 'areas.json also pins the old Araguari bridge as a dive site', JSON.stringify(mg && mg.pins));
  await click($('button[data-toggle=scuba]'));
  const mgDives = live().filter((m) => cls(m.el).includes('dive'));
  ok(mgDives.length === 1 && $('.pin-label', mgDives[0].el).textContent === 'Ponte Velha do Rio Araguari', 'the scuba layer shows the old Araguari bridge', mgDives.map((m) => $('.pin-label', m.el).textContent).join(', '));
  const file = trailFile('minas-gerais');
  ok(file.bairros.length === 3 && routesOf(file).length === 139, 'the Minas Gerais file groups 139 routes in three regions', `${file.bairros.length} groups, ${routesOf(file).length} routes`);
  ok(file.bairros[0].bairro === 'Serra da Canastra' && file.bairros[0].trails.length === 8, 'the first group is the Serra da Canastra', JSON.stringify(file.bairros.map((g) => [g.bairro, g.trails.length])));
  const feats = trailCollection(map).features;
  ok(feats.length === routesOf(file).filter((r) => r.lines.some((l) => l.length > 1)).length && feats.length > 0, 'the Minas Gerais trails reach the map', feats.length);
  await openTrailPanel();
  ok($$('[data-trail]').length === routesOf(file).length && $('.trail-foot').textContent.includes('3170206'), 'the panel lists every route and the IBGE code', $$('[data-trail]').length);
  ok($$('.trail-group h3').some((h) => h.textContent === 'Serra da Canastra'), 'the panel names the Serra da Canastra', $$('.trail-group h3').map((h) => h.textContent).join(', '));
  ok($('.trail-note').textContent.includes('4x4'), 'the note suggests a 4x4 for the dirt access', $('.trail-note').textContent);
  const mgOption = $$('#area option').find((o) => o.getAttribute('value') === 'minas-gerais');
  ok(mgOption && mgOption.textContent === 'MG', 'the picker shows MG', JSON.stringify($$('#area option').map((o) => [o.getAttribute('value'), o.textContent])));
}


const waveLayer = () => ml.maps[0] && ml.maps[0].layers.find((l) => l.id === 'wave-field');
const underLabels = () => ml.maps[0].layers.indexOf(waveLayer()) < ml.maps[0].layers.indexOf(ml.maps[0].getLayer('labels'));

async function waveOwn() {
  const map = ml.maps[0];
  await until(() => waveLayer(), 'the Marola Wave field');
  ok($('button[data-layer=waves-ww3]').getAttribute('aria-pressed') === 'true', '?layer=waves-ww3 starts pressed');
  ok(!!waveLayer() && waveLayer().type === 'custom' && waveLayer().renderingMode === '2d' && underLabels(), 'the Marola Wave field and its travel reach the map as one custom layer under the labels');
  ok(!$('button[data-layer=waves-ww3] .noaa-badge') && $('button[data-layer=waves-ww3] .logo-badge'), "marola's own run wears the marola badge and no other", $('button[data-layer=waves-ww3]').childNodes.map((n) => n.className).join());
  ok(map.sources['wave-ticks'] && map.sources['wave-ticks'].data.features.length > 0, 'the crest ticks are a line source', map.sources['wave-ticks'] && map.sources['wave-ticks'].data.features.length);
  const key = $('#flowkeys').textContent;
  ok(key.includes('Marola Wave') && key.includes('rodada') && key.includes('por enquanto') && key.includes('GFS (NOAA) + WAVEWATCH III (ww3-gpu)') && key.includes('Global fixture') && key.includes('vem de SE') && key.includes('vai para NO'), 'the key names the run, what the model is for now, the global grid and the direction', key);
  ok($('#wave-lead') && $$('#wave-lead option').length === 3, "the lead selector lists the run's three steps", $$('#wave-lead option').length);
  map.emit('click', { lngLat: { lng: -45, lat: -25 } });
  await sleep(40);
  const tip = ml.popups.filter((p) => p.open).pop();
  ok(tip && tip.content.textContent.includes('Marola Wave') && /m/.test(tip.content.textContent), 'a click on the field opens its cell reading', tip && tip.content.textContent.slice(0, 80));
  ok(tip && tip.content.textContent.includes('o Marola Wave é, por enquanto') && tip.content.textContent.includes('h0ffmann/ww3-gpu'), "the popup says what Marola Wave is for now and links its source", tip && tip.content.textContent);
  ok(tip && tip.content.textContent.includes('aviso de banho'), 'the popup says a forecast is not a swimming advisory', tip && tip.content.textContent);
  const minZoom = map.calls.findIndex((c) => c.name === 'setMinZoom' && c.args[0] === -2);
  const fitWorld = map.calls.findIndex((c) => c.name === 'fitBounds' && c.args[0][0][0] === -180 && c.args[0][1][0] === 180);
  ok(minZoom >= 0 && fitWorld > minZoom, 'Marola Wave lowers the zoom limit before framing the globe');
  for (const lng of [144, -179.9, 179.9]) {
    map.emit('click', { lngLat: { lng, lat: 15 } });
    await sleep(20);
    const outsideBrazil = ml.popups.filter((p) => p.open).pop();
    ok(outsideBrazil && outsideBrazil.lngLat[0] === lng, 'a popup reads the Pacific and both sides of the antimeridian', lng);
  }
  map.emit('click', { lngLat: { lng: -10, lat: 10 } });
  await sleep(20);
  ok(lastUrl().searchParams.get('layer') === 'waves-ww3', 'the URL keeps the layer');
}

async function waveGfs() {
  const map = ml.maps[0];
  await until(() => waveLayer(), 'the NOAA GFS-Wave field');
  ok($('button[data-layer=waves-gfs]').getAttribute('aria-pressed') === 'true', '?layer=waves-gfs starts pressed');
  ok(!!waveLayer() && waveLayer().type === 'custom' && underLabels(), 'the NOAA GFS-Wave field and its travel reach the map as one custom layer under the labels');
  ok(!!$('button[data-layer=waves-gfs] .noaa-badge') && !$('button[data-layer=waves-gfs] .logo-badge'), 'the NOAA entry wears the NOAA mark and no other');
  ok(map.sources['wave-ticks'] && map.sources['wave-ticks'].data.features.length > 0, 'NOAA GFS-Wave draws its own crest ticks');
  const key = $('#flowkeys').textContent;
  ok(key.includes('2026-12-04 06Z') && !key.includes('2026-12-02'), 'the standalone NOAA layer uses its own cycle', key);
  const lead = $('#wave-lead');
  ok(lead.textContent.includes('2026-12-11 06:00Z (+168 h)'), 'the NOAA selector names the valid date at day seven');
  lead.value = '168';
  fire(lead, 'change');
  await until(() => $('#flowkeys').textContent.includes('· +168 h'), 'the NOAA day-seven field');
  ok(raw.some((url) => url.includes('/waves/noaa/') && url.endsWith('/step-168.json')), 'day seven is loaded from the standalone feed');
  ok(key.includes('NOAA GFS-Wave') && key.includes('WAVEWATCH III da NOAA') && key.includes('mesmo vento GFS'), 'the key names NOAA GFS-Wave and whose model it is', key);
  map.emit('click', { lngLat: { lng: -45, lat: -25 } });
  await sleep(40);
  const tip = ml.popups.filter((p) => p.open).pop();
  ok(tip && tip.content.textContent.includes('o NOAA GFS-Wave é a previsão de ondas da NOAA') && tip.content.textContent.includes('National Oceanic and Atmospheric Administration') && tip.content.textContent.includes('NOAA NCEP, GFS-Wave'), 'the popup explains NOAA GFS-Wave with the agency\'s full name beside its mark', tip && tip.content.textContent);
}

async function waveDiff() {
  const map = ml.maps[0];
  await until(() => waveLayer(), 'the difference field');
  ok($('button[data-layer=waves-diff]').getAttribute('aria-pressed') === 'true', '?layer=waves-diff starts pressed');
  ok(!map.sources['wave-ticks'], 'the difference draws no crest ticks');
  const key = $('#flowkeys').textContent;
  ok(key.includes('mesma entrada GFS') && key.includes('concordância') && key.includes('RMSE') && key.includes('dentro de 0,2 m'), 'the difference key proves the shared GFS input and carries the agreement numbers', key);
}

async function waveDiffForcing() {
  await sleep(700);
  ok(!waveLayer() && !ml.maps[0].sources['wave-ticks'], 'two different GFS inputs draw no difference and no ticks');
  ok($('#flowkeys').textContent.includes('entrada GFS diferente'), 'the key says the GFS input differs, so no comparison', $('#flowkeys').textContent);
}

async function waveScores() {
  const map = ml.maps[0];
  await until(() => shown($('#wave-scores')), 'the scorecard');
  ok($('button[data-layer=waves-scores]').getAttribute('aria-pressed') === 'true', '?layer=waves-scores starts pressed');
  ok(!waveLayer(), 'the scorecard entry paints no field');
  ok($$('#wave-scores tbody tr').length === 3, 'the scorecard has one row per lead', $$('#wave-scores tbody tr').length);
  ok($('#wave-scores').textContent.includes('concordância') && $('#wave-scores').textContent.includes('não é uma pontuação'), 'the scorecard says agreement, not a score', $('#wave-scores').textContent.slice(0, 120));
  await click($('button[data-layer=water]'));
  ok(!shown($('#wave-scores')) && $('button[data-layer=water]').getAttribute('aria-pressed') === 'true', 'another layer closes the scorecard');
  await click($('button[data-layer=waves-scores]'));
  ok(shown($('#wave-scores')), 'the scorecard opens again');
  document.dispatchEvent(Object.assign(new Event('keydown', { bubbles: true }), { key: 'Escape' }));
  await sleep(40);
  ok(!shown($('#wave-scores')), 'Escape closes the scorecard');
  ok(lastUrl().searchParams.get('layer') === 'off', 'closing the scorecard drops layer= from the URL', lastUrl().search);
}

async function waveMissing() {
  await sleep(120);
  ok($('#flowkeys').textContent.includes('sem rodada publicada'), 'a missing global manifest leaves the key saying no run', $('#flowkeys').textContent);
  ok(!waveLayer(), 'a missing artifact draws no field');
}

async function playlist() {
  const embed = 'https://open.spotify.com/embed/playlist/2hsuqvhCouatM8DtmKKl7U?theme=0';
  const btn = () => document.querySelector('[data-toggle=playlist]');
  ok(!$('#player iframe') && btn().getAttribute('aria-pressed') === 'false', 'no Spotify iframe before the playlist button is pressed');
  await click(btn());
  const frame = $('#player iframe');
  ok(frame && frame.getAttribute('src') === embed, 'the playlist button opens the GREAT RESET embed', frame && frame.getAttribute('src'));
  ok($('#player') && !$('#flow #player'), 'the player sits beside the rail, not inside its clipping box');
  ok(btn().getAttribute('aria-pressed') === 'true', 'the playlist button reads as pressed while the player is open');
  const csp = /http-equiv="Content-Security-Policy" content="([^"]*)"/.exec(fs.readFileSync(path.join(DIST, 'index.html'), 'utf8'))[1];
  ok(/(^|; )frame-src https:\/\/open\.spotify\.com(;|$)/.test(csp), 'the CSP lets the page frame open.spotify.com and nothing else', csp);
  ok($('#player .grip') && $('#player .grip').getAttribute('aria-label') === distJson('i18n/pt-BR.json')['player.drag'], 'the player has a drag grip, named in the page language');
  ok($('#player .credit') && $('#player .credit').textContent === distJson('i18n/pt-BR.json')['player.credit'], 'the player credits both people who made the playlist, not only the Spotify account');
  await click(btn());
  ok(!$('#player iframe'), 'pressing it again removes the iframe');
  const eye = $('a.piabrota');
  ok(eye && eye.getAttribute('href') === 'https://piabrota.art' && $('a.piabrota svg'), 'the piabrota eye is an inline svg linking to piabrota.art');
}

async function alarmsLayer() {
  const points = live().filter((m) => cls(m.el).includes('apoint'));
  const regions = distJson('alerts.json').alerts;
  const first = points.find((m) => (m.el.getAttribute('aria-label') || '').includes('Juíz de Fora'));
  ok($$('button[data-layer]')[0].getAttribute('data-layer') === 'alerts' && !$$('button[data-layer]')[0].hasAttribute('disabled'), 'alerts is the first layer button and enabled');
  ok($('button[data-layer=alerts]').getAttribute('aria-pressed') === 'true', '?layer=alerts starts pressed');
  ok(points.length === regions.length, 'one point per region in the snapshot', points.length);
  ok(points.some((m) => cls(m.el).includes('high')) && points.some((m) => cls(m.el).includes('moderate')), 'the ALTA and MODERADA points are styled by their grade');
  ok($('#flowkeys').textContent.includes('ALTA') && $('#flowkeys').textContent.includes('MODERADA') && $('#flowkeys').textContent.includes('boletim do CEMADEN'), 'the alerts key names the grades and the bulletin');
  ok(first && first.el.getAttribute('aria-label') === 'ALTA: Juíz de Fora (MG), risco hidrológico e geológico', "the point is named by CEMADEN's headline", first && first.el.getAttribute('aria-label'));
  await click(first.el);
  const card = $('#card');
  ok(shown(card) && card.textContent.includes('Juíz de Fora') && $('p[lang=pt-BR]', card) && card.textContent.includes('Considera-se ALTA'), 'the card quotes CEMADEN verbatim in Portuguese', card && card.textContent.slice(0, 120));
  ok(card.textContent.includes('lido em') && card.textContent.includes('não substitui os canais oficiais'), "the card carries marola's limit and the read date");
  await click($('#toggle-list'));
  ok($$('li[data-alert]').length === regions.length, 'the list shows one row per region', $$('li[data-alert]').length);
  await click($$('li[data-alert]')[1]);
  ok($('#card').textContent.includes('Uruguaiana'), 'a list row opens its own card');
}

async function platformsLayer() {
  const points = live().filter((m) => cls(m.el).includes('ppoint'));
  const units = distJson('platforms.json').platforms;
  const fpso = points.find((m) => (m.el.getAttribute('aria-label') || '').includes('FPSO ALEXANDRE DE GUSMÃO'));
  ok($('button[data-layer=platforms]').getAttribute('aria-pressed') === 'true', '?layer=platforms starts pressed');
  ok(cls($('main')).includes('layer-platforms'), 'main gets class layer-platforms');
  ok(points.length === units.length, 'one point per operating unit in the snapshot', points.length);
  ok(points.some((m) => cls(m.el).includes('fpso')) && points.some((m) => cls(m.el).includes('fixed')), 'FPSO and fixed platforms carry their kind classes');
  ok($('#flowkeys').textContent.includes('FPSO') && $('#flowkeys').textContent.includes('fixa') && $('#flowkeys').textContent.includes('ANP'), 'the platforms key names FPSO, fixed platforms and ANP');
  await click(fpso.el);
  const card = $('#card');
  ok(shown(card) && card.textContent.includes('FPSO ALEXANDRE DE GUSMÃO') && card.textContent.includes('Santos') && card.textContent.includes('SIRGAS 2000'), 'the card renders ANP registry fields verbatim', card && card.textContent.slice(0, 140));
  ok(card.textContent.includes('lido em') && card.textContent.includes('não rastreamento AIS'), 'the card carries the read date and the non-AIS limit');
  await click($('#toggle-list'));
  ok($$('li[data-platform]').length === units.length, 'the list shows one row per unit', $$('li[data-platform]').length);
  await click($$('li[data-platform]')[1]);
  ok($('#card').textContent.includes('PLATAFORMA DE ENCHOVA'), 'a platform list row opens its own card');
}

const SCENARIOS = {
  floripa: { search: '?area=floripa', run: floripa },
  english: { search: '?lang=en', run: english },
  'layer-water': { search: '?layer=water', run: layerWater },
  'layer-alerts': { search: '?area=floripa&layer=alerts', run: alarmsLayer },
  'layer-platforms': { search: '?area=floripa&layer=platforms', run: platformsLayer },
  'layer-wind': { search: '?layer=wind', run: layerWind },
  'wind-missing': { search: '?layer=wind', run: windMissing, overrides: () => ({ 'wind/latest.json': 404 }) },
  'layer-clouds': { search: '?layer=clouds', run: layerClouds },
  rio: { search: '?area=rio', run: rio },
  salvador: { search: '?area=salvador', run: salvador },
  'board-trails': { search: '?area=floripa', run: boardTrails, overrides: () => ({ 'data/trails/floripa.json': 404, [dayFile('floripa')]: fallbackBoard() }) },
  'style-fail': { search: '', run: styleFail, mode: 'error' },
  slider: { search: '?area=floripa', run: slider },
  'storage-throws': { search: '?lang=en', run: storageThrows, setup: () => {
    const boom = () => { throw new Error('storage is off'); };
    Object.defineProperty(globalThis, 'localStorage', { value: { getItem: boom, setItem: boom }, configurable: true, writable: true });
  } },
  'near-denied': { search: '?area=floripa', run: nearDenied },
  embed: { search: '?embed=1&area=complexo-lagunar', run: embed },
  'complexo-lagunar': { search: '?area=complexo-lagunar', run: complexoLagunar },
  parana: { search: '?area=parana', run: parana },
  'minas-gerais': { search: '?area=minas-gerais', run: minasGerais },
  playlist: { search: '?area=floripa', run: playlist },
  'wave-own': { search: '?area=floripa&layer=waves-ww3', run: waveOwn },
  'wave-gfs': { search: '?area=floripa&layer=waves-gfs', run: waveGfs, overrides: () => {
    const base = 'waves/2026-12-02T00Z/gfs-wave/gsouth-0p25';
    const run_init = '2026-12-04T06Z';
    const index = `${run_init}/gfs-wave/gsouth.0p25/index.json`;
    const steps = [
      { lead_h: 6, valid_time: '2026-12-04T12:00:00Z', file: 'step-006.json' },
      { lead_h: 168, valid_time: '2026-12-11T06:00:00Z', file: 'step-168.json' },
    ];
    const model = { model: 'gfs-wave', arm: 'gsouth.0p25', grid_label: '0.25° → 0.1°', index };
    return {
      'waves/noaa/latest.json': { schema: 1, run_init, generated: '2026-12-04T11:05:00Z', models: [model] },
      [`waves/noaa/${index}`]: { ...distJson(`${base}/index.json`), ...model, run_init, cycle: '06Z', steps },
      ...Object.fromEntries(steps.map((step) => [
        `waves/noaa/${run_init}/gfs-wave/gsouth.0p25/${step.file}`,
        { ...distJson(`${base}/step-024.json`), ...step },
      ])),
    };
  } },
  'wave-diff': { search: '?area=floripa&layer=waves-diff', run: waveDiff },
  'wave-diff-forcing': { search: '?area=floripa&layer=waves-diff', run: waveDiffForcing, overrides: () => {
    const p = 'waves/2026-12-02T00Z/gfs-wave/gsouth-0p25/index.json';
    const index = distJson(p);
    return { [p]: { ...index, forcing: { ...index.forcing, cycle: '2026-12-01T00Z' } } };
  } },
  'wave-scores': { search: '?area=floripa&layer=waves-scores', run: waveScores },
  'wave-missing': { search: '?area=floripa&layer=waves-ww3', run: waveMissing, overrides: () => ({ 'waves/global/latest.json': 404 }) },
  'wave-missing-on-regional-only': { search: '?area=floripa&layer=waves-ww3', run: waveMissing, overrides: () => ({
    'waves/global/latest.json': distJson('waves/latest.json'),
  }) },
};

async function child(name) {
  const sc = SCENARIOS[name];
  console.log('# ' + name);
  try {
    ml.mode = sc.mode || 'load';
    installGlobals(sc.search, sc.overrides ? sc.overrides() : {});
    if (sc.setup) sc.setup();
    require('node:module').register('data:text/javascript,' + encodeURIComponent(HOOK));
    await import(pathToFileURL(bundle()[0]).href);
    await sleep(100);
    // Every request starts with "./", so the page works from any path; the stub resolves it against the page.
    ok(fetched.length > 0 && raw.every((u) => u.startsWith('./')), 'the page makes its requests, and every URL starts with ./', raw.join());
    if (ml.mode === 'error') await until(() => shown($('#map-note')), '#map-note');
    else await until(() => ml.maps[0] && ml.maps[0].loaded && ($('li[data-name]') || $('li[data-alert]') || $('.alert-empty') || $('li[data-platform]') || $('.platform-empty')), 'the board and the map');
    await sleep(60);
    await sc.run();
  } catch (e) { ok(false, name + ' ran to the end', e && e.stack ? e.stack.split('\n').slice(0, 4).join(' | ') : e); }
  process.exit(0);
}

function parent() {
  console.log('# static');
  staticChecks();
  for (const name of Object.keys(SCENARIOS)) {
    const r = spawnSync(process.execPath, [__filename, '--scenario', name], { encoding: 'utf8', timeout: 60000 });
    process.stdout.write(r.stdout || '');
    const lines = (r.stdout || '').split('\n');
    total += lines.filter((l) => /^ {2}(ok {3}|FAIL )/.test(l)).length;
    fails += lines.filter((l) => l.startsWith('  FAIL ')).length;
    if (r.status !== 0) { ok(false, name + ' child exited cleanly', (r.stderr || 'status ' + r.status).trim().split('\n').slice(-3).join(' | ')); }
  }
  console.log(`front_check: ${total} assertions, ${fails} failed`);
  console.log('not checked: ' + NOT_CHECKED.join('; '));
  process.exit(fails ? 1 : 0);
}

if (process.argv[2] === '--scenario') child(process.argv[3]); else parent();
