<template>
  <PageHeading title="公开资源刷新" description="核对线路和目的地的变更。刷新只要求重新读取，不改变访问权限或删除已下载文件。">
    <template #actions><a-button :loading="loading" @click="load()">刷新列表</a-button></template>
  </PageHeading>
  <a-space direction="vertical" size="large" style="width:100%">
    <a-alert v-if="error" type="error" show-icon :message="error"/>
    <a-alert v-if="data" :type="data.failed_count ? 'warning' : 'info'" show-icon
      :message="'终端在下次对账时获取事件，离线设备状态未知。' + (data.consumers.length ? '接入目标：' + data.consumers.join('、') + '，待处理失败 ' + data.failed_count + ' 项。' : '未启用外部投递。')"/>
    <a-card title="查询资源">
      <form class="query" @submit.prevent="load()">
        <a-input v-model:value="target" allow-clear aria-label="资源 UUID" placeholder="输入线路或目的地 UUID，留空查看最近事件"/>
        <a-button type="primary" html-type="submit" :loading="loading">查询</a-button>
      </form>
    </a-card>
    <a-card v-if="data?.requests.length" title="待复核的单项刷新">
      <a-list :data-source="data.requests">
        <template #renderItem="{item}">
          <a-list-item>
            <a-list-item-meta :title="'#' + item.id + ' · ' + label(item.operation) + ' · ' + item.target" :description="dateText(item.created_at)"/>
            <a-space>
              <a-popconfirm v-if="item.can_approve" title="仅对这一项按当前可见性重发通知，确认签发？" @confirm="run('approve', item.id)">
                <a-button :disabled="loading" type="primary">批准</a-button>
              </a-popconfirm>
              <span v-else>等待其他管理员复核</span>
              <a-popconfirm title="取消这张工单？" @confirm="run('cancel', item.id)">
                <a-button :disabled="loading">取消工单</a-button>
              </a-popconfirm>
            </a-space>
          </a-list-item>
        </template>
      </a-list>
    </a-card>
    <a-card title="变更事件">
      <a-table :data-source="data?.events || []" row-key="event_id" :pagination="false" :loading="loading" :scroll="{x:920}">
        <a-table-column title="资源" key="resource">
          <template #default="{record}">{{record.target.kind === 'route' ? '线路' : '目的地'}} · #{{record.event_id}}<br/><code>{{record.target.id}}</code></template>
        </a-table-column>
        <a-table-column title="操作" key="action">
          <template #default="{record}"><a-tag :color="record.operation==='deny'?'red':'blue'">{{ label(record.operation) }}</a-tag><br/>{{dateText(record.occurred_at)}}</template>
        </a-table-column>
        <a-table-column title="投递进度" key="delivery">
          <template #default="{record}">
            <div v-if="!record.deliveries.length">已写入终端变更流</div>
            <div v-for="task in record.deliveries" :key="task.id">
              {{ task.region || "未标注地区" }} · {{ task.consumer }} · {{ label(task.state) }}（{{ task.attempts }} 次）{{ task.error_code }}
              <a-button v-if="task.state==='failed'" type="link" :disabled="loading" @click="run('retry',task.id)">单独重试</a-button>
            </div>
          </template>
        </a-table-column>
        <a-table-column title="管理" key="submit">
          <template #default="{record}">
            <div v-if="record.impact">关联线路 {{record.impact.related_routes}} 条 · 投递目标 {{record.impact.consumers}} 个</div>
            <a-popconfirm :title="record.operation==='deny' ? '复核后重新通知停用。离线设备数量未知。' : '申请刷新该资源及关联列表？需另一名管理员复核。'" @confirm="run('request',record.event_id)">
              <a-button :disabled="loading" size="small">{{record.operation==='deny' ? '申请重发限制' : '申请刷新'}}</a-button>
            </a-popconfirm>
          </template>
        </a-table-column>
      </a-table>
      <a-button v-if="hasMore" :loading="loading" @click="load(true)">加载更多</a-button>
    </a-card>
  </a-space>
</template>
<script setup lang="ts">
import {onMounted, ref} from 'vue';
import {message} from 'ant-design-vue';
import {adminGet, adminPost, dateText} from './api';
import PageHeading from './PageHeading.vue';

interface Feed {
  consumers: string[]; failed_count: number;
  events: {event_id: string; target: {kind:string;id:string}; occurred_at:string; operation:string;
    impact:{related_routes:number;consumers:number};
    deliveries:{id:number;consumer:string;region:string;state:string;attempts:number;error_code:string}[]}[];
  requests: {id:number;target:string;operation:string;created_at:string;can_approve:boolean}[];
}
const labels:Record<string,string>={invalidate:'重新校验',deny:'停止展示',restore:'重新开放',queued:'等待发送',sending:'发送中',sent:'已投递',superseded:'已有新限制，停止投递',failed:'失败'};
const label=(key:string)=>labels[key] ?? key;
const path='hiking/cache-events/';
const target=ref(''), error=ref(''), data=ref<Feed>(), loading=ref(false), hasMore=ref(false);
let activeTarget='';
async function load(more=false) {
  if(loading.value) return;
  loading.value=true; error.value='';
  const filter=more ? activeTarget : target.value.trim();
  const before=more ? data.value?.events.at(-1)?.event_id : undefined;
  try {
    const next=await adminGet<Feed>(path,{target:filter || undefined,before});
    activeTarget=filter;
    hasMore.value=next.events.length===50;
    if(more && data.value) next.events=[...data.value.events,...next.events];
    data.value=next;
  } catch(e) { error.value=e instanceof Error ? e.message : '读取失败'; }
  finally { loading.value=false; }
}
async function run(action:string,id:number|string) {
  if(loading.value) return;
  loading.value=true;error.value='';
  try {
    await adminPost(path,{action,id,...(action==='request'?{request_id:crypto.randomUUID()}: {})});
    message.success('操作已记录');
  } catch(e) { error.value=e instanceof Error ? e.message : '操作失败，请核对工单状态';return; }
  finally { loading.value=false; }
  await load();
}
onMounted(()=>load());
</script>
<style scoped>
.query{display:flex;gap:12px;max-width:680px}
code{font-size:12px;user-select:all}
</style>
