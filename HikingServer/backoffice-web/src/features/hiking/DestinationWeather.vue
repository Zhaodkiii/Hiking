<template>
  <section>
    <p>预报按已发布的目的地中心点查询。</p>
    <a-descriptions :column="1">
      <a-descriptions-item label="中心点">{{ destination.center_lat ?? '—' }}° 纬度 · {{ destination.center_lon ?? '—' }}° 经度</a-descriptions-item>
      <a-descriptions-item v-if="checkedAt" label="查询时间">{{ dateText(checkedAt) }}</a-descriptions-item>
    </a-descriptions>
    <a-alert v-if="unavailable" type="info" show-icon :message="unavailable" />
    <a-button v-else type="primary" :loading="loading" @click="load">查询七天预报</a-button>
    <a-alert v-if="error" class="weather-result" type="warning" show-icon :message="error" />
    <a-table v-if="days.length" class="weather-result" :data-source="days" :columns="columns" row-key="date" :pagination="false" :scroll="{ x: 340 }">
      <template #bodyCell="{ column, record }">
        <template v-if="column.key === 'temperature'">{{ record.low }}–{{ record.high }} ℃</template>
        <template v-if="column.key === 'condition'">{{ condition(record.code) }}</template>
      </template>
    </a-table>
  </section>
</template>

<script setup lang="ts">
import { computed, ref } from 'vue';
import http from '../../api/http';
import { dateText, type Destination } from './api';

type WeatherDay = { date: string; high: number; low: number; code: number; sunrise: string; sunset: string };
const props = defineProps<{ destination: Destination }>();
const days = ref<WeatherDay[]>([]);
const checkedAt = ref('');
const error = ref('');
const loading = ref(false);
const unavailable = computed(() => {
  if (props.destination.status !== 'published') return '目的地发布后可查询天气。';
  if (props.destination.center_lat == null || props.destination.center_lon == null) return '请先设置并发布目的地中心点。';
  return '';
});
const columns = [
  { title: '日期', dataIndex: 'date' }, { title: '天气', key: 'condition' }, { title: '气温', key: 'temperature' },
  { title: '日出', dataIndex: 'sunrise' }, { title: '日落', dataIndex: 'sunset' },
];
function condition(code: number) {
  if (code === 0) return '晴';
  if (code <= 3) return ['晴', '大部晴朗', '局部多云', '阴'][code];
  if (code <= 48) return '雾';
  if (code <= 67) return '雨';
  if (code <= 77) return '雪';
  if (code <= 82) return '阵雨';
  if (code <= 86) return '阵雪';
  return '雷雨';
}
async function load() {
  error.value = '';
  loading.value = true;
  try {
    days.value = await http.get<unknown, WeatherDay[]>('/api/v1/hiking/destinations/' + props.destination.id + '/forecast/');
    checkedAt.value = new Date().toISOString();
  } catch (cause) {
    const detail = (cause as Error).message;
    error.value = detail === 'FORECAST_DISABLED' ? '当前环境未启用天气服务。' : days.value.length ? '更新失败，继续显示上次查询结果。' : '暂时无法获取预报。';
  } finally { loading.value = false; }
}
</script>

<style scoped>
.weather-result { margin-top: 15px; }
</style>
