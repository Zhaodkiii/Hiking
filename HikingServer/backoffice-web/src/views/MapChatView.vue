<script setup lang="ts">
import { computed, ref, watch } from 'vue';
import { useRoute } from 'vue-router';
import PageHeading from '../features/hiking/PageHeading.vue';
import { message } from 'ant-design-vue';
import http from '../api/http';
import { useAuthStore } from '../stores/auth';

type Tab = 'rooms' | 'cases' | 'audits';
type Place = { id: string; name: string; revision: number; enabled: boolean; point: { lon: number; lat: number } };
type Row = {
  places?: Place[];
  room_id?: string; case_id?: string; id?: string; title?: string; state: string; revision: number;
  category?: string; detail?: string; excerpt?: string; appeal?: string; action?: string;
  subject_id?: string; created_at?: string; reason?: string; assignee_id?: string;
  image_enabled?: boolean; avatar_enabled?: boolean; presence_enabled?: boolean;
};
type Page = { items: Row[]; next_cursor: string | null };
type Action = { label: string; path: string; patch?: boolean; data?: Record<string, unknown>; row: Row };
const auth = useAuthStore();
const root = '/api/admin/v1/map-chat/';
const tabs = ([
  ['rooms', '地点聊天室', 'manage'], ['cases', '举报与申诉', 'moderate'], ['audits', '操作审计', 'audit'],
] as const).filter(t => auth.user?.is_superuser || auth.hasPermission('map_chat.' + t[2]));
const requestedTab = useRoute().query.tab;
const tab = ref<Tab | undefined>(tabs.find(([key]) => key === requestedTab)?.[0] || tabs[0]?.[0]);
const rows = ref<Row[]>([]);
const next = ref<string | null>(null);
const filter = ref('');
const busy = ref(false);
const saving = ref(false);
const pending = ref<Action>();
const reason = ref('');
const place = ref({ name: '', lon: 0, lat: 0 });
const states: Record<string,string> = { open:'开放', read_only:'只读', closed:'已关闭', archived:'已归档',
  pending:'待领取', claimed:'处理中', appealed:'待复核', resolved:'已结案' };
const options = computed(() => (tab.value === 'rooms' ? ['open','read_only','closed','archived'] :
  ['pending','claimed','appealed','resolved']).map(value => ({ label: states[value], value })));
const features = [
  ['image_enabled','图片'], ['presence_enabled','匿名统计'], ['avatar_enabled','现场头像'],
] as const;
let epoch = 0;
async function load(more = false) {
  if (!tab.value) return;
  const generation = ++epoch;
  busy.value = true;
  if (!more) { rows.value = []; next.value = null; }
  try {
    const page = await http.get<unknown,Page>(root + tab.value + '/', {
      params: { state: filter.value || undefined, cursor: more ? next.value : undefined, limit: 30 },
    });
    if (epoch !== generation) return;
    rows.value = more ? [...rows.value, ...page.items] : page.items;
    next.value = page.next_cursor;
  } catch (e) { message.error((e as Error).message); }
  finally { if (epoch === generation) busy.value = false; }
}
watch(tab, () => { filter.value = ''; void load(); }, { immediate: true });
function ask(row: Row, label: string, path: string, data = {}, patch = false) {
  reason.value = '';
  place.value = { name: '', lon: 0, lat: 0 };
  pending.value = { row, label, path, data, patch };
}
function editPlace(mark: Place) {
  ask({ state: 'active', revision: mark.revision }, '编辑地标', 'places/'+mark.id+'/', {}, true);
  place.value = { name: mark.name, ...mark.point };
}
function togglePlace(mark: Place) {
  ask({ state: 'active', revision: mark.revision }, mark.enabled?'停用地标':'启用地标',
      'places/'+mark.id+'/', { enabled: !mark.enabled }, true);
}
async function submit() {
  const item = pending.value;
  if (!item || !reason.value.trim() || saving.value) return;
  saving.value = true;
  const send = (path: string, data: object, patch = false) => {
    const key = crypto.randomUUID();
    return http.request<unknown, {token: string; affected_count: number; id: string}>({
      url: root + path, method: patch ? 'PATCH' : 'POST', headers: {'Idempotency-Key': key},
      data: { expected_revision: item.row.revision, request_id: key, reason: reason.value.trim(), ...data },
    });
  };
  try {
    const data = { ...item.data };
    if (item.path.endsWith('/resume/')) {
      const preview = await send(item.path.replace('/resume/', '/preview/'), { action: 'resume' });
      if (!window.confirm('恢复后可见消息约 ' + preview.affected_count + ' 条，确认恢复？')) return;
      data.token = preview.token;
    }
    if (item.path.endsWith('/places/') || item.label === '编辑地标') {
      const { name, lon, lat } = place.value;
      data.name = name; data.point = { lon, lat };
    }
    const result = await send(item.path, data, item.patch);
    if (item.path === 'restrictions/') {
      message.success('已禁言 24 小时，限制编号 ' + result.id, 10);
    } else { message.success('已完成' + item.label); }
    pending.value = undefined;
    await load();
  } catch (e) { message.error((e as Error).message); }
  finally { saving.value = false; }
}
function revoke(id: string) {
  if (/^[0-9a-f-]{36}$/i.test(id.trim())) {
    ask({ revision: 1, state: 'active' }, '解除限制', 'restrictions/' + id.trim() + '/revoke/');
  } else { message.warning('请填写有效的限制编号'); }
}
</script>

<template>
  <PageHeading title="地图互动" description="管理地点聊天室、现场可见性和聊天治理。" />
  <a-card>
    <a-empty v-if="!tab" description="当前账号没有聊天室管理权限" />
    <template v-else>
      <a-tabs v-model:activeKey="tab">
        <a-tab-pane v-for="t in tabs" :key="t[0]" :tab="t[1]" />
      </a-tabs>
      <a-space wrap>
        <a-select v-if="tab !== 'audits'" v-model:value="filter" style="width:150px"
                  :options="[{label:'全部状态',value:''},...options]" @change="load(false)" />
        <a-button :loading="busy" @click="load(false)">刷新</a-button>
        <a-input-search v-if="tab === 'cases'" placeholder="限制编号" enter-button="解除限制" @search="revoke" />
      </a-space>
      <a-list :data-source="rows" :loading="busy">
        <template #renderItem="{item: row}">
          <a-list-item>
            <div class="record">
              <div>
                <strong>{{ row.title || row.category || row.action }}</strong>
                <a-tag v-if="row.state" class="status">{{ states[row.state] || row.state }}</a-tag>
                <p>{{ row.room_id || row.case_id || row.subject_id }}</p>
                <small v-if="row.created_at">{{ new Date(row.created_at).toLocaleString() }}</small>
                <div v-for="mark in row.places" :key="mark.id">
                  {{ mark.name }} · {{ mark.enabled ? '已启用' : '已停用' }}
                  <a-button size="small" type="link" @click="editPlace(mark)">编辑</a-button>
                  <a-button size="small" type="link" @click="togglePlace(mark)">{{ mark.enabled?'停用':'启用' }}</a-button>
                </div>
                <p v-if="row.reason">原因 · {{ row.reason }}</p>
                <p v-if="row.detail">举报 · {{ row.detail }}</p>
                <p v-if="row.excerpt">消息 · {{ row.excerpt }}</p>
                <p v-if="row.appeal">申诉 · {{ row.appeal }}</p>
              </div>
              <a-space v-if="tab === 'rooms'" wrap>
                <a-button v-for="[key,label] in features" :key="key" size="small"
                  @click="ask(row,(row[key]?'关闭':'开启') + label,'rooms/'+row.room_id+'/',{[key]:!row[key]},true)">
                  {{ label }} · {{ row[key] ? '已开启' : '已关闭' }}
                </a-button>
                <a-button @click="ask(row,'添加地标','rooms/'+row.room_id+'/places/')">添加地标</a-button>
                <a-button v-if="row.state==='open'" @click="ask(row,'设为只读','rooms/'+row.room_id+'/',{state:'read_only'},true)">设为只读</a-button>
                <a-button v-if="['closed','read_only'].includes(row.state)" @click="ask(row,'恢复开放','rooms/'+row.room_id+'/resume/')">恢复开放</a-button>
                <a-button v-if="['open','read_only'].includes(row.state)" danger @click="ask(row,'关闭聊天室','rooms/'+row.room_id+'/',{state:'closed'},true)">关闭</a-button>
              </a-space>
              <template v-if="tab==='cases'">
                <a-button v-if="['pending','appealed'].includes(row.state)" @click="ask(row,'领取案件','cases/'+row.case_id+'/claim/')">领取</a-button>
                <a-space v-else-if="row.state==='claimed' && row.detail !== undefined" wrap>
                  <a-button @click="ask(row,'驳回','cases/'+row.case_id+'/resolve/',{action:'dismiss'})">驳回</a-button>
                  <a-button @click="ask(row,'本群禁言一天','restrictions/',{case_id:row.case_id,scope:'room_mute'})">本群禁言一天</a-button>
                  <a-button danger @click="ask(row,'下架消息并结案','cases/'+row.case_id+'/resolve/',{action:'hide'})">下架并结案</a-button>
                </a-space>
              </template>
            </div>
          </a-list-item>
        </template>
      </a-list>
      <a-button v-if="next" :loading="busy" @click="load(true)">加载更多</a-button>
    </template>
    <a-modal :open="!!pending" :title="pending?.label" :confirm-loading="saving" :ok-button-props="{ disabled: !reason.trim() }"
             @cancel="pending=undefined" @ok="submit">
      <a-space v-if="pending?.path.endsWith('/places/') || pending?.label === '编辑地标'" direction="vertical">
        <a-input v-model:value="place.name" placeholder="公开地标名称" />
        经度 <a-input-number v-model:value="place.lon" :min="-180" :max="180" />
        纬度 <a-input-number v-model:value="place.lat" :min="-90" :max="90" />
      </a-space>
      <a-textarea v-model:value="reason" :maxlength="255" placeholder="填写处理原因，将写入操作审计" :rows="3" />
    </a-modal>
  </a-card>
</template>
<style scoped>
.record{display:flex;align-items:center;justify-content:space-between;gap:16px;flex-wrap:wrap;width:100%}
.record p{margin:4px 0;color:#586477;overflow-wrap:anywhere}
.status{margin-left:10px}
</style>
