// Why this file exists: the named waterways' source, its three line layers and the hover popup. It
// sits apart from maplibre_ffi.mjs, which keeps a line budget for what Elm cannot do (ADR 0007),
// and it never hides them: the river is drawn in every view (ADR 0009).
export function createWaterways(map, lib, build) {
  let popup = null;
  const layers = () => {
    const round = { "line-cap": "round", "line-join": "round" };
    return [
      { id: "waterways-casing", layout: round, paint: { "line-color": ["get", "casing"], "line-width": 5, "line-opacity": 0.5 } },
      { id: "waterways-line", layout: round, paint: { "line-color": ["get", "color"], "line-width": 2.5 } },
      { id: "waterways-hit", layout: round, paint: { "line-color": "#000000", "line-opacity": 0, "line-width": 14 } },
    ];
  };
  const hover = (e) => {
    const f = e.features && e.features[0];
    if (!f) return;
    if (!popup) popup = new lib.Popup({ closeButton: false, closeOnClick: false, offset: 8 });
    popup.setLngLat(e.lngLat).setDOMContent(build(JSON.parse(f.properties.tip))).addTo(map);
    map.getCanvas().style.cursor = "pointer";
  };
  const leave = () => {
    if (popup) popup.remove();
    popup = null;
    map.getCanvas().style.cursor = "";
  };
  return (data) => {
    if (map.getSource("waterways")) return map.getSource("waterways").setData(data);
    map.addSource("waterways", { type: "geojson", data, promoteId: "id" });
    // Under the trails when they are already drawn, else on top of the style: either way the trails end up above.
    const before = map.getLayer("trails-line") ? "trails-line" : undefined;
    for (const l of layers()) map.addLayer({ ...l, type: "line", source: "waterways" }, before);
    map.on("mousemove", "waterways-hit", hover);
    map.on("mouseleave", "waterways-hit", leave);
  };
}
