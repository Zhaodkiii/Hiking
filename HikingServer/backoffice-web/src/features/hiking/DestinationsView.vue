<template>
  <PageHeading title="目的地管理" description="维护徒步地点、攻略和地图范围，核对公开线路的归属。">
    <template #actions>
      <a-button v-if="auth.hasPermission('hiking:destinations:edit')" type="primary" @click="router.push('/destinations/new')"><PlusOutlined /> 新建目的地</a-button>
    </template>
  </PageHeading>
  <a-card :body-style="{ padding: 0 }">
    <form class="filters" @submit.prevent="load()">
      <a-input v-model:value="query.q" aria-label="搜索目的地" placeholder="名称、别名、省市或地点 ID" allow-clear />
      <a-select v-model:value="query.region" aria-label="地区" placeholder="全部地区" :options="regionOptions" show-search option-filter-prop="label" allow-clear />
      <a-select v-model:value="query.status" aria-label="发布状态" placeholder="全部状态" :options="stateOptions" allow-clear />
      <a-select v-model:value="query.simulated" aria-label="现场模拟" placeholder="全部模拟状态" allow-clear
        :options="[{ label: '模拟开启', value: 'true' }, { label: '模拟关闭', value: 'false' }]" />
      <a-button html-type="submit" type="primary"><SearchOutlined /> 查询</a-button>
      <a-button @click="reset">重置</a-button>
    </form>
    <a-alert v-if="error" class="notice" type="error" show-icon :message="error"><template #action><a-button size="small" @click="load()">重试</a-button></template></a-alert>
    <a-table :data-source="items" :loading="loading" :pagination="false" :columns="columns" row-key="id" :scroll="{ x: 930 }">
      <template #bodyCell="{ column, record }">
        <template v-if="column.key === 'name'">
          <RouterLink class="name" :to="'/destinations/' + record.id">{{ record.name }}</RouterLink>
          <div v-if="record.draft && record.status !== 'draft'" class="subtle">有未发布变更</div>
        </template>
        <template v-if="column.key === 'region'">{{ regions.find(region => region.region_code === record.region_code)?.name || record.region_code }}</template>
        <template v-if="column.key === 'state'"><a-tag :color="statusColors[record.status]">{{ statuses[record.status] || record.status }}</a-tag></template>
        <template v-if="column.key === 'routes'">{{ record.published_route_count }} 条 <span v-if="record.review_count" class="subtle">· {{ record.review_count }} 待核对</span></template>
        <template v-if="column.key === 'simulation' && record.simulation">
          <a-space>
            <a-tooltip :title="hint(record)">
              <a-switch :checked="record.simulation.enabled" checked-children="开" un-checked-children="关"
                :aria-label="record.name + '现场模拟'" :disabled="!!hint(record)" :loading="saving === record.id"
                @change="save(record, { ...record.simulation, enabled: !record.simulation.enabled })" />
            </a-tooltip>
            <a-button size="small" type="link" :disabled="!!hint(record) || !!saving" @click="configure(record)">设置</a-button>
          </a-space>
          <div class="subtle">{{ record.simulation.message || (record.simulation.available ? '未开启' : '仅本地测试环境可用') }}</div>
        </template>
        <template v-if="column.key === 'updated'">{{ dateText(record.updated_at) }}</template>
      </template>
      <template #emptyText><a-empty description="没有符合条件的目的地" /></template>
    </a-table>
    <footer class="list-footer"><span>已显示 {{ items.length }} 个目的地</span><a-button v-if="cursor" :loading="loading" @click="load(true)">加载更多</a-button></footer>
  </a-card>
  <a-modal :open="!!editing" :title="editing?.name + ' · 现场模拟'" ok-text="保存" cancel-text="取消"
    :confirm-loading="!!saving" @cancel="editing = undefined" @ok="editing && save(editing, form)">
    <a-alert type="info" message="本地环境内所有用户均可看到模拟现场。运行中修改人数将重建队伍，账号和关注关系会保留。" />
    <a-form layout="vertical" style="margin-top: 16px">
      <a-form-item v-for="field in fields" :key="field.key" :label="field.label">
        <a-input-number v-model:value="form[field.key]" :min="0" :max="field.max" :precision="0" />
      </a-form-item>
      <a-switch v-model:checked="form.enabled" checked-children="开启模拟" un-checked-children="关闭模拟" />
    </a-form>
    <a-alert v-if="error" type="error" :message="error" />
  </a-modal>
</template>

<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, reactive, ref } from 'vue';
import { useRouter } from 'vue-router';
import { PlusOutlined, SearchOutlined } from '@ant-design/icons-vue';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import { adminGet, adminPost, dateText, statusColors, statuses, type Destination, type Page, type Region } from './api';

const router = useRouter();
const auth = useAuthStore();
const query = reactive<{ q: string; region?: string; status?: string; simulated?: string }>({ q: '' });
const applied = ref({ ...query });
const regions = ref<Region[]>([]);
const cursor = ref<string | null>(null);
type Config = { enabled: boolean; visitors: number; hikers: number; teams: number; anonymous: number };
type Simulation = Config & { available: boolean; message: string };
type Row = Destination & { simulation: Simulation };
const items = ref<Row[]>([]);
const editing = ref<Row>();
const saving = ref('');
const fields = [
  { key: 'visitors', label: '现场共享人数', max: 50 },
  { key: 'hikers', label: '独自徒步人数', max: 50 },
  { key: 'teams', label: '共享队伍数（每队另含 3–6 人）', max: 8 },
  { key: 'anonymous', label: '匿名热度人数', max: 80 },
] as const;
const form = ref<Config>({ enabled: false, visitors: 10, hikers: 12, teams: 3, anonymous: 20 });
function hint(row: Row) {
  if (!row.simulation.available) return '仅本地测试环境可用';
  if (!auth.hasPermission('hiking:destinations:edit')) return '需要地点编辑权限';
  if (!row.simulation.enabled && (row.status !== 'published' || row.quality !== 'verified')) return '请先发布地点并核验边界';
  return '';
}
function configure(row: Row) {
  error.value = '';
  editing.value = row;
  form.value = { ...row.simulation };
}
async function save(row: Row, config: Config) {
  if (saving.value) return;
  const { enabled, visitors, hikers, teams, anonymous } = config;
  saving.value = row.id;
  error.value = '';
  try {
    row.simulation = await adminPost<Simulation>('destinations/' + row.id + '/simulation/',
      { enabled, visitors, hikers, teams, anonymous });
    editing.value = undefined;
    if (applied.value.simulated) await load();
  } catch (cause) {
    error.value = (cause as Error).message;
  } finally {
    saving.value = '';
  }
}
const loading = ref(false);
const error = ref('');
const regionOptions = computed(() => regions.value.map((region) => ({ label: region.name, value: region.region_code })));
const stateOptions = Object.entries(statuses).filter(([key]) => key !== 'withdrawn').map(([value, label]) => ({ value, label }));
const columns = [
  { title: '目的地', key: 'name' }, { title: '地区', key: 'region', width: 120 },
  { title: '状态', key: 'state', width: 100 }, { title: '公开线路', key: 'routes', width: 150 },
  { title: '现场模拟', key: 'simulation', width: 220 },
  { title: '更新时间', key: 'updated', width: 176 },
];
let generation = 0;
async function load(more = false) {
  const request = ++generation;
  loading.value = true;
  error.value = '';
  if (!more) applied.value = { ...query, q: query.q.trim() };
  try {
    const page = await adminGet<Page<Row>>('destinations/', { ...applied.value, cursor: more ? cursor.value : undefined });
    if (request !== generation) return;
    items.value = more ? [...items.value, ...page.items] : page.items;
    cursor.value = page.next_cursor;
  } catch (cause) {
    if (request === generation) error.value = (cause as Error).message;
  } finally {
    if (request === generation) loading.value = false;
  }
}

function reset() {
  Object.assign(query, { q: '', region: undefined, status: undefined, simulated: undefined });
  void load();
}

let timer: ReturnType<typeof setInterval>;
onBeforeUnmount(() => clearInterval(timer));
onMounted(async () => {
  timer = setInterval(async () => {
    if (document.hidden || loading.value || saving.value || editing.value ||
        !items.value.some(row => row.simulation?.enabled || row.simulation?.message)) return;
    const request = generation;
    try {
      let next: string | undefined;
      do {
        const page: Page<Pick<Row, 'id' | 'simulation'>> = await adminGet('destinations/',
          { ...applied.value, limit: 100, simulation_only: 'true', cursor: next });
        if (request !== generation || saving.value || editing.value) return;
        for (const fresh of page.items) {
          const row = items.value.find(item => item.id === fresh.id);
          if (row) row.simulation = fresh.simulation;
        }
        next = page.next_cursor ?? undefined;
      } while (next && items.value.length > 100);
    } catch { /* Keep the last known state during transient connection failures. */ }
  }, 6000);
  await Promise.all([load(), adminGet<Page<Region>>('hiking-regions/', { limit: 100 })
    .then((page) => { regions.value = page.items; })
    .catch(() => { /* Listing remains available while region search is unavailable. */ })]);
});
</script>

<style scoped>
.filters { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; padding: 16px; }
.filters .ant-input-affix-wrapper { width: min(100%, 280px); }
.filters .ant-select { min-width: 126px; }
.name { font-weight: 650; }
.subtle, .list-footer { color: var(--hiking-muted); font-size: 13px; }
.notice { margin: 0 16px 14px; }
.list-footer { display: flex; min-height: 60px; align-items: center; justify-content: space-between; padding: 8px 16px; }
</style>
