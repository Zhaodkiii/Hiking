<template>
  <PageHeading title="线路管理" description="核对公开线路、版本和归属，维护可供用户下载的线路。">
    <template #actions><RouterLink v-if="auth.hasPermission('hiking:sync:diagnose')" to="/routes/publication-jobs"><a-button>发布任务</a-button></RouterLink><a-button v-if="canPublish" type="primary" @click="router.push('/routes/new')"><PlusOutlined /> 发布运营线路</a-button></template>
  </PageHeading>
  <a-card :body-style="{ padding: 0 }">
    <a-alert v-if="router.currentRoute.value.query.owner_id" :message="'发布者 #'+router.currentRoute.value.query.owner_id" type="info"><template #action><a-button @click="router.replace('/routes').then(reset)">全部发布者</a-button></template></a-alert>
    <form class="filters" @submit.prevent="load()">
      <a-input v-model:value="search" aria-label="搜索线路" placeholder="标题或线路 ID" allow-clear />
      <a-select v-model:value="status" aria-label="线路状态" :options="statusOptions" placeholder="全部状态" allow-clear />
      <a-button html-type="submit" type="primary">查询</a-button>
      <a-button @click="reset">重置</a-button>
    </form>
    <a-alert v-if="error" type="error" show-icon :message="error" />
    <a-table :columns="columns" :data-source="items" :loading="loading" :pagination="false" row-key="id" :scroll="{ x: 680 }">
      <template #bodyCell="{ column, record }">
        <template v-if="column.key === 'title'"><RouterLink class="name" :to="'/routes/' + record.id">{{ record.title }}</RouterLink></template>
        <template v-if="column.key === 'version'"><RouterLink v-if="record.owner_id" :to="'/community/detail/'+record.owner_id">发布者 #{{ record.owner_id }} · </RouterLink>V{{ record.version_no }} · {{ record.origin === 'operator' ? '运营' : '用户' }}</template>
        <template v-if="column.key === 'length'">{{ (record.distance_m / 1000).toFixed(1) }} km</template>
        <template v-if="column.key === 'status'"><a-tag :color="statusColors[record.status]">{{ statuses[record.status] }}</a-tag></template>
        <template v-if="column.key === 'time'">{{ dateText(record.updated_at) }}</template>
      </template>
      <template #emptyText><a-empty description="没有符合条件的线路" /></template>
    </a-table>
    <footer class="filters"><span>已显示 {{ items.length }} 条线路</span><a-button v-if="cursor" :loading="loading" @click="load(true)">加载更多</a-button></footer>
  </a-card>
</template>

<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import { useRouter } from 'vue-router';
import { PlusOutlined } from '@ant-design/icons-vue';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import { adminGet, dateText, statuses, statusColors, type Page, type CatalogRoute } from './api';

const auth = useAuthStore();
const router = useRouter();
const canPublish = computed(() => auth.hasPermission('hiking:routes:publish'));
const search = ref('');
const status = ref<string>();
const items = ref<CatalogRoute[]>([]);
const cursor = ref<string | null>();
const loading = ref(false);
const error = ref('');
const statusOptions = ['published', 'withdrawn'].map((value) => ({ value, label: statuses[value] }));
const columns = [
  { key: 'title', title: '线路' }, { dataIndex: 'destination_name', title: '目的地' },
  { key: 'version', title: '版本与来源' }, { key: 'length', title: '里程' },
  { key: 'status', title: '状态' }, { key: 'time', title: '更新时间' },
];
let params: { owner_id?: string; q: string; status?: string };
async function load(append = false) {
  if (loading.value) return;
  loading.value = true;
  error.value = '';
  if (!append) params = { owner_id: router.currentRoute.value.query.owner_id?.toString(), q: search.value.trim(), status: status.value };
  try {
    const result = await adminGet<Page<CatalogRoute>>('hiking/route-catalog/', { ...params, cursor: append ? cursor.value : undefined });
    items.value = append ? [...items.value, ...result.items] : result.items;
    cursor.value = result.next_cursor;
  } catch (cause) { error.value = (cause as Error).message; }
  finally { loading.value = false; }
}
function reset() { search.value = ''; status.value = undefined; void load(); }
onMounted(() => load());
</script>

<style scoped>
.filters { padding: 16px; display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
.filters .ant-input-affix-wrapper { width: min(250px, 100%); }
.filters .ant-select { min-width: 113px; }
.name { font-weight: 650; }
</style>
