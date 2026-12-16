<template>
  <PageHeading :title="jobsOnly ? '线路发布任务' : '徒步记录与同步'"
    :description="jobsOnly ? '根据进度与错误码检查线路生成、等待照片和用户复核。' : '通过支持工单定位活动修订、快照与上传阶段。'" />
  <a-card v-if="!jobsOnly" title="同步诊断">
    <a-form layout="vertical" :model="form" @finish="diagnose">
      <div class="filters">
        <a-form-item label="工单编号" name="case_reference" :rules="[{ required: true, whitespace: true, message: '请输入工单编号' }]">
          <a-input v-model:value="form.case_reference" :maxlength="80" />
        </a-form-item>
        <a-form-item label="活动 ID" name="activity_id" :rules="[{ required: true, message: '请输入活动 ID' }]">
          <a-input v-model:value="form.activity_id" placeholder="活动 UUID" />
        </a-form-item>
        <a-button html-type="submit" type="primary" :loading="loading">查询</a-button>
      </div>
    </a-form>
    <a-alert v-if="error" show-icon type="error" :message="error" />
    <template v-if="diagnostic">
      <a-descriptions title="活动状态" :column="{ xs: 1, sm: 2, md: 3 }">
        <a-descriptions-item label="当前状态">{{ diagnostic.deleted ? '已删除' : stateName(diagnostic.status) }}</a-descriptions-item>
        <a-descriptions-item label="服务端版本">{{ diagnostic.revision }}</a-descriptions-item>
        <a-descriptions-item label="最后同步">{{ dateText(diagnostic.updated_at) }}</a-descriptions-item>
      </a-descriptions>
      <a-tabs>
        <a-tab-pane key="snapshots" tab="活动快照">
          <a-list :data-source="diagnostic.snapshots"><template #renderItem="{ item }">
            <a-list-item><a-list-item-meta :title="item.snapshot_uuid" :description="stateName(item.state) + ' · ' + item.ready_count + ' / ' + item.total_count + ' · ' + (item.error_code || dateText(item.updated_at))" /></a-list-item>
          </template></a-list>
        </a-tab-pane>
        <a-tab-pane key="photos" tab="照片与文件">
          <a-list :data-source="diagnostic.uploads"><template #renderItem="{ item }">
            <a-list-item><a-list-item-meta :title="item.id" :description="(item.purpose === 'activity_photo' ? '照片' : '轨迹') + ' · ' + stateName(item.state) + (item.error_code ? ' · ' + item.error_code : '')" /></a-list-item>
          </template></a-list>
        </a-tab-pane>
        <a-tab-pane key="publications" tab="发布进度">
          <a-list :data-source="diagnostic.jobs"><template #renderItem="{ item }">
            <a-list-item><RouterLink :to="'/routes/publication-jobs?job=' + item.id">{{ stateName(item.state) }} · {{ item.id }}</RouterLink></a-list-item>
          </template></a-list>
        </a-tab-pane>
      </a-tabs>
    </template>
  </a-card>
  <a-card v-else>
    <form class="filters" @submit.prevent="loadJobs()">
      <a-input v-model:value="jobId" aria-label="任务 ID" placeholder="任务 UUID" allow-clear />
      <a-select v-model:value="jobState" aria-label="任务状态" placeholder="全部任务状态" :options="jobOptions" allow-clear />
      <a-button html-type="submit" type="primary" :loading="loading">查询</a-button>
    </form>
    <a-alert v-if="error" show-icon type="error" :message="error" />
    <a-table :data-source="jobs" :columns="columns" :loading="loading" :pagination="false" row-key="id" :scroll="{ x: 750 }">
      <template #bodyCell="{ column, record }">
        <template v-if="column.key === 'status'"><a-tag :color="record.state === 'needs_review' ? 'orange' : 'blue'">{{ stateName(record.state) }}</a-tag></template>
        <template v-if="column.key === 'progress'">{{ record.progress.ready ?? '—' }} / {{ record.progress.total ?? '—' }}</template>
        <template v-if="column.key === 'updated'">{{ dateText(record.updated_at) }}</template>
      </template>
      <template #emptyText><a-empty description="没有符合条件的发布任务" /></template>
    </a-table>
    <a-button v-if="cursor" :loading="loading" @click="loadJobs(true)">加载更多</a-button>
  </a-card>
</template>

<script setup lang="ts">
import { onMounted, reactive, ref } from 'vue';
import { useRoute } from 'vue-router';
import PageHeading from './PageHeading.vue';
import { adminGet, adminPost, dateText, type Page } from './api';

type Job = { id: string; state: string; progress: { ready?: number; total?: number }; updated_at: string };
type Diagnostic = {
  status: string; revision: number; deleted: boolean; updated_at: string; jobs: Job[];
  snapshots: { snapshot_uuid: string; state: string; ready_count: number; total_count: number; error_code: string; updated_at: string }[];
  uploads: { id: string; purpose: string; state: string; error_code: string }[];
};
const route = useRoute();
const jobsOnly = route.path === '/routes/publication-jobs';
const form = reactive({ case_reference: '', activity_id: '' });
const diagnostic = ref<Diagnostic>();
const jobs = ref<Job[]>([]);
const jobId = ref(typeof route.query.job === 'string' ? route.query.job : '');
const jobState = ref(typeof route.query.state === 'string' ? route.query.state : undefined);
const cursor = ref<string | null>();
const error = ref('');
const loading = ref(false);
const jobStates: Record<string, string> = {
  waiting_source: '等待活动快照', waiting_media: '等待照片', building: '生成中', retry_wait: '等待重试',
  needs_review: '需用户复核', published: '已发布', cancelled: '已取消',
};
const labels: Record<string, string> = {
  ...jobStates, ready: '已就绪', unconfirmed: '尚未确认上传', queued: '排队处理中',
  blocked: '处理受阻', pending: '待处理', finished: '已完成', draft: '草稿',
};
const stateName = (key: string) => labels[key] || key;
const jobOptions = Object.entries(jobStates).map(([value, label]) => ({ value, label }));
const columns = [
  { title: '任务编号', dataIndex: 'id' }, { title: '状态', key: 'status' }, { title: '就绪 / 总附件', key: 'progress' },
  { title: '错误码', dataIndex: 'error_code' }, { title: '更新时间', key: 'updated' },
];
const uuid = /^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i;
async function diagnose() {
  error.value = '';
  diagnostic.value = undefined;
  if (!uuid.test(form.activity_id.trim())) { error.value = '请输入有效的活动 UUID'; return; }
  loading.value = true;
  try {
    diagnostic.value = await adminPost<Diagnostic>('hiking/diagnostics/', {
      case_reference: form.case_reference.trim(), activity_id: form.activity_id.trim(),
    });
  } catch (cause) {
    error.value = (cause as Error).message === 'Not found.' ? '服务端暂无此活动记录' : (cause as Error).message;
  } finally { loading.value = false; }
}
let params: { job_id?: string; state?: string };
async function loadJobs(append = false) {
  error.value = '';
  if (!append) params = { job_id: jobId.value.trim() || undefined, state: jobState.value };
  if (params.job_id && !uuid.test(params.job_id)) { error.value = '请输入有效的任务 UUID'; return; }
  loading.value = true;
  try {
    const page = await adminGet<Page<Job>>('hiking/publication-jobs/', { ...params, cursor: append ? cursor.value : undefined });
    jobs.value = append ? [...jobs.value, ...page.items] : page.items;
    cursor.value = page.next_cursor;
  } catch (cause) { error.value = (cause as Error).message; }
  finally { loading.value = false; }
}
onMounted(() => { if (jobsOnly) void loadJobs(); });
</script>

<style scoped>
.filters { display: flex; align-items: flex-end; flex-wrap: wrap; gap: 12px; margin-bottom: 15px; }
.filters :deep(.ant-form-item) { margin-bottom: 0; }
.filters > .ant-input { width: min(290px, 100%); }
.filters > .ant-select { min-width: 155px; }
</style>
