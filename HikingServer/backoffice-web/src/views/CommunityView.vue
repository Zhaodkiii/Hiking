<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { message } from 'ant-design-vue'
import http from '../api/http'
import { fetchUserDetail, type AdminUserDetail } from '../api/modules/users'
import { useAuthStore } from '../stores/auth'
import { adminGet, dateText } from '../features/hiking/api'

const auth=useAuthStore(), route=useRoute()
const can=(key:string)=>auth.hasPermission('community:'+key)
const hasRoutes=auth.hasPermission('hiking:destinations:view')
const tabs=computed(()=>[
  ['members','用户概览','view'],['creators','创作者','view'],
  ['reports','举报处理','moderate'],['medals','勋章管理','operate'],['analytics','增长与留存','analytics']
].filter(t=>can(t[2]!)))
const labels:Record<string,string>={hide:'隐藏主页',publish:'限制发布',social:'限制新增关注',creator:'认证与推荐',medal:'调整勋章',dismiss:'驳回举报',confirm:'举报成立',revoke:'解除限制',profile:'主页',avatar:'头像',nickname:'昵称',bio:'简介',route:'线路',photo:'照片'}
const section=computed(()=>String(route.params.section)), id=computed(()=>Number(route.params.uid))
const provider=ref(''),q=ref(''),filter=ref(''),status=ref('pending'),page=ref(1)
type Row=Record<string,any>
const data=ref<Row>({}), rows=ref<Row[]>([]), busy=ref(false), error=ref('')
const security=ref<AdminUserDetail>(), mode=ref('overview'), editing=ref(false), saving=ref(false)
const form=ref<Row>({}),endpoint=ref(''), total=ref(0)
const isList=computed(()=>['members','creators'].includes(section.value))
let seq=0
async function load(n=1){
  const run=++seq
  busy.value=true; error.value=''; page.value=n
  const detail=section.value==='detail'
  try{
    if(detail && mode.value==='security'){
      const value=await fetchUserDetail(id.value)
      if(run===seq) security.value=value
      return
    }
    const part=detail && ['followers','following'].includes(mode.value)?mode.value:section.value
    const result=await adminGet<Row>('community/'+part+'/'+(detail?id.value+'/':''),{page:n,provider:provider.value,q:q.value,filter:filter.value,status:status.value})
    if(run!==seq)return
    if(part===section.value)data.value=result
    rows.value=result.items||[];total.value=result.total||0
  }catch(e){if(run===seq)error.value=(e as Error).message}
  finally{if(run===seq)busy.value=false}
}
watch(()=>route.fullPath,()=>{
  mode.value='overview';provider.value='';q.value='';filter.value=''
  security.value=undefined;data.value={};rows.value=[];editing.value=false;total.value=0;void load()
},{immediate:true})
function choose(key:string){mode.value=key;rows.value=[];total.value=0;void load()}
function edit(action:string,row:Row=data.value){
  endpoint.value=action==='medal'?'medals/'+row.slot:section.value==='reports'?'reports/'+row.id:'members/'+id.value
  form.value={action,reason:'',revision:action==='revoke'?row.id:row.revision}
  if(action==='creator')Object.assign(form.value,{verified:row.verified,recommended:row.recommended})
  if(action==='medal')Object.assign(form.value,{enabled:row.enabled,threshold:row.threshold,title:row.title})
  if(['hide','social','publish'].includes(action))form.value.days=7
  editing.value=true
}
async function submit(){
  saving.value=true
  try{
    await http.post('/api/admin/v1/community/'+endpoint.value+'/',form.value)
    editing.value=false;message.success('操作已记录');await load(page.value)
  }catch(e){message.error((e as Error).message)}
  finally{saving.value=false}
}
const stats=computed(()=>section.value==='analytics'?
  [['用户总数',data.value.total],['今日注册',rows.value[0]?.joined],['今日登录',rows.value[0]?.logins],['公开创作者',data.value.creators]]:
  [['公开线路',data.value.works],['被收藏',data.value.likes],['粉丝',data.value.fans],['关注',data.value.follows],['公开照片',data.value.photos]])
const days=computed(()=>rows.value.slice().reverse())
const peak=computed(()=>Math.max(1,...days.value.map(r=>Math.max(r.joined,r.logins))))
const metricKeys=['date','joined','logins','routes','d1','d7','d30']
const titles=['日期','新增用户','成功登录人数','公开线路最近更新','次日','7 日','30 日']
</script>
<template>
<section class="community">
<header><h2>用户运营</h2><a-button @click="load(page)">刷新</a-button></header>
<a-space wrap><RouterLink v-for="t in tabs" :key="t[0]" :to="'/community/'+t[0]"><a-button :type="section===t[0]?'primary':'text'">{{t[1]}}</a-button></RouterLink></a-space>
<a-alert v-if="error" :message="error" show-icon type="error"/>
<a-spin :spinning="busy">
<div class="stack">
<a-space v-if="isList" wrap>
  <a-input-search v-model:value="q" style="width:290px" placeholder="用户 ID、徒步昵称或线路名称" enter-button="查询" @search="load()"/>
  <a-select v-model:value="provider" style="width:145px" @change="load()" :options="[{value:'',label:'全部登录方式'},{value:'device',label:'设备账号'},{value:'phone',label:'手机号'},{value:'email',label:'邮箱'},{value:'apple',label:'Apple'},{value:'google',label:'Google'}]"/>
  <a-select v-model:value="filter" style="width:150px" @change="load()" :options="[{value:'',label:'全部用户'},{value:'public',label:'主页公开'},{value:'recommended',label:'已推荐'},{value:'restricted',label:'限制中'}]"/>
  <span>共 {{total}} 人</span>
</a-space>
<template v-if="section==='detail' && data.id">
<a-card>
<header><a-space><a-avatar :size="60" :src="data.avatar">{{data.nickname?.slice(0,1)}}</a-avatar>
<div><h2>{{data.nickname}} <a-tag v-if="data.verified" color="blue">已认证</a-tag><a-tag v-if="data.recommended" color="green">推荐</a-tag></h2>
#{{data.id}} · {{data.active?'正常':'已停用'}} · {{data.visible?'主页公开':data.requested?'管理员隐藏':'仅本人可见'}}</div></a-space>
<a-space wrap>
<a-button v-if="hasRoutes" @click="choose('preview')">访客预览</a-button>
<RouterLink v-if="hasRoutes" :to="'/routes?owner_id='+id"><a-button>全部作品</a-button></RouterLink>
</a-space></header>
<p v-if="data.violations!=null">已成立举报 {{data.violations}} 次</p><p>{{data.bio||'暂无可显示的简介'}}</p>
<div class="stats"><a-statistic v-for="s in stats" :key="s[0]" :title="s[0]" :value="s[1]??'—'"/></div>
</a-card>
<a-space wrap>
<a-button @click="choose('overview')">用户概览</a-button>
<template v-if="can('relations')"><a-button @click="choose('followers')">粉丝</a-button><a-button @click="choose('following')">关注</a-button></template>
<a-button v-if="auth.hasPermission('menu:users:list')" @click="choose('security')">账号安全</a-button>
<a-button v-if="can('moderate')" @click="choose('history')">处理记录</a-button>
</a-space>
<a-card v-if="mode==='overview'" title="资料与权限">
<p>注册于 {{dateText(data.joined)}} · 主页默认公开，用户可以设为私密。</p>
<a-space wrap>
<template v-if="can('moderate')">
<a-button v-for="key in ['hide','publish','social']" :key="key" @click="edit(key)">{{labels[key]}}</a-button>
</template>
<a-button v-if="data.revision && can('operate')" @click="edit('creator')">认证与推荐</a-button>
</a-space>
<div v-for="r in data.history?.filter((item:Row)=>!item.revoked && Date.parse(item.expires)>Date.now())" :key="r.id" class="bar">{{labels[r.kind]}} 至 {{dateText(r.expires)}} · {{r.reason}} <a-button @click="edit('revoke',r)">解除限制</a-button></div>
</a-card>
<a-card v-if="mode==='overview' && data.works_list" title="近期作品">
<RouterLink class="bar" v-for="r in data.works_list" :key="r.uuid" :to="'/routes/'+r.uuid">{{r.published_version__title}} · {{(r.published_version__distance_m/1000).toFixed(2)}} km · {{r.status==='published'?'公开':'已撤回'}} · {{dateText(r.updated_at)}}</RouterLink>
<a-empty v-if="!data.works_list.length" description="暂无作品"/>
</a-card>
<a-card v-if="mode==='security'  && security" title="账号安全">
<p>最近登录 {{security.user.last_login ? dateText(security.user.last_login) : "暂无"}} · 登录方式 {{security.auth_identities.map(x=>x.provider).join('、')}} · 可信设备 {{security.trusted_devices.length}} · 设备会话 {{security.device_sessions.length}}</p>
<RouterLink to="/users">前往账号管理</RouterLink>
</a-card>
<a-card v-if="mode==='history'" title="最近 100 次处理">
<div v-for="r in data.history" :key="r.id" class="bar">{{dateText(r.created_at)}} · 操作员 #{{r.actor_id}} · {{labels[r.kind]}} {{r.revoked?'（已解除）':''}} · {{r.reason}}</div>
<a-empty v-if="!data.history?.length"/>
</a-card>
<a-card v-if="mode==='preview'" title="访客可见内容 · 当前权限范围内前 20 条">
<a-empty v-if="!data.visible" description="未公开主页"/>
<div v-else class="preview"><a-avatar :src="data.avatar" :size="64"/><h2>{{data.nickname}} {{data.verified?'✓':''}}</h2><p>{{data.bio}}</p>
<RouterLink v-for="work in data.preview" :key="work.uuid" :to="'/routes/'+work.uuid" class="bar">{{work.published_version__title}} · {{(work.published_version__distance_m/1000).toFixed(2)}} km</RouterLink></div>
</a-card>
</template>
<template v-if="section==='analytics'">
<a-card><div class="stats"><a-statistic v-for="s in stats" :key="s[0]" :title="s[0]" :value="s[1]??0" /></div></a-card>
<a-card title="注册与登录回访 · 近 60 天">
<p>按注册日分组，统计第 1、7、30 天成功登录的比例。未满完整观察日或无注册显示 —。持续登录未再次认证的访问不计入。线路按当前公开版本的最近更新时间统计。</p>
<div class="trend" aria-label="每日注册和成功登录人数">
  <a-tooltip v-for="day in days" :key="day.date" :title="day.date+' · 新增 '+day.joined+' 人 · 登录 '+day.logins+' 人'">
    <div class="pair"><i :style="{height:100*day.joined/peak+'%'}"/><i :style="{height:100*day.logins/peak+'%'}"/></div>
  </a-tooltip>
</div>
<header class="legend"><span>{{days[0]?.date}}</span><span><b>● 注册</b>　● 登录</span><span>{{rows[0]?.date}}</span></header>
<a-table :data-source="rows" row-key="date" :pagination="{pageSize:10}" :scroll="{x:720}">
<a-table-column v-for="(k,i) in metricKeys" :key="k" :title="titles[i]"><template #default="{record:r}"><span v-if="i<4">{{r[k]}}</span><span v-else-if="r[k]==null">—</span><a-progress v-else :percent="r[k]" size="small"/></template></a-table-column>
</a-table></a-card>
<h3>公开线路贡献前十</h3>
</template>
<a-table v-if="isList || section==='analytics' || ['followers','following'].includes(mode)" :data-source="section==='analytics'?data.leaders:rows" row-key="id" :pagination="false" :scroll="{x:840}">
<a-table-column title="用户"><template #default="{record:r}"><RouterLink :to="'/community/detail/'+r.id"><a-avatar :src="r.avatar">{{r.nickname?.slice(0,1)}}</a-avatar> {{r.nickname}} #{{r.id}}</RouterLink> {{r.verified?'✓':''}} <a-tag v-if="r.recommended" color="green">推荐</a-tag></template></a-table-column>
<a-table-column title="主页"><template #default="{record:r}">{{r.visible?'公开':r.requested?'管理员隐藏':'私密'}}</template></a-table-column>
<a-table-column title="公开线路" data-index="works"/><a-table-column title="被收藏" data-index="likes"/><a-table-column title="关注" data-index="follows"/><a-table-column title="粉丝" data-index="fans"/>
<a-table-column title="注册日期"><template #default="{record:r}">{{dateText(r.joined)}}</template></a-table-column>
</a-table>
<template v-if="section==='reports'">
<a-radio-group v-model:value="status" @change="load()" :options="[{label:'待处理',value:'pending'},{label:'已成立',value:'confirm'},{label:'已驳回',value:'dismiss'}]"/>
<a-card v-for="r in rows" :key="r.id" :title="'#'+r.id+' · '+labels[r.category]+' · '+dateText(r.created_at)">
<RouterLink :to="'/community/detail/'+r.subject_id">查看用户 #{{r.subject_id}}</RouterLink> ·
<RouterLink v-if="hasRoutes && ['route','photo'].includes(r.category)" :to="'/routes/'+r.resource.split('/')[0]">查看线路</RouterLink> {{r.resource}}
<p>{{r.reason}}</p><a-space v-if="r.status==='pending'"><a-button type="primary" @click="edit('confirm',r)">确认成立</a-button><a-button @click="edit('dismiss',r)">驳回</a-button></a-space>
<p v-else>处理人 #{{r.reviewer_id}} · {{r.resolution}}</p>
</a-card><a-empty v-if="!busy&&!rows.length"/>
</template>
<template v-if="section==='medals'"><a-alert message="修改后按当年已同步的徒步数据重新计算，停用的勋章将从新版客户端隐藏。"/>
<a-card v-for="r in rows" :key="r.slot"><header><div><h3>{{r.title}} · {{r.enabled?'启用':'停用'}}</h3>{{['完成次数','里程（公里）','爬升（米）'][r.slot]}} ≥ {{r.threshold}}</div><a-button @click="edit('medal',r)">调整规则</a-button></header></a-card></template>
<a-pagination v-if="total>20" :current="page" :page-size="20" :total="total" :show-size-changer="false" @change="load"/>
</div></a-spin>
<a-modal v-model:open="editing" :title="labels[form.action]" :confirm-loading="saving" :ok-button-props="{disabled:!form.reason?.trim()}" @ok="submit">
<a-form layout="vertical">
<a-form-item v-if="form.days!==undefined" label="有效天数"><a-input-number v-model:value="form.days" :min="1" :max="365" :precision="0"/></a-form-item>
<template v-if="form.action==='creator'"><p>推荐需要公开主页和公开作品。</p><a-checkbox v-model:checked="form.verified">认证创作者</a-checkbox><a-checkbox v-model:checked="form.recommended">推荐</a-checkbox></template>
<template v-if="form.action==='medal'"><a-form-item label="名称"><a-input v-model:value="form.title" :maxlength="12"/></a-form-item><a-form-item label="门槛"><a-input-number v-model:value="form.threshold" :min="1" :precision="0"/></a-form-item><a-checkbox v-model:checked="form.enabled">启用</a-checkbox></template>
<p v-if="form.action==='confirm'">本次操作记录举报结论。限制用户或撤回线路需在对应详情另行操作。</p>
<a-form-item required label="处理原因"><a-textarea v-model:value="form.reason" :maxlength="500" :rows="3"/></a-form-item>
</a-form>
</a-modal>
</section>
</template>
<style scoped>
.community,.stack{display:grid;gap:18px;min-width:0;grid-template-columns:minmax(0,1fr)}
header,.stats{display:flex;align-items:center;justify-content:space-between;gap:16px;flex-wrap:wrap}
.stats{background:#f5f9f7;padding:20px 26px;border-radius:15px}
h2,h3{margin:0}p{margin:14px 0;color:#516459;overflow-wrap:anywhere}
.bar{display:block;border-top:1px solid #eaeaea;padding:14px 0;overflow-wrap:anywhere}
.preview{max-width:420px;margin:auto;background:linear-gradient(#d5ebe1,white 130px);padding:28px;border-radius:24px}
.trend{display:flex;align-items:end;height:154px;background:repeating-linear-gradient(to top,#edf0ef 0 1px,transparent 1px 38px)}
.pair{height:100%;flex:1;display:flex;align-items:end;gap:1px;margin-right:2px}.pair:hover{background:#e8eeed}
.pair i{flex:1;background:#067055;border-radius:3px 3px 0 0}.pair i+i{background:#82afd0}
.legend{font-size:12px;margin:10px 0 22px;color:#58748a}.legend b{color:#067055}
</style>
