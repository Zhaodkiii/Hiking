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
      </template>
      <template v-if="column.key === 'route'">{{ record.route || '等待发布线路' }}</template>
      <template v-if="column.key === 'size'">
        {{ record.real }} 真实 · {{ record.simulated }} 模拟
        <div class="muted">上限 {{ record.capacity }} 人</div>
      </template>
      <template v-if="column.key === 'mode'">
        {{ record.mode === 'follow' ? '跟随队长' : '自主徒步' }}
        <div class="muted">{{ record.count }} 人 · {{ record.speed }} m/s</div>
      </template>
      <template v-if="column.key === 'run'">
        <a-switch :aria-label="record.title + '模拟队员'" :checked="record.enabled" :loading="saving === record.id"
          :disabled="!!saving || (!record.enabled && record.real >= record.capacity)"
          checked-children="开" un-checked-children="关" @change="save(record, !record.enabled)" />
        <a-button type="link" size="small" :disabled="!!saving" @click="edit(record)">设置</a-button>
        <div class="muted">{{ record.message || (record.real >= record.capacity ? '队伍已满' : '未开启') }}</div>
      </template>
    </template>
    <template #emptyText><a-empty description="未找到进行中或已排期的多人队伍" /></template>
  </a-table>
  <div class="pager">
    <a-button :disabled="!history.length || loading" @click="previous">上一页</a-button>
    <a-button :disabled="!next || loading" @click="more">下一页</a-button>
  </div>
  <a-modal :open="!!draft" :title="draft?.title + ' · 模拟队员'" ok-text="保存" cancel-text="取消"
    :confirm-loading="!!saving" @cancel="draft = undefined" @ok="draft && save(draft, draft.enabled)">
    <a-form v-if="draft" layout="vertical">
      <a-form-item label="移动模式">
        <a-radio-group v-model:value="draft.mode">
          <a-radio-button value="follow">跟随队长</a-radio-button>
          <a-radio-button value="auto">自主徒步</a-radio-button>
        </a-radio-group>
        <p class="muted">{{ draft.mode === 'follow' ? '队长共享位置前在起点集合，之后沿线路前后分布。' : '队长不移动时，队员也会沿线路自行往返。' }}</p>
      </a-form-item>
      <a-form-item label="模拟人数">
        <a-input-number v-model:value="draft.count" :min="1" :max="20" :precision="0" />
        <span class="muted"> 最多可容纳 {{ Math.max(0, draft.capacity - draft.real) }} 名模拟队员</span>
      </a-form-item>
      <a-form-item label="基准步速（米 / 秒）">
        <a-input-number v-model:value="draft.speed" :min="0.3" :max="3" :step="0.1" />
      </a-form-item>
      <a-form-item label="模拟掉队与断联"><a-switch v-model:checked="draft.dropout" /></a-form-item>
      <a-form-item label="开启模拟队员"><a-switch v-model:checked="draft.enabled" :disabled="!draft.enabled && draft.real >= draft.capacity" /></a-form-item>
      <a-alert type="info" show-icon message="使用独立测试账号，按空位加入。需在队伍内发布线路。关闭时只移除本次模拟成员。" />
      <a-alert v-if="error" type="error" :message="error" />
    </a-form>
  </a-modal>
</template>

<script setup lang="ts">
import { onMounted, onBeforeUnmount, ref } from 'vue';
import { adminGet, adminPost, type Page } from './api';

type Team = {
  id: string; title: string; leader: string; destination: string; route: string; capacity: number;
  real: number; simulated: number; message: string; mode: 'auto' | 'follow'; enabled: boolean;
  count: number; speed: number; dropout: boolean;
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
const draft = ref<Team>();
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
function edit(row: Team) { draft.value = { ...row }; error.value = ''; }
async function save(row: Team, enabled: boolean) {
  if (saving.value) return;
  saving.value = row.id;
  try {
    const { mode, speed, count, dropout } = row;
    await adminPost(root + row.id + '/', { enabled, mode, speed, count, dropout });
    draft.value = undefined;
    await load(true);
  } catch (cause) { error.value = (cause as Error).message; }
  finally { saving.value = ''; }
}
let timer: ReturnType<typeof setInterval>;
onMounted(() => {
  void load();
  timer = setInterval(() => {
    if (!document.hidden && !draft.value && !saving.value && !loading.value) void load(true);
  }, 6000);
});
onBeforeUnmount(() => clearInterval(timer));
</script>

<style scoped>
.controls, .pager { display: flex; gap: 10px; flex-wrap: wrap; margin: 14px 0; }
.controls .ant-input-affix-wrapper { width: min(100%, 340px); }
.muted { color: var(--hiking-muted); font-size: 13px; margin-top: 5px; }
.pager { justify-content: flex-end; }
</style>
