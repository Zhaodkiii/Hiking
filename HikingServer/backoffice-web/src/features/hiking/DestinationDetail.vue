<template>
  <RouterLink class="back" to="/destinations">‹ 返回目的地库</RouterLink>
  <PageHeading :title="creating ? '新建目的地' : current?.name || '目的地详情'"
    :description="creating ? '先保存基础资料，随后编辑范围并预览发布。' : current ? '线上版本 ' + current.revision + ' · 草稿修订 ' + current.draft_revision : undefined">
    <template #actions>
      <a-tag v-if="current" :color="statusColors[current.status]">{{ statuses[current.status] }}</a-tag>
      <a-button v-if="current?.draft && can('edit')" :loading="busy" @click="makePreview">预览发布</a-button>
      <a-button v-if="current?.status === 'published' && can('publish')" @click="openAction('hide')">隐藏</a-button>
      <a-button v-if="current?.status === 'published' && can('publish')" @click="openAction('merge')">合并</a-button>
    </template>
  </PageHeading>
  <a-alert v-if="error" class="alert" show-icon type="error" :message="error" />
  <a-spin :spinning="loading">
    <a-card v-if="creating || current">
      <a-tabs v-model:active-key="tab" class="detail-tabs" @change="loadTab">
        <a-tab-pane key="profile" tab="基本资料">
          <a-form layout="vertical" :model="form" @finish="saveProfile">
            <div class="field-grid">
              <a-form-item label="名称" name="name" :rules="[{ required: true, whitespace: true, message: '请输入名称' }]">
                <a-input v-model:value="form.name" :maxlength="120" :disabled="!canEdit" />
              </a-form-item>
              <a-form-item label="地区" name="region_code" :rules="[{ required: true, message: '请选择地区' }]">
                <a-select v-model:value="form.region_code" :options="regions" show-search option-filter-prop="label" :disabled="!canEdit" />
              </a-form-item>
              <a-form-item label="中心点纬度">
                <a-input-number v-model:value="form.center_lat" :min="-90" :max="90" :disabled="!canEdit" />
              </a-form-item>
              <a-form-item label="中心点经度">
                <a-input-number v-model:value="form.center_lon" :min="-180" :max="180" :disabled="!canEdit" />
              </a-form-item>
            </div>
            <a-form-item label="别名"><a-select v-model:value="form.aliases" mode="tags" :disabled="!canEdit" placeholder="输入后按 Enter" /></a-form-item>
            <a-form-item label="简介"><a-textarea v-model:value="form.summary" :rows="4" :maxlength="4000" show-count :disabled="!canEdit" /></a-form-item>
            <a-collapse v-if="!creating" ghost>
              <a-collapse-panel key="guide" header="出行攻略">
                <a-form-item label="交通"><a-textarea v-model:value="transport" :maxlength="4000" :disabled="!canEdit" /></a-form-item>
                <a-form-item label="最佳季节"><a-textarea v-model:value="season" :maxlength="2000" :disabled="!canEdit" /></a-form-item>
                <a-form-item label="最佳月份"><a-select v-model:value="months" mode="multiple" :options="monthOptions" :disabled="!canEdit" /></a-form-item>
              </a-collapse-panel>
            </a-collapse>
            <a-button v-if="canEdit" type="primary" html-type="submit" :loading="busy">{{ creating ? '创建草稿' : '保存资料草稿' }}</a-button>
          </a-form>
        </a-tab-pane>
        <a-tab-pane v-if="current" key="boundary" tab="地图范围">
          <BoundaryMap :geometry="geometry" :comparison="current.geometry" :lat="form.center_lat" :lon="form.center_lon" :editable="canEdit" @change="geometry = $event" />
          <a-form v-if="canEdit" layout="vertical" class="boundary-form">
            <a-form-item label="范围质量"><a-select v-model:value="quality" :options="qualityOptions" /></a-form-item>
            <a-form-item label="来源备注"><a-input v-model:value="sourceRef" :maxlength="300" /></a-form-item>
            <a-button type="primary" :loading="busy" @click="saveBoundary">保存范围草稿</a-button>
          </a-form>
        </a-tab-pane>
        <a-tab-pane v-if="current" key="routes" tab="关联线路">
          <a-radio-group v-model:value="group" @change="fetchRoutes">
            <a-radio-button value="assigned">主归属</a-radio-button><a-radio-button value="matched">范围命中</a-radio-button><a-radio-button value="review">待核对</a-radio-button>
          </a-radio-group>
          <a-list :data-source="routes" :loading="tabLoading" item-layout="horizontal">
            <template #renderItem="{ item }"><a-list-item><a-list-item-meta :title="item.title" :description="'版本 ' + item.version_no + ' · ' + (item.distance_m / 1000).toFixed(1) + ' km'" /></a-list-item></template>
          </a-list>
          <a-button v-if="routeCursor" :loading="tabLoading" @click="fetchRoutes(true)">加载更多线路</a-button>
        </a-tab-pane>
        <a-tab-pane v-if="current" key="history" tab="范围历史">
          <a-list :data-source="history" :loading="tabLoading" item-layout="horizontal">
            <template #renderItem="{ item }">
              <a-list-item>
                <a-list-item-meta :title="'版本 ' + item.revision + ' · ' + dateText(item.published_at)" :description="item.reason" />
                <template #actions>
                  <a-button @click="viewRevision = item">查看范围</a-button>
                  <a-button v-if="can('publish')" @click="openAction('restore-draft', item)">恢复到草稿</a-button>
                </template>
              </a-list-item>
            </template>
          </a-list>
          <a-button v-if="historyCursor" :loading="tabLoading" @click="fetchHistory(true)">加载更多历史</a-button>
        </a-tab-pane>
        <a-tab-pane v-if="current" key="weather" tab="天气">
          <DestinationWeather :destination="current" />
        </a-tab-pane>
      </a-tabs>
    </a-card>
  </a-spin>
  <a-modal v-model:open="previewOpen" title="核对发布影响" :width="780" :confirm-loading="busy"
    :ok-button-props="{ disabled: !reason.trim() || !can('publish') }" ok-text="发布目的地" cancel-text="返回编辑" @ok="publish">
    <template v-if="preview">
      <a-alert v-for="warning in preview.warnings" :key="warning" class="alert" show-icon type="warning" :message="warning" />
      <div class="impact"><a-tag color="green">新增 {{ preview.added.length }}</a-tag><a-tag color="orange">失去 {{ preview.lost.length }}</a-tag><a-tag>不变 {{ preview.unchanged.length }}</a-tag><a-tag color="blue">待核对 {{ preview.pending.length }}</a-tag></div>
      <a-list v-if="preview.added.length || preview.lost.length || preview.pending.length"
        size="small" :data-source="[...preview.added.map(row => '新增 · ' + row.title), ...preview.lost.map(row => '失去 · ' + row.title), ...preview.pending.map(row => '待核对 · ' + row.title)]">
        <template #renderItem="{ item }"><a-list-item>{{ item }}</a-list-item></template>
      </a-list>
      <BoundaryMap :geometry="preview.new_geometry" :comparison="preview.old_geometry" :lat="form.center_lat" :lon="form.center_lon" />
      <a-form layout="vertical" class="boundary-form"><a-form-item label="发布原因"><a-textarea v-model:value="reason" :maxlength="300" :rows="2" /></a-form-item></a-form>
      <a-alert v-if="modalError" type="error" show-icon :message="modalError" />
    </template>
  </a-modal>
  <a-modal :open="!!action" :title="actionTitle" :confirm-loading="busy" :ok-text="actionTitle" cancel-text="返回"
    :ok-button-props="{ disabled: !reason.trim() || (action === 'merge' && !target), danger: action !== 'restore-draft' }" @cancel="action = null" @ok="submitAction">
    <p>{{ action === 'restore-draft' ? '将历史范围写入新草稿，之后可以重新预览并发布。' : '该地点将退出公开浏览。请先核对当前公开线路和待处理关联。' }}</p>
    <a-form layout="vertical">
      <a-form-item v-if="action === 'merge'" label="合并目标"><a-select v-model:value="target" :options="targets" :filter-option="false" show-search @search="findTargets" /></a-form-item>
      <a-form-item label="操作原因"><a-textarea v-model:value="reason" :maxlength="300" :rows="2" /></a-form-item>
    </a-form>
    <a-alert v-if="modalError" type="error" show-icon :message="modalError" />
  </a-modal>
  <a-modal :open="!!viewRevision" title="历史范围" :footer="null" :width="740" @cancel="viewRevision = null">
    <BoundaryMap v-if="viewRevision" :geometry="viewRevision.geometry" :comparison="current?.geometry" />
  </a-modal>
</template>

<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { message } from 'ant-design-vue';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import BoundaryMap from './BoundaryMap.vue';
import DestinationWeather from './DestinationWeather.vue';
import {
  adminGet, adminPatch, adminPost, adminPut, dateText, destinationPath, statuses, statusColors,
  type BoundaryRevision, type Destination, type DestinationProfile, type Page, type PublishPreview, type Region, type RouteSummary,
} from './api';

const route = useRoute();
const router = useRouter();
const auth = useAuthStore();
const id = String(route.params.id || '');
const creating = !id;
const current = ref<Destination>();
const tab = ref('profile');
const form = reactive({
  name: '', region_code: undefined as string | undefined, summary: '',
  center_lat: null as number | null, center_lon: null as number | null, aliases: [] as string[],
});
const geometry = ref<DestinationProfile['geometry']>(null);
const quality = ref<NonNullable<DestinationProfile['quality']>>('approximate');
const sourceRef = ref('');
const transport = ref('');
const season = ref('');
const months = ref<number[]>([]);
const monthOptions = Array.from({ length: 12 }, (_, i) => ({ value: i + 1, label: (i + 1) + ' 月' }));
const qualityOptions = [{ label: '估算范围', value: 'approximate' }, { label: '已核对范围', value: 'verified' }];
const regions = ref<{ label: string; value: string }[]>([]);
const routes = ref<RouteSummary[]>([]);
const history = ref<BoundaryRevision[]>([]);

const routeCursor = ref<string | null>();
const historyCursor = ref<string | null>();
const viewRevision = ref<BoundaryRevision | null>(null);
const group = ref('assigned');
const loading = ref(false);
const tabLoading = ref(false);
const busy = ref(false);
const error = ref('');
const modalError = ref('');
const previewOpen = ref(false);
const preview = ref<PublishPreview>();
const reason = ref('');
const action = ref<'hide' | 'merge' | 'restore-draft' | null>(null);
const target = ref<string>();
const targets = ref<{ label: string; value: string }[]>([]);
const restoreRevision = ref<BoundaryRevision>();
const actionTitle = computed(() => ({ hide: '隐藏目的地', merge: '合并目的地', 'restore-draft': '恢复历史范围' })[action.value || 'hide']);
const can = (permission: string) => current.value?.allowed_actions.includes(permission) ?? false;
const canEdit = computed(() => creating ? auth.hasPermission('hiking:destinations:edit') : can('edit') && current.value?.status !== 'merged');

function apply(row: Destination, refreshForm = true) {
  current.value = row;
  if (!refreshForm) return;
  const profile = row.draft || row;
  Object.assign(form, {
    name: profile.name, region_code: profile.region_code, summary: profile.summary || '',
    center_lat: profile.center_lat, center_lon: profile.center_lon, aliases: [...profile.aliases],
  });
  geometry.value = profile.geometry;
  quality.value = profile.quality || 'approximate';
  sourceRef.value = profile.source_ref || '';
  transport.value = String(profile.guide?.transport || '');
  season.value = String(profile.guide?.season || '');
  months.value = Array.isArray(profile.guide?.best_months) ? [...profile.guide.best_months] : [];
}
async function execute(operation: () => Promise<void>, modal = false) {
  if (busy.value) return;
  busy.value = true;
  error.value = '';
  modalError.value = '';
  try { await operation(); }
  catch (cause) {
    if (modal) modalError.value = (cause as Error).message;
    else error.value = (cause as Error).message;
  } finally { busy.value = false; }
}

function saveProfile() {
  void execute(async () => {
    if (creating) {
      const created = await adminPost<Destination>('destinations/', form);
      for (const item of created.duplicate_candidates || []) message.warning('同名候选：' + item.name);
      message.success('目的地草稿已创建');
      await router.replace('/destinations/' + created.id);
      return;
    }
    if (!current.value) return;
    const guide = current.value.draft?.guide || current.value.guide;
    apply(await adminPatch<Destination>(destinationPath(id, 'draft/'), {
      ...form, expected_revision: current.value.draft_revision,
      guide: { ...guide, transport: transport.value, season: season.value, best_months: months.value },
    }), false);
    message.success('资料草稿已保存');
  });
}
function saveBoundary() {
  void execute(async () => {
    if (!current.value) return;
    apply(await adminPut<Destination>(destinationPath(id, 'boundary-draft/'), {
      draft_revision: current.value.draft_revision, geometry: geometry.value,
      quality: quality.value, source_kind: 'manual', source_ref: sourceRef.value,
    }), false);
    message.success('范围草稿已保存');
  });
}
function makePreview() {
  void execute(async () => {
    if (!current.value) return;
    preview.value = await adminPost<PublishPreview>(destinationPath(id, 'preview/'), { draft_revision: current.value.draft_revision });
    reason.value = '';
    previewOpen.value = true;
  });
}
function publish() {
  void execute(async () => {
    if (!preview.value || !reason.value.trim()) return;
    const { preview_id, base_revision, draft_revision } = preview.value;
    await adminPost(destinationPath(id, 'publish/'), { preview_id, base_revision, draft_revision, reason: reason.value.trim() });
    previewOpen.value = false;
    message.success('目的地已发布');
    apply(await adminGet<Destination>(destinationPath(id)));
  }, true);
}
let routeQuery = 0;
async function fetchRoutes(more: unknown = false) {
  const append = more === true;
  const query = ++routeQuery;
  tabLoading.value = true;
  try {
    const page = await adminGet<Page<RouteSummary>>(destinationPath(id, 'routes/'), { group: group.value, cursor: append ? routeCursor.value : undefined });
    if (query !== routeQuery) return;
    routes.value = append ? [...routes.value, ...page.items] : page.items;
    routeCursor.value = page.next_cursor;
  } catch (cause) {
    if (query === routeQuery) error.value = (cause as Error).message;
  } finally {
    if (query === routeQuery) tabLoading.value = false;
  }
}
async function fetchHistory(append = false) {
  tabLoading.value = true;
  try {
    const page = await adminGet<Page<BoundaryRevision>>(destinationPath(id, 'boundary-history/'), { cursor: append ? historyCursor.value : undefined });
    history.value = append ? [...history.value, ...page.items] : page.items;
    historyCursor.value = page.next_cursor;
  } catch (cause) { error.value = (cause as Error).message; }
  finally { tabLoading.value = false; }
}
function loadTab(key: string | number) {
  error.value = '';
  if (key === 'routes') void fetchRoutes();
  if (key === 'history') void fetchHistory();
}
let targetQuery = 0;
async function findTargets(q: string) {
  const query = ++targetQuery;
  try {
    const page = await adminGet<Page<Destination>>('destinations/', { status: 'published', q });
    if (query === targetQuery) targets.value = page.items.filter((row) => row.id !== id).map((row) => ({
      label: row.name + ' · ' + row.region_code, value: row.id,
    }));
  } catch (cause) { if (query === targetQuery) modalError.value = (cause as Error).message; }
}
function openAction(value: NonNullable<typeof action.value>, revision?: BoundaryRevision) {
  reason.value = '';
  modalError.value = '';
  target.value = undefined;
  restoreRevision.value = revision;
  action.value = value;
  if (value === 'merge') void findTargets('');
}
function submitAction() {
  void execute(async () => {
    if (!action.value || !current.value || !reason.value.trim()) return;
    const restoring = action.value === 'restore-draft';
    await adminPost(destinationPath(id, action.value + '/'), {
      reason: reason.value.trim(),
      expected_revision: restoring ? current.value.draft_revision : current.value.revision,
      ...(restoring ? { boundary_revision_id: restoreRevision.value?.id } : {}),
      ...(action.value === 'merge' ? { target_destination_id: target.value } : {}),
    });
    action.value = null;
    message.success('操作已完成');
    apply(await adminGet<Destination>(destinationPath(id)));
    if (restoring) tab.value = 'boundary';
  }, true);
}

onMounted(async () => {
  loading.value = true;
  await Promise.allSettled([
    adminGet<Page<Region>>('hiking-regions/', { limit: 100 }).then((page) => {
      regions.value = page.items.map((region) => ({ label: region.name, value: region.region_code }));
    }),
    id ? adminGet<Destination>(destinationPath(id)).then((row) => apply(row)) : Promise.resolve(),
  ]).then((results) => {
    const rejected = results.find((result) => result.status === 'rejected');
    if (rejected?.status === 'rejected') error.value = String(rejected.reason?.message || rejected.reason);
  });
  loading.value = false;
});
</script>

<style scoped>
.back { display: inline-flex; align-items: center; min-height: 36px; margin-bottom: 6px; }
.field-grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 0 18px; }
.field-grid .ant-input-number { width: 100%; }
.alert { margin-bottom: 14px; }
.boundary-form { margin-top: 16px; }
.impact { margin-bottom: 12px; }
@media (max-width: 600px) {
  .field-grid { grid-template-columns: 1fr; }
  .detail-tabs :deep(.ant-tabs-tab + .ant-tabs-tab) { margin-left: 12px; }
  .detail-tabs :deep(.ant-tabs-tab) { font-size: 12px; padding-block: 10px; }
  :deep(.ant-card-body) { padding: 12px; }
  :deep(.ant-list-item) { flex-wrap: wrap; }
}
</style>
