// Wind traces the flow with tapered streamlines. Waves use short crests across the direction
// of travel. Both share map-projected advection and batched Canvas 2D strokes (ADR 0007).
export const reducedMotion = () => !!(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);

// The backing scale of a canvas that covers the map: the device's pixel ratio, capped so the upload stays small.
export const pixelRatio = (width, height) => Math.min(window.devicePixelRatio || 1, 2, Math.sqrt(2400000 / Math.max(1, width * height)));

function sizeCanvas(canvas, ctx, width, height, ratio) {
  if (canvas.width === Math.round(width * ratio) && canvas.height === Math.round(height * ratio)) return false;
  canvas.width = Math.round(width * ratio);
  canvas.height = Math.round(height * ratio);
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  return true;
}

function shiftCanvas(ctx, canvas, w, h, dx, dy) {
  if (!w || (!dx && !dy)) return;
  ctx.globalCompositeOperation = "copy";
  ctx.drawImage(canvas, 0, 0, canvas.width, canvas.height, dx, dy, w, h);
  ctx.globalCompositeOperation = "source-over";
}

const BANDS = [
  { width: 0.65, alpha: 0.08 }, { width: 0.78, alpha: 0.16 }, { width: 0.90, alpha: 0.27 }, { width: 1.02, alpha: 0.40 },
  { width: 1.15, alpha: 0.54 }, { width: 1.30, alpha: 0.69 }, { width: 1.46, alpha: 0.84 }, { width: 1.68, alpha: 0.98 },
];

export function createTrails(style) {
  const canvas = document.createElement("canvas"), ctx = canvas.getContext("2d"), bands = BANDS.map(() => []);
  const crest = style.crest;
  let w = 0, h = 0;
  return {
    canvas,
    size(width, height, ratio) {
      const resized = sizeCanvas(canvas, ctx, width, height, ratio);
      if (!resized && w === width && h === height) return false;
      w = width; h = height;
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.lineCap = ctx.lineJoin = "round";
      return true;
    },
    begin() {
      ctx.clearRect(0, 0, w, h);
      for (const b of bands) b.length = 0;
    },
    addPath(pts, gain, speed) {
      const m = pts.length - 1;
      if (m < 1 || gain <= 0.04) return;
      if (crest) {
        const [x, y] = pts[m], [prevX, prevY] = pts[m - 1];
        const dx = x - prevX, dy = y - prevY, distance = Math.hypot(dx, dy);
        if (distance < 0.001) return;
        const half = 3.5 + 5 * speed;
        const sideX = -dy * half / distance, sideY = dx * half / distance;
        // The middle leads the tips, making the direction legible even in a still frame.
        const backX = dx * half * 0.28 / distance, backY = dy * half * 0.28 / distance;
        bands[Math.min(BANDS.length - 1, Math.floor(gain * BANDS.length))].push(
          x - sideX - backX, y - sideY - backY, x + backX, y + backY, x + sideX - backX, y + sideY - backY,
        );
        return;
      }
      const elapsed = pts[m][2] - pts[0][2];
      if (elapsed <= 0) return;
      for (let i = 0; i < m; i++) {
        const level = gain * Math.pow((pts[i + 1][2] - pts[0][2]) / elapsed, 1.2);
        if (level <= 0.04) continue;
        bands[Math.min(BANDS.length - 1, Math.floor(level * BANDS.length))].push(pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1]);
      }
    },
    stroke(alpha) {
      for (let b = 0; b < BANDS.length; b++) {
        const q = bands[b];
        if (!q.length) continue;
        ctx.strokeStyle = b >= 6 ? (style.headColor || "#ffffff") : (style.color || "#ffffff");
        ctx.lineWidth = style.width * (crest ? 1 : BANDS[b].width);
        ctx.globalAlpha = alpha * style.alpha * BANDS[b].alpha;
        ctx.beginPath();
        const stride = crest ? 6 : 4;
        for (let i = 0; i < q.length; i += stride) {
          ctx.moveTo(q[i], q[i + 1]);
          if (crest) ctx.quadraticCurveTo(q[i + 2], q[i + 3], q[i + 4], q[i + 5]);
          else ctx.lineTo(q[i + 2], q[i + 3]);
        }
        ctx.stroke();
      }
      ctx.globalAlpha = 1;
    },
    clear() { ctx.clearRect(0, 0, w, h); },
    shift: (dx, dy) => shiftCanvas(ctx, canvas, w, h, dx, dy),
  };
}

// Water the open sea does not reach: a model cell that covers a lake or a river mouth is not a forecast for it.
const INLAND = ["river", "stream", "canal", "ditch", "drain", "lake", "pond", "reservoir", "wetland"];

function screenPaths(map, feature) {
  const polygons = feature.geometry.type === "Polygon" ? [feature.geometry.coordinates] : feature.geometry.coordinates;
  return polygons.map((rings) => {
    const path = new Path2D();
    rings.forEach((ring) => ring.forEach(([lng, lat], i) => {
      const p = map.project([lng, lat]);
      if (i) path.lineTo(p.x, p.y); else path.moveTo(p.x, p.y);
    }));
    path.closePath();
    return path;
  });
}

/** The sea as the base map draws it: its water polygons, minus its land polygons, painted white in
 * screen pixels and kept as paths, so a particle can ask whether a point is on water. */
export function createSeaMask(map, waterLayer, landLayer) {
  const canvas = document.createElement("canvas"), ctx = canvas.getContext("2d");
  let w = 0, h = 0, scale = 1, water = [], land = [], ox = 0, oy = 0, at = -1e9;
  const api = {
    canvas, stale: true, changed: true,
    size(width, height, ratio) {
      if (!sizeCanvas(canvas, ctx, width, height, ratio)) return false;
      w = width; h = height; scale = ratio;
      return (api.stale = api.changed = true);
    },
    shift(dx, dy) { shiftCanvas(ctx, canvas, w, h, dx, dy); ox += dx; oy += dy; api.changed = true; },
    refresh(now) {
      if (!api.stale || now - at < 120) return;
      at = now; api.stale = false; api.changed = true; ox = oy = 0;
      const on = (layer) => (map.getLayer(layer) ? map.queryRenderedFeatures({ layers: [layer] }) : []);
      water = on(waterLayer)
        .filter((f) => !INLAND.includes(f.properties.kind) && !INLAND.includes(f.properties.kind_detail))
        .flatMap((f) => screenPaths(map, f));
      land = on(landLayer).flatMap((f) => screenPaths(map, f));
      ctx.clearRect(0, 0, w, h);
      ctx.fillStyle = "#fff";
      for (const path of water) ctx.fill(path, "evenodd");
      ctx.globalCompositeOperation = "destination-out";
      for (const path of land) ctx.fill(path, "evenodd");
      ctx.globalCompositeOperation = "source-over";
      return true;
    },
    water(x, y) {
      const x1 = (x - ox) * scale, y1 = (y - oy) * scale;
      return water.some((p) => ctx.isPointInPath(p, x1, y1, "evenodd")) && !land.some((p) => ctx.isPointInPath(p, x1, y1, "evenodd"));
    },
  };
  return api;
}

/** Particles move on the ground with midpoint integration and keep a ring of screen points. When a
 * particle reaches a shore or the edge of the field, its mark fades out in place, so nothing pops or teleports. */
export function createParticles(map, trails, o) {
  let P = [], spawnBounds, kx;
  const canvas = () => map.getCanvas();
  const bounds = () => {
    const b = map.getBounds(), box = o.box ? o.box() : null;
    return [
      box ? Math.max(b.getWest(), box[0]) : b.getWest(),
      box ? Math.max(b.getSouth(), box[1]) : b.getSouth(),
      box ? Math.min(b.getEast(), box[2]) : b.getEast(),
      box ? Math.min(b.getNorth(), box[3]) : b.getNorth(),
    ];
  };
  function advance(p, dt, kx) {
    const h0 = o.sample(p.lon, p.lat);
    if (!h0) return false;
    const v0 = o.px * (0.38 + 0.62 * h0.speed) * dt, c0 = Math.cos((p.lat * Math.PI) / 180);
    const h1 = o.sample(p.lon + (h0.east * v0 * 0.5) / kx, p.lat + (h0.north * v0 * c0 * 0.5) / kx) || h0;
    const v1 = o.px * (0.38 + 0.62 * h1.speed) * dt;
    const lon1 = p.lon + (h1.east * v1) / kx, lat1 = p.lat + (h1.north * v1 * c0) / kx, q = map.project([lon1, lat1]);
    if (o.water && !o.water(q.x, q.y)) return false;
    p.lon = lon1; p.lat = lat1; p.speed = h1.speed;
    p.weight = h1.weight ?? 1;
    p.time += dt;
    p.pts.push([q.x, q.y, p.time]);
    while (p.pts.length > 2 && p.pts[1][2] <= p.time - o.trail) p.pts.shift();
    return true;
  }
  function spawn(b, kx, warm) {
    if (!(b[2] > b[0] && b[3] > b[1])) return null;
    for (let tries = 0; tries < 18; tries++) {
      const lon = b[0] + Math.random() * (b[2] - b[0]), lat = b[1] + Math.random() * (b[3] - b[1]), hit = o.sample(lon, lat);
      if (!hit || (hit.weight !== undefined && Math.random() > hit.weight)) continue;
      const q = map.project([lon, lat]);
      if (o.water && !o.water(q.x, q.y)) continue;
      const life = o.life[0] + Math.random() * (o.life[1] - o.life[0]);
      const p = { lon, lat, age: 0, time: 0, life, speed: hit.speed, weight: hit.weight ?? 1, dying: 0, pts: [[q.x, q.y, 0]] };
      const pre = warm ? Math.ceil(o.trail) : 1;
      for (let s = 0; s < pre; s++) if (!advance(p, 1, kx)) break;
      if (p.pts.length >= 2) return p;
    }
    return null;
  }
  return {
    reset() {
      const c = canvas();
      spawnBounds = bounds();
      kx = (512 * Math.pow(2, map.getZoom())) / 360;
      const n = Math.min(o.max || 900, Math.max(48, Math.round((c.clientWidth * c.clientHeight) / o.density)));
      P = Array.from({ length: n }, () => { const p = spawn(spawnBounds, kx, true); if (p) p.age = Math.random() * p.life; return p; });
    },
    shift(dx, dy) {
      spawnBounds = bounds();
      for (const p of P) if (p) for (const q of p.pts) { q[0] += dx; q[1] += dy; }
    },
    step(dt, alpha) {
      const c = canvas();
      trails.begin();
      for (let i = 0; i < P.length; i++) {
        let p = P[i];
        if (p) {
          p.age += dt;
          if (p.dying) p.dying += dt;
        }
        const head = p && p.pts[p.pts.length - 1];
        const out = !head || head[0] < -40 || head[0] > c.clientWidth + 40 || head[1] < -40 || head[1] > c.clientHeight + 40;
        if (!p || p.age >= p.life || out || p.dying >= 10) {
          P[i] = p = spawn(spawnBounds, kx, false);
          if (!p) continue;
        } else if (p.dying || !advance(p, dt, kx)) {
          p.dying ||= dt;
        }
        const env = Math.sin(Math.PI * Math.max(0, Math.min(1, p.age / p.life)));
        trails.addPath(p.pts, env * (1 - p.dying / 10) * p.weight * (0.72 + 0.28 * p.speed), p.speed);
      }
      trails.stroke(alpha);
    },
  };
}

/** The map moved: a pan carries the trails and the mask along, so they stay on their coast; a zoom,
 * a turn or a tilt starts them over. New tiles make the mask stale. Returns the unsubscription. */
export function followView(map, parts) {
  const view = () => [map.getZoom(), map.getBearing(), map.getPitch()];
  let center = map.getCenter(), previous = view();
  const onMove = () => {
    const p = parts(), current = view(), next = map.getCenter();
    if (current[2] === 0 && current.every((v, i) => v === previous[i])) {
      const oldPoint = map.project(center), newPoint = map.project(next);
      for (const q of [p.trails, p.mask, p.particles]) if (q) q.shift(oldPoint.x - newPoint.x, oldPoint.y - newPoint.y);
    } else {
      p.trails.clear();
      p.reset();
    }
    center = next;
    previous = current;
    if (p.mask) p.mask.stale = true;
  };
  const onTiles = () => { if (parts().mask) parts().mask.stale = true; };
  map.on("move", onMove); map.on("idle", onTiles); map.on("sourcedata", onTiles);
  return () => { map.off("move", onMove); map.off("idle", onTiles); map.off("sourcedata", onTiles); };
}
