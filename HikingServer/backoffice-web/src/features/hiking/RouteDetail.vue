<template>
  <RouterLink to="/routes">‹ 返回线路库</RouterLink>
  <PageHeading :title="creating ? '发布运营线路' : current?.title || '线路详情'">
    <template v-if="current" #actions>
      <RouterLink v-if="current.owner_id" :to="'/community/detail/'+current.owner_id">发布者 #{{ current.owner_id }}</RouterLink>
      <a-button v-if="canPublish && current.origin === 'operator'" @click="beginRevision">发布新版本</a-button>
      <a-button v-if="auth.hasPermission('hiking:routes:reassign') && current.status === 'published'" @click="openAction('reassign')">修改归属</a-button>
      <a-button v-if="canPublish && current.status === 'published'" danger @click="openAction('withdraw')">撤回</a-button>
    </template>
  </PageHeading>
  <a-alert v-if="error" class="notice" type="error" show-icon :message="error" />
  <a-spin :spinning="loading">
    <a-card v-if="editing" title="公开信息">
      <a-form layout="vertical" :model="form" @finish="publish">
        <div class="fields">
          <a-form-item label="目的地" name="destination_id" :rules="[{ required: true, message: '请选择目的地' }]"><a-select v-model:value="form.destination_id" :options="destinations" :filter-option="false" show-search @search="findDestinations" /></a-form-item>
          <a-form-item label="标题" name="title" :rules="[{ required: true, whitespace: true, message: '请输入标题' }]"><a-input v-model:value="form.title" :maxlength="120" /></a-form-item>
          <a-form-item label="难度"><a-select v-model:value="form.difficulty" :options="difficulties" /></a-form-item>
          <a-form-item label="线路类型"><a-select v-model:value="form.route_type" :options="routeTypes" /></a-form-item>
          <a-form-item label="覆盖范围"><a-select v-model:value="form.coverage" :options="coverages" /></a-form-item>
          <a-form-item label="累计爬升（米）"><a-input-number v-model:value="form.ascent_m" :min="0" :max="20000" /></a-form-item>
          <a-form-item label="预计耗时（分钟）"><a-input-number v-model:value="minutes" :min="1" :max="10080" /></a-form-item>
        </div>
        <a-form-item label="说明"><a-textarea v-model:value="form.description" :rows="3" :maxlength="4000" /></a-form-item>
        <a-form-item label="GPX 文件"><input aria-label="GPX 文件" type="file" accept=".gpx,application/gpx+xml" @change="parseTrack" /><p v-if="fileName">{{ fileName }} · {{ geometry?.coordinates.length }} 段</p></a-form-item>
        <BoundaryMap v-if="geometry" class="notice" :geometry="geometry" />
        <a-form-item label="发布原因" name="reason" :rules="[{ required: true, whitespace: true, message: '请输入原因' }]"><a-textarea v-model:value="form.reason" :maxlength="300" /></a-form-item>
        <a-space><a-button type="primary" html-type="submit" :disabled="!geometry" :loading="busy">确认发布</a-button><a-button v-if="!creating" @click="editing = false">取消编辑</a-button></a-space>
      </a-form>
    </a-card>
    <template v-else-if="current">
      <a-card class="notice">
        <a-space wrap><a-tag :color="statusColors[current.status]">{{ statuses[current.status] }}</a-tag><span>{{ current.destination_name }}</span><span>{{ (current.distance_m / 1000).toFixed(1) }} km</span><span>V{{ current.version_no }}</span></a-space>
        <p v-if="current.description">{{ current.description }}</p>
      </a-card>
      <a-card title="版本对比">
        <a-space wrap class="notice">
          <a-select aria-label="查看版本" :value="selected?.version_id" :options="versionOptions" @change="chooseVersion" />
          <a-select aria-label="对照版本" placeholder="对照历史版本" allow-clear :value="compare?.version_id" :options="versionOptions" @change="compareVersion" />
          <a-button v-if="versionsCursor" @click="getVersions(true)">加载更多版本</a-button>
        </a-space>
        <p v-if="selected">V{{ selected.version_no }} · {{ selected.destination_name }} · {{ (selected.distance_m / 1000).toFixed(1) }} km</p>
        <p v-if="compare">对照 V{{ compare.version_no }} · {{ compare.destination_name }} · {{ (compare.distance_m / 1000).toFixed(1) }} km</p>
        <BoundaryMap v-if="selected?.geometry" :geometry="selected.geometry" :comparison="compare?.geometry" />
      </a-card>
    </template>
  </a-spin>
  <a-modal :open="!!action" :title="action === 'withdraw' ? '撤回线路' : '修改线路归属'"  :confirm-loading="busy" :ok-text="action === 'withdraw' ? '撤回线路' : '修改归属'" @cancel="action = null" @ok="submitAction"
    :ok-button-props="{ disabled: !form.reason.trim() || (action === 'reassign' && !form.destination_id), danger: action === 'withdraw' }">
    <p v-if="action === 'withdraw'">撤回后，线路将退出公开浏览和新的离线下载。已保存的版本引用仍可审计。</p>
    <p v-else>将为当前线路创建归属变更版本。</p>
    <a-form layout="vertical">
      <a-form-item v-if="action === 'reassign'" label="目标目的地"><a-select v-model:value="form.destination_id" :options="destinations" :filter-option="false" show-search @search="findDestinations" /></a-form-item>
      <a-form-item label="操作原因"><a-textarea v-model:value="form.reason" :maxlength="300" /></a-form-item>
    </a-form>
    <a-alert v-if="error" type="error" :message="error" show-icon />
  </a-modal>
</template>

<script setup lang="ts">
import { computed, onMounted, reactive, ref } from 'vue';
import { useRoute, useRouter } from 'vue-router';
import { message } from 'ant-design-vue';
import http from '../../api/http';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import BoundaryMap from './BoundaryMap.vue';
import { adminGet, adminPost, statuses, statusColors, type CatalogRoute, type Destination, type Page } from './api';

const router = useRouter();
const route = useRoute();
const auth = useAuthStore();
const canPublish = computed(() => auth.hasPermission('hiking:routes:publish'));
const id = String(route.params.id || '');
const creating = !id;
const editing = ref(creating);
const current = ref<CatalogRoute>();
const selected = ref<CatalogRoute>();
const compare = ref<CatalogRoute>();
const versions = ref<CatalogRoute[]>([]);
const versionsCursor = ref<string | null>();
const destinations = ref<{ value: string; label: string }[]>([]);
const action = ref<'reassign' | 'withdraw' | null>(null);
const geometry = ref<GeoJSON.MultiLineString>();
const fileName = ref('');
const error = ref('');
const busy = ref(false);
const loading = ref(false);
const minutes = ref<number | null>(null);
const form = reactive({
  destination_id: undefined as string | undefined, title: '', description: '', difficulty: 'easy',
  route_type: 'out_and_back', coverage: 'complete', ascent_m: null as number | null, reason: '',
});
const options = (choices: Record<string, string>) => Object.entries(choices).map(([value, label]) => ({ value, label }));
const difficulties = options({ easy: '简单', moderate: '中等', hard: '困难', expert: '专业' });
const routeTypes = options({ out_and_back: '往返', loop: '环线', point_to_point: '穿越' });
const coverages = options({ complete: '完整', partial: '部分' });
const root = 'hiking/route-catalog/' + id + '/versions/';
const versionOptions = computed(() => versions.value.map((row) => ({ value: row.version_id, label: 'V' + row.version_no })));
let publicationKey = '';
let lastPayload = '';

async function safely(run: () => Promise<void>) {
  error.value = '';
  try { await run(); } catch (cause) { error.value = (cause as Error).message; }
}
let destinationSearch = 0;
async function findDestinations(q = '') {
  const search = ++destinationSearch;
  await safely(async () => {
    const result = await adminGet<Page<Destination>>('destinations/', { q, status: 'published' });
    if (search !== destinationSearch) return;
    const rows = result.items.map((item) => ({ value: item.id, label: item.name }));
    if (current.value && !rows.some((option) => option.value === current.value?.destination_id)) {
      rows.push({ value: current.value.destination_id, label: current.value.destination_name });
    }
    destinations.value = rows;
  });
}
async function getVersions(append = false) {
  await safely(async () => {
    const page = await adminGet<Page<CatalogRoute>>(root, { cursor: append ? versionsCursor.value : undefined });
    versions.value = append ? [...versions.value, ...page.items] : page.items;
    versionsCursor.value = page.next_cursor;
    if (!append) {
      current.value = page.items[0];
      if (current.value) await chooseVersion(current.value.version_id);
    }
  });
}
function chooseVersion(value: string) {
  return safely(async () => { selected.value = await adminGet<CatalogRoute>(root + value + '/'); });
}
function compareVersion(value?: string) {
  return safely(async () => { compare.value = value ? await adminGet<CatalogRoute>(root + value + '/') : undefined; });
}
function beginRevision() {
  if (!current.value) return;
  Object.assign(form, {
    destination_id: current.value.destination_id, title: current.value.title, description: current.value.description,
    difficulty: current.value.difficulty, ascent_m: current.value.ascent_m, reason: '',
  });
  minutes.value = current.value.estimated_duration_s ? Math.round(current.value.estimated_duration_s / 60) : null;
  geometry.value = undefined;
  fileName.value = '';
  editing.value = true;
  void findDestinations();
}
async function parseTrack(event: Event) {
  const file = (event.target as HTMLInputElement).files?.[0];
  if (!file) return;
  geometry.value = undefined;
  fileName.value = '';
  await safely(async () => {
    if (file.size > 20 * 1024 * 1024) throw new Error('GPX 文件需小于 20 MB');
    const xml = new DOMParser().parseFromString(await file.text(), 'application/xml');
    if (xml.querySelector('parsererror') || xml.documentElement.localName !== 'gpx') throw new Error('无法读取 GPX 文件');
    const track = [...xml.getElementsByTagNameNS('*', 'trkseg')].map((segment) =>
      [...segment.getElementsByTagNameNS('*', 'trkpt')].map((point) => {
        const lon = Number(point.getAttribute('lon') ?? NaN);
        const lat = Number(point.getAttribute('lat') ?? NaN);
        if (!Number.isFinite(lon) || !Number.isFinite(lat) || Math.abs(lon) > 180 || Math.abs(lat) > 90) throw new Error('轨迹含有无效坐标');
        return [lon, lat];
      }),
    ).filter((segment) => segment.length >= 2);
    if (!track.length) throw new Error('GPX 文件没有可绘制轨迹');
    geometry.value = { type: 'MultiLineString', coordinates: track };
    fileName.value = file.name;
  });
}
async function publish() {
  if (!geometry.value || busy.value) return;
  busy.value = true;
  await safely(async () => {
    const payload = {
      ...form, estimated_duration_s: minutes.value == null ? null : minutes.value * 60, segments: geometry.value!.coordinates,
      ...(!creating ? { version_id: current.value?.version_id } : {}),
    };
    const serialized = JSON.stringify(payload);
    if (lastPayload !== serialized) { publicationKey = crypto.randomUUID(); lastPayload = serialized; }
    const path = creating ? '/api/admin/v1/routes/' : '/api/admin/v1/routes/' + id + '/versions/';
    const result = await http.post<unknown, CatalogRoute>(path, payload, { headers: { 'Idempotency-Key': publicationKey } });
    message.success('线路已发布');
    if (creating) await router.replace('/routes/' + result.id);
    else { editing.value = false; await getVersions(); }
  });
  busy.value = false;
}
function openAction(value: NonNullable<typeof action.value>) {
  form.reason = '';
  form.destination_id = undefined;
  action.value = value;
  error.value = '';
  if (value === 'reassign') void findDestinations();
}
async function submitAction() {
  if (!action.value || !current.value || busy.value) return;
  busy.value = true;
  await safely(async () => {
    const request = action.value === 'withdraw'
      ? { expected_version_id: current.value?.version_id, reason: form.reason.trim() }
      : { version_id: current.value?.version_id, reason: form.reason.trim(), destination_id: form.destination_id };
    await adminPost('routes/' + id + '/' + action.value + '/', request);
    action.value = null;
    message.success('操作已完成');
    await getVersions();
  });
  busy.value = false;
}
onMounted(async () => {
  loading.value = true;
  if (creating) await findDestinations();
  else await getVersions();
  loading.value = false;
});
</script>

<style scoped>
.notice { margin-bottom: 16px; }
.fields { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 0 16px; }
.fields :deep(.ant-input-number) { width: 100%; }
@media (max-width: 620px) { .fields { grid-template-columns: 1fr; } }
</style>
