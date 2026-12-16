<template>
  <PageHeading title="举报与申诉" description="查看案件证据、记录处理原因并追踪结果。">
    <template #actions><RouterLink v-if="auth.hasPermission('map_chat.moderate')" to="/map-chat?tab=cases">处理聊天举报 ›</RouterLink></template>
  </PageHeading>
  <a-card v-if="auth.hasPermission('hiking:plans:moderate')" title="出发计划举报">
    <a-space wrap class="controls">
      <a-select v-model:value="state" aria-label="案件状态" :options="options" @change="load()" />
      <a-button :loading="loading" @click="load()">刷新</a-button>
    </a-space>
    <a-alert v-if="error" show-icon type="error" :message="error" />
    <a-table :data-source="rows" :columns="columns" :loading="loading" :pagination="false" row-key="id" :scroll="{ x: 530 }">
      <template #bodyCell="{ column, record }">
        <template v-if="column.key === 'title'"><a-button type="link" @click="openCase(record)">{{ record.plan_title || '未命名计划' }}</a-button></template>
        <template v-if="column.key === 'status'"><a-tag :color="record.state === 'open' ? 'orange' : 'green'">{{ labels[record.state] }}</a-tag></template>
        <template v-if="column.key === 'time'">{{ dateText(record.created_at) }}</template>
      </template>
      <template #emptyText><a-empty description="此状态暂无计划举报" /></template>
    </a-table>
    <a-button v-if="cursor" class="controls" :loading="loading" @click="load(true)">加载更多</a-button>
  </a-card>
  <a-modal :open="!!selected" title="计划举报详情" @cancel="selected = undefined">
    <template v-if="selected">
      <a-descriptions :column="1">
        <a-descriptions-item label="案件号">{{ selected.id }}</a-descriptions-item>
        <a-descriptions-item label="计划">{{ selected.plan_title }}</a-descriptions-item>
        <a-descriptions-item label="举报说明">{{ selected.detail || '无补充说明' }}</a-descriptions-item>
        <a-descriptions-item label="状态">{{ labels[selected.state] }}</a-descriptions-item>
        <a-descriptions-item v-if="selected.resolution" label="处理原因">{{ selected.resolution }}</a-descriptions-item>
      </a-descriptions>
      <a-form v-if="selected.state === 'open'" layout="vertical">
        <a-form-item label="处置方式">
          <a-radio-group v-model:value="decision"><a-radio value="dismiss">驳回</a-radio><a-radio value="hide">隐藏计划</a-radio></a-radio-group>
        </a-form-item>
        <a-alert v-if="decision === 'hide'" show-icon type="warning" class="controls"
          :message="['confirmed','scheduled'].includes(selected.plan_lifecycle) ? '隐藏后同时取消计划。' : '隐藏后会撤销计划邀请。'" />
        <a-form-item label="处理原因"><a-textarea v-model:value="reason" :maxlength="300" /></a-form-item>
      </a-form>
      <a-alert v-if="modalError" type="error" show-icon :message="modalError" />
    </template>
    <template #footer>
      <a-button @click="selected = undefined">关闭</a-button>
      <a-button v-if="selected?.state === 'open'" type="primary" :danger="decision === 'hide'" :disabled="!reason.trim()" :loading="saving" @click="submit">
        {{ decision === 'dismiss' ? '驳回举报' : ['confirmed','scheduled'].includes(selected.plan_lifecycle) ? '隐藏并取消计划' : '隐藏计划' }}
      </a-button>
    </template>
  </a-modal>
</template>

<script setup lang="ts">
import { onMounted, ref } from 'vue';
import { message } from 'ant-design-vue';
import { useAuthStore } from '../../stores/auth';
import PageHeading from './PageHeading.vue';
import { adminGet, adminPost, dateText, type Page } from './api';

interface PlanCase {
  id: string; plan_title: string; state: string; detail: string; plan_lifecycle: string;
  resolution: string; created_at: string; category: string;
}
const auth = useAuthStore();
const root = 'hiking-plan-reports/';
const rows = ref<PlanCase[]>([]);
const cursor = ref<string | null>();
const state = ref('open');
const loading = ref(false);
const saving = ref(false);
const error = ref('');
const modalError = ref('');
const selected = ref<PlanCase>();
const decision = ref('dismiss');
const reason = ref('');
const labels: Record<string, string> = { open: '待处理', resolved: '已处置', dismissed: '已驳回' };
const options = Object.entries(labels).map(([value, label]) => ({ value, label }));
const columns = [{ key: 'title', title: '计划' }, { dataIndex: 'category', title: '举报类别' }, { key: 'status', title: '状态' }, { key: 'time', title: '收到时间' }];
let generation = 0;
async function load(append = false) {
  const request = ++generation;
  error.value = '';
  loading.value = true;
  try {
    const page = await adminGet<Page<PlanCase>>(root, { state: state.value, cursor: append ? cursor.value : undefined });
    if (request !== generation) return;
    rows.value = append ? [...rows.value, ...page.items] : page.items;
    cursor.value = page.next_cursor;
  } catch (cause) { if (request === generation) error.value = (cause as Error).message; }
  finally { if (request === generation) loading.value = false; }
}
async function openCase(row: PlanCase) {
  selected.value = row;
  reason.value = modalError.value = '';
  decision.value = 'dismiss';
  try {
    const result = await adminGet<PlanCase>(root + row.id + '/');
    if (selected.value?.id === row.id) selected.value = result;
  } catch (cause) { modalError.value = (cause as Error).message; }
}
async function submit() {
  if (!selected.value || !reason.value.trim() || saving.value) return;
  saving.value = true;
  modalError.value = '';
  try {
    selected.value = await adminPost<PlanCase>(root + selected.value.id + '/', { action: decision.value, reason: reason.value.trim() });
    message.success('审核结果已保存');
    await load();
  } catch (cause) { modalError.value = (cause as Error).message; }
  finally { saving.value = false; }
}
onMounted(() => { if (auth.hasPermission('hiking:plans:moderate')) void load(); });
</script>

<style scoped>
.controls { margin: 0 0 12px; }
</style>
