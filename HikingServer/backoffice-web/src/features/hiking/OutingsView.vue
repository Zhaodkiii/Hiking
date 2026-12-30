<template>
  <PageHeading title="同行管理" description="查看同行日历、公开出发计划和本地队伍。" />
  <a-card>
    <a-tabs v-model:active-key="tab" @change="loadTab">
      <a-tab-pane key="calendar" tab="同行日历">
        <div class="controls">
          <a-select v-model:value="place" aria-label="目的地" placeholder="选择目的地" show-search :filter-option="false" :options="places" @search="findPlaces" @change="loadCalendar" />
          <input v-model="day" aria-label="统计起始日期" type="date" @change="loadCalendar">
          <a-radio-group v-model:value="duration" aria-label="显示范围" @change="loadCalendar">
            <a-radio-button :value="7">七天</a-radio-button><a-radio-button :value="30">三十天</a-radio-button>
          </a-radio-group>
        </div>
        <a-alert v-if="calendarError" show-icon type="error" :message="calendarError" />
        <a-spin :spinning="loading">
          <div v-if="place && days.length" class="calendar-grid">
            <button v-for="cell in days" :key="cell.day" class="day" type="button" @click="showDay(cell.day)" :aria-label="cell.day + ' ' + cell.count + ' 人'">
              <strong>{{ cell.day.slice(5) }}</strong>
              <span>{{ cell.count }} 人</span>
              <small>{{ cell.singles }} 公开登记 · {{ cell.teams }} 公开队伍</small>
            </button>
          </div>
          <a-empty v-else description="选择目的地后查看日历" />
        </a-spin>
      </a-tab-pane>
      <a-tab-pane key="plans" tab="出发计划">
        <form class="controls" @submit.prevent="loadPlans()">
          <a-input v-model:value="term" aria-label="计划标题" placeholder="搜索计划标题" allow-clear />
          <a-button html-type="submit" type="primary">查询</a-button>
        </form>
        <a-alert v-if="planError" show-icon type="error" :message="planError" />
        <a-table :data-source="plans" :columns="planColumns" :pagination="false" :loading="planLoading" row-key="id" :scroll="{ x: 620 }">
          <template #bodyCell="{ column, record }">
            <template v-if="column.key === 'time'">{{ dateText(record.starts_at) }}</template>
            <template v-if="column.key === 'people'">{{ record.size }} / {{ record.capacity }}</template>
            <template v-if="column.key === 'lifecycle'"><a-tag :color="record.lifecycle === 'confirmed' ? 'green' : 'blue'">{{ record.lifecycle === 'confirmed' ? '已确认' : '已排期' }}</a-tag></template>
          </template>
          <template #emptyText><a-empty description="没有符合条件的公开出发计划" /></template>
        </a-table>
        <a-button v-if="cursor" @click="loadPlans(true)">加载更多</a-button>
      </a-tab-pane>
      <a-tab-pane v-if="auth.hasPermission('hiking:destinations:edit')" key="teams" tab="队伍管理">
        <TeamSimulationView v-if="tab === 'teams'" />
      </a-tab-pane>
    </a-tabs>
  </a-card>
  <a-drawer v-model:open="drawer" :title="detailDay + ' 同行名单'" :width="Math.min(520, windowWidth)">
    <a-alert class="notice" type="info" show-icon message="预计人数包含只计人数的登记。名单显示公开条目。" />
    <a-alert v-if="detailError" type="error" show-icon :message="detailError" />
    <a-spin :spinning="detailLoading">
      <h3>公开队伍</h3>
      <a-list :data-source="detail?.teams || []"><template #renderItem="{ item }"><a-list-item>{{ item.title }} · {{ item.size }} / {{ item.capacity }} 人</a-list-item></template></a-list>
      <h3>公开登记</h3>
      <a-list :data-source="detail?.people || []"><template #renderItem="{ item }"><a-list-item><a-list-item-meta :title="item.name" :description="[item.departure, item.route, item.note].filter(Boolean).join(' · ')" /></a-list-item></template></a-list>
    </a-spin>
  </a-drawer>
</template>

<script setup lang="ts">
import { onMounted, ref } from 'vue';
import { useRoute } from 'vue-router';
import TeamSimulationView from './TeamSimulationView.vue';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import { adminGet, dateText, type Destination, type Page } from './api';

type Day = { day: string; count: number; singles: number; teams: number };
type Plan = { id: string; title: string; starts_at: string; size: number; capacity: number };
type Calendar = { days: Day[]; teams: Plan[]; people: { name: string; departure: string; route: string; note: string }[] };
const windowWidth = document.documentElement.clientWidth;
const day = ref(new Date().toLocaleDateString('sv-SE', { timeZone: 'Asia/Shanghai' }));
const duration = ref(7);
const place = ref<string>();
const places = ref<{ value: string; label: string }[]>([]);
const days = ref<Day[]>([]);
const plans = ref<Plan[]>([]);
const cursor = ref<string | null>();
const route = useRoute();
const auth = useAuthStore();
const tab = ref(route.query.tab === 'teams' && auth.hasPermission('hiking:destinations:edit')
  ? 'teams' : route.query.tab === 'plans' ? 'plans' : 'calendar');
const detailDay = ref('');
const term = ref('');
const detail = ref<Calendar>();
const loading = ref(false);
const planLoading = ref(false);
const detailLoading = ref(false);
const drawer = ref(false);
const calendarError = ref('');
const planError = ref('');
const detailError = ref('');
const planColumns = [
  { title: '计划', dataIndex: 'title' }, { title: '目的地', dataIndex: 'destination' },
  { title: '出发时间', key: 'time' }, { title: '人数', key: 'people' }, { title: '状态', key: 'lifecycle' },
];
let placeSearch = 0;
async function findPlaces(q = '') {
  const request = ++placeSearch;
  try {
    const region = await adminGet<Page<Destination>>('destinations/', { status: 'published', q });
    if (request === placeSearch) places.value = region.items.map((row) => ({ value: row.id, label: row.name }));
  } catch (cause) { if (request === placeSearch) calendarError.value = (cause as Error).message; }
}
let calendarSearch = 0;
async function loadCalendar() {
  if (!place.value || !day.value) return;
  const request = ++calendarSearch;
  const start = day.value;
  const span = duration.value;
  calendarError.value = '';
  loading.value = true;
  try {
    const result = await adminGet<Calendar>('hiking/outings/calendar/', { destination_id: place.value, day: start, days: span });
    if (request !== calendarSearch) return;
    days.value = Array.from({ length: span }, (_, i) => {
      const date = new Date(start + 'T00:00:00Z');
      date.setUTCDate(date.getUTCDate() + i);
      const iso = date.toISOString().slice(0, 10);
      return result.days.find((cell) => cell.day === iso) || { day: iso, count: 0, singles: 0, teams: 0 };
    });
  } catch (cause) {
    if (request === calendarSearch) { calendarError.value = (cause as Error).message; days.value = []; }
  } finally { if (request === calendarSearch) loading.value = false; }
}
let appliedTerm = '';
async function loadPlans(append = false) {
  if (planLoading.value) return;
  planError.value = '';
  planLoading.value = true;
  if (!append) appliedTerm = term.value.trim();
  try {
    const page = await adminGet<Page<Plan>>('hiking/plans/', { q: appliedTerm, upcoming: route.query.window === '7' ? 7 : undefined, cursor: append ? cursor.value : undefined });
    plans.value = append ? [...plans.value, ...page.items] : page.items;
    cursor.value = page.next_cursor;
  } catch (cause) { planError.value = (cause as Error).message; }
  finally { planLoading.value = false; }
}
function loadTab(value: string | number) { if (value === 'plans') void loadPlans(); }
let detailSearch = 0;
async function showDay(date: string) {
  const request = ++detailSearch;
  detail.value = undefined;
  detailDay.value = date;
  detailError.value = '';
  detailLoading.value = true;
  drawer.value = true;
  try {
    const result = await adminGet<Calendar>('hiking/outings/calendar/', { destination_id: place.value, day: date, days: 1 });
    if (request === detailSearch) detail.value = result;
  } catch (cause) { if (request === detailSearch) detailError.value = (cause as Error).message; }
  finally { if (request === detailSearch) detailLoading.value = false; }
}
onMounted(() => { void findPlaces(); if (tab.value === 'plans') void loadPlans(); });
</script>

<style scoped>
.controls { display: flex; flex-wrap: wrap; gap: 10px; margin-bottom: 15px; }
.controls .ant-select, .controls .ant-input { width: min(240px, 100%); }
.controls input[type="date"], .day { padding: 8px 12px; border-radius: 9px; border: 1px solid #c7d5cb; color: var(--hiking-ink); background: white; }
.calendar-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(122px, 100%), 1fr)); gap: 8px; }
.day { display: flex; align-items: flex-start; flex-direction: column; gap: 4px; min-height: 88px; cursor: pointer; }
.day:hover { border-color: #16694f; background: #f4faf4; }
.day small { color: var(--hiking-muted); }
.notice { margin-bottom: 16px; }
</style>
