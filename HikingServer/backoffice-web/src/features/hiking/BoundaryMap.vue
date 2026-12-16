<template>
  <div>
    <div ref="element" class="boundary-map" aria-label="目的地范围地图"></div>
    <div v-if="editable" class="drawing-tools">
      <a-button @click="start">{{ drawing ? '重新绘制' : '绘制范围' }}</a-button>
      <a-button :disabled="!points.length" @click="undo">撤销点</a-button>
      <a-button :disabled="points.length < 3" type="primary" @click="finish">闭合范围</a-button>
      <a-button @click="clear">清除范围</a-button>
      <span role="status">{{ drawing ? '点击地图或聚焦地图后按 Enter 添加中心点' : '拖动地图查看范围' }}</span>
    </div>
  </div>
</template>

<script setup lang="ts">
import L from 'leaflet';
import 'leaflet/dist/leaflet.css';
import { onActivated, onBeforeUnmount, onMounted, ref, watch } from 'vue';
import type { DestinationProfile } from './api';

type Geometry = DestinationProfile['geometry'] | GeoJSON.MultiLineString | GeoJSON.LineString;
const props = defineProps<{ geometry: Geometry; comparison?: Geometry; lat?: number | null; lon?: number | null; editable?: boolean }>();
const emit = defineEmits<{ change: [geometry: DestinationProfile['geometry']] }>();
const element = ref<HTMLElement>();
const drawing = ref(false);
const points = ref<L.LatLng[]>([]);
let map: L.Map | undefined;
let layers: L.LayerGroup | undefined;
let resize: ResizeObserver | undefined;

function render(fit = false) {
  if (!map || !layers) return;
  layers.clearLayers();
  const bounds = L.latLngBounds([]);
  for (const [shape, color] of [[props.comparison, '#ad6739'], [props.geometry, '#157455']] as const) {
    if (!shape) continue;
    const outline = L.geoJSON(shape, { style: { color, weight: 3, fillOpacity: .17 } }).addTo(layers);
    if (outline.getBounds().isValid()) bounds.extend(outline.getBounds());
  }
  if (props.lat != null && props.lon != null) L.circleMarker([props.lat, props.lon], { radius: 6 }).addTo(layers);
  if (drawing.value && points.value.length) {
    L.polyline(points.value, { color: '#157455', dashArray: '5, 6' }).addTo(layers);
    points.value.forEach((point) => L.circleMarker(point, { radius: 4, color: '#157455' }).addTo(layers!));
  }
  if (fit && bounds.isValid()) map.fitBounds(bounds, { maxZoom: 15, padding: [20, 20] });
  else if (fit && props.lat != null && props.lon != null) map.setView([props.lat, props.lon], 13);
}

function add(point: L.LatLng) {
  if (!drawing.value) return;
  points.value.push(point.wrap());
  render();
}
function start() { drawing.value = true; points.value = []; render(); }
function undo() { points.value.pop(); render(); }
function clear() { drawing.value = false; points.value = []; emit('change', null); }
function finish() {
  if (points.value.length < 3) return;
  const ring = points.value.map((point) => [Number(point.lng.toFixed(7)), Number(point.lat.toFixed(7))]);
  ring.push([...ring[0]!]);
  emit('change', { type: 'Polygon', coordinates: [ring] });
  drawing.value = false;
  points.value = [];
}

onMounted(() => {
  if (!element.value) return;
  map = L.map(element.value, { scrollWheelZoom: false, worldCopyJump: true }).setView([30.5, 110], 5);
  L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
    maxZoom: 19, attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>',
  }).addTo(map);
  layers = L.layerGroup().addTo(map);
  map.on('click', (event: L.LeafletMouseEvent) => add(event.latlng));
  map.on('keypress', (event: L.LeafletKeyboardEvent) => {
    if (event.originalEvent.key === 'Enter' && map) add(map.getCenter());
  });
  resize = new ResizeObserver(() => map?.invalidateSize());
  resize.observe(element.value);
  render(true);
});
onActivated(() => map?.invalidateSize());
onBeforeUnmount(() => { resize?.disconnect(); map?.remove(); });
watch(() => [props.geometry, props.comparison, props.lat, props.lon], () => render(!drawing.value));
</script>

<style scoped>
.boundary-map { height: clamp(300px, 48vh, 560px); background: #e8ede5; isolation: isolate; border: 1px solid var(--hiking-line); border-radius: 12px; }
.drawing-tools { display: flex; flex-wrap: wrap; align-items: center; gap: 8px; margin-top: 12px; }
.drawing-tools span { color: var(--hiking-muted); font-size: 13px; }
</style>
