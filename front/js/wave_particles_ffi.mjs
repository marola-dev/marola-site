// Why this file exists: MapLibre draws the forecast image, but the travel needs a moving overlay
// Elm cannot own. This canvas sits over the map, samples the same grid and draws short white
// trails along the wave's travel; reduced motion keeps one still frame (MIP-0093 §5.3).
const TRAIL = 14;
const COUNT = 900;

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
    const g = field.grid;
    if (!g || g.type !== "structured") return null;
    for (let tries = 0; tries < 12; tries++) {
      const lon = g.lon0 - g.dx / 2 + Math.random() * g.nx * g.dx;
      const lat = g.lat0 - g.dy / 2 + Math.random() * g.ny * g.dy;
      if (sample(lon, lat)) return { lon, lat, age: 0, life: 120 + Math.random() * 120, trail: [[lon, lat]] };
    }
    return null;
  }

  function reset() {
    particles = Array.from({ length: COUNT }, spawn).filter(Boolean);
  }

  function step(dt) {
    const zoom = map.getZoom(), degree = 360 / (512 * Math.pow(2, zoom));
    for (let k = 0; k < particles.length; k++) {
      const p = particles[k], s = sample(p.lon, p.lat);
      p.age += dt;
      if (!s || p.age > p.life) {
        const fresh = spawn();
        if (fresh) particles[k] = fresh;
        continue;
      }
      const rad = ((s.dir + 180) * Math.PI) / 180;
      p.lon += Math.sin(rad) * degree * 1.1 * dt;
      p.lat += Math.cos(rad) * degree * 1.1 * dt;
      p.trail.push([p.lon, p.lat]);
      if (p.trail.length > TRAIL) p.trail.shift();
    }
  }

  function draw() {
    ctx.clearRect(0, 0, canvas.width, canvas.height);
    ctx.lineWidth = 1.1;
    ctx.lineCap = "round";
    for (const p of particles) {
      if (p.trail.length < 2) continue;
      const points = p.trail.map(([lon, lat]) => map.project([lon, lat]));
      for (let i = 1; i < points.length; i++) {
        const fade = (i / points.length) * 0.6;
        ctx.strokeStyle = `rgba(235, 249, 255, ${fade})`;
        ctx.beginPath();
        ctx.moveTo(points[i - 1].x, points[i - 1].y);
        ctx.lineTo(points[i].x, points[i].y);
        ctx.stroke();
      }
      const head = points[points.length - 1];
      ctx.fillStyle = "rgba(245, 253, 255, 0.85)";
      ctx.beginPath();
      ctx.arc(head.x, head.y, 0.8, 0, Math.PI * 2);
      ctx.fill();
    }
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
