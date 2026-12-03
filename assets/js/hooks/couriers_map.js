import maplibregl from "maplibre-gl";

const STYLE_URL = "https://tiles.openfreemap.org/styles/liberty";
const BLANK_IMAGE = { width: 1, height: 1, data: new Uint8Array(4) };
const OFFLINE_STYLE = {
  version: 8,
  sources: {},
  layers: [{ id: "background", type: "background", paint: { "background-color": "#e7edf4" } }],
};

function point(el, prefix) {
  const lat = parseFloat(el.dataset[`${prefix}Lat`]);
  const lng = parseFloat(el.dataset[`${prefix}Lng`]);
  return Number.isFinite(lat) && Number.isFinite(lng) ? [lng, lat] : null;
}

function label(name) {
  const el = document.createElement("div");
  el.className = "rounded-full bg-success px-2 py-0.5 text-xs font-bold text-success-content shadow";
  el.textContent = name;
  return el;
}

export const CouriersMap = {
  mounted() {
    this.only = this.el.dataset.courierId || null;
    this.markers = new Map();
    this.fitted = false;
    const branch = point(this.el, "from");
    const target = point(this.el, "to");
    this.fixed = [branch, target].filter(Boolean);

    try {
      this.map = new maplibregl.Map({
        container: this.el,
        style: OFFLINE_STYLE,
        center: target || branch || [37.62, 55.75],
        zoom: 13,
        attributionControl: false,
      });
    } catch {
      this.el.dataset.tiles = "unavailable";
      return;
    }

    this.loadBasemap();
    this.map.on("styleimagemissing", ({ id }) => this.map.addImage(id, BLANK_IMAGE));
    if (branch) new maplibregl.Marker({ color: "#6b7280" }).setLngLat(branch).addTo(this.map);
    if (target) new maplibregl.Marker({ color: "#2563eb" }).setLngLat(target).addTo(this.map);

    this.place(JSON.parse(this.el.dataset.positions || "[]"));
    this.handleEvent("courier_positions", ({ positions }) => this.place(positions));
  },

  async loadBasemap() {
    this.basemapRequest = new AbortController();
    const { signal } = this.basemapRequest;
    const timeout = setTimeout(() => this.basemapRequest.abort(), 5000);

    try {
      const response = await fetch(STYLE_URL, { signal });
      if (!response.ok) throw new Error("Basemap unavailable");
      const style = await response.json();
      if (signal.aborted) return;
      this.map.setStyle(style, { diff: false });
      this.map.on("error", () => { this.el.dataset.tiles = "unavailable"; });
    } catch {
      if (this.el.isConnected) this.el.dataset.tiles = "unavailable";
    } finally {
      clearTimeout(timeout);
    }
  },

  place(positions) {
    const shown = positions.filter((position) =>
      Number.isFinite(position.lat) && Number.isFinite(position.lng) &&
      (!this.only || position.id === this.only)
    );
    const ids = new Set(shown.map((p) => p.id));

    for (const [id, marker] of this.markers) {
      if (!ids.has(id)) {
        marker.remove();
        this.markers.delete(id);
      }
    }

    for (const p of shown) {
      const lngLat = [p.lng, p.lat];
      const marker = this.markers.get(p.id);
      if (marker) {
        marker.setLngLat(lngLat);
        continue;
      }
      const next = new maplibregl.Marker({ element: label(p.name) }).setLngLat(lngLat).addTo(this.map);
      this.markers.set(p.id, next);
    }

    if (!this.fitted) this.fit(shown.map((p) => [p.lng, p.lat]));
  },

  fit(points) {
    const all = [...this.fixed, ...points];
    if (all.length < 2) return;
    const bounds = all.reduce((b, p) => b.extend(p), new maplibregl.LngLatBounds(all[0], all[0]));
    this.map.fitBounds(bounds, { padding: 40, maxZoom: 16, duration: 0 });
    this.fitted = points.length > 0;
  },

  destroyed() {
    this.basemapRequest?.abort();
    this.map?.remove();
  },
};
