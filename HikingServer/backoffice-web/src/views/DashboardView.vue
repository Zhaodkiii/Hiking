<template>
  <PageHeading title="运营工作台" description="管理徒步内容、查看业务状态并进入待办。">
    <template #actions><a-button :loading="busy" @click="load"><ReloadOutlined /> 刷新</a-button></template>
  </PageHeading>
  <a-alert v-if="workbenchError" class="workbench-feedback" type="error" show-icon :message="workbenchError" />
  <section v-if="workbenchMetrics.length" class="workbench-feedback" aria-label="运营数据">
    <div class="metrics">
      <RouterLink v-for="metric in workbenchMetrics" :key="metric.label" :to="metric.path">
        <a-card hoverable><a-statistic :title="metric.label" :value="metric.value ?? '—'" /><ArrowRightOutlined /></a-card>
      </RouterLink>
    </div>
    <p v-if="workbench?.updated_at" class="updated">更新于 {{ dateText(workbench.updated_at) }}</p>
  </section>
  <div class="overview">
    <section class="catalog-panel">
      <div class="catalog-content">
        <CompassOutlined class="catalog-icon" />
        <h2>目的地与线路</h2>
        <p>维护开放地点、地图范围与线路归属。</p>
        <RouterLink v-if="viewDestinations" to="/destinations" class="open-catalog">打开目的地库 <ArrowRightOutlined /></RouterLink>
      </div>
      <section v-if="viewDestinations" class="review-list" aria-label="近期目的地">
        <h3>近期目的地</h3>
        <a-skeleton v-if="busy && !destinations.length" :paragraph="{ rows: 2 }" active />
        <a-alert v-else-if="catalogError" type="error" :message="catalogError" />
        <p v-else-if="!destinations.length">暂无可查看的目的地</p>
        <RouterLink v-for="row in destinations" :key="row.id" :to="'/destinations/' + row.id">
          <span>{{ row.name }}</span><span>{{ row.published_route_count }} 条公开线路</span>
        </RouterLink>
      </section>
    </section>
    <a-card title="快捷入口">
      <div class="quick-links">
        <RouterLink v-if="editDestinations" to="/destinations/new"><PlusOutlined /> 新建目的地 <ArrowRightOutlined /></RouterLink>
        <RouterLink v-if="viewChat" to="/map-chat"><MessageOutlined /> 地图互动 <ArrowRightOutlined /></RouterLink>
        <RouterLink v-if="auth.hasPermission('menu:users:list')" to="/users"><TeamOutlined /> 用户管理 <ArrowRightOutlined /></RouterLink>
      </div>
    </a-card>
  </div>
  <section v-if="auth.hasPermission('menu:dashboard')" class="account-overview" aria-label="账号概览">
    <h2>账号概览</h2>
    <a-alert v-if="accountError" type="error" show-icon :message="accountError" />
    <div class="metrics">
      <a-card v-for="metric in metrics" :key="metric.label">
        <a-statistic :title="metric.label" :value="metric.value ?? '—'" />
      </a-card>
    </div>
  </section>
</template>

<script setup lang="ts">
import { computed, onMounted, ref } from 'vue';
import { ArrowRightOutlined, CompassOutlined, MessageOutlined, PlusOutlined, ReloadOutlined, TeamOutlined } from '@ant-design/icons-vue';
import { useAuthStore } from '../stores/auth';
import { fetchDashboardOverview, type DashboardOverview } from '../api/modules/dashboard';
import { adminGet, dateText, type Destination, type Page } from '../features/hiking/api';
import PageHeading from '../features/hiking/PageHeading.vue';

const auth = useAuthStore();
const viewDestinations = computed(() => auth.hasPermission('hiking:destinations:view'));
const editDestinations = computed(() => auth.hasPermission('hiking:destinations:edit'));
const viewChat = computed(() => ['map_chat.manage', 'map_chat.moderate', 'map_chat.audit'].some((action) => auth.hasPermission(action)));
const destinations = ref<Destination[]>([]);
const accounts = ref<DashboardOverview>();
interface Workbench {
  updated_at: string;
  pending_plan_reports?: number;
  pending_chat_reports?: number;
  publication_reviews?: number;
  upcoming_plans?: number;
}
const workbench = ref<Workbench>();
const workbenchError = ref('');
const workbenchMetrics = computed(() => [
  { label: '待处理计划举报', value: workbench.value?.pending_plan_reports, path: '/hiking-cases', allowed: auth.hasPermission('hiking:plans:moderate') },
  { label: '待处理聊天举报', value: workbench.value?.pending_chat_reports, path: '/map-chat?tab=cases', allowed: auth.hasPermission('map_chat.moderate') },
  { label: '发布待用户复核', value: workbench.value?.publication_reviews, path: '/routes/publication-jobs?state=needs_review', allowed: auth.hasPermission('hiking:sync:diagnose') },
  { label: '未来七天公开计划', value: workbench.value?.upcoming_plans, path: '/outings?tab=plans&window=7', allowed: auth.hasPermission('hiking:outings:view') },
].filter((metric) => metric.allowed && auth.hasPermission('menu:dashboard')));
const catalogError = ref('');
const accountError = ref('');
const busy = ref(false);
const metrics = computed(() => [
  { label: '用户总量', value: accounts.value?.users.total },
  { label: '已启用账号', value: accounts.value?.users.active },
  { label: '后台工作人员', value: accounts.value?.users.staff },
]);

async function load() {
  if (busy.value) return;
  busy.value = true;
  catalogError.value = accountError.value = workbenchError.value = '';
  await Promise.all([
    auth.hasPermission('menu:dashboard') && adminGet<Workbench>('hiking/workbench/').then((result) => {
      workbench.value = result;
    }).catch((error: Error) => { workbenchError.value = error.message; }),
    viewDestinations.value && adminGet<Page<Destination>>('destinations/', { limit: 4 }).then((page) => {
      destinations.value = page.items;
    }).catch((error: Error) => { catalogError.value = error.message; }),
    auth.hasPermission('menu:dashboard') && fetchDashboardOverview().then((overview) => {
      accounts.value = overview;
    }).catch((error: Error) => { accountError.value = error.message; }),
  ]);
  busy.value = false;
}

onMounted(load);
</script>

<style scoped>
.overview { display: grid; grid-template-columns: minmax(0, 2fr) minmax(240px, 1fr); gap: 16px; }
.catalog-panel { padding: clamp(18px, 3vw, 28px); display: flex; flex-wrap: wrap; align-items: center; gap: 24px; border-radius: 14px; background: #163e33; color: white; }
.catalog-content { flex: 1 1 200px; }
.catalog-icon { color: #c9e6aa; font-size: 29px; }
h2 { font-size: 19px; font-weight: 680; margin: 0 0 12px; }
.catalog-panel h2 { font-size: 26px; margin: 10px 0 4px; }
.catalog-panel p { color: #d3e7df; margin: 0 0 13px; }
.review-list { flex: 1 1 230px; }
.review-list h3 { font-size: 14px; margin-bottom: 2px; color: #d3e7df; }
.review-list a, .quick-links a { min-height: 43px; display: flex; align-items: center; justify-content: space-between; gap: 7px; }
.review-list a { color: #fff; border-bottom: 1px solid #41685c; }
.review-list a > :last-child { color: #d3e7df; white-space: nowrap; font-size: 12px; }
.open-catalog { color: #daf3b6; min-height: 40px; display: inline-flex; align-items: center; gap: 8px; }
.quick-links a { justify-content: flex-start; border-bottom: 1px solid var(--hiking-line); }
.quick-links a > :last-child { margin-inline-start: auto; }
.workbench-feedback { margin-bottom: 16px; }
.updated { margin: 8px 0 0; color: var(--hiking-muted); font-size: 12px; }
.account-overview { margin-top: 24px; }
.metrics { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 160px), 1fr)); gap: 12px; }
@media (max-width: 760px) { .overview { grid-template-columns: 1fr; } }
</style>
