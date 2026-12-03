// Why this file exists: the travel must be crisp and must belong to the map's layer stack, under
// the labels and terrain, not on a canvas above them. The lines are a GeoJSON source; the
// arrowheads are a symbol layer rotated by the wave's travel bearing (MIP-0093 §5.3).
const SOURCE = "wave-travel";
const LINE_LAYER = "wave-travel";
const ARROW_LAYER = "wave-arrows";
const TRAIL = 10;

function beforeLabels(map) {
  const first = map.getStyle().layers.find((l) => l.type === "symbol" && l.id !== ARROW_LAYER);
  return first ? first.id : undefined;
}

function arrowPixels() {
  const size = 16, data = new Uint8Array(size * size * 4);
  for (let y = 0; y < size; y++) {
    for (let x = 0; x < size; x++) {
      const t = y / (size - 1);
      const half = 1.5 + t * 6;
      if (Math.abs(x - 8) <= half) {
        const i = (y * size + x) * 4;
        data[i] = data[i + 1] = data[i + 2] = 255;
        data[i + 3] = 230;
      }
    }
  }
  return { width: size, height: size, data };
}

export function createWaveParticles(map, field) {
  const still = !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);
  let particles = [];
  let running = false;
  let raf = 0;
  let last = 0;
  let frame = 0;

  function bounds() {
    const g = field.grid;
    if (!g || g.type !== "structured") return null;
    return {
      west: g.lon0 - g.dx / 2,
      east: g.lon0 + (g.nx - 0.5) * g.dx,
      south: g.lat0 - g.dy / 2,
      north: g.lat0 + (g.ny - 0.5) * g.dy,
    };
  }

  function sample(lon, lat) {
    if (!field.hs_cm) return null;
    const g = field.grid;
    if (!g || g.type !== "structured") return null;
    const i = Math.round((lon - g.lon0) / g.dx), j = Math.round((lat - g.lat0) / g.dy);
    if (i < 0 || j < 0 || i >= g.nx || j >= g.ny) return null;
    const n = j * g.nx + i, hs = field.hs_cm[n], dir = field.dir_deg[n];
    if (hs === null || hs === undefined || hs < 20 || dir === null || dir === undefined) return null;
    return { hs, dir };
  }

  function spawn() {
    const b = bounds(), view = map.getBounds();
    if (!b) return null;
    const west = Math.max(b.west, view.getWest()), east = Math.min(b.east, view.getEast());
    const south = Math.max(b.south, view.getSouth()), north = Math.min(b.north, view.getNorth());
    if (!(east > west && north > south)) return null;
    for (let tries = 0; tries < 16; tries++) {
      const lon = west + Math.random() * (east - west);
      const lat = south + Math.random() * (north - south);
      const hit = sample(lon, lat);
      if (hit) return { lon, lat, hs: hit.hs, dir: hit.dir, age: 0, life: 100 + Math.random() * 100, trail: [[lon, lat]] };
    }
    return null;
  }

  function reset() {
    if (field.kind === "wave-diff") {
      particles = [];
      return;
    }
    const count = Math.min(2600, Math.max(700, Math.round((window.innerWidth * window.innerHeight) / 900)));
    particles = Array.from({ length: count }, spawn).filter(Boolean);
  }

  function step(dt) {
    const zoom = map.getZoom(), degree = 360 / (512 * Math.pow(2, zoom)), view = map.getBounds();
    for (let k = 0; k < particles.length; k++) {
      const p = particles[k], s = sample(p.lon, p.lat);
      p.age += dt;
      if (s) { p.hs = s.hs; p.dir = s.dir; }
      if (!s || p.age > p.life || p.lon < view.getWest() || p.lon > view.getEast() || p.lat < view.getSouth() || p.lat > view.getNorth()) {
        const fresh = spawn();
        if (fresh) particles[k] = fresh;
        continue;
      }
      const rad = ((s.dir + 180) * Math.PI) / 180;
      p.lon += Math.sin(rad) * degree * (1.4 + Math.min(2, s.hs / 150)) * dt;
      p.lat += Math.cos(rad) * degree * (1.4 + Math.min(2, s.hs / 150)) * dt;
      p.trail.push([p.lon, p.lat]);
      if (p.trail.length > TRAIL) p.trail.shift();
    }
  }

  function features() {
    const out = [];
    for (const p of particles) {
      if (p.trail.length < 2) continue;
      const weight = Math.max(0.2, Math.min(1, (p.hs || 0) / 250));
      out.push({ type: "Feature", properties: {}, geometry: { type: "LineString", coordinates: p.trail } });
      out.push({ type: "Feature", properties: { r: (p.dir + 180) % 360, s: 0.18 + 0.22 * weight },
        geometry: { type: "Point", coordinates: p.trail[p.trail.length - 1] } });
    }
    return { type: "FeatureCollection", features: out };
  }

  function update() {
    const source = map.getSource(SOURCE);
    if (source) source.setData(features());
  }

  function loop(now) {
    if (!running) return;
    const dt = Math.min(3, (now - last) / (1000 / 60) || 1);
    last = now;
    step(dt);
    frame++;
    if (frame % 2 === 0) update();
    raf = requestAnimationFrame(loop);
  }

  if (!map.getSource(SOURCE)) {
    map.addSource(SOURCE, { type: "geojson", data: { type: "FeatureCollection", features: [] } });
    const before = beforeLabels(map);
    map.addLayer({
      id: LINE_LAYER, type: "line", source: SOURCE,
      filter: ["==", ["geometry-type"], "LineString"],
      layout: { "line-cap": "round", "line-join": "round" },
      paint: { "line-color": "#f5fdff", "line-width": 1.3, "line-opacity": 0.62 },
    }, before);
    map.addLayer({
      id: ARROW_LAYER, type: "symbol", source: SOURCE,
      filter: ["==", ["geometry-type"], "Point"],
      layout: {
        "icon-image": "wave-arrow", "icon-rotate": ["get", "r"], "icon-size": ["get", "s"],
        "icon-allow-overlap": true, "icon-ignore-placement": true,
      },
      paint: { "icon-opacity": 0.8 },
    }, before);
    if (!map.hasImage("wave-arrow")) map.addImage("wave-arrow", arrowPixels());
  }

  reset();
  update();
  if (!still && field.kind !== "wave-diff") {
    running = true;
    raf = requestAnimationFrame(loop);
  }

  return {
    setField(next) {
      cancelAnimationFrame(raf);
      field = next;
      reset();
      update();
      if (!still && field.kind !== "wave-diff") {
        running = true;
        last = 0;
        raf = requestAnimationFrame(loop);
      }
    },
    remove() {
      running = false;
      cancelAnimationFrame(raf);
      if (map.getLayer(ARROW_LAYER)) map.removeLayer(ARROW_LAYER);
      if (map.getLayer(LINE_LAYER)) map.removeLayer(LINE_LAYER);
      if (map.getSource(SOURCE)) map.removeSource(SOURCE);
    },
  };
}
