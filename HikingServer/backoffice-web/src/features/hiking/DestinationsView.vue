<template>
  <PageHeading title="目的地管理" description="维护徒步地点、攻略和地图范围，核对公开线路的归属。">
    <template #actions>
      <a-button v-if="auth.hasPermission('hiking:destinations:edit')" type="primary" @click="router.push('/destinations/new')"><PlusOutlined /> 新建目的地</a-button>
    </template>
  </PageHeading>
  <a-card :body-style="{ padding: 0 }">
    <form class="filters" @submit.prevent="load()">
      <a-input v-model:value="query.q" aria-label="搜索目的地" placeholder="搜索名称、别名或 ID" allow-clear />
      <a-select v-model:value="query.region" aria-label="地区" placeholder="全部地区" :options="regionOptions" show-search option-filter-prop="label" allow-clear />
      <a-select v-model:value="query.status" aria-label="发布状态" placeholder="全部状态" :options="stateOptions" allow-clear />
      <a-button html-type="submit" type="primary"><SearchOutlined /> 查询</a-button>
      <a-button @click="reset">重置</a-button>
    </form>
    <a-alert v-if="error" class="notice" type="error" show-icon :message="error"><template #action><a-button size="small" @click="load()">重试</a-button></template></a-alert>
    <a-table :data-source="items" :loading="loading" :pagination="false" :columns="columns" row-key="id" :scroll="{ x: 660 }">
      <template #bodyCell="{ column, record }">
        <template v-if="column.key === 'name'">
          <RouterLink class="name" :to="'/destinations/' + record.id">{{ record.name }}</RouterLink>
          <div v-if="record.draft && record.status !== 'draft'" class="subtle">有未发布变更</div>
        </template>
        <template v-if="column.key === 'region'">{{ regions.find(region => region.region_code === record.region_code)?.name || record.region_code }}</template>
        <template v-if="column.key === 'state'"><a-tag :color="statusColors[record.status]">{{ statuses[record.status] || record.status }}</a-tag></template>
        <template v-if="column.key === 'routes'">{{ record.published_route_count }} 条 <span v-if="record.review_count" class="subtle">· {{ record.review_count }} 待核对</span></template>
        <template v-if="column.key === 'updated'">{{ dateText(record.updated_at) }}</template>
      </template>
      <template #emptyText><a-empty description="没有符合条件的目的地" /></template>
    </a-table>
    <footer class="list-footer"><span>已显示 {{ items.length }} 个目的地</span><a-button v-if="cursor" :loading="loading" @click="load(true)">加载更多</a-button></footer>
  </a-card>
</template>

<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue';
import { useRouter } from 'vue-router';
import { PlusOutlined, SearchOutlined } from '@ant-design/icons-vue';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import { adminGet, dateText, statusColors, statuses, type Destination, type Page, type Region } from './api';

const router = useRouter();
const auth = useAuthStore();
const query = reactive<{ q: string; region?: string; status?: string }>({ q: '' });
const applied = ref({ ...query });
const regions = ref<Region[]>([]);
const cursor = ref<string | null>(null);
const items = ref<Destination[]>([]);
const loading = ref(false);
const error = ref('');
const regionOptions = computed(() => regions.value.map((region) => ({ label: region.name, value: region.region_code })));
const stateOptions = Object.entries(statuses).filter(([key]) => key !== 'withdrawn').map(([value, label]) => ({ value, label }));
const columns = [
  { title: '目的地', key: 'name' }, { title: '地区', key: 'region', width: 120 },
  { title: '状态', key: 'state', width: 100 }, { title: '公开线路', key: 'routes', width: 150 },
  { title: '更新时间', key: 'updated', width: 176 },
];
let generation = 0;
async function load(more = false) {
  const request = ++generation;
  loading.value = true;
  error.value = '';
  if (!more) applied.value = { ...query, q: query.q.trim() };
  try {
    const page = await adminGet<Page<Destination>>('destinations/', { ...applied.value, cursor: more ? cursor.value : undefined });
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
  Object.assign(query, { q: '', region: undefined, status: undefined });
  void load();
}

onMounted(async () => {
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
