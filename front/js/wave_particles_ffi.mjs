// Why this file exists: MapLibre draws the forecast image, but the travel needs a moving overlay
// Elm cannot own. This canvas sits over the map, samples the same grid and draws short white
// trails along the wave's travel; reduced motion keeps one still frame (MIP-0093 §5.3).
const TRAIL = 14;


export function createWaveParticles(map, field) {
  const canvas = document.createElement("canvas");
  canvas.className = "wave-particles";
  map.getContainer().appendChild(canvas);
  const ctx = canvas.getContext("2d");
  const still = !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);
  let particles = [];
  let running = true;
  let raf = 0;
  let last = 0;

  function resize() {
    const source = map.getCanvas();
    const w = source.clientWidth, h = source.clientHeight, dpr = window.devicePixelRatio || 1;
    canvas.width = Math.max(1, Math.round(w * dpr));
    canvas.height = Math.max(1, Math.round(h * dpr));
    canvas.style.width = w + "px";
    canvas.style.height = h + "px";
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  }

  function sample(lon, lat) {
    const g = field.grid;
    if (!g || g.type !== "structured") return null;
    const i = Math.round((lon - g.lon0) / g.dx), j = Math.round((lat - g.lat0) / g.dy);
    if (i < 0 || j < 0 || i >= g.nx || j >= g.ny) return null;
    const n = j * g.nx + i, hs = field.hs_cm[n], dir = field.dir_deg[n];
    if (hs === null || hs === undefined || hs < 20 || dir === null || dir === undefined) return null;
    return { hs, dir };
  }

  function spawn() {
    const g = field.grid, b = map.getBounds();
    if (!g || g.type !== "structured") return null;
    const west = Math.max(g.lon0 - g.dx / 2, b.getWest());
    const east = Math.min(g.lon0 + (g.nx - 0.5) * g.dx, b.getEast());
    const south = Math.max(g.lat0 - g.dy / 2, b.getSouth());
    const north = Math.min(g.lat0 + (g.ny - 0.5) * g.dy, b.getNorth());
    if (!(east > west && north > south)) return null;
    for (let tries = 0; tries < 16; tries++) {
      const lon = west + Math.random() * (east - west);
      const lat = south + Math.random() * (north - south);
      const hit = sample(lon, lat);
      if (hit) return { lon, lat, hs: hit.hs, age: 0, life: 110 + Math.random() * 110, trail: [[lon, lat]] };
    }
    return null;
  }

  function reset() {
    const c = map.getCanvas();
    const count = Math.min(3200, Math.max(800, Math.round((c.clientWidth * c.clientHeight) / 380)));
    particles = Array.from({ length: count }, spawn).filter(Boolean);
  }

  function step(dt) {
    const zoom = map.getZoom(), degree = 360 / (512 * Math.pow(2, zoom)), b = map.getBounds();
    for (let k = 0; k < particles.length; k++) {
      const p = particles[k], s = sample(p.lon, p.lat);
      p.age += dt;
      if (s) p.hs = s.hs;
      if (!s || p.age > p.life || p.lon < b.getWest() || p.lon > b.getEast() || p.lat < b.getSouth() || p.lat > b.getNorth()) {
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

  function draw() {
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.lineCap = "round";
    ctx.lineJoin = "round";
    ctx.strokeStyle = "rgb(245, 253, 255)";
    ctx.fillStyle = "rgb(245, 253, 255)";
    for (const p of particles) {
      if (p.trail.length < 2) continue;
      const weight = Math.max(0.2, Math.min(1, (p.hs || 0) / 250));
      const points = p.trail.map(([lon, lat]) => map.project([lon, lat]));
      const head = points[points.length - 1], prev = points[points.length - 2];
      ctx.globalAlpha = 0.4 + 0.3 * weight;
      ctx.lineWidth = 0.8 + 0.8 * weight;
      ctx.beginPath();
      ctx.moveTo(points[0].x, points[0].y);
      for (let i = 1; i < points.length; i++) ctx.lineTo(points[i].x, points[i].y);
      ctx.stroke();
      const dx = head.x - prev.x, dy = head.y - prev.y, length = Math.hypot(dx, dy) || 1;
      const ux = dx / length, uy = dy / length, size = 2.5 + 3.5 * weight;
      ctx.beginPath();
      ctx.moveTo(head.x, head.y);
      ctx.lineTo(head.x - ux * size - uy * size * 0.55, head.y - uy * size + ux * size * 0.55);
      ctx.lineTo(head.x - ux * size + uy * size * 0.55, head.y - uy * size - ux * size * 0.55);
      ctx.closePath();
      ctx.fill();
    }
    ctx.globalAlpha = 1;
  }

  function loop(now) {
    if (!running) return;
    const dt = Math.min(3, (now - last) / (1000 / 60) || 1);
    last = now;
    step(dt);
    draw();
    raf = requestAnimationFrame(loop);
  }

  resize();
  map.on("resize", resize);
  reset();
  if (still) {
    for (let i = 0; i < 24; i++) step(1);
    draw();
  } else {
    raf = requestAnimationFrame(loop);
  }

  return {
    setField(next) {
      field = next;
      reset();
      if (still) draw();
    },
    remove() {
      running = false;
      cancelAnimationFrame(raf);
      map.off("resize", resize);
      canvas.remove();
    },
  };
}
