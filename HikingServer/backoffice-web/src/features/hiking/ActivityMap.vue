<template><div ref="canvas" class="track-map" aria-label="活动轨迹地图" /></template>
<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref } from 'vue';
import L from 'leaflet';
import 'leaflet/dist/leaflet.css';
const props = defineProps<{ segments: [number, number][][] }>();
const canvas = ref<HTMLElement>();
let map: L.Map | undefined;
let observer: ResizeObserver | undefined;
onMounted(() => {
  map = L.map(canvas.value!);
  L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', {
    attribution: '© OpenStreetMap contributors', maxZoom: 19
  }).addTo(map);
  const line = L.polyline(props.segments, { color: '#087858', weight: 4 }).addTo(map);
  const first = props.segments[0]?.[0];
  if (first) L.circleMarker(first, { radius: 5, color: '#087858' }).addTo(map).bindTooltip('起点');
  map.fitBounds(line.getBounds(), { padding: [18, 18], maxZoom: 16 });
  observer = new ResizeObserver(() => map?.invalidateSize());
  observer.observe(canvas.value!);
});
onBeforeUnmount(() => { observer?.disconnect(); map?.remove(); });
</script>
<style scoped>.track-map { height: 310px; border-radius: 12px; margin: 12px 0; }</style>
