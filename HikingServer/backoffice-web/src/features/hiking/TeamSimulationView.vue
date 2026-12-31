<template>
  <form class="controls" @submit.prevent="search">
    <a-input v-model:value="term" allow-clear placeholder="队名、队长、地点、线路或队伍 ID" aria-label="搜索队伍" />
    <a-button type="primary" html-type="submit">查询</a-button>
    <a-button @click="load()">刷新</a-button>
  </form>
  <a-alert v-if="error" type="error" show-icon :message="error" />
  <a-table row-key="id" :columns="columns" :data-source="rows" :loading="loading" :pagination="false" :scroll="{ x: 810 }">
    <template #bodyCell="{column, record}">
      <template v-if="column.key === 'name'">
        <strong>{{ record.title || '未命名队伍' }}</strong>
        <div class="muted">{{ record.leader }} · {{ record.destination || '未指定地点' }}</div>
        <span v-if="record.needs_confirmation" class="warning">集合前需确认成行</span>
      </template>
      <template v-if="column.key === 'route'">{{ record.route || '等待发布线路' }}</template>
      <template v-if="column.key === 'size'">
        {{ record.real }} 真实 · {{ record.simulated }} 模拟
        <div class="muted">上限 {{ record.capacity }} 人</div>
      </template>
      <template v-if="column.key === 'mode'">
        <a-select :value="record.mode" :aria-label="record.title + '模拟方式'" :disabled="!!saving"
          :options="modes" style="width: 120px" @change="save(record, record.enabled, $event)" />
      </template>
      <template v-if="column.key === 'run'">
        <a-switch :aria-label="record.title + '模拟队员'" :checked="record.enabled" :loading="saving === record.id"
          :disabled="!!saving || (!record.enabled && record.real >= record.capacity)"
          checked-children="开" un-checked-children="关" @change="save(record, !record.enabled)" />
        <div class="muted">{{ record.message || (record.real >= record.capacity ? '队伍已满' : '未开启') }}</div>
      </template>
    </template>
    <template #emptyText><a-empty description="未找到进行中或已排期的多人队伍" /></template>
  </a-table>
  <div class="pager">
    <a-button :disabled="!history.length || loading" @click="previous">上一页</a-button>
    <a-button :disabled="!next || loading" @click="more">下一页</a-button>
  </div>
</template>

<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref } from 'vue';
import { adminGet, adminPost, type Page } from './api';

type Team = {
  id: string; title: string; leader: string; destination: string; route: string; capacity: number;
  real: number; simulated: number; message: string; mode: 'auto' | 'follow'; enabled: boolean;
  needs_confirmation: boolean;
};
const columns = [
  { title: '队伍 / 队长', key: 'name' }, { title: '队伍线路', key: 'route' },
  { title: '成员', key: 'size', width: 155 }, { title: '模拟方式', key: 'mode', width: 145 },
  { title: '模拟队员', key: 'run', width: 220 },
];
const root = 'hiking/team-simulations/';
const rows = ref<Team[]>([]);
const term = ref('');
const loading = ref(false);
const saving = ref('');
const modes = [
  { value: 'follow', label: '跟随队长' },
  { value: 'auto', label: '自主徒步' },
];
const error = ref('');
const next = ref<string | null>();
const history = ref<string[]>([]);
let cursor = '';
let query = '';
let generation = 0;
async function load(silent = false) {
  const request = ++generation;
  if (!silent) loading.value = true;
  try {
    const result = await adminGet<Page<Team>>(root, { q: query, cursor: cursor || undefined });
    if (generation !== request) return;
    rows.value = result.items;
    next.value = result.next_cursor;
    error.value = '';
  } catch (cause) {
    if (generation === request) error.value = (cause as Error).message;
  } finally {
    if (generation === request) loading.value = false;
  }
}
function search() { query = term.value.trim(); cursor = ''; history.value = []; void load(); }
function previous() { cursor = history.value.pop() || ''; void load(); }
function more() { if (next.value) { history.value.push(cursor); cursor = next.value; void load(); } }
async function save(row: Team, enabled: boolean, mode: unknown = row.mode) {
  if (mode !== 'follow' && mode !== 'auto') return;
  if (saving.value) return;
  saving.value = row.id;
  try {
    await adminPost(root + row.id + '/', { enabled, mode });
    await load(true);
  } catch (cause) { error.value = (cause as Error).message; }
  finally { saving.value = ''; }
}
let timer: ReturnType<typeof setInterval>;
onMounted(() => {
  void load();
  timer = setInterval(() => {
    if (!document.hidden && !saving.value && !loading.value) void load(true);
  }, 6000);
});
onBeforeUnmount(() => clearInterval(timer));
</script>

<style scoped>
.controls, .pager { display: flex; gap: 10px; flex-wrap: wrap; margin: 14px 0; }
.controls .ant-input-affix-wrapper { width: min(100%, 340px); }
.muted { color: var(--hiking-muted); font-size: 13px; margin-top: 5px; }
.pager { justify-content: flex-end; }
.warning { color: #ad5800; font-size: 12px; }
</style>
