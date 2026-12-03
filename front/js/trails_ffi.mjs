// Why this file exists: the wind and the wave travel are one animation, the one every forecast map
// runs: short-lived particles whose trails the browser fades frame by frame. MapLibre has no trail
// layer, so the trails live in a canvas that overlay_ffi.mjs draws under the labels, and the wave
// layer cuts them to the base map's water. Canvas 2D has no Elm binding (ADR 0007).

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

// A canvas drawn over itself at an offset: what a pan does to pixels that belong to the map.
function shiftCanvas(ctx, canvas, w, h, dx, dy) {
  if (!w || (!dx && !dy)) return;
  ctx.globalCompositeOperation = "copy";
  ctx.drawImage(canvas, 0, 0, canvas.width, canvas.height, dx, dy, w, h);
  ctx.globalCompositeOperation = "source-over";
}

/** The trail canvas: each frame fades what is there, then takes new segments, batched by stroke. */
export function createTrails(style) {
  const canvas = document.createElement("canvas"), ctx = canvas.getContext("2d");
  const queued = style.widths.map(() => []);
  let w = 0, h = 0;
  return {
    canvas,
    size(width, height, ratio) {
      if (!sizeCanvas(canvas, ctx, width, height, ratio)) return false;
      w = width; h = height;
      ctx.lineCap = "round";
      ctx.strokeStyle = "#fff";
      return true;
    },
    begin(fade) {
      ctx.globalCompositeOperation = "destination-in";
      ctx.fillStyle = "rgba(0,0,0," + fade + ")";
      ctx.fillRect(0, 0, w, h);
      ctx.globalCompositeOperation = "source-over";
    },
    add(bucket, x0, y0, x1, y1) { queued[bucket].push(x0, y0, x1, y1); },
    stroke(alpha) {
      for (let b = 0; b < queued.length; b++) {
        const q = queued[b];
        if (!q.length) continue;
        ctx.lineWidth = style.widths[b];
        ctx.globalAlpha = alpha * style.alphas[b];
        ctx.beginPath();
        for (let i = 0; i < q.length; i += 4) { ctx.moveTo(q[i], q[i + 1]); ctx.lineTo(q[i + 2], q[i + 3]); }
        ctx.stroke();
        q.length = 0;
      }
      ctx.globalAlpha = 1;
    },
    clear() { ctx.clearRect(0, 0, w, h); },
    shift: (dx, dy) => shiftCanvas(ctx, canvas, w, h, dx, dy),
  };
}

// Water the open sea does not reach: a model cell that covers a lake or a river mouth is not a forecast for it.
const INLAND = ["river", "stream", "canal", "ditch", "drain", "lake", "pond", "reservoir", "wetland"];

// A polygon feature as Path2D rings in screen pixels, one path per polygon of the feature.
function screenPaths(map, feature) {
  const out = [];
  const polygons = feature.geometry.type === "Polygon" ? [feature.geometry.coordinates] : feature.geometry.coordinates;
  for (const rings of polygons) {
    const path = new Path2D();
    rings.forEach((ring) => ring.forEach(([lng, lat], i) => {
      const p = map.project([lng, lat]);
      if (i) path.lineTo(p.x, p.y); else path.moveTo(p.x, p.y);
    }));
    path.closePath();
    out.push(path);
  }
  return out;
}

/** The sea as the base map draws it: its water polygons, minus its land polygons, painted white in
 * screen pixels and kept as paths, so a particle can ask whether a point is on water. The ocean
 * polygon alone is not enough: the small islands are separate land polygons, and a trail that
 * crossed one would read as a wave going under the island. `stale` says the view moved, `changed`
 * that the canvas differs from its texture. */
export function createSeaMask(map, waterLayer, landLayer) {
  const canvas = document.createElement("canvas"), ctx = canvas.getContext("2d");
  let w = 0, h = 0, scale = 1, water = [], land = [], ox = 0, oy = 0, at = -1e9;
  const api = {
    canvas,
    stale: true,
    changed: true,
    size(width, height, ratio) {
      if (!sizeCanvas(canvas, ctx, width, height, ratio)) return false;
      w = width; h = height; scale = ratio;
      api.stale = api.changed = true;
      return true;
    },
    shift(dx, dy) { shiftCanvas(ctx, canvas, w, h, dx, dy); ox += dx; oy += dy; api.changed = true; },
    refresh(now) {
      if (!api.stale || now - at < 120) return;
      at = now; api.stale = false; api.changed = true;
      ox = oy = 0;
      const on = (layer) => (map.getLayer(layer) ? map.queryRenderedFeatures({ layers: [layer] }) : []);
      water = on(waterLayer)
        .filter((f) => !INLAND.includes(f.properties.kind) && !INLAND.includes(f.properties.kind_detail))
        .flatMap((f) => screenPaths(map, f));
      land = on(landLayer).flatMap((f) => screenPaths(map, f));
      ctx.clearRect(0, 0, w, h);
      ctx.fillStyle = "#fff";
      for (const path of water) ctx.fill(path, "evenodd");
      // A land polygon never reaches past its own coast, so this only takes the islands back out.
      ctx.globalCompositeOperation = "destination-out";
      for (const path of land) ctx.fill(path, "evenodd");
      ctx.globalCompositeOperation = "source-over";
    },
    // isPointInPath takes canvas pixels while it transforms the path: the point is scaled back.
    water(x, y) {
      const x1 = (x - ox) * scale, y1 = (y - oy) * scale;
      if (!water.some((path) => ctx.isPointInPath(path, x1, y1, "evenodd"))) return false;
      return !land.some((path) => ctx.isPointInPath(path, x1, y1, "evenodd"));
    },
  };
  return api;
}

/** Particles move on the ground and are drawn in screen pixels, so the animation reads the same at
 * every zoom. `sample` gives the direction of travel (east, north), the speed as a share of 1 and
 * the stroke bucket, or null where nothing travels; `water` (optional) says where one may start. */
export function createParticles(map, trails, o) {
  let P = [];
  const canvas = () => map.getCanvas();
  const bounds = () => { const b = map.getBounds(); return [b.getWest(), b.getSouth(), b.getEast(), b.getNorth()]; };
  function spawn(b) {
    for (let tries = 0; tries < 14; tries++) {
      const lon = b[0] + Math.random() * (b[2] - b[0]), lat = b[1] + Math.random() * (b[3] - b[1]);
      const hit = o.sample(lon, lat);
      if (!hit) continue;
      const p = map.project([lon, lat]);
      if (o.water && !o.water(p.x, p.y)) continue;
      return { lon, lat, x: p.x, y: p.y, age: 0, life: o.life[0] + Math.random() * (o.life[1] - o.life[0]), hit };
    }
    return null;
  }
  return {
    reset() {
      const b = bounds(), n = Math.round((canvas().clientWidth * canvas().clientHeight) / o.density);
      P = Array.from({ length: n }, () => spawn(b));
      for (const p of P) if (p) p.age = Math.random() * p.life;
    },
    shift(dx, dy) { for (const p of P) if (p) { p.x += dx; p.y += dy; } },
    // A zoom, a turn or a tilt moves every particle on screen: each trail restarts where its particle is now.
    reproject() { for (const p of P) if (p) { const q = map.project([p.lon, p.lat]); p.x = q.x; p.y = q.y; } },
    step(dt, fade, alpha) {
      const b = bounds(), c = canvas(), kx = (512 * Math.pow(2, map.getZoom())) / 360;
      trails.begin(fade);
      for (let i = 0; i < P.length; i++) {
        let p = P[i];
        let hit = p && o.sample(p.lon, p.lat);
        if (p) p.age += dt;
        if (!hit || p.age > p.life || p.x < -40 || p.x > c.clientWidth + 40 || p.y < -40 || p.y > c.clientHeight + 40) {
          P[i] = p = spawn(b);
          if (!p) continue;
          hit = p.hit;
        }
        const v = o.px * (0.3 + 0.7 * hit.speed) * dt;
        p.lon += (hit.east * v) / kx;
        p.lat += (hit.north * v * Math.cos((p.lat * Math.PI) / 180)) / kx;
        const q = map.project([p.lon, p.lat]);
        trails.add(hit.bucket, p.x, p.y, q.x, q.y);
        p.x = q.x; p.y = q.y;
      }
      trails.stroke(alpha);
    },
  };
}

/** The map moved: a pan carries the trails and the mask along, so they stay on their coast; a zoom,
 * a turn or a tilt starts them over. New tiles make the mask stale. Returns the unsubscription. */
export function followView(map, parts) {
  let anchor = null;
  const onMove = () => {
    const p = parts(), c = map.project(map.getCenter()), view = [map.getZoom(), map.getBearing(), map.getPitch()];
    if (anchor && view.every((v, i) => v === anchor.view[i])) {
      const dx = c.x - anchor.x, dy = c.y - anchor.y;
      for (const q of [p.trails, p.mask, p.particles]) if (q) q.shift(dx, dy);
    } else {
      p.trails.clear();
      if (p.particles) p.particles.reproject();
      p.reset();
    }
    anchor = { x: c.x, y: c.y, view };
    if (p.mask) p.mask.stale = true;
  };
  const onTiles = () => { if (parts().mask) parts().mask.stale = true; };
  map.on("move", onMove);
  map.on("idle", onTiles);
  map.on("sourcedata", onTiles);
  return () => { map.off("move", onMove); map.off("idle", onTiles); map.off("sourcedata", onTiles); };
}
