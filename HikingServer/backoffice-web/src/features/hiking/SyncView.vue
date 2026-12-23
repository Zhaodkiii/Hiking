<template>
  <PageHeading title="徒步记录与同步" description="通过支持工单定位活动修订、文件登记和已发布版本。" />
  <a-card title="同步诊断">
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
        <a-tab-pane key="photos" tab="照片与文件">
          <a-list :data-source="diagnostic.uploads"><template #renderItem="{ item }">
            <a-list-item><a-list-item-meta :title="item.id" :description="(item.purpose === 'activity_photo' ? '照片' : '轨迹') + ' · ' + stateName(item.state) + ' · ' + dateText(item.created_at)" /></a-list-item>
          </template></a-list>
        </a-tab-pane>
        <a-tab-pane key="publications" tab="已发布版本">
          <a-list :data-source="diagnostic.publications"><template #renderItem="{ item }">
            <a-list-item>版本 {{ item.version_no }} · {{ item.uuid }}</a-list-item>
          </template></a-list>
        </a-tab-pane>
      </a-tabs>
    </template>
  </a-card>
</template>

<script setup lang="ts">
import { reactive, ref } from 'vue';
import PageHeading from './PageHeading.vue';
import { adminPost, dateText } from './api';

type Diagnostic = {
  status: string; revision: number; deleted: boolean; updated_at: string;
  publications: { uuid: string; version_no: number }[];
  uploads: { id: string; purpose: string; state: string; created_at: string }[];
};
const form = reactive({ case_reference: '', activity_id: '' });
const diagnostic = ref<Diagnostic>();
const error = ref('');
const loading = ref(false);
const labels: Record<string, string> = {
  ready: '已登记', unconfirmed: '尚未确认上传', finished: '已完成', draft: '草稿',
};
const stateName = (key: string) => labels[key] || key;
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
</script>
<style scoped>
.filters { display: flex; align-items: flex-end; flex-wrap: wrap; gap: 12px; margin-bottom: 15px; }
.filters :deep(.ant-form-item) { margin-bottom: 0; }
.filters > .ant-input { width: min(290px, 100%); }
.filters > .ant-select { min-width: 155px; }
</style>
