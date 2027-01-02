<template>
  <PageHeading title="徒步活动管理" description="按活动核对录制来源、同步记录、附件与发布版本。模拟标记依据账号关联，未知来源需人工核实。">
    <template #actions>
      <a-tag v-if="result" :color="result.environment === '生产' ? 'red' : 'blue'">{{ result.environment }} · OSS {{ result.oss }}</a-tag>
      <a-button @click="load(page)" :loading="busy">刷新</a-button>
    </template>
  </PageHeading>
  <a-card :body-style="{ padding: 0 }">
    <form @submit.prevent="load(1)" class="filters">
      <a-input v-model:value="q" placeholder="活动 UUID、用户 ID、标题或地点" allow-clear />
      <a-select v-model:value="source" :options="options(sources)" placeholder="全部来源" allow-clear />
      <a-select v-model:value="status" :options="options(states)" placeholder="全部状态" allow-clear />
      <a-range-picker v-model:value="dates" value-format="YYYY-MM-DD" :placeholder="['创建开始日期','创建结束日期']" />
      <a-button html-type="submit" type="primary">查询</a-button>
      <a-button @click="reset">重置</a-button>
    </form>
    <a-alert v-if="error" type="error" :message="error" show-icon />
    <div class="bar">
      <strong>共 {{ result?.total ?? '—' }} 条活动</strong>
      <a-button v-if="result?.can_clean" danger :disabled="!selected.length || busy" @click="review(selected)">清理预览（{{ selected.length }}）</a-button>
    </div>
    <a-table :columns="columns" :data-source="result?.items || []" :loading="busy" row-key="id"
      :row-selection="result?.can_clean ? selection : undefined" :pagination="false" :scroll="{x: 1100}">
      <template #bodyCell="{column, record}">
        <template v-if="column.key==='title'">
          <a @click="open(record.id)">{{ record.title }}</a>
          <small>{{ record.place || '未关联地点' }} · 用户 #{{ record.owner }}</small>
        </template>
        <template v-if="column.key==='source'">{{ sources[record.source] }}<small v-if="record.replay">含组队回放</small></template>
        <template v-if="column.key==='status'">
          <a-tag :color="record.status==='finished' ? 'green' : record.status==='draft' ? 'gold' : 'default'">{{ states[record.status] || record.status }}</a-tag>
          <small v-if="record.active">实时活动中</small><small v-if="record.published">关联发布版本</small>
        </template>
        <template v-if="column.key==='distance'">{{ distance(record.distance) }}</template>
        <template v-if="column.key==='files'">{{ record.photos }} / {{ record.tracks }}</template>
        <template v-if="column.key==='created'">{{ dateText(record.created) }}</template>
        <template v-if="column.key==='actions'">
          <a-button type="link" @click="open(record.id)">详情</a-button>
          <a-button v-if="result?.can_clean && record.status!=='deleted'" type="link" danger @click="review([record.id])">预览清理</a-button>
        </template>
      </template>
    </a-table>
    <a-pagination class="pager" :current="page" :total="result?.total || 0" :page-size="size"
      :page-size-options="['10','20','50']" show-size-changer @change="paginate" />
  </a-card>
  <a-drawer :open="shown" width="min(740px, 100vw)" title="活动详情" @close="close">
    <a-spin v-if="!detail" />
    <template v-else>
      <h2>{{ detail.title }} · 用户 #{{ detail.owner }}</h2>
      <a-typography-paragraph copyable>{{ detail.id }}</a-typography-paragraph>
      <a-descriptions bordered size="small" :column="2">
        <a-descriptions-item label="来源">{{ sources[detail.source] }}</a-descriptions-item>
        <a-descriptions-item label="状态">{{ states[detail.status] || detail.status }}</a-descriptions-item>
        <a-descriptions-item label="地点">{{ detail.place || detail.destination || '未关联' }}</a-descriptions-item>
        <a-descriptions-item label="里程">{{ distance(detail.distance) }}</a-descriptions-item>
        <a-descriptions-item label="开始">{{ time(detail.started) }}</a-descriptions-item>
        <a-descriptions-item label="结束">{{ time(detail.ended) }}</a-descriptions-item>
        <a-descriptions-item label="创建">{{ time(detail.created) }}</a-descriptions-item>
        <a-descriptions-item label="最近实时上报">{{ time(detail.live) }}</a-descriptions-item>
        <a-descriptions-item label="服务端版本">V{{ detail.revision }}</a-descriptions-item>
        <a-descriptions-item label="最后同步">{{ time(detail.updated) }}</a-descriptions-item>
      </a-descriptions>
      <a-tabs>
        <a-tab-pane key="files" :tab="'照片与轨迹（'+detail.files.length+'）'">
          <a-empty v-if="!detail.files.length" description="没有上传记录" />
          <a-spin v-if="drawing" />
          <ActivityMap v-if="segments.length" :segments="segments" />
          <a-image-preview-group>
            <div class="file" v-for="file in detail.files" :key="file.id">
              <a-image v-if="file.url" :src="file.url" :width="84" :height="70" style="object-fit:cover" alt="活动照片" />
              <div>{{ file.purpose==='activity_photo' ? '照片' : '轨迹' }} · {{ file.ready ? '已登记' : '未确认' }} · {{ (file.size/1024).toFixed(1) }} KB
                <small>{{ time(file.created) }} · {{ file.id }}</small>
              </div>
              <a-button v-if="file.purpose==='activity_track' && file.ready && detail.status!=='deleted'" :loading="drawing" @click="track(detail.id,file.id)">地图预览</a-button>
              <small v-else-if="!file.url">暂无预览</small>
            </div>
          </a-image-preview-group>
        </a-tab-pane>
        <a-tab-pane key="history" tab="同步历史">
          <a-list :data-source="detail.history"><template #renderItem="{item}"><a-list-item>V{{ item.revision }} · {{ item.kind==='delete'?'删除':'同步' }} · {{ time(item.created_at) }}</a-list-item></template></a-list>
        </a-tab-pane>
        <a-tab-pane key="versions" tab="已发布版本">
          <a-list :data-source="detail.versions"><template #renderItem="{item}"><a-list-item>{{ item.title }} · V{{ item.version_no }} · {{ item.uuid }}</a-list-item></template></a-list>
        </a-tab-pane>
      </a-tabs>
    </template>
  </a-drawer>
  <a-modal :open="!!preview" :title="result?.environment+' · 清理影响预览'" ok-text="确认清理" cancel-text="取消"
    :confirm-loading="saving" :ok-button-props="{ danger:true, disabled: blocked || confirmText!=='确认清理' }"
    :closable="!saving" :mask-closable="false" @cancel="cancel" @ok="clean">
    <a-alert type="warning" show-icon message="确认后活动将标记删除并同步到用户设备，组队回放将撤销。附件停止随活动提供，保留文件登记、共享 OSS 原件、地点和已发布线路。" />
    <div class="review">
      <div v-for="item in preview?.items" :key="item.id" class="row">
        用户 #{{ item.owner }} · V{{ item.revision }} · {{ item.files }} 个附件 {{ item.replay?'· 含回放':'' }}
        <small>{{ item.id }}</small><a-tag v-if="item.blocked" color="red">{{ item.blocked }}</a-tag>
      </div>
    </div>
    <p v-if="blocked">存在受保护的活动，请取消后重新选择。</p>
    <a-input v-else v-model:value="confirmText" placeholder="核对后输入“确认清理”，预览 5 分钟内有效" />
  </a-modal>
</template>
<script setup lang="ts">
import { computed, ref } from 'vue';
import { message } from 'ant-design-vue';
import { adminGet, adminPost, dateText } from './api';
import ActivityMap from './ActivityMap.vue';
import PageHeading from './PageHeading.vue';

type Row = {
  id:string; title:string; owner:number; status:string; source:string; revision:number;
  created:string; updated:string; started:string|null; ended:string|null; live:string|null;
  place:string|null; destination:string|null; distance:number|null;
};
type Detail = Row & {
  files:{id:string;purpose:string;ready:boolean;size:number;url:string|null;created:string}[];
  history:{revision:number;kind:string;created_at:string}[];
  versions:{uuid:string;title:string;version_no:number}[];
};
type Preview = {token:string; items:{id:string;owner:number;files:number;revision:number;blocked:string;replay:boolean}[]};
type Points = [number,number][][];
const root = 'hiking/activities/';
const sources:Record<string,string> = {field:'场景模拟',team:'组队模拟',phone_gps:'手机 GPS',gpx_import:'GPX 导入',unknown:'来源未知'};
const states:Record<string,string> = { draft:'草稿', recording:'录制中', paused:'已暂停', finished:'已完成', deleted:'已删除' };
const options = (set:Record<string,string>) => Object.entries(set).map(([value,label])=>({value,label}));
const time = (s:string|null) => s ? dateText(s) : '—';
const distance = (n:number|null) => n == null ? '—' : (n/1000).toFixed(2)+' km';
const columns = [
  {title:'活动与地点',key:'title',width:230},{title:'来源',key:'source'},{title:'状态',key:'status'},
  {title:'里程',key:'distance'},{title:'照片 / 轨迹',key:'files'},{title:'创建时间',key:'created',width:175},
  {title:'操作',key:'actions',width:190,fixed:'right' as const}
];
const q=ref(''), source=ref<string>(), status=ref<string>(), dates=ref<string[]>();
const page=ref(1), size=ref(20), selected=ref<string[]>([]);
const result=ref<{items:Row[];total:number;environment:string;oss:string;can_clean:boolean}>();
const busy=ref(false), error=ref(''), shown=ref(false), detail=ref<Detail>();
const segments=ref<Points>([]), drawing=ref(false);
const preview=ref<Preview>(), confirmText=ref(''), saving=ref(false);
const blocked=computed(()=>preview.value?.items.some(i=>i.blocked));
const selection=computed(()=>({
  selectedRowKeys:selected.value,
  onChange:(keys:(string|number)[])=>{selected.value=keys.map(String);},
}));
let seq=0, view=0;
async function load(next:number) {
  const id=++seq;
  busy.value=true; error.value=''; selected.value=[];
  try {
    const data=await adminGet<NonNullable<typeof result.value>>(root,{
      page:next,size:size.value,q:q.value,source:source.value,status:status.value,
      start:dates.value?.[0],end:dates.value?.[1]
    });
    if(id===seq){result.value=data;page.value=next;}
  } catch(e){ if(id===seq){error.value=(e as Error).message;result.value=undefined;} }
  finally { if(id===seq) busy.value=false; }
}
function reset(){ q.value='';dates.value=source.value=status.value=undefined;load(1); }
function paginate(n:number,s:number){const next=s===size.value?n:1;size.value=s;load(next);}
function close(){view++;shown.value=false;detail.value=undefined;segments.value=[];drawing.value=false;}
async function open(id:string){
  close();shown.value=true;
  const ticket=view;
  try {
    const data=await adminGet<Detail>(root+id+'/');
    if(ticket===view) detail.value=data;
  } catch(e){if(ticket===view){close();message.error((e as Error).message);}}
}
async function track(id:string,file:string){
  const ticket=view;
  segments.value=[];drawing.value=true;
  try {
    const data=await adminGet<{segments:Points}>(root+id+'/tracks/'+file+'/');
    if(ticket!==view)return;
    segments.value=data.segments;
    if(!segments.value.length)message.info('轨迹没有可显示的坐标');
  }catch(e){if(ticket===view)message.error((e as Error).message);}
  finally{if(ticket===view)drawing.value=false;}
}
async function review(ids:string[]){
  confirmText.value='';
  try{ preview.value=await adminPost<Preview>(root+'review/',{ids}); }
  catch(e){message.error((e as Error).message);}
}
function cancel(){if(!saving.value)preview.value=undefined;}
async function clean(){
  if(!preview.value || blocked.value || saving.value || confirmText.value!=='确认清理')return;
  saving.value=true;
  try{
    const {count}=await adminPost<{count:number}>(root+'clean/',{
      ids:preview.value.items.map(i=>i.id),token:preview.value.token,confirm:confirmText.value
    });
    message.success('已标记删除 '+count+' 条活动');
    await load(1);
  }catch(e){message.error((e as Error).message);}
  finally{saving.value=false;cancel();}
}
load(1);
</script>
<style scoped>
.filters,.bar,.file {display:flex;align-items:center;flex-wrap:wrap;gap:12px}
.filters {padding:20px 20px 0}
.filters :deep(.ant-input-affix-wrapper){width:min(100%,290px)}
.filters :deep(.ant-select){width:140px}
.bar {padding:18px 20px;justify-content:space-between}
.pager {padding:18px;text-align:right}
small {display:block;color:var(--hiking-muted,#667085);margin-top:4px;overflow-wrap:anywhere}
.file,.row {padding:14px 0;border-bottom:1px solid #e6ebef}
.review {max-height:40vh;overflow:auto;margin:12px 0}
</style>
